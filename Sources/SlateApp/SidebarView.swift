import SlateCore
import SwiftUI

struct SidebarView: View {
    @Bindable var state: AppState

    var body: some View {
        let p = state.palette
        VStack(spacing: 0) {
            // Minimal Files / Changes toggle
            HStack(spacing: 4) {
                tabButton(.files, title: "Files", badge: nil)
                if state.gitRepo != nil {
                    tabButton(.changes, title: "Changes", badge: state.gitChanges.isEmpty ? nil : state.gitChanges.count)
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if let root = state.workspaceRoot {
                            let nodes = state.folderChildren[root] ?? []
                            ForEach(nodes) { node in
                                FileTreeRowView(state: state, node: node, depth: 0)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }
            } else {
                changesListView
            }

            // Subtle 1-line Git branch footer when in a git repo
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

    @ViewBuilder
    private var changesListView: some View {
        let p = state.palette
        if state.gitChanges.isEmpty {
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(state.gitChanges) { change in
                        let selected = state.currentFile?.url.standardizedFileURL == change.url.standardizedFileURL
                        Button {
                            state.selectFile(change.url, preferredMode: .diff)
                        } label: {
                            HStack(spacing: 7) {
                                Text(change.status.badge)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(p.color(for: change.status))
                                    .frame(width: 14)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(change.url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: selected ? .medium : .regular))
                                        .foregroundStyle(p.ink.color)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    let dir = (change.relativePath as NSString).deletingLastPathComponent
                                    if !dir.isEmpty && dir != "." {
                                        Text(dir)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(p.inkMuted.color)
                                            .lineLimit(1)
                                            .truncationMode(.head)
                                    }
                                }

                                Spacer(minLength: 4)

                                if change.additions > 0 || change.deletions > 0 {
                                    HStack(spacing: 3) {
                                        if change.additions > 0 {
                                            Text("+\(change.additions)")
                                                .foregroundStyle(p.diffAddedText.color)
                                        }
                                        if change.deletions > 0 {
                                            Text("-\(change.deletions)")
                                                .foregroundStyle(p.diffRemovedText.color)
                                        }
                                    }
                                    .font(.system(size: 10, design: .monospaced))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selected ? p.selectionRow.color : Color.clear)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
            }
        }
    }
}

private struct FileTreeRowView: View {
    @Bindable var state: AppState
    let node: FileNode
    let depth: Int
    @State private var hovered = false

    var body: some View {
        let p = state.palette
        let isExpanded = state.expandedFolders.contains(node.url)
        let isSelected = !node.isDirectory && state.currentFile?.url.standardizedFileURL == node.url.standardizedFileURL
        let gitStatus = state.gitStatusByPath[node.url.standardizedFileURL.path]

        VStack(alignment: .leading, spacing: 1) {
            Button {
                if node.isDirectory {
                    state.toggleFolder(node.url)
                } else {
                    state.selectFile(node.url)
                }
            } label: {
                HStack(spacing: 5) {
                    if node.isDirectory {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(p.inkMuted.color)
                            .frame(width: 11)
                        Image(systemName: isExpanded ? "folder.fill" : "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(p.inkSecondary.color)
                            .frame(width: 14)
                    } else {
                        Spacer().frame(width: 11)
                        Image(systemName: iconName(for: node.url))
                            .font(.system(size: 11.5))
                            .foregroundStyle(iconColor(for: node.url, palette: p))
                            .frame(width: 14)
                    }

                    Text(node.name)
                        .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? p.ink.color : (node.isDirectory ? p.ink.color : p.inkSecondary.color))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 4)

                    if let gitStatus {
                        Text(gitStatus.badge)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(p.color(for: gitStatus))
                    }
                }
                .padding(.leading, CGFloat(depth) * 13 + 6)
                .padding(.trailing, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isSelected ? p.selectionRow.color : (hovered ? p.hoverRow.color : Color.clear))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }

            if node.isDirectory && isExpanded {
                let children = state.folderChildren[node.url] ?? []
                ForEach(children) { child in
                    FileTreeRowView(state: state, node: child, depth: depth + 1)
                }
            }
        }
    }

    private func iconName(for url: URL) -> String {
        let info = FileInfo(url: url)
        switch info.previewKind {
        case .markdown: return "doc.richtext"
        case .html: return "globe"
        case .none:
            switch info.language {
            case .json, .yaml, .toml: return "curlybraces"
            case .plain: return "doc.plaintext"
            default: return "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    private func iconColor(for url: URL, palette: SlatePalette) -> Color {
        let info = FileInfo(url: url)
        switch info.previewKind {
        case .markdown: return palette.accent.color
        case .html: return palette.synType.color
        case .none: return palette.inkMuted.color
        }
    }
}
