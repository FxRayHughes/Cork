//
//  Mise Download Settings.swift
//  Cork
//
//  Overview section that shows and toggles where mise downloads come from.
//

import Defaults
import SwiftUI

struct MiseDownloadSettingsSection: View
{
    @Environment(MiseManager.self) private var miseManager: MiseManager

    @Default(.miseUseMirrors) private var useMirrors: Bool
    @Default(.miseUseSystemProxy) private var useSystemProxy: Bool

    @State private var summary: MiseDownloadRoutes.Summary?
    @State private var isShowingMirrorList: Bool = false

    var body: some View
    {
        Section
        {
            Toggle(isOn: $useMirrors)
            {
                Text("mise.downloads.use-mirrors")
                Text("mise.downloads.use-mirrors.explanation")
            }

            Toggle(isOn: $useSystemProxy)
            {
                Text("mise.downloads.use-proxy")

                if let proxyURL = summary?.proxyURL
                {
                    Text("mise.downloads.proxy-detected-\(proxyURL)")
                }
                else
                {
                    Text("mise.downloads.no-proxy-detected")
                }
            }

            DisclosureGroup(isExpanded: $isShowingMirrorList)
            {
                ForEach(MiseDownloadRoutes.mirrors)
                { mirror in
                    LabeledContent(mirror.tool)
                    {
                        Text(mirror.mirrorBase)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }

                Text("mise.downloads.mirror-list.footnote")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } label: {
                Text("mise.downloads.mirror-list")
            }
            .betterDisclosureGroupStyle()
            .disabled(!useMirrors)
        } header: {
            Text("mise.downloads.title")
        } footer: {
            Text("mise.downloads.order")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: "\(useMirrors)-\(useSystemProxy)")
        {
            summary = await miseManager.downloadRouteSummary()
        }
    }
}
