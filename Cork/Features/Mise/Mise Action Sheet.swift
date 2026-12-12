//
//  Mise Action Sheet.swift
//  Cork
//
//  Progress and log for a running mise command.
//

import SwiftUI

// MARK: - Action log

struct MiseActionLogSheet: View
{
    @Environment(MiseManager.self) private var miseManager: MiseManager
    @Environment(\.dismiss) private var dismiss: DismissAction

    @State private var isShowingDetails: Bool = false

    private var output: MiseOutputParser
    {
        return miseManager.actionOutput
    }

    var body: some View
    {
        VStack(alignment: .leading, spacing: 16)
        {
            header

            if miseManager.isRunningAction
            {
                progressSection
            }

            DisclosureGroup(isExpanded: $isShowingDetails)
            {
                logView
                    .padding(.top, 6)
            } label: {
                Text("mise.log.details")
                    .foregroundStyle(.secondary)
            }
            .betterDisclosureGroupStyle()

            HStack
            {
                Text(miseManager.lastActionCommand)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button("mise.action.close")
                {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(miseManager.isRunningAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .interactiveDismissDisabled(miseManager.isRunningAction)
        .animation(.default, value: miseManager.isRunningAction)
        .animation(.default, value: isShowingDetails)
        .onChange(of: miseManager.lastActionFailed)
        { _, failed in
            /// Show what went wrong without an extra click
            if failed
            {
                isShowingDetails = true
            }
        }
    }

    @ViewBuilder
    private var header: some View
    {
        HStack(spacing: 12)
        {
            Group
            {
                if miseManager.isRunningAction
                {
                    ProgressView()
                        .controlSize(.regular)
                }
                else
                {
                    Image(systemName: miseManager.lastActionFailed ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(miseManager.lastActionFailed ? Color.red : Color.green)
                }
            }
            .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2)
            {
                Text(miseManager.lastActionTitle ?? "")
                    .font(.headline)

                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var statusLine: String
    {
        if miseManager.isRunningAction
        {
            if let status = output.overallStatus, status.contains(where: \.isLetter)
            {
                return status
            }

            return String(localized: "mise.log.working")
        }

        guard let started = miseManager.actionStartedAt, let finished = miseManager.actionFinishedAt
        else
        {
            return ""
        }

        let seconds: String = finished.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))

        return miseManager.lastActionFailed
            ? String(localized: "mise.log.failed-after-\(seconds)")
            : String(localized: "mise.log.succeeded-after-\(seconds)")
    }

    @ViewBuilder
    private var progressSection: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            if output.activeTools.isEmpty
            {
                ProgressView()
                    .progressViewStyle(.linear)
            }
            else
            {
                ForEach(output.activeTools)
                { tool in
                    MiseToolProgressRow(progress: tool)
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var logView: some View
    {
        ScrollViewReader
        { proxy in
            ScrollView
            {
                Text(output.log.isEmpty ? " " : output.log)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)

                Color.clear
                    .frame(height: 1)
                    .id("bottom")
            }
            .frame(height: 180)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            .onChange(of: output.log)
            {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }
}

private struct MiseToolProgressRow: View
{
    let progress: MiseToolProgress

    var body: some View
    {
        VStack(alignment: .leading, spacing: 4)
        {
            HStack
            {
                Text(progress.id)
                    .font(.callout.weight(.medium))

                Spacer()

                Text(progress.elapsed)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let done = progress.bytesDone, let total = progress.bytesTotal, total > 0
            {
                ProgressView(value: min(done, total), total: total)
                    .progressViewStyle(.linear)
            }
            else
            {
                ProgressView()
                    .progressViewStyle(.linear)
            }

            HStack
            {
                Text(progress.phase)

                Spacer()

                if let transferText = progress.transferText
                {
                    Text(transferText)
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
