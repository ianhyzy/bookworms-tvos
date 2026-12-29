import ImageIO
import TVServices
import XCTest

@testable import Bookworms

final class LibraryTests: XCTestCase {
    func testDateFormatsAndFinishedCalendarDateValidation() {
        let book = Book(id: 1, title: "Book", author: "Author", finished: "2026-01-01")
        XCTAssertEqual(book.finishedLabel, "Jan 01, 2026")
        XCTAssertEqual(book.finishedLabel(format: .monthFirst), "01/01/2026")
        XCTAssertEqual(book.finishedLabel(format: .dayFirst), "01/01/2026")
        XCTAssertEqual(book.finishedLabel(format: .iso), "2026-01-01")
        let monthEnd = Book(id: 2, title: "Book", author: "Author", finished: "2026-01-31")
        XCTAssertEqual(monthEnd.finishedLabel(format: .monthFirst), "01/31/2026")
        XCTAssertEqual(monthEnd.finishedLabel(format: .dayFirst), "31/01/2026")
        let invalid = Book(id: 3, title: "Book", author: "Author", finished: "2026-02-30")
        XCTAssertEqual(invalid.finishedLabel(format: .iso), "Date not recorded")
    }

    func testLengthLabelUsesListeningTimeOnlyForAudiobooksWithARecordedLength() {
        var book = Book(id: 1, title: "Book", author: "Author", pages: 1_024, format: "Listened")
        book.audioSeconds = 43_500
        // An unread book's format is its library entry's edition, not a format read.
        XCTAssertFalse(book.hasReadingFormat)
        XCTAssertNil(book.formatLabel)
        XCTAssertEqual(book.formatParts, [])
        XCTAssertEqual(book.lengthLabel, "1,024 pages")
        book.isRead = true
        XCTAssertEqual(book.lengthLabel, "12 hr, 5 min")
        book.audioSeconds = nil
        XCTAssertEqual(book.lengthLabel, "1,024 pages")
        book.audioSeconds = 43_500
        book.format = "Ebook"
        XCTAssertEqual(book.lengthLabel, "1,024 pages")
        XCTAssertNil(Book(id: 2, title: "Book", author: "Author").lengthLabel)
    }

    func testHumourAndHumorShowAsOneGenre() {
        XCTAssertEqual(Book.displayGenre("Humour"), "Humor")
        XCTAssertEqual(Book.displayGenre("dark humour"), "Dark Humor")
        let book = Book(
            id: 1, title: "Book", author: "Author",
            genres: ["Humor", "Humour", "Satire", "Fantasy"])
        XCTAssertEqual(
            BookDetailView.genres(of: book), ["Humor", "Satire", "Fantasy"],
            "A repeat leaves room for the next genre")
        XCTAssertTrue(
            ShelfFilter.genre("Humor")
                .matches(
                    Book(
                        id: 2, title: "Book", author: "Author", genres: ["humour"])))
    }

    func testGenreTagsKeepEnglishAndDropForeignLanguages() {
        for tag in ["Science Fiction", "LGBTQ", "Aliens", "Manga", "Dystopian", "Culture"] {
            XCTAssertTrue(HardcoverClient.isEnglishTag(tag), tag)
        }
        for tag in ["Féminisme", "Classique", "Fantasía", "Politique", "Horreur"] {
            XCTAssertFalse(HardcoverClient.isEnglishTag(tag), tag)
        }
    }

    func testShelfDistributionAnchorsEdgesAndSharesGaps() {
        let widths: [CGFloat] = [120, 200, 80, 160]
        let available: CGFloat = 1000
        let gap = ShelfLayout.distributedGap(widths: widths, availableWidth: available)
        XCTAssertEqual(widths.reduce(0, +) + 3 * gap, available, accuracy: 0.001)
        XCTAssertEqual(ShelfLayout.distributedGap(widths: [120], availableWidth: available), 0)
        XCTAssertEqual(ShelfLayout.distributedGap(widths: [], availableWidth: available), 0)
        XCTAssertEqual(
            ShelfLayout.distributedGap(widths: [400, 582], availableWidth: available), 18)
    }

    func testCompletedReadUsesItsEditionAndDate() throws {
        let json = """
            [{"id":9,"last_read_date":"2025-01-01","rating":4.5,
              "book":{"id":1,"title":"A book","pages":900},
              "edition":{"id":10,"pages":450,"reading_format":{"format":"Hardcover"}},
              "user_book_reads":[{"finished_at":"2026-09-09","edition":{"id":11,"pages":310,"reading_format":{"format":"Audiobook"}}}]}]
            """
        let rows = try JSONDecoder().decode([UserBook].self, from: Data(json.utf8))
        let result = HardcoverClient.normalize(rows)
        XCTAssertEqual(result.first?.finished, "2026-09-09")
        XCTAssertEqual(result.first?.pages, 310)
        XCTAssertEqual(result.first?.format, "Audiobook")
    }

    func testReaderEditionFormatIsKeptForTheCompanionArchive() throws {
        let json = """
            [{"id":9,"book":{"id":1,"title":"Picked"},
              "edition":{"id":10,"edition_format":"Hardcover","reading_format":{"format":"Read"}},
              "user_book_reads":[{"finished_at":"2026-09-09","edition":{"id":11,"edition_format":"Mass Market Paperback","reading_format":{"format":"Read"}}}]},
             {"id":10,"book":{"id":2,"title":"No edition"}},
             {"id":11,"book":{"id":4,"title":"Listened"},
              "edition":{"id":12,"edition_format":"Paperback","reading_format":{"format":"Read"}},
              "user_book_reads":[{"finished_at":"2026-09-10","edition":{"id":13,"edition_format":"Audible Audio","reading_format":{"format":"Listened"}}}]},
             {"id":12,"book":{"id":5,"title":"Ebook"},
              "edition":{"id":14,"edition_format":"Kindle Edition","reading_format":{"format":"Ebook"}}}]
            """
        let books = HardcoverClient.normalize(
            try JSONDecoder().decode([UserBook].self, from: Data(json.utf8)))
        // When both editions name a binding, the newest finished read's wins.
        let picked = try XCTUnwrap(books.first { $0.id == 1 })
        XCTAssertEqual(picked.editionFormat, "Mass Market Paperback")
        XCTAssertNil(try XCTUnwrap(books.first { $0.id == 2 }).editionFormat)
        // A newer audiobook read doesn't hide the library entry's print edition, and a book
        // without one keeps its edition's format.
        let listened = try XCTUnwrap(books.first { $0.id == 4 })
        XCTAssertEqual(listened.editionFormat, "Paperback")
        XCTAssertEqual(listened.format, "Listened")
        XCTAssertEqual(books.first { $0.id == 5 }?.editionFormat, "Kindle Edition")
        // The same formats as the iPhone app's `BookBinding(editionFormat:)` tests.
        for format in [
            "Hardcover", "Hardback", "Library Binding", "Paperback", "Mass Market Paperback",
            "Trade Paperback", "softcover",
        ] {
            XCTAssertTrue(HardcoverClient.namesPrintBinding(format), format)
        }
        for format in [
            "", "Ebook", "Kindle Edition", "Audiobook", "Audible Audio", "Audio CD", "Board book",
        ] {
            XCTAssertFalse(HardcoverClient.namesPrintBinding(format), format)
        }
        // It survives the Apple TV's archive re-encoding, and older snapshots decode without it.
        let reencoded = try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(picked))
        XCTAssertEqual(reencoded.editionFormat, "Mass Market Paperback")
        let older = try JSONDecoder()
            .decode(Book.self, from: Data(#"{"id":3,"title":"Old","author":"Author"}"#.utf8))
        XCTAssertNil(older.editionFormat)
    }

    func testEveryFinishedReadIsKeptNewestFirst() throws {
        let json = """
            [{"id":9,"last_read_date":"2026-09-09","status_id":3,
              "book":{"id":1,"title":"A reread"},
              "user_book_reads":[{"finished_at":"2026-09-09"},{"finished_at":"2019-02-01"},
                {"finished_at":"2023-05-20"}]},
             {"id":10,"last_read_date":"2024-01-01","book":{"id":2,"title":"Undated reads"}},
             {"id":11,"status_id":1,"book":{"id":3,"title":"Unread"},"user_book_reads":[]}]
            """
        let books = HardcoverClient.normalize(
            try JSONDecoder().decode([UserBook].self, from: Data(json.utf8)))
        let reread = try XCTUnwrap(books.first { $0.id == 1 })
        XCTAssertEqual(reread.finishedDates, ["2026-09-09", "2023-05-20", "2019-02-01"])
        XCTAssertEqual(reread.finished, reread.finishedDates?.first)
        XCTAssertEqual(reread.readCount, 3)
        let undated = try XCTUnwrap(books.first { $0.id == 2 })
        XCTAssertNil(undated.finishedDates, "Only the last read date is known")
        XCTAssertEqual(undated.finished, "2024-01-01")
        XCTAssertEqual(undated.readCount, 1)
        XCTAssertEqual(books.first { $0.id == 3 }?.readCount, 0)
    }

    @MainActor func testHardcoverProfileLinksUsePermanentIDsAndEncodeAsQRCodes() throws {
        XCTAssertEqual(HardcoverLink.user(42).absoluteString, "https://hardcover.app/id/user/42")
        let renderer = QRCodeRenderer()
        let link = HardcoverLink.user(123_456).absoluteString
        let code = try XCTUnwrap(renderer.image(for: link))
        XCTAssertEqual(code.width, code.height)
        XCTAssertEqual(
            code.width, 29 + 8, "A version 3 code with a four-module quiet zone fills linkSide")
        XCTAssertTrue(renderer.image(for: link) === code, "A drawn code is reused")
    }

    func testIgnoredBooksAreLeftOutAndOthersKeepTheirShelf() throws {
        let json = """
            [{"id":1,"status_id":6,"last_read_date":"2025-01-01","book":{"id":1,"title":"Ignored"}},
             {"id":2,"status_id":1,"book":{"id":2,"title":"Want to Read"}}]
            """
        let books = HardcoverClient.normalize(
            try JSONDecoder().decode([UserBook].self, from: Data(json.utf8)))
        XCTAssertEqual(books.map(\.id), [2])
        XCTAssertEqual(books.first?.statusID, 1)
        // The shelf travels with the book in the iCloud archive, where the iPhone reads it.
        let archived = try JSONDecoder().decode([Book].self, from: JSONEncoder().encode(books))
        XCTAssertEqual(archived.first?.statusID, 1)
    }

    func testSnapshotsWithoutFinishedDatesStillDecode() throws {
        let old = #"{"id":1,"title":"Old","author":"Author","finished":"2025-01-02"}"#
        let book = try JSONDecoder().decode(Book.self, from: Data(old.utf8))
        XCTAssertNil(book.finishedDates)
        XCTAssertNil(book.statusID)
        XCTAssertEqual(book.finishes, ["2025-01-02"])
        var empty = book
        empty.finishedDates = []
        XCTAssertEqual(empty.finishes, ["2025-01-02"], "An empty list counts as absent")
        XCTAssertEqual(empty.readCount, 1)
        var reread = book
        reread.finishedDates = ["2025-01-02", "2020-01-01"]
        let encoded = try JSONEncoder().encode(reread)
        XCTAssertEqual(
            try JSONDecoder().decode(Book.self, from: encoded).finishedDates,
            ["2025-01-02", "2020-01-01"])
    }

    func testReaderLibraryBookUsesTheirEditionFormatAndCover() throws {
        let source = try JSONDecoder()
            .decode(
                SourceBook.self,
                from: Data(
                    #"{"id":5,"title":"Shared","image":{"url":"https://example.com/default","width":400,"height":600}}"#
                        .utf8))
        let edition = try JSONDecoder()
            .decode(
                Edition.self,
                from: Data(
                    #"{"id":6,"image":{"url":"https://example.com/edition","width":400,"height":600},"reading_format":{"format":"Listened"}}"#
                        .utf8))
        let book = HardcoverSocialClient.book(source, edition: edition)
        XCTAssertEqual(book.format, "Listened")
        XCTAssertEqual(book.detailCoverURL, URL(string: "https://example.com/edition"))
        XCTAssertEqual(book.coverURL, URL(string: "https://example.com/default"))
    }

    func testUnknownCompletionStaysUnknownAndRereadsDeduplicate() throws {
        let json = """
            [{"id":1,"book":{"id":1,"title":"Unknown"}},
             {"id":2,"last_read_date":"2024-01-01","book":{"id":2,"title":"Reread"}},
             {"id":3,"last_read_date":"2026-01-01","book":{"id":2,"title":"Reread"}}]
            """
        let result = HardcoverClient.normalize(
            try JSONDecoder().decode([UserBook].self, from: Data(json.utf8)))
        XCTAssertEqual(result.map(\.id), [2, 1])
        XCTAssertEqual(result.first?.finished, "2026-01-01")
        XCTAssertNil(result.last?.finished)
    }

    @MainActor func testSparseShelfDoesNotStretchAndPaginationPreservesOrder() {
        let books = SampleLibrary.books
        let styles = Dictionary(
            uniqueKeysWithValues: books.map { ($0.id, SpineStyle.fallback(for: $0)) })
        let pages = BookPresentation.pages(
            books: books, styles: styles, coverRatios: [:], width: 560, rowHeight: 500)
        XCTAssertEqual(pages.flatMap { $0.books }.map(\.id), books.map(\.id))
        for page in pages {
            let width = page.dimensions.values.reduce(CGFloat(0)) { $0 + $1.width }
            XCTAssertLessThanOrEqual(
                width + CGFloat(max(0, page.books.count - 1)) * ShelfLayout.gap, 560)
        }
        let narrow = ShelfLayout.dimensions(for: books[2], among: books, rowHeight: 500)
        let wide = ShelfLayout.dimensions(for: books[3], among: books, rowHeight: 500)
        XCTAssertLessThan(narrow.width, wide.width)
    }

    func testFallbackIsSeriesConsistentAndReadable() {
        let first = SpineStyle.fallback(for: SampleLibrary.books[0])
        let second = SpineStyle.fallback(for: SampleLibrary.books[7])
        XCTAssertEqual(first, second)
        XCTAssertGreaterThanOrEqual(first.background.contrast(with: first.foreground), 3.5)
    }
    @MainActor func testBookLimitIsBoundedAndRestoresHiddenBooks() {
        let library = LibraryModel()
        library.bookCount = 20
        library.showSample()
        let original = library.books
        library.bookCount = -20
        XCTAssertEqual(library.bookCount, 1)
        XCTAssertEqual(library.books, Array(original.prefix(1)))
        library.bookCount = 1000
        XCTAssertEqual(library.bookCount, BookLimit.maximum)
        XCTAssertEqual(library.books, original)
        library.bookCount = 20
    }

    func testDimensionsStayBookShapedAndVaryWithinASeries() {
        let books = SampleLibrary.books
        let sizes = books.map { ShelfLayout.dimensions(for: $0, among: books, rowHeight: 500) }
        XCTAssertGreaterThan(Set(sizes.map(\.height)).count, 1)
        for size in sizes {
            XCTAssertTrue((380...480).contains(size.height))
            XCTAssertGreaterThanOrEqual(size.height / size.width, 3.1 - 0.001)
            XCTAssertLessThanOrEqual(size.height / size.width, 11.5 + 0.001)
        }
    }

    func testProviderRequestsKeepKeysOutOfURLsAndUseCorrectFormats() throws {
        for provider in AIProvider.allCases {
            let configuration = AIConfiguration(
                provider: provider, model: "vision-model",
                endpoint: "https://example.com/v1/chat/completions")
            let request = try AIStyleGenerator.request(
                prompt: "Return JSON", images: [Data([1, 2, 3])], configuration: configuration,
                key: "test-key")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertFalse(request.url!.absoluteString.contains("test-key"))
            let body = try XCTUnwrap(
                JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            switch provider {
            case .google:
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "test-key")
                XCTAssertNotNil(body["contents"])
            case .anthropic:
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                XCTAssertNotNil(body["messages"])
            case .openAI:
                XCTAssertEqual(body["store"] as? Bool, false)
                XCTAssertNotNil(body["input"])
            case .generic: XCTAssertNotNil(body["messages"])
            }
        }
        XCTAssertThrowsError(
            try AIConfiguration(provider: .generic, model: "test", endpoint: "http://example.com")
                .validatedURL())
        XCTAssertNotEqual(
            AIConfiguration(provider: .generic, endpoint: "https://one.com").credentialAccount,
            AIConfiguration(provider: .generic, endpoint: "https://two.com").credentialAccount)
    }

    func testCustomProviderAcceptsNamespacedModelIDs() throws {
        let configuration = AIConfiguration(
            provider: .generic, model: "vendor/vision-model",
            endpoint: "https://example.com/v1/chat/completions")
        XCTAssertEqual(try configuration.validatedURL().host, "example.com")
        XCTAssertThrowsError(
            try AIConfiguration(provider: .google, model: "vendor/vision-model").validatedURL())
    }

    func testProviderResponsesAndColorValidation() throws {
        let fixtures: [(AIProvider, String)] = [
            (
                .google,
                #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"ignore"},{"text":"{}"}]}}]}"#
            ),
            (.anthropic, #"{"content":[{"type":"text","text":"{}"}]}"#),
            (.openAI, #"{"output":[{"content":[{"type":"output_text","text":"{}"}]}]}"#),
            (.generic, #"{"choices":[{"message":{"content":"{}"}}]}"#),
        ]
        for (provider, json) in fixtures {
            XCTAssertEqual(
                try AIStyleGenerator.responseText(Data(json.utf8), provider: provider), "{}")
            XCTAssertThrowsError(
                try AIStyleGenerator.responseText(Data("{}".utf8), provider: provider))
        }
        XCTAssertThrowsError(try StyleColor(hex: "not-a-color"))
        let background = try StyleColor(hex: "#777777")
        XCTAssertGreaterThanOrEqual(
            try StyleColor(hex: "#777777").readable(on: background).contrast(with: background), 3.5)
        let black = try StyleColor(hex: "#000000")
        XCTAssertEqual(try StyleColor(hex: "#656565").readable(on: black).hex, "#656565")
    }

    func testReadingSummaryShowsFormatAndDate() {
        var book = Book(
            id: 1, title: "Fixture", author: "Author", finished: "2026-01-01", format: "Listened")
        XCTAssertEqual(book.readingSummary(dateFormat: .monthName), "Audiobook • Jan 01, 2026")
        book.format = "Read"
        book.finished = nil
        book.isReading = true
        XCTAssertEqual(book.readingSummary(dateFormat: .monthName), "Physical")
    }

    @MainActor
    func testColumnPagesAlignRowsOfDifferentLengths() {
        let books = (1...9).map { Book(id: $0, title: "Book \($0)", author: "Author") }
        let upper = BookPresentation.columnPages(books: books, width: 1600, rowHeight: 300)
        let lower = BookPresentation.columnPages(
            books: Array(books.prefix(5)), width: 1600, rowHeight: 300)
        XCTAssertEqual(upper.first?.books.count, 8)
        XCTAssertEqual(upper.map(\.books.count), [8, 1])
        XCTAssertEqual(lower.map(\.books.count), [5])
        let upperSize = upper[0].dimensions[1]
        XCTAssertEqual(upperSize, lower[0].dimensions[1], "Both rows use the same column width")
        XCTAssertEqual((upperSize?.width ?? 0) * 8 + ShelfLayout.gap * 7, 1600, accuracy: 0.01)
    }

    func testDetailCoverPrefersLargePortraitToSquareAndThumbnails() {
        let small = CoverImage(
            url: URL(string: "https://example.com/small"), width: 128, height: 197)
        let square = CoverImage(
            url: URL(string: "https://example.com/audio"), width: 3000, height: 3000)
        let portrait = CoverImage(
            url: URL(string: "https://example.com/print"), width: 978, height: 1500)
        XCTAssertEqual(HardcoverClient.bestCover(in: [small, square, portrait])?.url, portrait.url)
        XCTAssertNil(
            HardcoverClient.bestCover(in: [square, small]),
            "Square art and thumbnails are not covers")
        let headshot = CoverImage(
            url: URL(string: "https://example.com/author"), width: 200, height: 202)
        XCTAssertNil(HardcoverClient.coverURLs(edition: nil, book: headshot).preferred)
        XCTAssertNil(HardcoverClient.bestCover(in: []))

        let edition = CoverImage(
            url: URL(string: "https://example.com/edition"), width: 850, height: 1300)
        let sharper = CoverImage(
            url: URL(string: "https://example.com/default"), width: 1600, height: 2400)
        let choice = HardcoverClient.coverURLs(edition: edition, book: portrait)
        XCTAssertEqual(choice.preferred, edition.url, "A similar-size edition wins")
        XCTAssertEqual(choice.alternate, portrait.url)
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: edition, book: sharper).preferred, sharper.url,
            "A clearly larger default wins")
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: nil, book: portrait).preferred, portrait.url)
        XCTAssertNil(HardcoverClient.coverURLs(edition: nil, book: portrait).alternate)

        let otherPrint = CoverImage(
            url: URL(string: "https://example.com/other-print"), width: 800, height: 1200)
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: square, book: nil, otherEditions: [otherPrint])
                .preferred, otherPrint.url,
            "Another edition's portrait cover replaces a square audiobook image")
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: edition, book: nil, otherEditions: [otherPrint])
                .preferred, edition.url,
            "The reader's edition wins against a similar cover from another edition")
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: square, book: small).preferred, square.url,
            "A large square image beats no cover")
        XCTAssertNil(HardcoverClient.coverURLs(edition: square, book: small).alternate)
        XCTAssertEqual(
            HardcoverClient.coverURLs(
                edition: edition, book: nil, otherEditions: [otherPrint],
                editionIsInLanguage: false
            )
            .preferred, otherPrint.url,
            "An edition in another language loses to a cover in the reader's language")
        XCTAssertEqual(
            HardcoverClient.coverURLs(edition: edition, book: nil, editionIsInLanguage: false)
                .preferred, edition.url,
            "It still beats no cover")
    }

    func testSavedCoversStayUnlessALowQualityCoverHasASharpReplacement() {
        func cover(_ name: String, height: Int? = nil) -> CoverImage {
            CoverImage(
                url: URL(string: "https://example.com/\(name)"),
                width: height.map { $0 * 2 / 3 }, height: height)
        }
        let low = cover("low", height: 600)
        let sharp = cover("sharp", height: 1500)
        let fair = cover("fair", height: 900)
        let unsized = cover("unsized")
        let thumbnail = cover("thumbnail", height: 197)
        let saved = (preferred: low.url, alternate: URL(string: "https://example.com/saved"))
        func choice(_ images: [CoverImage], previous: (preferred: URL?, alternate: URL?)?)
            -> (preferred: URL?, alternate: URL?)
        {
            HardcoverClient.coverURLs(
                edition: nil, book: images.first, otherEditions: Array(images.dropFirst()),
                previous: previous)
        }

        XCTAssertEqual(
            choice([sharp], previous: nil).preferred, sharp.url, "A new book takes the new cover")
        XCTAssertEqual(
            choice([sharp], previous: (nil, saved.alternate)).preferred, sharp.url,
            "A book without a saved cover takes the new cover")
        let kept = choice([sharp], previous: saved)
        XCTAssertEqual(kept.preferred, low.url, "A saved cover missing from the sync stays")
        XCTAssertEqual(kept.alternate, saved.alternate)
        XCTAssertEqual(
            choice([low, sharp], previous: saved).preferred, sharp.url,
            "A low-quality cover upgrades to one at least 1000 pixels tall")
        XCTAssertEqual(
            choice([low, fair], previous: saved).preferred, low.url,
            "A cover under 1000 pixels is no upgrade")
        XCTAssertEqual(
            choice([thumbnail, unsized], previous: (thumbnail.url, nil)).preferred,
            thumbnail.url, "A cover without a reported height is never an upgrade")
        XCTAssertEqual(
            choice([unsized, sharp], previous: (unsized.url, nil)).preferred, unsized.url,
            "A saved cover without a reported height is never replaced")
    }

    func testGenresAndCommunityRatingsRemainSeparateFromPersonalScore() throws {
        let json =
            #"[{"id":1,"rating":5,"book":{"id":10,"title":"Test","rating":3.7,"ratings_count":20,"ratings_distribution":[{"rating":3.5,"count":12},{"rating":4,"count":8}],"cached_tags":{"Genre":[{"tag":"Fiction","count":10},{"tag":"Fantasy","count":5}]}}}]"#
        let books = HardcoverClient.normalize(
            try JSONDecoder().decode([UserBook].self, from: Data(json.utf8)))
        XCTAssertEqual(books.first?.genres, ["Fantasy"])
        XCTAssertEqual(books.first?.rating, 5)
        XCTAssertEqual(books.first?.communityRating, 3.7)
        XCTAssertEqual(books.first?.ratingDistribution?.reduce(0) { $0 + $1.count }, 20)
        let unrated =
            #"[{"id":2,"book":{"id":11,"title":"Unrated","rating":0,"ratings_count":0}}]"#
        XCTAssertNil(
            HardcoverClient.normalize(
                try JSONDecoder().decode([UserBook].self, from: Data(unrated.utf8))
            )
            .first?
            .communityRating, "Hardcover's 0 average for an unrated book shows no rating")
    }

    func testRatingsReadTheSameInEveryView() {
        XCTAssertEqual(RatingText.stars(4.5), "★4.5")
        XCTAssertEqual(RatingText.stars(4), "★4")
        XCTAssertEqual(RatingText.stars(3.75), "★3.8")
    }

    func testAppearanceOverrideAndSystemDefault() {
        XCTAssertNil(AppAppearance.system.colorScheme)
        XCTAssertEqual(AppAppearance.light.colorScheme, .light)
        XCTAssertEqual(AppAppearance.dark.colorScheme, .dark)
    }

    func testUnknownSavedChoicesKeepTheOtherPreferences() throws {
        let saved = Data(
            #"{"enabled":["My Shelf","Retired View","Feed"],"readerID":7,"comparisonOrder":"Retired order","sharedReadsSort":"Rating disagreement","comparisonCount":25,"ambientViews":["Book Club","Retired View"],"ambientExcludesShelf":true,"ambientMinutes":15,"sessionMinutes":60,"offeredViews":["My Shelf","Retired View"]}"#
                .utf8)
        let preferences = try JSONDecoder().decode(ViewPreferences.self, from: saved)
        XCTAssertEqual(preferences.enabled, [.shelf, .following])
        XCTAssertEqual(preferences.readerID, 7)
        XCTAssertEqual(preferences.comparisonOrder, ViewPreferences().comparisonOrder)
        XCTAssertEqual(preferences.sharedReadsSort, .disagreement)
        XCTAssertEqual(preferences.comparisonCount, 25)
        XCTAssertEqual(preferences.ambientViews, [.shared])
        XCTAssertEqual(preferences.ambientExcludesShelf, true)
        XCTAssertEqual(preferences.ambientMinutes, 15)
        XCTAssertEqual(preferences.sessionMinutes, 60)
        XCTAssertEqual(preferences.offeredViews, [.shelf])
        XCTAssertEqual(
            try JSONDecoder()
                .decode(ViewPreferences.self, from: JSONEncoder().encode(preferences)),
            preferences)

        let shelf = try JSONDecoder()
            .decode(ShelfPreferences.self, from: Data(#"{"sort":"Retired","reversed":true}"#.utf8))
        XCTAssertEqual(shelf.sort, .dateRead)
        XCTAssertTrue(shelf.reversed)
    }

    func testShelfPaletteVariants() {
        let darkWood = ShelfPalette(isDark: true)
        XCTAssertTrue(darkWood.isWood)
        XCTAssertEqual(darkWood.woodAsset, "WalnutWood")
        XCTAssertEqual(darkWood.woodOpacity, 0.24)

        let lightWood = ShelfPalette(isDark: false)
        XCTAssertTrue(lightWood.isWood)
        XCTAssertEqual(lightWood.woodAsset, "OakWood")
        XCTAssertEqual(lightWood.woodOpacity, 0.42)

        let darkPlain = ShelfPalette(isDark: true, isWood: false)
        XCTAssertFalse(darkPlain.isWood)
        XCTAssertEqual(darkPlain.wallTop, darkPlain.wallBottom)

        let lightPlain = ShelfPalette(isDark: false, isWood: false)
        XCTAssertFalse(lightPlain.isWood)
        XCTAssertEqual(lightPlain.wallTop, lightPlain.wallBottom)
        XCTAssertNotEqual(darkPlain.shelf, darkWood.shelf)
        XCTAssertNotEqual(lightPlain.shelf, lightWood.shelf)
    }

    func testTopShelfPosterDimsTheUnreadPartAndBleedsLightLeft() throws {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: 100, height: 150, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
        let png = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg = try XCTUnwrap(TopShelfPoster.sweep(png as Data, progress: 0.4))
        let image = try XCTUnwrap(
            CGImageSourceCreateWithData(jpeg as CFData, nil)
                .flatMap {
                    CGImageSourceCreateImageAtIndex($0, 0, nil)
                })
        func brightness(x: Int) throws -> UInt8 {
            var pixel: [UInt8] = [0, 0, 0, 0]
            let sample = try XCTUnwrap(
                CGContext(
                    data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            sample.draw(image, in: CGRect(x: -x, y: -75, width: 100, height: 150))
            return pixel[0]
        }
        // Gray converts to sRGB on drawing, so compare against the measured read part.
        let read = Int(try brightness(x: 20))
        XCTAssertEqual(
            read, Int(try brightness(x: 5)), accuracy: 3, "The read part keeps its color")
        XCTAssertGreaterThan(
            Int(try brightness(x: 38)), read + 10, "Light bleeds left from the reader's place")
        XCTAssertLessThan(Int(try brightness(x: 70)), read * 3 / 4, "The unread part dims")
    }

    func testTopShelfContentUsesPostersAndValidatedBookLinks() throws {
        let books = (1...12)
            .map {
                TopShelfBook(
                    id: $0, title: "Book \($0)",
                    imageURL: URL(string: "https://example.com/\($0).jpg")!)
            }
        let content = try XCTUnwrap(TopShelfSnapshot.content(for: books))
        XCTAssertEqual(content.sections.first?.items.count, 10)
        let item = try XCTUnwrap(content.sections.first?.items.first)
        XCTAssertEqual(item.imageShape, .poster)
        XCTAssertEqual(item.displayAction?.url, URL(string: "bookworms://book/1"))
        XCTAssertEqual(BookLink.id(from: books[0].actionURL), 1)
        XCTAssertNil(TopShelfSnapshot.content(for: []))
        var reading = books[0]
        reading.progress = 0.4
        let split = try XCTUnwrap(TopShelfSnapshot.content(for: [reading, books[1]]))
        XCTAssertEqual(split.sections.map(\.title), ["Now reading", "Recently read"])
        XCTAssertEqual(
            split.sections[0].items.first?.imageURL(for: .screenScale1x), reading.imageURL)
        XCTAssertEqual(split.sections[0].items.first?.playbackProgress, 0)
        reading.showsNativeProgress = true
        let native = try XCTUnwrap(TopShelfSnapshot.content(for: [reading]))
        XCTAssertEqual(
            native.sections[0].items.first?.playbackProgress, 0.4,
            "The horizontal style uses Top Shelf's native progress bar")
        reading.showsNativeProgress = nil
        var unstarted = books[2]
        unstarted.isReading = true
        let invalid = [
            TopShelfBook(id: 0, title: "No ID", imageURL: books[3].imageURL),
            TopShelfBook(
                id: 14, title: "Plain HTTP", imageURL: URL(string: "http://example.com/14.jpg")!),
        ]
        let current = try XCTUnwrap(TopShelfSnapshot.content(for: invalid + [unstarted, books[1]]))
        XCTAssertEqual(current.sections.map(\.title), ["Now reading", "Recently read"])
        XCTAssertEqual(
            current.sections.flatMap(\.items).map(\.identifier), ["3", "2"],
            "A current read without progress is still current, and invalid books are left out")
        XCTAssertEqual(current.sections[0].items.first?.playbackProgress, 0)
        reading.posterURL = URL(filePath: "/tmp/1-400.jpg")
        let swept = try XCTUnwrap(TopShelfSnapshot.content(for: [reading]))
        XCTAssertEqual(
            swept.sections[0].items.first?.imageURL(for: .screenScale1x), reading.posterURL)
        for value in [
            "https://book/1", "bookworms://other/1", "bookworms://book/-1",
            "bookworms://book/1?token=x", "bookworms://book/1/2",
        ] {
            XCTAssertNil(BookLink.id(from: URL(string: value)!))
        }
    }

}
