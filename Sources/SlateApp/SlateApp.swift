import AppKit
import SlateCore
import SwiftUI

@main
struct SlateApp: App {
    @NSApplicationDelegateAdaptor(SlateAppDelegate.self) var appDelegate
    @State private var state = AppState()

    var body: some Scene {
        Window("Slate", id: "main") {
            MainWindowView(state: state)
                .frame(minWidth: 720, minHeight: 480)
                .onAppear {
                    appDelegate.bind(state: state)
                    if ProcessInfo.processInfo.environment["SLATE_VERIFY_OUT"] != nil {
                        ScenarioVerifier.runIfRequested(state: state)
                    } else {
                        openInitialArgumentsIfNeeded()
                    }
                }
                .onOpenURL { url in
                    state.open(url: url)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1160, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open File or Folder…") {
                    state.openPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Quick Open…") {
                    state.toggleQuickOpen()
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(state.workspaceRoot == nil)

                Button("Go to Line…") {
                    state.toggleQuickOpen(initialQuery: ":")
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(state.currentFile == nil)

                Divider()

                Button("Copy File Path") {
                    state.copyCurrentFilePath()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(state.currentFile == nil)
            }

            CommandGroup(after: .textEditing) {
                Button("Find in File…") {
                    state.triggerFind()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(state.currentFile == nil)
            }

            CommandMenu("View") {
                Button("Source") {
                    state.setViewMode(.source)
                }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(state.currentFile == nil)

                Button("Preview") {
                    state.setViewMode(.preview)
                }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!(state.currentFile?.supportsPreview ?? false))

                Button("Git Diff") {
                    state.setViewMode(.diff)
                }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(state.currentFile == nil || state.gitRepo == nil)

                Divider()

                Button(state.sidebarVisible ? "Hide Sidebar" : "Show Sidebar") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        state.sidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("b", modifiers: .command)

                Button("Toggle Word Wrap") {
                    state.wordWrap.toggle()
                }
                .keyboardShortcut("z", modifiers: .option)

                Button(state.appearance == .night ? "Switch to Day Mode" : "Switch to Night Mode") {
                    state.toggleAppearance()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Divider()

                Button("Back") {
                    state.goBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!state.canGoBack)

                Button("Forward") {
                    state.goForward()
                }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(!state.canGoForward)

                Divider()

                Button("Next Diff Hunk") {
                    state.jumpHunk(delta: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(state.viewMode != .diff)

                Button("Previous Diff Hunk") {
                    state.jumpHunk(delta: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(state.viewMode != .diff)

                Button("Next Changed File") {
                    state.stepChangedFile(delta: 1)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(state.gitChangesCount == 0)

                Button("Previous Changed File") {
                    state.stepChangedFile(delta: -1)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(state.gitChangesCount == 0)

                Divider()

                Button("Zoom In") {
                    state.zoomIn()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Zoom Out") {
                    state.zoomOut()
                }
                .keyboardShortcut("-", modifiers: .command)

                Button("Reset Zoom") {
                    state.zoomReset()
                }
                .keyboardShortcut("0", modifiers: .command)

                Divider()

                Button("Reload") {
                    state.refreshAll()
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }
    }

    private func openInitialArgumentsIfNeeded() {
        guard !appDelegate.didProcessLaunchArgs else { return }
        appDelegate.didProcessLaunchArgs = true

        if let pending = appDelegate.pendingOpenURLs.first {
            appDelegate.pendingOpenURLs.removeAll()
            state.open(url: pending)
            return
        }

        let args = Array(CommandLine.arguments.dropFirst())
        let cwd = FileManager.default.currentDirectoryPath
        for arg in args {
            if arg.hasPrefix("-") { continue }
            let expanded = (arg as NSString).expandingTildeInPath
            let url: URL
            if expanded.hasPrefix("/") {
                url = URL(fileURLWithPath: expanded)
            } else {
                url = URL(fileURLWithPath: cwd).appendingPathComponent(expanded)
            }
            if FileManager.default.fileExists(atPath: url.path) {
                state.open(url: url)
                return
            }
        }
    }
}

@MainActor
final class SlateAppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState?
    var pendingOpenURLs: [URL] = []
    var didProcessLaunchArgs = false

    func bind(state: AppState) {
        self.state = state
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs.removeAll()
            if let first = urls.first {
                state.open(url: first)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let state {
            state.open(url: first)
        } else {
            pendingOpenURLs.append(first)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
