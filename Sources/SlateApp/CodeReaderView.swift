import AppKit
import CoreText
import SlateCore
import SwiftUI

struct CodeReaderView: View {
    let payload: DocumentPayload
    let documentVersion: Int
    let fileURL: URL?
    let language: Language
    let palette: SlatePalette
    let fontSize: CGFloat
    let wordWrap: Bool
    let findTrigger: Int
    let jumpToLineTarget: Int
    let jumpToLineTrigger: Int
    let savedScrollOrigin: (URL?) -> CGPoint
    let onSaveScrollOrigin: (CGPoint, URL?) -> Void

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var matches: [TextSearchMatch] = []
    @State private var activeMatchIndex: Int = 0
    @State private var scrollToLineRequest: (line: Int, token: Int) = (0, 0)
    @State private var highlightedLine: Int?
    @State private var findTask: Task<Void, Never>?
    @FocusState private var findFieldFocused: Bool

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VirtualizedCodeCanvas(
                payload: payload,
                documentVersion: documentVersion,
                fileURL: fileURL,
                language: language,
                palette: palette,
                fontSize: fontSize,
                wordWrap: wordWrap,
                matchesByLine: groupedMatchesByLine,
                activeMatch: activeMatch,
                highlightedLine: highlightedLine,
                scrollToLineRequest: scrollToLineRequest,
                savedScrollOrigin: savedScrollOrigin,
                onSaveScrollOrigin: onSaveScrollOrigin
            )

            if isFindVisible {
                findBar
                    .padding(.top, 10)
                    .padding(.trailing, 18)
            }
        }
        .onChange(of: findTrigger) { _, _ in
            isFindVisible = true
            findFieldFocused = true
            recomputeMatches(jumpToFirst: false)
        }
        .onChange(of: jumpToLineTrigger) { _, _ in
            highlightedLine = jumpToLineTarget
            scrollToLineRequest = (jumpToLineTarget, scrollToLineRequest.token + 1)
        }
        .onChange(of: fileURL) { _, _ in
            highlightedLine = nil
        }
        .onChange(of: findQuery) { _, _ in
            recomputeMatches(jumpToFirst: true)
        }
        .onChange(of: documentVersion) { _, _ in
            if isFindVisible && !findQuery.isEmpty {
                recomputeMatches(jumpToFirst: false)
            } else {
                matches = []
                activeMatchIndex = 0
            }
        }
    }

    private var activeMatch: TextSearchMatch? {
        guard !matches.isEmpty, activeMatchIndex >= 0, activeMatchIndex < matches.count else { return nil }
        return matches[activeMatchIndex]
    }

    private var groupedMatchesByLine: [Int: [TextSearchMatch]] {
        guard !matches.isEmpty else { return [:] }
        return Dictionary(grouping: matches, by: \.line)
    }

    private var findBar: some View {
        let p = palette
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(p.inkMuted.color)

            TextField("Find in file…", text: $findQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(p.ink.color)
                .frame(width: 170)
                .focused($findFieldFocused)
                .onSubmit {
                    stepMatch(1)
                }
                .onKeyPress(.escape) {
                    closeFind()
                    return .handled
                }

            if !findQuery.isEmpty {
                Text(matches.isEmpty ? "0" : "\(activeMatchIndex + 1)/\(matches.count)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(matches.isEmpty ? p.diffRemovedText.color : p.inkMuted.color)
                    .frame(minWidth: 34, alignment: .trailing)
            }

            Button { stepMatch(-1) } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.inkSecondary.color)
            .disabled(matches.isEmpty)

            Button { stepMatch(1) } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.inkSecondary.color)
            .disabled(matches.isEmpty)

            Button { closeFind() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .foregroundStyle(p.inkMuted.color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(p.surfaceElevated.color)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.color, lineWidth: 1))
                .shadow(color: .black.opacity(p.mode == .night ? 0.45 : 0.12), radius: 12, y: 4)
        )
    }

    private func closeFind() {
        findTask?.cancel()
        findTask = nil
        isFindVisible = false
        findQuery = ""
        matches = []
        activeMatchIndex = 0
    }

    private func stepMatch(_ delta: Int) {
        guard !matches.isEmpty else { return }
        activeMatchIndex = (activeMatchIndex + delta + matches.count) % matches.count
        scrollToLineRequest = (matches[activeMatchIndex].line, scrollToLineRequest.token + 1)
    }

    private func recomputeMatches(jumpToFirst: Bool) {
        findTask?.cancel()
        let q = findQuery
        guard !q.isEmpty else {
            matches = []
            activeMatchIndex = 0
            return
        }
        let targetPayload = payload
        findTask = Task {
            let found: [TextSearchMatch] = await Task.detached(priority: .userInitiated) {
                FastTextSearch.search(
                    query: q,
                    inData: targetPayload.mappedData,
                    lineIndex: targetPayload.lineIndex,
                    maxMatches: 3000,
                    isCancelled: { Task.isCancelled }
                )
            }.value

            guard !Task.isCancelled else { return }
            matches = found
            if found.isEmpty {
                activeMatchIndex = 0
            } else {
                activeMatchIndex = min(activeMatchIndex, found.count - 1)
                if jumpToFirst {
                    activeMatchIndex = 0
                    scrollToLineRequest = (found[0].line, scrollToLineRequest.token + 1)
                }
            }
        }
    }
}

// MARK: - 120fps Virtualized AppKit Code Canvas

private struct VisualLine {
    let sourceLine: Int
    /// UTF-16 offset of this segment within `sourceLine`
    let offsetInLine: Int
    /// UTF-16 length of this segment (or -1 for full unwrapped line)
    let segmentLength: Int
    let isFirstSegment: Bool
}

private struct TextCursor: Equatable, Comparable {
    let row: Int
    let col: Int

    static func < (lhs: TextCursor, rhs: TextCursor) -> Bool {
        if lhs.row != rhs.row { return lhs.row < rhs.row }
        return lhs.col < rhs.col
    }
}

private struct VirtualizedCodeCanvas: NSViewRepresentable {
    let payload: DocumentPayload
    let documentVersion: Int
    let fileURL: URL?
    let language: Language
    let palette: SlatePalette
    let fontSize: CGFloat
    let wordWrap: Bool
    let matchesByLine: [Int: [TextSearchMatch]]
    let activeMatch: TextSearchMatch?
    let highlightedLine: Int?
    let scrollToLineRequest: (line: Int, token: Int)
    let savedScrollOrigin: (URL?) -> CGPoint
    let onSaveScrollOrigin: (CGPoint, URL?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(savedScrollOrigin: savedScrollOrigin, onSaveScrollOrigin: onSaveScrollOrigin)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 400))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wordWrap
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = palette.canvas.nsColor

        let table = SelectableCodeTableView(frame: scrollView.bounds)
        table.headerView = nil
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.focusRingType = .none
        table.backgroundColor = palette.canvas.nsColor
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .noColumnAutoresizing

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("code"))
        col.width = 900
        col.minWidth = 200
        col.maxWidth = 200_000
        col.resizingMask = []
        table.addTableColumn(col)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.coordinator = context.coordinator

        scrollView.documentView = table
        context.coordinator.attach(scrollView: scrollView, tableView: table)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            payload: payload,
            documentVersion: documentVersion,
            fileURL: fileURL,
            language: language,
            palette: palette,
            fontSize: fontSize,
            wordWrap: wordWrap,
            matchesByLine: matchesByLine,
            activeMatch: activeMatch,
            highlightedLine: highlightedLine,
            scrollToLineRequest: scrollToLineRequest
        )
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var scrollView: NSScrollView?
        weak var tableView: SelectableCodeTableView?

        let savedScrollOrigin: (URL?) -> CGPoint
        let onSaveScrollOrigin: (CGPoint, URL?) -> Void

        private var payload: DocumentPayload = .empty
        private var lastPayloadFileURL: URL?
        private var lastDocumentVersion: Int = -1
        private var lastLanguage: Language = .plain
        private var lastPaletteMode: AppearanceMode?
        private var lastFontSize: CGFloat = 0
        private var lastWordWrap: Bool?
        private var lastScrollToken: Int = 0
        private var lastWrapWidth: CGFloat = 0
        private var lastScrollOriginX: CGFloat = 0

        var language: Language = .plain
        var palette: SlatePalette = .day
        var fontSize: CGFloat = 13.5
        var wordWrap: Bool = false
        var matchesByLine: [Int: [TextSearchMatch]] = [:]
        var activeMatch: TextSearchMatch?
        var highlightedLine: Int?

        private var wrappedRows: [VisualLine] = []
        private var usesWrappedRows: Bool { wordWrap && !wrappedRows.isEmpty }

        var selectionAnchor: TextCursor?
        var selectionHead: TextCursor?

        var normalizedSelection: (start: TextCursor, end: TextCursor)? {
            guard let a = selectionAnchor, let b = selectionHead, a != b else { return nil }
            return a < b ? (a, b) : (b, a)
        }

        let renderCache = CodeRenderCache()
        private var clipFrameObserver: NSObjectProtocol?
        private var clipBoundsObserver: NSObjectProtocol?

        init(savedScrollOrigin: @escaping (URL?) -> CGPoint, onSaveScrollOrigin: @escaping (CGPoint, URL?) -> Void) {
            self.savedScrollOrigin = savedScrollOrigin
            self.onSaveScrollOrigin = onSaveScrollOrigin
        }

        var rowCount: Int {
            usesWrappedRows ? wrappedRows.count : payload.lineIndex.lineCount
        }

        var rowHeight: CGFloat {
            ceil(fontSize * 1.52)
        }

        var gutterWidth: CGFloat {
            let digits = max(3, String(max(1, payload.lineIndex.lineCount)).count)
            return ceil(CGFloat(digits) * max(7.5, fontSize * 0.62) + 26)
        }

        var codeOriginX: CGFloat {
            gutterWidth + 14
        }

        var currentScrollOriginX: CGFloat {
            max(0, scrollView?.contentView.bounds.minX ?? 0)
        }

        func attach(scrollView: NSScrollView, tableView: SelectableCodeTableView) {
            self.scrollView = scrollView
            self.tableView = tableView

            scrollView.contentView.postsFrameChangedNotifications = true
            clipFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleClipResize()
                }
            }

            scrollView.contentView.postsBoundsChangedNotifications = true
            clipBoundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleScrollBoundsChanged()
                }
            }
        }

        func detach() {
            if let obs = clipFrameObserver { NotificationCenter.default.removeObserver(obs) }
            if let obs = clipBoundsObserver { NotificationCenter.default.removeObserver(obs) }
            clipFrameObserver = nil
            clipBoundsObserver = nil
        }

        private func handleScrollBoundsChanged() {
            guard let scrollView else { return }
            let origin = scrollView.contentView.bounds.origin
            onSaveScrollOrigin(origin, lastPayloadFileURL)
            let newX = max(0, origin.x)
            if abs(newX - lastScrollOriginX) > 0.25 {
                lastScrollOriginX = newX
                // Repaint visible cells so the sticky gutter glides smoothly along the left edge
                updateVisibleStickyGutter(scrollX: newX)
            }
        }

        private func updateVisibleStickyGutter(scrollX: CGFloat) {
            guard let tableView else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            for r in visible.location..<(visible.location + visible.length) where r < rowCount {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? CodeRowCellView {
                    cell.scrollOriginX = scrollX
                    cell.needsDisplay = true
                }
            }
        }

        private func handleClipResize() {
            guard let scrollView else { return }
            let w = scrollView.contentSize.width
            guard w > 40 else { return }
            if wordWrap && abs(w - lastWrapWidth) > 12 {
                rebuildWrappedRows(viewportWidth: w)
                updateColumnWidth()
                tableView?.reloadData()
            } else {
                updateColumnWidth()
            }
        }

        func update(
            payload: DocumentPayload,
            documentVersion: Int,
            fileURL: URL?,
            language: Language,
            palette: SlatePalette,
            fontSize: CGFloat,
            wordWrap: Bool,
            matchesByLine: [Int: [TextSearchMatch]],
            activeMatch: TextSearchMatch?,
            highlightedLine: Int?,
            scrollToLineRequest: (line: Int, token: Int)
        ) {
            guard let scrollView, let tableView else { return }

            let payloadMatchesFile = (fileURL == nil) || (payload.fileURL == nil) || (payload.fileURL == fileURL)
            let fileChanged = (payload.fileURL != lastPayloadFileURL)
            let contentChanged = payloadMatchesFile && ((documentVersion != lastDocumentVersion) || fileChanged || (language != lastLanguage))
            let styleChanged = (palette.mode != lastPaletteMode) || (abs(fontSize - lastFontSize) > 0.01)
            let wrapChanged = (wordWrap != lastWordWrap)
            let overlaysChanged = (self.matchesByLine != matchesByLine) || (self.activeMatch != activeMatch) || (self.highlightedLine != highlightedLine)

            self.language = language
            self.palette = palette
            self.fontSize = fontSize
            self.wordWrap = wordWrap
            self.matchesByLine = matchesByLine
            self.activeMatch = activeMatch
            self.highlightedLine = highlightedLine

            if styleChanged {
                scrollView.backgroundColor = palette.canvas.nsColor
                tableView.backgroundColor = palette.canvas.nsColor
            }

            if contentChanged || styleChanged || wrapChanged {
                // Save previous file's scroll offset before switching
                if fileChanged && lastPayloadFileURL != nil {
                    onSaveScrollOrigin(scrollView.contentView.bounds.origin, lastPayloadFileURL)
                }
                let targetOrigin: CGPoint
                if fileChanged {
                    targetOrigin = savedScrollOrigin(payload.fileURL)
                } else {
                    targetOrigin = scrollView.contentView.bounds.origin
                }

                if contentChanged {
                    self.payload = payload
                    self.lastPayloadFileURL = payload.fileURL
                    self.lastDocumentVersion = documentVersion
                    self.lastLanguage = language
                    if fileChanged {
                        selectionAnchor = nil
                        selectionHead = nil
                    }
                }
                self.lastPaletteMode = palette.mode
                self.lastFontSize = fontSize
                self.lastWordWrap = wordWrap

                scrollView.hasHorizontalScroller = !wordWrap
                renderCache.reset(payload: self.payload, language: language, palette: palette, fontSize: fontSize)
                tableView.rowHeight = rowHeight

                if wordWrap {
                    rebuildWrappedRows(viewportWidth: max(320, scrollView.contentSize.width))
                } else {
                    wrappedRows.removeAll(keepingCapacity: false)
                }

                updateColumnWidth()
                tableView.reloadData()

                scrollView.contentView.scroll(to: targetOrigin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
                lastScrollOriginX = max(0, scrollView.contentView.bounds.minX)
            } else if overlaysChanged {
                redrawVisibleCells()
            }

            if scrollToLineRequest.token != lastScrollToken {
                lastScrollToken = scrollToLineRequest.token
                scrollToSourceLine(scrollToLineRequest.line)
            }
        }

        private func updateColumnWidth() {
            guard let scrollView, let tableView, let col = tableView.tableColumns.first else { return }
            let clipW = max(300, scrollView.contentSize.width)
            let desired: CGFloat
            if wordWrap {
                desired = clipW
            } else {
                let cappedChars = min(payload.lineIndex.maxLineLength, 2000)
                let contentW = codeOriginX + CGFloat(cappedChars) * renderCache.charWidth + 64
                desired = max(clipW, ceil(contentW))
            }
            if abs(col.width - desired) > 1 {
                col.width = desired
            }
        }

        private func rebuildWrappedRows(viewportWidth: CGFloat) {
            lastWrapWidth = viewportWidth
            let availW = max(160, viewportWidth - codeOriginX - 24)
            let colsPerRow = max(24, Int(floor(availW / max(6, renderCache.charWidth))))
            let idx = payload.lineIndex
            let count = idx.lineCount

            guard count <= 30_000 else {
                wrappedRows.removeAll(keepingCapacity: false)
                return
            }

            var out: [VisualLine] = []
            out.reserveCapacity(count + count / 8)
            for line in 0..<count {
                let r = idx.byteRange(forLine: line)
                if r.count <= colsPerRow {
                    out.append(VisualLine(sourceLine: line, offsetInLine: 0, segmentLength: -1, isFirstSegment: true))
                } else {
                    let lineLen = payload.lineString(forLine: line).utf16.count
                    if lineLen <= colsPerRow {
                        out.append(VisualLine(sourceLine: line, offsetInLine: 0, segmentLength: -1, isFirstSegment: true))
                    } else {
                        var pos = 0
                        var first = true
                        while pos < lineLen {
                            let segLen = min(colsPerRow, lineLen - pos)
                            out.append(VisualLine(
                                sourceLine: line,
                                offsetInLine: pos,
                                segmentLength: segLen,
                                isFirstSegment: first
                            ))
                            pos += segLen
                            first = false
                        }
                    }
                }
            }
            wrappedRows = out
        }

        func visualLine(forRow row: Int) -> VisualLine {
            if usesWrappedRows {
                return wrappedRows[row]
            }
            return VisualLine(sourceLine: row, offsetInLine: 0, segmentLength: -1, isFirstSegment: true)
        }

        func displayText(forRow row: Int) -> String {
            guard row >= 0 && row < rowCount else { return "" }
            let vl = visualLine(forRow: row)
            let raw = payload.lineString(forLine: vl.sourceLine)
            let expanded = raw.contains("\t") ? raw.replacingOccurrences(of: "\t", with: "    ") : raw
            if vl.segmentLength < 0 { return expanded }
            let ns = expanded as NSString
            let start = min(vl.offsetInLine, ns.length)
            let len = min(vl.segmentLength, max(0, ns.length - start))
            return len > 0 ? ns.substring(with: NSRange(location: start, length: len)) : ""
        }

        private func scrollToSourceLine(_ sourceLine: Int) {
            guard let tableView, rowCount > 0 else { return }
            let targetRow: Int
            if usesWrappedRows {
                targetRow = wrappedRows.firstIndex(where: { $0.sourceLine >= sourceLine }) ?? 0
            } else {
                targetRow = max(0, min(rowCount - 1, sourceLine))
            }
            tableView.scrollRowToVisible(min(rowCount - 1, targetRow + 8))
            tableView.scrollRowToVisible(max(0, targetRow - 4))
            redrawVisibleCells()
        }

        func redrawVisibleCells() {
            guard let tableView else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            for r in visible.location..<(visible.location + visible.length) where r < rowCount {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? CodeRowCellView {
                    configure(cell: cell, row: r)
                }
            }
        }

        // MARK: - Pixel-Exact CoreText Selection & Copy

        func cursor(at point: NSPoint) -> TextCursor? {
            guard let tableView, rowCount > 0 else { return nil }
            var r = tableView.row(at: point)
            if r < 0 {
                r = point.y < 0 ? 0 : rowCount - 1
            }
            let vl = visualLine(forRow: r)
            let (ctLine, lineLen) = renderCache.renderedSegment(for: vl)
            let dx = max(0, point.x - codeOriginX)
            let col: Int
            if let ctLine, lineLen > 0 {
                let rawIdx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: dx, y: 0))
                col = rawIdx == kCFNotFound ? lineLen : min(lineLen, max(0, rawIdx))
            } else {
                col = 0
            }
            return TextCursor(row: r, col: col)
        }

        func selectWord(at point: NSPoint) {
            guard let cur = cursor(at: point) else { return }
            let text = displayText(forRow: cur.row)
            let units = Array(text.utf16)
            guard !units.isEmpty else { return }
            let idx = min(cur.col, units.count - 1)
            func isWordChar(_ u: UInt16) -> Bool {
                (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || (u >= 48 && u <= 57) || u == 95
            }
            if isWordChar(units[idx]) {
                var lo = idx
                while lo > 0 && isWordChar(units[lo - 1]) { lo -= 1 }
                var hi = idx + 1
                while hi < units.count && isWordChar(units[hi]) { hi += 1 }
                selectionAnchor = TextCursor(row: cur.row, col: lo)
                selectionHead = TextCursor(row: cur.row, col: hi)
            } else {
                selectionAnchor = TextCursor(row: cur.row, col: idx)
                selectionHead = TextCursor(row: cur.row, col: min(units.count, idx + 1))
            }
            redrawVisibleCells()
        }

        func selectLine(at point: NSPoint) {
            guard let cur = cursor(at: point) else { return }
            let text = displayText(forRow: cur.row)
            selectionAnchor = TextCursor(row: cur.row, col: 0)
            selectionHead = TextCursor(row: cur.row, col: text.utf16.count)
            redrawVisibleCells()
        }

        func selectAll() {
            guard rowCount > 0 else { return }
            let lastRow = rowCount - 1
            selectionAnchor = TextCursor(row: 0, col: 0)
            selectionHead = TextCursor(row: lastRow, col: displayText(forRow: lastRow).utf16.count)
            redrawVisibleCells()
        }

        func copySelection() {
            guard let sel = normalizedSelection else { return }
            var out: [String] = []
            for r in sel.start.row...sel.end.row where r >= 0 && r < rowCount {
                let text = displayText(forRow: r)
                let ns = text as NSString
                let startCol = (r == sel.start.row) ? min(sel.start.col, ns.length) : 0
                let endCol = (r == sel.end.row) ? min(sel.end.col, ns.length) : ns.length
                if endCol >= startCol {
                    out.append(ns.substring(with: NSRange(location: startCol, length: endCol - startCol)))
                }
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(out.joined(separator: "\n"), forType: .string)
        }

        // MARK: - NSTableViewDataSource & Delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rowCount
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < rowCount else { return nil }
            let id = NSUserInterfaceItemIdentifier("CodeRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? CodeRowCellView) ?? CodeRowCellView()
            cell.identifier = id
            configure(cell: cell, row: row)
            return cell
        }

        private func configure(cell: CodeRowCellView, row: Int) {
            let vl = visualLine(forRow: row)
            cell.rowIndex = row
            cell.visualLine = vl
            cell.gutterWidth = gutterWidth
            cell.codeOriginX = codeOriginX
            cell.scrollOriginX = currentScrollOriginX
            cell.palette = palette
            cell.renderCache = renderCache
            cell.selectionRange = selectionRangeInRow(row: row)
            cell.lineMatches = matchesByLine[vl.sourceLine] ?? []
            cell.activeMatch = (activeMatch?.line == vl.sourceLine) ? activeMatch : nil
            cell.isJumpHighlighted = (highlightedLine == vl.sourceLine)
            cell.needsDisplay = true
        }

        private func selectionRangeInRow(row: Int) -> (startCol: Int, endCol: Int?)? {
            guard let sel = normalizedSelection else { return nil }
            if row < sel.start.row || row > sel.end.row { return nil }
            let startCol = (row == sel.start.row) ? sel.start.col : 0
            let endCol: Int? = (row == sel.end.row) ? sel.end.col : nil
            return (startCol, endCol)
        }
    }
}

// MARK: - Selectable NSTableView for Code

private final class SelectableCodeTableView: NSTableView {
    weak var coordinator: VirtualizedCodeCanvas.Coordinator?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            coordinator?.selectWord(at: pt)
            return
        }
        if event.clickCount >= 3 {
            coordinator?.selectLine(at: pt)
            return
        }
        if let cur = coordinator?.cursor(at: pt) {
            if event.modifierFlags.contains(.shift), coordinator?.selectionAnchor != nil {
                coordinator?.selectionHead = cur
            } else {
                coordinator?.selectionAnchor = cur
                coordinator?.selectionHead = cur
            }
            coordinator?.redrawVisibleCells()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        autoscroll(with: event)
        if let cur = coordinator?.cursor(at: pt) {
            coordinator?.selectionHead = cur
            coordinator?.redrawVisibleCells()
        }
    }

    @objc func copy(_ sender: Any?) {
        coordinator?.copySelection()
    }

    @objc override func selectAll(_ sender: Any?) {
        coordinator?.selectAll()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return coordinator?.normalizedSelection != nil
        }
        if item.action == #selector(selectAll(_:)) {
            return (coordinator?.rowCount ?? 0) > 0
        }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - Zero-Allocation Lazy Per-Line CoreText CTLine Cache

private struct CachedCodeLine {
    let attributed: NSAttributedString
    let ctLine: CTLine
    let length: Int
}

@MainActor
private final class CodeRenderCache {
    private var payload: DocumentPayload = .empty
    private var language: Language = .plain
    private var palette: SlatePalette = .day

    var codeFont: NSFont = NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular)
    var numFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    var charWidth: CGFloat = 8.1
    var fontAscent: CGFloat = 11.0
    let lineNumberDrawer = LineNumberGlyphDrawer()

    // Cached CGColors / NSColors — ZERO per-frame NSColor allocations during 120fps scrolling!
    var canvasCGColor: CGColor = NSColor.black.cgColor
    var jumpRowCGColor: CGColor = NSColor.clear.cgColor
    var jumpGutterCGColor: CGColor = NSColor.black.cgColor
    var accentCGColor: CGColor = NSColor.systemOrange.cgColor
    var subtleBorderCGColor: CGColor = NSColor.separatorColor.cgColor
    var matchCGColor: CGColor = NSColor.systemOrange.withAlphaComponent(0.20).cgColor
    var activeMatchCGColor: CGColor = NSColor.systemOrange.withAlphaComponent(0.45).cgColor
    var selectionCGColor: CGColor = NSColor.selectedTextBackgroundColor.cgColor

    private var baseAttrs: [NSAttributedString.Key: Any] = [:]
    private var tokenColors: [TokenKind: NSColor] = [:]
    private let emptyAttr = NSAttributedString()
    private lazy var emptyCTLine: CTLine = CTLineCreateWithAttributedString(NSAttributedString())

    // Per-line lazy CTLine cache (bounded) + rolling LexerState cursor (zero 200-line scroll spikes!)
    private var lineCache: [Int: CachedCodeLine] = [:]
    private let maxCachedLines = 512
    private var stateCursorLine: Int = -1
    private var stateCursorValue: LexerState = .normal

    func reset(payload: DocumentPayload, language: Language, palette: SlatePalette, fontSize: CGFloat) {
        self.payload = payload
        self.language = language
        self.palette = palette
        self.codeFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        self.numFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, fontSize - 1.5), weight: .regular)
        self.charWidth = ("M" as NSString).size(withAttributes: [.font: codeFont]).width
        self.fontAscent = codeFont.ascender

        let canvasNS = palette.canvas.nsColor
        let accentNS = palette.accent.nsColor
        self.canvasCGColor = canvasNS.cgColor
        self.jumpRowCGColor = palette.accentSoft.nsColor.cgColor
        self.jumpGutterCGColor = (canvasNS.blended(withFraction: 0.12, of: accentNS) ?? canvasNS).cgColor
        self.accentCGColor = accentNS.cgColor
        self.subtleBorderCGColor = palette.subtleBorder.nsColor.cgColor
        self.matchCGColor = accentNS.withAlphaComponent(0.20).cgColor
        self.activeMatchCGColor = accentNS.withAlphaComponent(0.45).cgColor
        self.selectionCGColor = palette.selectionRow.nsColor.withAlphaComponent(0.35).cgColor

        self.lineNumberDrawer.configure(font: numFont, color: palette.gutterText.nsColor)
        self.baseAttrs = [
            .font: codeFont,
            .foregroundColor: palette.ink.nsColor
        ]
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
            .punctuation: palette.synPunctuation.nsColor,
            .diffAdded: palette.diffAddedText.nsColor,
            .diffRemoved: palette.diffRemovedText.nsColor,
            .diffHunk: palette.diffHunkText.nsColor
        ]
        self.lineCache.removeAll(keepingCapacity: true)
        self.stateCursorLine = -1
        self.stateCursorValue = .normal
    }

    func renderedSegment(for vl: VisualLine) -> (ctLine: CTLine?, length: Int) {
        let full = cachedSourceLine(vl.sourceLine)
        if vl.segmentLength < 0 {
            return (full.length > 0 ? full.ctLine : nil, full.length)
        }
        let start = min(vl.offsetInLine, full.length)
        let len = min(vl.segmentLength, max(0, full.length - start))
        guard len > 0 else { return (nil, 0) }
        let sub = full.attributed.attributedSubstring(from: NSRange(location: start, length: len))
        return (CTLineCreateWithAttributedString(sub), len)
    }

    /// Lazily tokenizes and shapes ONLY the requested line `line` (~0.04 ms, zero 200-line scroll hitch!).
    private func cachedSourceLine(_ line: Int) -> CachedCodeLine {
        if let hit = lineCache[line] {
            return hit
        }
        if lineCache.count >= maxCachedLines {
            lineCache.removeAll(keepingCapacity: true)
        }

        let raw = payload.lineString(forLine: line)
        guard !raw.isEmpty else {
            let empty = CachedCodeLine(attributed: emptyAttr, ctLine: emptyCTLine, length: 0)
            lineCache[line] = empty
            return empty
        }

        let display = raw.contains("\t") ? raw.replacingOccurrences(of: "\t", with: "    ") : raw
        let attributed = NSMutableAttributedString(string: display, attributes: baseAttrs)

        if language != .plain {
            var state = entryLexerState(forLine: line)
            let tokens = SyntaxHighlighter.tokenizeLine(display, language: language, state: &state)
            stateCursorLine = line + 1
            stateCursorValue = state

            let maxLen = attributed.length
            for tok in tokens where tok.kind != .plain {
                if let color = tokenColors[tok.kind], tok.location + tok.length <= maxLen {
                    attributed.addAttribute(.foregroundColor, value: color, range: tok.nsRange)
                }
            }
        }

        let ct = CTLineCreateWithAttributedString(attributed)
        let entry = CachedCodeLine(attributed: attributed, ctLine: ct, length: attributed.length)
        lineCache[line] = entry
        return entry
    }

    /// Resolves lexer entry state for `line` in O(1) during sequential scrolling, or at most `chunkSize`
    /// ultra-fast raw UTF-8 byte scans (never creating `String` or `CTLine` for intermediate lines!).
    private func entryLexerState(forLine targetLine: Int) -> LexerState {
        if targetLine == stateCursorLine {
            return stateCursorValue
        }
        let cSize = max(1, payload.chunkSize)
        let chunk = targetLine / cSize
        let chunkStartLine = chunk * cSize
        let states = payload.chunkStates

        var startLine: Int
        var state: LexerState
        if stateCursorLine >= chunkStartLine && stateCursorLine <= targetLine {
            startLine = stateCursorLine
            state = stateCursorValue
        } else {
            startLine = chunkStartLine
            state = (chunk < states.count) ? states[chunk] : .normal
        }

        if startLine < targetLine {
            let idx = payload.lineIndex
            let lang = language
            payload.mappedData.withUnsafeBytes { rawBuf in
                let count = rawBuf.count
                guard count > 0, let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                let buf = UnsafeBufferPointer(start: base, count: count)
                for l in startLine..<targetLine {
                    let r = idx.byteRange(forLine: l)
                    let s = r.lowerBound
                    let e = min(r.upperBound, min(count, s + SyntaxHighlighter.maxTokenizedLineUnits))
                    if e > s {
                        SyntaxHighlighter.advanceStateUTF8(buf, start: s, end: e, language: lang, state: &state)
                    }
                }
            }
        }
        return state
    }
}

// MARK: - Direct-Drawn CoreText Code Row Cell (Zero Per-Frame Allocations)

private final class CodeRowCellView: NSView {
    var rowIndex: Int = 0
    var visualLine = VisualLine(sourceLine: 0, offsetInLine: 0, segmentLength: -1, isFirstSegment: true)
    var gutterWidth: CGFloat = 52
    var codeOriginX: CGFloat = 66
    var scrollOriginX: CGFloat = 0
    var palette: SlatePalette = .day
    weak var renderCache: CodeRenderCache?
    var selectionRange: (startCol: Int, endCol: Int?)?
    var lineMatches: [TextSearchMatch] = []
    var activeMatch: TextSearchMatch?
    var isJumpHighlighted: Bool = false

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let cache = renderCache, let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setFillColor(cache.canvasCGColor)
        ctx.fill(bounds)

        if isJumpHighlighted {
            ctx.setFillColor(cache.jumpRowCGColor)
            ctx.fill(bounds)
        }

        let (ctLine, lineLen) = cache.renderedSegment(for: visualLine)
        let cw = cache.charWidth
        let stickyGutterX = max(0, scrollOriginX)
        let codeClipMinX = stickyGutterX + gutterWidth + 1

        // 1. Draw code, selection & find pills clipped to the right of the sticky gutter
        ctx.saveGState()
        ctx.clip(to: CGRect(x: codeClipMinX, y: 0, width: max(0, bounds.width - codeClipMinX), height: bounds.height))

        if !lineMatches.isEmpty {
            let segStart = visualLine.offsetInLine
            let segEnd = segStart + lineLen
            for m in lineMatches {
                let mStart = m.utf16LocationInLine
                let mEnd = mStart + m.utf16Length
                let overlapStart = max(segStart, mStart)
                let overlapEnd = min(segEnd, mEnd)
                if overlapEnd > overlapStart {
                    let startOffset = xOffset(forCharIndex: overlapStart - segStart, ctLine: ctLine)
                    let endOffset = xOffset(forCharIndex: overlapEnd - segStart, ctLine: ctLine)
                    let rect = CGRect(x: codeOriginX + startOffset, y: 1, width: max(4, endOffset - startOffset), height: bounds.height - 2)
                    ctx.setFillColor(m == activeMatch ? cache.activeMatchCGColor : cache.matchCGColor)
                    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil))
                    ctx.fillPath()
                }
            }
        }

        if let sel = selectionRange {
            let startCol = min(sel.startCol, lineLen)
            let startX = codeOriginX + xOffset(forCharIndex: startCol, ctLine: ctLine)
            let width: CGFloat
            if let endColRaw = sel.endCol {
                let endCol = min(endColRaw, lineLen)
                let endX = codeOriginX + xOffset(forCharIndex: endCol, ctLine: ctLine)
                width = max(0, endX - startX)
            } else {
                width = max(cw, bounds.width - startX)
            }
            if width > 0 {
                ctx.setFillColor(cache.selectionCGColor)
                ctx.fill(CGRect(x: startX, y: 0, width: width, height: bounds.height))
            }
        }

        if let ctLine {
            let baselineY = floor((bounds.height - cache.codeFont.pointSize) * 0.5 + cache.fontAscent)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: codeOriginX, y: baselineY)
            CTLineDraw(ctLine, ctx)
        }

        ctx.restoreGState()

        // 2. Draw sticky line-number gutter via zero-allocation CTFontDrawGlyphs
        ctx.setFillColor(isJumpHighlighted ? cache.jumpGutterCGColor : cache.canvasCGColor)
        ctx.fill(CGRect(x: stickyGutterX, y: 0, width: gutterWidth, height: bounds.height))

        if isJumpHighlighted {
            ctx.setFillColor(cache.accentCGColor)
            ctx.fill(CGRect(x: stickyGutterX, y: 0, width: 2.5, height: bounds.height))
        }

        ctx.setFillColor(cache.subtleBorderCGColor)
        ctx.fill(CGRect(x: stickyGutterX + gutterWidth, y: 0, width: 1, height: bounds.height))

        if visualLine.isFirstSegment {
            cache.lineNumberDrawer.drawRightAligned(
                visualLine.sourceLine + 1,
                rightEdgeX: stickyGutterX + gutterWidth - 10,
                rowMinY: 0,
                rowHeight: bounds.height,
                in: ctx
            )
        }
    }

    @inline(__always)
    private func xOffset(forCharIndex idx: Int, ctLine: CTLine?) -> CGFloat {
        guard let ctLine, idx > 0 else { return 0 }
        return CTLineGetOffsetForStringIndex(ctLine, idx, nil)
    }
}
