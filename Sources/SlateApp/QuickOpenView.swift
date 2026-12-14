import SlateCore
import SwiftUI

struct QuickOpenView: View {
    @Bindable var state: AppState
    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var fieldFocused: Bool

    private var lineJumpNumber: Int? {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(":") else { return nil }
        let digits = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, let num = Int(digits), num >= 1 else { return nil }
        return num
    }

    private var isLineJumpMode: Bool {
        query.trimmingCharacters(in: .whitespaces).hasPrefix(":")
    }

    private var filtered: [QuickOpenItem] {
        _ = state.quickOpenVersion
        return FuzzyMatcher.filter(state.quickOpenItems, query: query, limit: 40)
    }

    var body: some View {
        let p = state.palette
        ZStack(alignment: .top) {
            Color.black.opacity(state.appearance == .night ? 0.45 : 0.18)
                .ignoresSafeArea()
                .onTapGesture {
                    state.isQuickOpenPresented = false
                }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(p.inkMuted.color)

                    TextField("Jump to file or :line…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(p.ink.color)
                        .focused($fieldFocused)
                        .onSubmit {
                            openSelected()
                        }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(p.inkMuted.color)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Rectangle().fill(p.border.color).frame(height: 0.75)

                if isLineJumpMode {
                    VStack(spacing: 4) {
                        if let line = lineJumpNumber {
                            let clamped = min(max(1, line), max(1, state.lineCount))
                            Text("Jump to line \(clamped) of \(max(1, state.lineCount))")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(p.ink.color)
                            Text("Press Return to jump")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.inkMuted.color)
                        } else {
                            Text("Type a line number (1–\(max(1, state.lineCount)))")
                                .font(.system(size: 12.5))
                                .foregroundStyle(p.inkMuted.color)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                } else if state.isQuickOpenIndexing && filtered.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Indexing files…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(p.inkMuted.color)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else if filtered.isEmpty {
                    Text(state.workspaceRoot == nil ? "Open a folder first (⌘O)" : "No matching files")
                        .font(.system(size: 12.5))
                        .foregroundStyle(p.inkMuted.color)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 1) {
                                ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                    let isSelected = idx == selectedIndex
                                    Button {
                                        state.selectFile(item.url)
                                        state.isQuickOpenPresented = false
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text(item.fileName)
                                                .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                                .foregroundStyle(p.ink.color)
                                                .lineLimit(1)

                                            let dir = (item.relativePath as NSString).deletingLastPathComponent
                                            if !dir.isEmpty && dir != "." {
                                                Text(dir)
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(p.inkMuted.color)
                                                    .lineLimit(1)
                                                    .truncationMode(.head)
                                            }
                                            Spacer()
                                            if let status = state.gitStatusByPath[item.url.standardizedFileURL.path] {
                                                Text(status.badge)
                                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(p.color(for: status))
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(isSelected ? p.selectionRow.color : Color.clear)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(idx)
                                }
                            }
                            .padding(6)
                        }
                        .frame(maxHeight: 320)
                        .onChange(of: selectedIndex) { _, newIdx in
                            proxy.scrollTo(newIdx, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 520)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(p.surfaceElevated.color)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(p.border.color, lineWidth: 1))
                    .shadow(color: .black.opacity(state.appearance == .night ? 0.55 : 0.14), radius: 24, y: 12)
            )
            .padding(.top, 76)
        }
        .onAppear {
            query = state.quickOpenInitialQuery
            selectedIndex = 0
            fieldFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            if !filtered.isEmpty {
                selectedIndex = max(0, selectedIndex - 1)
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !filtered.isEmpty {
                selectedIndex = min(filtered.count - 1, selectedIndex + 1)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            state.isQuickOpenPresented = false
            return .handled
        }
    }

    private func openSelected() {
        if let line = lineJumpNumber {
            state.jumpToLine(line)
            state.isQuickOpenPresented = false
            return
        }
        let items = filtered
        guard !items.isEmpty else { return }
        let idx = min(max(0, selectedIndex), items.count - 1)
        state.selectFile(items[idx].url)
        state.isQuickOpenPresented = false
    }
}
