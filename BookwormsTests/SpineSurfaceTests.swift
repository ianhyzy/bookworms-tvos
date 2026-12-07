import SwiftUI
import UIKit
import XCTest

@testable import Bookworms

final class SpineSurfaceTests: XCTestCase {
    private func sampleBook(
        id: Int = 101, title: String = "Dune", author: String = "Frank Herbert",
        pages: Int? = 320, format: String? = "Ebook"
    ) -> Book {
        Book(id: id, title: title, author: author, pages: pages, format: format)
    }

    private func sampleDesign(
        for book: Book, backgroundHex: String = "#1B2A41", foregroundHex: String = "#F6F4EE",
        accentHex: String = "#D4AF37", surface: SpineSurface? = nil
    ) -> SpineDesignV1 {
        SpineDesignV1(
            version: 1, accountID: "42", bookID: book.id,
            workItemHash: SpineCloudIdentity.workItemHash(accountID: "42", book: book),
            coverHash: String(repeating: "a", count: 64), generatorVersion: "ios-pcc-v2",
            generatedAt: Date(timeIntervalSince1970: 1_780_000_000),
            backgroundHex: backgroundHex, foregroundHex: foregroundHex, accentHex: accentHex,
            typeface: "serif", weight: 700, uppercase: false, fontFamily: "Georgia",
            fontPostScriptName: "Georgia-Bold", instanceWeight: 700, provenance: nil,
            surface: surface)
    }

    private func slot(
        for book: Book, typography: BookWallLocalSpine.Typography, length: Float = 4.4,
        thickness: Float = 0.85, pointsPerUnit: Float = 90
    ) -> BookWallLayout.Slot {
        let lettering = BookWallLayout.lettering(
            for: book, typography: typography, length: length, thickness: thickness,
            pointsPerUnit: pointsPerUnit)
        return BookWallLayout.Slot(
            book: book, column: 0, row: 0, x: 0, laneWidth: 5, restingY: 0,
            bookHeight: length, spineThickness: thickness, coverWidth: 2.8,
            lettering: lettering, pointsPerUnit: pointsPerUnit)
    }

    private struct RGBA {
        let r: Int
        let g: Int
        let b: Int
        let a: Int
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> RGBA {
        let width = image.width
        let height = image.height
        XCTAssertTrue((0..<width).contains(x), "x=\(x) outside 0..<\(width)")
        XCTAssertTrue((0..<height).contains(y), "y=\(y) outside 0..<\(height)")
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drew)
        let offset = (y * width + x) * 4
        return RGBA(
            r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]),
            a: Int(bytes[offset + 3]))
    }

    private func inkBounds(_ image: CGImage, in rect: CGRect) throws -> CGRect {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let drew = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drew)
        let x0 = max(0, Int(rect.minX.rounded(.down)))
        let x1 = min(width, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down)))
        let y1 = min(height, Int(rect.maxY.rounded(.up)))
        var bounds = CGRect.null
        for y in y0..<y1 {
            for x in x0..<x1 where bytes[(y * width + x) * 4 + 3] > 20 {
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return bounds
    }

    // MARK: - Threading from SpineDesignV1 & SeriesLookV1

    @MainActor
    func testSurfaceThreadsFromDesignAndSeriesLookIntoStylesAndPreparation() throws {
        let book = sampleBook(id: 7)
        let surface = SpineSurface(
            style: "bandedEdge", grid: ["#AA1122", "#AA1122", "#1122AA", "#1122AA"], columns: 4,
            seams: [0.5], authorInk: "#FFEEAA", titleLead: 0.22, headBoard: "#334455")
        let design = sampleDesign(for: book, surface: surface)

        // SpineStyle(design:) preserves accent and surface and survives Codable round-trip.
        let shelfStyle = try XCTUnwrap(SpineStyle(design: design))
        XCTAssertEqual(shelfStyle.surface, surface)
        XCTAssertEqual(shelfStyle.accent?.hex, "#D4AF37")
        XCTAssertEqual(shelfStyle.authorColor.hex, "#FFEEAA")
        let roundTripped = try JSONDecoder()
            .decode(
                SpineStyle.self, from: JSONEncoder().encode(shelfStyle))
        XCTAssertEqual(roundTripped, shelfStyle)

        // Older persisted SpineStyle JSON without accent or surface decodes cleanly.
        let legacyJSON = Data(
            """
            {"background":{"red":0.1,"green":0.2,"blue":0.3},
            "foreground":{"red":0.95,"green":0.95,"blue":0.95},"fontName":"Georgia-Bold",
            "uppercase":false,"recognizedTitle":true,"provenance":"Legacy"}
            """
            .utf8)
        let legacy = try JSONDecoder().decode(SpineStyle.self, from: legacyJSON)
        XCTAssertNil(legacy.accent)
        XCTAssertNil(legacy.surface)
        XCTAssertEqual(legacy.authorColor, legacy.foreground)
        XCTAssertNil(legacy.solidRuleColor)

        // SeriesLookV1 carries surface into its design(for:) and into BookWallLocalSpine &
        // BookWallPreparation.drawnDesigns (including system typeface fallback).
        let lookKey = SeriesLookKey(seriesID: 12, group: "|frankherbert")
        let look = SeriesLookV1(key: lookKey, design: design, createdAt: design.generatedAt)
        XCTAssertEqual(look.surface, surface)
        let lookDesign = look.design(for: book)
        XCTAssertEqual(lookDesign.surface, surface)
        XCTAssertEqual(lookDesign.inSystemTypeface.surface, surface)

        let wallStyle = BookWallLocalSpine.style(for: book, cover: nil, design: lookDesign)
        XCTAssertEqual(wallStyle.surface, surface)
        XCTAssertEqual(wallStyle.typography.titleLead, 0.22)
        XCTAssertEqual(wallStyle.authorColor.hex, "#FFEEAA")

        let drawn = BookWallPreparation.drawnDesigns(
            of: [book], designs: [:], looks: [book.id: lookDesign])
        XCTAssertEqual(drawn[book.id]?.surface, surface)
    }

    // MARK: - Draw-time color formulas

    func testSolidRuleColorRespectsContrastThresholdAndFallback() throws {
        let darkNavy = try StyleColor(hex: "#1B2A41")
        let creamInk = try StyleColor(hex: "#F6F4EE")
        let brightGold = try StyleColor(hex: "#D4AF37")  // contrast ~7.4 against #1B2A41
        let dimBlue = try StyleColor(hex: "#253855")  // contrast ~1.2 against #1B2A41

        XCTAssertEqual(
            SpineSurface.solidRuleColor(cloth: darkNavy, ink: creamInk, accent: brightGold),
            brightGold)
        XCTAssertEqual(
            SpineSurface.solidRuleColor(cloth: darkNavy, ink: creamInk, accent: dimBlue),
            creamInk)
        XCTAssertEqual(
            SpineSurface.solidRuleColor(cloth: darkNavy, ink: creamInk, accent: nil),
            creamInk)

        // Borderline 2.2 contrast threshold: #4E607A vs #1B2A41 is ~2.38 (>= 2.2),
        // #45566E vs #1B2A41 is ~2.02 (< 2.2).
        let above = try StyleColor(hex: "#4E607A")
        let below = try StyleColor(hex: "#45566E")
        XCTAssertGreaterThanOrEqual(above.contrast(with: darkNavy), 2.2)
        XCTAssertLessThan(below.contrast(with: darkNavy), 2.2)
        XCTAssertEqual(
            SpineSurface.solidRuleColor(cloth: darkNavy, ink: creamInk, accent: above), above)
        XCTAssertEqual(
            SpineSurface.solidRuleColor(cloth: darkNavy, ink: creamInk, accent: below), creamInk)
    }

    func testHeadbandColorMatchesOKLabDistanceAndSoftMutingFormula() throws {
        let darkNavy = try StyleColor(hex: "#1B2A41")
        let nearCloth = try StyleColor(hex: "#1E2D45")  // OKLab dist << 0.08
        let vividRed = try StyleColor(hex: "#FF0000")  // high chroma (~0.258), L ~ 0.628
        let brightYellow = try StyleColor(hex: "#FFFF00")  // L ~ 0.968 (> 0.72), chroma ~ 0.211
        let mutedSage = try StyleColor(hex: "#7A947E")  // low chroma (< 0.15), dist >= 0.08

        // Nil or close accent returns cloth.
        XCTAssertEqual(SpineSurface.headbandColor(accent: nil, cloth: darkNavy), darkNavy)
        XCTAssertEqual(SpineSurface.headbandColor(accent: nearCloth, cloth: darkNavy), darkNavy)

        // Vivid red has chroma muted down to limit = 0.15 (since L <= 0.72).
        let mutedRed = SpineSurface.headbandColor(accent: vividRed, cloth: darkNavy)
        let redLab = SpineSurface.toOKLab(mutedRed)
        let origRedLab = SpineSurface.toOKLab(vividRed)
        XCTAssertEqual(redLab.lightness, origRedLab.lightness, accuracy: 0.01)
        XCTAssertLessThanOrEqual(hypot(redLab.a, redLab.b), 0.152)
        XCTAssertGreaterThan(hypot(redLab.a, redLab.b), 0.145)

        // Bright yellow (L > 0.72) uses tighter limit = 0.15 - (L - 0.72) * 0.28 (~0.081).
        let mutedYellow = SpineSurface.headbandColor(accent: brightYellow, cloth: darkNavy)
        let yellowLab = SpineSurface.toOKLab(mutedYellow)
        let origYellowLab = SpineSurface.toOKLab(brightYellow)
        let expectedLimit = 0.15 - (origYellowLab.lightness - 0.72) * 0.28
        XCTAssertLessThanOrEqual(hypot(yellowLab.a, yellowLab.b), expectedLimit + 0.005)
        XCTAssertGreaterThan(hypot(yellowLab.a, yellowLab.b), expectedLimit - 0.01)

        // Already-muted accent passes through unchanged.
        let keptSage = SpineSurface.headbandColor(accent: mutedSage, cloth: darkNavy)
        XCTAssertEqual(keptSage.hex, mutedSage.hex)

        // BookMetalPage.hardwareColors applies headbandColor on older records (surface == nil)
        // and tints headBoard when present.
        let book = sampleBook()
        let oldDesign = sampleDesign(
            for: book, backgroundHex: "#1B2A41", accentHex: "#FF0000", surface: nil)
        let oldStyle = BookWallLocalSpine.style(for: book, cover: nil, design: oldDesign)
        let oldHardware = BookMetalPage.hardwareColors(for: oldStyle)
        XCTAssertEqual(oldHardware.headband.hex, mutedRed.hex)
        XCTAssertEqual(oldHardware.headBoard.hex, "#1B2A41")

        let headBoardSurface = SpineSurface(
            style: "extendedEdge", grid: ["#203040", "#203040"], columns: 2,
            headBoard: "#3A5A78")
        let newDesign = sampleDesign(
            for: book, backgroundHex: "#1B2A41", accentHex: "#FF0000", surface: headBoardSurface)
        let newStyle = BookWallLocalSpine.style(for: book, cover: nil, design: newDesign)
        let newHardware = BookMetalPage.hardwareColors(for: newStyle)
        XCTAssertEqual(newHardware.headband.hex, mutedRed.hex)
        XCTAssertEqual(newHardware.headBoard.hex, "#3A5A78")
    }

    // MARK: - ExtendedEdge & BandedEdge rendering

    @MainActor
    func testExtendedEdgeOrientationMatchesBookWallAndShelfAndSuppressesFold() throws {
        // 2x2 grid:
        // row 0 (cover hinge edge): col 0 (head) = #FF0000, col 1 (tail) = #00FF00
        // row 1 (back edge):        col 0 (head) = #0000FF, col 1 (tail) = #FFFF00
        let surface = SpineSurface(
            style: "extendedEdge", grid: ["#FF0000", "#00FF00", "#0000FF", "#FFFF00"], columns: 2)
        let rendered = try XCTUnwrap(
            SpineSurfaceRenderer.makeImage(surface: surface, width: 200, height: 60))
        XCTAssertEqual(rendered.width, 200)
        XCTAssertEqual(rendered.height, 60)

        let headHinge = try pixel(rendered, x: 5, y: 2)
        let tailHinge = try pixel(rendered, x: 194, y: 2)
        let headBack = try pixel(rendered, x: 5, y: 57)
        let tailBack = try pixel(rendered, x: 194, y: 57)
        XCTAssertGreaterThan(headHinge.r, 220)
        XCTAssertLessThan(headHinge.b, 30)
        XCTAssertGreaterThan(tailHinge.g, 220)
        XCTAssertLessThan(tailHinge.r, 30)
        XCTAssertGreaterThan(headBack.b, 220)
        XCTAssertLessThan(headBack.r, 30)
        XCTAssertGreaterThan(tailBack.r, 220)
        XCTAssertGreaterThan(tailBack.g, 220)
        XCTAssertLessThan(tailBack.b, 30)

        // Shelf SpineView rotates flat image 90 degrees clockwise:
        // head (col 0) -> top, tail (col 1) -> bottom,
        // cover hinge edge (row 0) -> right/trailing, back edge (row 1) -> left/leading.
        let book = sampleBook(title: "", author: "", format: nil)
        let style = SpineStyle(
            background: try StyleColor(hex: "#202020"),
            foreground: try StyleColor(hex: "#FFFFFF"),
            fontName: "Georgia-Bold", uppercase: false, recognizedTitle: true, provenance: "Test",
            surface: surface)
        let dimensions = SpineDimensions(width: 60, height: 200)
        let lettering = SpineTextMetrics.lettering(for: book, style: style, dimensions: dimensions)
        let renderer = ImageRenderer(
            content: SpineView(
                book: book, style: style, dimensions: dimensions, lettering: lettering,
                isFocused: false))
        renderer.scale = 1
        let shelf = try XCTUnwrap(renderer.cgImage)
        // Top-right = head-hinge (#FF0000); bottom-left = tail-back (#FFFF00).
        let shelfTopRight = try pixel(shelf, x: 54, y: 8)
        let shelfBottomLeft = try pixel(shelf, x: 6, y: 192)
        XCTAssertGreaterThan(shelfTopRight.r, 180)
        XCTAssertLessThan(shelfTopRight.b, 40)
        XCTAssertGreaterThan(shelfBottomLeft.r, 180)
        XCTAssertGreaterThan(shelfBottomLeft.g, 180)
        XCTAssertLessThan(shelfBottomLeft.b, 40)

        // BookWallSpineTexture.filled suppresses drawFold on extendedEdge: a solid dark surface
        // must not receive bright green edgeColors along the top joint edge.
        let solidDarkSurface = SpineSurface(
            style: "extendedEdge", grid: ["#101010", "#101010"], columns: 2)
        let emptyLettering = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 240, height: 60)).image { _ in }.cgImage)
        let brightGreen = [try StyleColor(hex: "#00FF00"), try StyleColor(hex: "#00FF00")]
        let filledEdge = try XCTUnwrap(
            BookWallSpineTexture.filled(
                emptyLettering, book: book, cloth: try StyleColor(hex: "#101010"),
                edgeColors: brightGreen, surface: solidDarkSurface))
        let topPixelEdge = try pixel(filledEdge, x: 120, y: 0)
        XCTAssertLessThan(topPixelEdge.g, 35, "extendedEdge must suppress cover fold")

        // Contrast with surface == nil, which keeps drawFold along the top edge.
        let filledFlat = try XCTUnwrap(
            BookWallSpineTexture.filled(
                emptyLettering, book: book, cloth: try StyleColor(hex: "#101010"),
                edgeColors: brightGreen, surface: nil))
        let topPixelFlat = try pixel(filledFlat, x: 120, y: 0)
        XCTAssertGreaterThan(topPixelFlat.g, 90, "flat spine keeps cover fold")
    }

    @MainActor
    func testBandedEdgeHasRazorSharpSeamAppliesTitleLeadAuthorInkAndSuppressesFold() throws {
        // 4 columns across length with sharp seam at 0.25: band 0 = #CC0000, band 1 = #0000CC.
        let surface = SpineSurface(
            style: "bandedEdge", grid: ["#CC0000", "#0000CC", "#0000CC", "#0000CC"], columns: 4,
            seams: [0.25], authorInk: "#00FF66", titleLead: 0.26)
        let rendered = try XCTUnwrap(
            SpineSurfaceRenderer.makeImage(surface: surface, width: 400, height: 60))
        let seamX = 100
        let leftOfSeam = try pixel(rendered, x: seamX - 1, y: 30)
        let rightOfSeam = try pixel(rendered, x: seamX, y: 30)
        XCTAssertEqual(leftOfSeam.r, 0xCC, accuracy: 2)
        XCTAssertEqual(leftOfSeam.b, 0, accuracy: 2)
        XCTAssertEqual(rightOfSeam.r, 0, accuracy: 2)
        XCTAssertEqual(rightOfSeam.b, 0xCC, accuracy: 2)

        // Title lead shifts lettering.leadingInset in both SpineTextMetrics and BookWallLayout,
        // and invalidates SpineTextMetrics cache cleanly.
        let book = sampleBook(title: "Dune", author: "Frank Herbert", pages: 320, format: "Ebook")
        let baseStyle = SpineStyle(
            background: try StyleColor(hex: "#101830"),
            foreground: try StyleColor(hex: "#FFFFFF"),
            fontName: "Georgia-Bold", uppercase: false, recognizedTitle: true, provenance: "Test",
            surface: nil)
        var bandedStyle = baseStyle
        bandedStyle.surface = surface
        let dimensions = SpineDimensions(width: 72, height: 420)
        let baseLettering = SpineTextMetrics.lettering(
            for: book, style: baseStyle, dimensions: dimensions)
        let bandedLettering = SpineTextMetrics.lettering(
            for: book, style: bandedStyle, dimensions: dimensions)
        XCTAssertEqual(baseLettering.leadingInset, baseLettering.inset, accuracy: 0.001)
        XCTAssertEqual(bandedLettering.leadingInset, 420 * 0.26, accuracy: 0.001)
        XCTAssertGreaterThan(bandedLettering.leadingInset, baseLettering.leadingInset + 50)

        // Book Wall lettering & texture: title starts past titleLead, author & format icon use
        // authorInk (#00FF66) while title uses foreground (#FFFFFF).
        let design = sampleDesign(
            for: book, backgroundHex: "#101830", foregroundHex: "#FFFFFF", surface: surface)
        let wallStyle = BookWallLocalSpine.style(for: book, cover: nil, design: design)
        let wallSlot = slot(
            for: book, typography: wallStyle.typography, length: 4.6, thickness: 0.8)
        let spineLength = CGFloat(wallSlot.spineWallWidth * wallSlot.pointsPerUnit)
        let spineThickness = CGFloat(wallSlot.spineWallHeight * wallSlot.pointsPerUnit)
        XCTAssertEqual(wallSlot.lettering.leadingInset, spineLength * 0.26, accuracy: 0.5)

        let wallLetteringImage = try XCTUnwrap(
            BookWallSpineTexture.make(for: wallSlot, style: wallStyle, fontStyle: .serif))
        let scale = BookWallSpineTexture.pixelsPerPoint
        // No title ink should appear in the decorative top cap before leadingInset - 2pt.
        let topCapInk = try inkBounds(
            wallLetteringImage,
            in: CGRect(
                x: 0, y: 0, width: (wallSlot.lettering.leadingInset - 2) * scale,
                height: spineThickness * scale))
        XCTAssertTrue(topCapInk.isNull, "title must start past titleLead")

        // Author and format icon pixels carry authorInk (#00FF66: high green, low red).
        let tail = wallSlot.lettering.length - wallSlot.lettering.inset
        let authorRect = CGRect(
            x: (tail - wallSlot.lettering.authorWidth) * scale, y: 0,
            width: wallSlot.lettering.authorWidth * scale, height: spineThickness * scale)
        let authorBounds = try inkBounds(wallLetteringImage, in: authorRect)
        XCTAssertFalse(authorBounds.isNull)
        var foundAuthorGreen = false
        for y in Int(authorBounds.minY)..<Int(authorBounds.maxY) {
            for x in Int(authorBounds.minX)..<Int(authorBounds.maxX) {
                let p = try pixel(wallLetteringImage, x: x, y: y)
                if p.a > 200, p.g > 200, p.r < 40 {
                    foundAuthorGreen = true
                    break
                }
            }
            if foundAuthorGreen { break }
        }
        XCTAssertTrue(foundAuthorGreen, "author text must use surface.authorInk")

        let iconCenter = SpineTextMetrics.formatIconCenter(
            for: book, length: spineLength, thickness: spineThickness)
        let iconRect = CGRect(
            x: (iconCenter - 12) * scale, y: (spineThickness / 2 - 12) * scale,
            width: 24 * scale, height: 24 * scale)
        let iconBounds = try inkBounds(wallLetteringImage, in: iconRect)
        XCTAssertFalse(iconBounds.isNull)
        var foundIconGreen = false
        for y in Int(iconBounds.minY)..<Int(iconBounds.maxY) {
            for x in Int(iconBounds.minX)..<Int(iconBounds.maxX) {
                let p = try pixel(wallLetteringImage, x: x, y: y)
                if p.a > 120, p.g > p.r + 80 {
                    foundIconGreen = true
                    break
                }
            }
            if foundIconGreen { break }
        }
        XCTAssertTrue(foundIconGreen, "tail format icon must use surface.authorInk")

        // Banded edge suppresses cover fold in BookWallSpineTexture.filled.
        let filled = try XCTUnwrap(
            BookWallSpineTexture.filled(
                wallLetteringImage, book: book, cloth: wallStyle.background,
                edgeColors: [try StyleColor(hex: "#00FF00")], surface: surface))
        let topMid = try pixel(filled, x: filled.width / 2, y: 0)
        XCTAssertLessThan(topMid.g, 40, "bandedEdge must suppress cover fold")
    }

    // MARK: - SolidRuled hairlines, stamped suppression, format icon clearance, and center dot

    @MainActor
    func testSolidRuledRulesRespectStampsClearFormatIconAndOmitDotOnTightGap() throws {
        let surface = SpineSurface(style: "solidRuled")

        // 1. Thin/medium book with format icon: head & tail rules appear, tail rule clears icon,
        //    and center dot appears when title-to-author gap is open.
        let thinBook = sampleBook(
            id: 1, title: "Dune", author: "Frank Herbert", pages: 320, format: "Ebook")
        let design = sampleDesign(
            for: thinBook, backgroundHex: "#1B2A41", foregroundHex: "#F6F4EE",
            accentHex: "#D4AF37", surface: surface)
        let wallStyle = BookWallLocalSpine.style(for: thinBook, cover: nil, design: design)
        let wallSlot = slot(
            for: thinBook, typography: wallStyle.typography, length: 4.8, thickness: 0.8)
        let length = CGFloat(wallSlot.spineWallWidth * wallSlot.pointsPerUnit)
        let thickness = CGFloat(wallSlot.spineWallHeight * wallSlot.pointsPerUnit)
        let rules = SpineSurface.RuleLayout(
            book: thinBook, length: length, thickness: thickness, lettering: wallSlot.lettering)

        let headX = try XCTUnwrap(rules.headRuleX)
        let tailX = try XCTUnwrap(rules.tailRuleX)
        let dotX = try XCTUnwrap(rules.dotCenterX)

        // Tail rule sits cleanly on the outer edge clear of the format icon (even at long length).
        let iconMargin = SpineTextMetrics.formatIconMargin(
            for: thinBook, length: length, thickness: thickness)
        let iconOuterEdge = length - iconMargin
        XCTAssertGreaterThanOrEqual(
            tailX - SpineSurface.RuleLayout.ruleWidth / 2 - iconOuterEdge,
            SpineSurface.RuleLayout.formatIconClearance - 0.01)

        // Verify clearance holds even for an extreme 1000pt spine.
        let extremeRules = SpineSurface.RuleLayout(
            book: thinBook, length: 1000, thickness: 80, lettering: wallSlot.lettering)
        let extremeTailX = try XCTUnwrap(extremeRules.tailRuleX)
        let extremeIconEdge =
            1000
            - SpineTextMetrics.formatIconMargin(
                for: thinBook, length: 1000, thickness: 80)
        XCTAssertGreaterThanOrEqual(
            extremeTailX - SpineSurface.RuleLayout.ruleWidth / 2 - extremeIconEdge,
            SpineSurface.RuleLayout.formatIconClearance - 0.01)

        // Render BookWallSpineTexture and verify head rule, tail rule, and center dot pixels exist.
        let texture = try XCTUnwrap(
            BookWallSpineTexture.make(for: wallSlot, style: wallStyle, fontStyle: .serif))
        let scale = BookWallSpineTexture.pixelsPerPoint
        let headPixel = try pixel(
            texture, x: Int((headX * scale).rounded()), y: Int((thickness / 2 * scale).rounded()))
        let tailPixel = try pixel(
            texture, x: Int((tailX * scale).rounded()), y: Int((thickness / 2 * scale).rounded()))
        let dotPixel = try pixel(
            texture, x: Int((dotX * scale).rounded()), y: Int((thickness / 2 * scale).rounded()))
        XCTAssertGreaterThan(headPixel.a, 100, "head hairline rule must draw")
        XCTAssertGreaterThan(tailPixel.a, 100, "tail hairline rule must draw")
        XCTAssertGreaterThan(dotPixel.a, 150, "center separator dot must draw on open gap")

        // Verify cover fold IS kept on solidRuled spines.
        let filled = try XCTUnwrap(
            BookWallSpineTexture.filled(
                texture, book: thinBook, cloth: wallStyle.background,
                edgeColors: [try StyleColor(hex: "#00FF00")], surface: surface))
        let foldPixel = try pixel(filled, x: filled.width / 2, y: 0)
        XCTAssertGreaterThan(foldPixel.g, 90, "solidRuled keeps cover fold")

        // 2. Stamped thick book (>= 700 pages): hairline rules are suppressed!
        let thickBook = sampleBook(
            id: 2, title: "Dune", author: "Frank Herbert", pages: 900, format: "Ebook")
        XCTAssertTrue(SpineView.stamps(thickBook))
        let stampedRules = SpineSurface.RuleLayout(
            book: thickBook, length: length, thickness: thickness, lettering: wallSlot.lettering)
        XCTAssertNil(stampedRules.headRuleX, "stamped books keep blind-stamped bands, no head rule")
        XCTAssertNil(stampedRules.tailRuleX, "stamped books keep blind-stamped bands, no tail rule")

        // 3. Tight gap between title and author: center dot is omitted!
        let tightBook = sampleBook(
            id: 3, title: "The Remarkably Long and Winding Chronicle of Everything",
            author: "Alexandria Bartholomew-Montgomery", pages: 320, format: "Ebook")
        let tightSlot = slot(
            for: tightBook, typography: wallStyle.typography, length: 3.3, thickness: 0.55)
        let tightLength = CGFloat(tightSlot.spineWallWidth * tightSlot.pointsPerUnit)
        let tightThickness = CGFloat(tightSlot.spineWallHeight * tightSlot.pointsPerUnit)
        let tightRules = SpineSurface.RuleLayout(
            book: tightBook, length: tightLength, thickness: tightThickness,
            lettering: tightSlot.lettering)
        XCTAssertNil(tightRules.dotCenterX, "center dot must be omitted when gap is tight")
    }
}
