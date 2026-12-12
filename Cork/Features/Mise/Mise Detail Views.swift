//
//  Mise Detail Views.swift
//  Cork
//
//  Overview page, per-tool detail page, and the action log sheet.
//

import SwiftUI

// MARK: - Overview

struct MiseOverviewView: View
{
    @Environment(MiseManager.self) private var miseManager: MiseManager

    @Binding var selectedToolName: String?

    @State private var isConfirmingPrune: Bool = false

    var body: some View
    {
        Form
        {
            Section
            {
                LabeledContent("mise.overview.tool-count", value: "\(miseManager.tools.count)")
                LabeledContent("mise.overview.version-count", value: "\(miseManager.tools.reduce(0) { $0 + $1.versions.count })")

                if let miseVersion = miseManager.miseVersion
                {
                    LabeledContent("mise.overview.mise-version", value: miseVersion)
                }

                if let executable = miseManager.miseExecutable
                {
                    LabeledContent("mise.overview.mise-path")
                    {
                        Text(executable.path)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("mise.overview.title")
                    .font(.title)
            }

            Section("mise.overview.updates")
            {
                if miseManager.updateCheckFailed
                {
                    Label("mise.overview.update-check-failed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                else if miseManager.updatableTools.isEmpty
                {
                    Label("mise.overview.all-up-to-date", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                }
                else
                {
                    ForEach(miseManager.updatableTools)
                    { tool in
                        Button
                        {
                            selectedToolName = tool.name
                        } label: {
                            HStack
                            {
                                Text(tool.displayName)
                                Spacer()
                                MiseUpdateSummary(tool: tool)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    HStack
                    {
                        Text("mise.overview.upgrade-all.explanation")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Button("mise.action.upgrade-all")
                        {
                            Task { await miseManager.upgradeAll() }
                        }
                        .disabled(miseManager.isRunningAction || !miseManager.tools.contains(where: \.hasUpdateWithinRange))
                    }
                }
            }

            Section("mise.overview.maintenance")
            {
                HStack
                {
                    VStack(alignment: .leading)
                    {
                        Text("mise.action.prune")
                        Text("mise.action.prune.explanation")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("mise.action.prune.button")
                    {
                        isConfirmingPrune = true
                    }
                    .disabled(miseManager.isRunningAction)
                }

                HStack
                {
                    VStack(alignment: .leading)
                    {
                        Text("mise.action.open-global-config")
                        Text(miseManager.globalConfigURL.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Spacer()

                    Button("mise.action.open")
                    {
                        miseManager.openConfig(at: nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("mise.action.prune.confirm.title", isPresented: $isConfirmingPrune)
        {
            Button("mise.action.prune.button", role: .destructive)
            {
                Task { await miseManager.prune() }
            }
        } message: {
            Text("mise.action.prune.explanation")
        }
    }
}

private struct MiseUpdateSummary: View
{
    let tool: MiseTool

    var body: some View
    {
        HStack(spacing: 6)
        {
            Text(tool.activeVersions.first?.version ?? tool.rangeUpdate?.current ?? "—")
                .foregroundStyle(.secondary)

            Image(systemName: "arrow.right")
                .foregroundStyle(.secondary)

            if tool.hasUpdateWithinRange, let latest = tool.rangeUpdate?.latest
            {
                Text(latest)
                    .foregroundStyle(.blue)
            }
            else if let latest = tool.bumpUpdate?.latest
            {
                Text(latest)
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout.monospacedDigit())
    }
}

// MARK: - Tool detail

struct MiseToolDetailView: View
{
    @Environment(MiseManager.self) private var miseManager: MiseManager

    let tool: MiseTool

    @State private var versionPendingRemoval: MiseInstalledVersion?

    private var configSource: MiseSource?
    {
        return tool.activeVersions.first?.source ?? tool.rangeUpdate?.source
    }

    var body: some View
    {
        Form
        {
            Section
            {
                if let backend = tool.backend
                {
                    LabeledContent("mise.tool.backend", value: backend)
                }

                if let requested = tool.activeVersions.first?.requestedVersion ?? tool.rangeUpdate?.requested
                {
                    LabeledContent("mise.tool.requested", value: requested)
                }

                LabeledContent("mise.tool.active-version", value: tool.activeVersions.map(\.version).joined(separator: ", ").nilIfEmpty ?? String(localized: "mise.tool.not-active"))

                if let configSource
                {
                    LabeledContent("mise.tool.config")
                    {
                        HStack
                        {
                            Text(configSource.path.abbreviatingHomeDirectory)
                                .textSelection(.enabled)

                            Button
                            {
                                miseManager.openConfig(at: configSource.path)
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                            .buttonStyle(.borderless)
                            .help("mise.action.open-config")
                        }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 2)
                {
                    Text(tool.displayName)
                        .font(.title)

                    if tool.backend != nil
                    {
                        Text(tool.name)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }

            if tool.hasAnyUpdate
            {
                Section("mise.tool.updates")
                {
                    if tool.hasUpdateWithinRange, let update = tool.rangeUpdate
                    {
                        updateRow(
                            title: "mise.tool.update-in-range-\(update.latest)",
                            explanation: "mise.tool.update-in-range.explanation-\(update.requested ?? "")",
                            buttonTitle: "mise.action.upgrade",
                            bump: false
                        )
                    }

                    if tool.hasUpdateOutsideRange, let update = tool.bumpUpdate
                    {
                        updateRow(
                            title: "mise.tool.update-out-of-range-\(update.latest)",
                            explanation: "mise.tool.update-out-of-range.explanation-\(update.requested ?? "")-\(update.bump ?? "")",
                            buttonTitle: "mise.action.upgrade-bump",
                            bump: true
                        )
                    }

                    if let releaseURLString = tool.rangeUpdate?.releaseURL ?? tool.bumpUpdate?.releaseURL,
                       let releaseURL = URL(string: releaseURLString)
                    {
                        Link(destination: releaseURL)
                        {
                            Label("mise.tool.release-notes", systemImage: "doc.text")
                        }
                    }
                }
            }

            Section("mise.tool.installed-versions-\(tool.versions.count)")
            {
                ForEach(tool.versions)
                { version in
                    versionRow(version)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "mise.action.uninstall.confirm.title-\(versionPendingRemoval.map { "\(tool.displayName)@\($0.version)" } ?? "")",
            isPresented: Binding(get: { versionPendingRemoval != nil }, set: { if !$0 { versionPendingRemoval = nil } }),
            presenting: versionPendingRemoval
        ) { version in
            Button("mise.action.uninstall", role: .destructive)
            {
                Task { await miseManager.uninstall(toolName: tool.name, version: version.version) }
            }
        } message: { version in
            Text(version.active ? "mise.action.uninstall.confirm.active" : "mise.action.uninstall.confirm.inactive")
        }
    }

    private func updateRow(title: LocalizedStringKey, explanation: LocalizedStringKey, buttonTitle: LocalizedStringKey, bump: Bool) -> some View
    {
        HStack
        {
            VStack(alignment: .leading, spacing: 2)
            {
                Text(title)
                Text(explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(buttonTitle)
            {
                Task { await miseManager.upgrade(tool, bump: bump) }
            }
            .disabled(miseManager.isRunningAction)
        }
    }

    private func versionRow(_ version: MiseInstalledVersion) -> some View
    {
        HStack
        {
            VStack(alignment: .leading, spacing: 2)
            {
                HStack(spacing: 6)
                {
                    Text(version.version)
                        .font(.body.monospacedDigit())

                    if version.active
                    {
                        Text("mise.tool.badge.active")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }

                    if !version.installed
                    {
                        Text("mise.tool.badge.missing")
                            .font(.caption)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }

                    if version.symlinkedTo != nil
                    {
                        Image(systemName: "link")
                            .foregroundStyle(.secondary)
                            .help("mise.tool.badge.symlink")
                    }
                }

                Text(version.installPath.abbreviatingHomeDirectory)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Spacer()

            if !version.installed
            {
                Button("mise.action.install")
                {
                    Task { await miseManager.install(tool, version: version) }
                }
                .disabled(miseManager.isRunningAction)
            }
            else
            {
                Button
                {
                    miseManager.revealInFinder(version)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("mise.action.reveal")

                Button(role: .destructive)
                {
                    versionPendingRemoval = version
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(miseManager.isRunningAction)
                .help("mise.action.uninstall")
            }
        }
    }
}

// MARK: - Action log

struct MiseActionLogSheet: View
{
    @Environment(MiseManager.self) private var miseManager: MiseManager
    @Environment(\.dismiss) private var dismiss: DismissAction

    var body: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            HStack(spacing: 10)
            {
                if miseManager.isRunningAction
                {
                    ProgressView()
                        .controlSize(.small)
                }
                else
                {
                    Image(systemName: miseManager.lastActionFailed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(miseManager.lastActionFailed ? Color.red : Color.green)
                }

                Text(miseManager.lastActionTitle ?? "")
                    .font(.headline)
            }

            ScrollViewReader
            { proxy in
                ScrollView
                {
                    Text(miseManager.actionLog)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)

                    Color.clear
                        .frame(height: 1)
                        .id("bottom")
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: miseManager.actionLog)
                {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }

            HStack
            {
                Spacer()

                Button("mise.action.close")
                {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(miseManager.isRunningAction)
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 360)
        .interactiveDismissDisabled(miseManager.isRunningAction)
    }
}

// MARK: - Helpers

private extension String
{
    var abbreviatingHomeDirectory: String
    {
        let homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
        return hasPrefix(homeDirectory) ? "~" + dropFirst(homeDirectory.count) : self
    }

    var nilIfEmpty: String?
    {
        return isEmpty ? nil : self
    }
}
