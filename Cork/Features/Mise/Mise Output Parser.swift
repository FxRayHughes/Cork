//
//  Mise Output Parser.swift
//  Cork
//
//  Outside a terminal, mise re-prints its whole progress block every few seconds:
//
//      mise ██████░░░░░░░░░░ 0/1 · 6.0s
//        pnpm@12.29.0  downloading  6.0s  0.2/24.7 MB · 115 kB/s
//
//  This parser turns those snapshots into structured progress, and keeps only the
//  meaningful lines (results, warnings, errors) for the log.
//

import Foundation

struct MiseToolProgress: Identifiable, Equatable, Sendable
{
    /// `tool@version`
    let id: String
    var phase: String
    var elapsed: String
    var bytesDone: Double?
    var bytesTotal: Double?
    /// e.g. `4.9/24.7 MB · 191 kB/s`
    var transferText: String?
}

struct MiseOutputParser: Equatable, Sendable
{
    private(set) var logLines: [String] = .init()

    private(set) var overallDone: Int?
    private(set) var overallTotal: Int?
    /// Text after the counter, e.g. `6.0s` or `resolved 6 tools in 11ms`
    private(set) var overallStatus: String?

    /// Tools in the most recent progress snapshot
    private(set) var activeTools: [MiseToolProgress] = .init()

    private var pendingStandardOutput: String = ""
    private var pendingStandardError: String = ""

    var log: String
    {
        return logLines.joined(separator: "\n")
    }

    /// Append a line written by Cork itself
    mutating func note(_ line: String)
    {
        appendToLog(line)
    }

    /// Feed a chunk of output. Chunks can end mid-line, so each stream keeps its own partial line.
    mutating func consume(_ chunk: String, isError: Bool)
    {
        var pending: String = isError ? pendingStandardError : pendingStandardOutput
        pending += chunk

        while let newlineIndex = pending.firstIndex(where: \.isNewline)
        {
            let line: String = .init(pending[..<newlineIndex])
            pending = .init(pending[pending.index(after: newlineIndex)...])
            process(line)
        }

        if isError
        {
            pendingStandardError = pending
        }
        else
        {
            pendingStandardOutput = pending
        }
    }

    /// Flush partial lines and clear the live progress once the process exits
    mutating func finish()
    {
        for pending in [pendingStandardOutput, pendingStandardError] where !pending.isEmpty
        {
            process(pending)
        }

        pendingStandardOutput = ""
        pendingStandardError = ""
        activeTools = .init()
    }

    // MARK: - Line handling

    private mutating func process(_ rawLine: String)
    {
        let line: String = rawLine.trimmingTrailingWhitespace

        guard !line.trimmingCharacters(in: .whitespaces).isEmpty
        else
        {
            return
        }

        if let summary = Self.parseSummaryLine(line)
        {
            overallDone = summary.done
            overallTotal = summary.total
            overallStatus = summary.status

            /// Every summary line starts a new snapshot
            activeTools = .init()

            if summary.done == summary.total, summary.status.contains(where: \.isLetter)
            {
                appendToLog("mise \(summary.status)")
            }

            return
        }

        if let toolProgress = Self.parseToolLine(line)
        {
            if let existingIndex = activeTools.firstIndex(where: { $0.id == toolProgress.id })
            {
                activeTools[existingIndex] = toolProgress
            }
            else
            {
                activeTools.append(toolProgress)
            }

            return
        }

        if line.hasPrefix("mise ✓ ")
        {
            let finishedToolID: String? = line.split(separator: " ", omittingEmptySubsequences: true).dropFirst(2).first.map(String.init)
            activeTools.removeAll { $0.id == finishedToolID }
        }

        appendToLog(line.removingBlockElements)
    }

    private mutating func appendToLog(_ line: String)
    {
        guard logLines.last != line else { return }
        logLines.append(line)
    }

    // MARK: - Recognizers

    private struct SummaryLine
    {
        let done: Int
        let total: Int
        let status: String
    }

    /// `mise ██████░░░░ 0/1 · 6.0s`
    private static func parseSummaryLine(_ line: String) -> SummaryLine?
    {
        guard line.hasPrefix("mise ") else { return nil }

        let body: Substring = line.dropFirst("mise ".count)

        guard let firstScalar = body.unicodeScalars.first, firstScalar.isBlockElement else { return nil }

        let afterBar: Substring = body.drop { $0.unicodeScalars.allSatisfy { $0.isBlockElement || $0 == " " } }
        let parts: [Substring] = afterBar.split(separator: " · ", maxSplits: 1, omittingEmptySubsequences: true)

        guard let counter = parts.first
        else
        {
            return nil
        }

        let counterParts: [Substring] = counter.split(separator: "/")

        guard counterParts.count == 2,
              let done = Int(counterParts[0]),
              let total = Int(counterParts[1])
        else
        {
            return nil
        }

        let status: String = parts.count > 1 ? String(parts[1]) : ""

        return SummaryLine(done: done, total: total, status: status)
    }

    /// `  pnpm@12.29.0  downloading  6.0s  0.2/24.7 MB · 115 kB/s`
    private static func parseToolLine(_ line: String) -> MiseToolProgress?
    {
        guard line.hasPrefix("  ") else { return nil }

        let tokens: [String] = line.split(whereSeparator: \.isWhitespace).map(String.init)

        guard tokens.count >= 3, tokens[0].contains("@"),
              let elapsedIndex = tokens.indices.dropFirst(2).first(where: { tokens[$0].isElapsedTime })
        else
        {
            return nil
        }

        var progress: MiseToolProgress = .init(
            id: tokens[0],
            phase: tokens[1 ..< elapsedIndex].joined(separator: " "),
            elapsed: tokens[elapsedIndex]
        )

        let transferTokens: ArraySlice<String> = tokens[(elapsedIndex + 1)...]

        if let amounts = transferTokens.first, amounts.contains("/")
        {
            let amountParts: [Double] = amounts.split(separator: "/").compactMap { Double($0) }

            if amountParts.count == 2
            {
                progress.bytesDone = amountParts[0]
                progress.bytesTotal = amountParts[1]
            }

            progress.transferText = transferTokens.joined(separator: " ")
        }

        return progress
    }
}

private extension Unicode.Scalar
{
    /// The Block Elements range (`█`, `░`, `▌`, …) that mise draws its progress bars with
    var isBlockElement: Bool
    {
        return (0x2580 ... 0x259F).contains(value)
    }
}

private extension String
{
    var trimmingTrailingWhitespace: String
    {
        guard let lastIndex = lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(self[...lastIndex])
    }

    var removingBlockElements: String
    {
        return String(String.UnicodeScalarView(unicodeScalars.filter { !$0.isBlockElement }))
    }

    /// `3.0s`, `11ms`, `2m`
    var isElapsedTime: Bool
    {
        let number: Substring = self.prefix { $0.isNumber || $0 == "." }
        let unit: Substring = self.dropFirst(number.count)

        return !number.isEmpty && ["ms", "s", "m", "h"].contains(unit)
    }
}
