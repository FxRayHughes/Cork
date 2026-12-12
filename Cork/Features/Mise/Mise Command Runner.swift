//
//  Mise Command Runner.swift
//  Cork
//
//  Runs the `mise` executable and collects its output.
//

import CorkShared
import CorkTerminalFunctions
import FactoryKit
import Foundation

struct MiseCommandResult: Sendable
{
    let exitCode: Int32
    let standardOutput: String
    let standardError: String

    var succeeded: Bool
    {
        return exitCode == 0
    }
}

/// Thread-safe byte buffer used by the pipe readability handlers
private final class MiseOutputAccumulator: @unchecked Sendable
{
    private let lock: NSLock = .init()
    private var data: Data = .init()

    func append(_ newData: Data)
    {
        lock.lock()
        data.append(newData)
        lock.unlock()
    }

    var string: String
    {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}

enum MiseCommandRunner
{
    /// Run `mise` with the given arguments from the user's home directory, so the global config applies
    /// - Parameter onOutput: Called with every chunk of output as it arrives, and whether it came from stderr
    nonisolated
    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        onOutput: (@Sendable (String, Bool) -> Void)? = nil
    ) async -> MiseCommandResult
    {
        await withCheckedContinuation
        { (continuation: CheckedContinuation<MiseCommandResult, Never>) in
            let process: Process = .init()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.standardInput = FileHandle.nullDevice

            let outputPipe: Pipe = .init()
            let errorPipe: Pipe = .init()
            process.standardOutput = outputPipe
            process.standardError = errorPipe

            let outputAccumulator: MiseOutputAccumulator = .init()
            let errorAccumulator: MiseOutputAccumulator = .init()

            /// Both pipes have to reach EOF before the result is complete
            let pipesFinished: DispatchGroup = .init()

            for (pipe, accumulator, isError) in [(outputPipe, outputAccumulator, false), (errorPipe, errorAccumulator, true)]
            {
                pipesFinished.enter()

                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk: Data = handle.availableData

                    if chunk.isEmpty
                    {
                        handle.readabilityHandler = nil
                        pipesFinished.leave()
                        return
                    }

                    accumulator.append(chunk)
                    onOutput?(String(decoding: chunk, as: UTF8.self), isError)
                }
            }

            process.terminationHandler = { finishedProcess in
                let exitCode: Int32 = finishedProcess.terminationStatus

                pipesFinished.notify(queue: .global())
                {
                    continuation.resume(
                        returning: .init(
                            exitCode: exitCode,
                            standardOutput: outputAccumulator.string,
                            standardError: errorAccumulator.string
                        )
                    )
                }
            }

            do
            {
                try process.run()
            }
            catch let launchError
            {
                outputPipe.fileHandleForReading.readabilityHandler = nil
                errorPipe.fileHandleForReading.readabilityHandler = nil

                AppConstants.shared.logger.error("Failed to launch mise: \(launchError.localizedDescription, privacy: .public)")

                continuation.resume(
                    returning: .init(exitCode: -1, standardOutput: "", standardError: launchError.localizedDescription)
                )
            }
        }
    }
}

enum MiseEnvironment
{
    /// The user's login-shell environment, plus proxy settings mise understands and no interactive prompts
    @MainActor
    static func build() async -> [String: String]
    {
        var environment: [String: String] = await (try? Container.shared.shellManager.resolve().combinedEnvironmentDictionary()) ?? ProcessInfo.processInfo.environment

        /// Cork sets `ALL_PROXY` as `host:port` for Homebrew. mise needs a URL with a scheme, so translate it.
        if let allProxy = environment["ALL_PROXY"], !allProxy.contains("://")
        {
            environment.removeValue(forKey: "ALL_PROXY")
        }

        if let proxySettings = AppConstants.shared.proxySettings
        {
            let proxyURL: String = "http://\(proxySettings.host):\(proxySettings.port)"

            for key in ["HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"] where environment[key] == nil
            {
                environment[key] = proxyURL
            }
        }

        environment["MISE_YES"] = "1"
        environment["NO_COLOR"] = "1"
        environment["CLICOLOR"] = "0"

        return environment
    }

    /// Find the `mise` binary on the user's PATH, or in the usual install locations
    static func locateExecutable(environment: [String: String]) -> URL?
    {
        let homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path

        var candidatePaths: [String] = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/mise" }

        candidatePaths += [
            "/opt/homebrew/bin/mise",
            "/usr/local/bin/mise",
            "\(homeDirectory)/.local/bin/mise",
            "\(homeDirectory)/.local/share/mise/bin/mise"
        ]

        return candidatePaths
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
