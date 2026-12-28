import Foundation

enum AppAppearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { switch self { case .system: return "跟随系统"; case .light: return "浅色"; case .dark: return "深色" } }
}

enum AccentTheme: String, Codable, CaseIterable, Identifiable {
    case graphite, blue, terracotta, olive, rose, custom
    var id: String { rawValue }
    var title: String {
        switch self { case .graphite: return "石墨"; case .blue: return "深蓝"; case .terracotta: return "陶土";
        case .olive: return "橄榄"; case .rose: return "莓红"; case .custom: return "自定义" }
    }
    var color: ThemeRGB {
        switch self { case .graphite: return .hex(0x343432); case .blue: return .hex(0x294A63)
        case .terracotta: return .hex(0x975439); case .olive: return .hex(0x596645)
        case .rose: return .hex(0x944E64); case .custom: return .hex(0x28465E) }
    }
}

struct ThemeRGB: Codable, Equatable {
    var red: Double; var green: Double; var blue: Double
    static func hex(_ value: Int) -> Self {
        .init(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
    static let splitScanLine = ThemeRGB.hex(0xEDA03A)
    static let splitUpperText = ThemeRGB.hex(0xF6F2EA)
    var normalized: Self {
        func clamp(_ v: Double) -> Double { v.isFinite ? min(1, max(0, v)) : 0 }
        return .init(red: clamp(red), green: clamp(green), blue: clamp(blue))
    }
    var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let rgb = normalized
        return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
    }
    func contrast(with other: Self) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }
    /// Contrast of `#F6F2EA` at 70% opacity composited over this background.
    var upperSecondaryContrast: Double {
        let ink = Self.hex(0xF6F2EA)
        let bg = normalized
        let blended = Self(
            red: ink.red * 0.7 + bg.red * 0.3,
            green: ink.green * 0.7 + bg.green * 0.3,
            blue: ink.blue * 0.7 + bg.blue * 0.3
        )
        return blended.contrast(with: bg)
    }
    /// Darkens bright theme colours until secondary upper text (`#F6F2EA` at 70%)
    /// reaches at least 4.5:1 contrast, preserving hue.
    var upperSurface: Self {
        var value = normalized
        for _ in 0..<80 where value.upperSecondaryContrast < 4.5 {
            value = Self(red: value.red * 0.92, green: value.green * 0.92, blue: value.blue * 0.92)
        }
        return value
    }
    func accessible(on background: Self) -> Self {
        var value = normalized
        let endpoint = background.luminance > 0.5 ? 0.0 : 1.0
        for _ in 0..<50 where value.contrast(with: background) < 4.8 {
            value = .init(red: value.red * 0.92 + endpoint * 0.08,
                          green: value.green * 0.92 + endpoint * 0.08,
                          blue: value.blue * 0.92 + endpoint * 0.08)
        }
        return value
    }
    var foreground: Self { contrast(with: .hex(0xffffff)) >= contrast(with: .hex(0)) ? .hex(0xffffff) : .hex(0) }
}

enum ReaderTextSize: String, Codable, CaseIterable, Identifiable {
    case small, regular, large
    var id: String { rawValue }
    var title: String { switch self { case .small: return "较小"; case .regular: return "标准"; case .large: return "较大" } }
    var points: Double { switch self { case .small: return 15; case .regular: return 17; case .large: return 20 } }
}

enum ReaderSpacing: String, Codable, CaseIterable, Identifiable {
    case compact, standard, relaxed
    var id: String { rawValue }
    var title: String { switch self { case .compact: return "紧凑"; case .standard: return "标准"; case .relaxed: return "宽松" } }
    var paragraph: Double { switch self { case .compact: return 8; case .standard: return 14; case .relaxed: return 24 } }
    var line: Double { switch self { case .compact: return 2; case .standard: return 5; case .relaxed: return 9 } }
    var htmlLineHeight: Double { switch self { case .compact: return 1.4; case .standard: return 1.55; case .relaxed: return 1.9 } }
}

enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case system, serif, rounded
    var id: String { rawValue }
    var title: String { switch self { case .system: return "系统字体"; case .serif: return "衬线字体"; case .rounded: return "圆角字体" } }
    /// The full-text window's font list (in the simulator the CJK faces of
    /// `WebFonts` come first; on a phone it is as in 2.3.1).
    var cssFamily: String {
        switch self {
        case .system: return WebFonts.cjk + "-apple-system,BlinkMacSystemFont,\"Hiragino Sans\",\"PingFang SC\",sans-serif"
        case .serif: return WebFonts.cjkSerif + "ui-serif,\"New York\",\"Hiragino Mincho ProN\",\"Songti SC\",serif"
        case .rounded: return WebFonts.cjk + "ui-rounded,\"SF Pro Rounded\",-apple-system,\"Hiragino Sans\",\"PingFang SC\",sans-serif"
        }
    }
}

/// Chinese, Japanese and Korean in the HTML the app writes (全文窗口, 原图直译),
/// in the simulator only. The iOS 26.3 simulator's WebKit draws these
/// characters as "?" boxes when a font list starts with -apple-system,
/// system-ui, ui-serif or ui-rounded (its own Safari does the same; a plain
/// `sans-serif`, "PingFang SC" or "Hiragino Sans" draws them, and the iOS 18.2
/// simulator draws them all). Tests measure that text, so there the lists start
/// with faces that cover only CJK characters, by `unicode-range`, taken with
/// `local()` from PingFang, Hiragino and Apple SD Gothic. On a phone nothing of
/// this is compiled in: the pages are written exactly as in 2.3.1.
enum WebFonts {
    #if targetEnvironment(simulator)
    static let isNeeded: Bool = {
        if #available(iOS 26.0, *) { return true }
        return false
    }()

    /// Han, kana, CJK punctuation and full-width forms. General punctuation
    /// (“ ” …) is left to the system font, as before.
    private static let han = "U+203B, U+2E80-2FDF, U+3000-30FF, U+3100-312F, U+3190-31FF, U+3200-33FF, U+3400-4DBF, U+4E00-9FFF, U+F900-FAFF, U+FE30-FE4F, U+FF00-FFEF, U+20000-2FA1F"
    private static let hangul = "U+1100-11FF, U+3130-318F, U+A960-A97F, U+AC00-D7AF, U+D7B0-D7FF"

    /// The sans-serif CJK families with a comma after them, to start a font list.
    static var cjk: String { isNeeded ? "\"Reader Hangul\",\"Reader Han\",\"Reader Han 2\"," : "" }
    /// The serif ones: Mincho or Songti where there is one, else the sans faces.
    static var cjkSerif: String { isNeeded ? "\"Reader Hangul\",\"Reader Han Serif\",\"Reader Han\",\"Reader Han 2\"," : "" }

    /// The `@font-face` rules, each on a line of its own after `<style>`.
    static func faces(japanese: Bool) -> String {
        guard isNeeded else { return "" }
        let pingFang = [300: ["PingFangSC-Light"], 400: ["PingFangSC-Regular"], 500: ["PingFangSC-Medium"],
                        600: ["PingFangSC-Semibold"], 700: ["PingFangSC-Semibold"]]
        let hiragino = [300: ["HiraginoSans-W3"], 400: ["HiraginoSans-W3"], 500: ["HiraginoSans-W5", "HiraginoSans-W6"],
                        600: ["HiraginoSans-W6"], 700: ["HiraginoSans-W7", "HiraginoSans-W6"]]
        let gothic = [300: ["AppleSDGothicNeo-Light"], 400: ["AppleSDGothicNeo-Regular"], 500: ["AppleSDGothicNeo-Medium"],
                      600: ["AppleSDGothicNeo-SemiBold"], 700: ["AppleSDGothicNeo-Bold"]]
        let mincho = [300: ["HiraginoMinchoProN-W3"], 400: ["HiraginoMinchoProN-W3"], 500: ["HiraginoMinchoProN-W3"],
                      600: ["HiraginoMinchoProN-W6"], 700: ["HiraginoMinchoProN-W6"]]
        let songti = [300: ["STSongti-SC-Light"], 400: ["STSongti-SC-Regular"], 500: ["STSongti-SC-Regular"],
                      600: ["STSongti-SC-Bold"], 700: ["STSongti-SC-Bold"]]
        func family(_ name: String, _ range: String, _ lists: [[Int: [String]]]) -> String {
            [300, 400, 500, 600, 700].map { weight in
                // Each weight lists its fonts in turn; a missing one is passed over.
                let sources = lists.flatMap { $0[weight] ?? [] }.map { "local(\"\($0)\")" }.joined(separator: ", ")
                return "@font-face { font-family:\"\(name)\"; font-weight:\(weight); src:\(sources); unicode-range:\(range); }"
            }.joined(separator: "\n")
        }
        // Two families, not one face listing both fonts: a face takes the
        // first font it finds and never asks the next for a missing glyph,
        // and Hiragino has no 语 or 对. A character the first family lacks
        // goes on to the second.
        return [
            family("Reader Han", han, [japanese ? hiragino : pingFang]),
            family("Reader Han 2", han, [japanese ? pingFang : hiragino]),
            family("Reader Han Serif", han, [japanese ? mincho : songti]),
            family("Reader Hangul", hangul, [gothic])
        ].map { "\n" + $0 }.joined()
    }
    #else
    static let isNeeded = false
    static let cjk = ""
    static let cjkSerif = ""
    static func faces(japanese: Bool) -> String { "" }
    #endif

    /// The pages' own font lists, as 2.3.1 wrote them, after the CJK families.
    static var system: String { cjk + "-apple-system, BlinkMacSystemFont, sans-serif" }
    static var systemShort: String { cjk + "-apple-system,sans-serif" }
}

struct ReaderPreferences: Codable, Equatable {
    var textSize: ReaderTextSize = .regular
    var spacing: ReaderSpacing = .standard
    /// Whether the source starts out shown above each translation (默认对照原文).
    /// The full-text page and the result card each have a 对照原文 button that
    /// shows or hides it for that result only. Off by default: they open with
    /// the translation alone.
    var showOriginal = false
    var showJapaneseFurigana = false
    var cardCompactScale: Bool?
    /// 3.0.0 (53): 95% still read large in the popup; 88% is 15 pt at the standard size.
    static let compactCardScale = 0.88
    var cardScale: Double { cardCompactScale == false ? 1 : Self.compactCardScale }

    // Each fallback starts from the chosen base, never the previous scaled size.
    func cardPoints(dynamic: Double, cap: Double? = nil) -> (translation: Double, original: Double) {
        let base = min(fontSize, cap ?? fontSize)
        let points = max(12, base * cardScale * dynamic)
        return (points, max(11, points * 0.82))
    }

    /// The reader's own choice of paragraph spacing, 1 as designed.
    var spacingScale: Double { min(1.8, max(0.5, paragraphSpacing / 14)) }
    var font: ReaderFont = .system
    var emphasized = false
    var customFontSize: Double?
    var customLineSpacing: Double?
    var customParagraphSpacing: Double?

    static let fontSizeRange = 12.0...30.0
    static let lineSpacingRange = 0.0...20.0
    static let paragraphSpacingRange = 0.0...36.0

    var fontSize: Double { Self.bounded(customFontSize, in: Self.fontSizeRange) ?? textSize.points }
    var lineSpacing: Double { Self.bounded(customLineSpacing, in: Self.lineSpacingRange) ?? spacing.line }
    var paragraphSpacing: Double { Self.bounded(customParagraphSpacing, in: Self.paragraphSpacingRange) ?? spacing.paragraph }
    // Keep existing presets unchanged; custom spacing is extra space between lines,
    // on top of the font's approximate natural line height.
    var htmlLineHeight: Double { customLineSpacing == nil ? spacing.htmlLineHeight : 1.3 + lineSpacing / fontSize }

    init(textSize: ReaderTextSize = .regular, spacing: ReaderSpacing = .standard, showOriginal: Bool = false,
         font: ReaderFont = .system, emphasized: Bool = false, customFontSize: Double? = nil,
         customLineSpacing: Double? = nil, customParagraphSpacing: Double? = nil, showJapaneseFurigana: Bool = false) {
        self.textSize = textSize; self.spacing = spacing; self.showOriginal = showOriginal
        self.font = font; self.emphasized = emphasized; self.customFontSize = customFontSize
        self.customLineSpacing = customLineSpacing; self.customParagraphSpacing = customParagraphSpacing
        self.showJapaneseFurigana = showJapaneseFurigana
        normalize()
    }

    mutating func normalize() {
        customFontSize = Self.bounded(customFontSize, in: Self.fontSizeRange)
        customLineSpacing = Self.bounded(customLineSpacing, in: Self.lineSpacingRange)
        customParagraphSpacing = Self.bounded(customParagraphSpacing, in: Self.paragraphSpacingRange)
    }

    private static func bounded(_ value: Double?, in range: ClosedRange<Double>) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    private enum CodingKeys: String, CodingKey {
        // 1.5.2: a new key. Until 1.5.1 the setting (逐行对照原文) was the only way
        // to see the source; now there is a button, so pages open with the
        // translation alone and an older choice does not carry over.
        case showOriginal = "showOriginalByDefault"
        case cardCompactScale
        case textSize, spacing, font, emphasized, customFontSize, customLineSpacing, customParagraphSpacing, showJapaneseFurigana
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        textSize = (try values.decodeIfPresent(String.self, forKey: .textSize)).flatMap(ReaderTextSize.init(rawValue:)) ?? .regular
        spacing = (try values.decodeIfPresent(String.self, forKey: .spacing)).flatMap(ReaderSpacing.init(rawValue:)) ?? .standard
        showOriginal = try values.decodeIfPresent(Bool.self, forKey: .showOriginal) ?? false
        cardCompactScale = try values.decodeIfPresent(Bool.self, forKey: .cardCompactScale)
        showJapaneseFurigana = try values.decodeIfPresent(Bool.self, forKey: .showJapaneseFurigana) ?? false
        font = (try values.decodeIfPresent(String.self, forKey: .font)).flatMap(ReaderFont.init(rawValue:)) ?? .system
        emphasized = try values.decodeIfPresent(Bool.self, forKey: .emphasized) ?? false
        customFontSize = try values.decodeIfPresent(Double.self, forKey: .customFontSize)
        customLineSpacing = try values.decodeIfPresent(Double.self, forKey: .customLineSpacing)
        customParagraphSpacing = try values.decodeIfPresent(Double.self, forKey: .customParagraphSpacing)
        normalize()
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Shared by the app and the text selection extensions. Reading sizes remain user controlled.
enum ReaderDesign {
    static let title = Font.headline
    static let action = Font.subheadline.weight(.semibold)
    static let message = Font.subheadline
    static let caption = Font.footnote
    static let gap: CGFloat = 6
    static let controlSpacing: CGFloat = 12
    static let contentSpacing: CGFloat = 14
    static let inset: CGFloat = 18
    static let radius: CGFloat = 18
    static let hit: CGFloat = 44
}
#endif
