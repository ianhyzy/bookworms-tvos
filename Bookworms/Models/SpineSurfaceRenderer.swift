import CoreGraphics
import Foundation

extension SpineSurface {
    /// Whether this surface is a `"solidRuled"` spine that draws hairline rules and a center dot.
    var isSolidRuled: Bool { style == "solidRuled" }

    /// Parsed `authorInk` for tail author text and the tail format icon, or `nil` to reuse the
    /// spine's primary foreground ink.
    var authorInkColor: StyleColor? {
        authorInk.flatMap(StyleColor.init(strictHex:))
    }

    /// Parsed `headBoard` tint for the 3D top board overhang, or `nil` to reuse the spine's cloth.
    var headBoardColor: StyleColor? {
        headBoard.flatMap(StyleColor.init(strictHex:))
    }

    /// Picks the hairline rule and center separator dot tint for `"solidRuled"` spines: returns
    /// `accent` when its WCAG contrast against `cloth` is at least `2.2`, else `ink`.
    static func solidRuleColor(
        cloth: StyleColor, ink: StyleColor, accent: StyleColor?
    ) -> StyleColor {
        if let accent, accent.contrast(with: cloth) >= 2.2 { return accent }
        return ink
    }

    /// Picks the woven headband tint from `accent` and `cloth`: converts both to OKLab and, when
    /// their Euclidean distance is at least `0.08`, softly mutes `accent`'s chroma in OKLab using
    /// `limit = 0.15 - max(0, L - 0.72) * 0.28`; otherwise returns `cloth`.
    static func headbandColor(accent: StyleColor?, cloth: StyleColor) -> StyleColor {
        guard let accent else { return cloth }
        let accentLab = accent.oklab
        let clothLab = cloth.oklab
        let dL = accentLab.l - clothLab.l
        let da = accentLab.a - clothLab.a
        let db = accentLab.b - clothLab.b
        guard (dL * dL + da * da + db * db).squareRoot() >= 0.08 else { return cloth }
        let chroma = hypot(accentLab.a, accentLab.b)
        let limit = max(0, 0.15 - max(0, accentLab.l - 0.72) * 0.28)
        guard chroma > limit else { return accent }
        let scale = limit / chroma
        return StyleColor(
            oklab: StyleColor.OKLab(
                l: accentLab.l, a: accentLab.a * scale, b: accentLab.b * scale))
    }

    /// Measured positions for `"solidRuled"` hairline rules and the center separator dot on a
    /// spine lying flat with its head at `x = 0` and tail at `x = length`, `thickness` points
    /// across. Shared by shelf `SpineView` and Book Wall's `BookWallSpineTexture`.
    struct RuleLayout: Equatable, Sendable {
        static let ruleWidth: CGFloat = 1.5
        static let ruleHeightShare: CGFloat = 0.56
        static let ruleOpacity: Double = 0.55
        static let dotOpacity: Double = 0.75
        /// Minimum clear space between the tail hairline rule and the format icon's outer edge.
        static let formatIconClearance: CGFloat = 7

        /// Head hairline rule center X from the head edge, or `nil` on a stamped thick book.
        let headRuleX: CGFloat?
        /// Tail hairline rule center X from the head edge, or `nil` on a stamped thick book.
        let tailRuleX: CGFloat?
        /// Hairline rule span across the spine thickness.
        let ruleHeight: CGFloat
        /// Center separator dot center X from the head edge, or `nil` when the gap is tight.
        let dotCenterX: CGFloat?
        /// Center separator dot diameter.
        let dotDiameter: CGFloat

        /// `separatorDot` says whether the spine's design turns the dot on; the dot still needs
        /// a book that offers it (`SeparatorDot.isOffered(surface:pages:)`) and room.
        init(
            book: Book, length: CGFloat, thickness: CGFloat, lettering: SpineLettering,
            separatorDot: Bool
        ) {
            ruleHeight = thickness * Self.ruleHeightShare
            if SpineView.stamps(book) {
                headRuleX = nil
                tailRuleX = nil
            } else {
                let baseInset = max(10, length * 0.022)
                headRuleX = baseInset + Self.ruleWidth / 2
                let tailInset: CGFloat
                if book.format != nil {
                    let iconMargin = SpineTextMetrics.formatIconMargin(
                        for: book, length: length, thickness: thickness)
                    // Keep the tail hairline cleanly on the outer edge, clear of the format icon.
                    tailInset = min(
                        baseInset,
                        max(4, iconMargin - Self.formatIconClearance - Self.ruleWidth))
                } else {
                    tailInset = baseInset
                }
                tailRuleX = length - tailInset - Self.ruleWidth / 2
            }

            let diameter = max(3.5, thickness * 0.065)
            dotDiameter = diameter
            // Intentionally on only some spines: the dot is an occasional detail, on about one
            // longer book in five unless the reader chose (`SeparatorDot`).
            guard separatorDot, (book.pages ?? 0) >= SeparatorDot.minimumPages,
                lettering.titleTextWidth > 0, lettering.authorWidth > 0
            else {
                dotCenterX = nil
                return
            }
            let titleEnd = lettering.leadingInset + lettering.titleTextWidth
            let authorStart = lettering.length - lettering.inset - lettering.authorWidth
            let gap = authorStart - titleEnd
            let minimumGap = diameter + max(18, thickness * 0.4)
            dotCenterX = gap >= minimumGap ? (titleEnd + authorStart) / 2 : nil
        }
    }
}
