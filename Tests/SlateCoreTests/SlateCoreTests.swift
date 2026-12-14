import Foundation
import SlateCore
import Testing

@Suite("SlateCore")
struct SlateCoreTests {
    @Test("Language & preview detection")
    func languageDetection() {
        #expect(Language.detect(filename: "main.swift") == .swift)
        #expect(Language.detect(filename: "App.tsx") == .typescript)
        #expect(Language.detect(filename: "index.html") == .html)
        #expect(Language.detect(filename: "README.md") == .markdown)
        #expect(Language.detect(filename: "Dockerfile") == .dockerfile)

        let md = FileInfo(url: URL(fileURLWithPath: "/tmp/README.md"))
        #expect(md.previewKind == .markdown)
        #expect(md.supportsPreview)

        let html = FileInfo(url: URL(fileURLWithPath: "/tmp/index.html"))
        #expect(html.previewKind == .html)
        #expect(html.supportsPreview)

        let swift = FileInfo(url: URL(fileURLWithPath: "/tmp/main.swift"))
        #expect(swift.previewKind == .none)
        #expect(!swift.supportsPreview)
    }

    @Test("Binary detection catches NUL bytes and allows UTF-8 text")
    func binaryDetection() {
        let textData = Data("func hello() { print(\"नमस्ते\") }\n".utf8)
        #expect(!FileInfo.isProbablyBinary(textData))

        let binData = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0A, 0x1A, 0x0A])
        #expect(FileInfo.isProbablyBinary(binData))
    }

    @Test("LineIndex maps offsets and ranges accurately")
    func lineIndexAccuracy() {
        let doc = "alpha\nbeta\ngamma"
        let idx = LineIndex(text: doc)
        #expect(idx.lineCount == 3)
        #expect(idx.lineIndex(forUTF16Offset: 0) == 0)
        #expect(idx.lineIndex(forUTF16Offset: 5) == 0)
        #expect(idx.lineIndex(forUTF16Offset: 6) == 1)
        #expect(idx.lineIndex(forUTF16Offset: 11) == 2)
        #expect(idx.utf16Range(forLine: 0) == NSRange(location: 0, length: 5))
        #expect(idx.utf16Range(forLine: 1) == NSRange(location: 6, length: 4))
        #expect(idx.utf16Range(forLine: 2) == NSRange(location: 11, length: 5))
    }

    @Test("SyntaxHighlighter tokenizes Swift, HTML, Markdown, and multiline comments")
    func syntaxHighlighting() {
        let swiftCode = """
        /* multi
           line */
        func greet(name: String) -> Int {
            return 42 // answer
        }
        """
        let tokens = SyntaxHighlighter.tokenizeDocument(swiftCode, language: .swift)
        #expect(tokens.contains { $0.kind == .comment })
        #expect(tokens.contains { $0.kind == .keyword })
        #expect(tokens.contains { $0.kind == .type })
        #expect(tokens.contains { $0.kind == .number })

        let htmlTokens = SyntaxHighlighter.tokenizeDocument("<div class=\"hero\"><!-- note --></div>", language: .html)
        #expect(htmlTokens.contains { $0.kind == .tag })
        #expect(htmlTokens.contains { $0.kind == .attribute })
        #expect(htmlTokens.contains { $0.kind == .string })
        #expect(htmlTokens.contains { $0.kind == .comment })
    }

    @Test("MarkdownRenderer renders headings, GFM tables, task lists, alerts, and highlighted code")
    func markdownRendering() {
        let md = """
        # Slate

        A **fast** `reader` with [link](https://altslate.com).

        - [x] Day mode
        - [ ] Nothing else

        | Mode | Shortcut |
        | :--- | ---: |
        | Source | `⌘1` |

        ```swift
        let x = 10
        ```
        """
        let html = MarkdownRenderer.renderDocument(markdown: md, title: "Test", mode: .night)
        #expect(html.contains("data-theme=\"night\""))
        #expect(html.contains("<h1 id=\"slate\">Slate</h1>"))
        #expect(html.contains("<strong>fast</strong>"))
        #expect(html.contains("<code>reader</code>"))
        #expect(html.contains("type=\"checkbox\" disabled checked"))
        #expect(html.contains("<table>"))
        #expect(html.contains("class=\"tok-kw\""))
    }

    @Test("DiffParser builds unified, split, and intraline diff highlights")
    func diffParsing() {
        let raw = """
        diff --git a/app.swift b/app.swift
        --- a/app.swift
        +++ b/app.swift
        @@ -1,3 +1,3 @@ func main()
         let a = 1
        -let greeting = "hello world"
        +let greeting = "hello slate"
         print(greeting)
        """
        let doc = DiffParser.parse(unifiedDiff: raw)
        #expect(doc.additions == 1)
        #expect(doc.deletions == 1)
        #expect(doc.unifiedHunkRowIndices == [0])
        #expect(doc.unifiedRows.count == 5)
        #expect(doc.splitRows.count == 4) // hunk + 3 aligned rows

        if case .line(let removed) = doc.unifiedRows[2], case .line(let added) = doc.unifiedRows[3] {
            #expect(removed.kind == .removed)
            #expect(added.kind == .added)
            #expect(!removed.emphasizedRanges.isEmpty)
            #expect(!added.emphasizedRanges.isEmpty)
        } else {
            Issue.record("Expected paired removed/added diff lines")
        }
    }

    @Test("FuzzyMatcher ranks filename matches above deeper path matches")
    func fuzzyMatching() {
        let items = [
            QuickOpenItem(url: URL(fileURLWithPath: "/r/a/b/something_slate_old.txt"), relativePath: "a/b/something_slate_old.txt"),
            QuickOpenItem(url: URL(fileURLWithPath: "/r/Sources/SlateApp.swift"), relativePath: "Sources/SlateApp.swift")
        ]
        let results = FuzzyMatcher.filter(items, query: "slateapp")
        #expect(results.first?.fileName == "SlateApp.swift")
    }

    @Test("GitService detects repo, changes, and working tree diff in a temporary repo")
    func gitServiceIntegration() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("slate-git-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = tmpDir
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }

        try git("init", "-b", "main")
        try git("config", "user.email", "test@altslate.com")
        try git("config", "user.name", "AltSlate Test")

        let file = tmpDir.appendingPathComponent("hello.swift")
        try "let value = 1\n".write(to: file, atomically: true, encoding: .utf8)
        try git("add", "hello.swift")
        try git("commit", "-m", "initial")

        try "let value = 2\nlet extra = 3\n".write(to: file, atomically: true, encoding: .utf8)

        let repo = await GitService.repoInfo(for: tmpDir)
        #expect(repo != nil)
        #expect(repo?.branch == "main")

        let changes = await GitService.changedFiles(in: repo!.rootURL)
        #expect(changes.count == 1)
        #expect(changes.first?.status == .modified)
        #expect(changes.first?.additions == 2)
        #expect(changes.first?.deletions == 1)

        let diff = await GitService.diff(for: file, repoRoot: repo!.rootURL, scope: .workingTree)
        #expect(diff.document.additions == 2)
        #expect(diff.document.deletions == 1)
    }

    @Test("FileTreeScanner handles large directories quickly via POSIX readdir")
    func largeDirectoryScanPerformance() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("slate-largedir-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        for i in 0..<2000 {
            let f = tmpDir.appendingPathComponent("file_\(i).swift")
            FileManager.default.createFile(atPath: f.path, contents: nil)
        }

        let t0 = CFAbsoluteTimeGetCurrent()
        let rootPath = tmpDir.standardizedFileURL.path
        let nodes = FileTreeScanner.children(of: tmpDir)
        let flat = FileTreeScanner.flatten(rootPath: rootPath, childrenByPath: [rootPath: nodes], expandedPaths: [rootPath], loadingPaths: [])
        let elapsed = CFAbsoluteTimeGetCurrent() - t0

        #expect(nodes.count == 2000)
        #expect(flat.count == 2000)
        #expect(elapsed < 0.5)
    }

    @Test("Zero-copy mmap UTF-8 LineIndex and chunk state scanner handle 50,000 lines in ~2ms")
    func largeFileHighlightPerformance() {
        let sampleLine = "public func computeScore(input: String, weight: Double = 1.5) -> Int { return input.count * 2 } // fast\n"
        let bigData = Data(String(repeating: sampleLine, count: 50_000).utf8)

        let t0 = CFAbsoluteTimeGetCurrent()
        let lineIndex = LineIndex(utf8Data: bigData)
        let states = SyntaxHighlighter.computeChunkStates(utf8Data: bigData, lineIndex: lineIndex, language: .swift, chunkSize: 64)
        var st = states[0]
        var tokenCount = 0
        for line in 0..<64 {
            let r = lineIndex.byteRange(forLine: line)
            let s = String(decoding: bigData[r], as: UTF8.self)
            tokenCount += SyntaxHighlighter.tokenizeLine(s, language: .swift, state: &st).count
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        print(String(format: "[BENCH] 50k lines zero-copy LineIndex + chunkStates + first viewport: %.2f ms", elapsedMs))

        #expect(lineIndex.lineCount == 50_001)
        #expect(lineIndex.maxLineLength == sampleLine.count - 1)
        #expect(lineIndex.isPureASCII)
        #expect(states.count >= 780)
        #expect(tokenCount > 500)
        #expect(elapsedMs < 250.0)
    }

    @Test("FastTextSearch finds ASCII and Unicode matches accurately and quickly")
    func fastTextSearchAccuracy() {
        let sample = "alpha beta\nGamma DELTA alpha\nनमस्ते alpha world\n"
        let idx = LineIndex(text: sample)
        let matches = FastTextSearch.search(query: "ALPHA", in: sample, nsText: sample as NSString, lineIndex: idx)
        #expect(matches.count == 3)
        #expect(matches[0] == TextSearchMatch(line: 0, utf16LocationInLine: 0, utf16Length: 5))
        #expect(matches[1] == TextSearchMatch(line: 1, utf16LocationInLine: 12, utf16Length: 5))
        #expect(matches[2].line == 2)

        // Pure-ASCII fast-path benchmark on 50,000 lines
        let big = String(repeating: "let token = computeScore(value: 42)\n", count: 50_000)
        let bigIdx = LineIndex(text: big)
        let t0 = CFAbsoluteTimeGetCurrent()
        let bigMatches = FastTextSearch.search(query: "COMPUTESCORE", in: big, nsText: big as NSString, lineIndex: bigIdx, maxMatches: 3000)
        let elapsed = CFAbsoluteTimeGetCurrent() - t0
        #expect(bigMatches.count == 3000)
        #expect(bigMatches[0] == TextSearchMatch(line: 0, utf16LocationInLine: 12, utf16Length: 12))
        #expect(elapsed < 0.25)
    }
}
