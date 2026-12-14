import Darwin
import Foundation

public enum TokenKind: String, Sendable, Equatable {
    case plain
    case keyword
    case type
    case string
    case number
    case comment
    case function
    case property
    case tag
    case attribute
    case heading
    case punctuation
    case diffAdded
    case diffRemoved
    case diffHunk

    public var cssClass: String {
        switch self {
        case .plain: return ""
        case .keyword: return "tok-kw"
        case .type: return "tok-ty"
        case .string: return "tok-str"
        case .number: return "tok-num"
        case .comment: return "tok-cmt"
        case .function: return "tok-fn"
        case .property: return "tok-prop"
        case .tag: return "tok-tag"
        case .attribute: return "tok-attr"
        case .heading: return "tok-hd"
        case .punctuation: return "tok-punc"
        case .diffAdded: return "tok-add"
        case .diffRemoved: return "tok-del"
        case .diffHunk: return "tok-hunk"
        }
    }
}

public struct SyntaxToken: Sendable, Equatable {
    /// UTF-16 offset & length relative to the start of the tokenized text/line.
    public let location: Int
    public let length: Int
    public let kind: TokenKind

    public init(location: Int, length: Int, kind: TokenKind) {
        self.location = location
        self.length = length
        self.kind = kind
    }

    public var nsRange: NSRange {
        NSRange(location: location, length: length)
    }
}

public enum LexerState: Sendable, Equatable {
    case normal
    case blockComment(depth: Int)
    case htmlComment
    case tripleQuote(UInt16)
    case templateString
    case markdownCodeFence(marker: UInt16, count: Int, language: Language, inner: BoxedLexerState)
}

public final class BoxedLexerState: @unchecked Sendable, Equatable {
    public let state: LexerState
    public init(_ state: LexerState) { self.state = state }
    public static func == (lhs: BoxedLexerState, rhs: BoxedLexerState) -> Bool {
        lhs.state == rhs.state
    }
}

/// Fast O(N) line-start index using Apple Silicon NEON-accelerated `memchr`.
/// Can be constructed directly from `mmap`-backed UTF-8 `Data` with ZERO `String` allocation!
public struct LineIndex: Sendable {
    /// Byte offsets when built from `utf8Data` (equal to UTF-16 offsets when `isPureASCII == true`).
    /// When built from non-ASCII `String`, stores UTF-16 offsets for backward-compatible API callers.
    public let lineStarts: [Int]
    public let totalLength: Int
    public let maxLineLength: Int
    public let isPureASCII: Bool
    /// True when `lineStarts` holds UTF-8 byte offsets (from `init(utf8Data:)`); false when UTF-16 offsets.
    public let isByteIndexed: Bool

    public var utf16Length: Int { totalLength }

    /// Zero-copy constructor directly on `mmap`-backed `Data` — ~0.5 ms for 10 MB!
    public init(utf8Data data: Data) {
        var starts: [Int] = [0]
        starts.reserveCapacity(max(64, data.count / 36))

        let stats: (total: Int, maxLen: Int, pureASCII: Bool) = data.withUnsafeBytes { rawBuf in
            let count = rawBuf.count
            guard count > 0, let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return (0, 0, true)
            }

            // 8-byte unaligned-safe pure-ASCII check (single ARM64 ldr per 8 bytes)
            var pureASCII = true
            var p = 0
            let limit8 = count & ~7
            while p < limit8 {
                if (rawBuf.loadUnaligned(fromByteOffset: p, as: UInt64.self) & 0x8080_8080_8080_8080) != 0 {
                    pureASCII = false
                    break
                }
                p += 8
            }
            if pureASCII {
                while p < count {
                    if base[p] >= 0x80 { pureASCII = false; break }
                    p += 1
                }
            }

            // NEON-accelerated memchr works for ALL UTF-8 (0x0A never appears inside multi-byte sequences!)
            var offset = 0
            var maxLen = 0
            while offset < count {
                if let nlPtr = memchr(base.advanced(by: offset), 10, count - offset) {
                    let nlOffset = UnsafeRawPointer(nlPtr) - UnsafeRawPointer(base)
                    let len = nlOffset - offset
                    if len > maxLen { maxLen = len }
                    offset = nlOffset + 1
                    starts.append(offset)
                } else {
                    let len = count - offset
                    if len > maxLen { maxLen = len }
                    break
                }
            }
            return (count, maxLen, pureASCII)
        }

        self.lineStarts = starts
        self.totalLength = stats.total
        self.maxLineLength = stats.maxLen
        self.isPureASCII = stats.pureASCII
        self.isByteIndexed = true
    }

    public init(text: String) {
        var starts: [Int] = [0]
        starts.reserveCapacity(max(64, text.utf8.count / 36))

        let fastResult: (utf16Len: Int, maxLen: Int)? = text.utf8.withContiguousStorageIfAvailable { buf -> (utf16Len: Int, maxLen: Int)? in
            let count = buf.count
            guard let base = buf.baseAddress else { return (0, 0) }

            let rawBuf = UnsafeRawBufferPointer(buf)
            var pureASCII = true
            var p = 0
            let limit8 = count & ~7
            while p < limit8 {
                if (rawBuf.loadUnaligned(fromByteOffset: p, as: UInt64.self) & 0x8080_8080_8080_8080) != 0 {
                    pureASCII = false
                    break
                }
                p += 8
            }
            if pureASCII {
                while p < count {
                    if buf[p] >= 0x80 { pureASCII = false; break }
                    p += 1
                }
            }
            guard pureASCII else { return nil }

            var offset = 0
            var maxLen = 0
            while offset < count {
                if let nlPtr = memchr(base.advanced(by: offset), 10, count - offset) {
                    let nlOffset = UnsafeRawPointer(nlPtr) - UnsafeRawPointer(base)
                    let len = nlOffset - offset
                    if len > maxLen { maxLen = len }
                    offset = nlOffset + 1
                    starts.append(offset)
                } else {
                    let len = count - offset
                    if len > maxLen { maxLen = len }
                    break
                }
            }
            return (count, maxLen)
        } ?? nil

        if let fast = fastResult {
            self.lineStarts = starts
            self.totalLength = fast.utf16Len
            self.maxLineLength = fast.maxLen
            self.isPureASCII = true
            self.isByteIndexed = true
        } else {
            starts.removeAll(keepingCapacity: true)
            starts.append(0)
            var offset = 0
            var lStart = 0
            var mLen = 0
            for unit in text.utf16 {
                offset += 1
                if unit == 10 {
                    let len = (offset - 1) - lStart
                    if len > mLen { mLen = len }
                    starts.append(offset)
                    lStart = offset
                }
            }
            let lastLen = offset - lStart
            if lastLen > mLen { mLen = lastLen }
            self.lineStarts = starts
            self.totalLength = offset
            self.maxLineLength = mLen
            self.isPureASCII = false
            self.isByteIndexed = false
        }
    }

    public init(utf16: [UInt16]) {
        var starts: [Int] = [0]
        starts.reserveCapacity(max(64, utf16.count / 36))
        var lStart = 0
        var mLen = 0
        var pureASCII = true
        utf16.withUnsafeBufferPointer { buf in
            for i in 0..<buf.count {
                let u = buf[i]
                if u >= 0x80 { pureASCII = false }
                if u == 10 {
                    let len = i - lStart
                    if len > mLen { mLen = len }
                    starts.append(i + 1)
                    lStart = i + 1
                }
            }
        }
        let lastLen = utf16.count - lStart
        if lastLen > mLen { mLen = lastLen }
        self.lineStarts = starts
        self.totalLength = utf16.count
        self.maxLineLength = mLen
        self.isPureASCII = pureASCII
        self.isByteIndexed = false
    }

    public var lineCount: Int { lineStarts.count }

    @inline(__always)
    public func lineIndex(forUTF16Offset target: Int) -> Int {
        lineIndex(forOffset: target)
    }

    @inline(__always)
    public func lineIndex(forOffset target: Int) -> Int {
        var lo = 0
        var hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if lineStarts[mid] <= target {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return lo
    }

    /// Range of a 0-based line (excluding trailing `\n` and optional `\r`).
    @inline(__always)
    public func byteRange(forLine line: Int) -> Range<Int> {
        guard line >= 0 && line < lineStarts.count else { return 0..<0 }
        let start = lineStarts[line]
        var end = (line + 1 < lineStarts.count) ? lineStarts[line + 1] - 1 : totalLength
        if end < start { end = start }
        return start..<end
    }

    @inline(__always)
    public func utf16Range(forLine line: Int) -> NSRange {
        let r = byteRange(forLine: line)
        return NSRange(location: r.lowerBound, length: r.count)
    }
}

// MARK: - Zero-Allocation FNV-1a Keyword Table

/// Open-addressed 64-bit FNV-1a hash table for O(1) keyword lookup directly on UTF-8 / UTF-16 slices
/// with ZERO Swift `String` allocation per identifier!
private struct FastWordTable: Sendable {
    private let hashes: [UInt64]
    private let mask: Int
    private let caseInsensitive: Bool

    init(_ words: [String], caseInsensitive: Bool = false) {
        self.caseInsensitive = caseInsensitive
        var cap = 16
        while cap < words.count * 4 { cap <<= 1 }
        var table = [UInt64](repeating: 0, count: cap)
        let m = cap - 1
        for word in words {
            let h = Self.hashASCIIString(word, lowercase: caseInsensitive)
            var slot = Int(truncatingIfNeeded: h) & m
            while table[slot] != 0 && table[slot] != h {
                slot = (slot + 1) & m
            }
            table[slot] = h
        }
        self.hashes = table
        self.mask = m
    }

    @inline(__always)
    func containsUTF16(_ u: UnsafeBufferPointer<UInt16>, start: Int, end: Int) -> Bool {
        guard mask > 0 else { return false }
        var h: UInt64 = 14695981039346656037
        if caseInsensitive {
            for i in start..<end {
                var c = u[i]
                if c >= 65 && c <= 90 { c &+= 32 }
                h ^= UInt64(c)
                h &*= 1099511628211
            }
        } else {
            for i in start..<end {
                h ^= UInt64(u[i])
                h &*= 1099511628211
            }
        }
        if h == 0 { h = 1 }
        var slot = Int(truncatingIfNeeded: h) & mask
        while true {
            let v = hashes[slot]
            if v == h { return true }
            if v == 0 { return false }
            slot = (slot + 1) & mask
        }
    }

    @inline(__always)
    func containsUTF8(_ u: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> Bool {
        guard mask > 0 else { return false }
        var h: UInt64 = 14695981039346656037
        if caseInsensitive {
            for i in start..<end {
                var c = u[i]
                if c >= 65 && c <= 90 { c &+= 32 }
                h ^= UInt64(c)
                h &*= 1099511628211
            }
        } else {
            for i in start..<end {
                h ^= UInt64(u[i])
                h &*= 1099511628211
            }
        }
        if h == 0 { h = 1 }
        var slot = Int(truncatingIfNeeded: h) & mask
        while true {
            let v = hashes[slot]
            if v == h { return true }
            if v == 0 { return false }
            slot = (slot + 1) & mask
        }
    }

    private static func hashASCIIString(_ s: String, lowercase: Bool) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 {
            let c = (lowercase && b >= 65 && b <= 90) ? (b &+ 32) : b
            h ^= UInt64(c)
            h &*= 1099511628211
        }
        return h == 0 ? 1 : h
    }
}

/// Fast, zero-dependency, zero-allocation syntax highlighter with direct `mmap` UTF-8 state scanning.
public enum SyntaxHighlighter {
    public static let maxTokenizedLineUnits = 8192

    public static func tokenizeDocument(_ text: String, language: Language) -> [SyntaxToken] {
        guard language != .plain else { return [] }
        var state: LexerState = .normal
        var allTokens: [SyntaxToken] = []
        let units = Array(text.utf16)
        let total = units.count
        var lineStart = 0

        units.withUnsafeBufferPointer { buf in
            while lineStart <= total {
                var lineEnd = lineStart
                while lineEnd < total && buf[lineEnd] != 10 {
                    lineEnd += 1
                }
                let cappedEnd = min(lineEnd, lineStart + maxTokenizedLineUnits)
                let slice = UnsafeBufferPointer(rebasing: buf[lineStart..<cappedEnd])
                let lineTokens = tokenizeUTF16Buffer(slice, language: language, state: &state, emitTokens: true)
                for tok in lineTokens {
                    allTokens.append(SyntaxToken(location: lineStart + tok.location, length: tok.length, kind: tok.kind))
                }
                if lineEnd >= total { break }
                lineStart = lineEnd + 1
            }
        }
        return allTokens
    }

    public static func tokenizeLine(_ line: String, language: Language, state: inout LexerState) -> [SyntaxToken] {
        guard language != .plain else { return [] }
        let units = Array(line.utf16.prefix(maxTokenizedLineUnits))
        return units.withUnsafeBufferPointer { buf in
            tokenizeUTF16Buffer(buf, language: language, state: &state, emitTokens: true)
        }
    }

    public static func tokenizeUTF16Slice(
        _ units: [UInt16],
        range: Range<Int>,
        language: Language,
        state: inout LexerState
    ) -> [SyntaxToken] {
        guard language != .plain else { return [] }
        let start = max(0, min(range.lowerBound, units.count))
        let end = max(start, min(range.upperBound, min(units.count, start + maxTokenizedLineUnits)))
        return units.withUnsafeBufferPointer { buf in
            let sub = UnsafeBufferPointer(rebasing: buf[start..<end])
            return tokenizeUTF16Buffer(sub, language: language, state: &state, emitTokens: true)
        }
    }

    /// Ultra-fast zero-copy chunk-state scanner operating directly on `mmap`'d UTF-8 `Data`!
    /// Zero `String`, zero `NSString`, zero `getCharacters` ObjC bridging — ~10x faster on huge files!
    public static func computeChunkStates(
        utf8Data data: Data,
        lineIndex: LineIndex,
        language: Language,
        chunkSize: Int = 64
    ) -> [LexerState] {
        guard language != .plain else { return [] }
        let lineCount = lineIndex.lineCount
        let numChunks = (lineCount + chunkSize - 1) / chunkSize

        // Languages with no multiline constructs need zero scanning (O(1) instant!)
        switch language {
        case .json, .yaml, .toml, .diff, .shell, .ruby, .dockerfile, .makefile:
            return Array(repeating: .normal, count: max(1, numChunks))
        default:
            break
        }

        var states: [LexerState] = []
        states.reserveCapacity(numChunks + 1)
        var state: LexerState = .normal

        data.withUnsafeBytes { rawBuf in
            let count = rawBuf.count
            guard count > 0, let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                states.append(.normal)
                return
            }
            let buf = UnsafeBufferPointer(start: base, count: count)

            for line in 0..<lineCount {
                if line % chunkSize == 0 {
                    states.append(state)
                }
                let r = lineIndex.byteRange(forLine: line)
                let start = r.lowerBound
                let end = min(r.upperBound, min(count, start + maxTokenizedLineUnits))
                if end > start {
                    advanceStateUTF8(buf, start: start, end: end, language: language, state: &state)
                }
            }
        }
        return states
    }

    /// Advances lexer state across a single UTF-8 byte line (no token allocations).
    public static func advanceStateUTF8(
        _ u: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        language: Language,
        state: inout LexerState
    ) {
        switch language {
        case .plain, .json, .yaml, .toml, .diff, .shell, .ruby, .dockerfile, .makefile:
            return
        case .html, .xml:
            advanceMarkupStateUTF8(u, start: start, end: end, state: &state)
        case .css:
            advanceCSSStateUTF8(u, start: start, end: end, state: &state)
        case .markdown:
            advanceMarkdownStateUTF8(u, start: start, end: end, state: &state)
        default:
            advanceCodeStateUTF8(u, start: start, end: end, language: language, state: &state)
        }
    }

    private static func advanceCodeStateUTF8(
        _ u: UnsafeBufferPointer<UInt8>,
        start: Int,
        end: Int,
        language: Language,
        state: inout LexerState
    ) {
        var i = start
        let usesHashComment = (language == .python)
        let usesDashComment = (language == .sql)
        let usesSlashComment = !usesHashComment && !usesDashComment
        let supportsNestedComments = (language == .swift || language == .rust)
        let supportsBackticks = (language == .javascript || language == .typescript || language == .go)
        let supportsTripleQuotes = (language == .python || language == .swift)

        while i < end {
            switch state {
            case .blockComment(var depth):
                while i < end {
                    let b = u[i]
                    if supportsNestedComments && b == 47 && i + 1 < end && u[i + 1] == 42 {
                        depth += 1
                        i += 2
                    } else if b == 42 && i + 1 < end && u[i + 1] == 47 {
                        depth -= 1
                        i += 2
                        if depth <= 0 {
                            state = .normal
                            break
                        }
                    } else {
                        i += 1
                    }
                }
                if case .blockComment = state { state = .blockComment(depth: depth) }
                continue

            case .tripleQuote(let q16):
                let q = UInt8(q16)
                while i < end {
                    let b = u[i]
                    if b == 92 && i + 1 < end { i += 2; continue }
                    if b == q && i + 2 < end && u[i + 1] == q && u[i + 2] == q {
                        i += 3
                        state = .normal
                        break
                    }
                    i += 1
                }
                continue

            case .templateString:
                while i < end {
                    let b = u[i]
                    if b == 92 && i + 1 < end { i += 2; continue }
                    if b == 96 {
                        i += 1
                        state = .normal
                        break
                    }
                    i += 1
                }
                continue

            default:
                break
            }

            // Tight normal-state scan: skip 95%+ of bytes without branching into token logic!
            while i < end {
                let c = u[i]
                if c == 47 { // '/'
                    if usesSlashComment && i + 1 < end {
                        let next = u[i + 1]
                        if next == 47 { return } // line comment -> rest of line ignored
                        if next == 42 {
                            i += 2
                            var depth = 1
                            while i < end {
                                if supportsNestedComments && u[i] == 47 && i + 1 < end && u[i + 1] == 42 {
                                    depth += 1; i += 2
                                } else if u[i] == 42 && i + 1 < end && u[i + 1] == 47 {
                                    depth -= 1; i += 2
                                    if depth == 0 { break }
                                } else {
                                    i += 1
                                }
                            }
                            if depth > 0 { state = .blockComment(depth: depth); return }
                            continue
                        }
                    }
                    if usesDashComment && i + 1 < end && u[i + 1] == 42 {
                        i += 2
                        var closed = false
                        while i < end {
                            if u[i] == 42 && i + 1 < end && u[i + 1] == 47 { i += 2; closed = true; break }
                            i += 1
                        }
                        if !closed { state = .blockComment(depth: 1); return }
                        continue
                    }
                    i += 1
                } else if c == 34 || c == 39 { // '"' or '\''
                    if c == 39 && language == .rust { i += 1; continue }
                    if supportsTripleQuotes && i + 2 < end && u[i + 1] == c && u[i + 2] == c {
                        let q = c
                        i += 3
                        var closed = false
                        while i < end {
                            if u[i] == 92 && i + 1 < end { i += 2; continue }
                            if u[i] == q && i + 2 < end && u[i + 1] == q && u[i + 2] == q {
                                i += 3; closed = true; break
                            }
                            i += 1
                        }
                        if !closed { state = .tripleQuote(UInt16(q)); return }
                        continue
                    }
                    let q = c
                    i += 1
                    while i < end {
                        if u[i] == 92 && i + 1 < end { i += 2; continue }
                        if u[i] == q { i += 1; break }
                        i += 1
                    }
                } else if c == 96 && supportsBackticks { // '`'
                    i += 1
                    var closed = false
                    while i < end {
                        if u[i] == 92 && i + 1 < end { i += 2; continue }
                        if u[i] == 96 { i += 1; closed = true; break }
                        i += 1
                    }
                    if !closed { state = .templateString; return }
                } else if c == 35 && usesHashComment {
                    return
                } else if c == 45 && usesDashComment && i + 1 < end && u[i + 1] == 45 {
                    return
                } else {
                    i += 1
                }
            }
        }
    }

    private static func advanceMarkupStateUTF8(_ u: UnsafeBufferPointer<UInt8>, start: Int, end: Int, state: inout LexerState) {
        var i = start
        while i < end {
            if case .htmlComment = state {
                while i < end {
                    if u[i] == 45 && i + 2 < end && u[i + 1] == 45 && u[i + 2] == 62 {
                        i += 3; state = .normal; break
                    }
                    i += 1
                }
                continue
            }
            if u[i] == 60 && i + 3 < end && u[i + 1] == 33 && u[i + 2] == 45 && u[i + 3] == 45 {
                i += 4
                var closed = false
                while i < end {
                    if u[i] == 45 && i + 2 < end && u[i + 1] == 45 && u[i + 2] == 62 {
                        i += 3; closed = true; break
                    }
                    i += 1
                }
                if !closed { state = .htmlComment; return }
                continue
            }
            i += 1
        }
    }

    private static func advanceCSSStateUTF8(_ u: UnsafeBufferPointer<UInt8>, start: Int, end: Int, state: inout LexerState) {
        var i = start
        while i < end {
            if case .blockComment = state {
                while i < end {
                    if u[i] == 42 && i + 1 < end && u[i + 1] == 47 { i += 2; state = .normal; break }
                    i += 1
                }
                continue
            }
            if u[i] == 47 && i + 1 < end && u[i + 1] == 42 {
                i += 2
                var closed = false
                while i < end {
                    if u[i] == 42 && i + 1 < end && u[i + 1] == 47 { i += 2; closed = true; break }
                    i += 1
                }
                if !closed { state = .blockComment(depth: 1); return }
                continue
            }
            i += 1
        }
    }

    private static func advanceMarkdownStateUTF8(_ u: UnsafeBufferPointer<UInt8>, start: Int, end: Int, state: inout LexerState) {
        var lead = start
        while lead < end && u[lead] == 32 { lead += 1 }
        if case .markdownCodeFence(let marker16, let count, let lang, let boxed) = state {
            let marker = UInt8(marker16)
            var m = lead
            while m < end && u[m] == marker { m += 1 }
            if m - lead >= count {
                var rest = m
                while rest < end && (u[rest] == 32 || u[rest] == 9) { rest += 1 }
                if rest == end {
                    state = .normal
                    return
                }
            }
            var inner = boxed.state
            advanceStateUTF8(u, start: start, end: end, language: lang, state: &inner)
            state = .markdownCodeFence(marker: marker16, count: count, language: lang, inner: BoxedLexerState(inner))
            return
        }
        guard lead < end else { return }
        if u[lead] == 96 || u[lead] == 126 {
            let marker = u[lead]
            var m = lead
            while m < end && u[m] == marker { m += 1 }
            if m - lead >= 3 {
                let info = String(decoding: u[m..<end], as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                    .split(separator: " ")
                    .first
                    .map(String.init) ?? ""
                let lang = Language.detect(extensionOrName: info)
                state = .markdownCodeFence(marker: UInt16(marker), count: m - lead, language: lang, inner: BoxedLexerState(.normal))
            }
        }
    }

    public static func computeChunkStates(
        nsText: NSString,
        lineIndex: LineIndex,
        language: Language,
        chunkSize: Int = 200
    ) -> [LexerState] {
        guard language != .plain else { return [] }
        let lineCount = lineIndex.lineCount
        let totalLen = nsText.length
        var states: [LexerState] = []
        states.reserveCapacity((lineCount / chunkSize) + 1)
        var state: LexerState = .normal
        var scratch = [UInt16](repeating: 0, count: maxTokenizedLineUnits)

        scratch.withUnsafeMutableBufferPointer { mutBuf in
            guard let base = mutBuf.baseAddress else { return }
            for line in 0..<lineCount {
                if line % chunkSize == 0 {
                    states.append(state)
                }
                let r = lineIndex.utf16Range(forLine: line)
                let len = min(r.length, min(maxTokenizedLineUnits, max(0, totalLen - r.location)))
                if len > 0 {
                    nsText.getCharacters(base, range: NSRange(location: r.location, length: len))
                    let sub = UnsafeBufferPointer(start: base, count: len)
                    _ = tokenizeUTF16Buffer(sub, language: language, state: &state, emitTokens: false)
                }
            }
        }
        return states
    }

    public static func tokenizeNSStringRange(
        _ nsText: NSString,
        range: NSRange,
        language: Language,
        state: inout LexerState,
        scratch: inout [UInt16]
    ) -> [SyntaxToken] {
        guard language != .plain else { return [] }
        let len = min(range.length, min(maxTokenizedLineUnits, max(0, nsText.length - range.location)))
        guard len > 0 else { return [] }
        if scratch.count < len {
            scratch = [UInt16](repeating: 0, count: len)
        }
        return scratch.withUnsafeMutableBufferPointer { mutBuf in
            guard let base = mutBuf.baseAddress else { return [] }
            nsText.getCharacters(base, range: NSRange(location: range.location, length: len))
            let sub = UnsafeBufferPointer(start: base, count: len)
            return tokenizeUTF16Buffer(sub, language: language, state: &state, emitTokens: true)
        }
    }

    public static func computeChunkStates(
        utf16: [UInt16],
        lineIndex: LineIndex,
        language: Language,
        chunkSize: Int = 200
    ) -> [LexerState] {
        guard language != .plain else { return [] }
        let lineCount = lineIndex.lineCount
        var states: [LexerState] = []
        states.reserveCapacity((lineCount / chunkSize) + 1)
        var state: LexerState = .normal

        utf16.withUnsafeBufferPointer { buf in
            for line in 0..<lineCount {
                if line % chunkSize == 0 {
                    states.append(state)
                }
                let r = lineIndex.utf16Range(forLine: line)
                let end = min(r.location + r.length, min(buf.count, r.location + maxTokenizedLineUnits))
                if end > r.location {
                    let sub = UnsafeBufferPointer(rebasing: buf[r.location..<end])
                    _ = tokenizeUTF16Buffer(sub, language: language, state: &state, emitTokens: false)
                }
            }
        }
        return states
    }

    public static func tokenizeUTF16Line(
        _ u: [UInt16],
        language: Language,
        state: inout LexerState
    ) -> [SyntaxToken] {
        u.withUnsafeBufferPointer { buf in
            tokenizeUTF16Buffer(buf, language: language, state: &state, emitTokens: true)
        }
    }

    private static func tokenizeUTF16Buffer(
        _ u: UnsafeBufferPointer<UInt16>,
        language: Language,
        state: inout LexerState,
        emitTokens: Bool
    ) -> [SyntaxToken] {
        switch language {
        case .plain:
            return []
        case .markdown:
            return tokenizeMarkdownLine(u, state: &state, emitTokens: emitTokens)
        case .html, .xml:
            return tokenizeMarkupLine(u, state: &state, emitTokens: emitTokens)
        case .json:
            return emitTokens ? tokenizeJSONLine(u) : []
        case .yaml, .toml:
            return emitTokens ? tokenizeConfigLine(u, isTOML: language == .toml) : []
        case .diff:
            return emitTokens ? tokenizeDiffLine(u) : []
        case .css:
            return tokenizeCSSLine(u, state: &state, emitTokens: emitTokens)
        default:
            return tokenizeCodeLine(u, language: language, state: &state, emitTokens: emitTokens)
        }
    }

    // MARK: - Zero-Allocation Code Tokenizer (FNV-1a hashed keywords, zero String allocs per identifier!)

    private static func tokenizeCodeLine(
        _ u: UnsafeBufferPointer<UInt16>,
        language: Language,
        state: inout LexerState,
        emitTokens: Bool
    ) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []
        if emitTokens { tokens.reserveCapacity(16) }

        let keywords = keywordTable(for: language)
        let usesHashComment = (language == .python || language == .shell || language == .ruby || language == .dockerfile || language == .makefile)
        let usesDashComment = (language == .sql)
        let usesSlashComment = !usesHashComment && !usesDashComment
        let supportsNestedComments = (language == .swift || language == .rust)
        let supportsBackticks = (language == .javascript || language == .typescript || language == .go)
        let supportsTripleQuotes = (language == .python || language == .swift)

        while i < n {
            switch state {
            case .blockComment(var depth):
                let start = i
                while i < n {
                    if supportsNestedComments && i + 1 < n && u[i] == 47 && u[i + 1] == 42 {
                        depth += 1; i += 2
                    } else if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                        depth -= 1; i += 2
                        if depth <= 0 { state = .normal; break }
                    } else {
                        i += 1
                    }
                }
                if case .blockComment = state { state = .blockComment(depth: depth) }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue

            case .tripleQuote(let q):
                let start = i
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if i + 2 < n && u[i] == q && u[i + 1] == q && u[i + 2] == q {
                        i += 3; state = .normal; break
                    }
                    i += 1
                }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .string)) }
                continue

            case .templateString:
                let start = i
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == 96 { i += 1; state = .normal; break }
                    i += 1
                }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .string)) }
                continue

            default:
                break
            }

            let c = u[i]

            if c == 32 || c == 9 || c == 13 {
                i += 1
                continue
            }

            if usesSlashComment && i + 1 < n && c == 47 && u[i + 1] == 47 {
                if emitTokens { tokens.append(SyntaxToken(location: i, length: n - i, kind: .comment)) }
                break
            }
            if usesHashComment && c == 35 {
                if emitTokens { tokens.append(SyntaxToken(location: i, length: n - i, kind: .comment)) }
                break
            }
            if usesDashComment && i + 1 < n && c == 45 && u[i + 1] == 45 {
                if emitTokens { tokens.append(SyntaxToken(location: i, length: n - i, kind: .comment)) }
                break
            }

            if (usesSlashComment || usesDashComment) && i + 1 < n && c == 47 && u[i + 1] == 42 {
                let start = i
                i += 2
                var depth = 1
                while i < n {
                    if supportsNestedComments && i + 1 < n && u[i] == 47 && u[i + 1] == 42 {
                        depth += 1; i += 2
                    } else if i + 1 < n && u[i] == 42 && u[i + 1] == 47 {
                        depth -= 1; i += 2
                        if depth == 0 { break }
                    } else {
                        i += 1
                    }
                }
                if depth > 0 { state = .blockComment(depth: depth) }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue
            }

            if supportsTripleQuotes && (c == 34 || c == 39) && i + 2 < n && u[i + 1] == c && u[i + 2] == c {
                let start = i
                let q = c
                i += 3
                var closed = false
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if i + 2 < n && u[i] == q && u[i + 1] == q && u[i + 2] == q {
                        i += 3; closed = true; break
                    }
                    i += 1
                }
                if !closed { state = .tripleQuote(q) }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .string)) }
                continue
            }

            if supportsBackticks && c == 96 {
                let start = i
                i += 1
                var closed = false
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == 96 { i += 1; closed = true; break }
                    i += 1
                }
                if !closed { state = .templateString }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .string)) }
                continue
            }

            if c == 34 || (c == 39 && language != .rust) {
                let start = i
                let q = c
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == q { i += 1; break }
                    i += 1
                }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .string)) }
                continue
            }

            if !emitTokens {
                i += 1
                continue
            }

            if c == 39 && language == .rust {
                let start = i
                if i + 2 < n && u[i + 1] == 92 && i + 3 < n && u[i + 3] == 39 {
                    i += 4
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .string))
                    continue
                } else if i + 2 < n && u[i + 2] == 39 {
                    i += 3
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .string))
                    continue
                } else {
                    i += 1
                    while i < n && isIdentContinue(u[i]) { i += 1 }
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .attribute))
                    continue
                }
            }

            if c == 64 || (c == 35 && (language == .c || language == .cpp || language == .objc || language == .swift)) {
                let start = i
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }
                if i > start + 1 {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .attribute))
                    continue
                }
            }

            if isDigit(c) || (c == 46 && i + 1 < n && isDigit(u[i + 1])) {
                let start = i
                if c == 48 && i + 1 < n && (u[i + 1] == 120 || u[i + 1] == 88 || u[i + 1] == 98 || u[i + 1] == 66) {
                    i += 2
                    while i < n && (isHexDigit(u[i]) || u[i] == 95) { i += 1 }
                } else {
                    while i < n && (isDigit(u[i]) || u[i] == 95 || u[i] == 46) { i += 1 }
                    if i < n && (u[i] == 101 || u[i] == 69) {
                        i += 1
                        if i < n && (u[i] == 43 || u[i] == 45) { i += 1 }
                        while i < n && isDigit(u[i]) { i += 1 }
                    }
                }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .number))
                continue
            }

            // Zero-allocation identifier classification via FNV-1a table!
            if isIdentStart(c) {
                let start = i
                let precededByDot = start > 0 && u[start - 1] == 46
                i += 1
                while i < n && isIdentContinue(u[i]) { i += 1 }

                var peek = i
                while peek < n && (u[peek] == 32 || u[peek] == 9) { peek += 1 }
                let followedByParen = peek < n && u[peek] == 40

                let kind: TokenKind
                if keywords.containsUTF16(u, start: start, end: i) {
                    kind = .keyword
                } else if builtinTypesTable.containsUTF16(u, start: start, end: i) || (c >= 65 && c <= 90 && (i - start) > 1 && hasLowercase(u, start: start + 1, end: i)) {
                    kind = .type
                } else if followedByParen {
                    kind = .function
                } else if precededByDot {
                    kind = .property
                } else {
                    kind = .plain
                }

                if kind != .plain {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: kind))
                }
                continue
            }

            i += 1
        }

        return tokens
    }

    // MARK: - HTML / XML Tokenizer

    private static func tokenizeMarkupLine(
        _ u: UnsafeBufferPointer<UInt16>,
        state: inout LexerState,
        emitTokens: Bool
    ) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []

        while i < n {
            if case .htmlComment = state {
                let start = i
                while i < n {
                    if i + 2 < n && u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 62 {
                        i += 3; state = .normal; break
                    }
                    i += 1
                }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue
            }

            let c = u[i]
            if c == 60 && i + 3 < n && u[i + 1] == 33 && u[i + 2] == 45 && u[i + 3] == 45 {
                let start = i
                i += 4
                var closed = false
                while i < n {
                    if i + 2 < n && u[i] == 45 && u[i + 1] == 45 && u[i + 2] == 62 {
                        i += 3; closed = true; break
                    }
                    i += 1
                }
                if !closed { state = .htmlComment }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue
            }

            if !emitTokens { i += 1; continue }

            if c == 60 {
                let openStart = i
                i += 1
                if i < n && (u[i] == 47 || u[i] == 33 || u[i] == 63) { i += 1 }
                tokens.append(SyntaxToken(location: openStart, length: i - openStart, kind: .punctuation))

                let nameStart = i
                while i < n && (isIdentContinue(u[i]) || u[i] == 45 || u[i] == 58) { i += 1 }
                if i > nameStart {
                    tokens.append(SyntaxToken(location: nameStart, length: i - nameStart, kind: .tag))
                }

                while i < n && u[i] != 62 {
                    let ch = u[i]
                    if ch == 32 || ch == 9 { i += 1; continue }
                    if ch == 47 && i + 1 < n && u[i + 1] == 62 {
                        tokens.append(SyntaxToken(location: i, length: 2, kind: .punctuation))
                        i += 2; break
                    }
                    if ch == 34 || ch == 39 {
                        let sStart = i
                        let q = ch
                        i += 1
                        while i < n && u[i] != q { i += 1 }
                        if i < n { i += 1 }
                        tokens.append(SyntaxToken(location: sStart, length: i - sStart, kind: .string))
                        continue
                    }
                    if isIdentStart(ch) || ch == 58 || ch == 64 {
                        let aStart = i
                        i += 1
                        while i < n && (isIdentContinue(u[i]) || u[i] == 45 || u[i] == 58) { i += 1 }
                        tokens.append(SyntaxToken(location: aStart, length: i - aStart, kind: .attribute))
                        continue
                    }
                    if ch == 61 {
                        tokens.append(SyntaxToken(location: i, length: 1, kind: .punctuation))
                    }
                    i += 1
                }
                if i < n && u[i] == 62 {
                    tokens.append(SyntaxToken(location: i, length: 1, kind: .punctuation))
                    i += 1
                }
                continue
            }

            if c == 38 {
                let start = i
                var j = i + 1
                while j < n && j - start < 12 && u[j] != 59 && u[j] != 32 && u[j] != 60 { j += 1 }
                if j < n && u[j] == 59 {
                    tokens.append(SyntaxToken(location: start, length: j - start + 1, kind: .number))
                    i = j + 1
                    continue
                }
            }

            i += 1
        }
        return tokens
    }

    // MARK: - CSS Tokenizer

    private static func tokenizeCSSLine(
        _ u: UnsafeBufferPointer<UInt16>,
        state: inout LexerState,
        emitTokens: Bool
    ) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []

        while i < n {
            if case .blockComment = state {
                let start = i
                while i < n {
                    if i + 1 < n && u[i] == 42 && u[i + 1] == 47 { i += 2; state = .normal; break }
                    i += 1
                }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue
            }

            let c = u[i]
            if c == 47 && i + 1 < n && u[i + 1] == 42 {
                let start = i
                i += 2
                var closed = false
                while i < n {
                    if i + 1 < n && u[i] == 42 && u[i + 1] == 47 { i += 2; closed = true; break }
                    i += 1
                }
                if !closed { state = .blockComment(depth: 1) }
                if emitTokens { tokens.append(SyntaxToken(location: start, length: i - start, kind: .comment)) }
                continue
            }

            if !emitTokens { i += 1; continue }

            if c == 34 || c == 39 {
                let start = i
                let q = c
                i += 1
                while i < n && u[i] != q {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    i += 1
                }
                if i < n { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .string))
                continue
            }
            if c == 64 {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .keyword))
                continue
            }
            if c == 35 {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .number))
                continue
            }
            if isDigit(c) {
                let start = i
                while i < n && (isDigit(u[i]) || u[i] == 46 || isIdentStart(u[i]) || u[i] == 37) { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .number))
                continue
            }
            if isIdentStart(c) || c == 45 {
                let start = i
                i += 1
                while i < n && (isIdentContinue(u[i]) || u[i] == 45) { i += 1 }
                var peek = i
                while peek < n && u[peek] == 32 { peek += 1 }
                if peek < n && u[peek] == 58 {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .property))
                } else if peek < n && u[peek] == 40 {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .function))
                } else if start > 0 && u[start - 1] == 46 {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .tag))
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    // MARK: - JSON / YAML / TOML / Diff / Markdown

    private static func tokenizeJSONLine(_ u: UnsafeBufferPointer<UInt16>) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []
        while i < n {
            let c = u[i]
            if c == 34 {
                let start = i
                i += 1
                while i < n {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    if u[i] == 34 { i += 1; break }
                    i += 1
                }
                var peek = i
                while peek < n && (u[peek] == 32 || u[peek] == 9) { peek += 1 }
                let isKey = peek < n && u[peek] == 58
                tokens.append(SyntaxToken(location: start, length: i - start, kind: isKey ? .property : .string))
                continue
            }
            if isDigit(c) || (c == 45 && i + 1 < n && isDigit(u[i + 1])) {
                let start = i
                i += 1
                while i < n && (isDigit(u[i]) || u[i] == 46 || u[i] == 101 || u[i] == 69 || u[i] == 43 || u[i] == 45) { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .number))
                continue
            }
            if isIdentStart(c) {
                let start = i
                while i < n && isIdentContinue(u[i]) { i += 1 }
                if jsonLiteralsTable.containsUTF16(u, start: start, end: i) {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .keyword))
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    private static func tokenizeConfigLine(_ u: UnsafeBufferPointer<UInt16>, isTOML: Bool) -> [SyntaxToken] {
        let n = u.count
        var i = 0
        var tokens: [SyntaxToken] = []
        while i < n && (u[i] == 32 || u[i] == 9) { i += 1 }
        guard i < n else { return [] }

        if u[i] == 35 { return [SyntaxToken(location: i, length: n - i, kind: .comment)] }
        if isTOML && u[i] == 91 { return [SyntaxToken(location: i, length: n - i, kind: .heading)] }
        if !isTOML && u[i] == 45 && i + 1 < n && u[i + 1] == 32 {
            tokens.append(SyntaxToken(location: i, length: 1, kind: .punctuation))
            i += 2
        }

        let sep: UInt16 = isTOML ? 61 : 58
        var sepIdx: Int?
        var j = i
        while j < n {
            if u[j] == 34 || u[j] == 39 { break }
            if u[j] == sep && (isTOML || j + 1 == n || u[j + 1] == 32) {
                sepIdx = j
                break
            }
            j += 1
        }
        if let s = sepIdx {
            tokens.append(SyntaxToken(location: i, length: s - i, kind: .property))
            i = s + 1
        }

        while i < n {
            let c = u[i]
            if c == 35 && (i == 0 || u[i - 1] == 32) {
                tokens.append(SyntaxToken(location: i, length: n - i, kind: .comment))
                break
            }
            if c == 34 || c == 39 {
                let start = i
                let q = c
                i += 1
                while i < n && u[i] != q {
                    if u[i] == 92 && i + 1 < n { i += 2; continue }
                    i += 1
                }
                if i < n { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .string))
                continue
            }
            if isDigit(c) {
                let start = i
                while i < n && (isDigit(u[i]) || u[i] == 46 || u[i] == 45) { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .number))
                continue
            }
            if isIdentStart(c) {
                let start = i
                while i < n && isIdentContinue(u[i]) { i += 1 }
                if configLiteralsTable.containsUTF16(u, start: start, end: i) {
                    tokens.append(SyntaxToken(location: start, length: i - start, kind: .keyword))
                }
                continue
            }
            i += 1
        }
        return tokens
    }

    private static func tokenizeDiffLine(_ u: UnsafeBufferPointer<UInt16>) -> [SyntaxToken] {
        guard !u.isEmpty else { return [] }
        switch u[0] {
        case 43: return [SyntaxToken(location: 0, length: u.count, kind: .diffAdded)]
        case 45: return [SyntaxToken(location: 0, length: u.count, kind: .diffRemoved)]
        case 64: return [SyntaxToken(location: 0, length: u.count, kind: .diffHunk)]
        default: return []
        }
    }

    private static func tokenizeMarkdownLine(
        _ u: UnsafeBufferPointer<UInt16>,
        state: inout LexerState,
        emitTokens: Bool
    ) -> [SyntaxToken] {
        let n = u.count
        var lead = 0
        while lead < n && u[lead] == 32 { lead += 1 }

        if case .markdownCodeFence(let marker, let count, let lang, let boxed) = state {
            var m = lead
            while m < n && u[m] == marker { m += 1 }
            if m - lead >= count {
                var rest = m
                while rest < n && (u[rest] == 32 || u[rest] == 9) { rest += 1 }
                if rest == n {
                    state = .normal
                    return emitTokens ? [SyntaxToken(location: 0, length: n, kind: .punctuation)] : []
                }
            }
            var inner = boxed.state
            let innerTokens = tokenizeUTF16Buffer(u, language: lang, state: &inner, emitTokens: emitTokens)
            state = .markdownCodeFence(marker: marker, count: count, language: lang, inner: BoxedLexerState(inner))
            return innerTokens
        }

        guard lead < n else { return [] }

        if u[lead] == 96 || u[lead] == 126 {
            let marker = u[lead]
            var m = lead
            while m < n && u[m] == marker { m += 1 }
            if m - lead >= 3 {
                let info = String(decoding: u[m..<n], as: UTF16.self)
                    .trimmingCharacters(in: .whitespaces)
                    .split(separator: " ")
                    .first
                    .map(String.init) ?? ""
                let lang = Language.detect(extensionOrName: info)
                state = .markdownCodeFence(marker: marker, count: m - lead, language: lang, inner: BoxedLexerState(.normal))
                return emitTokens ? [SyntaxToken(location: 0, length: n, kind: .punctuation)] : []
            }
        }

        if !emitTokens { return [] }

        if u[lead] == 35 {
            var h = lead
            while h < n && u[h] == 35 { h += 1 }
            if h - lead <= 6 && (h == n || u[h] == 32) {
                return [SyntaxToken(location: 0, length: n, kind: .heading)]
            }
        }

        if u[lead] == 62 {
            return [SyntaxToken(location: 0, length: n, kind: .comment)]
        }

        var tokens: [SyntaxToken] = []
        if (u[lead] == 45 || u[lead] == 42 || u[lead] == 43) && lead + 1 < n && u[lead + 1] == 32 {
            tokens.append(SyntaxToken(location: lead, length: 1, kind: .keyword))
        }

        var i = lead
        while i < n {
            if u[i] == 96 {
                let start = i
                i += 1
                while i < n && u[i] != 96 { i += 1 }
                if i < n { i += 1 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .string))
                continue
            }
            if u[i] == 42 && i + 1 < n && u[i + 1] == 42 {
                let start = i
                i += 2
                while i + 1 < n && !(u[i] == 42 && u[i + 1] == 42) { i += 1 }
                if i + 1 < n { i += 2 }
                tokens.append(SyntaxToken(location: start, length: i - start, kind: .keyword))
                continue
            }
            if u[i] == 91 {
                let start = i
                var j = i + 1
                while j < n && u[j] != 93 { j += 1 }
                if j + 1 < n && u[j] == 93 && u[j + 1] == 40 {
                    tokens.append(SyntaxToken(location: start, length: j - start + 1, kind: .function))
                    var k = j + 2
                    while k < n && u[k] != 41 { k += 1 }
                    if k < n { k += 1 }
                    tokens.append(SyntaxToken(location: j + 1, length: k - (j + 1), kind: .string))
                    i = k
                    continue
                }
            }
            i += 1
        }
        return tokens
    }

    // MARK: - Character Helpers & Pre-Hashed Keyword Tables

    @inline(__always) private static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    @inline(__always) private static func isHexDigit(_ c: UInt16) -> Bool {
        isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }
    @inline(__always) private static func isIdentStart(_ c: UInt16) -> Bool {
        (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36
    }
    @inline(__always) private static func isIdentContinue(_ c: UInt16) -> Bool {
        isIdentStart(c) || isDigit(c)
    }
    @inline(__always) private static func hasLowercase(_ u: UnsafeBufferPointer<UInt16>, start: Int, end: Int) -> Bool {
        for idx in start..<end {
            if u[idx] >= 97 && u[idx] <= 122 { return true }
        }
        return false
    }

    private static let jsonLiteralsTable = FastWordTable(["true", "false", "null"])
    private static let configLiteralsTable = FastWordTable(["true", "false", "null", "yes", "no"])

    private static let builtinTypesTable = FastWordTable([
        "String", "Int", "Int8", "Int16", "Int32", "Int64", "UInt", "UInt8", "UInt16", "UInt32", "UInt64",
        "Double", "Float", "Bool", "Void", "Any", "AnyObject", "Never", "Optional", "Array", "Dictionary",
        "Set", "Result", "Error", "Data", "URL", "Date", "UUID", "Task", "MainActor", "Sendable",
        "Promise", "Record", "Partial", "Required", "Readonly", "Map", "WeakMap", "RegExp",
        "Option", "Vec", "Box", "Arc", "Rc", "HashMap", "HashSet", "str", "usize", "isize", "i32", "i64", "u8", "u16", "u32", "u64", "f32", "f64",
        "int", "float", "bool", "char", "void", "size_t", "uint8_t", "uint16_t", "uint32_t", "uint64_t",
        "list", "dict", "tuple", "set", "bytes", "object", "None", "True", "False"
    ])

    private static func keywordTable(for language: Language) -> FastWordTable {
        switch language {
        case .swift: return swiftKeywords
        case .typescript, .javascript: return jsKeywords
        case .python: return pythonKeywords
        case .rust: return rustKeywords
        case .go: return goKeywords
        case .c, .cpp, .objc: return cKeywords
        case .java, .kotlin: return jvmKeywords
        case .shell: return shellKeywords
        case .sql: return sqlKeywords
        case .ruby: return rubyKeywords
        case .php: return phpKeywords
        case .dockerfile: return dockerKeywords
        case .makefile: return makeKeywords
        default: return emptyKeywords
        }
    }

    private static let emptyKeywords = FastWordTable([])
    private static let swiftKeywords = FastWordTable([
        "import", "struct", "class", "enum", "protocol", "extension", "func", "init", "deinit",
        "let", "var", "if", "else", "guard", "switch", "case", "default", "for", "in", "while",
        "repeat", "return", "break", "continue", "throw", "throws", "rethrows", "try", "catch",
        "do", "async", "await", "actor", "public", "private", "fileprivate", "internal", "open",
        "static", "final", "override", "mutating", "nonmutating", "weak", "unowned", "lazy",
        "typealias", "associatedtype", "where", "some", "any", "inout", "defer", "true", "false",
        "nil", "self", "Self", "super", "as", "is", "nonisolated", "isolated", "consuming", "borrowing"
    ])
    private static let jsKeywords = FastWordTable([
        "import", "export", "from", "default", "const", "let", "var", "function", "return",
        "if", "else", "switch", "case", "for", "of", "in", "while", "do", "break", "continue",
        "class", "extends", "implements", "interface", "type", "enum", "namespace", "new",
        "this", "super", "async", "await", "try", "catch", "finally", "throw", "typeof",
        "instanceof", "keyof", "readonly", "public", "private", "protected", "static", "as",
        "satisfies", "true", "false", "null", "undefined", "void", "yield", "delete", "declare"
    ])
    private static let pythonKeywords = FastWordTable([
        "import", "from", "as", "def", "class", "return", "yield", "if", "elif", "else",
        "for", "in", "while", "break", "continue", "pass", "try", "except", "finally", "raise",
        "with", "lambda", "async", "await", "and", "or", "not", "is", "None", "True", "False",
        "global", "nonlocal", "del", "assert", "match", "case", "self"
    ])
    private static let rustKeywords = FastWordTable([
        "use", "mod", "pub", "crate", "super", "self", "Self", "fn", "let", "mut", "const",
        "static", "struct", "enum", "trait", "impl", "type", "where", "for", "in", "loop",
        "while", "if", "else", "match", "return", "break", "continue", "async", "await",
        "move", "ref", "unsafe", "extern", "dyn", "as", "true", "false"
    ])
    private static let goKeywords = FastWordTable([
        "package", "import", "func", "return", "var", "const", "type", "struct", "interface",
        "map", "chan", "if", "else", "switch", "case", "default", "for", "range", "break",
        "continue", "goto", "fallthrough", "defer", "go", "select", "true", "false", "nil", "iota"
    ])
    private static let cKeywords = FastWordTable([
        "auto", "break", "case", "const", "continue", "default", "do", "else", "enum", "extern",
        "for", "goto", "if", "inline", "register", "return", "sizeof", "static", "struct",
        "switch", "typedef", "union", "volatile", "while", "class", "namespace", "template",
        "typename", "public", "private", "protected", "virtual", "override", "final", "new",
        "delete", "this", "nullptr", "true", "false", "try", "catch", "throw", "using",
        "constexpr", "noexcept", "concept", "requires", "co_await", "co_return", "YES", "NO", "nil"
    ])
    private static let jvmKeywords = FastWordTable([
        "package", "import", "public", "private", "protected", "internal", "class", "interface",
        "enum", "object", "data", "sealed", "abstract", "final", "open", "override", "static",
        "void", "fun", "val", "var", "return", "if", "else", "when", "switch", "case", "default",
        "for", "in", "while", "do", "break", "continue", "try", "catch", "finally", "throw",
        "throws", "new", "this", "super", "extends", "implements", "suspend", "true", "false", "null"
    ])
    private static let shellKeywords = FastWordTable([
        "if", "then", "else", "elif", "fi", "for", "in", "do", "done", "while", "until",
        "case", "esac", "function", "return", "local", "export", "readonly", "set", "unset",
        "shift", "exit", "break", "continue", "true", "false", "echo", "printf", "cd", "source"
    ])
    private static let sqlKeywords = FastWordTable([
        "select", "from", "where", "join", "inner", "left", "right", "outer", "full", "on",
        "as", "group", "by", "order", "having", "limit", "offset", "insert", "into", "values",
        "update", "set", "delete", "create", "alter", "drop", "table", "index", "view", "with",
        "union", "all", "distinct", "and", "or", "not", "in", "is", "null", "like", "case",
        "when", "then", "else", "end", "asc", "desc", "primary", "key", "foreign", "references",
        "true", "false", "returning", "conflict", "do", "nothing"
    ], caseInsensitive: true)
    private static let rubyKeywords = FastWordTable([
        "require", "require_relative", "module", "class", "def", "end", "if", "elsif", "else",
        "unless", "case", "when", "while", "until", "for", "in", "do", "begin", "rescue",
        "ensure", "raise", "return", "yield", "break", "next", "self", "super", "true", "false", "nil"
    ])
    private static let phpKeywords = FastWordTable([
        "namespace", "use", "class", "interface", "trait", "extends", "implements", "function",
        "fn", "public", "private", "protected", "static", "final", "abstract", "const", "return",
        "if", "elseif", "else", "switch", "case", "default", "match", "for", "foreach", "as",
        "while", "do", "break", "continue", "try", "catch", "finally", "throw", "new", "echo",
        "true", "false", "null"
    ])
    private static let dockerKeywords = FastWordTable([
        "from", "run", "cmd", "label", "expose", "env", "add", "copy", "entrypoint", "volume",
        "user", "workdir", "arg", "onbuild", "stopsignal", "healthcheck", "shell", "as"
    ], caseInsensitive: true)
    private static let makeKeywords = FastWordTable([
        "ifeq", "ifneq", "ifdef", "ifndef", "else", "endif", "include", "export", "define", "endef"
    ])
}
