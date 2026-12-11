import AppKit
import SlateCore
import SwiftUI

struct CodeReaderView: NSViewRepresentable {
    let payload: DocumentPayload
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

        // Explicit TextKit 1 stack with non-contiguous layout + render-only temporary attributes
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        textStorage.addLayoutManager(layoutManager)

        let textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = wordWrap
        textContainer.heightTracksTextView = false
        layoutManager.addTextContainer(textContainer)

        let textView = ReadOnlyCodeTextView(frame: NSRect(x: 0, y: 0, width: 900, height: 700), textContainer: textContainer)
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
        textView.minSize = NSSize(width: 200, height: 200)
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
        context.coordinator.update(
            payload: payload,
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

        private var lastPayloadFileURL: URL?
        private var lastDocumentVersion: Int = -1
        private var lastLanguage: Language = .plain
        private var lastPaletteMode: AppearanceMode?
        private var lastFontSize: CGFloat = 0
        private var lastWordWrap: Bool?
        private var lastFindTrigger: Int = 0

        private var currentLanguage: Language = .plain
        private var currentPalette: SlatePalette = .day
        private var currentFontSize: CGFloat = 13.5
        private var currentWordWrap: Bool = false

        private var payload: DocumentPayload = .empty
        private var highlightedChunks: Set<Int> = []
        private var colorCache: [TokenKind: NSColor] = [:]
        private let chunkSize = 200
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?
        private var clipFrameObserver: NSObjectProtocol?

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

            scrollView.contentView.postsFrameChangedNotifications = true
            clipFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncTextViewMinSize()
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
            if let obs = clipFrameObserver { NotificationCenter.default.removeObserver(obs) }
            boundsObserver = nil
            frameObserver = nil
            clipFrameObserver = nil
        }

        private func rebuildColorCache(for palette: SlatePalette) {
            colorCache = [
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
        }

        private func syncTextViewMinSize() {
            guard let scrollView, let textView else { return }
            let clipSize = scrollView.contentSize
            guard clipSize.width > 10 && clipSize.height > 10 else { return }
            textView.minSize = clipSize
            var frame = textView.frame
            if currentWordWrap {
                frame.size.width = clipSize.width
                frame.size.height = max(frame.size.height, clipSize.height)
            } else {
                frame.size.width = max(frame.size.width, clipSize.width)
                frame.size.height = max(frame.size.height, clipSize.height)
            }
            if abs(frame.size.width - textView.frame.size.width) > 0.5 ||
                abs(frame.size.height - textView.frame.size.height) > 0.5 {
                textView.frame = frame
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
            findTrigger: Int
        ) {
            guard let scrollView, let textView, let gutter else { return }

            currentLanguage = language
            currentPalette = palette
            currentFontSize = fontSize
            currentWordWrap = wordWrap

            let payloadMatchesFile = (fileURL == nil) || (payload.fileURL == nil) || (payload.fileURL == fileURL)
            let fileChanged = (payload.fileURL != lastPayloadFileURL)
            let contentChanged = payloadMatchesFile && ((documentVersion != lastDocumentVersion) || fileChanged || (language != lastLanguage))
            let styleChanged = (palette.mode != lastPaletteMode) || (abs(fontSize - lastFontSize) > 0.01)
            let wrapChanged = (wordWrap != lastWordWrap)

            if palette.mode != lastPaletteMode || colorCache.isEmpty {
                rebuildColorCache(for: palette)
            }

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
                lastPayloadFileURL = payload.fileURL
                lastDocumentVersion = documentVersion
                lastLanguage = language
                lastPaletteMode = palette.mode
                lastFontSize = fontSize

                loadPayload(payload, palette: palette, fontSize: fontSize)

                if !fileChanged {
                    scrollView.contentView.scroll(to: savedOrigin)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                } else {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
                highlightVisibleChunks(forceTopChunk: fileChanged)
            } else if styleChanged {
                lastPaletteMode = palette.mode
                lastFontSize = fontSize
                restyleBaseAttributes(palette: palette, fontSize: fontSize)
                highlightedChunks.removeAll()
                highlightVisibleChunks(forceTopChunk: false)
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
            let clipSize = scrollView.contentSize
            scrollView.hasHorizontalScroller = !wrap
            textView.isHorizontallyResizable = !wrap
            if clipSize.width > 10 && clipSize.height > 10 {
                textView.minSize = clipSize
            }
            if wrap {
                let width = max(200, clipSize.width - textView.textContainerInset.width * 2)
                container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                container.widthTracksTextView = true
                textView.autoresizingMask = [.width]
                var frame = textView.frame
                frame.size.width = max(200, clipSize.width)
                frame.size.height = max(frame.size.height, clipSize.height)
                textView.frame = frame
            } else {
                container.widthTracksTextView = false
                container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                textView.autoresizingMask = []
                var frame = textView.frame
                frame.size.width = max(frame.size.width, max(200, clipSize.width))
                frame.size.height = max(frame.size.height, max(200, clipSize.height))
                textView.frame = frame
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

        private func loadPayload(_ newPayload: DocumentPayload, palette: SlatePalette, fontSize: CGFloat) {
            guard let scrollView, let textView, let storage = textView.textStorage else { return }
            self.payload = newPayload
            highlightedChunks.removeAll()

            let attrs = baseAttributes(palette: palette, fontSize: fontSize)
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: newPayload.text, attributes: attrs))
            storage.endEditing()

            // Never call usedRect(for:) on huge files (that forces full-document layout!).
            // Instead lay out ONLY the visible viewport and estimate vertical frame from lineCount.
            let clip = scrollView.contentSize
            let safeW = max(clip.width, 600)
            let safeH = max(clip.height, 400)
            let estLineH = ceil(fontSize * 1.38 + 2)
            let estH = max(safeH, CGFloat(newPayload.lineIndex.lineCount) * estLineH + 64)
            textView.minSize = NSSize(width: safeW, height: safeH)
            textView.frame = NSRect(origin: .zero, size: NSSize(width: safeW, height: estH))

            if let lm = textView.layoutManager, let tc = textView.textContainer {
                if storage.length > 0 {
                    lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: storage.length))
                }
                lm.ensureLayout(forBoundingRect: NSRect(origin: .zero, size: NSSize(width: safeW, height: safeH + 400)), in: tc)
            }

            gutter?.lineIndex = newPayload.lineIndex
            gutter?.updateThickness(lineCount: newPayload.lineIndex.lineCount)
            gutter?.needsDisplay = true
            textView.needsDisplay = true
        }

        private func restyleBaseAttributes(palette: SlatePalette, fontSize: CGFloat) {
            guard let textView, let storage = textView.textStorage, storage.length > 0 else { return }
            let fullRange = NSRange(location: 0, length: storage.length)
            textView.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: fullRange)
            let attrs = baseAttributes(palette: palette, fontSize: fontSize)
            storage.beginEditing()
            storage.setAttributes(attrs, range: fullRange)
            storage.endEditing()
        }

        /// Highlights only visible 200-line chunks using render-only `addTemporaryAttribute`
        /// (ZERO NSTextStorage.processEditing(), ZERO layout invalidation during scrolling!).
        private func highlightVisibleChunks(forceTopChunk: Bool = false) {
            let chunkStates = payload.chunkStates
            let lineIndex = payload.lineIndex
            let utf16Units = payload.utf16Units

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

            let firstChunk: Int
            let lastChunk: Int

            if forceTopChunk {
                firstChunk = 0
                lastChunk = 0
            } else {
                let visibleRect = scrollView.contentView.documentVisibleRect
                let paddedRect = visibleRect.insetBy(dx: 0, dy: -600)
                let glyphRange = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: paddedRect, in: textContainer)
                if glyphRange.length == 0 {
                    firstChunk = 0
                    lastChunk = 0
                } else {
                    let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                    let startLine = max(0, lineIndex.lineIndex(forUTF16Offset: charRange.location) - 40)
                    let endOffset = min(max(0, storage.length - 1), charRange.location + charRange.length)
                    let endLine = min(lineIndex.lineCount - 1, lineIndex.lineIndex(forUTF16Offset: endOffset) + 80)
                    firstChunk = startLine / chunkSize
                    lastChunk = min(chunkStates.count - 1, endLine / chunkSize)
                }
            }

            guard firstChunk <= lastChunk else { return }

            var chunksToHighlight: [Int] = []
            for c in firstChunk...lastChunk where !highlightedChunks.contains(c) {
                chunksToHighlight.append(c)
            }
            guard !chunksToHighlight.isEmpty else { return }

            let lang = currentLanguage
            let totalLines = lineIndex.lineCount
            let maxLen = storage.length

            for chunk in chunksToHighlight {
                highlightedChunks.insert(chunk)
                let lineStart = chunk * chunkSize
                let lineEnd = min(totalLines, lineStart + chunkSize)
                var state = chunkStates[chunk]

                for line in lineStart..<lineEnd {
                    let r = lineIndex.utf16Range(forLine: line)
                    guard r.length > 0 && r.location + r.length <= maxLen else { continue }
                    let sliceEnd = min(r.location + r.length, r.location + SyntaxHighlighter.maxTokenizedLineUnits)
                    let tokens = SyntaxHighlighter.tokenizeUTF16Slice(
                        utf16Units,
                        range: r.location..<sliceEnd,
                        language: lang,
                        state: &state
                    )
                    for tok in tokens where tok.kind != .plain {
                        guard let color = colorCache[tok.kind] else { continue }
                        let absRange = NSRange(location: r.location + tok.location, length: tok.length)
                        guard absRange.location + absRange.length <= maxLen else { continue }
                        layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: absRange)
                    }
                }
            }
            textView.needsDisplay = true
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
    private let rightAlignedPara: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.alignment = .right
        return p
    }()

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

        palette.subtleBorder.nsColor.setFill()
        NSRect(x: bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height).fill()

        guard let textView = clientView as? NSTextView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer,
              let storage = textView.textStorage else {
            return
        }

        let relativePoint = convert(NSPoint.zero, from: textView)
        let visibleRect = scrollView?.contentView.documentVisibleRect ?? textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect, in: textContainer)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        let startLine = lineIndex.lineIndex(forUTF16Offset: charRange.location)
        let endLine = lineIndex.lineIndex(forUTF16Offset: charRange.location + charRange.length)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: gutterFont,
            .foregroundColor: palette.gutterText.nsColor,
            .paragraphStyle: rightAlignedPara
        ]

        let textLen = storage.length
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
