import Foundation

public struct RGBA: Sendable, Equatable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.r = Double((hex >> 16) & 0xFF) / 255.0
        self.g = Double((hex >> 8) & 0xFF) / 255.0
        self.b = Double(hex & 0xFF) / 255.0
        self.a = alpha
    }

    public var cssHex: String {
        let ri = Int(round(r * 255))
        let gi = Int(round(g * 255))
        let bi = Int(round(b * 255))
        if a < 0.999 {
            return String(format: "rgba(%d, %d, %d, %.3f)", ri, gi, bi, a)
        }
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

public enum AppearanceMode: String, Sendable, CaseIterable, Equatable {
    case day
    case night

    public mutating func toggle() {
        self = self == .day ? .night : .day
    }

    public var label: String {
        self == .day ? "Day" : "Night"
    }
}

public struct SlatePalette: Sendable, Equatable {
    public let mode: AppearanceMode

    // Surfaces
    public let canvas: RGBA
    public let chrome: RGBA
    public let sidebar: RGBA
    public let surfaceElevated: RGBA
    public let border: RGBA
    public let subtleBorder: RGBA
    public let selectionRow: RGBA
    public let hoverRow: RGBA

    // Ink
    public let ink: RGBA
    public let inkSecondary: RGBA
    public let inkMuted: RGBA
    public let gutterText: RGBA

    // AltSlate Nickel Accent
    public let accent: RGBA
    public let accentSoft: RGBA

    // Syntax
    public let synKeyword: RGBA
    public let synType: RGBA
    public let synString: RGBA
    public let synNumber: RGBA
    public let synComment: RGBA
    public let synFunction: RGBA
    public let synProperty: RGBA
    public let synTag: RGBA
    public let synAttribute: RGBA
    public let synHeading: RGBA
    public let synPunctuation: RGBA

    // Git & Diff
    public let diffAddedBg: RGBA
    public let diffAddedWordBg: RGBA
    public let diffAddedText: RGBA
    public let diffRemovedBg: RGBA
    public let diffRemovedWordBg: RGBA
    public let diffRemovedText: RGBA
    public let diffHunkBg: RGBA
    public let diffHunkText: RGBA
    public let gitModified: RGBA
    public let gitAdded: RGBA
    public let gitDeleted: RGBA
    public let gitUntracked: RGBA

    public static func forMode(_ mode: AppearanceMode) -> SlatePalette {
        mode == .day ? .day : .night
    }

    /// Warm editorial paper theme — high legibility, low eye fatigue, subtle AltSlate Nickel accent.
    public static let day = SlatePalette(
        mode: .day,
        canvas: RGBA(hex: 0xFDFCFA),
        chrome: RGBA(hex: 0xF5F3EF),
        sidebar: RGBA(hex: 0xF7F5F2),
        surfaceElevated: RGBA(hex: 0xFFFFFF),
        border: RGBA(hex: 0xE5E1DA),
        subtleBorder: RGBA(hex: 0xEFECE6),
        selectionRow: RGBA(hex: 0xFF9900, alpha: 0.13),
        hoverRow: RGBA(hex: 0x1A1816, alpha: 0.045),
        ink: RGBA(hex: 0x1C1917),
        inkSecondary: RGBA(hex: 0x57534E),
        inkMuted: RGBA(hex: 0x8C857D),
        gutterText: RGBA(hex: 0xA8A29E),
        accent: RGBA(hex: 0xD97706),
        accentSoft: RGBA(hex: 0xFF9900, alpha: 0.12),
        synKeyword: RGBA(hex: 0x9D2B5B),
        synType: RGBA(hex: 0x1D5C87),
        synString: RGBA(hex: 0x1F6F4A),
        synNumber: RGBA(hex: 0xB45309),
        synComment: RGBA(hex: 0x8A837C),
        synFunction: RGBA(hex: 0x4E3D96),
        synProperty: RGBA(hex: 0x2F5E6E),
        synTag: RGBA(hex: 0x9D2B5B),
        synAttribute: RGBA(hex: 0x9A5B13),
        synHeading: RGBA(hex: 0x35232D),
        synPunctuation: RGBA(hex: 0x78716C),
        diffAddedBg: RGBA(hex: 0x16A34A, alpha: 0.10),
        diffAddedWordBg: RGBA(hex: 0x16A34A, alpha: 0.25),
        diffAddedText: RGBA(hex: 0x15803D),
        diffRemovedBg: RGBA(hex: 0xDC2626, alpha: 0.095),
        diffRemovedWordBg: RGBA(hex: 0xDC2626, alpha: 0.24),
        diffRemovedText: RGBA(hex: 0xB91C1C),
        diffHunkBg: RGBA(hex: 0xF2EFEA),
        diffHunkText: RGBA(hex: 0x6B645D),
        gitModified: RGBA(hex: 0xD97706),
        gitAdded: RGBA(hex: 0x16A34A),
        gitDeleted: RGBA(hex: 0xDC2626),
        gitUntracked: RGBA(hex: 0x0284C7)
    )

    /// Deep restful charcoal-ink theme with subtle AltSlate plum-charcoal undertone & Nickel Amber accents.
    public static let night = SlatePalette(
        mode: .night,
        canvas: RGBA(hex: 0x131114),
        chrome: RGBA(hex: 0x1A171C),
        sidebar: RGBA(hex: 0x171419),
        surfaceElevated: RGBA(hex: 0x221E25),
        border: RGBA(hex: 0x2D2832),
        subtleBorder: RGBA(hex: 0x231F27),
        selectionRow: RGBA(hex: 0xFF9900, alpha: 0.16),
        hoverRow: RGBA(hex: 0xFFFFFF, alpha: 0.05),
        ink: RGBA(hex: 0xECE9E4),
        inkSecondary: RGBA(hex: 0xABA5B0),
        inkMuted: RGBA(hex: 0x756F7C),
        gutterText: RGBA(hex: 0x5B5563),
        accent: RGBA(hex: 0xFF9900),
        accentSoft: RGBA(hex: 0xFF9900, alpha: 0.14),
        synKeyword: RGBA(hex: 0xE882B3),
        synType: RGBA(hex: 0x7AC7E8),
        synString: RGBA(hex: 0x8ED1A1),
        synNumber: RGBA(hex: 0xF5B567),
        synComment: RGBA(hex: 0x736C7B),
        synFunction: RGBA(hex: 0xB9A5F5),
        synProperty: RGBA(hex: 0x8DCAC4),
        synTag: RGBA(hex: 0xE882B3),
        synAttribute: RGBA(hex: 0xF5B567),
        synHeading: RGBA(hex: 0xF5B567),
        synPunctuation: RGBA(hex: 0x8A8392),
        diffAddedBg: RGBA(hex: 0x22C55E, alpha: 0.12),
        diffAddedWordBg: RGBA(hex: 0x22C55E, alpha: 0.30),
        diffAddedText: RGBA(hex: 0x6EE7A0),
        diffRemovedBg: RGBA(hex: 0xEF4444, alpha: 0.13),
        diffRemovedWordBg: RGBA(hex: 0xEF4444, alpha: 0.30),
        diffRemovedText: RGBA(hex: 0xFCA5A5),
        diffHunkBg: RGBA(hex: 0x1E1A22),
        diffHunkText: RGBA(hex: 0x9B93A3),
        gitModified: RGBA(hex: 0xFF9900),
        gitAdded: RGBA(hex: 0x4ADE80),
        gitDeleted: RGBA(hex: 0xF87171),
        gitUntracked: RGBA(hex: 0x60A5FA)
    )
}
