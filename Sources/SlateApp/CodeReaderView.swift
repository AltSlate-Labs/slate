import AppKit
import SlateCore
import SwiftUI

struct CodeReaderView: NSViewRepresentable {
    let text: String
    let documentVersion: Int
    let fileURL: URL?
    let language: Language
    let palette: SlatePalette
    let fontSize: CGFloat
    let wordWrap: Bool
    let findTrigger: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wordWrap
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = palette.canvas.nsColor

        // Explicit TextKit 1 stack with non-contiguous layout for instant opening of huge files
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = wordWrap
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)

        let textView = ReadOnlyCodeTextView(frame: .zero, textContainer: textContainer)
        textView.isEditable = false
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.isRichText = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = palette.canvas.nsColor
        textView.textContainerInset = NSSize(width: 14, height: 18)
        textView.isHorizontallyResizable = !wordWrap
        textView.isVerticallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = NSSize(width: 0, height: 0)
        textView.autoresizingMask = wordWrap ? [.width] : []

        scrollView.documentView = textView

        let gutter = LineNumberGutterView(scrollView: scrollView, orientation: .verticalRuler)
        gutter.clientView = textView
        gutter.palette = palette
        gutter.fontSize = fontSize
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        context.coordinator.attach(scrollView: scrollView, textView: textView, gutter: gutter)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coord = context.coordinator
        coord.update(
            text: text,
            documentVersion: documentVersion,
            fileURL: fileURL,
            language: language,
            palette: palette,
            fontSize: fontSize,
            wordWrap: wordWrap,
            findTrigger: findTrigger
        )
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        private weak var scrollView: NSScrollView?
        private weak var textView: ReadOnlyCodeTextView?
        private weak var gutter: LineNumberGutterView?

        private var lastFileURL: URL?
        private var lastDocumentVersion: Int = -1
        private var lastLanguage: Language = .plain
        private var lastPaletteMode: AppearanceMode?
        private var lastFontSize: CGFloat = 0
        private var lastWordWrap: Bool?
        private var lastFindTrigger: Int = 0

        private var currentLanguage: Language = .plain
        private var currentPalette: SlatePalette = .day
        private var currentFontSize: CGFloat = 13.5

        private var utf16Units: [UInt16] = []
        private var lineIndex = LineIndex(text: "")
        private var chunkStates: [LexerState] = []
        private var highlightedChunks: Set<Int> = []
        private let chunkSize = 200
        private var indexTask: Task<Void, Never>?
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?

        fileprivate func attach(scrollView: NSScrollView, textView: ReadOnlyCodeTextView, gutter: LineNumberGutterView) {
            self.scrollView = scrollView
            self.textView = textView
            self.gutter = gutter

            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.highlightVisibleChunks()
                    self?.gutter?.needsDisplay = true
                }
            }

            textView.postsFrameChangedNotifications = true
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.highlightVisibleChunks()
                    self?.gutter?.needsDisplay = true
                }
            }
        }

        func detach() {
            if let obs = boundsObserver { NotificationCenter.default.removeObserver(obs) }
            if let obs = frameObserver { NotificationCenter.default.removeObserver(obs) }
            boundsObserver = nil
            frameObserver = nil
            indexTask?.cancel()
            indexTask = nil
        }

        func update(
            text: String,
            documentVersion: Int,
            fileURL: URL?,
            language: Language,
            palette: SlatePalette,
            fontSize: CGFloat,
            wordWrap: Bool,
            findTrigger: Int
        ) {
            guard let scrollView, let textView, let gutter else { return }

            currentLanguage = language
            currentPalette = palette
            currentFontSize = fontSize

            let fileChanged = (fileURL != lastFileURL)
            let contentChanged = (documentVersion != lastDocumentVersion) || fileChanged || (language != lastLanguage)
            let styleChanged = (palette.mode != lastPaletteMode) || (abs(fontSize - lastFontSize) > 0.01)
            let wrapChanged = (wordWrap != lastWordWrap)

            if styleChanged {
                scrollView.backgroundColor = palette.canvas.nsColor
                textView.backgroundColor = palette.canvas.nsColor
                gutter.palette = palette
                gutter.fontSize = fontSize
                gutter.needsDisplay = true
            }

            if wrapChanged {
                applyWordWrap(wordWrap, scrollView: scrollView, textView: textView)
                lastWordWrap = wordWrap
            }

            if contentChanged {
                let savedOrigin = fileChanged ? .zero : scrollView.contentView.bounds.origin
                lastFileURL = fileURL
                lastDocumentVersion = documentVersion
                lastLanguage = language
                lastPaletteMode = palette.mode
                lastFontSize = fontSize

                loadText(text, language: language, palette: palette, fontSize: fontSize)

                if !fileChanged {
                    scrollView.contentView.scroll(to: savedOrigin)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                } else {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            } else if styleChanged {
                lastPaletteMode = palette.mode
                lastFontSize = fontSize
                restyleBaseAttributes(palette: palette, fontSize: fontSize)
                highlightedChunks.removeAll()
                highlightVisibleChunks()
            }

            if findTrigger != lastFindTrigger {
                lastFindTrigger = findTrigger
                let item = NSMenuItem()
                item.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
                textView.performTextFinderAction(item)
            }
        }

        private func applyWordWrap(_ wrap: Bool, scrollView: NSScrollView, textView: NSTextView) {
            guard let container = textView.textContainer else { return }
            scrollView.hasHorizontalScroller = !wrap
            textView.isHorizontallyResizable = !wrap
            if wrap {
                let width = max(200, scrollView.contentSize.width - textView.textContainerInset.width * 2)
                container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                container.widthTracksTextView = true
                textView.autoresizingMask = [.width]
                var frame = textView.frame
                frame.size.width = scrollView.contentSize.width
                textView.frame = frame
            } else {
                container.widthTracksTextView = false
                container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                textView.autoresizingMask = []
            }
            gutter?.needsDisplay = true
        }

        private func baseAttributes(palette: SlatePalette, fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
            let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            let para = NSMutableParagraphStyle()
            para.lineHeightMultiple = 1.38
            para.tabStops = []
            para.defaultTabInterval = font.advancement(forGlyph: font.glyph(withName: "space")).width * 4
            return [
                .font: font,
                .foregroundColor: palette.ink.nsColor,
                .paragraphStyle: para
            ]
        }

        private func loadText(_ text: String, language: Language, palette: SlatePalette, fontSize: CGFloat) {
            guard let textView, let storage = textView.textStorage else { return }
            indexTask?.cancel()
            highlightedChunks.removeAll()
            chunkStates = []

            let attrs = baseAttributes(palette: palette, fontSize: fontSize)
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: text, attributes: attrs))
            storage.endEditing()

            let idx = LineIndex(text: text)
            self.lineIndex = idx
            self.gutter?.lineIndex = idx
            self.gutter?.updateThickness(lineCount: idx.lineCount)
            self.gutter?.needsDisplay = true

            guard language != .plain && !text.isEmpty else {
                utf16Units = []
                return
            }

            let cSize = chunkSize
            let expectedVersion = lastDocumentVersion
            let expectedURL = lastFileURL

            // Build UTF-16 buffer & chunk boundary lexer states off the main thread
            indexTask = Task {
                let computed: ([UInt16], [LexerState]) = await Task.detached(priority: .userInitiated) {
                    let units = Array(text.utf16)
                    let states = SyntaxHighlighter.computeChunkStates(
                        utf16: units,
                        lineIndex: idx,
                        language: language,
                        chunkSize: cSize
                    )
                    return (units, states)
                }.value

                guard !Task.isCancelled,
                      self.lastDocumentVersion == expectedVersion,
                      self.lastFileURL == expectedURL else {
                    return
                }
                self.utf16Units = computed.0
                self.chunkStates = computed.1
                self.highlightVisibleChunks()
            }
        }

        private func restyleBaseAttributes(palette: SlatePalette, fontSize: CGFloat) {
            guard let storage = textView?.textStorage, storage.length > 0 else { return }
            let attrs = baseAttributes(palette: palette, fontSize: fontSize)
            storage.beginEditing()
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }

        /// Highlights only the 200-line chunks intersecting the visible viewport (+ generous scroll buffer).
        private func highlightVisibleChunks() {
            guard currentLanguage != .plain,
                  !chunkStates.isEmpty,
                  let scrollView,
                  let textView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer,
                  let storage = textView.textStorage,
                  storage.length > 0 else {
                return
            }

            let visibleRect = scrollView.contentView.documentVisibleRect
            let paddedRect = visibleRect.insetBy(dx: 0, dy: -600)
            let glyphRange = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: paddedRect, in: textContainer)
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

            let startLine = max(0, lineIndex.lineIndex(forUTF16Offset: charRange.location) - 40)
            let endOffset = min(max(0, storage.length - 1), charRange.location + charRange.length)
            let endLine = min(lineIndex.lineCount - 1, lineIndex.lineIndex(forUTF16Offset: endOffset) + 80)

            let firstChunk = startLine / chunkSize
            let lastChunk = min(chunkStates.count - 1, endLine / chunkSize)
            guard firstChunk <= lastChunk else { return }

            var chunksToHighlight: [Int] = []
            for c in firstChunk...lastChunk where !highlightedChunks.contains(c) {
                chunksToHighlight.append(c)
            }
            guard !chunksToHighlight.isEmpty else { return }

            let palette = currentPalette
            let lang = currentLanguage
            let totalLines = lineIndex.lineCount
            let maxLen = storage.length

            storage.beginEditing()
            for chunk in chunksToHighlight {
                highlightedChunks.insert(chunk)
                let lineStart = chunk * chunkSize
                let lineEnd = min(totalLines, lineStart + chunkSize)
                var state = chunkStates[chunk]

                for line in lineStart..<lineEnd {
                    let r = lineIndex.utf16Range(forLine: line)
                    guard r.length > 0 && r.location + r.length <= maxLen else { continue }
                    let sliceEnd = min(r.location + r.length, r.location + 8192)
                    let slice = Array(utf16Units[r.location..<sliceEnd])
                    let tokens = SyntaxHighlighter.tokenizeUTF16Line(slice, language: lang, state: &state)
                    for tok in tokens where tok.kind != .plain {
                        let absRange = NSRange(location: r.location + tok.location, length: tok.length)
                        guard absRange.location + absRange.length <= maxLen else { continue }
                        storage.addAttribute(.foregroundColor, value: palette.nsColor(for: tok.kind), range: absRange)
                    }
                }
            }
            storage.endEditing()
        }
    }
}

private final class ReadOnlyCodeTextView: NSTextView {
    override var acceptsFirstResponder: Bool { true }
}

/// Fast viewport-only line-number gutter drawing directly in `drawHashMarksAndLabels(in:)`.
private final class LineNumberGutterView: NSRulerView {
    var palette: SlatePalette = .day
    var fontSize: CGFloat = 13.5 {
        didSet {
            gutterFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, fontSize - 1.5), weight: .regular)
        }
    }
    var lineIndex = LineIndex(text: "")
    private var gutterFont: NSFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    func updateThickness(lineCount: Int) {
        let digits = max(3, String(max(1, lineCount)).count)
        let desired = CGFloat(digits) * max(7.5, fontSize * 0.62) + 22
        if abs(ruleThickness - desired) > 1 {
            ruleThickness = desired
        }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        palette.canvas.nsColor.setFill()
        rect.fill()

        // Subtle vertical divider
        palette.subtleBorder.nsColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()

        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }

        let relativePoint = convert(NSPoint.zero, from: textView)
        let visibleRect = scrollView?.contentView.documentVisibleRect ?? textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect, in: textContainer)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        let startLine = lineIndex.lineIndex(forUTF16Offset: charRange.location)
        let endLine = lineIndex.lineIndex(forUTF16Offset: charRange.location + charRange.length)

        let para = NSMutableParagraphStyle()
        para.alignment = .right
        let attrs: [NSAttributedString.Key: Any] = [
            .font: gutterFont,
            .foregroundColor: palette.gutterText.nsColor,
            .paragraphStyle: para
        ]

        let textLen = (textView.string as NSString).length
        let insetY = textView.textContainerInset.height

        for line in startLine...min(endLine, max(0, lineIndex.lineCount - 1)) {
            let lineOffset = lineIndex.lineStarts[line]
            let lineRect: NSRect
            if lineOffset < textLen {
                let gIndex = layoutManager.glyphIndexForCharacter(at: lineOffset)
                var effective = NSRange()
                lineRect = layoutManager.lineFragmentRect(forGlyphAt: gIndex, effectiveRange: &effective, withoutAdditionalLayout: true)
            } else {
                lineRect = layoutManager.extraLineFragmentRect
            }
            guard lineRect.height > 0 else { continue }

            let y = relativePoint.y + insetY + lineRect.minY + (lineRect.height - gutterFont.pointSize - 2) * 0.5
            let drawRect = NSRect(x: 4, y: y, width: ruleThickness - 14, height: lineRect.height)
            ("\(line + 1)" as NSString).draw(in: drawRect, withAttributes: attrs)
        }
    }
}
