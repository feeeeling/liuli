import AppKit
import SwiftUI

enum LiuliTheme {
    static let minPanelWidth: CGFloat = 320
    static let compactPanelWidth: CGFloat = 348
    static let panelWidth: CGFloat = 440
    static let widePanelWidth: CGFloat = 540
    static let panelPadding: CGFloat = 16
    static let followUpPanelMaxHeight: CGFloat = 560

    static func followUpMaxHeight(for screenHeight: CGFloat) -> CGFloat {
        min(screenHeight - 24, min(620, max(500, floor(screenHeight * 0.62))))
    }

    static func smartPanelWidth(
        sourceText: String,
        resultText: String = "",
        mode: TaskMode = .translate,
        followUpOpen: Bool = false,
        isEditingSource: Bool = false,
        hasImage: Bool = false
    ) -> CGFloat {
        if followUpOpen || mode == .latex {
            return widePanelWidth
        }
        let src = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let res = resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        let srcLines = src.isEmpty ? 0 : src.components(separatedBy: .newlines).count
        let resLines = res.isEmpty ? 0 : res.components(separatedBy: .newlines).count
        if src.count > 160 || srcLines >= 4 || res.count > 260 || resLines >= 6 {
            return widePanelWidth
        }
        if !isEditingSource,
           !hasImage,
           mode == .translate,
           !src.isEmpty,
           srcLines <= 1,
           src.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        {
            let hasCJK = src.unicodeScalars.contains { scalar in
                (0x3040 ... 0x9FFF).contains(scalar.value)
                    || (0xAC00 ... 0xD7AF).contains(scalar.value)
                    || (0xF900 ... 0xFAFF).contains(scalar.value)
            }
            let maxCompactChars = hasCJK ? 8 : 20
            if src.count <= maxCompactChars, res.count <= 120, resLines <= 3 {
                return compactPanelWidth
            }
        }
        return panelWidth
    }
    static let sectionSpacing: CGFloat = 12
    static let chipRadius: CGFloat = 9
    static let cardRadius: CGFloat = 12
    static let panelRadius: CGFloat = 22
    static let hoverDuration: Double = 0.12
    static let appearSpring = Animation.spring(duration: 0.28, bounce: 0.12)
    static let snappy = Animation.snappy(duration: 0.24)

    static let titleFont = Font.system(size: 13, weight: .semibold)
    static let bodyFont = Font.system(size: 13)
    static let resultFont = Font.system(size: 15)
    static let captionFont = Font.system(size: 11)
    static let shortcutFont = Font.system(size: 11, weight: .medium).monospaced()

    static func bodyFont(scale: PanelFontScale) -> Font {
        Font.system(size: 13 + scale.delta)
    }

    static func resultFont(scale: PanelFontScale) -> Font {
        Font.system(size: 15 + scale.delta)
    }

    static func captionFont(scale: PanelFontScale) -> Font {
        Font.system(size: max(10, 11 + scale.delta * 0.5))
    }

    static func nsBodyFont(scale: PanelFontScale) -> NSFont {
        NSFont.systemFont(ofSize: 13 + scale.delta)
    }

    static func nsResultFont(scale: PanelFontScale) -> NSFont {
        NSFont.systemFont(ofSize: 15 + scale.delta)
    }
}
