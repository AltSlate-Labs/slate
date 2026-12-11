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

        let branchRes = await runGit(["rev-parse", "--abbrev-ref", "HEAD"], in: rootURL)
        let rawBranch = branchRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let branch = rawBranch.isEmpty ? "HEAD" : rawBranch

        let shaRes = await runGit(["rev-parse", "--short", "HEAD"], in: rootURL)
        let sha = (shaRes?.exitCode == 0) ? shaRes?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil

        return GitRepoInfo(rootURL: rootURL, branch: branch, shortSHA: sha)
    }

    public static func changedFiles(in repoRoot: URL) async -> [GitFileChange] {
        async let statusTask = runGit(["status", "--porcelain=v1", "-uall", "-z"], in: repoRoot)
        async let headStatsTask = runGit(["diff", "--numstat", "HEAD"], in: repoRoot)
        async let cachedStatsTask = runGit(["diff", "--cached", "--numstat"], in: repoRoot)

        let statusOut = await statusTask
        guard let statusOut, statusOut.exitCode == 0 else { return [] }

        var stats: [String: (Int, Int)] = [:]
        if let hs = await headStatsTask, hs.exitCode == 0 {
            parseNumstat(hs.stdout, into: &stats)
        } else if let cs = await cachedStatsTask, cs.exitCode == 0 {
            parseNumstat(cs.stdout, into: &stats)
        }

        let entries = statusOut.stdout.split(separator: "\0", omittingEmptySubsequences: true)
        var changes: [GitFileChange] = []
        var idx = 0
        while idx < entries.count {
            let raw = String(entries[idx])
            idx += 1
            guard raw.count >= 4 else { continue }
            let x = raw[raw.startIndex]
            let y = raw[raw.index(after: raw.startIndex)]
            let pathStart = raw.index(raw.startIndex, offsetBy: 3)
            let relPath = String(raw[pathStart...])

            // For renames/copies in -z format, the next NUL-delimited token is the old path.
            if x == "R" || x == "C" || y == "R" || y == "C" {
                idx += 1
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
            let fileURL = repoRoot.appendingPathComponent(relPath).standardizedFileURL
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

        return changes.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    public static func diff(for fileURL: URL, repoRoot: URL, scope: DiffScope) async -> GitDiffOutput {
        let rel = relativePath(of: fileURL, from: repoRoot)

        switch scope {
        case .workingTree:
            // Check if untracked first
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
            // Prefer HEAD vs working tree; fall back to unstaged diff if initial repo has no HEAD commit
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

    // MARK: - Subprocess Execution

    private struct GitCommandResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runGit(_ arguments: [String], in directory: URL) async -> GitCommandResult? {
        await Task.detached(priority: .userInitiated) {
            runGitSync(arguments, in: directory)
        }.value
    }

    private static func runGitSync(_ arguments: [String], in directory: URL) -> GitCommandResult? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // Prevent git from blocking on prompts or loading slow optional hooks
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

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
