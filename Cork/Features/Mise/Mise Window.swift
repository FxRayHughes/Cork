//
//  Mise Window.swift
//  Cork
//
//  The mise management window: tool list on the left, tool details on the right.
//

import SwiftUI

struct MiseWindowView: View
{
    @State private var miseManager: MiseManager = .init()
    @State private var selectedToolName: String?
    @State private var searchText: String = ""

    @Environment(\.controlActiveState) private var controlActiveState: ControlActiveState

    private var filteredTools: [MiseTool]
    {
        guard !searchText.isEmpty else { return miseManager.tools }
        return miseManager.tools.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    private var selectedTool: MiseTool?
    {
        guard let selectedToolName else { return nil }
        return miseManager.tools.first { $0.name == selectedToolName }
    }

    var body: some View
    {
        NavigationSplitView
        {
            List(selection: $selectedToolName)
            {
                let updatable: [MiseTool] = filteredTools.filter(\.hasAnyUpdate)
                let upToDate: [MiseTool] = filteredTools.filter { !$0.hasAnyUpdate }

                if !updatable.isEmpty
                {
                    Section("mise.sidebar.updates-available")
                    {
                        ForEach(updatable) { MiseSidebarRow(tool: $0).tag($0.name) }
                    }
                }

                Section("mise.sidebar.installed-tools")
                {
                    ForEach(upToDate) { MiseSidebarRow(tool: $0).tag($0.name) }
                }
            }
            .listStyle(.sidebar)
            .searchable(text: $searchText, placement: .sidebar, prompt: Text("mise.sidebar.search"))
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
                    if let selectedTool
                    {
                        MiseToolDetailView(tool: selectedTool)
                    }
                    else
                    {
                        MiseOverviewView(selectedToolName: $selectedToolName)
                    }
                }
            }
            .frame(minWidth: 520, minHeight: 420)
        }
        .navigationTitle("mise.window.title")
        .navigationSubtitle(subtitle)
        .toolbar
        {
            ToolbarItem(placement: .primaryAction)
            {
                Button
                {
                    selectedToolName = nil
                } label: {
                    Label("mise.action.overview", systemImage: "house")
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
        .sheet(isPresented: $miseManager.isShowingActionLog)
        {
            MiseActionLogSheet()
        }
        .environment(miseManager)
        .task
        {
            await miseManager.load()
        }
        .onChange(of: controlActiveState)
        { _, newState in
            if newState == .key
            {
                Task { await miseManager.reloadIfStale() }
            }
        }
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

        return String(localized: "mise.window.subtitle-\(miseManager.tools.count)-\(miseManager.updatableTools.count)")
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
