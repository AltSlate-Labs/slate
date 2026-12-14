import AppKit
import SlateCore
import SwiftUI
import UniformTypeIdentifiers

struct MainWindowView: View {
    @Bindable var state: AppState
    @State private var isDropTargeted = false
    @State private var sidebarDragStartWidth: CGFloat?

    var body: some View {
        let p = state.palette
        ZStack {
            VStack(spacing: 0) {
                topBar
                Rectangle().fill(p.border.color).frame(height: 0.75)

                HStack(spacing: 0) {
                    if state.sidebarVisible {
                        SidebarView(state: state)
                            .frame(width: state.sidebarWidth)
                            .clipped()
                        sidebarResizeHandle(borderColor: p.border.color)
                    }

                    readerCanvas
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
            .background(p.canvas.color)

            if state.isQuickOpenPresented {
                QuickOpenView(state: state)
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(p.accent.color, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(p.accentSoft.color.opacity(0.35))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            state.applyWindowAppearance()
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var resolvedURL: URL?
                if let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                    resolvedURL = URL(string: str)
                } else if let url = item as? URL {
                    resolvedURL = url
                }
                if let url = resolvedURL {
                    Task { @MainActor in
                        state.open(url: url)
                    }
                }
            }
            return true
        }
    }

    // MARK: - Razor-thin Unified Titlebar

    private var topBar: some View {
        let p = state.palette
        return ZStack {
            // Subtle draggable window background
            WindowDragArea()

            HStack(spacing: 10) {
                // Space for macOS traffic lights
                Spacer().frame(width: 68)

                // Sidebar toggle
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        state.sidebarVisible.toggle()
                    }
                } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(state.sidebarVisible ? p.ink.color : p.inkMuted.color)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle Sidebar (⌘B)")

                // Breadcrumb
                if !state.breadcrumbComponents.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(state.breadcrumbComponents.enumerated()), id: \.offset) { idx, part in
                            if idx > 0 {
                                Text("/")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(p.inkMuted.color.opacity(0.7))
                            }
                            let isLast = idx == state.breadcrumbComponents.count - 1
                            Text(part)
                                .font(.system(size: 12, weight: isLast ? .medium : .regular))
                                .foregroundStyle(isLast ? p.ink.color : p.inkMuted.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: 320, alignment: .leading)
                } else {
                    HStack(spacing: 5) {
                        Text("Slate")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(p.ink.color)
                        Text("by AltSlate")
                            .font(.system(size: 11.5))
                            .foregroundStyle(p.inkMuted.color)
                    }
                }

                Spacer()

                // Right controls
                HStack(spacing: 8) {
                    if let file = state.currentFile {
                        Text(file.language.displayName)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.inkMuted.color)
                    }

                    if state.viewMode == .source && state.currentFile != nil {
                        Button {
                            state.wordWrap.toggle()
                        } label: {
                            Image(systemName: "text.word.spacing")
                                .font(.system(size: 12))
                                .foregroundStyle(state.wordWrap ? p.accent.color : p.inkMuted.color)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(state.wordWrap ? "Disable Word Wrap (⌥Z)" : "Enable Word Wrap (⌥Z)")
                    }

                    Button {
                        state.toggleAppearance()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: state.appearance == .night ? "moon.fill" : "sun.max.fill")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.accent.color)
                            Text(state.appearance.label)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(p.inkSecondary.color)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule()
                                .fill(p.surfaceElevated.color)
                                .overlay(Capsule().stroke(p.border.color, lineWidth: 0.75))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Switch Day / Night Mode (⇧⌘D)")
                }
                .padding(.trailing, 14)
            }

            // Centered Mode Segmented Control: Source | Preview | Diff
            if state.currentFile != nil {
                modeSwitcher
            }
        }
        .frame(height: 42)
        .background(p.chrome.color)
    }

    private var modeSwitcher: some View {
        let p = state.palette
        let canPreview = state.currentFile?.supportsPreview ?? false

        return HStack(spacing: 2) {
            modeButton(.source, enabled: true, dot: false)
            modeButton(.preview, enabled: canPreview, dot: false)
            modeButton(.diff, enabled: state.gitRepo != nil, dot: state.currentFileHasGitChanges)
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(p.sidebar.color)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(p.border.color, lineWidth: 0.75))
        )
    }

    @ViewBuilder
    private func modeButton(_ mode: ReaderMode, enabled: Bool, dot: Bool) -> some View {
        let p = state.palette
        let active = state.viewMode == mode
        Button {
            state.setViewMode(mode)
        } label: {
            HStack(spacing: 4) {
                Text(mode.rawValue)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                if dot {
                    Circle()
                        .fill(p.accent.color)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(
                !enabled ? p.inkMuted.color.opacity(0.45) :
                    (active ? p.ink.color : p.inkSecondary.color)
            )
            .padding(.horizontal, 10)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(active ? p.surfaceElevated.color : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Main Reader Canvas

    @ViewBuilder
    private var readerCanvas: some View {
        let p = state.palette
        if let file = state.currentFile {
            if state.viewMode == .diff {
                DiffContainerView(state: state)
            } else if let error = state.loadError {
                VStack(spacing: 8) {
                    Text("Unable to read file")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(p.ink.color)
                    Text(error)
                        .font(.system(size: 12.5))
                        .foregroundStyle(p.inkMuted.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.canvas.color)
            } else if state.isBinaryFile {
                VStack(spacing: 8) {
                    Text("Binary file")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(p.ink.color)
                    Text("Slate is built for reading code, HTML, and Markdown.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(p.inkMuted.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.canvas.color)
            } else {
                // Keep Source & Preview views mounted once activated so ⌘1 <-> ⌘2 is 0ms;
                // defer WKWebView instantiation until Preview is actually used (saves ~85 MB RAM on pure-code sessions).
                ZStack {
                    CodeReaderView(
                        payload: state.documentPayload,
                        documentVersion: state.documentVersion,
                        fileURL: file.url,
                        language: file.language,
                        palette: p,
                        fontSize: state.fontSize,
                        wordWrap: state.wordWrap,
                        findTrigger: state.findTrigger,
                        jumpToLineTarget: state.jumpToLineTarget,
                        jumpToLineTrigger: state.jumpToLineTrigger,
                        savedScrollOrigin: { url in state.savedScrollOffset(for: url) },
                        onSaveScrollOrigin: { origin, url in state.saveScrollOffset(origin, for: url) }
                    )
                    .opacity(state.viewMode == .source ? 1 : 0)
                    .allowsHitTesting(state.viewMode == .source)

                    if file.supportsPreview && (state.hasActivatedPreview || state.viewMode == .preview) {
                        PreviewView(
                            file: file,
                            workspaceRoot: state.workspaceRoot,
                            payload: state.documentPayload,
                            documentVersion: state.documentVersion,
                            appearance: state.appearance,
                            fontSize: state.fontSize,
                            onOpenLocalFile: { url in
                                state.selectFile(url)
                            }
                        )
                        .background(p.canvas.color)
                        .opacity(state.viewMode == .preview ? 1 : 0)
                        .allowsHitTesting(state.viewMode == .preview)
                    }
                }
            }
        } else {
            welcomeCanvas
        }
    }

    // MARK: - Minimal Welcome State

    private var welcomeCanvas: some View {
        let p = state.palette
        return VStack(spacing: 26) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(p.accent.color)
                        .frame(width: 10, height: 24)
                    Text("Slate")
                        .font(.system(size: 28, weight: .semibold, design: .default))
                        .tracking(-0.6)
                        .foregroundStyle(p.ink.color)
                }
                Text("Minimal reader for code, HTML, Markdown & Git diff — by AltSlate")
                    .font(.system(size: 13))
                    .foregroundStyle(p.inkMuted.color)
            }

            Button {
                state.openPanel()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("Open File or Folder")
                        .font(.system(size: 13, weight: .medium))
                    Text("⌘O")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.inkMuted.color)
                }
                .foregroundStyle(p.ink.color)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(p.surfaceElevated.color)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(p.border.color, lineWidth: 1))
                )
            }
            .buttonStyle(.plain)

            if !state.recentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT")
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(p.inkMuted.color)
                        .padding(.horizontal, 8)

                    VStack(spacing: 2) {
                        ForEach(state.recentURLs.prefix(6), id: \.self) { url in
                            Button {
                                state.open(url: url)
                            } label: {
                                HStack(spacing: 8) {
                                    Text(url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(p.ink.color)
                                    Spacer()
                                    Text(abbreviateHome(url.deletingLastPathComponent().path))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(p.inkMuted.color)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(p.hoverRow.color.opacity(0.6))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(width: 380)
            }

            HStack(spacing: 18) {
                shortcutHint("⌘P", "Quick Open")
                shortcutHint("⌘1 / 2 / 3", "Source · Preview · Diff")
                shortcutHint("⇧⌘D", "Day / Night")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.canvas.color)
    }

    private func shortcutHint(_ key: String, _ label: String) -> some View {
        let p = state.palette
        return HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(p.inkSecondary.color)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(p.chrome.color)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.border.color, lineWidth: 0.5))
                )
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(p.inkMuted.color)
        }
    }

    private func sidebarResizeHandle(borderColor: Color) -> some View {
        ZStack {
            Rectangle()
                .fill(borderColor)
                .frame(width: 0.75)
        }
        .frame(width: 5)
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragStartWidth == nil {
                        sidebarDragStartWidth = state.sidebarWidth
                    }
                    let base = sidebarDragStartWidth ?? state.sidebarWidth
                    state.sidebarWidth = min(420, max(170, base + value.translation.width))
                }
                .onEnded { _ in
                    sidebarDragStartWidth = nil
                }
        )
        .padding(.horizontal, -2)
    }

    private func abbreviateHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        DraggableTitlebarView()
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class DraggableTitlebarView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}
