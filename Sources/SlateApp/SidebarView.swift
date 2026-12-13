import AppKit
import SlateCore
import SwiftUI

struct SidebarView: View {
    @Bindable var state: AppState

    var body: some View {
        let p = state.palette
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tabButton(.files, title: "Files", badge: nil)
                if state.gitRepo != nil {
                    tabButton(.changes, title: "Changes", badge: state.gitChangesCount > 0 ? state.gitChangesCount : nil)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Rectangle().fill(p.subtleBorder.color).frame(height: 0.75)

            if state.workspaceRoot == nil {
                VStack(spacing: 8) {
                    Text("No folder open")
                        .font(.system(size: 12))
                        .foregroundStyle(p.inkMuted.color)
                    Button("Open Folder…") {
                        state.openPanel()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(p.accent.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if state.sidebarTab == .files {
                if state.isWorkspaceLoading && state.flatTreeRows.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VirtualizedFileTreeView(
                        state: state,
                        treeVersion: state.treeVersion,
                        gitVersion: state.gitVersion,
                        selectedPath: state.currentFile?.url.standardizedFileURL.path,
                        palette: p
                    )
                }
            } else {
                if state.gitChangesCount == 0 {
                    VStack(spacing: 6) {
                        Text("Working tree clean")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(p.inkSecondary.color)
                        Text("Modified files appear here")
                            .font(.system(size: 11.5))
                            .foregroundStyle(p.inkMuted.color)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VirtualizedChangesListView(
                        state: state,
                        gitVersion: state.gitVersion,
                        selectedPath: state.currentFile?.url.standardizedFileURL.path,
                        palette: p
                    )
                }
            }

            if let repo = state.gitRepo {
                Rectangle().fill(p.subtleBorder.color).frame(height: 0.75)
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(p.inkMuted.color)
                    Text(repo.branch)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(p.inkSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if let sha = repo.shortSHA {
                        Text(sha)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(p.inkMuted.color)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 28)
            }
        }
        .background(p.sidebar.color)
    }

    @ViewBuilder
    private func tabButton(_ tab: SidebarTab, title: String, badge: Int?) -> some View {
        let p = state.palette
        let active = state.sidebarTab == tab
        Button {
            state.sidebarTab = tab
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                if let badge {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(active ? p.accent.color : p.inkMuted.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(active ? p.accentSoft.color : p.hoverRow.color))
                }
            }
            .foregroundStyle(active ? p.ink.color : p.inkSecondary.color)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(active ? p.surfaceElevated.color : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 120fps Virtualized AppKit File Tree

private struct VirtualizedFileTreeView: NSViewRepresentable {
    let state: AppState
    let treeVersion: Int
    let gitVersion: Int
    let selectedPath: String?
    let palette: SlatePalette

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 232, height: 400))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = palette.sidebar.nsColor

        let table = HoverableSidebarTableView(frame: NSRect(x: 0, y: 0, width: 232, height: 400))
        table.headerView = nil
        table.rowHeight = 25
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.backgroundColor = palette.sidebar.nsColor
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tree"))
        col.width = 232
        col.minWidth = 80
        col.maxWidth = 10_000
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.onRowClick = { [weak coord = context.coordinator] row in
            coord?.handleRowClick(row)
        }
        table.onHoverRowChanged = { [weak coord = context.coordinator] oldRow, newRow in
            coord?.handleHoverChange(oldRow: oldRow, newRow: newRow)
        }

        scrollView.documentView = table
        context.coordinator.scrollView = scrollView
        context.coordinator.tableView = table
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            treeVersion: treeVersion,
            gitVersion: gitVersion,
            selectedPath: selectedPath,
            palette: palette
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        unowned let state: AppState
        weak var scrollView: NSScrollView?
        weak var tableView: HoverableSidebarTableView?

        private var lastTreeVersion: Int = -1
        private var lastGitVersion: Int = -1
        private var lastSelectedPath: String?
        private var lastMode: AppearanceMode?
        private var palette: SlatePalette = .day

        init(state: AppState) {
            self.state = state
        }

        func update(treeVersion: Int, gitVersion: Int, selectedPath: String?, palette: SlatePalette) {
            self.palette = palette
            guard let scrollView, let tableView else { return }

            let themeChanged = (palette.mode != lastMode)
            if themeChanged {
                scrollView.backgroundColor = palette.sidebar.nsColor
                tableView.backgroundColor = palette.sidebar.nsColor
                lastMode = palette.mode
            }

            if treeVersion != lastTreeVersion {
                lastTreeVersion = treeVersion
                lastGitVersion = gitVersion
                lastSelectedPath = selectedPath
                tableView.reloadData()
            } else if gitVersion != lastGitVersion || selectedPath != lastSelectedPath || themeChanged {
                lastGitVersion = gitVersion
                lastSelectedPath = selectedPath
                refreshVisibleCells()
            }
        }

        private func refreshVisibleCells() {
            guard let tableView else { return }
            let visible = tableView.rows(in: tableView.visibleRect)
            guard visible.length > 0 else { return }
            let rows = state.flatTreeRows
            for r in visible.location..<(visible.location + visible.length) where r < rows.count {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? FileTreeCellView {
                    configure(cell: cell, row: rows[r], rowIndex: r)
                }
            }
        }

        func handleHoverChange(oldRow: Int, newRow: Int) {
            guard let tableView else { return }
            let rows = state.flatTreeRows
            for r in [oldRow, newRow] where r >= 0 && r < rows.count {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? FileTreeCellView {
                    cell.isHovered = (r == newRow)
                    cell.needsDisplay = true
                }
            }
        }

        func handleRowClick(_ rowIdx: Int) {
            let rows = state.flatTreeRows
            guard rowIdx >= 0 && rowIdx < rows.count else { return }
            let node = rows[rowIdx].node
            if node.isDirectory {
                state.toggleFolder(node.url)
            } else {
                state.selectFile(node.url)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            state.flatTreeRows.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let rows = state.flatTreeRows
            guard row < rows.count else { return nil }
            let id = NSUserInterfaceItemIdentifier("FileTreeCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? FileTreeCellView) ?? FileTreeCellView()
            cell.identifier = id
            configure(cell: cell, row: rows[row], rowIndex: row)
            return cell
        }

        private func configure(cell: FileTreeCellView, row: FlatTreeRow, rowIndex: Int) {
            let isSelected = !row.node.isDirectory && (row.node.url.path == lastSelectedPath)
            let gitStatus = state.gitStatusByPath[row.node.url.path]
            cell.row = row
            cell.isSelectedRow = isSelected
            cell.isHovered = (tableView?.hoveredRow == rowIndex)
            cell.gitStatus = gitStatus
            cell.palette = palette
            cell.needsDisplay = true
        }
    }
}

// MARK: - 120fps Virtualized Git Changes List

private struct VirtualizedChangesListView: NSViewRepresentable {
    let state: AppState
    let gitVersion: Int
    let selectedPath: String?
    let palette: SlatePalette

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 232, height: 400))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.clipsToBounds = true
        scrollView.backgroundColor = palette.sidebar.nsColor

        let table = HoverableSidebarTableView(frame: NSRect(x: 0, y: 0, width: 232, height: 400))
        table.headerView = nil
        table.rowHeight = 36
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = false
        table.focusRingType = .none
        table.backgroundColor = palette.sidebar.nsColor
        table.autoresizingMask = [.width]
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("changes"))
        col.width = 232
        col.minWidth = 80
        col.maxWidth = 10_000
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)

        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.onRowClick = { [weak coord = context.coordinator] row in
            coord?.handleRowClick(row)
        }
        table.onHoverRowChanged = { [weak coord = context.coordinator] oldRow, newRow in
            coord?.handleHoverChange(oldRow: oldRow, newRow: newRow)
        }

        scrollView.documentView = table
        context.coordinator.scrollView = scrollView
        context.coordinator.tableView = table
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(gitVersion: gitVersion, selectedPath: selectedPath, palette: palette)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        unowned let state: AppState
        weak var scrollView: NSScrollView?
        weak var tableView: HoverableSidebarTableView?

        private var lastGitVersion: Int = -1
        private var lastSelectedPath: String?
        private var lastMode: AppearanceMode?
        private var palette: SlatePalette = .day

        init(state: AppState) { self.state = state }

        func update(gitVersion: Int, selectedPath: String?, palette: SlatePalette) {
            self.palette = palette
            guard let scrollView, let tableView else { return }
            let themeChanged = (palette.mode != lastMode)
            if themeChanged {
                scrollView.backgroundColor = palette.sidebar.nsColor
                tableView.backgroundColor = palette.sidebar.nsColor
                lastMode = palette.mode
            }
            if gitVersion != lastGitVersion {
                lastGitVersion = gitVersion
                lastSelectedPath = selectedPath
                tableView.reloadData()
            } else if selectedPath != lastSelectedPath || themeChanged {
                lastSelectedPath = selectedPath
                let visible = tableView.rows(in: tableView.visibleRect)
                if visible.length > 0 {
                    for r in visible.location..<(visible.location + visible.length) where r < state.gitChanges.count {
                        if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? ChangeRowCellView {
                            configure(cell: cell, change: state.gitChanges[r], rowIndex: r)
                        }
                    }
                }
            }
        }

        func handleHoverChange(oldRow: Int, newRow: Int) {
            guard let tableView else { return }
            for r in [oldRow, newRow] where r >= 0 && r < state.gitChanges.count {
                if let cell = tableView.view(atColumn: 0, row: r, makeIfNecessary: false) as? ChangeRowCellView {
                    cell.isHovered = (r == newRow)
                    cell.needsDisplay = true
                }
            }
        }

        func handleRowClick(_ rowIdx: Int) {
            guard rowIdx >= 0 && rowIdx < state.gitChanges.count else { return }
            let change = state.gitChanges[rowIdx]
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: change.url.path, isDirectory: &isDir), isDir.boolValue {
                return
            }
            state.selectFile(change.url, preferredMode: .diff)
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            state.gitChanges.count
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < state.gitChanges.count else { return nil }
            let id = NSUserInterfaceItemIdentifier("ChangeRowCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? ChangeRowCellView) ?? ChangeRowCellView()
            cell.identifier = id
            configure(cell: cell, change: state.gitChanges[row], rowIndex: row)
            return cell
        }

        private func configure(cell: ChangeRowCellView, change: GitFileChange, rowIndex: Int) {
            cell.change = change
            cell.isSelectedRow = (change.url.standardizedFileURL.path == lastSelectedPath)
            cell.isHovered = (tableView?.hoveredRow == rowIndex)
            cell.palette = palette
            cell.needsDisplay = true
        }
    }
}

// MARK: - Lightweight Hoverable NSTableView + Direct-Drawn Cells

private final class HoverableSidebarTableView: NSTableView {
    var hoveredRow: Int = -1
    var onHoverRowChanged: ((Int, Int) -> Void)?
    var onRowClick: ((Int) -> Void)?
    private var tracking: NSTrackingArea?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        if r >= 0 {
            selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
            onRowClick?(r)
            return
        }
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let count = numberOfRows
        guard count > 0 else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 125: // Down arrow
            let next = min(count - 1, max(0, selectedRow + 1))
            selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            scrollRowToVisible(next)
            onRowClick?(next)
        case 126: // Up arrow
            let prev = max(0, (selectedRow < 0 ? 0 : selectedRow - 1))
            selectRowIndexes(IndexSet(integer: prev), byExtendingSelection: false)
            scrollRowToVisible(prev)
            onRowClick?(prev)
        case 36, 124, 123: // Return / Right / Left
            if selectedRow >= 0 {
                onRowClick?(selectedRow)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        if r != hoveredRow {
            let old = hoveredRow
            hoveredRow = r
            onHoverRowChanged?(old, r)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredRow != -1 {
            let old = hoveredRow
            hoveredRow = -1
            onHoverRowChanged?(old, -1)
        }
    }
}

@MainActor
private enum SidebarSymbolCache {
    private static var cache: [String: NSImage] = [:]

    static func image(named name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSImage? {
        let key = "\(name)-\(pointSize)-\(weight.rawValue)-\(color.description)"
        if let hit = cache[key] { return hit }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
            return nil
        }
        let tinted = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        if cache.count > 120 { cache.removeAll(keepingCapacity: true) }
        cache[key] = tinted
        return tinted
    }
}

@MainActor
private enum SidebarTextStyles {
    static let regularFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    static let mediumFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    static let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let badgeFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .bold)
    static let changeBadgeFont = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
    static let statFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    static let middleTruncatePara: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        return p
    }()
    static let headTruncatePara: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingHead
        return p
    }()
}

private final class FileTreeCellView: NSView {
    var row: FlatTreeRow?
    var isSelectedRow: Bool = false
    var isHovered: Bool = false
    var gitStatus: GitChangeStatus?
    var palette: SlatePalette = .day

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }

        if isSelectedRow || isHovered {
            let pill = bounds.insetBy(dx: 6, dy: 1)
            let path = NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5)
            (isSelectedRow ? palette.selectionRow.nsColor : palette.hoverRow.nsColor).setFill()
            path.fill()
        }

        let indent = CGFloat(row.depth) * 13 + 12
        let midY = bounds.midY

        if row.node.isDirectory {
            let chevronName = row.isExpanded ? "chevron.down" : "chevron.right"
            if let chev = SidebarSymbolCache.image(named: chevronName, pointSize: 9, weight: .semibold, color: palette.inkMuted.nsColor) {
                let r = NSRect(x: indent, y: midY - chev.size.height / 2, width: chev.size.width, height: chev.size.height)
                chev.draw(in: r)
            }
            let folderName = row.isExpanded ? "folder.fill" : "folder"
            if let icon = SidebarSymbolCache.image(named: folderName, pointSize: 11.5, color: palette.inkSecondary.nsColor) {
                let r = NSRect(x: indent + 14, y: midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
                icon.draw(in: r)
            }
        } else {
            let (symName, symColor) = iconSpec(for: row.node.iconKind)
            if let icon = SidebarSymbolCache.image(named: symName, pointSize: 11.5, color: symColor) {
                let r = NSRect(x: indent + 14, y: midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
                icon.draw(in: r)
            }
        }

        let rightReserve: CGFloat = gitStatus != nil ? 26 : 12
        let textX = indent + 33
        let textWidth = max(20, bounds.width - textX - rightReserve)

        let font = isSelectedRow ? SidebarTextStyles.mediumFont : SidebarTextStyles.regularFont
        let textColor = (isSelectedRow || row.node.isDirectory) ? palette.ink.nsColor : palette.inkSecondary.nsColor
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
            .paragraphStyle: SidebarTextStyles.middleTruncatePara
        ]

        let label = row.isLoading ? "\(row.node.name) …" : row.node.name
        let textY = (bounds.height - font.pointSize - 3) * 0.5
        (label as NSString).draw(in: NSRect(x: textX, y: textY, width: textWidth, height: 18), withAttributes: attrs)

        if let gitStatus {
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: SidebarTextStyles.badgeFont,
                .foregroundColor: palette.nsColor(for: gitStatus)
            ]
            (gitStatus.badge as NSString).draw(
                at: NSPoint(x: bounds.width - 20, y: (bounds.height - SidebarTextStyles.badgeFont.pointSize - 3) * 0.5),
                withAttributes: badgeAttrs
            )
        }
    }

    private func iconSpec(for kind: FileIconKind) -> (String, NSColor) {
        switch kind {
        case .folder: return ("folder", palette.inkSecondary.nsColor)
        case .markdown: return ("doc.richtext", palette.accent.nsColor)
        case .html: return ("globe", palette.synType.nsColor)
        case .config: return ("curlybraces", palette.inkMuted.nsColor)
        case .code: return ("chevron.left.forwardslash.chevron.right", palette.inkMuted.nsColor)
        case .plain: return ("doc.plaintext", palette.inkMuted.nsColor)
        }
    }
}

private final class ChangeRowCellView: NSView {
    var change: GitFileChange?
    var isSelectedRow: Bool = false
    var isHovered: Bool = false
    var palette: SlatePalette = .day

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let change else { return }

        if isSelectedRow || isHovered {
            let pill = bounds.insetBy(dx: 6, dy: 2)
            let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
            (isSelectedRow ? palette.selectionRow.nsColor : palette.hoverRow.nsColor).setFill()
            path.fill()
        }

        (change.status.badge as NSString).draw(
            at: NSPoint(x: 14, y: (bounds.height - SidebarTextStyles.changeBadgeFont.pointSize - 3) * 0.5),
            withAttributes: [.font: SidebarTextStyles.changeBadgeFont, .foregroundColor: palette.nsColor(for: change.status)]
        )

        var rightX = bounds.width - 12
        if change.deletions > 0 {
            let s = "-\(change.deletions)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: SidebarTextStyles.statFont, .foregroundColor: palette.diffRemovedText.nsColor]
            let w = s.size(withAttributes: attrs).width
            rightX -= w
            s.draw(at: NSPoint(x: rightX, y: (bounds.height - SidebarTextStyles.statFont.pointSize - 3) * 0.5), withAttributes: attrs)
            rightX -= 4
        }
        if change.additions > 0 {
            let s = "+\(change.additions)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: SidebarTextStyles.statFont, .foregroundColor: palette.diffAddedText.nsColor]
            let w = s.size(withAttributes: attrs).width
            rightX -= w
            s.draw(at: NSPoint(x: rightX, y: (bounds.height - SidebarTextStyles.statFont.pointSize - 3) * 0.5), withAttributes: attrs)
            rightX -= 6
        }

        let textX: CGFloat = 32
        let textW = max(20, rightX - textX)
        let nameFont = isSelectedRow ? SidebarTextStyles.mediumFont : SidebarTextStyles.regularFont
        let dir = (change.relativePath as NSString).deletingLastPathComponent
        let hasDir = !dir.isEmpty && dir != "."
        let nameY: CGFloat = hasDir ? 4 : (bounds.height - nameFont.pointSize - 3) * 0.5

        (change.url.lastPathComponent as NSString).draw(
            in: NSRect(x: textX, y: nameY, width: textW, height: 16),
            withAttributes: [.font: nameFont, .foregroundColor: palette.ink.nsColor, .paragraphStyle: SidebarTextStyles.middleTruncatePara]
        )

        if hasDir {
            (dir as NSString).draw(
                in: NSRect(x: textX, y: 20, width: textW, height: 14),
                withAttributes: [.font: SidebarTextStyles.subFont, .foregroundColor: palette.inkMuted.nsColor, .paragraphStyle: SidebarTextStyles.headTruncatePara]
            )
        }
    }
}
