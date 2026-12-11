import AppKit
import SlateCore
import SwiftUI
import UniformTypeIdentifiers
@preconcurrency import WebKit

struct PreviewView: NSViewRepresentable {
    let file: FileInfo
    let workspaceRoot: URL?
    let payload: DocumentPayload
    let documentVersion: Int
    let appearance: AppearanceMode
    let fontSize: CGFloat
    let onOpenLocalFile: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenLocalFile: onOpenLocalFile)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(context.coordinator.schemeHandler, forURLScheme: "slate-md")
        config.userContentController.add(context.coordinator, name: "slateCopy")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.webView = webView
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: webView,
            file: file,
            workspaceRoot: workspaceRoot,
            markdownText: payload.text,
            documentVersion: documentVersion,
            appearance: appearance,
            fontSize: fontSize
        )
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let schemeHandler = SlateMarkdownSchemeHandler()
        let onOpenLocalFile: (URL) -> Void

        private var lastFileURL: URL?
        private var lastVersion: Int = -1
        private var lastAppearance: AppearanceMode?
        private var lastFontSize: CGFloat = 0
        private var pendingRestoreScrollY: Double?

        init(onOpenLocalFile: @escaping (URL) -> Void) {
            self.onOpenLocalFile = onOpenLocalFile
        }

        func update(
            webView: WKWebView,
            file: FileInfo,
            workspaceRoot: URL?,
            markdownText: String,
            documentVersion: Int,
            appearance: AppearanceMode,
            fontSize: CGFloat
        ) {
            let fileChanged = (file.url != lastFileURL)
            let contentChanged = fileChanged || (documentVersion != lastVersion)
            let appearanceChanged = (appearance != lastAppearance)
            let fontChanged = abs(fontSize - lastFontSize) > 0.01

            // Sync WebKit prefers-color-scheme for native HTML previews too
            webView.appearance = NSAppearance(named: appearance == .night ? .darkAqua : .aqua)

            if file.previewKind == .markdown {
                if contentChanged {
                    let shouldPreserveScroll = !fileChanged && lastFileURL != nil
                    let html = MarkdownRenderer.renderDocument(
                        markdown: markdownText,
                        title: file.url.lastPathComponent,
                        mode: appearance,
                        fontSize: Double(fontSize + 1.5),
                        baseURLString: "slate-md://asset/"
                    )
                    schemeHandler.update(renderedHTML: html, baseDirectory: file.url.deletingLastPathComponent())

                    lastFileURL = file.url
                    lastVersion = documentVersion
                    lastAppearance = appearance
                    lastFontSize = fontSize

                    let loadDoc = { [weak webView] in
                        let url = URL(string: "slate-md://doc/preview?v=\(documentVersion)")!
                        webView?.load(URLRequest(url: url))
                    }

                    if shouldPreserveScroll {
                        webView.evaluateJavaScript("window.scrollY || 0") { [weak self] val, _ in
                            self?.pendingRestoreScrollY = val as? Double
                            loadDoc()
                        }
                    } else {
                        pendingRestoreScrollY = nil
                        loadDoc()
                    }
                } else {
                    if appearanceChanged {
                        lastAppearance = appearance
                        webView.evaluateJavaScript("window.__slateSetTheme && window.__slateSetTheme('\(appearance.rawValue)');")
                    }
                    if fontChanged {
                        lastFontSize = fontSize
                        webView.evaluateJavaScript("window.__slateSetFontSize && window.__slateSetFontSize(\(Int(fontSize + 1.5)));")
                    }
                }
            } else if file.previewKind == .html {
                if contentChanged {
                    let shouldPreserveScroll = !fileChanged && lastFileURL != nil
                    lastFileURL = file.url
                    lastVersion = documentVersion
                    lastAppearance = appearance
                    lastFontSize = fontSize

                    let readRoot = accessRoot(for: file.url, workspaceRoot: workspaceRoot)
                    let loadHTML: () -> Void = { [weak webView] in
                        _ = webView?.loadFileURL(file.url, allowingReadAccessTo: readRoot)
                    }
                    if shouldPreserveScroll {
                        webView.evaluateJavaScript("window.scrollY || 0") { [weak self] val, _ in
                            self?.pendingRestoreScrollY = val as? Double
                            loadHTML()
                        }
                    } else {
                        pendingRestoreScrollY = nil
                        loadHTML()
                    }
                } else if appearanceChanged {
                    lastAppearance = appearance
                }
            }
        }

        private func accessRoot(for fileURL: URL, workspaceRoot: URL?) -> URL {
            if let root = workspaceRoot,
               fileURL.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") {
                return root.standardizedFileURL
            }
            return fileURL.deletingLastPathComponent()
        }

        // MARK: - WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let y = pendingRestoreScrollY, y > 0 {
                pendingRestoreScrollY = nil
                webView.evaluateJavaScript("window.scrollTo(0, \(y));")
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if navigationAction.navigationType == .linkActivated {
                if url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                if url.scheme == "slate-md", url.host == "asset", let base = schemeHandler.baseDirectory {
                    let rel = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
                    let target = base.appendingPathComponent(rel).standardizedFileURL
                    if FileManager.default.fileExists(atPath: target.path) {
                        onOpenLocalFile(target)
                        decisionHandler(.cancel)
                        return
                    }
                }
                if url.isFileURL, url != lastFileURL, FileManager.default.fileExists(atPath: url.path) {
                    onOpenLocalFile(url)
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        // MARK: - WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "slateCopy", let text = message.body as? String {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
            }
        }
    }
}

/// Serves rendered Markdown HTML and relative local assets (images, SVGs) directly from disk
/// with zero temporary files written.
@MainActor
final class SlateMarkdownSchemeHandler: NSObject, WKURLSchemeHandler {
    private var renderedHTML: String = ""
    private(set) var baseDirectory: URL?

    func update(renderedHTML: String, baseDirectory: URL) {
        self.renderedHTML = renderedHTML
        self.baseDirectory = baseDirectory
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }

        if url.host == "doc" {
            let data = Data(renderedHTML.utf8)
            let response = URLResponse(
                url: url,
                mimeType: "text/html",
                expectedContentLength: data.count,
                textEncodingName: "utf-8"
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
            return
        }

        if url.host == "asset", let base = baseDirectory {
            let relPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
            let fileURL = base.appendingPathComponent(relPath).standardizedFileURL
            if let data = try? Data(contentsOf: fileURL) {
                let mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let response = URLResponse(
                    url: url,
                    mimeType: mime,
                    expectedContentLength: data.count,
                    textEncodingName: nil
                )
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
                return
            }
        }

        urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
