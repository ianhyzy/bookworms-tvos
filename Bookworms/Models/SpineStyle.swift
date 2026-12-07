import CoreText
import Foundation
import SwiftUI

struct StyleColor: Codable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var color: Color { Color(red: red, green: green, blue: blue) }
    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
    func contrast(with other: StyleColor) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }
    static let paper = StyleColor(red: 0.98, green: 0.94, blue: 0.83)
    static func seed(_ id: Int) -> UInt64 { UInt64(bitPattern: Int64(id)) &* 2_654_435_761 }
}

/// The owner's standing type rules: no spine ever uses Impact, which tvOS ships as a web font,
/// or an italic, oblique, or slanted face.
enum SpineFontPolicy {
    /// The PostScript name that replaces Impact.
    ///
    /// Bebas Neue is a heavy condensed sans in Impact's role. tvOS ships it as a system font, and
    /// Google Fonts serves it, so every Bookworms app uses the same replacement.
    static let impactReplacement = "BebasNeue"

    /// Upright stand-ins, keyed by lowercased family without spaces, for Google Fonts families
    /// that slant by design without declaring it: the allowed display family nearest in weight
    /// and role, or, for a script or hand-drawn family, Patrick Hand, an upright hand-drawn
    /// face, as the iPhone companion maps them. Kalam, Caveat, Permanent Marker, and Shadows
    /// Into Light declare no slant, but their letters lean, so they show as Patrick Hand too.
    static let slantedReplacements = [
        "bangers": "Bungee-Regular", "shrikhand": "ChangaOne",
        "dancingscript": "PatrickHand-Regular", "pacifico": "PatrickHand-Regular",
        "satisfy": "PatrickHand-Regular", "greatvibes": "PatrickHand-Regular",
        "lobster": "PatrickHand-Regular", "courgette": "PatrickHand-Regular",
        "homemadeapple": "PatrickHand-Regular", "rocksalt": "PatrickHand-Regular",
        "kalam": "PatrickHand-Regular", "caveat": "PatrickHand-Regular",
        "permanentmarker": "PatrickHand-Regular", "shadowsintolight": "PatrickHand-Regular",
    ]

    /// The Google Fonts family of each upright stand-in in `slantedReplacements`, by the
    /// PostScript name of its Regular face. Book Wall downloads and draws the family at the
    /// design's weight (`standInFamily(for:)`) and falls back to the Regular face.
    static let standInFamilies = [
        "Bungee-Regular": "Bungee", "ChangaOne": "Changa One",
        "PatrickHand-Regular": "Patrick Hand",
    ]

    /// Returns the Google Fonts family of the upright stand-in for `name`, a family or
    /// PostScript name that slants by design, such as Patrick Hand for "Dancing Script" or
    /// "DancingScript-Bold". Returns `nil` for an allowed name and for a blocked name without a
    /// downloadable stand-in, such as Impact, whose replacement ships with tvOS.
    static func standInFamily(for name: String) -> String? {
        allows(name) ? nil : uprightName(name).flatMap { standInFamilies[$0] }
    }

    /// The Book Wall's general-fiction face, for a blocked name with no closer upright face.
    static let uprightFallback = "AvenirNext-DemiBold"

    /// Returns whether a family or PostScript name, in any case and with or without spaces, is
    /// allowed.
    ///
    /// Blocks Impact, italic, oblique, and slanted names, a PostScript style that ends in "It"
    /// (such as "Lora-BoldIt"), and the families in `slantedReplacements`, which slant without
    /// declaring it.
    static func allows(_ name: String) -> Bool {
        let lowered = name.lowercased().filter { !$0.isWhitespace }
        let blocked = ["impact", "italic", "oblique", "slanted"] + slantedReplacements.keys
        let postScriptStyle = name.split(separator: "-").dropFirst().last
        return !blocked.contains { lowered.contains($0) }
            && postScriptStyle?.hasSuffix("It") != true
    }

    /// Returns `name`, or the allowed upright PostScript name a saved style shows instead.
    ///
    /// | Saved name | Shown as |
    /// | --- | --- |
    /// | Impact, in any spelling | `BebasNeue` |
    /// | `Bangers-Regular` | `Bungee-Regular` |
    /// | `Shrikhand-Regular` | `ChangaOne` |
    /// | A slanted script, such as `DancingScript-Bold` | An upright hand-drawn face |
    /// | An italic face, such as `Lora-BoldItalic` or `Lora-It` | `Lora-Bold`, `Lora-Regular` |
    /// | Anything else blocked | `AvenirNext-DemiBold` |
    ///
    /// An upright name that is not installed falls back to the system font, which is upright.
    /// Saved styles always name a face, so they need the last row; companion designs use
    /// `uprightName(_:)`.
    static func allowedFontName(_ name: String) -> String {
        uprightName(name) ?? uprightFallback
    }

    /// `allowedFontName(_:)` without its last row: `nil` for a blocked name with no upright
    /// replacement, so a companion design draws in its system typeface, as the iPhone companion
    /// draws a blocked family without a stand-in (`SpineFamily.uprightReplacement(for:)`).
    static func uprightName(_ name: String) -> String? {
        guard !allows(name) else { return name }
        if name.lowercased().contains("impact") { return impactReplacement }
        let slantWords = ["Italic", "Oblique", "Slanted"]
        let parts = name.split(separator: "-", maxSplits: 1)
        let family = (parts.first ?? "").split(whereSeparator: \.isWhitespace)
            .filter { word in !slantWords.contains { $0.lowercased() == word.lowercased() } }
            .joined()
        if let mapped = slantedReplacements[family.lowercased()] { return mapped }
        var style = parts.count > 1 ? String(parts[1]) : ""
        for word in slantWords {
            style = style.replacingOccurrences(of: word, with: "", options: .caseInsensitive)
        }
        if style.hasSuffix("It") { style.removeLast(2) }
        let upright = family + "-" + (style.isEmpty ? "Regular" : style)
        return !family.isEmpty && allows(upright) ? upright : nil
    }

    /// Returns whether a loaded face is upright: it has neither the italic trait nor a slant.
    static func isUpright(_ font: CTFont) -> Bool {
        let traits = CTFontCopyTraits(font) as? [CFString: Any]
        let slant = (traits?[kCTFontSlantTrait] as? NSNumber)?.doubleValue ?? 0
        return !CTFontGetSymbolicTraits(font).contains(.traitItalic) && abs(slant) < 0.01
    }
}

struct SpineStyle: Codable, Hashable, Sendable {
    var background: StyleColor
    var foreground: StyleColor
    /// A PostScript name. A saved style that names a blocked face, such as Impact or an italic,
    /// decodes as `SpineFontPolicy.allowedFontName(_:)`.
    var fontName: String
    var uppercase: Bool
    var recognizedTitle: Bool
    var provenance: String
    /// Optional companion accent color, used by `"solidRuled"` hairlines and separator dots.
    var accent: StyleColor? = nil
    /// Optional precomputed edge or ruled surface from a companion design or series look.
    var surface: SpineSurface? = nil

    /// Ink color for the tail author name and tail format icon.
    var authorColor: StyleColor { surface?.authorInkColor ?? foreground }

    /// Hairline rule and center separator dot tint for `"solidRuled"` spines, or `nil` otherwise.
    var solidRuleColor: StyleColor? {
        guard surface?.isSolidRuled == true else { return nil }
        return SpineSurface.solidRuleColor(cloth: background, ink: foreground, accent: accent)
    }

    static func fallback(for book: Book) -> SpineStyle {
        let palettes = [
            StyleColor(red: 0.18, green: 0.29, blue: 0.28),
            StyleColor(red: 0.38, green: 0.20, blue: 0.16),
            StyleColor(red: 0.23, green: 0.28, blue: 0.39),
            StyleColor(red: 0.46, green: 0.36, blue: 0.22),
            StyleColor(red: 0.30, green: 0.22, blue: 0.34),
        ]
        let seed = StyleColor.seed(book.seriesID ?? book.id)
        return SpineStyle(
            background: palettes[Int(seed % UInt64(palettes.count))], foreground: .paper,
            fontName: seed.isMultiple(of: 2) ? "Georgia-Bold" : "AvenirNextCondensed-DemiBold",
            uppercase: false, recognizedTitle: false, provenance: "Local fallback")
    }
}

extension SpineStyle {
    /// Builds a shelf style from a companion `SpineDesignV1` (including one produced by
    /// `SeriesLookV1.design(for:)`), preserving its accent and optional `SpineSurface`.
    init?(design: SpineDesignV1) {
        guard let background = try? StyleColor(hex: design.backgroundHex),
            let foreground = try? StyleColor(hex: design.foregroundHex)
        else { return nil }
        let fontName =
            design.fontPostScriptName.map(SpineFontPolicy.allowedFontName)
            ?? SpineFontPolicy.uprightFallback
        self.init(
            background: background, foreground: foreground, fontName: fontName,
            uppercase: design.uppercase, recognizedTitle: true,
            provenance: design.provenance ?? design.generatorVersion,
            accent: try? StyleColor(hex: design.accentHex), surface: design.surface)
    }

    /// Decodes a saved, cached, or iCloud style, replacing a blocked font before any view
    /// renders it.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        background = try container.decode(StyleColor.self, forKey: .background)
        foreground = try container.decode(StyleColor.self, forKey: .foreground)
        fontName = SpineFontPolicy.allowedFontName(
            try container.decode(String.self, forKey: .fontName))
        uppercase = try container.decode(Bool.self, forKey: .uppercase)
        recognizedTitle = try container.decode(Bool.self, forKey: .recognizedTitle)
        provenance = try container.decode(String.self, forKey: .provenance)
        accent = try container.decodeIfPresent(StyleColor.self, forKey: .accent)
        surface = try container.decodeIfPresent(SpineSurface.self, forKey: .surface)
    }
}

extension StyleColor {
    /// Parses a strict uppercase `#RRGGBB` string into RGB bytes, as companion records store
    /// colors.
    static func strictRGB(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
        guard hex.count == 7, hex.first == "#",
            hex.dropFirst().allSatisfy({ ("0"..."9").contains($0) || ("A"..."F").contains($0) }),
            let number = UInt32(hex.dropFirst(), radix: 16)
        else { return nil }
        return (
            r: UInt8((number >> 16) & 255), g: UInt8((number >> 8) & 255), b: UInt8(number & 255)
        )
    }

    /// Creates a color from a strict uppercase `#RRGGBB` string, returning `nil` otherwise.
    init?(strictHex: String) {
        guard let rgb = Self.strictRGB(strictHex) else { return nil }
        self.init(
            red: Double(rgb.r) / 255, green: Double(rgb.g) / 255, blue: Double(rgb.b) / 255)
    }

    init(hex: String) throws {
        let value = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard value.count == 6, let number = UInt32(value, radix: 16) else {
            throw AIError.invalidResponse
        }
        self.init(
            red: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255,
            blue: Double(number & 255) / 255)
    }

    /// The color as `#RRGGBB` in uppercase, as companion designs store colors.
    var hex: String {
        func byte(_ channel: Double) -> Int { Int((min(1, max(0, channel)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    func readable(on background: StyleColor) -> StyleColor {
        if contrast(with: background) >= SpineSurface.minimumContrast { return self }
        let white = StyleColor(red: 1, green: 1, blue: 1)
        let black = StyleColor(red: 0, green: 0, blue: 0)
        let target =
            background.contrast(with: white) >= background.contrast(with: black) ? white : black
        for step in 1...10 {
            let blend = Double(step) / 10
            let candidate = StyleColor(
                red: red * (1 - blend) + target.red * blend,
                green: green * (1 - blend) + target.green * blend,
                blue: blue * (1 - blend) + target.blue * blend)
            if candidate.contrast(with: background) >= SpineSurface.minimumContrast {
                return candidate
            }
        }
        return target
    }
}
