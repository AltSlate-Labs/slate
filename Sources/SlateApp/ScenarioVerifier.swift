import AppKit
import Foundation
import SlateCore

/// Opt-in automated end-to-end UI scenario runner, triggered ONLY when `SLATE_VERIFY_OUT` env var is set.
/// Exercises real file opening, code reading, Markdown preview, HTML preview, Git diff (Unified & Split),
/// Day/Night switching, large directory loading, 25k-line code file, empty/binary files, and Quick Open,
/// capturing window snapshots and writing a JSON verification report.
@MainActor
enum ScenarioVerifier {
    struct ScenarioResult: Codable {
        let name: String
        let passed: Bool
        let detail: String
        let elapsedMs: Int
    }

    static func runIfRequested(state: AppState) {
        guard let outPath = ProcessInfo.processInfo.environment["SLATE_VERIFY_OUT"],
              !outPath.isEmpty else {
            return
        }
        let outDir = URL(fileURLWithPath: outPath, isDirectory: true)
        Task { @MainActor in
            await executeAll(state: state, outDir: outDir)
        }
    }

    private static func executeAll(state: AppState, outDir: URL) async {
        let fm = FileManager.default
        try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Create an isolated fixture repo with code, Markdown + image, HTML + CSS, empty, binary, 25k-line file, and git diff
        let fixture = outDir.appendingPathComponent("fixture-repo", isDirectory: true)
        try? fm.removeItem(at: fixture)
        try? fm.createDirectory(at: fixture, withIntermediateDirectories: true)

        var results: [ScenarioResult] = []

        func record(_ name: String, _ passed: Bool, _ detail: String, start: CFAbsoluteTime) {
            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            results.append(ScenarioResult(name: name, passed: passed, detail: detail, elapsedMs: ms))
        }

        // Prepare fixture files & git history
        await prepareFixtureRepo(at: fixture)
        try? await Task.sleep(for: .milliseconds(350))

        // 1. Welcome state (empty)
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let ok = state.workspaceRoot == nil && state.currentFile == nil
            captureWindow(to: outDir.appendingPathComponent("01-welcome.png"))
            record("01_welcome_empty", ok, "root=\(String(describing: state.workspaceRoot))", start: t0)
        }

        // 2. Open fixture repo folder -> auto-opens README.md in Preview mode (Night)
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            state.appearance = .night
            state.open(url: fixture)
            await waitUntil(timeoutMs: 2500) {
                state.currentFile?.url.lastPathComponent == "README.md" &&
                state.documentPayload.fileURL == state.currentFile?.url &&
                !state.flatTreeRows.isEmpty
            }
            try? await Task.sleep(for: .milliseconds(450))
            captureWindow(to: outDir.appendingPathComponent("02-markdown-preview-night.png"))
            let ok = state.viewMode == .preview && state.currentFile?.url.lastPathComponent == "README.md" && !state.flatTreeRows.isEmpty
            record("02_markdown_preview_night", ok, "rows=\(state.flatTreeRows.count) mode=\(state.viewMode.rawValue)", start: t0)
        }

        // 3. Switch Markdown to Source mode (⌘1)
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            state.setViewMode(.source)
            try? await Task.sleep(for: .milliseconds(250))
            captureWindow(to: outDir.appendingPathComponent("03-markdown-source.png"))
            let ok = state.viewMode == .source && state.lineCount > 5
            record("03_markdown_source", ok, "lines=\(state.lineCount)", start: t0)
        }

        // 4. Open Swift code file (Source mode, non-wrapped, syntax highlighted + gutter)
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let swiftURL = fixture.appendingPathComponent("Sources/Engine.swift")
            state.toggleFolder(fixture.appendingPathComponent("Sources"))
            try? await Task.sleep(for: .milliseconds(150))
            state.selectFile(swiftURL)
            await waitUntil(timeoutMs: 2000) {
                state.documentPayload.fileURL?.standardizedFileURL == swiftURL.standardizedFileURL
            }
            try? await Task.sleep(for: .milliseconds(300))
            captureWindow(to: outDir.appendingPathComponent("04-code-swift-night.png"))
            let ok = state.viewMode == .source && state.currentFile?.language == .swift && state.documentPayload.text.contains("struct Engine")
            record("04_code_swift_night", ok, "lines=\(state.lineCount) rows=\(state.flatTreeRows.count)", start: t0)
        }

        // 5. Switch to Day mode while reading Swift code
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            state.appearance = .day
            try? await Task.sleep(for: .milliseconds(300))
            captureWindow(to: outDir.appendingPathComponent("05-code-swift-day.png"))
            let ok = state.appearance == .day && state.viewMode == .source
            record("05_code_swift_day", ok, "mode=day", start: t0)
        }

        // 6. Git Diff — Unified & Split on modified Swift file
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            state.setViewMode(.diff)
            await waitUntil(timeoutMs: 2500) {
                !state.isDiffLoading && (state.currentDiff?.document.additions ?? 0) > 0
            }
            try? await Task.sleep(for: .milliseconds(300))
            captureWindow(to: outDir.appendingPathComponent("06-git-diff-unified-day.png"))

            state.appearance = .night
            state.diffLayout = .split
            try? await Task.sleep(for: .milliseconds(300))
            captureWindow(to: outDir.appendingPathComponent("07-git-diff-split-night.png"))

            let adds = state.currentDiff?.document.additions ?? 0
            let dels = state.currentDiff?.document.deletions ?? 0
            record("06_git_diff_unified_and_split", adds > 0 && dels > 0, "+\(adds) -\(dels) changes=\(state.gitChangesCount)", start: t0)
        }

        // 7. HTML Preview (with relative CSS) & Source
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let htmlURL = fixture.appendingPathComponent("index.html")
            state.selectFile(htmlURL, preferredMode: .preview)
            await waitUntil(timeoutMs: 2000) {
                state.documentPayload.fileURL?.standardizedFileURL == htmlURL.standardizedFileURL
            }
            try? await Task.sleep(for: .milliseconds(450))
            captureWindow(to: outDir.appendingPathComponent("08-html-preview.png"))
            let ok = state.viewMode == .preview && state.currentFile?.previewKind == .html
            record("07_html_preview", ok, "previewKind=html", start: t0)
        }

        // 8. Large 25,000-line code file
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let bigURL = fixture.appendingPathComponent("big_25k.swift")
            state.selectFile(bigURL, preferredMode: .source)
            await waitUntil(timeoutMs: 3000) {
                state.documentPayload.fileURL?.standardizedFileURL == bigURL.standardizedFileURL
            }
            try? await Task.sleep(for: .milliseconds(300))
            captureWindow(to: outDir.appendingPathComponent("09-large-25k-file.png"))
            let ok = state.lineCount >= 25_000 && state.viewMode == .source
            record("08_large_25k_file", ok, "lines=\(state.lineCount)", start: t0)
        }

        // 9. Edge cases: empty file + binary file + Quick Open
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let emptyURL = fixture.appendingPathComponent("empty.txt")
            state.selectFile(emptyURL, preferredMode: .source)
            await waitUntil(timeoutMs: 1500) {
                state.documentPayload.fileURL?.standardizedFileURL == emptyURL.standardizedFileURL
            }
            let emptyOK = state.documentPayload.text.isEmpty && !state.isBinaryFile && state.loadError == nil

            let binURL = fixture.appendingPathComponent("binary.dat")
            state.selectFile(binURL, preferredMode: .source)
            await waitUntil(timeoutMs: 1500) { state.isBinaryFile }
            let binOK = state.isBinaryFile

            state.toggleQuickOpen()
            await waitUntil(timeoutMs: 2500) { !state.isQuickOpenIndexing && !state.quickOpenItems.isEmpty }
            try? await Task.sleep(for: .milliseconds(250))
            captureWindow(to: outDir.appendingPathComponent("10-quick-open.png"))
            let qoOK = state.isQuickOpenPresented && !state.quickOpenItems.isEmpty
            state.isQuickOpenPresented = false

            record("09_edge_cases_and_quick_open", emptyOK && binOK && qoOK, "empty=\(emptyOK) bin=\(binOK) qoItems=\(state.quickOpenItems.count)", start: t0)
        }

        // 10. Huge directory (~/Workspace) open speed
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let ws = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Workspace")
            state.open(url: ws)
            await waitUntil(timeoutMs: 3000) { !state.isWorkspaceLoading && !state.flatTreeRows.isEmpty }
            let ok = state.flatTreeRows.count > 20
            record("10_large_workspace_dir", ok, "topEntries=\(state.flatTreeRows.count)", start: t0)
        }

        // Write JSON report and exit cleanly
        if let data = try? JSONEncoder().encode(results) {
            try? data.write(to: outDir.appendingPathComponent("report.json"))
        }
        try? fm.removeItem(at: fixture)
        NSApp.terminate(nil)
    }

    private static func waitUntil(timeoutMs: Int, predicate: () -> Bool) async {
        let deadline = CFAbsoluteTimeGetCurrent() + Double(timeoutMs) / 1000.0
        while !predicate() && CFAbsoluteTimeGetCurrent() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private static func captureWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible }),
              let contentView = window.contentView else {
            return
        }
        contentView.layoutSubtreeIfNeeded()
        contentView.displayIfNeeded()
        let bounds = contentView.bounds
        guard bounds.width > 10 && bounds.height > 10,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            return
        }
        contentView.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: url)
        }
    }

    private static func prepareFixtureRepo(at dir: URL) async {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let srcDir = dir.appendingPathComponent("Sources", isDirectory: true)
            try? fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

            let readme = """
            # Fixture Project

            Testing **Slate** Markdown preview, syntax blocks, and tables.

            | Feature | Status |
            | :--- | :--- |
            | Source Reader | Fast |
            | Git Diff | Unified & Split |

            ```swift
            struct Engine {
                let speed: Int = 120
            }
            ```
            """
            try? readme.write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

            let css = "body { font-family: -apple-system, sans-serif; padding: 36px; background: #161318; color: #f2efe9; } h1 { color: #ff9900; }"
            try? css.write(to: dir.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)

            let html = """
            <!doctype html>
            <html>
            <head><meta charset="utf-8"><link rel="stylesheet" href="style.css"></head>
            <body><h1>Slate HTML Preview</h1><p>Local stylesheet loaded cleanly.</p></body>
            </html>
            """
            try? html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)

            let swiftV1 = """
            import Foundation

            public struct Engine {
                public let name: String
                public let fps: Int

                public func describe() -> String {
                    return "\\(name) running at \\(fps)fps"
                }
            }
            """
            let swiftURL = srcDir.appendingPathComponent("Engine.swift")
            try? swiftV1.write(to: swiftURL, atomically: true, encoding: .utf8)

            let bigLine = "let item = computeFastToken(value: 42, label: \"slate\") // benchmark line\n"
            try? String(repeating: bigLine, count: 25_000).write(to: dir.appendingPathComponent("big_25k.swift"), atomically: true, encoding: .utf8)
            try? "".write(to: dir.appendingPathComponent("empty.txt"), atomically: true, encoding: .utf8)
            try? Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01, 0x02, 0x03]).write(to: dir.appendingPathComponent("binary.dat"))

            func git(_ args: String...) {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                p.arguments = args
                p.currentDirectoryURL = dir
                try? p.run()
                p.waitUntilExit()
            }
            git("init", "-b", "main")
            git("config", "user.email", "verify@altslate.com")
            git("config", "user.name", "AltSlate Verify")
            git("add", ".")
            git("commit", "-m", "initial fixture")

            // Modify Engine.swift so Git Diff has real additions + deletions + intraline changes
            let swiftV2 = """
            import Foundation

            public struct Engine {
                public let name: String
                public let fps: Int
                public let zeroCopy: Bool = true

                public func describe() -> String {
                    return "\\(name) blazing at \\(fps)fps (zeroCopy=\\(zeroCopy))"
                }
            }
            """
            try? swiftV2.write(to: swiftURL, atomically: true, encoding: .utf8)
        }.value
    }
}
