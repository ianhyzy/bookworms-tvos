import CoreGraphics
import Foundation

extension SpineSurface {
    /// Whether this surface is a `"solidRuled"` spine that draws hairline rules and a center dot.
    var isSolidRuled: Bool { style == "solidRuled" }

    /// Whether this surface already extends cover edge colors across the spine, replacing the
    /// front-joint cover fold.
    var suppressesCoverFold: Bool { style == "extendedEdge" || style == "bandedEdge" }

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

        init(book: Book, length: CGFloat, thickness: CGFloat, lettering: SpineLettering) {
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
            guard lettering.titleTextWidth > 0, lettering.authorWidth > 0 else {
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

/// Renders a precomputed `SpineSurface` cell grid into native-grid `CGImage` slices (for GPU
/// upscaling in SwiftUI) or a full horizontal spine `CGImage` (width along the spine from head at
/// left to tail at right, height across the thickness from cover hinge edge at top to back edge at
/// bottom). Runs purely from the stored grid with zero cover-image processing.
enum SpineSurfaceRenderer {
    /// One contiguous slice of a `SpineSurface` grid and its normalized `[start, end]` span along
    /// the spine from head (`0`) to tail (`1`). For `"extendedEdge"` there is a single slice over
    /// `0...1`; for `"bandedEdge"` with `seams`, each seam-bounded band is its own tiny `CGImage`
    /// so upscaling never bleeds color across seams.
    struct Slice: Sendable {
        let image: CGImage
        let start: Double
        let end: Double
    }

    private struct RGB {
        let r: UInt8
        let g: UInt8
        let b: UInt8
    }

    /// Builds tiny native-grid `CGImage` slices for `surface` (such as one `34×3` image for
    /// `"extendedEdge"`, or one per seam-bounded band for `"bandedEdge"`), or returns `nil` when
    /// `surface` has no valid grid (such as `"solidRuled"`).
    static func makeSlices(surface: SpineSurface) -> [Slice]? {
        guard let grid = surface.grid, let columns = surface.columns,
            (1...256).contains(grid.count), columns >= 1, grid.count.isMultiple(of: columns)
        else { return nil }
        let rows = grid.count / columns
        var cells: [RGB] = []
        cells.reserveCapacity(grid.count)
        for hex in grid {
            guard let rgb = StyleColor.strictRGB(hex) else { return nil }
            cells.append(RGB(r: rgb.r, g: rgb.g, b: rgb.b))
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        if surface.style == "bandedEdge", let seams = surface.seams, !seams.isEmpty {
            let stops = [0.0] + seams + [1.0]
            let lastBand = stops.count - 2
            var slices: [Slice] = []
            slices.reserveCapacity(lastBand + 1)
            for band in 0...lastBand {
                let start = stops[band]
                let end = stops[band + 1]
                guard end > start else { continue }
                var bandColumns = (0..<columns)
                    .filter { col in
                        let mid = (Double(col) + 0.5) / Double(columns)
                        let afterStart = band == 0 ? mid >= 0 : mid >= start
                        let beforeEnd = band == lastBand ? mid <= 1 : mid < end
                        return afterStart && beforeEnd
                    }
                if bandColumns.isEmpty {
                    let center = (start + end) / 2
                    let nearest = min(
                        columns - 1, max(0, Int((center * Double(columns)).rounded(.down))))
                    bandColumns = [nearest]
                }
                guard
                    let bandImage = makeGridImage(
                        cells: cells, columns: columns, rows: rows, columnIndices: bandColumns,
                        space: space)
                else { return nil }
                slices.append(Slice(image: bandImage, start: start, end: end))
            }
            return slices.isEmpty ? nil : slices
        }

        guard
            let fullImage = makeGridImage(
                cells: cells, columns: columns, rows: rows, columnIndices: Array(0..<columns),
                space: space)
        else { return nil }
        return [Slice(image: fullImage, start: 0, end: 1)]
    }

    /// Renders `surface.grid` at `width` by `height` pixels (for off-main-thread Book Wall spine
    /// texture baking), or returns `nil` when `surface` has no valid grid (such as `"solidRuled"`).
    ///
    /// For `"bandedEdge"` with `seams`, each band's slice draws independently into its exact
    /// seam-bounded rect so band boundaries stay sharp with zero color bleed across seams.
    static func makeImage(surface: SpineSurface, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let slices = makeSlices(surface: surface),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        let lastIndex = slices.count - 1
        for (index, slice) in slices.enumerated() {
            let x0 = index == 0 ? 0 : Int((slice.start * Double(width)).rounded())
            let x1 = index == lastIndex ? width : Int((slice.end * Double(width)).rounded())
            let bandWidth = x1 - x0
            guard bandWidth > 0 else { continue }
            let rect = CGRect(x: x0, y: 0, width: bandWidth, height: height)
            if slices.count > 1 {
                context.saveGState()
                context.clip(to: rect)
                context.draw(slice.image, in: rect)
                context.restoreGState()
            } else {
                context.draw(slice.image, in: rect)
            }
        }
        return context.makeImage()
    }

    private static func makeGridImage(
        cells: [RGB], columns: Int, rows: Int, columnIndices: [Int], space: CGColorSpace
    ) -> CGImage? {
        let bandColumns = columnIndices.count
        guard bandColumns > 0, rows > 0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: bandColumns * rows * 4)
        for row in 0..<rows {
            for (dstCol, srcCol) in columnIndices.enumerated() {
                let rgb = cells[row * columns + srcCol]
                let offset = (row * bandColumns + dstCol) * 4
                bytes[offset] = rgb.r
                bytes[offset + 1] = rgb.g
                bytes[offset + 2] = rgb.b
                bytes[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: bandColumns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bandColumns * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
