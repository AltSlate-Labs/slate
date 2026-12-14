import AppKit
import CoreText

/// Zero-allocation CoreText glyph renderer for tabular line numbers (`0`–`9`).
/// Replaces `("\(n)" as NSString).draw(in:)` (which allocated a Swift String, NSString bridge,
/// and NSStringDrawingContext on every row every frame) with a single `CTFontDrawGlyphs` call!
@MainActor
final class LineNumberGlyphDrawer {
    private var ctFont: CTFont
    private var digitGlyphs: [CGGlyph] = [CGGlyph](repeating: 0, count: 10)
    private var digitAdvance: CGFloat = 7.0
    private var fontAscent: CGFloat = 9.5
    private var fontSize: CGFloat = 12.0
    private var fillColor: CGColor = NSColor.secondaryLabelColor.cgColor

    init() {
        self.ctFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular) as CTFont
        configure(font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: .secondaryLabelColor)
    }

    func configure(font: NSFont, color: NSColor) {
        self.ctFont = font as CTFont
        self.fontSize = font.pointSize
        self.fontAscent = font.ascender
        self.fillColor = color.cgColor

        var chars: [UniChar] = [48, 49, 50, 51, 52, 53, 54, 55, 56, 57] // '0'...'9'
        CTFontGetGlyphsForCharacters(ctFont, &chars, &digitGlyphs, 10)
        var adv = CGSize.zero
        var zeroGlyph = digitGlyphs[0]
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &zeroGlyph, &adv, 1)
        self.digitAdvance = adv.width > 0 ? adv.width : (fontSize * 0.6)
    }

    /// Draws `number` right-aligned against `rightEdgeX` inside a flipped CGContext (`y` increases downward).
    @inline(__always)
    func drawRightAligned(_ number: Int, rightEdgeX: CGFloat, rowMinY: CGFloat, rowHeight: CGFloat, in ctx: CGContext) {
        guard number >= 0 else { return }
        // Extract digits into a tiny local buffer (reversed), max 10 digits for 32-bit line counts
        var revDigits: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var count = 0
        var n = number
        withUnsafeMutableBytes(of: &revDigits) { raw in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            if n == 0 {
                ptr[0] = 0
                count = 1
            } else {
                while n > 0 && count < 10 {
                    ptr[count] = UInt8(n % 10)
                    n /= 10
                    count += 1
                }
            }

            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            let baselineY = floor(rowMinY + (rowHeight - fontSize) * 0.5 + fontAscent)
            let startX = rightEdgeX - CGFloat(count) * digitAdvance

            for i in 0..<count {
                let d = Int(ptr[count - 1 - i])
                glyphs[i] = digitGlyphs[d]
                // CTFontDrawGlyphs transforms `positions` by `textMatrix` (scale y = -1), so negate y
                positions[i] = CGPoint(x: startX + CGFloat(i) * digitAdvance, y: -baselineY)
            }

            ctx.saveGState()
            ctx.setFillColor(fillColor)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            CTFontDrawGlyphs(ctFont, glyphs, positions, count, ctx)
            ctx.restoreGState()
        }
    }
}
