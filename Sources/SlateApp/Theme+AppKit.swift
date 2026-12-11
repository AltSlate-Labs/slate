import AppKit
import SlateCore
import SwiftUI

extension RGBA {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    var color: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

extension SlatePalette {
    func nsColor(for tokenKind: TokenKind) -> NSColor {
        switch tokenKind {
        case .plain: return ink.nsColor
        case .keyword: return synKeyword.nsColor
        case .type: return synType.nsColor
        case .string: return synString.nsColor
        case .number: return synNumber.nsColor
        case .comment: return synComment.nsColor
        case .function: return synFunction.nsColor
        case .property: return synProperty.nsColor
        case .tag: return synTag.nsColor
        case .attribute: return synAttribute.nsColor
        case .heading: return synHeading.nsColor
        case .punctuation: return synPunctuation.nsColor
        case .diffAdded: return diffAddedText.nsColor
        case .diffRemoved: return diffRemovedText.nsColor
        case .diffHunk: return diffHunkText.nsColor
        }
    }

    func nsColor(for gitStatus: GitChangeStatus) -> NSColor {
        switch gitStatus {
        case .modified, .renamed, .copied: return gitModified.nsColor
        case .added: return gitAdded.nsColor
        case .deleted: return gitDeleted.nsColor
        case .untracked: return gitUntracked.nsColor
        }
    }

    func color(for gitStatus: GitChangeStatus) -> Color {
        switch gitStatus {
        case .modified, .renamed, .copied: return gitModified.color
        case .added: return gitAdded.color
        case .deleted: return gitDeleted.color
        case .untracked: return gitUntracked.color
        }
    }
}
