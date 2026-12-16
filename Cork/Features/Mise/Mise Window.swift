//
//  Mise Window.swift
//  Cork
//
//  The mise management window: tool list on the left, tool details on the right.
//

import CorkShared
import SwiftUI

struct MiseWindowView: View
{
    let scope: MiseScope
    let miseManager: MiseManager
    @Binding var showingHome: Bool
    @Environment(\.openWindow) private var openWindow: OpenWindowAction
    @State private var selectedToolName: String?
    @State private var searchText: String = ""

    @Environment(\.controlActiveState) private var controlActiveState: ControlActiveState

    private var tools: [MiseTool] { miseManager.tools(in: scope) }

    private var available: [MiseRegistryEntry] { miseManager.available[scope] ?? [] }

    private var customPackage: MiseRegistryEntry?
    {
        guard scope == .npm, let entry = MiseRegistryEntry.npmPackage(searchText),
              !tools.contains(where: { $0.name == entry.short }), !available.contains(where: { $0.short == entry.short })
        else { return nil }
        return entry
    }

    private var filteredTools: [MiseTool]
    {
        guard !searchText.isEmpty else { return tools }
        return tools.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View
    {
        NavigationSplitView
        {
            List(selection: $selectedToolName)
            {
                let updatable: [MiseTool] = filteredTools.filter(\.hasAnyUpdate)
                let upToDate: [MiseTool] = filteredTools.filter { !$0.hasAnyUpdate }

                if scope == .npm
                {
                    Label("npm.add", systemImage: "plus.circle").tag("add-npm")
                }

                if !updatable.isEmpty
                {
                    Section("mise.sidebar.updates-available")
                    {
                        ForEach(updatable) { MiseSidebarRow(tool: $0).tag($0.name) }
                    }
                }

                Section
                {
                    ForEach(upToDate) { MiseSidebarRow(tool: $0).tag($0.name) }
                } header: {
                    scope == .npm ? Text("npm.managed") : Text("mise.sidebar.installed-tools")
                }

                if scope == .npm
                {
                    ForEach(miseManager.nodes) { inventory in
                        Section("Node \(inventory.node.version)")
                        {
                            if let packages = inventory.packages
                            {
                                ForEach(packages.keys.sorted().filter { searchText.isEmpty || $0.localizedCaseInsensitiveContains(searchText) }, id: \.self) { name in
                                    Label(name, systemImage: "shippingbox").tag(inventory.id + ":" + name)
                                }
                            }
                            else { Text("npm.read-failed").foregroundStyle(.orange) }
                        }
                    }
                }

                if let customPackage
                {
                    Section("npm.exact-name")
                    {
                        Label(customPackage.displayName, systemImage: "plus.circle").tag(customPackage.short)
                    }
                }

                Section("mise.sidebar.available")
                {
                    if miseManager.registryFailed
                    {
                        Label("mise.registry.failed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    ForEach(available.filter { $0.matches(searchText) }) { entry in
                        Label(entry.displayName, systemImage: "arrow.down.circle")
                            .lineLimit(1).help(entry.description ?? entry.short).tag(entry.short)
                    }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar, prompt: scope == .npm ? Text("npm.search") : Text("mise.sidebar.search"))
            .frame(minWidth: 220)
        } detail: {
            Group
            {
                switch miseManager.state
                {
                case .idle, .loading:
                    ProgressView("mise.loading")
                case .miseNotFound:
                    ContentUnavailableView("mise.not-found.title", systemImage: "questionmark.folder", description: Text("mise.not-found.description"))
                case .failed(let reason):
                    ContentUnavailableView
                    {
                        Label("mise.load-failed.title", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(reason)
                            .textSelection(.enabled)
                    } actions: {
                        Button("mise.action.refresh") { Task { await miseManager.load() } }
                    }
                case .loaded:
                    if scope == .npm, selectedToolName == "add-npm"
                    {
                        NpmAddView(selection: $selectedToolName)
                    }
                    else if scope == .npm, let local = selectedLocal
                    {
                        Form
                        {
                            Section
                            {
                                Text(local.name).font(.title)
                                Text(local.version)
                            } header: { Text("Node \(local.node.version)") }
                            if NpmTransfer.supports(local.name) { NpmMoveSection(request: local) }
                        }
                        .formStyle(.grouped)
                    }
                    else if let selectedTool = tools.first(where: { $0.name == selectedToolName })
                    {
                        MiseToolDetailView(tool: selectedTool)
                    }
                    else if let entry = available.first(where: { $0.short == selectedToolName }) ?? customPackage,
                            entry.short == selectedToolName
                    {
                        MiseInstallView(entry: entry).id(entry.short)
                    }
                    else
                    {
                        MiseOverviewView(scope: scope, selectedToolName: $selectedToolName)
                    }
                }
            }
            .disabled(miseManager.isRefreshing || miseManager.isRunningAction)
            .frame(minWidth: 520, minHeight: 420)
        }
        .navigationTitle(scope == .npm ? Text("npm") : Text("mise.window.title"))
        .navigationSubtitle(subtitle)
        .toolbar
        {
            ToolbarItem(placement: .navigation)
            {
                Button
                {
                    showingHome = true
                    openWindow(id: .mainWindowID)
                } label: {
                    Label("manager.home.title", systemImage: "house")
                }
                .help("manager.home.title")
            }

            ToolbarItem(placement: .primaryAction)
            {
                Button
                {
                    selectedToolName = nil
                } label: {
                    Label("mise.action.overview", systemImage: "rectangle.grid.2x2")
                }
                .disabled(selectedToolName == nil)
                .help("mise.action.overview")
            }

            ToolbarItem(placement: .primaryAction)
            {
                Button
                {
                    Task { await miseManager.load() }
                } label: {
                    Label("mise.action.refresh", systemImage: "arrow.clockwise")
                }
                .disabled(miseManager.isRefreshing || miseManager.isRunningAction)
                .help("mise.action.refresh.help")
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        .sheet(isPresented: Binding(get: { miseManager.logScope == scope }, set: { shown in
            if !shown, miseManager.logScope == scope { miseManager.logScope = nil }
        }))
        {
            MiseActionLogSheet()
        }
        .environment(miseManager)
        .task
        {
            if scope == .npm
            {
                miseManager.npmOpened = true
                await miseManager.load()
            }
            else { await miseManager.reloadIfStale() }
        }
        .onChange(of: miseManager.npmDestination) { _, destination in
            if scope == .npm, let destination
            {
                searchText = ""
                selectedToolName = destination
            }
        }
        .onChange(of: controlActiveState)
        { _, newState in
            if newState == .key
            {
                Task { await miseManager.reloadIfStale() }
            }
        }
    }

    private var selectedLocal: NpmTransfer?
    {
        for inventory in miseManager.nodes
        {
            for (name, version) in inventory.packages ?? [:] where selectedToolName == inventory.id + ":" + name
            {
                return NpmTransfer(name: name, version: version, node: inventory.node, toShared: true)
            }
        }
        return nil
    }

    private var subtitle: String
    {
        if miseManager.isRunningAction, let running = miseManager.runningActionTitle
        {
            return running
        }

        if miseManager.isRefreshing
        {
            return String(localized: "mise.loading")
        }

        return String(localized: "mise.window.subtitle-\(tools.count)-\(tools.filter(\.hasAnyUpdate).count)")
    }
}

private struct NpmAddView: View
{
    @Environment(MiseManager.self) private var manager: MiseManager
    @Binding var selection: String?
    @State private var name: String = ""

    var body: some View
    {
        Form
        {
            Section("npm.add")
            {
                TextField("npm.package-name", text: $name, prompt: Text(verbatim: "@anthropic-ai/claude-code"))
                if let entry = MiseRegistryEntry.npmPackage(name)
                {
                    ForEach(manager.nodes) { inventory in
                        if let version = inventory.packages?[entry.displayName]
                        {
                            Button("Node \(inventory.node.version) · \(entry.displayName)@\(version) →")
                            {
                                selection = inventory.id + ":" + entry.displayName
                            }
                        }
                    }
                    if manager.tools.contains(where: { $0.name == entry.short })
                    {
                        Button("npm.open-managed") { selection = entry.short }
                    }
                    else if !manager.nodes.contains(where: { $0.packages?[entry.displayName] != nil })
                    {
                        Text("mise use --global \(entry.short)@latest").font(.caption.monospaced())
                        Button("mise.registry.install")
                        {
                            Task {
                                await manager.installGlobal(entry, version: "latest")
                                if !manager.lastActionFailed { selection = entry.short }
                            }
                        }
                    }
                }
                else if !name.isEmpty { Text("npm.invalid-name").foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
    }
}

struct NpmMoveSection: View
{
    @Environment(MiseManager.self) private var manager: MiseManager
    let request: NpmTransfer
    @State private var confirming: Bool = false

    var body: some View
    {
        Section
        {
            Button(request.title) { confirming = true }
                .confirmationDialog("npm.transfer.confirm", isPresented: $confirming, titleVisibility: .visible)
                {
                    Button(request.title) { Task { await manager.transfer(request) } }
                } message: {
                    Text(request.toShared ? "npm.transfer.share" : "npm.transfer.local")
                }
        } header: {
            request.toShared ? Text("npm.to-shared") : Text("npm.to-node")
        }
    }
}

private struct MiseInstallView: View
{
    @Environment(MiseManager.self) private var manager: MiseManager
    let entry: MiseRegistryEntry
    @State private var version: String = "latest"

    var body: some View
    {
        Form
        {
            Section
            {
                if let description = entry.description { Text(description) }
                Text(entry.backends.joined(separator: " · ")).font(.caption.monospaced()).textSelection(.enabled)
            } header: {
                Text(entry.displayName).font(.title)
            }
            Section
            {
                TextField("mise.registry.version", text: $version)
                Text("mise use --global \(entry.short)@\(version)").font(.caption.monospaced()).foregroundStyle(.secondary)
                Button("mise.registry.install")
                {
                    Task { await manager.installGlobal(entry, version: version) }
                }
                .disabled(version.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._+-]*/) == nil)
            }
        }
        .formStyle(.grouped)
    }
}

private struct MiseSidebarRow: View
{
    let tool: MiseTool

    var body: some View
    {
        HStack(spacing: 8)
        {
            Image(systemName: tool.iconName)
                .foregroundStyle(tool.isActive ? Color.accentColor : Color.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1)
            {
                Text(tool.displayName)
                    .lineLimit(1)

                Text(tool.activeVersions.first?.version ?? String(localized: "mise.tool.not-active"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if tool.hasAnyUpdate
            {
                Image(systemName: "arrow.up.circle.fill")
                    .foregroundStyle(tool.hasUpdateWithinRange ? Color.blue : Color.orange)
                    .help(tool.hasUpdateWithinRange ? "mise.badge.update-in-range" : "mise.badge.update-out-of-range")
            }
        }
    }
}
