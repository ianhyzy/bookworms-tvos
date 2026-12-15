import CoreGraphics
import CoreText
import Foundation
import Observation
import UIKit

/// Artwork and layout that are ready before the 3D wall starts its falling animation.
@MainActor
struct BookWallPreparedWall {
    /// Distinguishes rebuilt walls whose books are equal, so the scene shows the page that
    /// later cover recovery updates.
    let id = UUID()
    /// The books of the page this wall shows, earliest finish first.
    let books: [Book]
    /// The page this wall shows, from 0, and how many pages the year has.
    let page: Int
    let pageCount: Int
    /// The series design sources the wall was prepared for (`LibraryModel.seriesSources`).
    let sources: [Int: Book]
    /// The companion designs the wall was prepared for (`LibraryModel.spineDesigns`), keyed by
    /// book ID, for wall books and their series sources.
    let designs: [Int: SpineDesignV1]
    /// The series looks the wall was prepared for (`LibraryModel.lookDesigns`), keyed by book ID.
    let looks: [Int: SpineDesignV1]
    /// The books sharing each wall book's design (`LibraryModel.seriesMates`), keyed by book ID.
    let mates: [Int: [Book]]
    /// The volume whose automatic edge style each wall book paints (`LibraryModel.edgeSources`).
    let edges: [Int: SpineEdgeSource]
    /// The app font style the shelf labels, the hint, and the spines' format icons use.
    let fontStyle: AppFontStyle
    /// The design each spine was drawn from, by book ID, for wall books and their series
    /// sources: its series look, else its companion design, in its system typeface when the
    /// face it shares lacks a glyph (`BookWallPreparation.drawnDesigns`).
    let drawn: [Int: SpineDesignV1]
    /// The series source each book's spine draws with. Other books draw their own.
    let drawsWith: [Int: Book]
    let layout: BookWallLayout
    /// The books' meshes and uploaded textures, which the renderer draws from, or `nil` for a
    /// wall without books.
    let resources: BookMetalPage?
    /// Shelf-front lettering for each book and for the resting hint.
    let labels: [Int: BookWallShelfLabel.Prepared]
    let hint: BookWallShelfLabel.Prepared?

    /// Whether this wall appears at rest in place of `shown` instead of dropping its books. Books
    /// drop for a wall's first books and a page the reader chose. Any other wall appears in place
    /// the next time the reader enters the wall (`BookWallView.wall`): a sync changes details of
    /// the same books, a new design can move books between pages, and a shrunken year's last page
    /// replaces a page it no longer has.
    func appearsInPlace(of shown: BookWallPreparedWall?) -> Bool {
        guard let shown, !shown.books.isEmpty else { return false }
        return shown.page == page || shown.page >= pageCount
    }

    /// Whether this wall waits for the reader to leave `shown`: it would appear in place, and the
    /// reader hasn't chosen another page. A chosen page never waits, even one this wall's shorter
    /// year limits to the page on screen.
    func waits(behind shown: BookWallPreparedWall, chosenPage: Int) -> Bool {
        chosenPage == shown.page && appearsInPlace(of: shown)
    }
}

/// Prepares current-year books once the library snapshot loads, without mounting the 3D scene.
///
/// A year's split into pages and its most recently shown pages are kept until the year's books,
/// designs, or font style change or a face registers, so changing pages neither measures the year
/// again nor, for a recent page, draws it again.
@MainActor @Observable
final class BookWallPreparation {
    /// What a year's pages depend on.
    private struct Input: Equatable {
        let books: [Book]
        let sources: [Int: Book]
        let designs: [Int: SpineDesignV1]
        let looks: [Int: SpineDesignV1]
        let mates: [Int: [Book]]
        let edges: [Int: SpineEdgeSource]
        let fontStyle: AppFontStyle
    }

    /// A year's books split into pages, and what the split worked out that drawing them reuses.
    private struct Year {
        let input: Input
        let pages: [Range<Int>]
        let measured: [Int: BookWallLayout.Dimensions]
        let drawn: [Int: SpineDesignV1]
        let drawsWith: [Int: Book]
        let typographies: [Int: BookWallLocalSpine.Typography]

        func books(onPage page: Int) -> [Book] {
            pages.indices.contains(page) ? Array(input.books[pages[page]]) : []
        }
    }

    /// A drawn page and the books with a cover URL whose cover it was drawn without: wall books,
    /// and series sources outside the wall whose cover sets their series-mates' colors.
    private struct DrawnPage {
        let wall: BookWallPreparedWall
        var missing: [Book]
    }

    /// Each page's meshes and textures stay in memory while the page is kept.
    private static let maximumDrawnPages = 3

    private(set) var prepared: BookWallPreparedWall?
    private(set) var completedCount = 0
    private(set) var totalCount = 0
    private(set) var failure: String?
    @ObservationIgnored private var year: Year?
    /// The current year's drawn pages, most recently shown first.
    @ObservationIgnored private var drawnPages: [DrawnPage] = []
    private let rasterizer = BookWallRasterizer()
    private let downloadFont: FontDownload?

    /// Creates a preparation that downloads faces with `downloadFont`, which tests pass in place
    /// of `GoogleFontLibrary`.
    init(downloadFont: FontDownload? = nil) {
        self.downloadFont = downloadFont
    }

    /// Prepares `books` in `fontStyle`, each drawn in its series look from `looks`, else in its
    /// series source's design when `sources` (`LibraryModel.seriesSources`) gives one, else in
    /// its companion design from `designs`, else from its cover. A shared design letters in its
    /// face only when the face can letter every book in `mates` that draws it; otherwise all of
    /// them letter it in its system typeface, as on the iPhone. The checks run here, once.
    ///
    /// Splits the books into pages when they or their designs change, and prepares `page`, or the
    /// last page when the year has fewer.
    ///
    /// A wall prepared earlier stays in `prepared` until the new one is ready, so the wall stays on
    /// screen while a page prepares. When the new wall can't be built, the earlier one stays and
    /// `failure` describes the problem.
    func prepare(
        _ books: [Book], sources: [Int: Book], designs: [Int: SpineDesignV1] = [:],
        looks: [Int: SpineDesignV1] = [:], mates: [Int: [Book]] = [:],
        edges: [Int: SpineEdgeSource] = [:], fontStyle: AppFontStyle = .serif, page: Int = 0
    ) async {
        failure = nil
        let input = Input(
            books: books, sources: sources, designs: designs, looks: looks, mates: mates,
            edges: edges, fontStyle: fontStyle)
        if year?.input == input, let year,
            let index = drawnPages.firstIndex(where: {
                $0.wall.page == Self.clamped(page, count: year.pages.count)
            })
        {
            let drawn = drawnPages.remove(at: index)
            drawnPages.insert(drawn, at: 0)
            if prepared?.id != drawn.wall.id { prepared = drawn.wall }
            // A cancelled preparation may have left covers to retry.
            await retryMissingCovers(in: drawn.wall, fontStyle: fontStyle)
            return
        }
        if year?.input != input {
            year = nil
            drawnPages = []
        }
        completedCount = 0
        // A larger year's page sizes aren't known until it is split.
        totalCount = books.count <= BookWallLayout.booksThatAlwaysFit ? books.count : 0

        // Glyph checks and layout measure lettering, so each face must be registered first.
        let faces = Array(designs.values) + looks.values
        let fonts = await Self.loadFonts(for: faces, download: downloadFont)
        // A face that registered letters the books differently, so the split and the pages drawn
        // from it no longer hold, even when this task ends here.
        if fonts.registered {
            year = nil
            drawnPages = []
        }
        guard !Task.isCancelled else { return }
        if year == nil {
            guard let split = await split(input) else { return }
            year = split
        }
        guard let year else { return }
        let shownPage = Self.clamped(page, count: year.pages.count)
        totalCount = year.books(onPage: shownPage).count
        guard var built = await build(page: shownPage, of: year) else {
            if !Task.isCancelled { failure = "A book could not be prepared. Select Retry." }
            return
        }
        // Faces a network failure skipped get one more try once everything else is ready. A
        // face that arrives letters a rebuilt wall before the wall shows, so no spine changes
        // in view; a face that fails again waits for the next preparation. A host that timed
        // out gets no retry, which would hold the wall for another request timeout. The rebuild
        // keeps the progress count. A rebuild that fails keeps the first wall and leaves no year,
        // so the next preparation splits again instead of mixing pages from two splits.
        if fonts.interruption != nil, fonts.interruption != .timedOut,
            await Self.loadFonts(for: faces, download: downloadFont).registered
        {
            self.year = nil
            drawnPages = []
            if !Task.isCancelled, let split = await split(input),
                let rebuilt = await build(
                    page: Self.clamped(page, count: split.pages.count), of: split,
                    countsProgress: false),
                // A replacement preparation may be running, and this split isn't its year.
                !Task.isCancelled
            {
                self.year = split
                built = rebuilt
            }
        }
        guard !Task.isCancelled else { return }
        drawnPages.insert(built, at: 0)
        drawnPages.removeLast(max(0, drawnPages.count - Self.maximumDrawnPages))
        prepared = built.wall
        await retryMissingCovers(in: built.wall, fontStyle: fontStyle)
    }

    /// `page` limited to the year's `count` pages, for a library that shrank under it.
    static func clamped(_ page: Int, count: Int) -> Int {
        max(0, min(page, count - 1))
    }

    /// Drops the prepared wall and its progress, so Book Wall shows its waiting dialog until the
    /// next preparation finishes. Call it when the library the wall was prepared from ends, such
    /// as the example profile, whose wall must never show as the reader's own.
    func discard() {
        prepared = nil
        year = nil
        drawnPages = []
        failure = nil
        completedCount = 0
    }

    /// Works out what each book draws in with the faces registered now, and splits the year's
    /// books into pages by it, off the main actor. Returns `nil` when the task is cancelled.
    private func split(_ input: Input) async -> Year? {
        let drawn = Self.drawnDesigns(
            of: input.books, designs: input.designs, looks: input.looks, sources: input.sources,
            mates: input.mates)
        func typography(of book: Book) -> BookWallLocalSpine.Typography {
            BookWallLocalSpine.typography(for: book, design: drawn[book.id])
        }
        var drawsWith: [Int: Book] = [:]
        var typographies: [Int: BookWallLocalSpine.Typography] = [:]
        for book in input.books {
            if let source = input.sources[book.id], source.id != book.id {
                drawsWith[book.id] = source
                typographies[book.id] = typography(of: source)
            } else if drawn[book.id] != nil {
                typographies[book.id] = typography(of: book)
            }
        }
        guard let pages = await rasterizer.pages(of: input.books, typographies: typographies),
            !Task.isCancelled
        else { return nil }
        return Year(
            input: input, pages: pages.ranges, measured: pages.measured, drawn: drawn,
            drawsWith: drawsWith, typographies: typographies)
    }

    /// Draws every book of `page` of `year` and builds what the renderer draws it from, off the
    /// main actor, adding each drawn book to `completedCount` when `countsProgress` is true.
    /// Returns `nil` when the task is cancelled or a book's spine, cover, or shelf label texture
    /// can't be made, and otherwise the page and the books whose covers it was drawn without.
    private func build(page: Int, of year: Year, countsProgress: Bool = true) async -> DrawnPage? {
        let books = year.books(onPage: page)
        let drawn = year.drawn
        let drawsWith = year.drawsWith
        let typographies = year.typographies
        let fontStyle = year.input.fontStyle
        // A source finished in another year or on another page is not on the wall, but its cover
        // sets the colors.
        let ids = Set(books.map(\.id))
        var outside: [Int: Book] = [:]
        for book in books {
            if let source = drawsWith[book.id], !ids.contains(source.id) {
                outside[source.id] = source
            }
        }
        let preparation = await ArtworkStore.shared.prefetch(
            books: books + outside.values.sorted { $0.id < $1.id }, avatarURLs: [])
        guard !Task.isCancelled else { return nil }
        // Spines letter in points at the wall's viewing scale, which its layout sets: a wider
        // wall frames from farther away. A layout grown at one scale can frame a little
        // farther, so it is laid out again at the scale it shows at, up to three more times,
        // until the two agree to within 1%.
        // A year that was split measured its books at one scale already, so it starts there.
        var scale =
            year.measured.isEmpty
            ? BookWallLayout.nominalPointsPerUnit : BookWallLayout.fullPagePointsPerUnit
        var layout = await rasterizer.layout(
            books: books, coverRatios: preparation.ratios, typographies: typographies,
            pointsPerUnit: scale, measured: year.measured)
        for _ in 0..<3 {
            let shown = BookWallScene.spinePointsPerUnit(for: layout)
            guard abs(shown - scale) > scale * 0.01, !Task.isCancelled else { break }
            scale = shown
            layout = await rasterizer.layout(
                books: books, coverRatios: preparation.ratios, typographies: typographies,
                pointsPerUnit: scale)
        }
        guard !Task.isCancelled else { return nil }
        var styles: [Int: BookWallLocalSpine.Style] = [:]
        var parts: [BookMetalPage.Book] = []
        var labels: [Int: BookWallShelfLabel.Prepared] = [:]
        var missing: [Book] = []
        for source in outside.values where !source.coverURLs.isEmpty {
            if (try? await ArtworkStore.shared.detailImage(
                for: source, maximumPixelSize: 400, allowsNetwork: false)) == nil
            {
                missing.append(source)
            }
        }
        for slot in layout.slots {
            guard !Task.isCancelled else { return nil }
            let cover = try? await ArtworkStore.shared.detailImage(
                for: slot.book, maximumPixelSize: 400, allowsNetwork: false)
            guard !Task.isCancelled else { return nil }
            if cover == nil, !slot.book.coverURLs.isEmpty { missing.append(slot.book) }
            let source = await sourceStyle(
                for: slot.book, drawsWith: drawsWith, designs: drawn, cache: &styles)
            // A texture that can't be made fails the wall, which offers Retry, rather than
            // drawing a book without its spine, cover, or shelf label.
            guard
                let made = await rasterizer.prepare(
                    slot: slot, in: layout, cover: cover, source: source,
                    design: drawn[slot.book.id],
                    edge: Self.edge(
                        of: slot.book, edges: year.input.edges, designs: year.input.designs),
                    fontStyle: fontStyle),
                !Task.isCancelled
            else { return nil }
            parts.append(made.book)
            labels[slot.book.id] = made.label
            if countsProgress { completedCount += 1 }
        }
        var resources: BookMetalPage?
        var hint: BookWallShelfLabel.Prepared?
        if !books.isEmpty {
            guard
                let made = await rasterizer.page(of: parts, layout: layout, fontStyle: fontStyle),
                !Task.isCancelled
            else { return nil }
            resources = BookMetalPage(made.contents)
            hint = made.hint
        }
        let wall = BookWallPreparedWall(
            books: books, page: page, pageCount: year.pages.count, sources: year.input.sources,
            designs: year.input.designs, looks: year.input.looks, mates: year.input.mates,
            edges: year.input.edges, fontStyle: fontStyle, drawn: drawn, drawsWith: drawsWith,
            layout: layout, resources: resources, labels: labels, hint: hint)
        return DrawnPage(wall: wall, missing: missing)
    }

    /// Downloads missing covers again after 30 seconds, as the shelf does after a failure. A
    /// recovered cover replaces the artwork in place of its book and of every wall book that
    /// draws in its series design, since the source's cover sets their colors; each slot keeps
    /// the proportions it was laid out with. A redrawn book that was drawn without a cover of its
    /// own keeps its plain board in the new colors; one drawn with a cover whose cached copy can't
    /// be read keeps its artwork. Covers that still fail wait for the next preparation pass.
    private func retryMissingCovers(in wall: BookWallPreparedWall, fontStyle: AppFontStyle)
        async
    {
        let failed = drawnPages.first { $0.wall.id == wall.id }?.missing ?? []
        let failedIDs = Set(failed.map(\.id))
        guard !failed.isEmpty, (try? await Task.sleep(for: .seconds(30))) != nil else { return }
        await ArtworkStore.shared.forgetFailures()
        _ = await ArtworkStore.shared.prefetch(books: failed, avatarURLs: [])
        var recovered = Set<Int>()
        for book in failed {
            if (try? await ArtworkStore.shared.detailImage(
                for: book, maximumPixelSize: 400, allowsNetwork: false)) != nil
            {
                recovered.insert(book.id)
            }
        }
        let redrawn = wall.layout.slots.filter { slot in
            recovered.contains(slot.book.id)
                || wall.drawsWith[slot.book.id].map { recovered.contains($0.id) } == true
        }
        var styles: [Int: BookWallLocalSpine.Style] = [:]
        // Sources outside the wall have nothing to redraw once their cover loads.
        var restored = recovered.subtracting(wall.layout.slots.map(\.book.id))
        for slot in redrawn {
            guard !Task.isCancelled, prepared?.id == wall.id else { return }
            let cover = try? await ArtworkStore.shared.detailImage(
                for: slot.book, maximumPixelSize: 400, allowsNetwork: false)
            // Only a book that was drawn without its cover may draw a plain board.
            guard cover != nil || slot.book.coverURLs.isEmpty || failedIDs.contains(slot.book.id)
            else { continue }
            let source = await sourceStyle(
                for: slot.book, drawsWith: wall.drawsWith, designs: wall.drawn, cache: &styles)
            guard
                let artwork = await rasterizer.artwork(
                    slot: slot, cover: cover, source: source, design: wall.drawn[slot.book.id],
                    edge: Self.edge(of: slot.book, edges: wall.edges, designs: wall.designs),
                    fontStyle: fontStyle),
                !Task.isCancelled, prepared?.id == wall.id
            else { continue }
            wall.resources?.replaceArtwork(of: slot.book.id, with: artwork)
            restored.insert(slot.book.id)
        }
        guard prepared?.id == wall.id else { return }
        guard let index = drawnPages.firstIndex(where: { $0.wall.id == wall.id }) else { return }
        drawnPages[index].missing
            .removeAll { recovered.contains($0.id) && restored.contains($0.id) }
    }
}

extension BookWallPreparation {
    /// How `book`'s cover edge picks its style: the volume whose automatic style it paints, from
    /// `edges`, and the reader's pick on its own design in `designs`, never its series look's or
    /// source's, as on the iPhone and Mac.
    nonisolated static func edge(
        of book: Book, edges: [Int: SpineEdgeSource], designs: [Int: SpineDesignV1]
    ) -> BookWallRasterizer.Edge {
        BookWallRasterizer.Edge(source: edges[book.id], choice: designs[book.id]?.edgeStyleChoice)
    }

    /// The design each of `books` and their series sources draws, by book ID: its series look
    /// from `looks`, else its companion design from `designs`. A book with a series source in
    /// `sources` draws the source's entry.
    ///
    /// A shared design, a look or a source's design, letters in its face only when the face can
    /// letter every book in `mates` that draws it (`canLetter(_:in:)`), including books outside
    /// the wall. Otherwise every one of them draws it in its system typeface
    /// (`SpineDesignV1.inSystemTypeface`), so a series keeps one font, as on the iPhone.
    /// Register the faces (`loadFonts(for:)`) before calling this.
    static func drawnDesigns(
        of books: [Book], designs: [Int: SpineDesignV1], looks: [Int: SpineDesignV1],
        sources: [Int: Book] = [:], mates: [Int: [Book]] = [:]
    ) -> [Int: SpineDesignV1] {
        var drawn = designs
        // Each group's books share one mates list, so its glyph check runs once.
        var letters: [Int: Bool] = [:]
        func lettersAll(_ mates: [Book], in design: SpineDesignV1) -> Bool {
            guard let first = mates.first?.id else { return true }
            if let known = letters[first] { return known }
            let typography = BookWallLocalSpine.typography(for: mates[0], design: design)
            let known = mates.allSatisfy { canLetter($0, in: typography) }
            letters[first] = known
            return known
        }
        for book in books {
            if let look = looks[book.id] {
                let mates = mates[book.id] ?? [book]
                drawn[book.id] = lettersAll(mates, in: look) ? look : look.inSystemTypeface
            } else if let source = sources[book.id], let design = designs[source.id],
                !lettersAll(mates[book.id] ?? [book, source], in: design)
            {
                drawn[source.id] = design.inSystemTypeface
            }
        }
        return drawn
    }

    /// Whether a spine in `typography` can letter `book`: false only when its face is registered
    /// (`BookWallLocalSpine.Typography.loadedFont(size:)`) and lacks a glyph of the book's title
    /// and author, in capitals when `typography` draws in capitals. A face that isn't registered
    /// passes, since the spine letters in the system face, as the iPhone companion's check does.
    static func canLetter(_ book: Book, in typography: BookWallLocalSpine.Typography) -> Bool {
        guard let face = typography.loadedFont(size: 12) else { return true }
        return SeriesDesigns.canLetter(book, font: face as CTFont, uppercase: typography.uppercase)
    }

    /// The style `book` draws with when `drawsWith` gives it a series source: the source's,
    /// from the source's companion design or else its own cover. `nil` for a book that draws
    /// its own.
    fileprivate func sourceStyle(
        for book: Book, drawsWith: [Int: Book], designs: [Int: SpineDesignV1],
        cache: inout [Int: BookWallLocalSpine.Style]
    ) async -> BookWallLocalSpine.Style? {
        guard let source = drawsWith[book.id] else { return nil }
        if let style = cache[source.id] { return style }
        let cover = try? await ArtworkStore.shared.detailImage(
            for: source, maximumPixelSize: 400, allowsNetwork: false)
        let style = await rasterizer.style(for: source, cover: cover, design: designs[source.id])
        cache[source.id] = style
        return style
    }

    /// The Google Fonts family and weight to download for the face `design` draws in
    /// (`BookWallLocalSpine.typography(for:design:)`), or `nil` for a design without a PostScript
    /// name, one without a family whose face isn't blocked, or one whose blocked face has no
    /// downloadable stand-in.
    ///
    /// A blocked family is never downloaded. A slanted one, such as Dancing Script, loads its
    /// upright stand-in (`SpineFontPolicy.standInFamily(for:)`) at the design's weight, as the
    /// iPhone companion does. An italic face of an allowed family loads the family's upright
    /// face, which `SpineFontPolicy.allowedFontName(_:)` names.
    nonisolated static func fontRequest(for design: SpineDesignV1) -> (family: String, weight: Int)?
    {
        guard let name = design.fontPostScriptName else { return nil }
        if let family = design.fontFamily, SpineFontPolicy.allows(family) {
            return (family, design.instanceWeight ?? design.weight)
        }
        return SpineFontPolicy.standInFamily(for: name).map { ($0, design.weight) }
    }

    /// Downloads and registers one Google Fonts face by family and weight. Without
    /// `allowsNetwork`, it registers only a face cached on disk and throws otherwise.
    typealias FontDownload =
        @MainActor (_ family: String, _ weight: Int, _ allowsNetwork: Bool) async throws -> Void

    /// Whether `loadFonts(for:download:)` registered a face, and the network failure, if any,
    /// that stopped it before it tried every face.
    struct FontLoad: Equatable {
        var registered = false
        var interruption: URLError.Code?
    }

    /// Downloads and registers each design's Google Fonts face once per family and weight.
    /// A book whose face does not load uses the system face for its design's typeface and
    /// weight. A network failure stops further downloads, so an unreachable host delays the
    /// wall by at most one request timeout per call; the remaining faces still register from
    /// the disk cache.
    ///
    /// The design's own face counts as registered by its recorded name, or once this process
    /// downloaded its family at its weight (`GoogleFontLibrary.downloadedName`), whose file can
    /// name the face otherwise. A family's registered Regular face, for example, does not stand
    /// in for its Bold. A stand-in family counts as registered with any face, since each one
    /// ships a single weight (`SpineFontPolicy.standInFamilies`).
    /// Tests pass `download` in place of `GoogleFontLibrary`.
    static func loadFonts(
        for designs: some Sequence<SpineDesignV1>,
        download: FontDownload? = nil
    ) async -> FontLoad {
        var load = FontLoad()
        var requested = Set<String>()
        var allowsNetwork = true
        for design in designs {
            guard let name = design.fontPostScriptName, let request = fontRequest(for: design)
            else { continue }
            let (family, weight) = request
            let registered =
                SpineFontPolicy.standInFamily(for: name) == nil
                ? SpineFontPolicy.uprightName(name).flatMap { UIFont(name: $0, size: 12) } != nil
                    || GoogleFontLibrary.downloadedName(family: family, weight: weight) != nil
                : GoogleFontLibrary.registeredFace(family: family, nearest: weight) != nil
            guard !registered else { continue }
            guard requested.insert("\(family):\(weight)").inserted else { continue }
            guard !Task.isCancelled else { return load }
            do {
                if let download {
                    try await download(family, weight, allowsNetwork)
                } else {
                    _ = try await GoogleFontLibrary.shared.download(
                        family: family, weight: weight, allowsNetwork: allowsNetwork)
                }
                load.registered = true
            } catch let error as URLError where allowsNetwork {
                load.interruption = error.code
                allowsNetwork = false
            } catch {
                continue
            }
        }
        return load
    }
}

/// Draws cover-derived spine and board artwork away from the UI actor.
actor BookWallRasterizer {
    struct Images: Sendable {
        let style: BookWallLocalSpine.Style
        /// The lettered cloth spine with the cover's fold.
        let spine: CGImage?
        /// `spine`'s mip chain, which is uploaded as its texture.
        let spineMips: BookWallSpineTexture.Mips?
        let cover: CGImage?
        let label: CGImage?
    }

    /// Lays out the wall and measures its lettering here, off the main actor.
    func layout(
        books: [Book], coverRatios: [Int: Double],
        typographies: [Int: BookWallLocalSpine.Typography], pointsPerUnit: Float,
        measured: [Int: BookWallLayout.Dimensions] = [:]
    ) -> BookWallLayout {
        let measurement = PerformanceDiagnostics.begin("BookWallLayout")
        defer { measurement.end() }
        // Sizes measured at another scale don't apply.
        return BookWallLayout(
            books: books, coverRatios: coverRatios, typographies: typographies,
            pointsPerUnit: pointsPerUnit,
            measured: pointsPerUnit == BookWallLayout.fullPagePointsPerUnit ? measured : [:])
    }

    /// Splits a year's books into pages here, off the main actor. Returns `nil` when the task is
    /// cancelled.
    func pages(
        of books: [Book], typographies: [Int: BookWallLocalSpine.Typography]
    ) -> (ranges: [Range<Int>], measured: [Int: BookWallLayout.Dimensions])? {
        let measurement = PerformanceDiagnostics.begin("BookWallPages")
        defer { measurement.end() }
        return BookWallLayout.pages(of: books, typographies: typographies)
    }

    func style(for book: Book, cover: CGImage?, design: SpineDesignV1?)
        -> BookWallLocalSpine.Style
    {
        BookWallLocalSpine.style(for: book, cover: cover, design: design)
    }

    /// How a book's cover edge picks its style (`BookWallPreparation.edge(of:edges:designs:)`).
    struct Edge: Sendable {
        var source: SpineEdgeSource?
        var choice: SpineEdgeStyle?
    }

    /// Draws `slot`'s spine, board, and shelf label in `source`, the series source's style,
    /// when the book has one, else in its companion `design` or its cover's colors, with its
    /// cover edge painted as `edge` picks. A book drawn in another book's style keeps its own
    /// cover on its board and its own cover's fold onto the spine and board; its bands follow
    /// its own thickness.
    func render(
        slot: BookWallLayout.Slot, cover: CGImage?, source: BookWallLocalSpine.Style?,
        design: SpineDesignV1?, edge picking: Edge = Edge(), fontStyle: AppFontStyle
    ) -> Images {
        var style =
            source ?? BookWallLocalSpine.style(for: slot.book, cover: cover, design: design)
        style.edgeSource = picking.source
        style.edgeStyle = picking.choice
        let foldColors = cover.map(BookWallLocalSpine.edgeColors(of:)) ?? []
        let board = cover.flatMap {
            BookWallCoverTexture.make(
                image: $0, slot: slot, cloth: style.background, edgeColors: foldColors)
        }
        let label = BookWallShelfLabel.make(
            "\(slot.book.title) · \(slot.book.author)", book: slot.book, style: fontStyle)
        let spine = BookWallSpineTexture.make(for: slot, style: style, fontStyle: fontStyle)
            .flatMap {
                BookWallSpineTexture.filled(
                    $0, book: slot.book, cloth: style.background, edgeColors: foldColors,
                    edge: style.edgePaint(
                        book: slot.book, lettering: slot.lettering,
                        length: CGFloat(slot.spineWallWidth) * CGFloat(slot.pointsPerUnit)))
            }
        return Images(
            style: style, spine: spine, spineMips: spine.flatMap(BookWallSpineTexture.Mips.init),
            cover: board, label: label)
    }

    /// Draws `slot` as `render` does and uploads its spine and board for the renderer. Returns
    /// `nil` when a texture can't be made.
    func artwork(
        slot: BookWallLayout.Slot, cover: CGImage?, source: BookWallLocalSpine.Style?,
        design: SpineDesignV1?, edge: Edge = Edge(), fontStyle: AppFontStyle
    ) -> BookMetalPage.Artwork? {
        Self.artwork(
            of: render(
                slot: slot, cover: cover, source: source, design: design, edge: edge,
                fontStyle: fontStyle),
            for: slot)
    }

    private static func artwork(of images: Images, for slot: BookWallLayout.Slot)
        -> BookMetalPage.Artwork?
    {
        images.spineMips.flatMap {
            BookMetalPage.Artwork(slot: slot, style: images.style, spine: $0, cover: images.cover)
        }
    }

    /// Draws `slot` as `render` does and builds what the renderer draws the book from: its
    /// mesh, its uploaded spine and board, where it rests in `layout`, and its uploaded shelf
    /// label. Returns `nil` when the spine or label can't be drawn or a texture can't be made.
    func prepare(
        slot: BookWallLayout.Slot, in layout: BookWallLayout, cover: CGImage?,
        source: BookWallLocalSpine.Style?, design: SpineDesignV1?, edge: Edge = Edge(),
        fontStyle: AppFontStyle
    ) -> (book: BookMetalPage.Book, label: BookWallShelfLabel.Prepared)? {
        let images = render(
            slot: slot, cover: cover, source: source, design: design, edge: edge,
            fontStyle: fontStyle)
        guard let artwork = Self.artwork(of: images, for: slot),
            let label = images.label.flatMap(BookWallShelfLabel.Prepared.init)
        else { return nil }
        return (BookMetalPage.Book(slot: slot, artwork: artwork, in: layout), label)
    }

    /// Joins a page's `books`, in the order `layout` drops them, into the buffers the renderer
    /// draws from, and letters the resting hint. Returns `nil` when Metal can't make a buffer
    /// or the hint can't be drawn or uploaded.
    func page(of books: [BookMetalPage.Book], layout: BookWallLayout, fontStyle: AppFontStyle)
        -> (contents: BookMetalPage.Contents, hint: BookWallShelfLabel.Prepared)?
    {
        guard let contents = BookMetalPage.Contents(books: books, layout: layout),
            let hint =
                BookWallShelfLabel.make(
                    "Choose a spine to open its book.", style: fontStyle
                )
                .flatMap(BookWallShelfLabel.Prepared.init)
        else { return nil }
        return (contents, hint)
    }
}
