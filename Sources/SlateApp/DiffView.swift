import AppKit
import CoreText
import SlateCore
import SwiftUI

struct DiffContainerView: View {
    @Bindable var state: AppState

    var body: some View {
        let p = state.palette
        VStack(spacing: 0) {
            // Minimal Diff Sub-bar
            HStack(spacing: 12) {
                // Scope switcher
                HStack(spacing: 2) {
                    ForEach(DiffScope.allCases, id: \.self) { scope in
                        Button {
                            state.setDiffScope(scope)
                        } label: {
                            Text(scope.rawValue)
                                .font(.system(size: 11.5, weight: state.diffScope == scope ? .semibold : .regular))
                                .foregroundStyle(state.diffScope == scope ? p.ink.color : p.inkSecondary.color)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(state.diffScope == scope ? p.surfaceElevated.color : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(p.sidebar.color)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.color, lineWidth: 0.75))
                )

                if let diff = state.currentDiff, !diff.document.isEmpty {
                    HStack(spacing: 6) {
                        if diff.document.additions > 0 {
                            Text("+\(diff.document.additions)")
                                .foregroundStyle(p.diffAddedText.color)
                        }
                        if diff.document.deletions > 0 {
                            Text("-\(diff.document.deletions)")
                                .foregroundStyle(p.diffRemovedText.color)
                        }
                    }
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))

                    Text(diff.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(p.inkMuted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                // Hunk jump buttons
                if let diff = state.currentDiff, diff.document.unifiedHunkRowIndices.count > 1 {
                    HStack(spacing: 2) {
                        Button {
                            state.jumpHunk(delta: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10.5, weight: .medium))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(p.inkSecondary.color)
                        .help("Previous Hunk (⌘↑)")

                        Button {
                            state.jumpHunk(delta: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10.5, weight: .medium))
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(p.inkSecondary.color)
                        .help("Next Hunk (⌘↓)")
                    }
                }

                // Unified / Split layout toggle
                HStack(spacing: 2) {
                    ForEach(DiffLayout.allCases, id: \.self) { layout in
                        Button {
                            state.diffLayout = layout
                        } label: {
                            Text(layout.rawValue)
                                .font(.system(size: 11.5, weight: state.diffLayout == layout ? .semibold : .regular))
                                .foregroundStyle(state.diffLayout == layout ? p.ink.color : p.inkSecondary.color)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(state.diffLayout == layout ? p.surfaceElevated.color : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(p.sidebar.color)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.border.color, lineWidth: 0.75))
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(p.chrome.color)

            Rectangle().fill(p.border.color).frame(height: 0.75)

            // Diff Canvas
            if state.gitRepo == nil {
                emptyState(
                    title: "Not inside a Git repository",
                    subtitle: "Open a folder tracked by Git to inspect diffs.",
                    actionTitle: nil,
                    action: {}
                )
            } else if state.isDiffLoading && state.currentDiff == nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(p.canvas.color)
            } else if let diff = state.currentDiff {
                if diff.document.isBinary {
                    emptyState(
                        title: "Binary file changed",
                        subtitle: "Text diff is unavailable for binary files.",
                        actionTitle: nil,
                        action: {}
                    )
                } else if diff.document.isEmpty {
                    emptyState(
                        title: state.diffScope == .workingTree
                            ? "Working tree is clean"
                            : (state.diffScope == .staged ? "No staged changes" : "No commit diff for this file"),
                        subtitle: state.diffScope == .lastCommit
                            ? "This file has no recorded Git history yet."
                            : "No differences in \(state.currentFile?.url.lastPathComponent ?? "this file").",
                        actionTitle: state.diffScope != .lastCommit ? "View Last Commit" : nil,
                        action: { state.setDiffScope(.lastCommit) }
                    )
                } else {
                    DiffTableView(
                        document: diff.document,
                        language: state.currentFile?.language ?? .plain,
                        layout: state.diffLayout,
                        palette: p,
                        fontSize: state.fontSize,
                        hunkJumpDelta: state.hunkJumpDelta,
                        hunkJumpTrigger: state.hunkJumpTrigger
                    )
                }
            } else {
                emptyState(
                    title: "No diff loaded",
                    subtitle: "Select a file to inspect its Git diff.",
                    actionTitle: nil,
                    action: {}
                )
            }
        }
    }

    @ViewBuilder
    private func emptyState(title: String, subtitle: String, actionTitle: String?, action: @escaping () -> Void) -> some View {
        let p = state.palette
        VStack(spacing: 10) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(p.ink.color)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(p.inkMuted.color)
            if let actionTitle {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(p.accent.color)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(p.accentSoft.color)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(p.accent.color.opacity(0.35), lineWidth: 0.75))
                        )
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.canvas.color)
    }
}

// MARK: - Virtualized 120fps AppKit Diff Table

private struct DiffTableView: NSViewRepresentable {
    let document: DiffDocument
    let language: Language
    let layout: DiffLayout
    let palette: SlatePalette
    let fontSize: CGFloat
    let hunkJumpDelta: Int
    let hunkJumpTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 400))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = palette.canvas.nsColor

        let table = CopyableDiffTableView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        table.headerView = nil
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.focusRingType = .none
        table.backgroundColor = palette.canvas.nsColor
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .noColumnAutoresizing

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))
        column.width = 900
        column.minWidth = 200
        column.maxWidth = 200_000
        column.resizingMask = []
        table.addTableColumn(column)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.onCopySelected = { [weak coord = context.coordinator] in
            coord?.copySelectedLines()
        }

        scrollView.documentView = table
        context.coordinator.attach(scrollView: scrollView, tableView: table)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            document: document,
            language: language,
            layout: layout,
            palette: palette,
            fontSize: fontSize,
            hunkJumpDelta: hunkJumpDelta,
            hunkJumpTrigger: hunkJumpTrigger
        )
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var tableView: NSTableView?
        weak var scrollView: NSScrollView?

        private var document: DiffDocument = .empty
        private var language: Language = .plain
        private var layout: DiffLayout = .unified
        private var palette: SlatePalette = .day
        private var fontSize: CGFloat = 13.5
        private var lastJumpTrigger: Int = 0
        private var currentHunkCursor: Int = -1
        private var maxUnifiedLineChars: Int = 80
        private var lastScrollOriginX: CGFloat = 0
        private let renderCache = DiffRenderCache()
        private var clipFrameObserver: NSObjectProtocol?
        private var clipBoundsObserver: NSObjectProtocol?

        private var rowHeight: CGFloat {
            ceil(fontSize * 1.56)
        }

        func attach(scrollView: NSScrollView, tableView: NSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView

            scrollView.contentView.postsFrameChangedNotifications = true
            clipFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updateColumnWidth()
                }
            }

            scrollView.contentView.postsBoundsChangedNotifications = true
            clipBoundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleHorizontalScroll()
                }
            }
        }

        func detach() {
            if let obs = clipFrameObserver { NotificationCenter.default.removeObserver(obs) }
            if let obs = clipBoundsObserver { NotificationCenter.default.removeObserver(obs) }
            clipFrameObserver = nil
            clipBoundsObserver = nil
        }

        private func handleHorizontalScroll() {
            guard layout == .unified, let scrollView, let tableView else { return }
            let newX = max(0, scrollView.contentView.bounds.minX)
            if abs(newX - lastScrollOriginX) > 0.25 {
                lastScrollOriginX = newX
                let visible = tableView.rows(in: tableView.visibleRect)
                guard visible.length > 0 else { return }
                for r in visible.location..<(visible.location + visible.length) {
                    if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? DiffRowCellView {
                        cell.scrollOriginX = newX
                        cell.needsDisplay = true
                    }
                }
            }
        }

        private func updateColumnWidth() {
            guard let scrollView, let tableView, let col = tableView.tableColumns.first else { return }
            let clipW = max(300, scrollView.contentSize.width)
            let desired: CGFloat
            if layout == .unified {
                let capped = min(maxUnifiedLineChars, 1500)
                let contentW: CGFloat = 132 + CGFloat(capped) * renderCache.charWidth + 48
                desired = max(clipW, ceil(contentW))
            } else {
                desired = clipW
            }
            if abs(col.width - desired) > 1 {
                col.width = desired
            }
        }

        func update(
            document: DiffDocument,
            language: Language,
            layout: DiffLayout,
            palette: SlatePalette,
            fontSize: CGFloat,
            hunkJumpDelta: Int,
            hunkJumpTrigger: Int
        ) {
            let docChanged = (document != self.document)
            let needsReload = docChanged ||
                (language != self.language) ||
                (layout != self.layout) ||
                (palette.mode != self.palette.mode) ||
                (abs(fontSize - self.fontSize) > 0.01)

            if docChanged {
                currentHunkCursor = -1
                var m = 80
                for row in document.unifiedRows {
                    if case .line(let l) = row {
                        let len = l.text.count
                        if len > m { m = len }
                    }
                }
                maxUnifiedLineChars = m
            }

            self.document = document
            self.language = language
            self.layout = layout
            self.palette = palette
            self.fontSize = fontSize

            if let scrollView, let tableView {
                scrollView.backgroundColor = palette.canvas.nsColor
                scrollView.hasHorizontalScroller = (layout == .unified)
                tableView.backgroundColor = palette.canvas.nsColor
                if needsReload {
                    renderCache.reset(language: language, palette: palette, fontSize: fontSize)
                    tableView.rowHeight = rowHeight
                    updateColumnWidth()
                    tableView.reloadData()
                    if layout == .split {
                        scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollView.contentView.bounds.minY))
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                        lastScrollOriginX = 0
                    }
                }
            }

            if hunkJumpTrigger != lastJumpTrigger {
                lastJumpTrigger = hunkJumpTrigger
                jumpHunk(delta: hunkJumpDelta)
            }
        }

        private func jumpHunk(delta: Int) {
            guard let tableView else { return }
            let hunks = layout == .unified ? document.unifiedHunkRowIndices : document.splitHunkRowIndices
            guard !hunks.isEmpty else { return }

            if currentHunkCursor < 0 {
                currentHunkCursor = delta >= 0 ? 0 : hunks.count - 1
            } else {
                currentHunkCursor = (currentHunkCursor + delta + hunks.count) % hunks.count
            }
            let targetRow = hunks[currentHunkCursor]
            tableView.scrollRowToVisible(min(numberOfRows(in: tableView) - 1, targetRow + 6))
            tableView.scrollRowToVisible(targetRow)
        }

        func copySelectedLines() {
            guard let tableView else { return }
            let indices = tableView.selectedRowIndexes
            guard !indices.isEmpty else { return }
            var copied: [String] = []
            for row in indices {
                switch layout {
                case .unified:
                    guard row < document.unifiedRows.count else { continue }
                    switch document.unifiedRows[row] {
                    case .hunkHeader(let text, _): copied.append(text)
                    case .line(let line):
                        let prefix = line.kind == .added ? "+" : (line.kind == .removed ? "-" : " ")
                        copied.append(prefix + line.text)
                    }
                case .split:
                    guard row < document.splitRows.count else { continue }
                    switch document.splitRows[row] {
                    case .hunkHeader(let text, _): copied.append(text)
                    case .pair(let left, let right):
                        if let r = right { copied.append(r.text) }
                        else if let l = left { copied.append(l.text) }
                    }
                }
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(copied.joined(separator: "\n"), forType: .string)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            layout == .unified ? document.unifiedRows.count : document.splitRows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let isHunk: Bool
            if layout == .unified, row < document.unifiedRows.count, case .hunkHeader = document.unifiedRows[row] {
                isHunk = true
            } else if layout == .split, row < document.splitRows.count, case .hunkHeader = document.splitRows[row] {
                isHunk = true
            } else {
                isHunk = false
            }
            return isHunk ? max(26, rowHeight + 6) : rowHeight
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cellID = NSUserInterfaceItemIdentifier("DiffRowCell")
            let cell = (tableView.makeView(withIdentifier: cellID, owner: self) as? DiffRowCellView)
                ?? DiffRowCellView(frame: .zero)
            cell.identifier = cellID
            cell.isRowSelected = tableView.selectedRowIndexes.contains(row)
            cell.scrollOriginX = (layout == .unified) ? max(0, scrollView?.contentView.bounds.minX ?? 0) : 0

            if layout == .unified {
                cell.configureUnified(
                    rowIndex: row,
                    row: document.unifiedRows[row],
                    palette: palette,
                    renderCache: renderCache
                )
            } else {
                cell.configureSplit(
                    rowIndex: row,
                    row: document.splitRows[row],
                    palette: palette,
                    renderCache: renderCache
                )
            }
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard let tableView else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            for r in visible.location..<(visible.location + visible.length) {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? DiffRowCellView {
                    let sel = tableView.selectedRowIndexes.contains(r)
                    if cell.isRowSelected != sel {
                        cell.isRowSelected = sel
                        cell.needsDisplay = true
                    }
                }
            }
        }
    }
}

private final class CopyableDiffTableView: NSTableView {
    var onCopySelected: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        onCopySelected?()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return !selectedRowIndexes.isEmpty
        }
        return super.validateUserInterfaceItem(item)
    }
}

/// Caches syntax-highlighted & intraline-emphasized `NSAttributedString`s for diff rows
/// so scrolling through huge diffs does zero re-tokenization per frame.
@MainActor
private final class DiffRenderCache {
    var language: Language = .plain
    var palette: SlatePalette = .day
    var fontSize: CGFloat = 13.5
    var codeFont: NSFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
    var numFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    var fontAscent: CGFloat = 11.0
    var charWidth: CGFloat = 8.1
    let lineNumberDrawer = LineNumberGlyphDrawer()
    var hunkAttrs: [NSAttributedString.Key: Any] = [:]

    // Cached CGColors (zero per-frame NSColor allocations)
    var canvasCG: CGColor = NSColor.black.cgColor
    var borderCG: CGColor = NSColor.separatorColor.cgColor
    var subtleBorderCG: CGColor = NSColor.separatorColor.cgColor
    var selectionRowCG: CGColor = NSColor.selectedTextBackgroundColor.cgColor
    var splitEmptyCG: CGColor = NSColor.controlBackgroundColor.cgColor
    var hunkBgCG: CGColor = NSColor.controlBackgroundColor.cgColor
    var addedBgCG: CGColor = NSColor.systemGreen.cgColor
    var addedWordBgCG: CGColor = NSColor.systemGreen.cgColor
    var removedBgCG: CGColor = NSColor.systemRed.cgColor
    var removedWordBgCG: CGColor = NSColor.systemRed.cgColor
    var signAddedAttrs: [NSAttributedString.Key: Any] = [:]
    var signRemovedAttrs: [NSAttributedString.Key: Any] = [:]
    var signContextAttrs: [NSAttributedString.Key: Any] = [:]

    private var tokenColors: [TokenKind: NSColor] = [:]
    private var lineCache: [Int: CTLine] = [:]
    private let maxCachedLines = 600

    func reset(language: Language, palette: SlatePalette, fontSize: CGFloat) {
        self.language = language
        self.palette = palette
        self.fontSize = fontSize
        self.codeFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        self.numFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, fontSize - 1.5), weight: .regular)
        self.fontAscent = codeFont.ascender
        self.charWidth = ("M" as NSString).size(withAttributes: [.font: codeFont]).width
        self.lineNumberDrawer.configure(font: numFont, color: palette.gutterText.nsColor)

        self.canvasCG = palette.canvas.nsColor.cgColor
        self.borderCG = palette.border.nsColor.cgColor
        self.subtleBorderCG = palette.subtleBorder.nsColor.cgColor
        self.selectionRowCG = palette.selectionRow.nsColor.cgColor
        self.splitEmptyCG = palette.sidebar.nsColor.withAlphaComponent(0.45).cgColor
        self.hunkBgCG = palette.diffHunkBg.nsColor.cgColor
        self.addedBgCG = palette.diffAddedBg.nsColor.cgColor
        self.addedWordBgCG = palette.diffAddedWordBg.nsColor.cgColor
        self.removedBgCG = palette.diffRemovedBg.nsColor.cgColor
        self.removedWordBgCG = palette.diffRemovedWordBg.nsColor.cgColor

        self.signAddedAttrs = [.font: codeFont, .foregroundColor: palette.diffAddedText.nsColor]
        self.signRemovedAttrs = [.font: codeFont, .foregroundColor: palette.diffRemovedText.nsColor]
        self.signContextAttrs = [.font: codeFont, .foregroundColor: palette.gutterText.nsColor]
        self.hunkAttrs = [.font: numFont, .foregroundColor: palette.diffHunkText.nsColor]

        self.tokenColors = [
            .keyword: palette.synKeyword.nsColor,
            .type: palette.synType.nsColor,
            .string: palette.synString.nsColor,
            .number: palette.synNumber.nsColor,
            .comment: palette.synComment.nsColor,
            .function: palette.synFunction.nsColor,
            .property: palette.synProperty.nsColor,
            .tag: palette.synTag.nsColor,
            .attribute: palette.synAttribute.nsColor,
            .heading: palette.synHeading.nsColor,
            .punctuation: palette.synPunctuation.nsColor
        ]
        self.lineCache.removeAll(keepingCapacity: true)
    }

    func ctLine(for line: DiffLine, cacheKey: Int) -> CTLine {
        if let hit = lineCache[cacheKey] {
            return hit
        }
        let hasTabs = line.text.contains("\t")
        let displayText = hasTabs ? line.text.replacingOccurrences(of: "\t", with: "    ") : line.text
        let attributed = NSMutableAttributedString(
            string: displayText,
            attributes: [
                .font: codeFont,
                .foregroundColor: palette.ink.nsColor
            ]
        )

        if language != .plain && !displayText.isEmpty {
            var state: LexerState = .normal
            let tokens = SyntaxHighlighter.tokenizeLine(displayText, language: language, state: &state)
            let maxLen = attributed.length
            for tok in tokens where tok.kind != .plain {
                if let color = tokenColors[tok.kind], tok.location + tok.length <= maxLen {
                    attributed.addAttribute(.foregroundColor, value: color, range: tok.nsRange)
                }
            }
        }

        let ct = CTLineCreateWithAttributedString(attributed)
        if lineCache.count >= maxCachedLines {
            lineCache.removeAll(keepingCapacity: true)
        }
        lineCache[cacheKey] = ct
        return ct
    }
}

/// Ultra-fast direct-drawing diff row (handles both Unified and Split modes with zero AutoLayout overhead).
private final class DiffRowCellView: NSView {
    enum Content {
        case none
        case unified(UnifiedDiffRow)
        case split(SplitDiffRow)
    }

    private var rowIndex: Int = 0
    private var content: Content = .none
    private var palette: SlatePalette = .day
    private weak var renderCache: DiffRenderCache?
    var isRowSelected: Bool = false
    var scrollOriginX: CGFloat = 0

    override var isFlipped: Bool { true }

    func configureUnified(rowIndex: Int, row: UnifiedDiffRow, palette: SlatePalette, renderCache: DiffRenderCache) {
        self.rowIndex = rowIndex
        self.content = .unified(row)
        self.palette = palette
        self.renderCache = renderCache
        needsDisplay = true
    }

    func configureSplit(rowIndex: Int, row: SplitDiffRow, palette: SlatePalette, renderCache: DiffRenderCache) {
        self.rowIndex = rowIndex
        self.content = .split(row)
        self.palette = palette
        self.renderCache = renderCache
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let cache = renderCache, let ctx = NSGraphicsContext.current?.cgContext else { return }

        switch content {
        case .none:
            return

        case .unified(let row):
            switch row {
            case .hunkHeader(let text, _):
                drawHunkHeader(text, cache: cache, ctx: ctx)
            case .line(let line):
                drawUnifiedLine(line, cache: cache, ctx: ctx)
            }

        case .split(let row):
            switch row {
            case .hunkHeader(let text, _):
                drawHunkHeader(text, cache: cache, ctx: ctx)
            case .pair(let left, let right):
                let midX = floor(bounds.width * 0.5)
                let leftRect = NSRect(x: 0, y: 0, width: midX, height: bounds.height)
                let rightRect = NSRect(x: midX + 1, y: 0, width: max(0, bounds.width - midX - 1), height: bounds.height)
                drawSplitHalf(left, in: leftRect, isLeft: true, cache: cache, ctx: ctx)
                ctx.setFillColor(cache.borderCG)
                ctx.fill(CGRect(x: midX, y: 0, width: 1, height: bounds.height))
                drawSplitHalf(right, in: rightRect, isLeft: false, cache: cache, ctx: ctx)
            }
        }

        if isRowSelected {
            ctx.setFillColor(cache.selectionRowCG)
            ctx.fill(bounds)
        }
    }

    private func drawHunkHeader(_ text: String, cache: DiffRenderCache, ctx: CGContext) {
        ctx.setFillColor(cache.hunkBgCG)
        ctx.fill(bounds)
        ctx.setFillColor(cache.subtleBorderCG)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 0.5))
        ctx.fill(CGRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5))

        let y = (bounds.height - cache.numFont.pointSize - 2) * 0.5
        (text as NSString).draw(at: NSPoint(x: max(0, scrollOriginX) + 14, y: y), withAttributes: cache.hunkAttrs)
    }

    private func drawUnifiedLine(_ line: DiffLine, cache: DiffRenderCache, ctx: CGContext) {
        let bgCG = backgroundCGColor(for: line.kind, cache: cache)
        ctx.setFillColor(bgCG)
        ctx.fill(bounds)

        let numColW: CGFloat = 46
        let signColW: CGFloat = 22
        let gutterW = numColW * 2 + 8
        let stickyX = max(0, scrollOriginX)
        let codeX = gutterW + signColW + 4
        let visibleCodeStartX = stickyX + gutterW + signColW

        let clipRect = NSRect(x: visibleCodeStartX, y: 0, width: max(10, bounds.width - visibleCodeStartX - 12), height: bounds.height)
        drawCTDiffLine(line, cacheKey: rowIndex &* 2, textOriginX: codeX, in: clipRect, cache: cache, ctx: ctx)

        let stickyRect = CGRect(x: stickyX, y: 0, width: gutterW + signColW, height: bounds.height)
        ctx.setFillColor(cache.canvasCG)
        ctx.fill(stickyRect)
        ctx.setFillColor(bgCG)
        ctx.fill(stickyRect)

        ctx.setFillColor(cache.subtleBorderCG)
        ctx.fill(CGRect(x: stickyX + gutterW, y: 0, width: 1, height: bounds.height))

        if let oldN = line.oldLine {
            cache.lineNumberDrawer.drawRightAligned(oldN, rightEdgeX: stickyX + numColW - 2, rowMinY: 0, rowHeight: bounds.height, in: ctx)
        }
        if let newN = line.newLine {
            cache.lineNumberDrawer.drawRightAligned(newN, rightEdgeX: stickyX + numColW * 2 - 4, rowMinY: 0, rowHeight: bounds.height, in: ctx)
        }

        if line.kind != .context {
            let sign: NSString = line.kind == .added ? "+" : "-"
            let attrs = line.kind == .added ? cache.signAddedAttrs : cache.signRemovedAttrs
            let codeY = (bounds.height - cache.codeFont.pointSize - 3) * 0.5
            sign.draw(at: NSPoint(x: stickyX + gutterW + 7, y: codeY), withAttributes: attrs)
        }
    }

    private func drawSplitHalf(_ line: DiffLine?, in rect: NSRect, isLeft: Bool, cache: DiffRenderCache, ctx: CGContext) {
        guard let line else {
            ctx.setFillColor(cache.splitEmptyCG)
            ctx.fill(rect)
            return
        }

        ctx.setFillColor(backgroundCGColor(for: line.kind, cache: cache))
        ctx.fill(rect)

        let numW: CGFloat = 44
        let numVal = isLeft ? line.oldLine : line.newLine
        if let n = numVal {
            cache.lineNumberDrawer.drawRightAligned(n, rightEdgeX: rect.minX + numW - 6, rowMinY: rect.minY, rowHeight: rect.height, in: ctx)
        }

        ctx.setFillColor(cache.subtleBorderCG)
        ctx.fill(CGRect(x: rect.minX + numW, y: rect.minY, width: 1, height: rect.height))

        if line.kind != .context {
            let sign: NSString = line.kind == .added ? "+" : "-"
            let attrs = line.kind == .added ? cache.signAddedAttrs : cache.signRemovedAttrs
            let codeY = (rect.height - cache.codeFont.pointSize - 3) * 0.5
            sign.draw(at: NSPoint(x: rect.minX + numW + 6, y: codeY), withAttributes: attrs)
        }

        let codeX = rect.minX + numW + 20
        let clipRect = NSRect(x: codeX, y: rect.minY, width: max(10, rect.maxX - codeX - 8), height: rect.height)
        drawCTDiffLine(line, cacheKey: rowIndex &* 2 + (isLeft ? 0 : 1), textOriginX: codeX, in: clipRect, cache: cache, ctx: ctx)
    }

    private func drawCTDiffLine(_ line: DiffLine, cacheKey: Int, textOriginX: CGFloat, in clipRect: NSRect, cache: DiffRenderCache, ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: clipRect)

        let ct = cache.ctLine(for: line, cacheKey: cacheKey)

        if !line.emphasizedRanges.isEmpty && !line.text.contains("\t") {
            ctx.setFillColor(line.kind == .added ? cache.addedWordBgCG : cache.removedWordBgCG)
            for r in line.emphasizedRanges {
                let startX = textOriginX + CTLineGetOffsetForStringIndex(ct, r.location, nil)
                let endX = textOriginX + CTLineGetOffsetForStringIndex(ct, r.location + r.length, nil)
                let pill = CGRect(x: startX, y: clipRect.minY + 1, width: max(3, endX - startX), height: clipRect.height - 2)
                ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
                ctx.fillPath()
            }
        }

        let baselineY = floor(clipRect.minY + (clipRect.height - cache.codeFont.pointSize) * 0.5 + cache.fontAscent)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: textOriginX, y: baselineY)
        CTLineDraw(ct, ctx)
        ctx.restoreGState()
    }

    private func backgroundCGColor(for kind: DiffLineKind, cache: DiffRenderCache) -> CGColor {
        switch kind {
        case .context: return cache.canvasCG
        case .added: return cache.addedBgCG
        case .removed: return cache.removedBgCG
        }
    }
}
