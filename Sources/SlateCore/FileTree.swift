import Foundation

public struct FileNode: Sendable, Identifiable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let name: String
    public let isDirectory: Bool

    public init(url: URL, name: String, isDirectory: Bool) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
    }
}

public struct QuickOpenItem: Sendable, Identifiable, Equatable {
    public var id: String { url.path }
    public let url: URL
    public let relativePath: String
    public let fileName: String

    public init(url: URL, relativePath: String) {
        self.url = url
        self.relativePath = relativePath
        self.fileName = url.lastPathComponent
    }
}

public enum FileTreeScanner {
    public static let ignoredNames: Set<String> = [
        ".git", ".svn", ".hg", ".DS_Store",
        "node_modules", ".build", ".swiftpm", ".next", ".nuxt", ".turbo",
        "dist", "build", "DerivedData", "Pods", "target",
        "__pycache__", ".venv", "venv", ".pytest_cache", ".mypy_cache", ".ruff_cache"
    ]

    /// Lists direct children of a directory (folders first, then files).
    public static func children(of directory: URL, showHidden: Bool = false) -> [FileNode] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsPackageDescendants]
        ) else {
            return []
        }

        var nodes: [FileNode] = []
        nodes.reserveCapacity(urls.count)
        for url in urls {
            let name = url.lastPathComponent
            if ignoredNames.contains(name) { continue }
            if !showHidden && name.hasPrefix(".") && name != ".gitignore" && name != ".env" && name != ".github" {
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            let isDir = values?.isDirectory ?? false
            nodes.append(FileNode(url: url.standardizedFileURL, name: name, isDirectory: isDir))
        }

        return nodes.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// Recursively collects readable files for Quick Open (`Cmd+P`), bounded for instant indexing.
    public static func indexFiles(in root: URL, maxFiles: Int = 15_000) async -> [QuickOpenItem] {
        await Task.detached(priority: .utility) {
            let rootStd = root.standardizedFileURL
            let rootPath = rootStd.path
            let fm = FileManager.default
            guard let enumerator = fm.enumerator(
                at: rootStd,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsPackageDescendants]
            ) else {
                return []
            }

            var items: [QuickOpenItem] = []
            items.reserveCapacity(512)

            while let url = enumerator.nextObject() as? URL {
                let name = url.lastPathComponent
                if ignoredNames.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }
                if name.hasPrefix(".") && name != ".github" && name != ".gitignore" {
                    let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    if isDir { enumerator.skipDescendants() }
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                if values?.isRegularFile == true {
                    let std = url.standardizedFileURL
                    let rel: String
                    if std.path.hasPrefix(rootPath + "/") {
                        rel = String(std.path.dropFirst(rootPath.count + 1))
                    } else {
                        rel = std.lastPathComponent
                    }
                    items.append(QuickOpenItem(url: std, relativePath: rel))
                    if items.count >= maxFiles { break }
                }
            }

            return items.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        }.value
    }
}

public enum FuzzyMatcher {
    /// Scores subsequence match of `query` against `candidate`. Returns `nil` if no match.
    public static func score(query: String, candidate: String) -> Int? {
        let q = Array(query.lowercased())
        guard !q.isEmpty else { return 0 }
        let c = Array(candidate.lowercased())
        guard q.count <= c.count else { return nil }

        var qi = 0
        var score = 0
        var consecutive = 0
        let lastSlash = c.lastIndex(of: "/") ?? -1

        for ci in 0..<c.count {
            if c[ci] == q[qi] {
                score += 10
                if consecutive > 0 { score += consecutive * 12 }
                if ci == 0 || c[ci - 1] == "/" || c[ci - 1] == "_" || c[ci - 1] == "-" || c[ci - 1] == "." {
                    score += 20
                }
                if ci > lastSlash {
                    score += 15 // filename match bonus
                }
                consecutive += 1
                qi += 1
                if qi == q.count {
                    // Prefer shorter paths on ties
                    return score - c.count / 4
                }
            } else {
                consecutive = 0
            }
        }
        return nil
    }

    public static func filter(_ items: [QuickOpenItem], query: String, limit: Int = 50) -> [QuickOpenItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(items.prefix(limit))
        }
        var scored: [(QuickOpenItem, Int)] = []
        for item in items {
            if let s = score(query: trimmed, candidate: item.relativePath) {
                scored.append((item, s))
            }
        }
        scored.sort { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            return a.0.relativePath.count < b.0.relativePath.count
        }
        return scored.prefix(limit).map(\.0)
    }
}
