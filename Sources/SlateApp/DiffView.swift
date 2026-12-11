import AppKit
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

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.canvas.nsColor

        let table = CopyableDiffTableView()
        table.headerView = nil
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = palette.canvas.nsColor
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("diff"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.onCopySelected = { [weak coord = context.coordinator] in
            coord?.copySelectedLines()
        }

        scrollView.documentView = table
        context.coordinator.tableView = table
        context.coordinator.scrollView = scrollView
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

        private var rowHeight: CGFloat {
            ceil(fontSize * 1.56)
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
            let needsReload = (document != self.document) ||
                (language != self.language) ||
                (layout != self.layout) ||
                (palette.mode != self.palette.mode) ||
                (abs(fontSize - self.fontSize) > 0.01)

            if document != self.document {
                currentHunkCursor = -1
            }

            self.document = document
            self.language = language
            self.layout = layout
            self.palette = palette
            self.fontSize = fontSize

            if let scrollView, let tableView {
                scrollView.backgroundColor = palette.canvas.nsColor
                tableView.backgroundColor = palette.canvas.nsColor
                if needsReload {
                    tableView.rowHeight = rowHeight
                    tableView.reloadData()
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

            if layout == .unified {
                cell.configureUnified(
                    row: document.unifiedRows[row],
                    language: language,
                    palette: palette,
                    fontSize: fontSize
                )
            } else {
                cell.configureSplit(
                    row: document.splitRows[row],
                    language: language,
                    palette: palette,
                    fontSize: fontSize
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

/// Ultra-fast direct-drawing diff row (handles both Unified and Split modes with zero AutoLayout overhead).
private final class DiffRowCellView: NSView {
    enum Content {
        case none
        case unified(UnifiedDiffRow)
        case split(SplitDiffRow)
    }

    private var content: Content = .none
    private var language: Language = .plain
    private var palette: SlatePalette = .day
    private var fontSize: CGFloat = 13.5
    var isRowSelected: Bool = false

    override var isFlipped: Bool { true }

    func configureUnified(row: UnifiedDiffRow, language: Language, palette: SlatePalette, fontSize: CGFloat) {
        self.content = .unified(row)
        self.language = language
        self.palette = palette
        self.fontSize = fontSize
        needsDisplay = true
    }

    func configureSplit(row: SplitDiffRow, language: Language, palette: SlatePalette, fontSize: CGFloat) {
        self.content = .split(row)
        self.language = language
        self.palette = palette
        self.fontSize = fontSize
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let codeFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, fontSize - 1.5), weight: .regular)

        switch content {
        case .none:
            return

        case .unified(let row):
            switch row {
            case .hunkHeader(let text, _):
                drawHunkHeader(text, font: numFont)
            case .line(let line):
                drawUnifiedLine(line, codeFont: codeFont, numFont: numFont)
            }

        case .split(let row):
            switch row {
            case .hunkHeader(let text, _):
                drawHunkHeader(text, font: numFont)
            case .pair(let left, let right):
                let midX = floor(bounds.width * 0.5)
                let leftRect = NSRect(x: 0, y: 0, width: midX, height: bounds.height)
                let rightRect = NSRect(x: midX + 1, y: 0, width: max(0, bounds.width - midX - 1), height: bounds.height)
                drawSplitHalf(left, in: leftRect, isLeft: true, codeFont: codeFont, numFont: numFont)
                palette.border.nsColor.setFill()
                NSRect(x: midX, y: 0, width: 1, height: bounds.height).fill()
                drawSplitHalf(right, in: rightRect, isLeft: false, codeFont: codeFont, numFont: numFont)
            }
        }

        if isRowSelected {
            palette.selectionRow.nsColor.setFill()
            bounds.fill()
        }
    }

    private func drawHunkHeader(_ text: String, font: NSFont) {
        palette.diffHunkBg.nsColor.setFill()
        bounds.fill()
        palette.subtleBorder.nsColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 0.5).fill()
        NSRect(x: 0, y: bounds.height - 0.5, width: bounds.width, height: 0.5).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.diffHunkText.nsColor
        ]
        let y = (bounds.height - font.pointSize - 2) * 0.5
        (text as NSString).draw(at: NSPoint(x: 14, y: y), withAttributes: attrs)
    }

    private func drawUnifiedLine(_ line: DiffLine, codeFont: NSFont, numFont: NSFont) {
        let bgColor = backgroundColor(for: line.kind)
        bgColor.setFill()
        bounds.fill()

        let numColW: CGFloat = 46
        let signColW: CGFloat = 22
        let gutterW = numColW * 2 + 8

        // Gutter divider
        palette.subtleBorder.nsColor.setFill()
        NSRect(x: gutterW, y: 0, width: 1, height: bounds.height).fill()

        let para = NSMutableParagraphStyle()
        para.alignment = .right
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: numFont,
            .foregroundColor: palette.gutterText.nsColor,
            .paragraphStyle: para
        ]
        let numY = (bounds.height - numFont.pointSize - 2) * 0.5
        if let oldN = line.oldLine {
            ("\(oldN)" as NSString).draw(in: NSRect(x: 4, y: numY, width: numColW - 6, height: bounds.height), withAttributes: numAttrs)
        }
        if let newN = line.newLine {
            ("\(newN)" as NSString).draw(in: NSRect(x: numColW, y: numY, width: numColW - 4, height: bounds.height), withAttributes: numAttrs)
        }

        // Sign +/-
        let sign: String = line.kind == .added ? "+" : (line.kind == .removed ? "-" : " ")
        let signColor: NSColor = line.kind == .added ? palette.diffAddedText.nsColor
            : (line.kind == .removed ? palette.diffRemovedText.nsColor : palette.gutterText.nsColor)
        let codeY = (bounds.height - codeFont.pointSize - 3) * 0.5
        (sign as NSString).draw(
            at: NSPoint(x: gutterW + 7, y: codeY),
            withAttributes: [.font: codeFont, .foregroundColor: signColor]
        )

        // Syntax + intraline highlighted code
        let codeX = gutterW + signColW + 4
        let codeRect = NSRect(x: codeX, y: codeY, width: max(10, bounds.width - codeX - 12), height: bounds.height)
        drawCodeText(line, in: codeRect, font: codeFont)
    }

    private func drawSplitHalf(_ line: DiffLine?, in rect: NSRect, isLeft: Bool, codeFont: NSFont, numFont: NSFont) {
        guard let line else {
            palette.sidebar.nsColor.withAlphaComponent(0.45).setFill()
            rect.fill()
            return
        }

        let bg = backgroundColor(for: line.kind)
        bg.setFill()
        rect.fill()

        let numW: CGFloat = 44
        let para = NSMutableParagraphStyle()
        para.alignment = .right
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: numFont,
            .foregroundColor: palette.gutterText.nsColor,
            .paragraphStyle: para
        ]
        let numY = (rect.height - numFont.pointSize - 2) * 0.5
        let numVal = isLeft ? line.oldLine : line.newLine
        if let n = numVal {
            ("\(n)" as NSString).draw(in: NSRect(x: rect.minX + 2, y: numY, width: numW - 8, height: rect.height), withAttributes: numAttrs)
        }

        palette.subtleBorder.nsColor.setFill()
        NSRect(x: rect.minX + numW, y: rect.minY, width: 1, height: rect.height).fill()

        let sign: String = line.kind == .added ? "+" : (line.kind == .removed ? "-" : " ")
        let signColor: NSColor = line.kind == .added ? palette.diffAddedText.nsColor
            : (line.kind == .removed ? palette.diffRemovedText.nsColor : palette.gutterText.nsColor)
        let codeY = (rect.height - codeFont.pointSize - 3) * 0.5
        (sign as NSString).draw(
            at: NSPoint(x: rect.minX + numW + 6, y: codeY),
            withAttributes: [.font: codeFont, .foregroundColor: signColor]
        )

        let codeX = rect.minX + numW + 20
        let codeRect = NSRect(x: codeX, y: codeY, width: max(10, rect.maxX - codeX - 8), height: rect.height)
        drawCodeText(line, in: codeRect, font: codeFont)
    }

    private func drawCodeText(_ line: DiffLine, in rect: NSRect, font: NSFont) {
        let displayText = line.text.replacingOccurrences(of: "\t", with: "    ")
        let attributed = NSMutableAttributedString(
            string: displayText,
            attributes: [
                .font: font,
                .foregroundColor: palette.ink.nsColor
            ]
        )

        // Apply lightweight single-line syntax highlighting
        if language != .plain && !displayText.isEmpty {
            var state: LexerState = .normal
            let tokens = SyntaxHighlighter.tokenizeLine(displayText, language: language, state: &state)
            let maxLen = attributed.length
            for tok in tokens where tok.kind != .plain {
                if tok.location + tok.length <= maxLen {
                    attributed.addAttribute(.foregroundColor, value: palette.nsColor(for: tok.kind), range: tok.nsRange)
                }
            }
        }

        // Apply intraline diff emphasis (when tabs were not expanded or adjusted)
        if !line.emphasizedRanges.isEmpty && !line.text.contains("\t") {
            let wordBg = line.kind == .added ? palette.diffAddedWordBg.nsColor : palette.diffRemovedWordBg.nsColor
            let maxLen = attributed.length
            for r in line.emphasizedRanges where r.location + r.length <= maxLen {
                attributed.addAttribute(.backgroundColor, value: wordBg, range: r)
            }
        }

        attributed.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func backgroundColor(for kind: DiffLineKind) -> NSColor {
        switch kind {
        case .context: return palette.canvas.nsColor
        case .added: return palette.diffAddedBg.nsColor
        case .removed: return palette.diffRemovedBg.nsColor
        }
    }
}
