import Foundation

public enum DiffLineKind: Sendable, Equatable {
    case context
    case added
    case removed
}

public struct DiffLine: Sendable, Equatable {
    public let kind: DiffLineKind
    public let oldLine: Int?
    public let newLine: Int?
    public let text: String
    /// UTF-16 ranges inside `text` highlighting intraline character changes.
    public let emphasizedRanges: [NSRange]

    public init(
        kind: DiffLineKind,
        oldLine: Int?,
        newLine: Int?,
        text: String,
        emphasizedRanges: [NSRange] = []
    ) {
        self.kind = kind
        self.oldLine = oldLine
        self.newLine = newLine
        self.text = text
        self.emphasizedRanges = emphasizedRanges
    }
}

public enum UnifiedDiffRow: Sendable, Equatable {
    case hunkHeader(text: String, hunkIndex: Int)
    case line(DiffLine)
}

public enum SplitDiffRow: Sendable, Equatable {
    case hunkHeader(text: String, hunkIndex: Int)
    case pair(left: DiffLine?, right: DiffLine?)
}

public struct DiffDocument: Sendable, Equatable {
    public let additions: Int
    public let deletions: Int
    public let unifiedRows: [UnifiedDiffRow]
    public let splitRows: [SplitDiffRow]
    public let unifiedHunkRowIndices: [Int]
    public let splitHunkRowIndices: [Int]
    public let isBinary: Bool

    public var isEmpty: Bool {
        unifiedRows.isEmpty && !isBinary
    }

    public static let empty = DiffDocument(
        additions: 0,
        deletions: 0,
        unifiedRows: [],
        splitRows: [],
        unifiedHunkRowIndices: [],
        splitHunkRowIndices: [],
        isBinary: false
    )
}

public enum DiffParser {
    public static func parse(unifiedDiff: String) -> DiffDocument {
        guard !unifiedDiff.isEmpty else { return .empty }
        let rawLines = unifiedDiff.split(separator: "\n", omittingEmptySubsequences: false)

        var rawBlocks: [(header: String, lines: [DiffLine])] = []
        var currentHeader: String?
        var currentLines: [DiffLine] = []
        var oldNum = 0
        var newNum = 0
        var additions = 0
        var deletions = 0
        var isBinary = false

        for rawSub in rawLines {
            let sub = rawSub.last == "\r" ? rawSub.dropLast() : rawSub
            if sub.hasPrefix("Binary files ") || sub == "GIT binary patch" {
                isBinary = true
                continue
            }
            if sub.hasPrefix("diff --git ") || sub.hasPrefix("index ") ||
                sub.hasPrefix("--- ") || sub.hasPrefix("+++ ") ||
                sub.hasPrefix("new file mode ") || sub.hasPrefix("deleted file mode ") ||
                sub.hasPrefix("old mode ") || sub.hasPrefix("new mode ") ||
                sub.hasPrefix("rename from ") || sub.hasPrefix("rename to ") ||
                sub.hasPrefix("similarity index ") {
                continue
            }
            if sub.hasPrefix("@@ ") {
                if let hdr = currentHeader {
                    rawBlocks.append((hdr, currentLines))
                }
                let hdrStr = String(sub)
                currentHeader = hdrStr
                currentLines = []
                let parsed = parseHunkHeader(hdrStr)
                oldNum = parsed.oldStart
                newNum = parsed.newStart
                continue
            }
            guard currentHeader != nil else { continue }
            if sub == "\\ No newline at end of file" {
                continue
            }
            if let first = sub.first {
                let content = String(sub.dropFirst())
                switch first {
                case "+":
                    additions += 1
                    currentLines.append(DiffLine(kind: .added, oldLine: nil, newLine: newNum, text: content))
                    newNum += 1
                case "-":
                    deletions += 1
                    currentLines.append(DiffLine(kind: .removed, oldLine: oldNum, newLine: nil, text: content))
                    oldNum += 1
                case " ":
                    currentLines.append(DiffLine(kind: .context, oldLine: oldNum, newLine: newNum, text: content))
                    oldNum += 1
                    newNum += 1
                default:
                    break
                }
            }
        }
        if let hdr = currentHeader {
            rawBlocks.append((hdr, currentLines))
        }

        if isBinary && rawBlocks.isEmpty {
            return DiffDocument(
                additions: 0,
                deletions: 0,
                unifiedRows: [],
                splitRows: [],
                unifiedHunkRowIndices: [],
                splitHunkRowIndices: [],
                isBinary: true
            )
        }

        var unifiedRows: [UnifiedDiffRow] = []
        var splitRows: [SplitDiffRow] = []
        var unifiedHunks: [Int] = []
        var splitHunks: [Int] = []

        for (hunkIdx, block) in rawBlocks.enumerated() {
            unifiedHunks.append(unifiedRows.count)
            unifiedRows.append(.hunkHeader(text: block.header, hunkIndex: hunkIdx))

            splitHunks.append(splitRows.count)
            splitRows.append(.hunkHeader(text: block.header, hunkIndex: hunkIdx))

            let enriched = enrichIntralineHighlights(block.lines)
            for l in enriched {
                unifiedRows.append(.line(l))
            }

            // Build side-by-side aligned rows
            var i = 0
            while i < enriched.count {
                if enriched[i].kind == .context {
                    splitRows.append(.pair(left: enriched[i], right: enriched[i]))
                    i += 1
                    continue
                }
                var removed: [DiffLine] = []
                var added: [DiffLine] = []
                while i < enriched.count && enriched[i].kind == .removed {
                    removed.append(enriched[i])
                    i += 1
                }
                while i < enriched.count && enriched[i].kind == .added {
                    added.append(enriched[i])
                    i += 1
                }
                let count = max(removed.count, added.count)
                for k in 0..<count {
                    let left = k < removed.count ? removed[k] : nil
                    let right = k < added.count ? added[k] : nil
                    splitRows.append(.pair(left: left, right: right))
                }
            }
        }

        return DiffDocument(
            additions: additions,
            deletions: deletions,
            unifiedRows: unifiedRows,
            splitRows: splitRows,
            unifiedHunkRowIndices: unifiedHunks,
            splitHunkRowIndices: splitHunks,
            isBinary: isBinary
        )
    }

    public static func untrackedFileDiff(text: String) -> DiffDocument {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        let count = lines.count
        var unified: [UnifiedDiffRow] = [.hunkHeader(text: "@@ -0,0 +1,\(count) @@ untracked file", hunkIndex: 0)]
        var split: [SplitDiffRow] = [.hunkHeader(text: "@@ -0,0 +1,\(count) @@ untracked file", hunkIndex: 0)]
        unified.reserveCapacity(count + 1)
        split.reserveCapacity(count + 1)

        for (idx, line) in lines.enumerated() {
            let dl = DiffLine(kind: .added, oldLine: nil, newLine: idx + 1, text: line)
            unified.append(.line(dl))
            split.append(.pair(left: nil, right: dl))
        }
        return DiffDocument(
            additions: count,
            deletions: 0,
            unifiedRows: unified,
            splitRows: split,
            unifiedHunkRowIndices: [0],
            splitHunkRowIndices: [0],
            isBinary: false
        )
    }

    // MARK: - Helpers

    private static func parseHunkHeader(_ header: String) -> (oldStart: Int, newStart: Int) {
        // Format: @@ -oldStart[,oldCount] +newStart[,newCount] @@ ...
        var oldStart = 1
        var newStart = 1
        let parts = header.split(separator: " ")
        for part in parts {
            if part.hasPrefix("-") {
                let numStr = part.dropFirst().split(separator: ",").first ?? ""
                if let v = Int(numStr) { oldStart = v }
            } else if part.hasPrefix("+") {
                let numStr = part.dropFirst().split(separator: ",").first ?? ""
                if let v = Int(numStr) { newStart = v }
            }
        }
        return (oldStart, newStart)
    }

    /// Computes fast O(L) common prefix/suffix intraline highlights for paired removed/added runs.
    private static func enrichIntralineHighlights(_ lines: [DiffLine]) -> [DiffLine] {
        var result = lines
        var i = 0
        while i < result.count {
            if result[i].kind != .removed {
                i += 1
                continue
            }
            let remStart = i
            while i < result.count && result[i].kind == .removed { i += 1 }
            let remEnd = i
            let addStart = i
            while i < result.count && result[i].kind == .added { i += 1 }
            let addEnd = i

            let pairs = min(remEnd - remStart, addEnd - addStart)
            for p in 0..<pairs {
                let rIdx = remStart + p
                let aIdx = addStart + p
                let (rRange, aRange) = intralineDiffRanges(old: result[rIdx].text, new: result[aIdx].text)
                if let rr = rRange {
                    let old = result[rIdx]
                    result[rIdx] = DiffLine(kind: old.kind, oldLine: old.oldLine, newLine: old.newLine, text: old.text, emphasizedRanges: [rr])
                }
                if let ar = aRange {
                    let add = result[aIdx]
                    result[aIdx] = DiffLine(kind: add.kind, oldLine: add.oldLine, newLine: add.newLine, text: add.text, emphasizedRanges: [ar])
                }
            }
        }
        return result
    }

    public static func intralineDiffRanges(old: String, new: String) -> (NSRange?, NSRange?) {
        let a = Array(old.utf16)
        let b = Array(new.utf16)
        guard !a.isEmpty && !b.isEmpty && a.count < 4000 && b.count < 4000 else { return (nil, nil) }

        var prefix = 0
        let minLen = min(a.count, b.count)
        while prefix < minLen && a[prefix] == b[prefix] {
            prefix += 1
        }
        if prefix == a.count && prefix == b.count { return (nil, nil) }

        var suffix = 0
        while suffix < (minLen - prefix) && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }

        // Skip intraline highlight when almost the entire line changed (noise reduction)
        let shared = prefix + suffix
        if shared < 2 && max(a.count, b.count) > 12 {
            return (nil, nil)
        }

        let oldLen = a.count - prefix - suffix
        let newLen = b.count - prefix - suffix
        let rRange = oldLen > 0 ? NSRange(location: prefix, length: oldLen) : nil
        let aRange = newLen > 0 ? NSRange(location: prefix, length: newLen) : nil
        return (rRange, aRange)
    }
}
