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

/// High-speed case-insensitive text search operating directly on raw UTF-8 `Data` (mmap-friendly, zero `String` copy!).
public enum FastTextSearch {
    public static func search(
        query: String,
        inData data: Data,
        lineIndex: LineIndex,
        maxMatches: Int = 3000,
        isCancelled: () -> Bool = { false }
    ) -> [TextSearchMatch] {
        guard !query.isEmpty, !data.isEmpty else { return [] }
        let queryBytes = Array(query.utf8)
        let queryIsASCII = queryBytes.allSatisfy { $0 < 0x80 }

        if queryIsASCII {
            return data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
                return searchASCIIBytes(
                    base: base,
                    count: rawBuf.count,
                    queryBytes: queryBytes,
                    lineIndex: lineIndex,
                    isPureASCII: lineIndex.isPureASCII,
                    maxMatches: maxMatches,
                    isCancelled: isCancelled
                )
            }
        }

        let text = String(decoding: data, as: UTF8.self)
        let utf16Index = lineIndex.isPureASCII ? lineIndex : LineIndex(text: text)
        return search(query: query, in: text, nsText: text as NSString, lineIndex: utf16Index, maxMatches: maxMatches, isCancelled: isCancelled)
    }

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
            if let fast = text.utf8.withContiguousStorageIfAvailable({ buf -> [TextSearchMatch] in
                guard let base = buf.baseAddress else { return [] }
                return searchASCIIBytes(
                    base: base,
                    count: buf.count,
                    queryBytes: queryBytes,
                    lineIndex: lineIndex,
                    isPureASCII: true,
                    maxMatches: maxMatches,
                    isCancelled: isCancelled
                )
            }) {
                return fast
            }
        }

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

    private static func searchASCIIBytes(
        base: UnsafePointer<UInt8>,
        count n: Int,
        queryBytes: [UInt8],
        lineIndex: LineIndex,
        isPureASCII: Bool,
        maxMatches: Int,
        isCancelled: () -> Bool
    ) -> [TextSearchMatch] {
        let qLen = queryBytes.count
        guard qLen <= n else { return [] }

        var needle = [UInt8](repeating: 0, count: qLen)
        for i in 0..<qLen {
            let b = queryBytes[i]
            needle[i] = (b >= 65 && b <= 90) ? (b &+ 32) : b
        }
        let firstLower = needle[0]
        let firstUpper: UInt8 = (firstLower >= 97 && firstLower <= 122) ? (firstLower &- 32) : firstLower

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
                    while currentLine + 1 < lineCount && starts[currentLine + 1] <= i {
                        currentLine += 1
                    }
                    let lineStart = starts[currentLine]
                    let utf16Col: Int
                    if isPureASCII {
                        utf16Col = i - lineStart
                    } else {
                        // Compute exact UTF-16 column for the matched non-ASCII line only
                        let prefix = UnsafeBufferPointer(start: base.advanced(by: lineStart), count: i - lineStart)
                        utf16Col = utf16LengthOfUTF8(prefix)
                    }
                    hits.append(TextSearchMatch(
                        line: currentLine,
                        utf16LocationInLine: utf16Col,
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

    @inline(__always)
    private static func utf16LengthOfUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var count = 0
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if b < 0x80 {
                count += 1; i += 1
            } else if b < 0xE0 {
                count += 1; i += 2
            } else if b < 0xF0 {
                count += 1; i += 3
            } else {
                count += 2; i += 4
            }
        }
        return count
    }
}
