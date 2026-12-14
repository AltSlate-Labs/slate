import Foundation

public struct TextSearchMatch: Sendable, Equatable {
    public let line: Int
    public let utf16LocationInLine: Int
    public let utf16Length: Int

    public init(line: Int, utf16LocationInLine: Int, utf16Length: Int) {
        self.line = line
        self.utf16LocationInLine = utf16LocationInLine
        self.utf16Length = utf16Length
    }
}

/// High-speed case-insensitive text search with a raw UTF-8 ASCII fast-path (~5-10x faster than NSString.range(of:) on multi-MB files).
public enum FastTextSearch {
    public static func search(
        query: String,
        in text: String,
        nsText: NSString,
        lineIndex: LineIndex,
        maxMatches: Int = 3000,
        isCancelled: () -> Bool = { false }
    ) -> [TextSearchMatch] {
        guard !query.isEmpty, !text.isEmpty else { return [] }

        let queryBytes = Array(query.utf8)
        let queryIsASCII = queryBytes.allSatisfy { $0 < 0x80 }

        if lineIndex.isPureASCII && queryIsASCII {
            if let fast = searchASCIIUTF8(
                queryBytes: queryBytes,
                in: text,
                lineIndex: lineIndex,
                maxMatches: maxMatches,
                isCancelled: isCancelled
            ) {
                return fast
            }
        }

        // Accurate Unicode fallback
        let total = nsText.length
        var hits: [TextSearchMatch] = []
        hits.reserveCapacity(64)
        var searchRange = NSRange(location: 0, length: total)

        while searchRange.length > 0 && hits.count < maxMatches {
            if isCancelled() { return [] }
            let hit = nsText.range(of: query, options: [.caseInsensitive], range: searchRange)
            if hit.location == NSNotFound { break }
            let line = lineIndex.lineIndex(forUTF16Offset: hit.location)
            let col = hit.location - lineIndex.lineStarts[line]
            hits.append(TextSearchMatch(line: line, utf16LocationInLine: col, utf16Length: hit.length))
            let nextLoc = hit.location + max(1, hit.length)
            searchRange = NSRange(location: nextLoc, length: max(0, total - nextLoc))
        }
        return hits
    }

    private static func searchASCIIUTF8(
        queryBytes: [UInt8],
        in text: String,
        lineIndex: LineIndex,
        maxMatches: Int,
        isCancelled: () -> Bool
    ) -> [TextSearchMatch]? {
        let qLen = queryBytes.count
        var needle = [UInt8](repeating: 0, count: qLen)
        for i in 0..<qLen {
            let b = queryBytes[i]
            needle[i] = (b >= 65 && b <= 90) ? (b &+ 32) : b
        }
        let firstLower = needle[0]
        let firstUpper: UInt8 = (firstLower >= 97 && firstLower <= 122) ? (firstLower &- 32) : firstLower

        return text.utf8.withContiguousStorageIfAvailable { buf -> [TextSearchMatch] in
            let n = buf.count
            guard qLen <= n, let base = buf.baseAddress else { return [] }

            var hits: [TextSearchMatch] = []
            hits.reserveCapacity(64)
            let limit = n - qLen
            var i = 0
            var currentLine = 0
            let starts = lineIndex.lineStarts
            let lineCount = starts.count

            while i <= limit && hits.count < maxMatches {
                if (i & 0x3FFF) == 0 && isCancelled() { return [] }
                let b = base[i]
                if b == firstLower || b == firstUpper {
                    var matched = true
                    if qLen > 1 {
                        var k = 1
                        while k < qLen {
                            var c = base[i + k]
                            if c >= 65 && c <= 90 { c &+= 32 }
                            if c != needle[k] {
                                matched = false
                                break
                            }
                            k += 1
                        }
                    }
                    if matched {
                        // Advance monotonically through lineStarts (amortized O(1) instead of O(log L)!)
                        while currentLine + 1 < lineCount && starts[currentLine + 1] <= i {
                            currentLine += 1
                        }
                        hits.append(TextSearchMatch(
                            line: currentLine,
                            utf16LocationInLine: i - starts[currentLine],
                            utf16Length: qLen
                        ))
                        i += qLen
                        continue
                    }
                }
                i += 1
            }
            return hits
        }
    }
}
