import Foundation

public enum GitChangeStatus: String, Sendable, Equatable {
    case modified = "M"
    case added = "A"
    case deleted = "D"
    case renamed = "R"
    case untracked = "?"
    case copied = "C"

    public var badge: String { rawValue }
}

public struct GitFileChange: Sendable, Identifiable, Equatable {
    public var id: String { relativePath }
    public let relativePath: String
    public let url: URL
    public let status: GitChangeStatus
    public let staged: Bool
    public let unstaged: Bool
    public let additions: Int
    public let deletions: Int

    public init(
        relativePath: String,
        url: URL,
        status: GitChangeStatus,
        staged: Bool,
        unstaged: Bool,
        additions: Int = 0,
        deletions: Int = 0
    ) {
        self.relativePath = relativePath
        self.url = url
        self.status = status
        self.staged = staged
        self.unstaged = unstaged
        self.additions = additions
        self.deletions = deletions
    }
}

public struct GitRepoInfo: Sendable, Equatable {
    public let rootURL: URL
    public let branch: String
    public let shortSHA: String?

    public init(rootURL: URL, branch: String, shortSHA: String?) {
        self.rootURL = rootURL
        self.branch = branch
        self.shortSHA = shortSHA
    }
}

public enum DiffScope: String, Sendable, CaseIterable, Equatable {
    case workingTree = "Working Tree"
    case staged = "Staged"
    case lastCommit = "Last Commit"
}

public struct GitDiffOutput: Sendable, Equatable {
    public let document: DiffDocument
    public let scope: DiffScope
    public let subtitle: String

    public init(document: DiffDocument, scope: DiffScope, subtitle: String) {
        self.document = document
        self.scope = scope
        self.subtitle = subtitle
    }
}

public enum GitService {
    public static func repoInfo(for url: URL) async -> GitRepoInfo? {
        let dir = isDirectory(url) ? url : url.deletingLastPathComponent()
        guard let top = await runGit(["rev-parse", "--show-toplevel"], in: dir),
              top.exitCode == 0 else {
            return nil
        }
        let rootPath = top.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rootPath.isEmpty else { return nil }
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL

        async let branchRes = runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: rootURL)
        async let shaRes = runGit(["rev-parse", "--short", "HEAD"], in: rootURL)

        let rawBranch = (await branchRes)?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = rawBranch.isEmpty ? "HEAD" : rawBranch
        let shaOut = await shaRes
        let sha = (shaOut?.exitCode == 0) ? shaOut?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        return GitRepoInfo(rootURL: rootURL, branch: branch, shortSHA: sha)
    }

    /// Lists repo files respecting `.gitignore` — fast even on large monorepos.
    public static func listFiles(in directory: URL, maxFiles: Int = 12_000) async -> [QuickOpenItem]? {
        guard let out = await runGit(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: directory),
              out.exitCode == 0 else {
            return nil
        }
        let base = directory.standardizedFileURL
        let basePath = base.path == "/" ? "/" : base.path + "/"
        var items: [QuickOpenItem] = []
        items.reserveCapacity(min(maxFiles, 2048))

        for relSub in out.stdout.split(separator: "\0", omittingEmptySubsequences: true) {
            let rel = String(relSub)
            if rel.isEmpty { continue }
            let url = URL(fileURLWithPath: basePath + rel)
            items.append(QuickOpenItem(url: url, relativePath: rel))
            if items.count >= maxFiles { break }
        }
        return items
    }

    public static func changedFiles(in repoRoot: URL, maxChanges: Int = 1500) async -> [GitFileChange] {
        // Use -unormal (not -uall) and --no-renames so large repos with huge untracked folders stay instant.
        guard let statusOut = await runGit(["status", "--porcelain=v1", "-unormal", "--no-renames", "-z"], in: repoRoot),
              statusOut.exitCode == 0 else {
            return []
        }

        let entries = statusOut.stdout.split(separator: "\0", omittingEmptySubsequences: true)
        guard !entries.isEmpty else { return [] }

        var stats: [String: (Int, Int)] = [:]
        // Only compute numstat when change count is reasonable
        if entries.count <= 400 {
            if let hs = await runGit(["diff", "--numstat", "--no-renames", "HEAD"], in: repoRoot), hs.exitCode == 0 {
                parseNumstat(hs.stdout, into: &stats)
            } else if let cs = await runGit(["diff", "--cached", "--numstat", "--no-renames"], in: repoRoot), cs.exitCode == 0 {
                parseNumstat(cs.stdout, into: &stats)
            }
        }

        let rootPath = repoRoot.standardizedFileURL.path
        let basePrefix = rootPath == "/" ? "/" : rootPath + "/"
        var changes: [GitFileChange] = []
        changes.reserveCapacity(min(entries.count, maxChanges))

        for rawSub in entries {
            if changes.count >= maxChanges { break }
            let raw = String(rawSub)
            guard raw.count >= 4 else { continue }
            let x = raw[raw.startIndex]
            let y = raw[raw.index(after: raw.startIndex)]
            let pathStart = raw.index(raw.startIndex, offsetBy: 3)
            var relPath = String(raw[pathStart...])
            if relPath.hasSuffix("/") {
                // Untracked directory summary from -unormal; keep clean display path
                relPath.removeLast()
            }

            let status: GitChangeStatus
            if x == "?" && y == "?" {
                status = .untracked
            } else if x == "D" || y == "D" {
                status = .deleted
            } else if x == "A" || y == "A" {
                status = .added
            } else if x == "R" || y == "R" {
                status = .renamed
            } else if x == "C" || y == "C" {
                status = .copied
            } else {
                status = .modified
            }

            let staged = (x != " " && x != "?")
            let unstaged = (y != " " && y != "?") || status == .untracked
            let fileURL = URL(fileURLWithPath: basePrefix + relPath)
            let (adds, dels) = stats[relPath] ?? (0, 0)

            changes.append(GitFileChange(
                relativePath: relPath,
                url: fileURL,
                status: status,
                staged: staged,
                unstaged: unstaged,
                additions: adds,
                deletions: dels
            ))
        }

        return changes.sorted { $0.relativePath.caseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    public static func diff(for fileURL: URL, repoRoot: URL, scope: DiffScope) async -> GitDiffOutput {
        let rel = relativePath(of: fileURL, from: repoRoot)

        switch scope {
        case .workingTree:
            if let st = await runGit(["status", "--porcelain=v1", "--", rel], in: repoRoot),
               st.stdout.hasPrefix("?? ") {
                if let data = try? Data(contentsOf: fileURL), !FileInfo.isProbablyBinary(data),
                   let text = String(data: data, encoding: .utf8) {
                    return GitDiffOutput(
                        document: DiffParser.untrackedFileDiff(text: text),
                        scope: scope,
                        subtitle: "Untracked file"
                    )
                }
            }
            let headRes = await runGit(["diff", "--no-ext-diff", "--no-color", "-U3", "HEAD", "--", rel], in: repoRoot)
            if let headRes, headRes.exitCode == 0 {
                let doc = DiffParser.parse(unifiedDiff: headRes.stdout)
                return GitDiffOutput(document: doc, scope: scope, subtitle: "HEAD -> Working Tree")
            }
            let wtRes = await runGit(["diff", "--no-ext-diff", "--no-color", "-U3", "--", rel], in: repoRoot)
            let doc = DiffParser.parse(unifiedDiff: wtRes?.stdout ?? "")
            return GitDiffOutput(document: doc, scope: scope, subtitle: "Index -> Working Tree")

        case .staged:
            let res = await runGit(["diff", "--cached", "--no-ext-diff", "--no-color", "-U3", "--", rel], in: repoRoot)
            let doc = DiffParser.parse(unifiedDiff: res?.stdout ?? "")
            return GitDiffOutput(document: doc, scope: scope, subtitle: "HEAD -> Staged")

        case .lastCommit:
            let meta = await runGit(["log", "-1", "--format=%h · %s", "--", rel], in: repoRoot)
            let commitTitle = meta?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? "HEAD"
            let res = await runGit(["log", "-1", "-p", "--format=", "--no-ext-diff", "--no-color", "-U3", "--", rel], in: repoRoot)
            let doc = DiffParser.parse(unifiedDiff: res?.stdout ?? "")
            return GitDiffOutput(
                document: doc,
                scope: scope,
                subtitle: commitTitle.isEmpty ? "Last Commit" : commitTitle
            )
        }
    }

    // MARK: - Subprocess Execution (Cancellation-safe)

    private struct GitCommandResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private final class ProcessHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func set(_ p: Process) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if cancelled { return false }
            process = p
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let p = process
            lock.unlock()
            if let p, p.isRunning {
                p.terminate()
            }
        }
    }

    private static func runGit(_ arguments: [String], in directory: URL) async -> GitCommandResult? {
        let holder = ProcessHolder()
        return await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                runGitSync(arguments, in: directory, holder: holder)
            }.value
        } onCancel: {
            holder.cancel()
        }
    }

    private static func runGitSync(_ arguments: [String], in directory: URL, holder: ProcessHolder) -> GitCommandResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        guard holder.set(process) else { return nil }

        do {
            try process.run()
        } catch {
            return nil
        }

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = DataBox()
        let errBox = DataBox()
        let outGroup = DispatchGroup()

        outGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            outGroup.leave()
        }
        outGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            outGroup.leave()
        }

        outGroup.wait()
        process.waitUntilExit()

        let stdout = String(data: outBox.data, encoding: .utf8) ?? String(decoding: outBox.data, as: UTF8.self)
        let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
        return GitCommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private static func parseNumstat(_ output: String, into stats: inout [String: (Int, Int)]) {
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3 else { continue }
            let adds = Int(parts[0]) ?? 0
            let dels = Int(parts[1]) ?? 0
            let path = String(parts[2])
            stats[path] = (adds, dels)
        }
    }

    private static func relativePath(of fileURL: URL, from rootURL: URL) -> String {
        let f = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        let r = rootURL.standardizedFileURL.resolvingSymlinksInPath().path
        if f.hasPrefix(r + "/") {
            return String(f.dropFirst(r.count + 1))
        }
        return fileURL.lastPathComponent
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
