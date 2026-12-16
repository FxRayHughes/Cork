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

                /// The read ends normally reach EOF right after exit. When several processes start
                /// at the same time, a write end can leak into a sibling and keep the pipe open,
                /// so do not wait for EOF forever.
                DispatchQueue.global().async
                {
                    if pipesFinished.wait(timeout: .now() + 2) == .timedOut
                    {
                        AppConstants.shared.logger.warning("mise output pipes did not reach EOF after exit; finishing with what was read")

                        outputPipe.fileHandleForReading.readabilityHandler = nil
                        errorPipe.fileHandleForReading.readabilityHandler = nil
                    }

                    try? outputPipe.fileHandleForReading.close()
                    try? errorPipe.fileHandleForReading.close()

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

                /// The child has its own copies now. Keeping ours open means the read ends never see EOF.
                try? outputPipe.fileHandleForWriting.close()
                try? errorPipe.fileHandleForWriting.close()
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

struct NodeInventory: Identifiable, Sendable
{
    let node: MiseInstalledVersion
    let packages: [String: String]?
    var id: String { node.installPath }

    private struct Listing: Decodable
    {
        struct Dependency: Decodable
        {
            let version: String?
            let link: Bool?
        }
        let dependencies: [String: Dependency]?
    }

    static func read(_ node: MiseInstalledVersion, environment: [String: String]) async -> Self
    {
        let result: MiseCommandResult = await run(node, ["ls", "--depth=0", "--json"], environment: environment)
        guard result.succeeded, let listing = try? JSONDecoder().decode(Listing.self, from: Data(result.standardOutput.utf8))
        else { return Self(node: node, packages: nil) }
        var packages: [String: String] = [:]
        for (name, dependency) in listing.dependencies ?? [:] where dependency.link != true
        {
            guard let version = dependency.version, MiseRegistryEntry.npmPackage(name)?.displayName == name else { continue }
            packages[name] = version
        }
        return Self(node: node, packages: packages)
    }

    static func run(_ node: MiseInstalledVersion, _ arguments: [String], environment: [String: String]) async -> MiseCommandResult
    {
        let bin: String = node.installPath + "/bin"
        var env: [String: String] = environment
        env["PATH"] = bin + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        return await MiseCommandRunner.run(executable: URL(fileURLWithPath: bin + "/npm"),
            arguments: arguments + ["--global", "--prefix", node.installPath], environment: env)
    }
}

struct NpmTransfer: Sendable
{
    let name: String
    let version: String
    let node: MiseInstalledVersion
    let toShared: Bool

    var tool: String { "npm:" + name }
    var title: String { "\(name)@\(version) → " + (toShared ? "mise" : "Node \(node.version)") }

    static func supports(_ name: String) -> Bool
    {
        !["npm", "corepack", "node"].contains(name.lowercased()) && MiseRegistryEntry.npmPackage(name)?.displayName == name
    }

    func execute(mise: URL, environment: [String: String], report: @Sendable (String) -> Void) async -> Bool
    {
        func sharedVersions() async -> [MiseInstalledVersion]?
        {
            let result: MiseCommandResult = await MiseCommandRunner.run(executable: mise, arguments: ["ls", "--global", "--json"], environment: environment)
            guard result.succeeded, let list = try? JSONDecoder().decode([String: [MiseInstalledVersion]].self, from: Data(result.standardOutput.utf8))
            else { return nil }
            return list[tool] ?? []
        }

        func localPackages() async -> [String: String]?
        {
            await NodeInventory.read(node, environment: environment).packages
        }

        func change(_ args: [String], usingMise: Bool) async -> Bool
        {
            report((usingMise ? "mise " : "npm -g --prefix \(node.installPath) ") + args.joined(separator: " "))
            let result: MiseCommandResult = usingMise
                ? await MiseCommandRunner.run(executable: mise, arguments: args, environment: environment)
                : await NodeInventory.run(node, args, environment: environment)
            report(result.standardOutput + result.standardError)
            return result.succeeded
        }

        func matches(_ versions: [MiseInstalledVersion]?) -> Bool
        {
            guard let versions, versions.count == 1, let item = versions.first else { return false }
            return item.version == version && item.active && item.installed
        }

        guard Self.supports(name), version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.+-]+)?/) != nil,
              node.installPath.hasPrefix("/"), let local = await localPackages(), let shared = await sharedVersions()
        else { return false }
        let folder: String = node.installPath + "/lib/node_modules/" + name
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: folder)) == nil else { return false }
        if toShared
        {
            guard local[name] == version, shared.isEmpty || matches(shared) else { return false }
            if shared.isEmpty, !(await change(["use", "--global", "--pin", "\(tool)@\(version)"], usingMise: true)) { return false }
            guard matches(await sharedVersions()), await localPackages()?[name] == version,
                  await change(["uninstall", name], usingMise: false), let after = await localPackages()
            else { return false }
            return after[name] == nil
        }

        guard matches(shared) else { return false }
        if local[name] == nil
        {
            guard !FileManager.default.fileExists(atPath: folder),
                  await change(["install", "\(name)@\(version)"], usingMise: false) else { return false }
        }
        guard await localPackages()?[name] == version, matches(await sharedVersions()),
              await change(["unuse", "--global", "--no-prune", tool], usingMise: true), let after = await sharedVersions()
        else { return false }
        return after.isEmpty
    }
}

enum MiseEnvironment
{
    /// The user's login-shell environment, with mirror/proxy routing applied and no interactive prompts
    @MainActor
    static func build() async -> [String: String]
    {
        var environment: [String: String] = await (try? Container.shared.shellManager.resolve().combinedEnvironmentDictionary()) ?? ProcessInfo.processInfo.environment

        _ = MiseDownloadRoutes.apply(to: &environment)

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
