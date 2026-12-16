//
//  Mise Manager.swift
//  Cork
//
//  Loads mise tools and runs mise actions for the mise window.
//

import AppKit
import CorkShared
import CorkTerminalFunctions
import FactoryKit
import Foundation
import SwiftUI

@Observable @MainActor
final class MiseManager
{
    enum LoadingState: Equatable
    {
        case idle
        case loading
        case loaded
        case miseNotFound
        case failed(reason: String)
    }

    private(set) var state: LoadingState = .idle
    private(set) var tools: [MiseTool] = .init()
    private var registry: [MiseRegistryEntry] = []
    private(set) var available: [MiseScope: [MiseRegistryEntry]] = [:]
    private(set) var registryFailed: Bool = false
    private(set) var nodes: [NodeInventory] = []
    var npmOpened: Bool = false
    private(set) var npmDestination: String?
    private(set) var miseExecutable: URL?
    private(set) var miseVersion: String?
    private(set) var isRefreshing: Bool = false
    private(set) var updateCheckFailed: Bool = false

    /// When tools were last read from mise
    private var lastLoadedAt: Date?

    /// Reload when the window comes back to the front, so changes made in a terminal
    /// (upgrades, `mise use`, uninstalls) show up without pressing Refresh
    func reloadIfStale(olderThan interval: TimeInterval = 5) async
    {
        guard !isRefreshing, !isRunningAction
        else
        {
            return
        }

        if let lastLoadedAt, Date.now.timeIntervalSince(lastLoadedAt) < interval
        {
            return
        }

        await load()
    }

    // MARK: - Running actions

    private(set) var runningActionTitle: String?
    private(set) var lastActionTitle: String?
    private(set) var lastActionFailed: Bool = false
    private(set) var lastActionCommand: String = ""
    private(set) var actionOutput: MiseOutputParser = .init()
    private(set) var actionStartedAt: Date?
    private(set) var actionFinishedAt: Date?
    var logScope: MiseScope?

    var isRunningAction: Bool
    {
        return runningActionTitle != nil
    }

    func tools(in scope: MiseScope) -> [MiseTool]
    {
        tools.filter { MiseScope(toolName: $0.name) == scope }
    }

    var globalConfigURL: URL
    {
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mise/config.toml")
    }

    // MARK: - Loading

    func load() async
    {
        guard !isRefreshing, !isRunningAction else { return }
        lastLoadedAt = .now

        if tools.isEmpty
        {
            state = .loading
        }

        isRefreshing = true

        defer
        {
            isRefreshing = false
        }

        let environment: [String: String] = await MiseEnvironment.build()

        guard let executable = MiseEnvironment.locateExecutable(environment: environment)
        else
        {
            AppConstants.shared.logger.error("Could not find the mise executable")
            state = .miseNotFound
            return
        }

        miseExecutable = executable

        /// Run one at a time: each takes a few milliseconds, and launching them in parallel
        /// lets one child inherit another's pipe, which can keep that pipe from closing
        let list: MiseCommandResult = await MiseCommandRunner.run(executable: executable, arguments: ["ls", "--json"], environment: environment)
        let range: MiseCommandResult = await MiseCommandRunner.run(executable: executable, arguments: ["outdated", "--json"], environment: environment)
        let bump: MiseCommandResult = await MiseCommandRunner.run(executable: executable, arguments: ["outdated", "--bump", "--json"], environment: environment)
        let version: MiseCommandResult = await MiseCommandRunner.run(executable: executable, arguments: ["--version"], environment: environment)

        miseVersion = version.standardOutput
            .split(separator: " ")
            .first
            .map(String.init)

        let decoder: JSONDecoder = .init()

        guard list.succeeded,
              let installedTools = try? decoder.decode([String: [MiseInstalledVersion]].self, from: Data(list.standardOutput.utf8))
        else
        {
            let reason: String = list.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
            AppConstants.shared.logger.error("Failed to load mise tools: \(reason, privacy: .public)")
            state = .failed(reason: reason.isEmpty ? list.standardOutput : reason)
            return
        }

        let rangeUpdates: [String: MiseOutdatedInfo]? = try? decoder.decode([String: MiseOutdatedInfo].self, from: Data(range.standardOutput.utf8))
        let bumpUpdates: [String: MiseOutdatedInfo]? = try? decoder.decode([String: MiseOutdatedInfo].self, from: Data(bump.standardOutput.utf8))

        updateCheckFailed = rangeUpdates == nil

        if updateCheckFailed
        {
            AppConstants.shared.logger.warning("mise outdated failed: \(range.standardError, privacy: .public)")
        }

        tools = installedTools
            .map
            { name, versions in
                MiseTool(
                    name: name,
                    versions: versions.sorted
                    { first, second in
                        if first.active != second.active
                        {
                            return first.active
                        }
                        return first.version.localizedStandardCompare(second.version) == .orderedDescending
                    },
                    rangeUpdate: rangeUpdates?[name],
                    bumpUpdate: bumpUpdates?[name]
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let catalog: MiseCommandResult = await MiseCommandRunner.run(executable: executable, arguments: ["registry", "--hide-aliased", "--json"], environment: environment)
        if catalog.succeeded, let entries = try? decoder.decode([MiseRegistryEntry].self, from: Data(catalog.standardOutput.utf8))
        {
            registry = entries.sorted { $0.short.localizedStandardCompare($1.short) == .orderedAscending }
            registryFailed = false
        }
        else
        {
            registryFailed = true
        }
        for scope in [MiseScope.mise, .npm]
        {
            available[scope] = MiseRegistryEntry.available(in: scope, registry: registry, tools: tools)
        }
        if npmOpened { await loadNodes(environment: environment) }
        state = .loaded
    }

    private func loadNodes(environment: [String: String]) async
    {
        var inventories: [NodeInventory] = []
        for node in tools.first(where: { $0.name == "node" || $0.name == "nodejs" })?.versions ?? []
            where node.installed && node.installPath.hasPrefix("/")
        {
            inventories.append(await NodeInventory.read(node, environment: environment))
        }
        nodes = inventories
    }

    // MARK: - Actions

    func upgrade(_ tool: MiseTool, bump: Bool) async
    {
        let title: String = bump
            ? String(localized: "mise.task.upgrade-bump-\(tool.displayName)")
            : String(localized: "mise.task.upgrade-\(tool.displayName)")

        await runAction(title: title, arguments: bump ? ["upgrade", "--bump", tool.name] : ["upgrade", tool.name])
    }

    func upgradeAll(in scope: MiseScope) async
    {
        let names: [String] = tools(in: scope).filter(\.hasUpdateWithinRange).map(\.name)
        guard !names.isEmpty else { return }
        await runAction(title: String(localized: "mise.task.upgrade-all"), arguments: ["upgrade"] + names)
    }

    func installGlobal(_ entry: MiseRegistryEntry, version: String) async
    {
        let target: String = "\(entry.short)@\(version)"
        await runAction(title: String(localized: "mise.task.install-\(target)"), arguments: ["use", "--global", target])
    }

    func install(_ tool: MiseTool, version: MiseInstalledVersion) async
    {
        await runAction(
            title: String(localized: "mise.task.install-\("\(tool.displayName)@\(version.version)")"),
            arguments: ["install", "\(tool.name)@\(version.version)"]
        )
    }

    func uninstall(toolName: String, version: String) async
    {
        await runAction(
            title: String(localized: "mise.task.uninstall-\("\(toolName)@\(version)")"),
            arguments: ["uninstall", "\(toolName)@\(version)"]
        )
    }

    func prune() async
    {
        let names: [String] = tools(in: .mise).map(\.name)
        guard !names.isEmpty else { return }
        await runAction(title: String(localized: "mise.task.prune"), arguments: ["prune", "--yes"] + names)
    }

    /// Make this version the one in use, by writing it into the config file the tool is already set in
    /// (or the global config when the tool is not configured anywhere yet)
    func activate(_ tool: MiseTool, version: MiseInstalledVersion) async
    {
        var arguments: [String] = ["use"]

        if let configPath = tool.configSource?.path, configPath != globalConfigURL.path
        {
            arguments += ["--path", configPath]
        }
        else
        {
            arguments += ["--global"]
        }

        arguments.append("\(tool.name)@\(version.version)")

        await runAction(
            title: String(localized: "mise.task.activate-\("\(tool.displayName)@\(version.version)")"),
            arguments: arguments
        )
    }

    /// Mirror and proxy routing, for the overview
    func downloadRouteSummary() async -> MiseDownloadRoutes.Summary
    {
        var environment: [String: String] = await (try? Container.shared.shellManager.resolve().combinedEnvironmentDictionary()) ?? ProcessInfo.processInfo.environment
        return MiseDownloadRoutes.apply(to: &environment)
    }

    func revealInFinder(_ version: MiseInstalledVersion)
    {
        guard !version.installPath.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: version.installPath)])
    }

    func openConfig(at path: String?)
    {
        let configURL: URL = path.map { URL(fileURLWithPath: $0) } ?? globalConfigURL
        NSWorkspace.shared.open(configURL)
    }

    func transfer(_ request: NpmTransfer) async
    {
        guard !isRunningAction, !isRefreshing, miseExecutable != nil else { return }
        npmDestination = nil
        await runAction(title: request.title, arguments: [request.tool], transfer: request)
        if !lastActionFailed
        {
            npmDestination = request.toShared ? request.tool : request.node.installPath + ":" + request.name
        }
    }

    private func runAction(title: String, arguments: [String], transfer: NpmTransfer? = nil) async
    {
        guard !isRunningAction, !isRefreshing, let executable = miseExecutable
        else
        {
            return
        }

        runningActionTitle = title
        lastActionTitle = title
        lastActionFailed = false
        lastActionCommand = transfer?.title ?? "mise \(arguments.joined(separator: " "))"
        actionOutput = .init()
        actionStartedAt = .now
        actionFinishedAt = nil
        logScope = MiseScope(toolName: arguments.last ?? "")

        let environment: [String: String] = await MiseEnvironment.build()

        let (outputStream, outputContinuation): (AsyncStream<(String, Bool)>, AsyncStream<(String, Bool)>.Continuation) = AsyncStream<(String, Bool)>.makeStream()

        let runTask: Task<MiseCommandResult, Never> = Task.detached
        {
            defer { outputContinuation.finish() }
            if let transfer
            {
                let success: Bool = await transfer.execute(mise: executable, environment: environment) { line in
                    outputContinuation.yield((line + "\n", false))
                }
                if !success { outputContinuation.yield((String(localized: "npm.transfer.failed") + "\n", true)) }
                return MiseCommandResult(exitCode: success ? 0 : 1, standardOutput: "", standardError: "")
            }
            let result: MiseCommandResult = await MiseCommandRunner.run(
                executable: executable,
                arguments: arguments,
                environment: environment,
                onOutput: { chunk, isError in outputContinuation.yield((chunk, isError)) }
            )
            return result
        }

        for await (chunk, isError) in outputStream
        {
            actionOutput.consume(chunk, isError: isError)
        }

        let result: MiseCommandResult = await runTask.value

        actionOutput.finish()

        if !result.succeeded
        {
            actionOutput.note("exit \(result.exitCode)")
        }

        lastActionFailed = !result.succeeded
        actionFinishedAt = .now
        runningActionTitle = nil

        await load()
    }
}
