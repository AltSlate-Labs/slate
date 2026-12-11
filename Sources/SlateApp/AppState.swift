import AppKit
import Foundation
import Observation
import SlateCore

enum ReaderMode: String, CaseIterable {
    case source = "Source"
    case preview = "Preview"
    case diff = "Diff"
}

enum SidebarTab: String, CaseIterable {
    case files = "Files"
    case changes = "Changes"
}

enum DiffLayout: String, CaseIterable {
    case unified = "Unified"
    case split = "Split"
}

@MainActor
@Observable
final class AppState {
    private static let appearanceKey = "slate.appearanceMode"
    private static let recentsKey = "slate.recentPaths"
    private static let fontSizeKey = "slate.fontSize"

    var appearance: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
            applyWindowAppearance()
        }
    }

    var palette: SlatePalette {
        SlatePalette.forMode(appearance)
    }

    var workspaceRoot: URL?
    var sidebarVisible: Bool = true
    var sidebarTab: SidebarTab = .files
    var expandedFolders: Set<URL> = []
    var folderChildren: [URL: [FileNode]] = [:]

    var currentFile: FileInfo?
    var documentText: String = ""
    var documentVersion: Int = 0
    var lineCount: Int = 0
    var isBinaryFile: Bool = false
    var loadError: String?

    var viewMode: ReaderMode = .source
    var diffLayout: DiffLayout = .unified
    var diffScope: DiffScope = .workingTree
    var wordWrap: Bool = false
    var fontSize: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(fontSize), forKey: Self.fontSizeKey)
        }
    }

    var gitRepo: GitRepoInfo?
    var gitChanges: [GitFileChange] = []
    var gitStatusByPath: [String: GitChangeStatus] = [:]
    var currentDiff: GitDiffOutput?
    var isDiffLoading: Bool = false

    var isQuickOpenPresented: Bool = false
    var quickOpenItems: [QuickOpenItem] = []
    var recentURLs: [URL] = []

    /// Incremented to trigger find bar (`Cmd+F`) in the active code view.
    var findTrigger: Int = 0
    /// Incremented to jump next/previous hunk (`+1` or `-1`) in the diff view.
    var hunkJumpDelta: Int = 0
    var hunkJumpTrigger: Int = 0

    private let fileWatcher = FileWatcher()
    private var fileLoadTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var gitRefreshTask: Task<Void, Never>?
    private var userExplicitlyChoseSourceForPreviewable: Bool = false

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.appearanceKey),
           let mode = AppearanceMode(rawValue: saved) {
            self.appearance = mode
        } else {
            let isSystemDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            self.appearance = isSystemDark ? .night : .day
        }

        let savedFont = UserDefaults.standard.double(forKey: Self.fontSizeKey)
        self.fontSize = savedFont >= 10 && savedFont <= 24 ? CGFloat(savedFont) : 13.5

        if let paths = UserDefaults.standard.stringArray(forKey: Self.recentsKey) {
            self.recentURLs = paths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    var currentFileHasGitChanges: Bool {
        guard let file = currentFile else { return false }
        return gitStatusByPath[file.url.standardizedFileURL.path] != nil
    }

    var breadcrumbComponents: [String] {
        guard let file = currentFile else {
            return workspaceRoot.map { [$0.lastPathComponent] } ?? []
        }
        if let root = workspaceRoot {
            let rootPath = root.standardizedFileURL.path
            let filePath = file.url.standardizedFileURL.path
            if filePath.hasPrefix(rootPath + "/") {
                let rel = String(filePath.dropFirst(rootPath.count + 1))
                return [root.lastPathComponent] + rel.split(separator: "/").map(String.init)
            }
        }
        return [file.url.lastPathComponent]
    }

    func applyWindowAppearance() {
        let name: NSAppearance.Name = (appearance == .night) ? .darkAqua : .aqua
        let nsAppearance = NSAppearance(named: name)
        NSApp?.appearance = nsAppearance
        for window in NSApp?.windows ?? [] {
            window.appearance = nsAppearance
            window.backgroundColor = palette.canvas.nsColor
        }
    }

    func toggleAppearance() {
        appearance.toggle()
    }

    func zoomIn() {
        fontSize = min(24, fontSize + 1)
    }

    func zoomOut() {
        fontSize = max(10, fontSize - 1)
    }

    func zoomReset() {
        fontSize = 13.5
    }

    func setViewMode(_ mode: ReaderMode) {
        if mode == .preview, let file = currentFile, !file.supportsPreview {
            return
        }
        if mode == .source, currentFile?.supportsPreview == true {
            userExplicitlyChoseSourceForPreviewable = true
        } else if mode == .preview {
            userExplicitlyChoseSourceForPreviewable = false
        }
        viewMode = mode
        if mode == .diff {
            reloadDiff()
        }
    }

    func triggerFind() {
        if viewMode != .source {
            setViewMode(.source)
        }
        findTrigger += 1
    }

    func jumpHunk(delta: Int) {
        guard viewMode == .diff else { return }
        hunkJumpDelta = delta
        hunkJumpTrigger += 1
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a file or folder to read in Slate"
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    func open(url rawURL: URL) {
        let url = rawURL.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return
        }

        recordRecent(url)

        if isDir.boolValue {
            openWorkspace(url)
        } else {
            let parent = url.deletingLastPathComponent()
            if workspaceRoot == nil || !url.path.hasPrefix((workspaceRoot?.path ?? "") + "/") {
                openWorkspace(parent, selectInitialFile: false)
            }
            selectFile(url)
        }
    }

    func openWorkspace(_ root: URL, selectInitialFile: Bool = true) {
        let stdRoot = root.standardizedFileURL
        workspaceRoot = stdRoot
        expandedFolders = [stdRoot]
        folderChildren = [:]
        quickOpenItems = []
        loadChildren(of: stdRoot)
        refreshGit(for: stdRoot)
        rebuildQuickOpenIndex(in: stdRoot)

        if selectInitialFile {
            let children = folderChildren[stdRoot] ?? []
            if let readme = children.first(where: { !$0.isDirectory && $0.name.lowercased().hasPrefix("readme") }) {
                selectFile(readme.url)
            } else if let firstFile = children.first(where: { !$0.isDirectory }) {
                selectFile(firstFile.url)
            } else {
                currentFile = nil
                documentText = ""
                currentDiff = nil
            }
        }
    }

    func loadChildren(of dir: URL) {
        let std = dir.standardizedFileURL
        folderChildren[std] = FileTreeScanner.children(of: std)
    }

    func toggleFolder(_ dir: URL) {
        let std = dir.standardizedFileURL
        if expandedFolders.contains(std) {
            expandedFolders.remove(std)
        } else {
            expandedFolders.insert(std)
            if folderChildren[std] == nil {
                loadChildren(of: std)
            }
        }
    }

    func selectFile(_ url: URL, preferredMode: ReaderMode? = nil) {
        let std = url.standardizedFileURL
        let info = FileInfo(url: std)
        currentFile = info
        wordWrap = info.defaultWordWrap

        if let preferredMode {
            if preferredMode == .preview && !info.supportsPreview {
                viewMode = .source
            } else {
                viewMode = preferredMode
            }
        } else {
            if viewMode == .preview && !info.supportsPreview {
                viewMode = .source
            } else if info.supportsPreview && viewMode == .source && !userExplicitlyChoseSourceForPreviewable {
                viewMode = .preview
            }
        }

        loadCurrentFileContent(preserveScroll: false)

        if gitRepo == nil {
            refreshGit(for: std)
        } else if viewMode == .diff {
            reloadDiff()
        }

        fileWatcher.watch(url: std) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleWatchedFileChanged()
            }
        }
    }

    func refreshAll() {
        if let root = workspaceRoot {
            for dir in expandedFolders {
                loadChildren(of: dir)
            }
            refreshGit(for: root)
            rebuildQuickOpenIndex(in: root)
        }
        if currentFile != nil {
            loadCurrentFileContent(preserveScroll: true)
            if viewMode == .diff {
                reloadDiff()
            }
        }
    }

    func setDiffScope(_ scope: DiffScope) {
        diffScope = scope
        reloadDiff()
    }

    func reloadDiff() {
        diffTask?.cancel()
        guard let file = currentFile else {
            currentDiff = nil
            return
        }
        guard let repo = gitRepo else {
            currentDiff = nil
            return
        }
        let scope = diffScope
        isDiffLoading = true
        diffTask = Task {
            let output = await GitService.diff(for: file.url, repoRoot: repo.rootURL, scope: scope)
            guard !Task.isCancelled else { return }
            self.currentDiff = output
            self.isDiffLoading = false
        }
    }

    // MARK: - Private Loaders

    private func handleWatchedFileChanged() {
        loadCurrentFileContent(preserveScroll: true)
        if let root = workspaceRoot {
            refreshGit(for: root)
        }
        if viewMode == .diff {
            reloadDiff()
        }
    }

    private func loadCurrentFileContent(preserveScroll: Bool) {
        fileLoadTask?.cancel()
        guard let file = currentFile else { return }
        let url = file.url

        fileLoadTask = Task {
            let result: (text: String, lines: Int, isBinary: Bool, error: String?) = await Task.detached(priority: .userInitiated) {
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    if size > 15_000_000 {
                        return ("", 0, false, "File is \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) — exceeds 15 MB reader limit.")
                    }
                    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                    if FileInfo.isProbablyBinary(data) {
                        return ("", 0, true, nil)
                    }
                    let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    var lines = 1
                    for byte in text.utf8 where byte == 10 { lines += 1 }
                    return (text, lines, false, nil)
                } catch {
                    return ("", 0, false, error.localizedDescription)
                }
            }.value

            guard !Task.isCancelled else { return }
            self.isBinaryFile = result.isBinary
            self.loadError = result.error
            if self.documentText != result.text || !preserveScroll {
                self.documentText = result.text
                self.lineCount = result.lines
                self.documentVersion += 1
            }
        }
    }

    private func refreshGit(for url: URL) {
        gitRefreshTask?.cancel()
        gitRefreshTask = Task {
            let repo = await GitService.repoInfo(for: url)
            guard !Task.isCancelled else { return }
            self.gitRepo = repo
            if let repo {
                let changes = await GitService.changedFiles(in: repo.rootURL)
                guard !Task.isCancelled else { return }
                self.gitChanges = changes
                var map: [String: GitChangeStatus] = [:]
                for c in changes {
                    map[c.url.standardizedFileURL.path] = c.status
                }
                self.gitStatusByPath = map
                if self.viewMode == .diff {
                    self.reloadDiff()
                }
            } else {
                self.gitChanges = []
                self.gitStatusByPath = [:]
                self.currentDiff = nil
            }
        }
    }

    private func rebuildQuickOpenIndex(in root: URL) {
        indexTask?.cancel()
        indexTask = Task {
            let items = await FileTreeScanner.indexFiles(in: root)
            guard !Task.isCancelled else { return }
            self.quickOpenItems = items
        }
    }

    private func recordRecent(_ url: URL) {
        let std = url.standardizedFileURL
        recentURLs.removeAll { $0.standardizedFileURL == std }
        recentURLs.insert(std, at: 0)
        if recentURLs.count > 8 {
            recentURLs = Array(recentURLs.prefix(8))
        }
        UserDefaults.standard.set(recentURLs.map(\.path), forKey: Self.recentsKey)
    }
}
