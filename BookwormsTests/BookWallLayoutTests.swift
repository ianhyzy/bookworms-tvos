import Metal
import RealityKit
import SwiftUI
import XCTest

@testable import Bookworms

final class BookWallLayoutTests: XCTestCase {
    func testEveryBookGetsOneStableSlotWithinItsColumn() {
        let books = (1...57)
            .map { id in
                Book(id: id, title: "Book \(id)", author: "Author", pages: 120 + id * 8)
            }
        let layout = BookWallLayout(books: books)
        XCTAssertEqual(layout.columns, 4)
        XCTAssertEqual(Set(layout.slots.map { $0.book.id }), Set(books.map(\.id)))
        XCTAssertEqual(layout.slots.count, books.count)
        for column in 0..<layout.columns {
            let slots = layout.slots.filter { $0.column == column }.sorted { $0.row < $1.row }
            for (lower, upper) in zip(slots, slots.dropFirst()) {
                XCTAssertEqual(
                    lower.restingY + lower.collisionThickness / 2,
                    upper.restingY - upper.collisionThickness / 2,
                    accuracy: 0.0001)
            }
            XCTAssertLessThanOrEqual(
                slots.last.map { $0.restingY + $0.collisionThickness / 2 } ?? 0,
                layout.floorY + layout.stackHeight + 0.0001)
            XCTAssertEqual(
                slots.first.map { $0.restingY - $0.collisionThickness / 2 } ?? 0,
                layout.floorY, accuracy: 0.0001)
        }
        XCTAssertEqual(
            layout.slots.map { $0.book.id }, BookWallLayout(books: books).slots.map { $0.book.id })
    }

    func testColumnCountFollowsBookCount() {
        func columns(_ count: Int) -> Int {
            BookWallLayout(
                books: (1...count).map { Book(id: $0, title: "Book \($0)", author: "Author") }
            )
            .columns
        }
        XCTAssertEqual(columns(8), 3)
        XCTAssertEqual(columns(30), 3)
        XCTAssertEqual(columns(31), 4)
        XCTAssertEqual(columns(40), 4)
        XCTAssertEqual(columns(57), 4)
    }

    func testThickBooksKeepThreeColumnsOnlyWhileTheirStacksFit() {
        // Long titles need thick spines, so 30 of them stack past the tallest room in three
        // columns, and a fourth keeps their lettering.
        let books = (1...30)
            .map { id in
                Book(
                    id: id, title: "A Very Long Title of a Very Long Book Number \(id)",
                    author: "Author", pages: 1_400)
            }
        XCTAssertEqual(BookWallLayout(books: Array(books.prefix(8))).columns, 3)
        XCTAssertEqual(BookWallLayout(books: books).columns, 4)
    }

    func testStacksGrowToKeepFullBookThickness() {
        func wall(_ count: Int, pages: Int = 300) -> BookWallLayout {
            BookWallLayout(
                books: (1...count)
                    .map { Book(id: $0, title: "Book \($0)", author: "Author", pages: pages) })
        }
        XCTAssertEqual(wall(8).stackHeight, BookWallLayout.shortStackHeight)
        XCTAssertEqual(wall(8).floorY, -4.5)
        let crowded = wall(40, pages: 700)
        XCTAssertGreaterThan(crowded.stackHeight, BookWallLayout.shortStackHeight)
        XCTAssertLessThanOrEqual(crowded.stackHeight, BookWallLayout.maximumStackHeight)
        XCTAssertEqual(crowded.floorY + crowded.stackHeight / 2, BookWallLayout.stackCenterY)
    }

    func testLongBookKeepsThickSpineOnCrowdedWall() throws {
        // A 40-book wall of short 1-line titles plus a 1,098-page doorstopper (like Infinite
        // Jest): minimum text thicknesses sum below `shortStackHeight` (8.5), while full page-
        // count thicknesses exceed it. The wall must grow past 8.5 (or paginate) so the
        // doorstopper keeps its exact full `spineThickness` with zero squeeze.
        var books: [Book] = [
            Book(id: 1, title: "Infinite Jest", author: "David Foster Wallace", pages: 1_098),
            Book(id: 2, title: "The Truth", author: "Terry Pratchett", pages: 320),
        ]
        for id in 3...40 {
            books.append(
                Book(id: id, title: "Book \(id)", author: "Author", pages: 600))
        }
        let pages = try XCTUnwrap(BookWallLayout.pages(of: books))
        let pageOne = Array(books[try XCTUnwrap(pages.ranges.first)])
        let layout = BookWallLayout(
            books: pageOne, pointsPerUnit: BookWallLayout.fullPagePointsPerUnit,
            measured: pages.measured)
        let doorstopper = try XCTUnwrap(layout.slots.first { $0.book.id == 1 })
        let expected = BookWallLayout.dimensions(
            for: doorstopper.book,
            typography: BookWallLocalSpine.typography(for: doorstopper.book, design: nil),
            pointsPerUnit: BookWallLayout.fullPagePointsPerUnit)
        XCTAssertGreaterThan(layout.stackHeight, BookWallLayout.shortStackHeight)
        XCTAssertEqual(doorstopper.spineThickness, expected.spineThickness, accuracy: 0.001)
    }

    // MARK: - Pages

    /// A year of `count` invented books whose titles and page counts vary, in finish order.
    private func invented(_ count: Int) -> [Book] {
        let words = [
            "Night", "Orchard", "River", "Glass", "House", "Winter", "Stone", "Garden", "Silent",
            "Empire", "Crown", "Shadow",
        ]
        return (1...count)
            .map { index in
                Book(
                    id: index,
                    title: (0..<(1 + index * 7 % 6))
                        .map { words[(index * 5 + $0 * 3) % words.count] }
                        .joined(separator: " "),
                    author: "Author \(index)", pages: 150 + index * 97 % 901)
            }
    }

    func testPagesKeepEveryBookOnceInFinishOrder() throws {
        let books = invented(400)
        let pages = try XCTUnwrap(BookWallLayout.pages(of: books))
        XCTAssertGreaterThan(pages.ranges.count, 1)
        XCTAssertEqual(pages.ranges.first?.lowerBound, 0)
        XCTAssertEqual(pages.ranges.last?.upperBound, books.count)
        for (page, next) in zip(pages.ranges, pages.ranges.dropFirst()) {
            XCTAssertEqual(page.upperBound, next.lowerBound, "A book was lost or repeated")
        }
        XCTAssertEqual(pages.measured.count, books.count, "Each book is measured once")
    }

    func testAYearThatFitsHasOnePageAndNoneWhenEmpty() throws {
        for count in [1, 8, BookWallLayout.booksThatAlwaysFit] {
            let books = invented(count)
            let pages = try XCTUnwrap(BookWallLayout.pages(of: books))
            XCTAssertEqual(pages.ranges, [0..<count])
            XCTAssertTrue(pages.measured.isEmpty, "A year this small measures nothing")
        }
        XCTAssertEqual(BookWallLayout.pages(of: [])?.ranges, [])
    }

    func testTheThickestBooksStillFitTheYearThatAlwaysFits() throws {
        // The theoretical ceiling per book is `maximumPageThickness` * 1.25 + covering (1.637).
        // Verify that `booksThatAlwaysFit` (28) fits cleanly under `maximumStackHeight` even at
        // that ceiling, while 4 columns of 8 such books (32) would exceed it.
        let worstBook =
            BookWallLayout.maximumPageThickness * 1.25
            + BookWallLayout.coverWrapThickness * 2
        XCTAssertLessThanOrEqual(
            Float(BookWallLayout.booksThatAlwaysFit / BookWallLayout.maximumColumns) * worstBook,
            BookWallLayout.maximumStackHeight)
        XCTAssertGreaterThan(
            Float(BookWallLayout.booksThatAlwaysFit / BookWallLayout.maximumColumns + 1)
                * worstBook,
            BookWallLayout.maximumStackHeight)

        let fit = (1...BookWallLayout.booksThatAlwaysFit)
            .map { id in
                Book(
                    id: id, title: String(repeating: "Extraordinary ", count: 12),
                    author: "Author", pages: 1_400)
            }
        let layout = BookWallLayout(books: fit, pointsPerUnit: BookWallLayout.fullPagePointsPerUnit)
        XCTAssertLessThanOrEqual(layout.stackHeight, BookWallLayout.maximumStackHeight)
        for slot in layout.slots {
            let needs = BookWallLayout.dimensions(
                for: slot.book,
                typography: BookWallLocalSpine.typography(for: slot.book, design: nil),
                pointsPerUnit: BookWallLayout.fullPagePointsPerUnit)
            XCTAssertGreaterThanOrEqual(slot.spineThickness, needs.spineThickness - 0.001)
        }
        // Adding enough thick books overflows cleanly onto a second page.
        let overflow = (1...(BookWallLayout.booksThatAlwaysFit + 12))
            .map { id in
                Book(
                    id: id, title: String(repeating: "Extraordinary ", count: 12),
                    author: "Author", pages: 1_400)
            }
        let pages = try XCTUnwrap(BookWallLayout.pages(of: overflow))
        XCTAssertGreaterThan(pages.ranges.count, 1)
        XCTAssertGreaterThanOrEqual(
            pages.ranges.first?.count ?? 0, BookWallLayout.booksThatAlwaysFit)
    }

    /// Every page letters without a squeeze at the scale it shows at, in four columns of book-
    /// shaped spines. A failure here means `fullPagePointsPerUnit` is too large.
    @MainActor
    func testEveryPageFitsItsLetteringAtTheScaleItShowsAt() throws {
        let books = invented(400)
        let pages = try XCTUnwrap(BookWallLayout.pages(of: books))
        for range in pages.ranges {
            let page = Array(books[range])
            var layout = BookWallLayout(
                books: page, pointsPerUnit: BookWallLayout.fullPagePointsPerUnit,
                measured: pages.measured)
            for _ in 0..<3 {
                layout = BookWallLayout(
                    books: page, pointsPerUnit: BookWallScene.spinePointsPerUnit(for: layout))
            }
            XCTAssertGreaterThanOrEqual(
                layout.pointsPerUnit, BookWallLayout.fullPagePointsPerUnit, "Page \(range)")
            XCTAssertLessThanOrEqual(layout.stackHeight, BookWallLayout.maximumStackHeight)
            if range != pages.ranges.last { XCTAssertEqual(layout.columns, 4) }
            for slot in layout.slots {
                let needs = BookWallLayout.dimensions(
                    for: slot.book,
                    typography: BookWallLocalSpine.typography(for: slot.book, design: nil),
                    pointsPerUnit: layout.pointsPerUnit)
                XCTAssertGreaterThanOrEqual(
                    slot.spineThickness, needs.spineThickness - 0.001,
                    "\(slot.book.title) lost thickness on page \(range)")
                XCTAssertGreaterThanOrEqual(
                    slot.spineThickness, needs.textThickness - 0.001,
                    "\(slot.book.title) is squeezed on page \(range)")
                XCTAssertGreaterThanOrEqual(slot.bookHeight, slot.spineThickness * 3)
            }
        }
    }

    func testMeasuredSizesLayOutLikeMeasuringAgain() throws {
        let books = invented(48)
        let scale = BookWallLayout.fullPagePointsPerUnit
        let measured = Dictionary(
            uniqueKeysWithValues: books.map { book in
                (
                    book.id,
                    BookWallLayout.dimensions(
                        for: book,
                        typography: BookWallLocalSpine.typography(for: book, design: nil),
                        pointsPerUnit: scale)
                )
            })
        let reused = BookWallLayout(books: books, pointsPerUnit: scale, measured: measured)
        let fresh = BookWallLayout(books: books, pointsPerUnit: scale)
        XCTAssertEqual(reused.slots.map(\.restingY), fresh.slots.map(\.restingY))
        XCTAssertEqual(reused.slots.map(\.bookHeight), fresh.slots.map(\.bookHeight))
    }

    @MainActor func testPageClampsToTheYearsPages() {
        XCTAssertEqual(BookWallPreparation.clamped(0, count: 3), 0)
        XCTAssertEqual(BookWallPreparation.clamped(2, count: 3), 2)
        XCTAssertEqual(BookWallPreparation.clamped(7, count: 3), 2, "A shrunk library")
        XCTAssertEqual(BookWallPreparation.clamped(4, count: 0), 0, "An empty year")
    }

    /// A year of thick books, so few fill two pages and the test draws little.
    private func twoPageYear() -> [Book] {
        (1...(BookWallLayout.booksThatAlwaysFit + 12))
            .map { id in
                Book(
                    id: id, title: String(repeating: "Extraordinary ", count: 12),
                    author: "Author", pages: 1_400)
            }
    }

    @MainActor
    func testPreparationReusesPagesAndClampsWhenTheLibraryShrinks() async throws {
        let preparation = BookWallPreparation()
        let books = twoPageYear()
        let split = try XCTUnwrap(BookWallLayout.pages(of: books))
        XCTAssertEqual(split.ranges.count, 2)
        let firstRange = split.ranges[0]
        let secondRange = split.ranges[1]

        await preparation.prepare(books, sources: [:], page: 1)
        let second = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(second.page, 1)
        XCTAssertEqual(second.pageCount, 2)
        XCTAssertEqual(second.books, Array(books[secondRange]))
        XCTAssertEqual(
            preparation.totalCount, secondRange.count, "Progress counts the page, not the year")
        XCTAssertNotNil(second.resources, "The page's meshes and textures are ready to draw")
        XCTAssertEqual(Set(second.labels.keys), Set(second.books.map(\.id)))

        await preparation.prepare(books, sources: [:], page: 0)
        let first = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(first.books, Array(books[firstRange]))
        await preparation.prepare(books, sources: [:], page: 1)
        XCTAssertEqual(preparation.prepared?.id, second.id, "A recent page isn't drawn again")

        // A sync removes the second page's books, and the page the reader chose is gone.
        await preparation.prepare(Array(books.prefix(4)), sources: [:], page: 1)
        let shrunk = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(shrunk.page, 0)
        XCTAssertEqual(shrunk.pageCount, 1)
        XCTAssertEqual(shrunk.books, Array(books.prefix(4)))

        // The library empties, and the wall shows no page at all.
        await preparation.prepare([], sources: [:], page: 3)
        XCTAssertEqual(preparation.prepared?.books, [])
        XCTAssertEqual(preparation.prepared?.pageCount, 0)
    }

    @MainActor
    func testPreparationKeepsABoundedNumberOfDrawnPages() async throws {
        let preparation = BookWallPreparation()
        let books = (1...160)
            .map { id in
                Book(
                    id: id, title: String(repeating: "Extraordinary ", count: 12),
                    author: "Author", pages: 1_400)
            }
        let split = try XCTUnwrap(BookWallLayout.pages(of: books))
        XCTAssertGreaterThanOrEqual(split.ranges.count, 5)
        let lastIndex = split.ranges.count - 1
        await preparation.prepare(books, sources: [:], page: lastIndex)
        let oldest = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(oldest.pageCount, split.ranges.count)
        XCTAssertEqual(oldest.books.count, split.ranges[lastIndex].count)
        for page in 0..<3 {
            await preparation.prepare(books, sources: [:], page: page)
        }
        await preparation.prepare(books, sources: [:], page: lastIndex)
        XCTAssertNotEqual(preparation.prepared?.id, oldest.id, "The oldest page was let go")
    }

    @MainActor
    func testAFaceThatRegistersDropsThePagesOfTheOldSplit() async throws {
        let books = twoPageYear()
        // A fictional face that no test host registers.
        let design = SpineDesignV1(
            version: 1, accountID: "account", bookID: books[0].id,
            workItemHash: String(repeating: "a", count: 64),
            coverHash: String(repeating: "b", count: 64), generatorVersion: "ios-pcc-v2",
            generatedAt: Date(timeIntervalSince1970: 1_000_000), backgroundHex: "#1F3A5A",
            foregroundHex: "#F4EEE2", accentHex: "#D8CBB0", typeface: "serif", weight: 700,
            uppercase: true, fontFamily: "Fictional Serif",
            fontPostScriptName: "FictionalSerif-Bold")
        var outcomes: [() throws -> Void] = []
        let preparation = BookWallPreparation { _, _, _ in try outcomes.removeFirst()() }
        func prepare(page: Int, _ steps: [() throws -> Void]) async {
            outcomes = steps
            await preparation.prepare(
                books, sources: [:], designs: [books[0].id: design], page: page)
        }
        let offline: () throws -> Void = { throw URLError(.notConnectedToInternet) }
        let registers: () throws -> Void = {}

        await prepare(page: 0, [offline, offline])
        let first = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(first.page, 0)

        // The face registers on the retry, while another page prepares.
        await prepare(page: 1, [offline, registers])
        XCTAssertEqual(preparation.prepared?.page, 1)
        await prepare(page: 0, [registers, registers])
        let redrawn = try XCTUnwrap(preparation.prepared)
        XCTAssertEqual(redrawn.page, 0)
        XCTAssertNotEqual(redrawn.id, first.id, "A page of the old split came back")

        // The face registers and the task ends before the split does.
        outcomes = [{ withUnsafeCurrentTask { $0?.cancel() } }]
        let cancelled = Task {
            await preparation.prepare(
                books, sources: [:], designs: [books[0].id: design], page: 1)
        }
        await cancelled.value
        XCTAssertEqual(preparation.prepared?.id, redrawn.id, "The shown wall stays")
        await prepare(page: 0, [registers, registers])
        XCTAssertNotEqual(preparation.prepared?.id, redrawn.id, "The next pass splits again")
    }

    @MainActor
    func testACancelledPreparationLeavesTheShownPage() async throws {
        let preparation = BookWallPreparation()
        let books = twoPageYear()
        await preparation.prepare(books, sources: [:], page: 1)
        let shown = try XCTUnwrap(preparation.prepared)
        let task = Task { await preparation.prepare(books, sources: [:], page: 0) }
        task.cancel()
        await task.value
        XCTAssertEqual(preparation.prepared?.id, shown.id)
        XCTAssertNil(preparation.failure)
    }

    func testWideBooksLeaveClearanceBetweenColumns() throws {
        let books = (1...8)
            .map { id in
                Book(
                    id: id, title: String(repeating: "Extraordinary", count: id == 1 ? 12 : 1),
                    author: "Author", pages: 400)
            }
        let layout = BookWallLayout(books: books)
        let widest = try XCTUnwrap(layout.slots.map(\.bookHeight).max())
        XCTAssertGreaterThan(widest, BookWallLayout.minimumLaneWidth)
        let firstRow = layout.slots.filter { $0.row == 0 }.sorted { $0.column < $1.column }
        for (left, right) in zip(firstRow, firstRow.dropFirst()) {
            let edgeGap = right.x - right.bookHeight / 2 - (left.x + left.bookHeight / 2)
            XCTAssertGreaterThanOrEqual(edgeGap, 0.24 - 0.0001)
        }
    }

    @MainActor func testStackedBooksTurnAFewDegreesInsideTheirColumns() {
        let books = (1...57)
            .map { id in
                Book(id: id, title: "Book \(id)", author: "Author", pages: 120 + id * 23)
            }
        let layout = BookWallLayout(books: books)
        let front = (layout.slots.map(\.coverWidth).max() ?? 0) / 2
        var largest: Float = 0
        for slot in layout.slots {
            let pose = BookWallScene.restingTransform(for: slot, in: layout)
            // Level on the book below: turned about the vertical only.
            XCTAssertEqual(pose.rotation.act([0, 1, 0]).y, 1, accuracy: 1e-5)
            let turn = abs(pose.rotation.angle)
            XCTAssertLessThanOrEqual(turn, BookWallScene.maximumStackTurn + 1e-5)
            largest = max(largest, turn)
            XCTAssertEqual(pose.translation.y, slot.restingY, accuracy: 1e-5)
            // The spine's middle stays on the front plane.
            let spine = pose.translation + pose.rotation.act([0, 0, slot.coverWidth / 2])
            XCTAssertEqual(spine.z, front, accuracy: 1e-4)
            // Every corner stays inside the column, so no book meets the next column's.
            for x in [-slot.bookHeight / 2, slot.bookHeight / 2] {
                for z in [-slot.coverWidth / 2, slot.coverWidth / 2] {
                    let corner = pose.translation + pose.rotation.act([x, 0, z])
                    XCTAssertGreaterThanOrEqual(corner.x, slot.x - slot.laneWidth / 2 - 1e-4)
                    XCTAssertLessThanOrEqual(corner.x, slot.x + slot.laneWidth / 2 + 1e-4)
                }
            }
        }
        // Some spines face visibly left or right, by more than 2 degrees.
        XCTAssertGreaterThan(largest, 0.035)
    }

    @MainActor func testFlightPullsATurnedBookOutTheWayItsSpineFaces() {
        let resting = Transform(
            scale: .one, rotation: simd_quatf(angle: 0.07, axis: [0, 1, 0]),
            translation: [1, 2, 0.5])
        let clear = BookWallScene.pulledOut(resting, toDepth: 3.9)
        let moved = clear.translation - resting.translation
        XCTAssertEqual(clear.translation.z, 3.9, accuracy: 1e-5)
        XCTAssertEqual(moved.y, 0, accuracy: 1e-6)
        XCTAssertEqual(moved.x, moved.z * tan(0.07), accuracy: 1e-5)
        XCTAssertEqual(clear.rotation, resting.rotation)
    }

    func testPageEdgesWearAsTheIPhoneWearsThem() {
        let accent = StyleColor(red: 0.8, green: 0.1, blue: 0.1)
        let now = try! Date("2026-11-01T12:00:00Z", strategy: .iso8601)
        func edges(finished: [String]?, rating: Double? = nil) -> StyleColor {
            BookWallPageEdges.color(
                of: Book(
                    id: 1, title: "", author: "", finished: finished?.first,
                    finishedDates: finished, rating: rating),
                accent: accent, now: now)
        }
        XCTAssertEqual(edges(finished: nil), BookWallPageEdges.fresh)
        XCTAssertEqual(edges(finished: ["2026-10-30"]), BookWallPageEdges.fresh)
        // The first finish sets the age: fully aged after 15 years, however recent a reread.
        XCTAssertEqual(edges(finished: ["2026-01-02", "2001-05-01"]), BookWallPageEdges.aged)
        // Ages run as a square root, in eighths: 3.75 years is halfway.
        let half = edges(finished: ["2023-02-01"])
        XCTAssertEqual(
            half.green,
            BookWallPageEdges.fresh.green
                + (BookWallPageEdges.aged.green - BookWallPageEdges.fresh.green) * 0.5,
            accuracy: 1e-9)
        // Five-star books are sprayed in the accent, whatever their age.
        XCTAssertEqual(
            edges(finished: ["2001-05-01"], rating: 5),
            accent.mixed(with: BookWallPageEdges.fresh, 0.12))
        // A style without a design accent mixes its lettering toward its cloth.
        let style = BookWallLocalSpine.style(
            for: Book(id: 2, title: "", author: ""), samples: [])
        XCTAssertEqual(style.accent, style.foreground.mixed(with: style.background, 0.45))
    }

    func testLongBookHasAThickerSpineWithoutCrowdingShortBooks() throws {
        let books = (1...8)
            .map { id in
                Book(
                    id: id, title: "Book \(id)", author: "Author",
                    pages: id == 5 ? 1_100 : 450)
            }
        let slots = BookWallLayout(books: books).slots
        let ordinary = try XCTUnwrap(slots.first { $0.book.id == 1 })
        let long = try XCTUnwrap(slots.first { $0.book.id == 5 })
        // Per-book variety keeps size loosely tied to page count.
        XCTAssertGreaterThan(long.spineThickness, ordinary.spineThickness * 1.5)
        XCTAssertGreaterThanOrEqual(ordinary.spineThickness, BookWallLayout.minimumSpineThickness)
        // At least 6:1, except where the length cap stops a thick book first.
        for slot in slots {
            XCTAssertGreaterThanOrEqual(
                slot.bookHeight,
                min(
                    BookWallLayout.maximumBookLength,
                    slot.spineThickness * BookWallLayout.minimumLengthToThickness) - 0.0001)
        }
        XCTAssertGreaterThanOrEqual(long.bookHeight, ordinary.bookHeight)
        XCTAssertLessThanOrEqual(long.bookHeight, BookWallLayout.maximumBookLength + 0.0001)
    }

    func testBookWidthsShowVisibleVariation() {
        let books = (1...20)
            .map {
                Book(id: $0, title: "Book \($0)", author: "Author", pages: 100 + $0 * 60)
            }
        let widths = BookWallLayout(books: books).slots.map(\.bookHeight)
        XCTAssertGreaterThan((widths.max() ?? 0) - (widths.min() ?? 0), 0.8)
    }

    func testBooksWithoutCoversUseTheFallbackAspectRatio() {
        let books = [
            Book(id: 1, title: "Termush", author: "Sven Holm", pages: 120),
            Book(
                id: 2, title: "The Long Hall of Lanterns", author: "Mirela K. Le Vant", pages: 300),
            Book(id: 3, title: "The Tainted Cup", author: "Robert Jackson Bennett", pages: 390),
        ]
        for slot in BookWallLayout(books: books).slots {
            XCTAssertGreaterThanOrEqual(
                slot.bookHeight,
                BookWallLayout.minimumSpineThickness * BookWallLayout.minimumLengthToThickness)
            XCTAssertEqual(
                slot.coverWidth / slot.bookHeight,
                BookWallLayout.fallbackCoverAspectRatio, accuracy: 0.0001)
        }
    }

    func testCoverWidthFollowsEachImagesAspectRatio() throws {
        let books = [
            Book(id: 1, title: "Tall cover", author: "Author", pages: 320),
            Book(id: 2, title: "Wide cover", author: "Author", pages: 800),
        ]
        let slots = BookWallLayout(books: books, coverRatios: [1: 0.54, 2: 0.78]).slots
        for (id, ratio) in [(1, 0.54), (2, 0.78)] {
            let slot = try XCTUnwrap(slots.first { $0.book.id == id })
            XCTAssertEqual(Double(slot.coverWidth / slot.bookHeight), ratio, accuracy: 0.0001)
        }
    }

    func testLongTitleGetsMoreSpineSpace() throws {
        // A shared id gives both books the same seeded thickness and variety, so only the
        // space reserved for their lettering differs.
        let short = Book(id: 1, title: "Wyke", author: "Tamsin Vellor", pages: 300)
        let long = Book(
            id: 1, title: "A Very Long Book Title About the World and Everything in It",
            author: "A Writer With a Long Name", pages: 300)
        let shortSlot = try XCTUnwrap(BookWallLayout(books: [short]).slots.first)
        let longSlot = try XCTUnwrap(BookWallLayout(books: [long]).slots.first)
        XCTAssertGreaterThan(longSlot.spineThickness, shortSlot.spineThickness)
    }

    @MainActor
    func testSpineTextureUsesTheBooksActualAspectRatio() throws {
        let book = Book(id: 5, title: "Infinite Jest", author: "David Foster Wallace", pages: 1_100)
        let slot = try XCTUnwrap(BookWallLayout(books: [book]).slots.first)
        let style = BookWallLocalSpine.style(for: book, samples: [])
        let image = try XCTUnwrap(BookWallSpineTexture.make(for: slot, style: style))
        XCTAssertEqual(
            CGFloat(image.width) / CGFloat(image.height),
            CGFloat(slot.spineWallWidth) / CGFloat(slot.spineWallHeight), accuracy: 0.03)
        // Two pixels per point at the wall's viewing scale.
        let points = CGFloat(slot.pointsPerUnit) * BookWallSpineTexture.pixelsPerPoint
        XCTAssertEqual(CGFloat(image.width), CGFloat(slot.spineWallWidth) * points, accuracy: 1)
        XCTAssertEqual(CGFloat(image.height), CGFloat(slot.spineWallHeight) * points, accuracy: 1)
    }

    /// Dark lettering on light cloth keeps its weight at the mip level the resting wall shows:
    /// the uploaded level 1 is as dark as a half-size Core Graphics drawing of the spine, and
    /// darker than the level the GPU generates, which averages in linear light.
    @MainActor
    func testSpineMipKeepsDarkLetteringWeight() async throws {
        let book = Book(
            id: 9, title: "The Steel Remains", author: "Richard K. Morgan", pages: 900,
            format: "Ebook", isRead: true)
        let cloth = try StyleColor(hex: "#E8E7E8")
        let slot = try XCTUnwrap(BookWallLayout(books: [book]).slots.first)
        let lettered = try XCTUnwrap(
            BookWallSpineTexture.make(
                for: slot,
                style: BookWallLocalSpine.Style(
                    background: cloth, foreground: try StyleColor(hex: "#161618"),
                    typography: BookWallLocalSpine.Typography(fontName: "Georgia-Bold"))))
        let spine = try XCTUnwrap(
            BookWallSpineTexture.filled(lettered, book: book, cloth: cloth, edgeColors: []))
        let mips = try XCTUnwrap(BookWallSpineTexture.Mips(spine))
        XCTAssertEqual(
            mips.levels.count, Int(log2(Double(max(spine.width, spine.height)))) + 1,
            "The chain runs down to one pixel")

        let (width, height) = (spine.width / 2, spine.height / 2)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let half = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        half.interpolationQuality = .high
        half.draw(spine, in: CGRect(x: 0, y: 0, width: width, height: height))
        let drawn = try XCTUnwrap(half.data).assumingMemoryBound(to: UInt8.self)
        /// The mean of the color channels, 0 to 255; lower is darker.
        func lightness(_ bytes: UnsafeBufferPointer<UInt8>) -> Double {
            var sum = 0.0
            for (index, byte) in bytes.enumerated() where index % 4 != 3 { sum += Double(byte) }
            return sum / Double(bytes.count / 4 * 3)
        }
        let expected = lightness(UnsafeBufferPointer(start: drawn, count: width * height * 4))
        let metal = try XCTUnwrap(BookMetalDevice.shared)
        let ours = try Self.read(
            1, of: try XCTUnwrap(metal.makeTexture(mips)), device: metal.device, width: width,
            height: height)
        let generated = try Self.read(
            1, of: try XCTUnwrap(metal.makeTexture(spine, mipmapped: true)), device: metal.device,
            width: width, height: height)
        let oursLightness = ours.withUnsafeBufferPointer(lightness)
        XCTAssertEqual(oursLightness, expected, accuracy: 2)
        XCTAssertLessThan(
            oursLightness, generated.withUnsafeBufferPointer(lightness),
            "The GPU's generated level thins the dark lettering")
    }

    /// `target`'s mip `level`, `width` by `height`, copied into shared memory. It waits for the
    /// GPU, so it runs outside asynchronous contexts.
    private nonisolated static func read(
        _ level: Int, of target: any MTLTexture, device: any MTLDevice, width: Int, height: Int
    ) throws -> [UInt8] {
        let buffer = try XCTUnwrap(
            device.makeBuffer(length: width * height * 4, options: .storageModeShared))
        let commands = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(
            from: target, sourceSlice: 0, sourceLevel: level,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer,
            destinationOffset: 0, destinationBytesPerRow: width * 4,
            destinationBytesPerImage: width * height * 4)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return [UInt8](
            UnsafeBufferPointer(
                start: buffer.contents().assumingMemoryBound(to: UInt8.self),
                count: width * height * 4))
    }

    /// The shelf and Book Wall make the same lettering decision for a spine of the same frame
    /// in the same face. A power-of-two scale keeps the frame exact in scene units.
    @MainActor
    func testBookWallLettersASpineAsTheShelfDoesAtTheSameFrame() {
        let books = [
            Book(id: 7, title: "Wyke: Deluxe Edition", author: "Tamsin Vellor", pages: 600),
            Book(
                id: 446730, title: "The Dungeon Anarchist's Cookbook", author: "Matt Dinniman",
                format: "Ebook", isRead: true),
            Book(
                id: 3, title: "Good Omens", author: "Neil Gaiman, Terry Pratchett",
                format: "Audiobook", isRead: true),
        ]
        let points: Float = 64
        for book in books {
            for (thickness, length): (CGFloat, CGFloat) in [(48, 320), (82, 262), (64, 448)] {
                for uppercase in [false, true] {
                    var style = SpineStyle.fallback(for: book)
                    style.fontName = "Georgia-Bold"
                    style.uppercase = uppercase
                    let shelf = SpineTextMetrics.lettering(
                        for: book, style: style,
                        dimensions: SpineDimensions(width: thickness, height: length))
                    let wall = BookWallLayout.lettering(
                        for: book,
                        typography: BookWallLocalSpine.Typography(
                            fontName: "Georgia-Bold", uppercase: uppercase),
                        length: Float(length) / points, thickness: Float(thickness) / points,
                        pointsPerUnit: points)
                    XCTAssertEqual(wall, shelf, book.title)
                }
            }
        }
    }

    /// The shelf and Book Wall draw a filled two-line title with its letters, not its line
    /// boxes, centered across the spine and inside the lettering's box, and a two-line author
    /// with its lines centered on each other and the wider one at the tail-end margin.
    @MainActor
    func testFilledTitleAndTwoLineAuthorDrawAlikeOnShelfAndWall() throws {
        let book = Book(id: 4, title: "The Long Hall of Lanterns", author: "Mirela K. Le Vant")
        let cloth = StyleColor(red: 0.1, green: 0.15, blue: 0.3)
        var style = SpineStyle.fallback(for: book)
        style.background = cloth
        style.foreground = .paper
        style.fontName = "Georgia-Bold"
        style.uppercase = true
        let length: CGFloat = 600
        let thickness: CGFloat = 70
        let dimensions = SpineDimensions(width: thickness, height: length)
        let lettering = SpineTextMetrics.lettering(for: book, style: style, dimensions: dimensions)
        XCTAssertEqual(lettering.title, "THE LONG HALL\nOF LANTERNS")
        XCTAssertEqual(lettering.author, "Mirela K.\nLe Vant")
        XCTAssertLessThan(
            lettering.titlePitch,
            SpineTextMetrics.uiFont(name: lettering.fontName, size: lettering.titleSize).lineHeight)

        // The wall's texture lies flat, head on the left, at `scale` pixels per point.
        let points: Float = 64
        let slot = BookWallLayout.Slot(
            book: book, column: 0, row: 0, x: 0, laneWidth: 10, restingY: 0,
            bookHeight: Float(length) / points, spineThickness: Float(thickness) / points,
            coverWidth: 6, lettering: lettering, pointsPerUnit: points)
        let wall = try XCTUnwrap(
            BookWallSpineTexture.make(
                for: slot,
                style: BookWallLocalSpine.Style(
                    background: cloth, foreground: .paper,
                    typography: BookWallLocalSpine.Typography(
                        fontName: "Georgia-Bold", uppercase: true))))
        let scale = BookWallSpineTexture.pixelsPerPoint
        // The shelf's spine stands upright, head at the top, at one pixel per point: a point
        // `along` the flat spine and `across` it from the front board's edge is at
        // (`thickness - across`, `along`).
        let renderer = ImageRenderer(
            content: SpineView(
                book: book, style: style, dimensions: dimensions, lettering: lettering,
                isFocused: false))
        renderer.scale = 1
        let shelf = try XCTUnwrap(renderer.cgImage)

        /// The ink in the flat spine's rectangle from `along` and `across`, in points of the
        /// flat spine, on the wall's texture and on the shelf's spine.
        func ink(along: ClosedRange<CGFloat>, across: ClosedRange<CGFloat>) throws -> [CGRect] {
            let flat = CGRect(
                x: along.lowerBound, y: across.lowerBound,
                width: along.upperBound - along.lowerBound,
                height: across.upperBound - across.lowerBound)
            let onWall = try inkBounds(
                wall, in: flat.applying(CGAffineTransform(scaleX: scale, y: scale)))
            let onShelf = try inkBounds(
                shelf,
                in: CGRect(
                    x: thickness - flat.maxY, y: flat.minX, width: flat.height, height: flat.width))
            XCTAssertFalse(onWall.isNull)
            XCTAssertFalse(onShelf.isNull)
            return [
                onWall.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)),
                CGRect(
                    x: onShelf.minY, y: thickness - onShelf.maxX, width: onShelf.height,
                    height: onShelf.width),
            ]
        }

        let box = thickness * 0.88
        let titleEnd = lettering.inset + lettering.titleWidth
        for title in try ink(along: 0...titleEnd, across: 0...thickness) {
            XCTAssertEqual(title.midY, thickness / 2, accuracy: 1.5)
            XCTAssertLessThanOrEqual(title.height, SpineTextMetrics.twoLineFill * box + 1.5)
            XCTAssertGreaterThan(title.height, SpineTextMetrics.twoLineFill * box - 3)
            XCTAssertEqual(title.minX, lettering.inset, accuracy: 3)
        }
        let tail = lettering.length - lettering.inset
        let authorStart = tail - lettering.authorWidth - 4
        let first = try ink(along: authorStart...length, across: 0...thickness / 2)
        let second = try ink(along: authorStart...length, across: thickness / 2...thickness)
        for (upper, lower) in zip(first, second) {
            XCTAssertGreaterThan(abs(upper.width - lower.width), 4)
            XCTAssertEqual(upper.midX, lower.midX, accuracy: 1.5)
            XCTAssertEqual(max(upper.maxX, lower.maxX), tail, accuracy: 2.5)
        }
    }

    /// Each slot carries the lettering the shelf would measure at the slot's frame in points,
    /// in the book's genre face.
    @MainActor
    func testWallSlotsCarryTheShelfsLetteringAtTheirFrame() {
        let books = Array(SampleLibrary.books.prefix(12))
        let layout = BookWallLayout(books: books, pointsPerUnit: 64)
        for slot in layout.slots {
            var style = SpineStyle.fallback(for: slot.book)
            style.fontName = BookWallLocalSpine.fontName(for: slot.book)
            let shelf = SpineTextMetrics.lettering(
                for: slot.book, style: style,
                dimensions: SpineDimensions(
                    width: CGFloat(slot.spineThickness * 64),
                    height: CGFloat(slot.bookHeight * 64)))
            XCTAssertEqual(slot.lettering, shelf, slot.book.title)
        }
    }

    /// Book Wall grows a spine until its title reaches the shelf's 23-point floor at the wall's
    /// viewing scale, so a wall seen from farther away gives the same title a larger spine.
    func testWallSpinesGrowTowardTheTitleFloorAtTheirViewingScale() throws {
        let book = Book(
            id: 2, title: "The Long Hall of Lanterns", author: "Mirela K. Le Vant", pages: 300)
        let near = try XCTUnwrap(BookWallLayout(books: [book], pointsPerUnit: 90).slots.first)
        XCTAssertGreaterThanOrEqual(near.lettering.titleSize, SpineTextMetrics.minimumTitleSize)
        let natural = try XCTUnwrap(
            BookWallLayout(
                books: [Book(id: 2, title: "Wyke", author: "Mirela K. Le Vant", pages: 300)],
                pointsPerUnit: 90
            )
            .slots.first)
        XCTAssertGreaterThan(
            near.bookHeight * near.spineThickness, natural.bookHeight * natural.spineThickness)
        let far = try XCTUnwrap(BookWallLayout(books: [book], pointsPerUnit: 70).slots.first)
        XCTAssertGreaterThan(
            far.bookHeight * far.spineThickness, near.bookHeight * near.spineThickness)
        XCTAssertLessThanOrEqual(far.bookHeight, BookWallLayout.maximumBookLength)
    }

    /// The wall's viewing scale is largest when the screen's height frames it, and falls as
    /// wider walls frame from farther away.
    @MainActor
    func testViewingScaleFallsAsTheWallWidens() {
        func wall(_ count: Int) -> BookWallLayout {
            BookWallLayout(
                books: (1...count)
                    .map { Book(id: $0, title: "Book \($0)", author: "Author", pages: 1_400) })
        }
        let narrow = BookWallScene.spinePointsPerUnit(for: wall(8))
        let wide = BookWallScene.spinePointsPerUnit(for: wall(50))
        XCTAssertLessThanOrEqual(narrow, BookWallLayout.nominalPointsPerUnit + 1)
        XCTAssertGreaterThan(narrow, BookWallLayout.nominalPointsPerUnit - 3)
        XCTAssertLessThan(wide, narrow * 0.8)
    }

    /// `image`'s pixels, top row first, as premultiplied RGBA bytes.
    private func pixels(of image: CGImage) throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(
            CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    /// The bounds of `image`'s pixels lighter than 0.6 in every channel within `region`.
    private func inkBounds(_ image: CGImage, in region: CGRect) throws -> CGRect {
        let data = try pixels(of: image)
        var bounds = CGRect.null
        for y in Int(region.minY)..<min(image.height, Int(region.maxY)) {
            for x in Int(region.minX)..<min(image.width, Int(region.maxX)) {
                let offset = (y * image.width + x) * 4
                if (0..<3).allSatisfy({ data[offset + $0] > 153 }) {
                    bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        return bounds
    }

    /// The sum of `ink` over `image`'s pixels within `region`, each from its RGBA bytes.
    private func coverage(
        _ image: CGImage, in region: CGRect, ink: (ArraySlice<UInt8>) -> Double
    ) throws -> Double {
        let data = try pixels(of: image)
        var sum = 0.0
        for y in max(0, Int(region.minY))..<min(image.height, Int(region.maxY.rounded(.up))) {
            for x in max(0, Int(region.minX))..<min(image.width, Int(region.maxX.rounded(.up))) {
                let offset = (y * image.width + x) * 4
                sum += ink(data[offset..<offset + 4])
            }
        }
        return sum
    }

    /// `book`'s spine on the shelf, 60 by 420 points at one pixel per point, and on Book Wall,
    /// as the transparent lettering texture of a 64-point-per-unit wall, with the format icon's
    /// bounds in each and the texture's pixels per point.
    @MainActor
    private func formatIcons(of book: Book) throws -> (
        shelf: CGImage, shelfIcon: CGRect, wall: CGImage, wallIcon: CGRect, scale: CGFloat
    ) {
        let cloth = StyleColor(red: 0.1, green: 0.15, blue: 0.3)
        var style = SpineStyle.fallback(for: book)
        style.background = cloth
        style.foreground = .paper
        let dimensions = SpineDimensions(width: 60, height: 420)
        let renderer = ImageRenderer(
            content: SpineView(
                book: book, style: style, dimensions: dimensions,
                lettering: SpineTextMetrics.lettering(
                    for: book, style: style, dimensions: dimensions),
                isFocused: false))
        renderer.scale = 1
        let shelf = try XCTUnwrap(renderer.cgImage)
        let room = SpineTextMetrics.formatIconRoom(for: book, length: 420, thickness: 60)
        let shelfIcon = try inkBounds(
            shelf, in: CGRect(x: 0, y: 420 - room, width: 60, height: room))
        let slot = try XCTUnwrap(BookWallLayout(books: [book], pointsPerUnit: 64).slots.first)
        let wall = try XCTUnwrap(
            BookWallSpineTexture.make(
                for: slot,
                style: BookWallLocalSpine.Style(
                    background: cloth, foreground: .paper,
                    typography: BookWallLocalSpine.Typography(fontName: "Georgia-Bold"))))
        let scale = BookWallSpineTexture.pixelsPerPoint
        let wallRoom = SpineTextMetrics.formatIconRoom(
            for: book, length: CGFloat(slot.spineWallWidth * 64),
            thickness: CGFloat(slot.spineWallHeight * 64))
        let wallIcon = try inkBounds(
            wall,
            in: CGRect(
                x: CGFloat(wall.width) - wallRoom * scale, y: 0, width: wallRoom * scale,
                height: CGFloat(wall.height)))
        XCTAssertFalse(shelfIcon.isNull, book.title)
        XCTAssertFalse(wallIcon.isNull, book.title)
        return (shelf, shelfIcon, wall, wallIcon, scale)
    }

    /// The format icon stands upright on the standing shelf spine, as a printed spine's icon
    /// does, and the flat Book Wall texture draws it as that spine laid flat with its head on
    /// the left: the headphones' band faces up on the shelf and toward the head, left, on the
    /// wall. Down the symbol's axis, the band has ink, and the gap between the ear cups has none.
    @MainActor
    func testFormatIconStandsUprightOnTheStandingSpine() throws {
        let book = Book(
            id: 11, title: "Wyke", author: "Tamsin Vellor", pages: 200, format: "Audiobook",
            isRead: true)
        XCTAssertEqual(book.formatSymbol, "headphones")
        let icons = try formatIcons(of: book)
        func ink(_ bytes: ArraySlice<UInt8>) -> Double {
            bytes.prefix(3).allSatisfy { $0 > 153 } ? 1 : 0
        }

        let shelf = icons.shelfIcon
        let shelfAxis = CGRect(x: shelf.midX - 1, y: shelf.minY, width: 2, height: shelf.height)
        let top = try coverage(
            icons.shelf,
            in: shelfAxis.divided(atDistance: shelf.height / 3, from: .minYEdge).slice, ink: ink)
        let bottom = try coverage(
            icons.shelf,
            in: shelfAxis.divided(atDistance: shelf.height / 3, from: .maxYEdge).slice, ink: ink)
        XCTAssertGreaterThan(top, 0, "The shelf icon's band faces up")
        XCTAssertEqual(bottom, 0, "The shelf icon's ear cups face down")

        let wall = icons.wallIcon
        let wallAxis = CGRect(x: wall.minX, y: wall.midY - 3, width: wall.width, height: 6)
        let left = try coverage(
            icons.wall, in: wallAxis.divided(atDistance: wall.width / 3, from: .minXEdge).slice,
            ink: ink)
        let right = try coverage(
            icons.wall, in: wallAxis.divided(atDistance: wall.width / 3, from: .maxXEdge).slice,
            ink: ink)
        XCTAssertGreaterThan(left, 0, "The texture's icon band faces the head")
        XCTAssertEqual(right, 0, "The texture's icon ear cups face the tail")
        // The icon is the shelf's, turned and scaled to the texture.
        XCTAssertEqual(wall.width / icons.scale, shelf.height, accuracy: 2)
        XCTAssertEqual(wall.height / icons.scale, shelf.width, accuracy: 2)
    }

    /// Both views draw the format icon in the same rendering mode, so the Ebook symbol's screen
    /// has the same faint fill on the shelf and on Book Wall: the icon's ink, in points, agrees
    /// within 10%. Monochrome rendering leaves about a third less.
    @MainActor
    func testFormatIconInksTheSameOnTheShelfAndTheWall() throws {
        let book = Book(
            id: 12, title: "Wyke", author: "Tamsin Vellor", pages: 200, format: "Ebook",
            isRead: true)
        let icons = try formatIcons(of: book)
        let shelfData = try pixels(of: icons.shelf)
        // Plain cloth between the lettering and the icon.
        let room = SpineTextMetrics.formatIconRoom(for: book, length: 420, thickness: 60)
        let clothOffset = (Int(420 - room - 3) * 60 + 30) * 4
        let cloth = Double(shelfData[clothOffset + 2])
        let paper = StyleColor.paper.blue * 255
        let shelfInk = try coverage(icons.shelf, in: icons.shelfIcon.insetBy(dx: -2, dy: -2)) {
            min(1, max(0, (Double($0[$0.startIndex + 2]) - cloth) / (paper - cloth)))
        }
        let wallInk =
            try coverage(
                icons.wall, in: icons.wallIcon.insetBy(dx: -2 * icons.scale, dy: -2 * icons.scale)
            ) { Double($0[$0.startIndex + 3]) / 255 } / Double(icons.scale * icons.scale)
        XCTAssertEqual(wallInk / shelfInk, 1, accuracy: 0.1)
    }

    /// On a spine with stamped bands, the format icon and the lettering's tail room move toward
    /// the head, so the icon clears the tail band by `formatIconBandGap` on the shelf and on
    /// Book Wall alike. The band is found in each view's rendered pixels, and the gap holds
    /// within the icon's few points of glyph padding. A spine without bands keeps the plain
    /// margin.
    @MainActor
    func testFormatIconClearsTheStampedTailBand() throws {
        let book = Book(
            id: 13, title: "Infinite Jest", author: "David Foster Wallace", pages: 1_079,
            format: "Audiobook", isRead: true)
        XCTAssertTrue(SpineView.stamps(book))
        let plain = Book(
            id: 13, title: "Infinite Jest", author: "David Foster Wallace", pages: 300,
            format: "Audiobook", isRead: true)
        XCTAssertFalse(SpineView.stamps(plain))
        XCTAssertEqual(
            SpineTextMetrics.formatIconMargin(for: plain, length: 500, thickness: 130),
            SpineTextMetrics.formatIconMargin)
        let gap = SpineTextMetrics.formatIconBandGap
        /// The first pixel from `start` along `step` that differs from the cloth at `start`:
        /// the head-side edge of the tail band's shadow line.
        func bandEdge(in image: CGImage, from start: (x: Int, y: Int), step: (x: Int, y: Int))
            throws -> Int
        {
            let data = try pixels(of: image)
            func rgb(_ x: Int, _ y: Int) -> [Int] {
                let offset = (y * image.width + x) * 4
                return (0..<3).map { Int(data[offset + $0]) }
            }
            let cloth = rgb(start.x, start.y)
            var (x, y) = start
            while x < image.width, y < image.height {
                if zip(rgb(x, y), cloth).contains(where: { abs($0 - $1) > 2 }) {
                    return step.x == 0 ? y : x
                }
                (x, y) = (x + step.x, y + step.y)
            }
            XCTFail("No band toward the tail")
            return step.x == 0 ? image.height : image.width
        }

        let cloth = StyleColor(red: 0.1, green: 0.15, blue: 0.3)
        var style = SpineStyle.fallback(for: book)
        style.background = cloth
        style.foreground = .paper
        let dimensions = SpineDimensions(width: 130, height: 500)
        let lettering = SpineTextMetrics.lettering(for: book, style: style, dimensions: dimensions)
        let room = SpineTextMetrics.formatIconRoom(for: book, length: 500, thickness: 130)
        XCTAssertGreaterThan(room, SpineTextMetrics.formatIconMargin + 18)
        XCTAssertEqual(lettering.length, 500 - room)
        let renderer = ImageRenderer(
            content: SpineView(
                book: book, style: style, dimensions: dimensions, lettering: lettering,
                isFocused: false))
        renderer.scale = 1
        let shelf = try XCTUnwrap(renderer.cgImage)
        let shelfIcon = try inkBounds(
            shelf, in: CGRect(x: 0, y: 500 - room, width: 130, height: room))
        XCTAssertFalse(shelfIcon.isNull)
        let shelfBand = try bandEdge(
            in: shelf, from: (65, Int(shelfIcon.maxY) + 4), step: (0, 1))
        XCTAssertEqual(CGFloat(shelfBand) - shelfIcon.maxY, gap, accuracy: 2)

        let slot = try XCTUnwrap(BookWallLayout(books: [book], pointsPerUnit: 64).slots.first)
        let length = CGFloat(slot.spineWallWidth * 64)
        let thickness = CGFloat(slot.spineWallHeight * 64)
        let wallRoom = SpineTextMetrics.formatIconRoom(
            for: book, length: length, thickness: thickness)
        XCTAssertEqual(slot.lettering.length, length - wallRoom, accuracy: 0.001)
        let lettered = try XCTUnwrap(
            BookWallSpineTexture.make(
                for: slot,
                style: BookWallLocalSpine.Style(
                    background: cloth, foreground: .paper,
                    typography: BookWallLocalSpine.Typography(fontName: "Georgia-Bold"))))
        let wall = try XCTUnwrap(
            BookWallSpineTexture.filled(lettered, book: book, cloth: cloth, edgeColors: []))
        let scale = CGFloat(wall.width) / length
        let wallIcon = try inkBounds(
            wall,
            in: CGRect(
                x: CGFloat(wall.width) - wallRoom * scale, y: 0, width: wallRoom * scale,
                height: CGFloat(wall.height)))
        XCTAssertFalse(wallIcon.isNull)
        let wallBand = try bandEdge(
            in: wall, from: (Int(wallIcon.maxX) + 4, wall.height / 2), step: (1, 0))
        XCTAssertEqual((CGFloat(wallBand) - wallIcon.maxX) / scale, gap, accuracy: 2)
    }

    @MainActor
    func testShelfFrontGrowsDownwardUntilTheLabelMeetsTheMinimum() {
        // Very long books with short titles reach `maximumBookLength`, so every column takes the
        // widest lane that page count alone produces.
        func wall(_ count: Int, pages: Int = 1_400) -> BookWallLayout {
            BookWallLayout(
                books: (1...count)
                    .map { Book(id: $0, title: "Book \($0)", author: "Author", pages: pages) })
        }
        let minimum = BookWallScene.minimumShelfThickness
        // Short 3-column wall (8 doorstoppers): stays at `shortStackHeight` and minimum front.
        // Tall 3-column (21) and 4-column (40) walls grow past `shortStackHeight`, so the front
        // grows downward just enough to keep the shelf label at `minimumLabelPoints`.
        for (count, columns, staysAtMinimum) in [(8, 3, true), (21, 3, false), (40, 4, false)] {
            let layout = wall(count)
            XCTAssertEqual(layout.columns, columns)
            XCTAssertEqual(
                layout.totalWidth, Float(columns) * (BookWallLayout.maximumBookLength + 0.24),
                accuracy: 0.001)
            let thickness = BookWallScene.shelfThickness(for: layout)
            XCTAssertGreaterThanOrEqual(
                BookWallScene.labelPoints(for: layout, shelfThickness: thickness),
                BookWallScene.minimumLabelPoints)
            if staysAtMinimum {
                XCTAssertEqual(layout.stackHeight, BookWallLayout.shortStackHeight)
                XCTAssertEqual(thickness, minimum)
            } else {
                // The front is no taller than the minimum needs.
                XCTAssertGreaterThan(thickness, minimum)
                XCTAssertLessThan(
                    BookWallScene.labelPoints(for: layout, shelfThickness: thickness - 0.01),
                    BookWallScene.minimumLabelPoints)
            }
        }
        // Width-driven growth at `shortStackHeight`: 31 slim books where the first four (one per
        // column) take `maximumBookLength`, so all 4 columns reach full width while every stack
        // stays well below `shortStackHeight`; width alone grows the front.
        let wideShort = BookWallLayout(
            books: (1...31)
                .map {
                    Book(
                        id: $0,
                        title: $0 <= 4
                            ? String(repeating: "Extraordinary ", count: 6) : "Book \($0)",
                        author: "Author", pages: 100)
                })
        XCTAssertEqual(wideShort.columns, 4)
        XCTAssertEqual(wideShort.stackHeight, BookWallLayout.shortStackHeight)
        XCTAssertEqual(
            wideShort.totalWidth, 4 * (BookWallLayout.maximumBookLength + 0.24), accuracy: 0.001)
        let wideFront = BookWallScene.shelfThickness(for: wideShort)
        XCTAssertGreaterThan(wideFront, minimum)
        XCTAssertLessThan(
            BookWallScene.labelPoints(for: wideShort, shelfThickness: wideFront - 0.01),
            BookWallScene.minimumLabelPoints)
        // Short books keep a 4-column wall narrow enough that its label already meets the
        // minimum, so the front keeps its minimum height.
        let narrow = wall(40, pages: 100)
        XCTAssertEqual(narrow.columns, 4)
        XCTAssertEqual(BookWallScene.shelfThickness(for: narrow), minimum)
    }

    func testDeviceGateStartsAtAppleTV4KSecondGeneration() {
        XCTAssertFalse(BookWallAvailability.supports(machineIdentifier: "AppleTV6,2"))
        XCTAssertTrue(BookWallAvailability.supports(machineIdentifier: "AppleTV11,1"))
        XCTAssertTrue(BookWallAvailability.supports(machineIdentifier: "AppleTV14,1"))
        XCTAssertFalse(BookWallAvailability.supports(machineIdentifier: "unknown"))
    }

    @MainActor
    private func wall(books: [Book], page: Int = 0, pageCount: Int = 1) -> BookWallPreparedWall {
        BookWallPreparedWall(
            books: books, page: page, pageCount: pageCount, sources: [:], designs: [:], looks: [:],
            mates: [:], edges: [:], fontStyle: .serif, drawn: [:], drawsWith: [:],
            layout: BookWallLayout(books: []), resources: nil, labels: [:], hint: nil)
    }

    @MainActor
    func testAnEmptyWallReportsItSettledEachTimeItShows() {
        let scene = BookWallScene()
        let empty = wall(books: [], pageCount: 0)
        var settled = false
        scene.configure(
            prepared: empty, reduceMotion: false,
            onFocusFrames: { _, isSettled in settled = isSettled })
        XCTAssertTrue(settled, "A wall with nothing to drop rests")
        settled = false
        scene.configure(
            prepared: empty, reduceMotion: false,
            onFocusFrames: { _, isSettled in settled = isSettled })
        XCTAssertTrue(settled)
    }

    @MainActor
    private func scene(showing wall: BookWallPreparedWall, reduceMotion: Bool) -> (
        scene: BookWallScene, frames: () -> [Int: CGRect], settled: () -> Bool
    ) {
        let scene = BookWallScene()
        scene.updateHostViewport(size: CGSize(width: 1920, height: 1080))
        var published: (frames: [Int: CGRect], settled: Bool) = ([:], false)
        scene.configure(prepared: wall, reduceMotion: reduceMotion) { published = ($0, $1) }
        return (scene, { published.frames }, { published.settled })
    }

    @MainActor
    private func wallOfTwelve() -> BookWallPreparedWall {
        let books = (1...12).map { Book(id: $0, title: "Book \($0)", author: "Author", pages: 300) }
        return BookWallPreparedWall(
            books: books, page: 0, pageCount: 1, sources: [:], designs: [:], looks: [:],
            mates: [:], edges: [:], fontStyle: .serif, drawn: [:], drawsWith: [:],
            layout: BookWallLayout(books: books), resources: nil, labels: [:], hint: nil)
    }

    @MainActor
    func testReduceMotionPlacesTheBooksWithoutAFall() async {
        let wall = wallOfTwelve()
        let shown = scene(showing: wall, reduceMotion: true)
        XCTAssertFalse(shown.settled(), "The view hears after the call returns")
        for _ in 0..<100 where !shown.settled() { await Task.yield() }
        XCTAssertTrue(shown.settled(), "No renderer has to report a landing")
        XCTAssertEqual(
            shown.frames(),
            BookWallScene.plannedFocusFrames(
                for: wall.layout, viewport: CGSize(width: 1920, height: 1080)),
            "Spines keep the frames they were planned at once the books rest")
    }

    @MainActor
    func testAFallEndsWhenItsRendererReportsItOrTheWallHides() async {
        let wall = wallOfTwelve()
        let shown = scene(showing: wall, reduceMotion: false)
        XCTAssertFalse(shown.settled(), "Nothing has drawn the books landing")
        XCTAssertEqual(shown.frames().count, 12, "Spines can take focus while books fall")
        XCTAssertFalse(shown.scene.replayFall(reduceMotion: false), "A fall is under way")
        let opened = await shown.scene.flyToDetail(
            wall.books[0], detailFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            reduceMotion: false)
        XCTAssertFalse(opened, "No book opens before the books settle")
        shown.scene.fallEnded(of: wallOfTwelve())
        XCTAssertFalse(shown.settled(), "Another wall's fall ended")
        shown.scene.fallEnded(of: wall)
        XCTAssertTrue(shown.settled())

        let hidden = scene(showing: wallOfTwelve(), reduceMotion: false)
        hidden.scene.deactivate()
        XCTAssertTrue(hidden.settled(), "Leaving during a fall seats the books")
    }

    @MainActor
    func testOnlyAWallsFirstBooksAndAChosenPageDrop() {
        let book = Book(id: 1, title: "Title", author: "Author")
        var changed = book
        changed.ratingsCount = 5
        let other = Book(id: 2, title: "Other", author: "Author")
        let shown = wall(books: [book], page: 1, pageCount: 3)
        func inPlace(_ books: [Book], page: Int = 1, pageCount: Int = 3) -> Bool {
            wall(books: books, page: page, pageCount: pageCount).appearsInPlace(of: shown)
        }

        XCTAssertTrue(inPlace([changed]), "A sync changed a book's details")
        XCTAssertTrue(inPlace([other]), "A new design moved books between pages")
        XCTAssertTrue(inPlace([book], page: 0, pageCount: 1), "The year shrank past the page")
        XCTAssertFalse(inPlace([other], page: 0), "The reader chose another page")
        XCTAssertFalse(wall(books: [book]).appearsInPlace(of: nil), "A first wall")
        XCTAssertFalse(
            wall(books: [book]).appearsInPlace(of: wall(books: [], pageCount: 0)),
            "The first books of the year")
    }

    @MainActor
    func testANewerWallWaitsUnlessTheReaderChoseAPage() {
        let book = Book(id: 1, title: "Title", author: "Author")
        let shown = wall(books: [book], page: 0, pageCount: 3)

        XCTAssertTrue(wall(books: [book]).waits(behind: shown, chosenPage: 0), "A sync")
        XCTAssertFalse(
            wall(books: [book], page: 1, pageCount: 3).waits(behind: shown, chosenPage: 1),
            "The chosen page")
        XCTAssertFalse(
            wall(books: [book], page: 0, pageCount: 1).waits(behind: shown, chosenPage: 2),
            "A shorter year limited the chosen page to the page on screen")
    }

    /// A synthetic year of titles of one to six words and 150 to 1,050 pages, laid out at the
    /// scale it shows at, as `BookWallPreparation` does.
    @MainActor
    private func syntheticWall(_ count: Int) -> BookWallLayout {
        let words = [
            "Night", "Orchard", "River", "Glass", "House", "Winter", "Stone", "Garden", "Silent",
            "Empire", "Crown", "Shadow",
        ]
        let books = (1...count)
            .map { index in
                Book(
                    id: 1_000 + index * 37,
                    title: (0..<(1 + index * 7 % 6))
                        .map { words[(index * 5 + $0 * 3) % words.count] }
                        .joined(separator: " "),
                    author: "Author \(index)", pages: 150 + index * 97 % 901)
            }
        var layout = BookWallLayout(books: books)
        for _ in 0..<3 {
            layout = BookWallLayout(
                books: books, pointsPerUnit: BookWallScene.spinePointsPerUnit(for: layout))
        }
        return layout
    }

    /// A full page's lettering takes most books to `maximumBookLength`, 39 of these 50.
    @MainActor
    func testAFullPageLeavesSomeBooksBelowTheLengthCap() {
        let layout = syntheticWall(50)
        XCTAssertEqual(layout.stackHeight, BookWallLayout.maximumStackHeight)
        XCTAssertLessThan(layout.pointsPerUnit, BookWallLayout.nominalPointsPerUnit)
        let capped = layout.slots.filter {
            $0.bookHeight >= BookWallLayout.maximumBookLength - 0.001
        }
        XCTAssertLessThan(capped.count, 40)
        XCTAssertGreaterThanOrEqual(
            Set(layout.slots.map { ($0.bookHeight * 100).rounded() }).count, 10)
    }
}
