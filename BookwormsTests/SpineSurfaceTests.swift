import SwiftUI
import UIKit
import XCTest
import simd

@testable import Bookworms

final class SpineSurfaceTests: XCTestCase {
    private func sampleBook(
        id: Int = 101, title: String = "Cinder Crown", author: String = "Maren Halstead",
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

    /// Extracts an image's premultiplied sRGB RGBA bytes once for fast repeated pixel queries.
    private struct PixelBuffer {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) throws {
            let w = image.width
            let h = image.height
            var data = [UInt8](repeating: 0, count: w * h * 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let drew = data.withUnsafeMutableBytes { buffer -> Bool in
                guard
                    let context = CGContext(
                        data: buffer.baseAddress, width: w, height: h,
                        bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            XCTAssertTrue(drew)
            width = w
            height = h
            bytes = data
        }

        func pixel(x: Int, y: Int) -> RGBA {
            XCTAssertTrue((0..<width).contains(x), "x=\(x) outside 0..<\(width)")
            XCTAssertTrue((0..<height).contains(y), "y=\(y) outside 0..<\(height)")
            let offset = (y * width + x) * 4
            return RGBA(
                r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]),
                a: Int(bytes[offset + 3]))
        }

        func inkBounds(in rect: CGRect, alphaThreshold: UInt8 = 20) -> CGRect {
            let x0 = max(0, Int(rect.minX.rounded(.down)))
            let x1 = min(width, Int(rect.maxX.rounded(.up)))
            let y0 = max(0, Int(rect.minY.rounded(.down)))
            let y1 = min(height, Int(rect.maxY.rounded(.up)))
            var bounds = CGRect.null
            for y in y0..<y1 {
                for x in x0..<x1 where bytes[(y * width + x) * 4 + 3] > alphaThreshold {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            return bounds
        }

        func containsPixel(in rect: CGRect, matching predicate: (RGBA) -> Bool) -> Bool {
            let x0 = max(0, Int(rect.minX.rounded(.down)))
            let x1 = min(width, Int(rect.maxX.rounded(.up)))
            let y0 = max(0, Int(rect.minY.rounded(.down)))
            let y1 = min(height, Int(rect.maxY.rounded(.up)))
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let offset = (y * width + x) * 4
                    let rgba = RGBA(
                        r: Int(bytes[offset]), g: Int(bytes[offset + 1]),
                        b: Int(bytes[offset + 2]), a: Int(bytes[offset + 3]))
                    if predicate(rgba) { return true }
                }
            }
            return false
        }
    }

    // MARK: - Threading from SpineDesignV1 & SeriesLookV1

    @MainActor
    func testSurfaceThreadsFromDesignAndSeriesLookIntoStylesAndPreparation() throws {
        let book = sampleBook(id: 7)
        let surface = SpineSurface(
            style: "bandedEdge", grid: ["#AA1122", "#AA1122", "#1122AA", "#1122AA"], columns: 4,
            seams: [0.5], authorInk: "#FFEEAA", titleLead: 0.22, headBoard: "#334455")
        let design = sampleDesign(for: book, surface: surface)

        // SpineStyle preserves accent and surface across Codable round-trip.
        let shelfStyle = SpineStyle(
            background: try StyleColor(hex: "#1B2A41"),
            foreground: try StyleColor(hex: "#F6F4EE"),
            fontName: "Georgia-Bold", uppercase: false, recognizedTitle: true,
            provenance: "ios-pcc-v2", accent: try StyleColor(hex: "#D4AF37"), surface: surface)
        XCTAssertEqual(shelfStyle.authorColor.hex, "#FFEEAA")
        let roundTripped = try JSONDecoder()
            .decode(SpineStyle.self, from: JSONEncoder().encode(shelfStyle))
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
        let lookKey = SeriesLookKey(seriesID: 12, group: "|marenhalstead")
        let look = SeriesLookV1(key: lookKey, design: design, createdAt: design.generatedAt)
        XCTAssertEqual(look.surface, surface)
        let lookDesign = look.design(for: book)
        XCTAssertEqual(lookDesign.surface, surface)
        XCTAssertEqual(lookDesign.inSystemTypeface.surface, surface)

        let wallStyle = BookWallLocalSpine.style(for: book, cover: nil, design: lookDesign)
        XCTAssertEqual(wallStyle.surface, surface)
        XCTAssertEqual(wallStyle.typography.titleLead, 0.22)
        XCTAssertEqual(wallStyle.authorColor.hex, "#FFEEAA")

        // Malformed design colors fall back to flat sampled cloth and clear both surface and
        // titleLead so the flat spine doesn't shift its title past a nonexistent band.
        let malformedDesign = sampleDesign(
            for: book, backgroundHex: "not-hex", foregroundHex: "#F6F4EE", surface: surface)
        let fallbackStyle = BookWallLocalSpine.style(
            for: book, cover: nil, design: malformedDesign)
        XCTAssertNil(fallbackStyle.surface)
        XCTAssertNil(fallbackStyle.typography.titleLead)

        // solidRuleColor uses BookWallLocalSpine.Style.accent when designAccent is nil.
        let unaccentedSolid = BookWallLocalSpine.Style(
            background: try StyleColor(hex: "#1B2A41"),
            foreground: try StyleColor(hex: "#F6F4EE"),
            typography: wallStyle.typography, designAccent: nil,
            surface: SpineSurface(style: "solidRuled"))
        XCTAssertEqual(
            unaccentedSolid.solidRuleColor,
            SpineSurface.solidRuleColor(
                cloth: unaccentedSolid.background, ink: unaccentedSolid.foreground,
                accent: unaccentedSolid.accent))

        let drawn = BookWallPreparation.drawnDesigns(
            of: [book], designs: [:], looks: [book.id: lookDesign])
        XCTAssertEqual(drawn[book.id]?.surface, surface)
    }

    /// The separator dot follows the iPhone's rules: about one long solid book in five by a hash
    /// of the design's book ID, the reader's choice first, and a series look's pick for its
    /// copies.
    func testSeparatorDotMatchesTheIPhoneRules() throws {
        let picked = (1...10_000).count { SeparatorDot.isPicked(seed: $0) }
        XCTAssertEqual(Double(picked) / 10_000, 0.2, accuracy: 0.02)
        // The iOS app's `SeparatorDot` picks these IDs too, so both apps agree.
        XCTAssertEqual(
            (1...40).filter { SeparatorDot.isPicked(seed: $0) }, [1, 2, 13, 16, 18, 29, 30, 31, 35])

        let ruled = SpineSurface(style: "solidRuled")
        XCTAssertTrue(SeparatorDot.isOffered(surface: ruled, pages: 400))
        XCTAssertFalse(SeparatorDot.isOffered(surface: ruled, pages: 399))
        XCTAssertFalse(
            SeparatorDot.isOffered(
                surface: SpineSurface(style: "extendedEdge", grid: ["#101010"], columns: 1),
                pages: 900))

        let book = sampleBook(id: 3)
        var design = sampleDesign(for: book, surface: ruled)
        XCTAssertFalse(SeparatorDot.isOn(in: design), "ID 3 isn't a default pick")
        design.provenance = "model:apple/pcc reader-dot"
        XCTAssertTrue(SeparatorDot.isOn(in: design))
        XCTAssertTrue(BookWallLocalSpine.style(for: book, cover: nil, design: design).separatorDot)
        let look = SeriesLookV1(
            key: SeriesLookKey(seriesID: 3, group: "|marenhalstead"), design: design,
            createdAt: design.generatedAt)
        XCTAssertEqual(look.design(for: book).choice(.separatorDot), true)
        design.provenance = "model:apple/pcc reader-no-dot"
        XCTAssertFalse(SeparatorDot.isOn(in: design.pickingSeparatorDot(seed: 1)))

        // Without a choice, a look's copies take the source book's pick.
        design.provenance = "model:apple/pcc"
        for seed in [1, 3] {
            XCTAssertEqual(
                SeparatorDot.isOn(in: design.pickingSeparatorDot(seed: seed)),
                SeparatorDot.isPicked(seed: seed))
        }
    }

    /// The reader's cover-edge choice, else the setting or a patchy edge, turns a cover edge into
    /// ruled cloth that keeps the top-board tint, and a series look copied from the design keeps
    /// the choice.
    func testCoverEdgeChoiceThenSettingDecidesTheDrawnSurface() {
        let book = sampleBook(id: 8)
        let edge = SpineSurface(
            style: "extendedEdge", grid: ["#101010", "#101010"], columns: 2,
            titleLead: 0.2, headBoard: "#202020")
        let solid = SpineSurface(style: "solidRuled", headBoard: "#202020")
        var design = sampleDesign(for: book, surface: edge)

        XCTAssertNil(design.choice(.coverEdge))
        XCTAssertEqual(design.drawn(coverEdges: true).surface, edge)
        XCTAssertEqual(design.drawn(coverEdges: false).surface, solid)

        design.provenance = "model:apple/pcc reader-solid"
        XCTAssertEqual(design.choice(.coverEdge), false)
        XCTAssertEqual(design.drawn(coverEdges: true).surface, solid)
        XCTAssertNil(
            BookWallLocalSpine.style(for: book, cover: nil, design: design.drawn(coverEdges: true))
                .typography.titleLead)

        design.provenance = "model:apple/pcc reader-edge"
        XCTAssertEqual(design.drawn(coverEdges: false).surface, edge)
        let look = SeriesLookV1(
            key: SeriesLookKey(seriesID: 3, group: "|marenhalstead"), design: design,
            createdAt: design.generatedAt)
        XCTAssertEqual(look.design(for: book).choice(.coverEdge), true)

        // A long backup model token is shortened so the reader's choice fits in 80 characters.
        design.provenance = "model:custom/" + String(repeating: "m", count: 67) + " reader-solid"
        let longLook = SeriesLookV1(
            key: SeriesLookKey(seriesID: 3, group: "|marenhalstead"), design: design,
            createdAt: design.generatedAt)
        XCTAssertTrue(SpineDesignV1.isShortLine(longLook.provenance))
        XCTAssertEqual(longLook.design(for: book).choice(.coverEdge), false)

        let ruled = sampleDesign(for: book, surface: solid)
        XCTAssertEqual(ruled.drawn(coverEdges: false), ruled)

        let patchyEdge = SpineSurface(
            style: "extendedEdge", grid: ["#101010", "#101010"], columns: 2, headBoard: "#202020",
            patchy: true)
        var patchy = sampleDesign(for: book, surface: patchyEdge)
        XCTAssertEqual(patchy.drawn(coverEdges: true).surface, solid)
        patchy.provenance = "reader-edge"
        XCTAssertEqual(patchy.drawn(coverEdges: true).surface, patchyEdge)
    }

    // MARK: - Draw-time color formulas & 3D hardware uniforms / mesh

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

    func testHeadbandColorAndBookMetalBookUniforms() throws {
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
        let redLab = mutedRed.oklab
        let origRedLab = vividRed.oklab
        XCTAssertEqual(redLab.l, origRedLab.l, accuracy: 0.01)
        XCTAssertLessThanOrEqual(hypot(redLab.a, redLab.b), 0.152)
        XCTAssertGreaterThan(hypot(redLab.a, redLab.b), 0.145)

        // Bright yellow (L > 0.72) uses tighter limit = 0.15 - (L - 0.72) * 0.28 (~0.081).
        let mutedYellow = SpineSurface.headbandColor(accent: brightYellow, cloth: darkNavy)
        let yellowLab = mutedYellow.oklab
        let origYellowLab = brightYellow.oklab
        let expectedLimit = 0.15 - (origYellowLab.l - 0.72) * 0.28
        XCTAssertLessThanOrEqual(hypot(yellowLab.a, yellowLab.b), expectedLimit + 0.005)
        XCTAssertGreaterThan(hypot(yellowLab.a, yellowLab.b), expectedLimit - 0.01)

        // Already-muted accent passes through directly without OKLab round-trip loss.
        let keptSage = SpineSurface.headbandColor(accent: mutedSage, cloth: darkNavy)
        XCTAssertEqual(keptSage, mutedSage)

        // BookMetalBook uniforms apply headbandColor on older records (surface == nil)
        // and tint headBoard when present, with no localX threshold packed into cover.w.
        let book = sampleBook()
        let oldDesign = sampleDesign(
            for: book, backgroundHex: "#1B2A41", accentHex: "#FF0000", surface: nil)
        let oldStyle = BookWallLocalSpine.style(for: book, cover: nil, design: oldDesign)
        let testSlot = slot(for: book, typography: oldStyle.typography)
        let oldUniforms = BookMetalBook(slot: testSlot, style: oldStyle, hasCover: true)
        XCTAssertEqual(oldUniforms.cloth, darkNavy.linearP3)
        XCTAssertEqual(oldUniforms.accent, mutedRed.linearP3)
        XCTAssertEqual(oldUniforms.headBoard, darkNavy.linearP3)
        XCTAssertEqual(oldUniforms.cover.z, 1)
        XCTAssertEqual(oldUniforms.cover.w, 0)

        let headBoardColor = try StyleColor(hex: "#3A5A78")
        let headBoardSurface = SpineSurface(
            style: "extendedEdge", grid: ["#203040", "#203040"], columns: 2,
            headBoard: "#3A5A78")
        let newDesign = sampleDesign(
            for: book, backgroundHex: "#1B2A41", accentHex: "#FF0000", surface: headBoardSurface)
        let newStyle = BookWallLocalSpine.style(for: book, cover: nil, design: newDesign)
        let newUniforms = BookMetalBook(slot: testSlot, style: newStyle, hasCover: false)
        XCTAssertEqual(newUniforms.accent, mutedRed.linearP3)
        XCTAssertEqual(newUniforms.headBoard, headBoardColor.linearP3)
        XCTAssertEqual(newUniforms.cover.z, 0)
    }

    func testBookMetalMeshTagsOnlyHeadBoardRimFaces() {
        let book = sampleBook()
        let testSlot = slot(
            for: book, typography: BookWallLocalSpine.typography(for: book, design: nil))
        let parts = BookWallBookParts(testSlot)
        let mesh = BookMetalMesh(book: testSlot)

        let stride = BookMetalMesh.floatsPerVertex
        func vertex(_ index: UInt32) -> (pos: SIMD3<Float>, normal: SIMD3<Float>, part: Float) {
            let base = Int(index) * stride
            return (
                SIMD3(mesh.vertices[base], mesh.vertices[base + 1], mesh.vertices[base + 2]),
                SIMD3(mesh.vertices[base + 3], mesh.vertices[base + 4], mesh.vertices[base + 5]),
                mesh.vertices[base + 8]
            )
        }

        let headBoardPart = BookMetalMesh.Part.headBoard.rawValue
        let clothPart = BookMetalMesh.Part.cloth.rawValue
        var headBoardTriangles = 0
        var backCoverClothTriangles = 0
        var foreEdgeClothTriangles = 0

        for tri in Swift.stride(from: 0, to: mesh.indices.count, by: 3) {
            let v0 = vertex(mesh.indices[tri])
            let v1 = vertex(mesh.indices[tri + 1])
            let v2 = vertex(mesh.indices[tri + 2])
            let faceNormal = simd_cross(v1.pos - v0.pos, v2.pos - v0.pos)

            if v0.part == headBoardPart || v1.part == headBoardPart || v2.part == headBoardPart {
                headBoardTriangles += 1
                // All 3 vertices of a headBoard triangle must agree on the part (no flat bleed).
                XCTAssertEqual(v0.part, headBoardPart)
                XCTAssertEqual(v1.part, headBoardPart)
                XCTAssertEqual(v2.part, headBoardPart)
                // Every headBoard vertex sits strictly on the -X head rim ahead of the page block.
                for p in [v0.pos, v1.pos, v2.pos] {
                    XCTAssertLessThan(p.x, -parts.pageSize.x / 2)
                }
                // Every headBoard triangle faces -X (never the flat back cover, fore-edge, or spine).
                XCTAssertLessThan(faceNormal.x, 0)
            } else if v0.part == clothPart {
                let centroid = (v0.pos + v1.pos + v2.pos) / 3
                if faceNormal.y < -1e-6, centroid.y <= -parts.size.y / 2 + 1e-4 {
                    backCoverClothTriangles += 1
                }
                if faceNormal.z < -1e-6, centroid.z <= -parts.size.z / 2 + 1e-4 {
                    foreEdgeClothTriangles += 1
                }
            }
        }

        XCTAssertGreaterThan(headBoardTriangles, 0, "book casing must tag head rim faces")
        XCTAssertGreaterThan(backCoverClothTriangles, 0, "outer back cover must remain cloth")
        XCTAssertGreaterThan(foreEdgeClothTriangles, 0, "fore-edge rim must remain cloth")

        // A wooden shelf box has zero headBoard vertices.
        var shelfMesh = BookMetalMesh()
        shelfMesh.appendBox(size: [10, 0.5, 3], as: .cloth)
        for base in Swift.stride(from: 0, to: shelfMesh.vertices.count, by: stride) {
            XCTAssertEqual(shelfMesh.vertices[base + 8], clothPart)
        }
    }

    // MARK: - ExtendedEdge & BandedEdge rendering (Book Wall and SpineView)

    /// The Soft paint of `surface` with white lettering on dark cloth.
    private func softPaint(_ surface: SpineSurface) throws -> SpineEdgePaint {
        try XCTUnwrap(
            SpineEdgePaint(
                surface: surface, source: SpineEdgeSource(bookID: 1, title: ""), choice: .soft,
                cloth: "#202020", ink: "#FFFFFF", titleEnd: 0))
    }

    @MainActor
    func testExtendedEdgeOrientationAndFoldSuppression() throws {
        // A grid without seams is one band; a solid surface has no grid to paint.
        XCTAssertEqual(SpineEdgeRenderer.bandRanges(columns: 34, seams: nil), [0..<34])
        XCTAssertNil(
            SpineEdgePaint(
                surface: SpineSurface(style: "solidRuled"),
                source: SpineEdgeSource(bookID: 1, title: ""), choice: nil,
                cloth: "#202020", ink: "#FFFFFF", titleEnd: 0))

        // 2x2 grid:
        // row 0 (cover hinge edge): col 0 (head) = #FF0000, col 1 (tail) = #00FF00
        // row 1 (back edge):        col 0 (head) = #0000FF, col 1 (tail) = #FFFF00
        let surface = SpineSurface(
            style: "extendedEdge", grid: ["#FF0000", "#00FF00", "#0000FF", "#FFFF00"], columns: 2)
        let rendered = try XCTUnwrap(
            SpineEdgeRenderer.image(try softPaint(surface), width: 200, height: 60))
        XCTAssertEqual(rendered.width, 200)
        XCTAssertEqual(rendered.height, 60)

        // The B-spline softens each corner toward its neighbors, so each corner's own color
        // leads.
        let renderedPixels = try PixelBuffer(rendered)
        let headHinge = renderedPixels.pixel(x: 5, y: 2)
        let tailHinge = renderedPixels.pixel(x: 194, y: 2)
        let headBack = renderedPixels.pixel(x: 5, y: 57)
        let tailBack = renderedPixels.pixel(x: 194, y: 57)
        XCTAssertGreaterThan(headHinge.r, headHinge.g + 80)
        XCTAssertGreaterThan(headHinge.r, headHinge.b + 80)
        XCTAssertGreaterThan(tailHinge.g, tailHinge.r + 80)
        XCTAssertGreaterThan(headBack.b, headBack.r + 40)
        XCTAssertGreaterThan(tailBack.g, tailBack.b + 80)
        XCTAssertGreaterThan(tailBack.r, tailBack.b + 80)

        // Shelf SpineView rotates flat slices 90 degrees clockwise:
        // head (col 0) -> top, tail (col 1) -> bottom,
        // cover hinge edge (row 0) -> right/trailing, back edge (row 1) -> left/leading.
        // Book 3 paints Soft automatically (`SpineEdgeStyleTests`), so no effect hides a corner.
        let book = sampleBook(id: 3, title: "", author: "", format: nil)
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
        let shelfPixels = try PixelBuffer(try XCTUnwrap(renderer.cgImage))
        // Top-right = head-hinge (#FF0000); bottom-left = tail-back (#FFFF00).
        let shelfTopRight = shelfPixels.pixel(x: 54, y: 8)
        let shelfBottomLeft = shelfPixels.pixel(x: 6, y: 192)
        XCTAssertGreaterThan(shelfTopRight.r, shelfTopRight.g + 60)
        XCTAssertGreaterThan(shelfTopRight.r, shelfTopRight.b + 60)
        XCTAssertGreaterThan(shelfBottomLeft.r, shelfBottomLeft.b + 60)
        XCTAssertGreaterThan(shelfBottomLeft.g, shelfBottomLeft.b + 60)

        // BookWallSpineTexture.filled suppresses drawFold on extendedEdge: a solid dark surface
        // must not receive bright green edgeColors along the top joint edge.
        let solidDarkSurface = SpineSurface(
            style: "extendedEdge", grid: ["#101010", "#101010"], columns: 2)
        let emptyLettering = try XCTUnwrap(
            UIGraphicsImageRenderer(size: CGSize(width: 240, height: 60)).image { _ in }.cgImage)
        let brightGreen = [try StyleColor(hex: "#00FF00"), try StyleColor(hex: "#00FF00")]
        let filledEdge = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.filled(
                    emptyLettering, book: book, cloth: try StyleColor(hex: "#101010"),
                    edgeColors: brightGreen, edge: try softPaint(solidDarkSurface))))
        let topPixelEdge = filledEdge.pixel(x: 120, y: 0)
        XCTAssertLessThan(topPixelEdge.g, 35, "extendedEdge must suppress cover fold")

        // Contrast with no edge, which keeps drawFold along the top edge.
        let filledFlat = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.filled(
                    emptyLettering, book: book, cloth: try StyleColor(hex: "#101010"),
                    edgeColors: brightGreen, edge: nil)))
        let topPixelFlat = filledFlat.pixel(x: 120, y: 0)
        XCTAssertGreaterThan(topPixelFlat.g, 90, "flat spine keeps cover fold")
    }

    @MainActor
    func testBandedEdgeHasRazorSharpSeamAppliesTitleLeadAuthorInkAndSuppressesFold() throws {
        // 4 columns across length with sharp seam at 0.25: band 0 = #CC0000, band 1 = #0000CC.
        let surface = SpineSurface(
            style: "bandedEdge", grid: ["#CC0000", "#0000CC", "#0000CC", "#0000CC"], columns: 4,
            seams: [0.25], authorInk: "#00FF66", titleLead: 0.26)

        // The seam at 0.25 splits the grid into bands of one and three columns.
        XCTAssertEqual(SpineEdgeRenderer.bandRanges(columns: 4, seams: [0.25]), [0..<1, 1..<4])

        // Off-main-thread Book Wall image has a razor-sharp seam at x = 100.
        let renderedPixels = try PixelBuffer(
            try XCTUnwrap(
                SpineEdgeRenderer.image(try softPaint(surface), width: 400, height: 60)))
        let leftOfSeam = renderedPixels.pixel(x: 99, y: 30)
        let rightOfSeam = renderedPixels.pixel(x: 100, y: 30)
        XCTAssertEqual(leftOfSeam.r, 0xCC, accuracy: 2)
        XCTAssertEqual(leftOfSeam.b, 0, accuracy: 2)
        XCTAssertEqual(rightOfSeam.r, 0, accuracy: 2)
        XCTAssertEqual(rightOfSeam.b, 0xCC, accuracy: 2)

        // Title lead shifts lettering.leadingInset in both SpineTextMetrics and BookWallLayout,
        // and invalidates SpineTextMetrics cache cleanly.
        let book = sampleBook(
            title: "Cinder Crown", author: "Maren Halstead", pages: 320, format: "Ebook")
        let baseStyle = SpineStyle(
            background: try StyleColor(hex: "#101830"),
            foreground: try StyleColor(hex: "#FFFFFF"),
            fontName: "Georgia-Bold", uppercase: false, recognizedTitle: true, provenance: "Test",
            surface: nil)
        var bandedStyle = baseStyle
        bandedStyle.surface = surface
        let dimensions = SpineDimensions(width: 72, height: 400)
        let baseLettering = SpineTextMetrics.lettering(
            for: book, style: baseStyle, dimensions: dimensions)
        let bandedLettering = SpineTextMetrics.lettering(
            for: book, style: bandedStyle, dimensions: dimensions)
        XCTAssertEqual(baseLettering.leadingInset, baseLettering.inset, accuracy: 0.001)
        XCTAssertEqual(bandedLettering.leadingInset, 400 * 0.26, accuracy: 0.001)
        XCTAssertGreaterThan(bandedLettering.leadingInset, baseLettering.leadingInset + 50)

        // Shelf SpineView renders sharp banded seam (y = 99 red, y = 100 blue), keeps top cap
        // free of white title ink (titleLead), and renders author & format icon in authorInk.
        let shelfRenderer = ImageRenderer(
            content: SpineView(
                book: book, style: bandedStyle, dimensions: dimensions, lettering: bandedLettering,
                isFocused: false))
        shelfRenderer.scale = 1
        let shelfPixels = try PixelBuffer(try XCTUnwrap(shelfRenderer.cgImage))
        let aboveSeam = shelfPixels.pixel(x: 36, y: 98)
        let belowSeam = shelfPixels.pixel(x: 36, y: 101)
        XCTAssertGreaterThan(aboveSeam.r, 170)
        XCTAssertLessThan(aboveSeam.b, 30)
        XCTAssertLessThan(belowSeam.r, 30)
        XCTAssertGreaterThan(belowSeam.b, 170)
        XCTAssertFalse(
            shelfPixels.containsPixel(in: CGRect(x: 8, y: 8, width: 56, height: 86)) {
                $0.r > 210 && $0.g > 210 && $0.b > 210
            }, "SpineView title must start past titleLead")
        XCTAssertTrue(
            shelfPixels.containsPixel(in: CGRect(x: 8, y: 240, width: 56, height: 155)) {
                $0.g > 180 && $0.r < 60
            }, "SpineView author and format icon must render in authorInk")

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
        let wallPixels = try PixelBuffer(wallLetteringImage)
        let scale = BookWallSpineTexture.pixelsPerPoint
        // No title ink should appear in the decorative top cap before leadingInset - 2pt.
        let topCapInk = wallPixels.inkBounds(
            in: CGRect(
                x: 0, y: 0, width: (wallSlot.lettering.leadingInset - 2) * scale,
                height: spineThickness * scale))
        XCTAssertTrue(topCapInk.isNull, "title must start past titleLead")

        // Author and format icon pixels carry authorInk (#00FF66: high green, low red).
        let tail = wallSlot.lettering.length - wallSlot.lettering.inset
        let authorRect = CGRect(
            x: (tail - wallSlot.lettering.authorWidth) * scale, y: 0,
            width: wallSlot.lettering.authorWidth * scale, height: spineThickness * scale)
        XCTAssertTrue(
            wallPixels.containsPixel(in: authorRect) { $0.a > 200 && $0.g > 200 && $0.r < 40 },
            "author text must use surface.authorInk")

        let iconCenter = SpineTextMetrics.formatIconCenter(
            for: book, length: spineLength, thickness: spineThickness)
        let iconRect = CGRect(
            x: (iconCenter - 12) * scale, y: (spineThickness / 2 - 12) * scale,
            width: 24 * scale, height: 24 * scale)
        XCTAssertTrue(
            wallPixels.containsPixel(in: iconRect) { $0.a > 120 && $0.g > $0.r + 80 },
            "tail format icon must use surface.authorInk")

        // Banded edge suppresses cover fold in BookWallSpineTexture.filled.
        let filledPixels = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.filled(
                    wallLetteringImage, book: book, cloth: wallStyle.background,
                    edgeColors: [try StyleColor(hex: "#00FF00")], edge: try softPaint(surface))))
        let topMid = filledPixels.pixel(x: filledPixels.width / 2, y: 0)
        XCTAssertLessThan(topMid.g, 40, "bandedEdge must suppress cover fold")
    }

    // MARK: - SolidRuled hairlines, stamped suppression, format icon clearance, and center dot

    @MainActor
    func testSolidRuledRulesRespectStampsClearFormatIconAndOmitDotOnTightGap() throws {
        let surface = SpineSurface(style: "solidRuled")

        // 1. Thin/medium book with format icon: head & tail rules appear, tail rule clears icon,
        //    and center dot appears when title-to-author gap is open.
        // ID 1 is among the default picks (`SeparatorDot.isPicked(seed:)`), and the book is
        // long enough to offer the dot.
        let thinBook = sampleBook(
            id: 1, title: "Rime", author: "Sera Vale", pages: SeparatorDot.minimumPages,
            format: "Ebook")
        let design = sampleDesign(
            for: thinBook, backgroundHex: "#1B2A41", foregroundHex: "#F6F4EE",
            accentHex: "#D4AF37", surface: surface)
        let wallStyle = BookWallLocalSpine.style(for: thinBook, cover: nil, design: design)
        let wallSlot = slot(
            for: thinBook, typography: wallStyle.typography, length: 4.8, thickness: 0.8)
        let length = CGFloat(wallSlot.spineWallWidth * wallSlot.pointsPerUnit)
        let thickness = CGFloat(wallSlot.spineWallHeight * wallSlot.pointsPerUnit)
        let rules = SpineSurface.RuleLayout(
            book: thinBook, length: length, thickness: thickness, lettering: wallSlot.lettering,
            separatorDot: true)

        let headX = try XCTUnwrap(rules.headRuleX)
        let tailX = try XCTUnwrap(rules.tailRuleX)
        let dotX = try XCTUnwrap(rules.dotCenterX)
        // The dot needs the design to turn it on and a book long enough to offer it.
        XCTAssertNil(
            SpineSurface.RuleLayout(
                book: thinBook, length: length, thickness: thickness,
                lettering: wallSlot.lettering, separatorDot: false
            )
            .dotCenterX)
        var shortBook = thinBook
        shortBook.pages = SeparatorDot.minimumPages - 1
        XCTAssertNil(
            SpineSurface.RuleLayout(
                book: shortBook, length: length, thickness: thickness,
                lettering: wallSlot.lettering, separatorDot: true
            )
            .dotCenterX)

        // Tail rule sits cleanly on the outer edge clear of the format icon.
        let iconMargin = SpineTextMetrics.formatIconMargin(
            for: thinBook, length: length, thickness: thickness)
        let iconOuterEdge = length - iconMargin
        XCTAssertGreaterThanOrEqual(
            tailX - SpineSurface.RuleLayout.ruleWidth / 2 - iconOuterEdge,
            SpineSurface.RuleLayout.formatIconClearance - 0.01)

        // Verify clearance holds even for an extreme 1000pt spine (with matching 1000pt lettering).
        let extremeLettering = BookWallLayout.lettering(
            for: thinBook, typography: wallStyle.typography, length: 10, thickness: 0.8,
            pointsPerUnit: 100)
        let extremeRules = SpineSurface.RuleLayout(
            book: thinBook, length: 1000, thickness: 80, lettering: extremeLettering,
            separatorDot: true)
        let extremeTailX = try XCTUnwrap(extremeRules.tailRuleX)
        let extremeIconEdge =
            1000 - SpineTextMetrics.formatIconMargin(for: thinBook, length: 1000, thickness: 80)
        XCTAssertGreaterThanOrEqual(
            extremeTailX - SpineSurface.RuleLayout.ruleWidth / 2 - extremeIconEdge,
            SpineSurface.RuleLayout.formatIconClearance - 0.01)

        // Render BookWallSpineTexture and verify head rule, tail rule, and center dot draw in
        // gold accent (#D4AF37: premultiplied R > G >> B) with expected alpha.
        let texture = try XCTUnwrap(
            BookWallSpineTexture.make(for: wallSlot, style: wallStyle, fontStyle: .serif))
        let texturePixels = try PixelBuffer(texture)
        let scale = BookWallSpineTexture.pixelsPerPoint
        let midY = Int((thickness / 2 * scale).rounded())
        let headPixel = texturePixels.pixel(x: Int((headX * scale).rounded()), y: midY)
        let tailPixel = texturePixels.pixel(x: Int((tailX * scale).rounded()), y: midY)
        let dotPixel = texturePixels.pixel(x: Int((dotX * scale).rounded()), y: midY)
        for (label, p, minAlpha) in [
            ("head rule", headPixel, 100), ("tail rule", tailPixel, 100),
            ("center dot", dotPixel, 150),
        ] {
            XCTAssertGreaterThan(p.a, minAlpha, "\(label) must draw")
            XCTAssertGreaterThan(p.r, p.b + 50, "\(label) must carry gold accent RGB, got \(p)")
            XCTAssertGreaterThan(p.g, p.b + 35, "\(label) must carry gold accent RGB, got \(p)")
        }

        // Render SpineView with solidRuled and verify gold head rule, tail rule, and center dot
        // show over dark navy cloth (#1B2A41).
        let shelfStyle = SpineStyle(
            background: try StyleColor(hex: "#1B2A41"),
            foreground: try StyleColor(hex: "#F6F4EE"),
            fontName: "Georgia-Bold", uppercase: false, recognizedTitle: true, provenance: "Test",
            accent: try StyleColor(hex: "#D4AF37"), surface: surface)
        let shelfDims = SpineDimensions(width: 72, height: 420)
        let shelfLettering = SpineTextMetrics.lettering(
            for: thinBook, style: shelfStyle, dimensions: shelfDims)
        let shelfRules = SpineSurface.RuleLayout(
            book: thinBook, length: shelfDims.height, thickness: shelfDims.width,
            lettering: shelfLettering, separatorDot: true)
        let shelfRenderer = ImageRenderer(
            content: SpineView(
                book: thinBook, style: shelfStyle, dimensions: shelfDims, lettering: shelfLettering,
                isFocused: false))
        shelfRenderer.scale = 1
        let shelfPixels = try PixelBuffer(try XCTUnwrap(shelfRenderer.cgImage))
        let shelfHeadY = Int(try XCTUnwrap(shelfRules.headRuleX).rounded())
        let shelfTailY = Int(try XCTUnwrap(shelfRules.tailRuleX).rounded())
        let shelfDotY = Int(try XCTUnwrap(shelfRules.dotCenterX).rounded())
        for (label, y) in [
            ("SpineView head rule", shelfHeadY), ("SpineView tail rule", shelfTailY),
            ("SpineView center dot", shelfDotY),
        ] {
            XCTAssertTrue(
                shelfPixels.containsPixel(in: CGRect(x: 32, y: y - 2, width: 8, height: 5)) {
                    $0.r > 100 && $0.r > $0.b + 30
                }, "\(label) must draw in gold accent")
        }

        // Verify cover fold IS kept on solidRuled spines.
        let filledPixels = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.filled(
                    texture, book: thinBook, cloth: wallStyle.background,
                    edgeColors: [try StyleColor(hex: "#00FF00")],
                    edge: wallStyle.edgePaint(
                        book: thinBook, lettering: wallSlot.lettering, length: length))))
        let foldPixel = filledPixels.pixel(x: filledPixels.width / 2, y: 0)
        XCTAssertGreaterThan(foldPixel.g, 90, "solidRuled keeps cover fold")

        // 2. Stamped thick book (>= 700 pages): hairline rules are suppressed in both layout and
        //    rendered BookWallSpineTexture!
        let thickBook = sampleBook(
            id: 2, title: "Rime", author: "Sera Vale", pages: 900, format: "Ebook")
        XCTAssertTrue(SpineView.stamps(thickBook))
        let thickSlot = slot(
            for: thickBook, typography: wallStyle.typography, length: 4.8, thickness: 0.9)
        let thickLength = CGFloat(thickSlot.spineWallWidth * thickSlot.pointsPerUnit)
        let thickThickness = CGFloat(thickSlot.spineWallHeight * thickSlot.pointsPerUnit)
        let stampedRules = SpineSurface.RuleLayout(
            book: thickBook, length: thickLength, thickness: thickThickness,
            lettering: thickSlot.lettering, separatorDot: true)
        XCTAssertNil(stampedRules.headRuleX, "stamped books keep blind-stamped bands, no head rule")
        XCTAssertNil(stampedRules.tailRuleX, "stamped books keep blind-stamped bands, no tail rule")

        let thickPixels = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.make(for: thickSlot, style: wallStyle, fontStyle: .serif)))
        let headEdgeZone = CGRect(
            x: 0, y: 0, width: (thickSlot.lettering.leadingInset - 4) * scale,
            height: thickThickness * scale)
        XCTAssertTrue(
            thickPixels.inkBounds(in: headEdgeZone).isNull,
            "stamped thick book must render no head hairline rule")
        let thickIconMargin = SpineTextMetrics.formatIconMargin(
            for: thickBook, length: thickLength, thickness: thickThickness)
        let tailEdgeZone = CGRect(
            x: (thickLength - thickIconMargin + 2) * scale, y: 0,
            width: (thickIconMargin - 2) * scale, height: thickThickness * scale)
        XCTAssertTrue(
            thickPixels.inkBounds(in: tailEdgeZone).isNull,
            "stamped thick book must render no tail hairline rule")

        // 3. Tight gap between title and author: center dot is omitted in both layout and rendered
        //    BookWallSpineTexture!
        let tightBook = sampleBook(
            id: 3, title: "The Long Glass Archive of Northern Keeps",
            author: "Vespera Quill-Vandenberg", pages: SeparatorDot.minimumPages, format: "Ebook")
        let tightSlot = slot(
            for: tightBook, typography: wallStyle.typography, length: 3.3, thickness: 0.55)
        let tightLength = CGFloat(tightSlot.spineWallWidth * tightSlot.pointsPerUnit)
        let tightThickness = CGFloat(tightSlot.spineWallHeight * tightSlot.pointsPerUnit)
        let tightRules = SpineSurface.RuleLayout(
            book: tightBook, length: tightLength, thickness: tightThickness,
            lettering: tightSlot.lettering, separatorDot: true)
        XCTAssertNil(tightRules.dotCenterX, "center dot must be omitted when gap is tight")

        let tightPixels = try PixelBuffer(
            try XCTUnwrap(
                BookWallSpineTexture.make(for: tightSlot, style: wallStyle, fontStyle: .serif)))
        let titleEndX =
            (tightSlot.lettering.leadingInset + tightSlot.lettering.titleTextWidth) * scale
        let authorStartX =
            (tightSlot.lettering.length - tightSlot.lettering.inset
                - tightSlot.lettering.authorWidth) * scale
        if authorStartX > titleEndX + 6 {
            let gapZone = CGRect(
                x: titleEndX + 3, y: 0, width: authorStartX - titleEndX - 6,
                height: tightThickness * scale)
            XCTAssertFalse(
                tightPixels.containsPixel(in: gapZone) { $0.a > 100 && $0.r > $0.b + 50 },
                "tight-gap spine must render no gold center separator dot")
        }
    }
}
