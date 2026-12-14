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

/// Zero-copy `mmap`-backed document holder.
/// Avoids copying large files into a giant Swift `String` or `NSString` — lines are decoded on demand
/// directly from `mappedData`, and `LineIndex` / `FastTextSearch` / chunk lexer states operate directly on UTF-8 bytes!
final class DocumentPayload: @unchecked Sendable {
    let fileURL: URL?
    let mappedData: Data
    let lineIndex: LineIndex
    let chunkSize: Int
    private let stateLock = NSLock()
    private var _chunkStates: [LexerState]
    private var _cachedFullText: String?

    init(fileURL: URL?, mappedData: Data, lineIndex: LineIndex, chunkSize: Int = 64, chunkStates: [LexerState]) {
        self.fileURL = fileURL
        self.mappedData = mappedData
        self.lineIndex = lineIndex
        self.chunkSize = chunkSize
        self._chunkStates = chunkStates
    }

    /// Lazily materializes a full Swift `String` only when needed (e.g. Markdown Preview).
    var text: String {
        stateLock.lock()
        if let cached = _cachedFullText {
            stateLock.unlock()
            return cached
        }
        stateLock.unlock()

        let decoded = String(decoding: mappedData, as: UTF8.self)
        stateLock.lock()
        if _cachedFullText == nil && mappedData.count <= 8_000_000 {
            _cachedFullText = decoded
        }
        stateLock.unlock()
        return decoded
    }

    /// Decodes a single 0-based line directly from `mappedData` (capped at `maxBytes`), stripping trailing `\r`.
    func lineString(forLine line: Int, maxBytes: Int = SyntaxHighlighter.maxTokenizedLineUnits) -> String {
        let r = lineIndex.byteRange(forLine: line)
        guard !r.isEmpty else { return "" }
        let start = r.lowerBound
        var end = min(r.upperBound, start + maxBytes)
        return mappedData.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                  start < rawBuf.count else { return "" }
            end = min(end, rawBuf.count)
            if end > start && base[end - 1] == 13 { end -= 1 } // strip '\r'
            guard end > start else { return "" }
            let slice = UnsafeBufferPointer(start: base.advanced(by: start), count: end - start)
            return String(decoding: slice, as: UTF8.self)
        }
    }

    var chunkStates: [LexerState] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _chunkStates
    }

    func updateChunkStates(_ states: [LexerState]) {
        stateLock.lock()
        self._chunkStates = states
        stateLock.unlock()
    }

    static let empty = DocumentPayload(fileURL: nil, mappedData: Data(), lineIndex: LineIndex(utf8Data: Data()), chunkStates: [])
}

@MainActor
@Observable
final class AppState {
    private static let appearanceKey = "slate.appearanceMode"
    private static let recentsKey = "slate.recentPaths"
    private static let fontSizeKey = "slate.fontSize"
    private static let sidebarWidthKey = "slate.sidebarWidth"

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
    var sidebarWidth: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey)
        }
    }
    var sidebarTab: SidebarTab = .files

    // Virtualized sidebar backing data keyed by normalized path String (immune to URL trailing-slash differences)
    @ObservationIgnored var expandedPaths: Set<String> = []
    @ObservationIgnored var loadingPaths: Set<String> = []
    @ObservationIgnored var folderChildrenByPath: [String: [FileNode]] = [:]
    @ObservationIgnored var flatTreeRows: [FlatTreeRow] = []
    var treeVersion: Int = 0
    var isWorkspaceLoading: Bool = false

    // Document state (heavy text payload kept out of @Observable diffing)
    var currentFile: FileInfo?
    @ObservationIgnored var documentPayload: DocumentPayload = .empty
    var documentVersion: Int = 0
    var lineCount: Int = 0
    var isBinaryFile: Bool = false
    var loadError: String?

    var viewMode: ReaderMode = .source {
        didSet {
            if viewMode == .preview {
                hasActivatedPreview = true
            }
        }
    }
    /// Lazily activates WKWebView only once Preview is actually used (keeps pure-code sessions ~40 MB RAM).
    var hasActivatedPreview: Bool = false
    var diffLayout: DiffLayout = .unified
    var diffScope: DiffScope = .workingTree
    var wordWrap: Bool = false
    var fontSize: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(fontSize), forKey: Self.fontSizeKey)
        }
    }

    var gitRepo: GitRepoInfo?
    var gitChangesCount: Int = 0
    @ObservationIgnored var gitChanges: [GitFileChange] = []
    @ObservationIgnored var gitStatusByPath: [String: GitChangeStatus] = [:]
    var gitVersion: Int = 0
    var currentDiff: GitDiffOutput?
    var isDiffLoading: Bool = false

    var isQuickOpenPresented: Bool = false
    var quickOpenInitialQuery: String = ""
    var isQuickOpenIndexing: Bool = false
    @ObservationIgnored var quickOpenItems: [QuickOpenItem] = []
    @ObservationIgnored private var quickOpenIndexedRoot: URL?
    var quickOpenVersion: Int = 0
    var recentURLs: [URL] = []

    var findTrigger: Int = 0
    var hunkJumpDelta: Int = 0
    var hunkJumpTrigger: Int = 0
    var jumpToLineTarget: Int = 0
    var jumpToLineTrigger: Int = 0

    // Navigation history (⌘[ / ⌘]) & per-file scroll memory
    @ObservationIgnored private var history: [URL] = []
    @ObservationIgnored private var historyIndex: Int = -1
    @ObservationIgnored private var isNavigatingHistory: Bool = false
    var historyVersion: Int = 0
    @ObservationIgnored private var savedScrollOffsets: [String: CGPoint] = [:]

    private let fileWatcher = FileWatcher()
    private var workspaceTask: Task<Void, Never>?
    private var folderTasks: [String: Task<Void, Never>] = [:]
    private var fileLoadTask: Task<Void, Never>?
    private var chunkStateTask: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var gitRefreshTask: Task<Void, Never>?
    private var userExplicitlyChoseSourceForPreviewable: Bool = false

    private struct CachedDocument {
        let mtime: TimeInterval
        let size: Int64
        let payload: DocumentPayload
    }
    @ObservationIgnored private var documentCache: [String: CachedDocument] = [:]
    @ObservationIgnored private var documentCacheOrder: [String] = []
    private let maxCachedDocuments = 12
    @ObservationIgnored private var diffCache: [String: GitDiffOutput] = [:]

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

        let savedWidth = UserDefaults.standard.double(forKey: Self.sidebarWidthKey)
        self.sidebarWidth = savedWidth >= 170 && savedWidth <= 420 ? CGFloat(savedWidth) : 232

        if let paths = UserDefaults.standard.stringArray(forKey: Self.recentsKey) {
            self.recentURLs = paths
                .map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }
    }

    var currentFileHasGitChanges: Bool {
        _ = gitVersion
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

    var canGoBack: Bool {
        _ = historyVersion
        return historyIndex > 0
    }

    var canGoForward: Bool {
        _ = historyVersion
        return historyIndex >= 0 && historyIndex + 1 < history.count
    }

    func goBack() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        historyVersion += 1
        isNavigatingHistory = true
        selectFile(history[historyIndex])
        isNavigatingHistory = false
    }

    func goForward() {
        guard historyIndex >= 0 && historyIndex + 1 < history.count else { return }
        historyIndex += 1
        historyVersion += 1
        isNavigatingHistory = true
        selectFile(history[historyIndex])
        isNavigatingHistory = false
    }

    func saveScrollOffset(_ origin: CGPoint, for url: URL?) {
        guard let path = url?.standardizedFileURL.path else { return }
        if savedScrollOffsets.count > 64 { savedScrollOffsets.removeAll(keepingCapacity: true) }
        savedScrollOffsets[path] = origin
    }

    func savedScrollOffset(for url: URL?) -> CGPoint {
        guard let path = url?.standardizedFileURL.path else { return .zero }
        return savedScrollOffsets[path] ?? .zero
    }

    func jumpToLine(_ oneBasedLine: Int) {
        guard currentFile != nil else { return }
        if viewMode != .source {
            setViewMode(.source)
        }
        let zeroBased = max(0, min(max(0, lineCount - 1), oneBasedLine - 1))
        jumpToLineTarget = zeroBased
        jumpToLineTrigger += 1
    }

    func stepChangedFile(delta: Int) {
        let fileChanges = gitChanges.filter { change in
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: change.url.path, isDirectory: &isDir), isDir.boolValue {
                return false
            }
            return true
        }
        guard !fileChanges.isEmpty else { return }
        let curPath = currentFile?.url.standardizedFileURL.path
        let nextIdx: Int
        if let cur = curPath, let idx = fileChanges.firstIndex(where: { $0.url.standardizedFileURL.path == cur }) {
            nextIdx = (idx + delta + fileChanges.count) % fileChanges.count
        } else {
            nextIdx = delta >= 0 ? 0 : fileChanges.count - 1
        }
        selectFile(fileChanges[nextIdx].url, preferredMode: .diff)
    }

    func copyCurrentFilePath() {
        guard let file = currentFile else { return }
        let filePath = file.url.standardizedFileURL.path
        let copied: String
        if let root = workspaceRoot?.standardizedFileURL.path, filePath.hasPrefix(root + "/") {
            copied = String(filePath.dropFirst(root.count + 1))
        } else {
            copied = filePath
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(copied, forType: .string)
    }

    func toggleQuickOpen(initialQuery: String = "") {
        guard workspaceRoot != nil || (currentFile != nil && initialQuery.hasPrefix(":")) else { return }
        if isQuickOpenPresented && quickOpenInitialQuery == initialQuery {
            isQuickOpenPresented = false
            return
        }
        quickOpenInitialQuery = initialQuery
        isQuickOpenPresented = true
        if !initialQuery.hasPrefix(":") {
            ensureQuickOpenIndex()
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
            openWorkspace(url, selectInitialFile: true)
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
        let rootPath = stdRoot.path
        workspaceTask?.cancel()
        for (_, t) in folderTasks { t.cancel() }
        folderTasks.removeAll()
        indexTask?.cancel()

        workspaceRoot = stdRoot
        expandedPaths = [rootPath]
        loadingPaths = []
        folderChildrenByPath = [:]
        flatTreeRows = []
        quickOpenItems = []
        quickOpenIndexedRoot = nil
        isQuickOpenIndexing = false
        isWorkspaceLoading = true
        treeVersion += 1

        if selectInitialFile {
            currentFile = nil
            documentPayload = .empty
            documentVersion += 1
            currentDiff = nil
        }

        refreshGit(for: stdRoot)

        // Load top-level directory completely off the main thread via POSIX readdir
        workspaceTask = Task {
            let children = await FileTreeScanner.childrenAsync(of: stdRoot)
            guard !Task.isCancelled, self.workspaceRoot?.path == rootPath else { return }
            self.folderChildrenByPath[rootPath] = children
            self.isWorkspaceLoading = false
            self.rebuildFlatTree()

            if selectInitialFile && self.currentFile == nil {
                if let readme = children.first(where: { !$0.isDirectory && $0.name.lowercased().hasPrefix("readme") }) {
                    self.selectFile(readme.url)
                } else if let firstFile = children.first(where: { !$0.isDirectory }) {
                    self.selectFile(firstFile.url)
                }
            }
        }
    }

    func toggleFolder(_ dir: URL) {
        let std = dir.standardizedFileURL
        let path = std.path
        if expandedPaths.contains(path) {
            expandedPaths.remove(path)
            folderTasks[path]?.cancel()
            folderTasks.removeValue(forKey: path)
            loadingPaths.remove(path)
            rebuildFlatTree()
            return
        }

        expandedPaths.insert(path)
        if folderChildrenByPath[path] != nil {
            rebuildFlatTree()
            return
        }

        loadingPaths.insert(path)
        rebuildFlatTree()

        folderTasks[path]?.cancel()
        folderTasks[path] = Task {
            let children = await FileTreeScanner.childrenAsync(of: std)
            guard !Task.isCancelled else { return }
            self.folderTasks.removeValue(forKey: path)
            self.loadingPaths.remove(path)
            self.folderChildrenByPath[path] = children
            if self.expandedPaths.contains(path) {
                self.rebuildFlatTree()
            }
        }
    }

    func selectFile(_ url: URL, preferredMode: ReaderMode? = nil) {
        let std = url.standardizedFileURL
        let info = FileInfo(url: std)
        currentFile = info
        wordWrap = info.defaultWordWrap

        if !isNavigatingHistory {
            if historyIndex < 0 || history[historyIndex].path != std.path {
                if historyIndex + 1 < history.count {
                    history.removeSubrange((historyIndex + 1)...)
                }
                history.append(std)
                if history.count > 60 {
                    history.removeFirst()
                }
                historyIndex = history.count - 1
                historyVersion += 1
            }
        }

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

        // If the opened file is in a nested repo (e.g. opened ~/Workspace and clicked inside a project), resolve its git repo!
        let needsRepoRefresh: Bool
        if let repo = gitRepo {
            let repoPath = repo.rootURL.standardizedFileURL.path
            needsRepoRefresh = !std.path.hasPrefix(repoPath + "/")
        } else {
            needsRepoRefresh = true
        }

        if needsRepoRefresh {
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
            let rootPath = root.standardizedFileURL.path
            let expandedSnapshot = Array(expandedPaths)
            Task {
                for path in expandedSnapshot {
                    let children = await FileTreeScanner.childrenAsync(of: URL(fileURLWithPath: path, isDirectory: true))
                    guard !Task.isCancelled, self.workspaceRoot?.standardizedFileURL.path == rootPath else { return }
                    self.folderChildrenByPath[path] = children
                }
                self.rebuildFlatTree()
            }
            quickOpenIndexedRoot = nil
            if isQuickOpenPresented {
                ensureQuickOpenIndex()
            }
            refreshGit(for: currentFile?.url ?? root)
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

    func reloadDiff(force: Bool = false) {
        diffTask?.cancel()
        guard let file = currentFile, let repo = gitRepo else {
            currentDiff = nil
            isDiffLoading = false
            return
        }
        let scope = diffScope
        let cacheKey = "\(file.url.standardizedFileURL.path)|\(scope.rawValue)|\(gitVersion)"
        if !force, let cached = diffCache[cacheKey] {
            currentDiff = cached
            isDiffLoading = false
            return
        }
        isDiffLoading = true
        diffTask = Task {
            let output = await GitService.diff(for: file.url, repoRoot: repo.rootURL, scope: scope)
            guard !Task.isCancelled else { return }
            if self.diffCache.count > 24 { self.diffCache.removeAll(keepingCapacity: true) }
            self.diffCache[cacheKey] = output
            self.currentDiff = output
            self.isDiffLoading = false
        }
    }

    func ensureQuickOpenIndex() {
        guard let root = workspaceRoot else { return }
        if quickOpenIndexedRoot == root && !quickOpenItems.isEmpty { return }
        indexTask?.cancel()
        isQuickOpenIndexing = true
        let repoRoot = gitRepo?.rootURL
        indexTask = Task {
            let items = await FileTreeScanner.indexFiles(in: root, gitRepoRoot: repoRoot)
            guard !Task.isCancelled, self.workspaceRoot == root else { return }
            self.quickOpenItems = items
            self.quickOpenIndexedRoot = root
            self.isQuickOpenIndexing = false
            self.quickOpenVersion += 1
        }
    }

    // MARK: - Private Helpers

    private func rebuildFlatTree() {
        guard let root = workspaceRoot else {
            flatTreeRows = []
            treeVersion += 1
            return
        }
        flatTreeRows = FileTreeScanner.flatten(
            rootPath: root.standardizedFileURL.path,
            childrenByPath: folderChildrenByPath,
            expandedPaths: expandedPaths,
            loadingPaths: loadingPaths
        )
        treeVersion += 1
    }

    private func handleWatchedFileChanged() {
        loadCurrentFileContent(preserveScroll: true)
        if let repo = gitRepo {
            refreshGit(for: repo.rootURL)
        }
        if viewMode == .diff {
            reloadDiff(force: true)
        }
    }

    private func cacheStore(path: String, mtime: TimeInterval, size: Int64, payload: DocumentPayload) {
        // Keep total cached memory bounded (< ~12 MB)
        guard size <= 2_000_000 else { return }
        documentCache[path] = CachedDocument(mtime: mtime, size: size, payload: payload)
        documentCacheOrder.removeAll { $0 == path }
        documentCacheOrder.append(path)
        while documentCacheOrder.count > maxCachedDocuments {
            let evicted = documentCacheOrder.removeFirst()
            documentCache.removeValue(forKey: evicted)
        }
    }

    private func loadCurrentFileContent(preserveScroll: Bool) {
        fileLoadTask?.cancel()
        chunkStateTask?.cancel()
        guard let file = currentFile else { return }
        let url = file.url
        let path = url.standardizedFileURL.path
        let lang = file.language

        // Instant synchronous LRU cache hit when switching back to a recently read file
        if !preserveScroll, let cached = documentCache[path],
           let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           let mdate = attrs[.modificationDate] as? Date,
           size == cached.size && abs(mdate.timeIntervalSince1970 - cached.mtime) < 0.001 {
            self.isBinaryFile = false
            self.loadError = nil
            self.documentPayload = cached.payload
            self.lineCount = cached.payload.lineIndex.lineCount
            self.documentVersion += 1
            return
        }

        fileLoadTask = Task {
            let result: (payload: DocumentPayload, isBinary: Bool, error: String?, mtime: TimeInterval, size: Int64, needsAsyncChunks: Bool) = await Task.detached(priority: .userInitiated) {
                do {
                    let attrs = try FileManager.default.attributesOfItem(atPath: path)
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    if size > 100_000_000 {
                        return (.empty, false, "File is \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) — exceeds 100 MB reader limit.", mtime, size, false)
                    }
                    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                    if FileInfo.isProbablyBinary(data) {
                        return (.empty, true, nil, mtime, size, false)
                    }
                    // Zero-copy mmap indexing: NEVER copies the whole file into a Swift String!
                    let lineIndex = LineIndex(utf8Data: data)
                    let isHuge = lineIndex.lineCount > 25_000
                    let chunkSize = 64
                    let initialStates: [LexerState]
                    if lang == .plain || data.isEmpty {
                        initialStates = []
                    } else if isHuge {
                        // Stage 1 instant open: deliver chunk 0 immediately so frame 1 paints in <3ms!
                        initialStates = [.normal]
                    } else {
                        initialStates = SyntaxHighlighter.computeChunkStates(
                            utf8Data: data,
                            lineIndex: lineIndex,
                            language: lang,
                            chunkSize: chunkSize
                        )
                    }
                    let payload = DocumentPayload(fileURL: url, mappedData: data, lineIndex: lineIndex, chunkSize: chunkSize, chunkStates: initialStates)
                    return (payload, false, nil, mtime, size, isHuge && lang != .plain && !data.isEmpty)
                } catch {
                    return (.empty, false, error.localizedDescription, 0, 0, false)
                }
            }.value

            guard !Task.isCancelled else { return }
            self.isBinaryFile = result.isBinary
            self.loadError = result.error
            if !result.isBinary && result.error == nil {
                self.cacheStore(path: path, mtime: result.mtime, size: result.size, payload: result.payload)
            }
            if !preserveScroll || self.documentPayload.fileURL != result.payload.fileURL || self.documentPayload.mappedData != result.payload.mappedData {
                self.documentPayload = result.payload
                self.lineCount = result.payload.lineIndex.lineCount
                self.documentVersion += 1
            }

            // Stage 2: compute remaining chunk lexer states for massive (>25k line) files directly on mmap bytes
            if result.needsAsyncChunks {
                let targetPayload = result.payload
                self.chunkStateTask = Task {
                    let fullStates = await Task.detached(priority: .utility) {
                        SyntaxHighlighter.computeChunkStates(
                            utf8Data: targetPayload.mappedData,
                            lineIndex: targetPayload.lineIndex,
                            language: lang,
                            chunkSize: targetPayload.chunkSize
                        )
                    }.value
                    guard !Task.isCancelled else { return }
                    targetPayload.updateChunkStates(fullStates)
                }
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
                self.gitChangesCount = changes.count
                var map: [String: GitChangeStatus] = [:]
                map.reserveCapacity(changes.count)
                for c in changes {
                    map[c.url.standardizedFileURL.path] = c.status
                }
                self.gitStatusByPath = map
                self.gitVersion += 1
                if self.viewMode == .diff {
                    self.reloadDiff()
                }
            } else {
                self.gitChanges = []
                self.gitChangesCount = 0
                self.gitStatusByPath = [:]
                self.gitVersion += 1
                self.currentDiff = nil
            }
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
