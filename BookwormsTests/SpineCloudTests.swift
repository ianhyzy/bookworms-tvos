import CloudKit
import XCTest

@testable import Bookworms

final class SpineCloudTests: XCTestCase {
    private func book(id: Int = 7) -> Book {
        Book(
            id: id, title: "Wyke", author: "Tamsin Vellor",
            coverURL: URL(string: "https://example.test/catalog.jpg"),
            detailCoverURL: URL(string: "https://example.test/edition.jpg"))
    }

    private func design(
        for book: Book, accountID: String = "42", typeface: String = "serif",
        foregroundHex: String = "#FFFFFF"
    ) -> SpineDesignV1 {
        SpineDesignV1(
            version: 1, accountID: accountID, bookID: book.id,
            workItemHash: SpineCloudIdentity.workItemHash(accountID: accountID, book: book),
            coverHash: String(repeating: "a", count: 64), generatorVersion: "local-1",
            generatedAt: Date(timeIntervalSince1970: 1_780_000_000),
            backgroundHex: "#123456", foregroundHex: foregroundHex,
            accentHex: "#ABCDEF", typeface: typeface, weight: 600, uppercase: false)
    }

    func testRecordIdentityAndMetadataHashMatchMacContract() {
        let book = book()
        XCTAssertEqual(
            SpineCloudIdentity.designRecordID(accountID: "42", bookID: 7).recordName,
            "spine-design-v1-755dac3729029e2e2976249c4e03b160c699ef71f296c346e22183dc23503c33")
        XCTAssertEqual(
            SpineCloudIdentity.workItemHash(accountID: "42", book: book),
            "aefaaf3fe90bbd71ba5963a0fcbd0671eaa32cf5cc0d14938dfc68e4500cddac")
    }

    func testDesignRejectsWrongAccountMetadataAndUnreadableStyle() {
        let book = book()
        XCTAssertTrue(design(for: book).isValid(accountID: "42", book: book))
        XCTAssertFalse(design(for: book).isValid(accountID: "other", book: book))
        XCTAssertFalse(
            design(for: book, typeface: "external-font").isValid(accountID: "42", book: book))
        XCTAssertFalse(
            design(for: book, foregroundHex: "#112233")
                .isValid(
                    accountID: "42", book: book))
        var changed = book
        changed.detailCoverURL = URL(string: "https://example.test/replaced.jpg")
        XCTAssertFalse(design(for: book).isValid(accountID: "42", book: changed))
    }

    func testValidatedDesignPersistsForOfflineReadAndPrunesOtherAccounts() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        try await database.put(design(for: book))
        let online = SpineCloudStore(database: database, cacheURL: cacheURL)
        let read = try await online.designs(accountID: "42", books: [book, self.book(id: 8)])
        XCTAssertEqual(read.values[7]?.typeface, "serif")
        XCTAssertTrue(read.isComplete, "A book without a design still counts as read")

        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let offlineRead = try await offline.designs(accountID: "42", books: [book])
        XCTAssertEqual(offlineRead.values[7]?.coverHash, String(repeating: "a", count: 64))
        XCTAssertFalse(offlineRead.isComplete, "A cached read is not complete")
        let other = try await offline.designs(accountID: "other", books: [book]).values
        XCTAssertTrue(other.isEmpty)
        let cache = try JSONDecoder()
            .decode(
                [String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertTrue(cache.isEmpty)
    }

    func testCompanionFontFieldsSurviveCacheAndBoundValidation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        var styled = design(for: book)
        styled.fontFamily = "EB Garamond"
        styled.fontPostScriptName = "EBGaramond-SemiBold"
        styled.instanceWeight = 600
        styled.provenance = "series-reuse:12"
        let database = FakeSpineDatabase()
        try await database.put(styled)
        _ = try await SpineCloudStore(database: database, cacheURL: cacheURL)
            .designs(accountID: "42", books: [book])
        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let retained = try await offline.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(retained[7], styled)

        var unbounded = styled
        unbounded.instanceWeight = 650
        XCTAssertFalse(unbounded.isValid(accountID: "42", book: book))
        unbounded = styled
        unbounded.fontFamily = String(repeating: "A", count: 81)
        XCTAssertFalse(unbounded.isValid(accountID: "42", book: book))
        unbounded = styled
        unbounded.provenance = "two\nlines"
        XCTAssertFalse(unbounded.isValid(accountID: "42", book: book))
    }

    func testCoverChoiceRecordNamesMatchIPhoneContract() {
        XCTAssertEqual(
            SpineCloudIdentity.coverChoiceRecordID(accountID: "42", bookID: 7).recordName,
            "cover-choice-v1-755dac3729029e2e2976249c4e03b160c699ef71f296c346e22183dc23503c33")
        XCTAssertEqual(
            SpineCloudIdentity.coverChoiceRecordID(accountID: "reader-1", bookID: 1234).recordName,
            "cover-choice-v1-83b1cd81db89961507083cb1fbc2f11d5a9e8a15e91f50b048ca7f7c9b2f3b1a")
    }

    func testCoverChoiceRejectsUnsafeURLsAndOtherBooks() throws {
        let book = book()
        func choice(_ url: String, accountID: String = "42", bookID: Int = 7, edition: Int? = 3)
            -> CoverChoiceV1
        {
            CoverChoiceV1(
                version: 1, accountID: accountID, bookID: bookID, coverURL: URL(string: url)!,
                editionID: edition, chosenAt: Date(timeIntervalSince1970: 1_780_000_000))
        }
        XCTAssertTrue(
            choice("https://assets.hardcover.app/edition.jpg").isValid(accountID: "42", book: book))
        XCTAssertTrue(
            choice("https://assets.hardcover.app/a.jpg", edition: nil)
                .isValid(accountID: "42", book: book))
        for url in [
            "http://assets.hardcover.app/a.jpg", "https://user@assets.hardcover.app/a.jpg",
            "https://assets.hardcover.app:8443/a.jpg", "https://assets.hardcover.app/a.jpg#x",
            "https://localhost/a.jpg", "https://nas.local/a.jpg", "https://tv.internal/a.jpg",
            "https://192.168.1.2/a.jpg", "https://[::1]/a.jpg", "https://intranet/a.jpg",
        ] {
            XCTAssertFalse(choice(url).isValid(accountID: "42", book: book), url)
        }
        XCTAssertFalse(
            choice("https://assets.hardcover.app/a.jpg", edition: 0)
                .isValid(accountID: "42", book: book))
        XCTAssertFalse(
            choice("https://assets.hardcover.app/a.jpg", bookID: 8)
                .isValid(accountID: "42", book: book))
        XCTAssertFalse(
            choice("https://assets.hardcover.app/a.jpg").isValid(accountID: "other", book: book))

        // The iPhone omits `editionID` when the cover belongs to no edition.
        let payload = Data(
            #"{"version":1,"accountID":"42","bookID":7,"coverURL":"https://assets.hardcover.app/a.jpg","chosenAt":801000000.5}"#
                .utf8)
        let decoded = try JSONDecoder().decode(CoverChoiceV1.self, from: payload)
        XCTAssertNil(decoded.editionID)
        XCTAssertTrue(decoded.isValid(accountID: "42", book: book))
    }

    func testCoverChoiceCachesOfflineAndDeletionRestoresDefaultCover() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let choice = CoverChoiceV1(
            version: 1, accountID: "42", bookID: 7,
            coverURL: URL(string: "https://assets.hardcover.app/edition.jpg")!, editionID: 3,
            chosenAt: Date(timeIntervalSince1970: 1_780_000_000))
        let database = FakeSpineDatabase()
        try await database.put(choice)
        try await database.put(design(for: book))
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        let fetched = try await store.coverChoices(accountID: "42", books: [book])
        XCTAssertEqual(fetched.values[7], choice)
        XCTAssertTrue(fetched.isComplete)
        let designs = try await store.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(designs.count, 1, "Designs and choices keep separate caches")

        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let retained = try await offline.coverChoices(accountID: "42", books: [book])
        XCTAssertEqual(retained.values[7], choice)
        XCTAssertFalse(retained.isComplete, "A cached choice is not a complete read")

        await database.deleteCoverChoice(accountID: "42", bookID: 7)
        let cleared = try await store.coverChoices(accountID: "42", books: [book]).values
        XCTAssertTrue(cleared.isEmpty)
        let cache = try JSONDecoder()
            .decode(
                [String: CoverChoiceV1].self,
                from: Data(contentsOf: directory.appending(path: "cover-choices-v1.json")))
        XCTAssertTrue(cache.isEmpty)
        let keptDesigns = try await offline.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(keptDesigns.count, 1)
    }

    func testEmptyAccountSelectionPrunesPriorAccountCacheWhileOffline() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        try await database.put(design(for: book))
        let online = SpineCloudStore(database: database, cacheURL: cacheURL)
        let populated = try await online.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(populated.count, 1)

        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let pruned = try await offline.designs(accountID: "other", books: []).values
        XCTAssertTrue(pruned.isEmpty)
        let cache = try JSONDecoder()
            .decode(
                [String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertTrue(cache.isEmpty)
    }

    func testInvalidCachedMetadataIsPrunedWithoutCloudAccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        try await database.put(design(for: book))
        let online = SpineCloudStore(database: database, cacheURL: cacheURL)
        let populated = try await online.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(populated.count, 1)

        var changed = book
        changed.detailCoverURL = URL(string: "https://example.test/replaced.jpg")
        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let pruned = try await offline.designs(accountID: "42", books: [changed]).values
        XCTAssertTrue(pruned.isEmpty)
        let cache = try JSONDecoder()
            .decode(
                [String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertTrue(cache.isEmpty)
    }

    func testOlderCloudReadCannotRestoreCacheAfterHardcoverIsCleared() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        try await database.put(design(for: book))
        await database.holdNextBatch()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        let olderRead = Task { try await store.designs(accountID: "42", books: [book]).values }
        await database.waitForHeldBatch()

        _ = try await store.designs(accountID: "", books: [])
        await database.releaseHeldBatch()
        do {
            _ = try await olderRead.value
            XCTFail("An older account read must not return after the cache is cleared")
        } catch is CancellationError {
            // The newer selection supersedes the suspended read.
        }

        let cache = try JSONDecoder()
            .decode(
                [String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertTrue(cache.isEmpty)
    }

    func testMalformedCurrentRecordEvictsPreviouslyCachedDesign() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        try await database.put(design(for: book))
        let initial = try await store.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(initial.count, 1)

        try await database.put(design(for: book, typeface: "external-font"))
        let refreshed = try await store.designs(accountID: "42", books: [book]).values
        XCTAssertTrue(refreshed.isEmpty)
        let cache = try JSONDecoder()
            .decode(
                [String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertTrue(cache.isEmpty)
    }

    func testLatestSavedDesignReplacesCachedDesignFromAnotherGenerator() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = book()
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        try await database.put(design(for: book))
        _ = try await store.designs(accountID: "42", books: [book])

        let base = design(for: book, typeface: "sans", foregroundHex: "#000000")
        let latest = SpineDesignV1(
            version: 1, accountID: "42", bookID: book.id, workItemHash: base.workItemHash,
            coverHash: base.coverHash, generatorVersion: "ios-pcc-v1",
            generatedAt: base.generatedAt.addingTimeInterval(60), backgroundHex: "#40FFC0",
            foregroundHex: "#000000", accentHex: "#123456", typeface: "sans", weight: 700,
            uppercase: true, fontFamily: "Inter", fontPostScriptName: "Inter-Bold",
            instanceWeight: 700)
        try await database.put(latest)
        let refreshed = try await store.designs(accountID: "42", books: [book]).values
        XCTAssertEqual(refreshed[7], latest)
        let cache = try JSONDecoder()
            .decode([String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertEqual(Array(cache.values), [latest])
    }

    func testIndividualFailureDoesNotHideLaterValidDesign() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = book(id: 1)
        let second = book(id: 2)
        let database = FakeSpineDatabase()
        await database.failRecord(for: first, with: CKError(.permissionFailure))
        try await database.put(design(for: second))

        let fetched = try await SpineCloudStore(database: database, cacheURL: cacheURL)
            .designs(accountID: "42", books: [first, second])
        XCTAssertEqual(fetched.values.keys.sorted(), [2])
        XCTAssertFalse(fetched.isComplete, "A failed record leaves the read incomplete")
        let persisted = try JSONDecoder()
            .decode([String: SpineDesignV1].self, from: Data(contentsOf: cacheURL))
        XCTAssertEqual(persisted.count, 1)
    }

    func testCompletedBatchPersistsWhenFollowingBatchIsCancelled() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let books = (1...101).map { book(id: $0) }
        let database = FakeSpineDatabase()
        try await database.put(design(for: books[0]))
        await database.failBatch(number: 2, with: CancellationError())
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        do {
            _ = try await store.designs(accountID: "42", books: books)
            XCTFail("Expected a cancelled second batch")
        } catch is CancellationError {
            let offline = SpineCloudStore(
                database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
            let retained = try await offline.designs(accountID: "42", books: books).values
            XCTAssertEqual(retained.keys.sorted(), [1])
        }
    }

    func testFailedBatchReturnsEarlierBatchesAsAnIncompleteRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let books = (1...101).map { book(id: $0) }
        let database = FakeSpineDatabase()
        try await database.put(design(for: books[0]))
        await database.failBatch(number: 2, with: CKError(.serviceUnavailable))
        let read = try await SpineCloudStore(database: database, cacheURL: cacheURL)
            .designs(accountID: "42", books: books)
        XCTAssertEqual(read.values.keys.sorted(), [1])
        XCTAssertFalse(read.isComplete)
    }

    private let cityWatch = SeriesLookKey(seriesID: 1018, group: "City Watch|terrypratchett")

    private func look(
        _ key: SeriesLookKey? = nil, backgroundHex: String = "#1A2B3C", weight: Int = 700
    ) -> SeriesLookV1 {
        let key = key ?? cityWatch
        return SeriesLookV1(
            accountID: "42", seriesID: key.seriesID, group: key.group, sourceBookID: 123,
            origin: "ios-pcc-v2", createdAt: Date(timeIntervalSince1970: 1_780_000_000),
            backgroundHex: backgroundHex, foregroundHex: "#F0E0D0", accentHex: "#C0A060",
            typeface: "serif", weight: weight, uppercase: false, fontFamily: "EB Garamond",
            fontPostScriptName: "EBGaramond-Bold", instanceWeight: 700)
    }

    func testSeriesRecordNamesMatchIPhoneContract() {
        XCTAssertEqual(
            SpineCloudIdentity.seriesLookRecordID(accountID: "42", key: cityWatch).recordName,
            "series-look-v1-f6b8bd60e3d149603964e4149bb554dfad824022ea2eb99f8ca02e5708be48b1")
        XCTAssertEqual(
            SpineCloudIdentity.seriesLookRecordID(
                accountID: "reader-1", key: SeriesLookKey(seriesID: 2001, group: "|mattdinniman")
            )
            .recordName,
            "series-look-v1-6e2279d0948162ceac3aa23fc9b1358452aa321064eb41d5e87182e41e94a104")
        XCTAssertEqual(
            SpineCloudIdentity.seriesLinkRecordID(accountID: "42", bookID: 7).recordName,
            "series-link-v1-755dac3729029e2e2976249c4e03b160c699ef71f296c346e22183dc23503c33")
    }

    func testSeriesLookPayloadDecodesAndFollowsTheDesignLookRules() throws {
        let json = #"""
            {"version": 1, "accountID": "42", "seriesID": 1018,
             "group": "City Watch|terrypratchett", "sourceBookID": 123, "origin": "ios-pcc-v2",
             "createdAt": 801000000, "backgroundHex": "#1A2B3C", "foregroundHex": "#F0E0D0",
             "accentHex": "#C0A060", "typeface": "serif", "weight": 700, "uppercase": false,
             "fontFamily": "EB Garamond", "fontPostScriptName": "EBGaramond-Bold",
             "instanceWeight": 700}
            """#
        let decoded = try JSONDecoder().decode(SeriesLookV1.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.isValid(accountID: "42", key: cityWatch))
        XCTAssertNil(decoded.editedAt)
        XCTAssertEqual(
            try JSONDecoder().decode(SeriesLookV1.self, from: JSONEncoder().encode(decoded)),
            decoded)

        XCTAssertFalse(look().isValid(accountID: "other", key: cityWatch))
        XCTAssertFalse(
            look().isValid(accountID: "42", key: SeriesLookKey(seriesID: 1018, group: "|")))
        XCTAssertFalse(look(weight: 650).isValid(accountID: "42", key: cityWatch))
        XCTAssertFalse(
            look(backgroundHex: "#E0D0C0").isValid(accountID: "42", key: cityWatch),
            "Text needs 3.5:1 contrast")
        XCTAssertFalse(
            look(backgroundHex: "#1a2b3c").isValid(accountID: "42", key: cityWatch))
        let long = SeriesLookKey(seriesID: 1018, group: String(repeating: "a", count: 201))
        XCTAssertFalse(look(long).isValid(accountID: "42", key: long))
        var blank = look()
        blank = SeriesLookV1(
            accountID: "42", seriesID: 1018, group: cityWatch.group, sourceBookID: 123,
            origin: " ", createdAt: blank.createdAt, backgroundHex: blank.backgroundHex,
            foregroundHex: blank.foregroundHex, accentHex: blank.accentHex, typeface: "serif",
            weight: 700, uppercase: false)
        XCTAssertFalse(blank.isValid(accountID: "42", key: cityWatch), "An origin is required")
        let unnumbered = SeriesLookKey(seriesID: 0, group: cityWatch.group)
        XCTAssertFalse(look(unnumbered).isValid(accountID: "42", key: unnumbered))
        func custom(accountID: String, origin: String) -> SeriesLookV1 {
            SeriesLookV1(
                accountID: accountID, seriesID: 1018, group: cityWatch.group, sourceBookID: 123,
                origin: origin, createdAt: blank.createdAt, backgroundHex: "#1A2B3C",
                foregroundHex: "#F0E0D0", accentHex: "#C0A060", typeface: "serif", weight: 700,
                uppercase: false)
        }
        let longAccount = String(repeating: "4", count: 513)
        XCTAssertFalse(
            custom(accountID: longAccount, origin: "ios-pcc-v2")
                .isValid(accountID: longAccount, key: cityWatch))
        XCTAssertFalse(
            custom(accountID: "42", origin: "two\nlines").isValid(accountID: "42", key: cityWatch),
            "An origin is one line")
        XCTAssertFalse(
            custom(accountID: "42", origin: String(repeating: "o", count: 81))
                .isValid(accountID: "42", key: cityWatch))
    }

    func testSeriesLookEditAndRemakeDatesDecodeAndMustBeFinite() throws {
        let json = #"""
            {"version": 1, "accountID": "42", "seriesID": 1018,
             "group": "City Watch|terrypratchett", "sourceBookID": 123, "origin": "ios-pcc-v2",
             "createdAt": 801000000, "editedAt": 801000060, "remadeAt": 801000120,
             "backgroundHex": "#1A2B3C", "foregroundHex": "#F0E0D0", "accentHex": "#C0A060",
             "typeface": "serif", "weight": 700, "uppercase": false}
            """#
        var decoded = try JSONDecoder().decode(SeriesLookV1.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.editedAt, Date(timeIntervalSinceReferenceDate: 801_000_060))
        XCTAssertEqual(decoded.remadeAt, Date(timeIntervalSinceReferenceDate: 801_000_120))
        XCTAssertTrue(decoded.isValid(accountID: "42", key: cityWatch))
        decoded.remadeAt = Date(timeIntervalSince1970: .infinity)
        XCTAssertFalse(decoded.isValid(accountID: "42", key: cityWatch))
    }

    func testSeriesLookProvenanceDecodesWhenPresentAndFollowsTheDesignRule() throws {
        let fields = #"""
            "version": 1, "accountID": "42", "seriesID": 1018,
            "group": "City Watch|terrypratchett", "sourceBookID": 123, "origin": "ios-pcc-v2",
            "createdAt": 801000000, "backgroundHex": "#1A2B3C", "foregroundHex": "#F0E0D0",
            "accentHex": "#C0A060", "typeface": "serif", "weight": 700, "uppercase": false
            """#
        func decode(_ extra: String = "") throws -> SeriesLookV1 {
            try JSONDecoder().decode(SeriesLookV1.self, from: Data("{\(fields)\(extra)}".utf8))
        }
        XCTAssertNil(try decode().provenance, "A look saved before the field decodes")
        let tiered = try decode(#", "provenance": "model:apple/on-device""#)
        XCTAssertEqual(tiered.provenance, "model:apple/on-device")
        XCTAssertTrue(tiered.isValid(accountID: "42", key: cityWatch))
        XCTAssertEqual(
            try JSONDecoder().decode(SeriesLookV1.self, from: JSONEncoder().encode(tiered)),
            tiered)
        XCTAssertNil(try decode(#", "provenance": null"#).provenance)

        var invalid = tiered
        invalid.provenance = "two\nlines"
        XCTAssertFalse(invalid.isValid(accountID: "42", key: cityWatch))
        invalid.provenance = String(repeating: "p", count: 81)
        XCTAssertFalse(invalid.isValid(accountID: "42", key: cityWatch))
        invalid.provenance = ""
        XCTAssertFalse(invalid.isValid(accountID: "42", key: cityWatch))
    }

    func testSeriesLinkPayloadDecodesAndValidatesItsBook() throws {
        let json = #"""
            {"version": 1, "accountID": "42", "bookID": 7, "linkedSeriesID": 2001,
             "standsAlone": false, "ownLook": true, "chosenAt": 801000000}
            """#
        let link = try JSONDecoder().decode(SeriesLinkV1.self, from: Data(json.utf8))
        XCTAssertEqual(link.linkedSeriesID, 2001)
        XCTAssertTrue(link.ownLook)
        XCTAssertEqual(link.seriesStyleChoice, false)
        XCTAssertTrue(link.isValid(accountID: "42", book: book()))
        XCTAssertFalse(link.isValid(accountID: "42", book: book(id: 8)))
        XCTAssertFalse(link.isValid(accountID: "other", book: book()))
        let optedIn = try JSONDecoder()
            .decode(
                SeriesLinkV1.self,
                from: Data(
                    #"{"version": 1, "accountID": "42", "bookID": 7, "standsAlone": false, "ownLook": false, "matchSeries": true, "chosenAt": 0}"#
                        .utf8))
        XCTAssertEqual(optedIn.seriesStyleChoice, true)
        XCTAssertFalse(optedIn.changesNothing)
        XCTAssertTrue(optedIn.isValid(accountID: "42", book: book()))
        let contradictory = SeriesLinkV1(
            accountID: "42", bookID: 7, ownLook: true, matchSeries: true,
            chosenAt: Date(timeIntervalSince1970: 0))
        XCTAssertFalse(contradictory.isValid(accountID: "42", book: book()))
        let unlinked = try JSONDecoder()
            .decode(
                SeriesLinkV1.self,
                from: Data(
                    #"{"version": 1, "accountID": "42", "bookID": 7, "standsAlone": true, "ownLook": false, "chosenAt": 0}"#
                        .utf8))
        XCTAssertNil(unlinked.linkedSeriesID)
        XCTAssertNil(unlinked.seriesStyleChoice)
        XCTAssertTrue(unlinked.isValid(accountID: "42", book: book()))
    }

    func testSeriesLinksAndLooksCacheForOfflineReads() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let link = SeriesLinkV1(
            accountID: "42", bookID: 7, standsAlone: true,
            chosenAt: Date(timeIntervalSince1970: 1_780_000_000))
        let database = FakeSpineDatabase()
        try await database.put(link)
        try await database.put(look())
        let online = SpineCloudStore(database: database, cacheURL: cacheURL)
        let links = try await online.seriesLinks(accountID: "42", books: [book()]).values
        let looks = try await online.seriesLooks(accountID: "42", keys: [cityWatch]).values
        XCTAssertEqual(links, [7: link])
        XCTAssertEqual(looks, [cityWatch: look()])

        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let cachedLinks = try await offline.seriesLinks(accountID: "42", books: [book()]).values
        let cachedLooks = try await offline.seriesLooks(accountID: "42", keys: [cityWatch])
            .values
        XCTAssertEqual(cachedLinks, [7: link])
        XCTAssertEqual(cachedLooks, [cityWatch: look()])
        let cleared = try await offline.seriesLooks(accountID: "", keys: []).values
        XCTAssertTrue(cleared.isEmpty)
        let afterClear = try await offline.seriesLooks(accountID: "42", keys: [cityWatch])
            .values
        XCTAssertTrue(afterClear.isEmpty, "An empty account clears the look cache")
    }

    func testPickedSeriesLinksKeepTheStoredOwnLookAndDeleteAChoiceOfNothing() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        func pick(
            _ series: Int?, ownLook: Bool = false, matchSeries: Bool? = nil,
            at seconds: TimeInterval = 0
        ) -> SeriesLinkV1 {
            SeriesLinkV1(
                accountID: "42", bookID: 7, linkedSeriesID: series, ownLook: ownLook,
                matchSeries: matchSeries,
                chosenAt: Date(timeIntervalSince1970: 1_780_000_000 + seconds))
        }
        try await store.setSeriesLink(pick(3), accountID: "42", bookID: 7)
        // The iPhone then keeps the book's own look, which the Apple TV's copy doesn't know.
        try await database.put(pick(3, ownLook: true, at: 30))
        try await store.setSeriesLink(pick(4, at: 60), accountID: "42", bookID: 7)
        let read = try await store.seriesLinks(accountID: "42", books: [book()]).values
        XCTAssertEqual(read, [7: pick(4, ownLook: true, at: 60)], "A pick changes only the series")
        let name =
            SpineCloudIdentity.seriesLinkRecordID(accountID: "42", bookID: 7).recordName
        let saved = await database.payload(named: name)
        let payload = try XCTUnwrap(saved)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(
            Set(object.keys),
            [
                "version", "accountID", "bookID", "linkedSeriesID", "standsAlone", "ownLook",
                "chosenAt",
            ])
        let cached = try await offline.seriesLinks(accountID: "42", books: [book()]).values
        XCTAssertEqual(cached, read, "A saved link is cached for offline reads")

        // Picking the shortest series keeps a link that keeps the book's own look.
        try await store.setSeriesLink(pick(nil, at: 90), accountID: "42", bookID: 7)
        let ownLook = try await store.seriesLinks(accountID: "42", books: [book()]).values
        XCTAssertEqual(ownLook, [7: pick(nil, ownLook: true, at: 90)])

        // An iPhone opt-in (`matchSeries == true`) stays when Apple TV picks another series or
        // returns to the shortest series.
        try await database.put(pick(3, matchSeries: true, at: 100))
        try await store.setSeriesLink(pick(nil, at: 110), accountID: "42", bookID: 7)
        let optedIn = try await store.seriesLinks(accountID: "42", books: [book()]).values
        XCTAssertEqual(optedIn, [7: pick(nil, matchSeries: true, at: 110)])

        // A copy that keeps an own look the iPhone since removed deletes the record.
        try await database.put(pick(4, at: 120))
        try await store.setSeriesLink(pick(nil, ownLook: true, at: 150), accountID: "42", bookID: 7)
        let deleted = await database.payload(named: name)
        XCTAssertNil(deleted)
        let afterDelete = try await offline.seriesLinks(accountID: "42", books: [book()]).values
        XCTAssertTrue(afterDelete.isEmpty, "A deleted link leaves the cache")
        try await store.setSeriesLink(pick(nil), accountID: "42", bookID: 7)
        let nothing = await database.payload(named: name)
        XCTAssertNil(nothing, "Choosing nothing for a book without a link saves nothing")

        // A link this app can't read, such as a newer version, is left as the iPhone saved it.
        var newer = pick(3, ownLook: true, at: 180)
        newer.version = 2
        try await database.put(newer)
        let unread = await database.payload(named: name)
        for series in [4, nil] {
            do {
                try await store.setSeriesLink(pick(series, at: 210), accountID: "42", bookID: 7)
                XCTFail("A pick must not replace or delete a link this app can't read")
            } catch CloudStorageError.incomplete {}
            let kept = await database.payload(named: name)
            XCTAssertEqual(kept, unread)
        }

        do {
            try await store.setSeriesLink(pick(3), accountID: "43", bookID: 7)
            XCTFail("A link for another account must not be saved")
        } catch CloudStorageError.incomplete {}
        do {
            try await offline.setSeriesLink(pick(3), accountID: "42", bookID: 7)
            XCTFail("Saving a link needs iCloud")
        } catch CloudStorageError.unavailable {}
    }

    func testRecordSavesRetryWhenAnotherDeviceChangesTheRecord() async throws {
        let link = SeriesLinkV1(
            accountID: "42", bookID: 7, linkedSeriesID: 3,
            chosenAt: Date(timeIntervalSince1970: 1_780_000_000))
        let worklist = SpineWorklistV1(
            accountID: "42", syncedAt: Date(timeIntervalSince1970: 1_780_000_000), bookIDs: [7])
        for conflicts in [2, 3] {
            let directory = FileManager.default.temporaryDirectory.appending(
                path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let database = FakeSpineDatabase()
            let store = SpineCloudStore(
                database: database, cacheURL: directory.appending(path: "spine-designs.json"))
            await database.failNextSaves(conflicts)
            do {
                try await store.setSeriesLink(link, accountID: "42", bookID: 7)
                XCTAssertEqual(conflicts, 2, "The third try saves")
            } catch CloudStorageError.conflict {
                XCTAssertEqual(conflicts, 3, "Three conflicts in a row give up")
            }
            await database.failNextSaves(conflicts)
            do {
                try await store.publish(worklist, merges: [:])
                XCTAssertEqual(conflicts, 2, "The third try saves")
            } catch CloudStorageError.conflict {
                XCTAssertEqual(conflicts, 3, "Three conflicts in a row give up")
            }
            let saves = await database.saveCount()
            XCTAssertEqual(saves, conflicts == 2 ? 2 : 0)
        }
    }

    func testAWriteDuringAnEarlierReadOfItsTypeStaysCached() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let other = SeriesLookKey(seriesID: 2001, group: "|tamsinvellor")

        // A read of book 7's link is suspended while book 8's link saves.
        let seven = book()
        await database.holdNextBatch()
        let linkRead = Task { try await store.seriesLinks(accountID: "42", books: [seven]) }
        await database.waitForHeldBatch()
        let link = SeriesLinkV1(
            accountID: "42", bookID: 8, linkedSeriesID: 3,
            chosenAt: Date(timeIntervalSince1970: 1_780_000_000))
        try await store.setSeriesLink(link, accountID: "42", bookID: 8)
        await database.releaseHeldBatch()
        do {
            _ = try await linkRead.value
            XCTFail("A read that started before the save must not save its copy of the cache")
        } catch is CancellationError {}
        let links = try await offline.seriesLinks(accountID: "42", books: [book(id: 8)]).values
        XCTAssertEqual(links, [8: link])

        // The same holds for a look created during a read of another group's look.
        await database.holdNextBatch()
        let lookRead = Task { try await store.seriesLooks(accountID: "42", keys: [other]) }
        await database.waitForHeldBatch()
        _ = try await store.createSeriesLook(look())
        await database.releaseHeldBatch()
        do {
            _ = try await lookRead.value
            XCTFail("A read that started before the save must not save its copy of the cache")
        } catch is CancellationError {}
        let looks = try await offline.seriesLooks(accountID: "42", keys: [cityWatch]).values
        XCTAssertEqual(looks, [cityWatch: look()])
    }

    func testAFailedLookBatchReadsAsIncomplete() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        try await database.put(look())
        let store = SpineCloudStore(
            database: database, cacheURL: directory.appending(path: "spine-designs.json"))
        let complete = try await store.seriesLooks(accountID: "42", keys: [cityWatch])
        XCTAssertEqual(complete.values, [cityWatch: look()])
        XCTAssertTrue(complete.isComplete)
        await database.failBatch(number: 2, with: CKError(.serviceUnavailable))
        let failed = try await store.seriesLooks(accountID: "42", keys: [cityWatch])
        XCTAssertEqual(failed.values, [cityWatch: look()], "A failed read keeps the cached look")
        XCTAssertFalse(failed.isComplete)
    }

    func testCreatingASeriesLookKeepsTheLookSavedFirst() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database, cacheURL: cacheURL)
        let first = try await store.createSeriesLook(look())
        XCTAssertEqual(first, look())
        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let cached = try await offline.seriesLooks(accountID: "42", keys: [cityWatch]).values
        XCTAssertEqual(cached[cityWatch], look(), "A created look is cached for offline reads")

        // Another device's later look loses to the saved one, which is never replaced.
        let later = SpineCloudStore(database: database, cacheURL: cacheURL)
        let kept = try await later.createSeriesLook(look(backgroundHex: "#000000"))
        XCTAssertEqual(kept, look())
        let saveCount = await database.saveCount()
        XCTAssertEqual(saveCount, 1)
        let read = try await later.seriesLooks(accountID: "42", keys: [cityWatch]).values
        XCTAssertEqual(read[cityWatch]?.backgroundHex, "#1A2B3C")
        do {
            _ = try await offline.createSeriesLook(look())
            XCTFail("Creating a look needs iCloud")
        } catch CloudStorageError.unavailable {}
    }

    func testWorklistPublishesFixedDataRecordWithoutReupload() async throws {
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database)
        let worklist = SpineWorklistV1(
            accountID: "42", syncedAt: Date(timeIntervalSince1970: 1_780_000_000),
            bookIDs: [7, 3, 7])
        try await store.publish(worklist, merges: [:])
        try await store.publish(worklist, merges: [:])
        let saved = try await store.worklist()
        let saveCount = await database.saveCount()
        let savedType = await database.savedType()
        XCTAssertEqual(saved?.bookIDs, [3, 7])
        XCTAssertEqual(saveCount, 1)
        XCTAssertEqual(savedType, "SpineWorklistV1")
    }

    func testOlderSameAccountWorklistCannotReplaceNewerButEqualDateCanClear() async throws {
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database)
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        try await store.publish(
            SpineWorklistV1(accountID: "42", syncedAt: date, bookIDs: [7]), merges: [:])
        try await store.publish(
            SpineWorklistV1(
                accountID: "42", syncedAt: date.addingTimeInterval(-1), bookIDs: [3]),
            merges: [:])
        let afterOlder = try await store.worklist()
        let firstSaveCount = await database.saveCount()
        XCTAssertEqual(afterOlder?.bookIDs, [7])
        XCTAssertEqual(firstSaveCount, 1)

        try await store.publish(
            SpineWorklistV1(accountID: "42", syncedAt: date, bookIDs: []), merges: [:])
        let afterDisable = try await store.worklist()
        let finalSaveCount = await database.saveCount()
        XCTAssertEqual(afterDisable?.bookIDs, [])
        XCTAssertEqual(finalSaveCount, 2)
    }

    /// A worklist never replaces another account's unless the merges absorb that account.
    func testPublishRefusesAnotherAccountsWorklistUnlessMerged() async throws {
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(database: database)
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        try await store.publish(
            SpineWorklistV1(accountID: "42", syncedAt: date, bookIDs: [7]), merges: [:])
        do {
            try await store.publish(
                SpineWorklistV1(accountID: "77", syncedAt: date, bookIDs: []), merges: [:])
            XCTFail("Another account's worklist is replaced")
        } catch CloudStorageError.otherAccount {}
        let kept = try await store.worklist()
        XCTAssertEqual(kept?.accountID, "42")

        try await store.publish(
            SpineWorklistV1(accountID: "77", syncedAt: date, bookIDs: [8]),
            merges: ["42": "77"])
        let merged = try await store.worklist()
        XCTAssertEqual(merged?.accountID, "77")
    }

    /// **Merge**'s copy creates the new account's missing records for the given books, with the
    /// account and design hash changed and other fields kept, and leaves existing records and
    /// the old account's records as they were.
    func testCopyRecordsCreatesOnlyMissingRecordsForTheNewAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        let store = SpineCloudStore(
            database: database, cacheURL: directory.appending(path: "spine-designs.json"))
        var shared = book(id: 7)
        shared.seriesID = 4242
        shared.seriesName = "Fictional Saga"
        let kept = book(id: 9)
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        try await database.put(design(for: shared))
        try await database.put(design(for: kept))
        try await database.put(design(for: book(id: 8)))
        try await database.put(design(for: kept, accountID: "77", typeface: "sans"))
        try await database.put(
            CoverChoiceV1(
                version: 1, accountID: "42", bookID: 7,
                coverURL: URL(string: "https://example.test/chosen.jpg")!, chosenAt: date))
        try await database.put(
            SeriesLinkV1(accountID: "42", bookID: 7, linkedSeriesID: 4242, chosenAt: date))
        let key = try XCTUnwrap(SeriesDesigns.lookKey(of: shared, link: nil))
        try await database.put(look(key))
        await database.put(
            payload: Data(
                #"{"version":1,"accountID":"42","bookIDs":[8,7],"pinnedAt":0,"extra":"kept"}"#.utf8),
            type: "TopFivePinsV1",
            named: SpineCloudIdentity.topFivePinsRecordID(accountID: "42").recordName)

        try await store.copyRecords(from: "42", into: "77", books: [shared, kept])

        func payload(_ id: CKRecord.ID) async throws -> Data {
            let data = await database.payload(named: id.recordName)
            return try XCTUnwrap(data, id.recordName)
        }
        func decoded<Value: Decodable>(_ type: Value.Type, _ id: CKRecord.ID) async throws
            -> Value
        {
            try JSONDecoder().decode(type, from: try await payload(id))
        }
        let copied = try await decoded(
            SpineDesignV1.self, SpineCloudIdentity.designRecordID(accountID: "77", bookID: 7))
        XCTAssertTrue(copied.isValid(accountID: "77", book: shared))
        let existing = try await decoded(
            SpineDesignV1.self, SpineCloudIdentity.designRecordID(accountID: "77", bookID: 9))
        XCTAssertEqual(existing.typeface, "sans", "An existing record stays")
        let unshared = await database.payload(
            named: SpineCloudIdentity.designRecordID(accountID: "77", bookID: 8).recordName)
        XCTAssertNil(unshared)
        let original = try await decoded(
            SpineDesignV1.self, SpineCloudIdentity.designRecordID(accountID: "42", bookID: 7))
        XCTAssertEqual(original.accountID, "42")
        let choice = try await decoded(
            CoverChoiceV1.self, SpineCloudIdentity.coverChoiceRecordID(accountID: "77", bookID: 7))
        XCTAssertEqual(choice.accountID, "77")
        let link = try await decoded(
            SeriesLinkV1.self, SpineCloudIdentity.seriesLinkRecordID(accountID: "77", bookID: 7))
        XCTAssertEqual(link.accountID, "77")
        XCTAssertEqual(link.linkedSeriesID, 4242)
        let copiedLook = try await decoded(
            SeriesLookV1.self, SpineCloudIdentity.seriesLookRecordID(accountID: "77", key: key))
        XCTAssertEqual(copiedLook.accountID, "77")
        let pinsData = try await payload(SpineCloudIdentity.topFivePinsRecordID(accountID: "77"))
        let pins = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: pinsData) as? [String: Any])
        XCTAssertEqual(pins["accountID"] as? String, "77")
        XCTAssertEqual(pins["bookIDs"] as? [Int], [7])
        XCTAssertEqual(pins["extra"] as? String, "kept")
    }

    func testSpineAndLookContrastFloorIsThreePointFive() {
        let book = book()
        let passing = design(for: book, foregroundHex: "#6D8BA9")
        XCTAssertTrue(passing.isValid(accountID: "42", book: book))
        let failing = design(for: book, foregroundHex: "#6987A5")
        XCTAssertFalse(failing.isValid(accountID: "42", book: book))

        let passingLook = SeriesLookV1(
            accountID: "42", seriesID: cityWatch.seriesID, group: cityWatch.group,
            sourceBookID: 123, origin: "ios-pcc-v2",
            createdAt: Date(timeIntervalSince1970: 1_780_000_000), backgroundHex: "#123456",
            foregroundHex: "#6D8BA9", accentHex: "#C0A060", typeface: "serif", weight: 700,
            uppercase: false)
        XCTAssertTrue(passingLook.isValid(accountID: "42", key: cityWatch))
        let failingLook = SeriesLookV1(
            accountID: "42", seriesID: cityWatch.seriesID, group: cityWatch.group,
            sourceBookID: 123, origin: "ios-pcc-v2",
            createdAt: Date(timeIntervalSince1970: 1_780_000_000), backgroundHex: "#123456",
            foregroundHex: "#6987A5", accentHex: "#C0A060", typeface: "serif", weight: 700,
            uppercase: false)
        XCTAssertFalse(failingLook.isValid(accountID: "42", key: cityWatch))
    }

    func testSpineSurfaceRoundTripAndMissingSurfaceCompatibility() async throws {
        let legacyJSON = #"""
            {"version": 1, "accountID": "42", "bookID": 7,
             "workItemHash": "\#(SpineCloudIdentity.workItemHash(accountID: "42", book: book()))",
             "coverHash": "\#(String(repeating: "a", count: 64))",
             "generatorVersion": "ios-pcc-v2", "generatedAt": 801000000,
             "backgroundHex": "#123456", "foregroundHex": "#FFFFFF", "accentHex": "#ABCDEF",
             "typeface": "serif", "weight": 600, "uppercase": false}
            """#
        let legacy = try JSONDecoder().decode(SpineDesignV1.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(legacy.surface)
        XCTAssertTrue(legacy.isValid(accountID: "42", book: book()))

        let banded = SpineSurface(
            style: "bandedEdge",
            grid: [String](repeating: "#123456", count: 102),
            columns: 34,
            seams: [0.19, 0.80],
            authorInk: "#FFFFFF",
            titleLead: 0.222,
            headBoard: "#234567")
        let encoded = try JSONEncoder().encode(banded)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(
            Set(raw.keys),
            ["style", "grid", "columns", "seams", "authorInk", "titleLead", "headBoard"])
        XCTAssertEqual(try JSONDecoder().decode(SpineSurface.self, from: encoded), banded)

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let cacheURL = directory.appending(path: "spine-designs.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        var withSurface = design(for: book())
        withSurface.surface = banded
        let database = FakeSpineDatabase()
        try await database.put(withSurface)
        let online = SpineCloudStore(database: database, cacheURL: cacheURL)
        let loaded = try await online.designs(accountID: "42", books: [book()]).values[7]
        XCTAssertEqual(loaded, withSurface)

        let offline = SpineCloudStore(
            database: FakeSpineDatabase(status: .noAccount), cacheURL: cacheURL)
        let cached = try await offline.designs(accountID: "42", books: [book()]).values
        XCTAssertEqual(cached[7], withSurface)
    }

    func testSpineSurfaceRejectsMalformedBounds() {
        let book = book()
        func valid(with surface: SpineSurface) -> Bool {
            var item = design(for: book)
            item.surface = surface
            return item.isValid(accountID: "42", book: book)
        }

        XCTAssertTrue(valid(with: SpineSurface(style: "solidRuled", headBoard: "#123456")))
        XCTAssertFalse(valid(with: SpineSurface(style: "solid")))
        XCTAssertFalse(valid(with: SpineSurface(style: "")))
        XCTAssertFalse(
            valid(with: SpineSurface(style: "solidRuled", grid: ["#123456"], columns: 1)))
        XCTAssertFalse(valid(with: SpineSurface(style: "solidRuled", columns: 1)))
        XCTAssertFalse(valid(with: SpineSurface(style: "solidRuled", seams: [0.5])))
        XCTAssertFalse(valid(with: SpineSurface(style: "solidRuled", headBoard: "#12345g")))
        XCTAssertFalse(valid(with: SpineSurface(style: "solidRuled", headBoard: "#12345a")))
        XCTAssertFalse(valid(with: SpineSurface(style: "solidRuled", authorInk: "#123456")))

        XCTAssertFalse(valid(with: SpineSurface(style: "extendedEdge", grid: nil, columns: nil)))
        XCTAssertFalse(valid(with: SpineSurface(style: "extendedEdge", grid: [], columns: 1)))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "extendedEdge", grid: [String](repeating: "#123456", count: 1025),
                    columns: 1025)))
        XCTAssertTrue(
            valid(
                with: SpineSurface(
                    style: "extendedEdge", grid: [String](repeating: "#123456", count: 1024),
                    columns: 128)))
        XCTAssertFalse(
            valid(with: SpineSurface(style: "extendedEdge", grid: ["#123456"], columns: nil)))
        XCTAssertFalse(
            valid(with: SpineSurface(style: "extendedEdge", grid: ["#123456"], columns: 0)))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "extendedEdge", grid: ["#123456", "#123456", "#123456"], columns: 2)))
        XCTAssertFalse(
            valid(with: SpineSurface(style: "extendedEdge", grid: ["#12345a"], columns: 1)))
        XCTAssertFalse(
            valid(with: SpineSurface(style: "extendedEdge", grid: ["123456"], columns: 1)))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "extendedEdge", grid: ["#123456"], columns: 1, seams: [0.5])))

        XCTAssertFalse(
            valid(with: SpineSurface(style: "bandedEdge", grid: ["#123456"], columns: 1)))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [])))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1,
                    seams: [0.1, 0.2, 0.3, 0.4])))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [0.4, 0.4])))
        XCTAssertFalse(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [0.5, 0.3])))
        for badSeam in [0.07, 0.93, .nan, .infinity] {
            XCTAssertFalse(
                valid(
                    with: SpineSurface(
                        style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [badSeam])))
        }
        for badLead in [0.09, 0.29, .nan, .infinity] {
            XCTAssertFalse(
                valid(
                    with: SpineSurface(
                        style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [0.5],
                        titleLead: badLead)))
        }
        XCTAssertTrue(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [0.08, 0.5, 0.92],
                    titleLead: 0.10)))
        XCTAssertTrue(
            valid(
                with: SpineSurface(
                    style: "bandedEdge", grid: ["#123456"], columns: 1, seams: [0.28],
                    titleLead: 0.28)))
    }

    func testSpineSurfaceChecksGridContrastByZone() {
        let book = book()
        func valid(foregroundHex: String, backgroundHex: String = "#123456", surface: SpineSurface)
            -> Bool
        {
            SpineDesignV1(
                version: 1, accountID: "42", bookID: book.id,
                workItemHash: SpineCloudIdentity.workItemHash(accountID: "42", book: book),
                coverHash: String(repeating: "a", count: 64), generatorVersion: "ios-pcc-v2",
                generatedAt: Date(timeIntervalSince1970: 1_780_000_000),
                backgroundHex: backgroundHex, foregroundHex: foregroundHex, accentHex: "#ABCDEF",
                typeface: "serif", weight: 600, uppercase: false, surface: surface
            )
            .isValid(accountID: "42", book: book)
        }

        // Grid overrides backgroundHex when checking extendedEdge contrast.
        let uniformDarkGrid = [String](repeating: "#123456", count: 34 * 3)
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF", backgroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "extendedEdge", grid: uniformDarkGrid, columns: 34)))

        // Failing contrast in one cell of the title zone (row 2, col 10) rejects the design.
        var badTitleGrid = uniformDarkGrid
        badTitleGrid[2 * 34 + 10] = "#898989"  // ~3.50:1 against #FFFFFF (< 3.5)
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "extendedEdge", grid: badTitleGrid, columns: 34)))

        // Passing 3.54:1 (#888888 against #FFFFFF) succeeds.
        var borderlineTitleGrid = uniformDarkGrid
        borderlineTitleGrid[2 * 34 + 10] = "#888888"
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "extendedEdge", grid: borderlineTitleGrid, columns: 34)))

        // Failing contrast in tail zone rejects authorInk ?? foreground.
        var badTailGrid = uniformDarkGrid
        badTailGrid[1 * 34 + 28] = "#EEEEEE"
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "extendedEdge", grid: badTailGrid, columns: 34)))

        // Banded edge: white top cap [0, 0.19) skipped by titleLead 0.222, dark body [0.19, 0.85),
        // light tail [0.85, 1.0) with dark authorInk.
        let row = (0..<34)
            .map { col in
                let mid = (Double(col) + 0.5) / 34.0
                if mid < 0.19 { return "#FFFFFF" }
                if mid < 0.85 { return "#123456" }
                return "#F4F0E8"
            }
        let bandedGrid = Array(repeating: row, count: 3).flatMap(\.self)
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: bandedGrid, columns: 34, seams: [0.19, 0.85],
                    authorInk: "#161513", titleLead: 0.222)))
        // Missing authorInk checks white foreground against light tail band and rejects.
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: bandedGrid, columns: 34, seams: [0.19, 0.85],
                    authorInk: nil, titleLead: 0.222)))
        // Without titleLead, white foreground is checked in the white top cap and rejects.
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: bandedGrid, columns: 34, seams: [0.19, 0.85],
                    authorInk: "#161513", titleLead: nil)))
        // Low-contrast authorInk in the tail band rejects.
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: bandedGrid, columns: 34, seams: [0.19, 0.85],
                    authorInk: "#E0DCD4", titleLead: 0.222)))

        // Mid-spine split stops the title zone at the tail band and a thin bottom stripe stays out
        // of the author zone.
        let midSplitGrid = (0..<10).map { $0 < 5 ? "#123456" : "#F4F0E8" }
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: midSplitGrid, columns: 10, seams: [0.50],
                    authorInk: "#161513")))
        let thinFooterGrid = (0..<10).map { $0 < 2 ? "#FFFFFF" : ($0 < 9 ? "#123456" : "#FFFFFF") }
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: thinFooterGrid, columns: 10, seams: [0.20, 0.90],
                    titleLead: 0.22)))
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(style: "extendedEdge", grid: ["#123456"], columns: 1)))
        XCTAssertFalse(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(style: "extendedEdge", grid: ["#FFFFFF"], columns: 1)))
        XCTAssertTrue(
            valid(
                foregroundHex: "#FFFFFF",
                surface: SpineSurface(
                    style: "bandedEdge", grid: ["#123456", "#F4F0E8"], columns: 2, seams: [0.50],
                    authorInk: "#161513")))
    }

    func testSeriesLookThreadsSurfaceAndLocalLooksStayFlat() async throws {
        var book = book()
        book.seriesID = 4242
        book.seriesName = "Fictional Saga"
        let key = try XCTUnwrap(SeriesDesigns.lookKey(of: book, link: nil))
        let surface = SpineSurface(
            style: "extendedEdge", grid: [String](repeating: "#123456", count: 34 * 3), columns: 34,
            headBoard: "#234567")
        var source = design(for: book)
        source.surface = surface
        let created = SeriesLookV1(key: key, design: source, createdAt: source.generatedAt)
        XCTAssertEqual(created.surface, surface)
        XCTAssertTrue(created.isValid(accountID: "42", key: key))
        XCTAssertEqual(created.design(for: book).surface, surface)

        let roundTripped = try JSONDecoder()
            .decode(SeriesLookV1.self, from: JSONEncoder().encode(created))
        XCTAssertEqual(roundTripped, created)

        var badSurfaceLook = created
        badSurfaceLook.surface = SpineSurface(
            style: "extendedEdge", grid: [String](repeating: "#FFFFFF", count: 34 * 3), columns: 34)
        XCTAssertFalse(badSurfaceLook.isValid(accountID: "42", key: key))

        let localStyle = BookWallLocalSpine.Style(
            background: StyleColor(red: 0, green: 0.2, blue: 0.4),
            foreground: StyleColor(red: 1, green: 1, blue: 1),
            typography: .init(fontName: "Georgia-Bold"))
        let localLook = SeriesLookV1(
            key: key, localStyle: localStyle, book: book, accountID: "42",
            createdAt: source.generatedAt)
        XCTAssertNil(localLook.surface)
        XCTAssertTrue(localLook.isValid(accountID: "42", key: key))

        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = FakeSpineDatabase()
        try await database.put(source)
        try await database.put(created)
        let store = SpineCloudStore(
            database: database, cacheURL: directory.appending(path: "spine-designs.json"))
        try await store.copyRecords(from: "42", into: "77", books: [book])
        let copiedDesign = try await store.designs(accountID: "77", books: [book]).values[book.id]
        XCTAssertEqual(copiedDesign?.surface, surface)
        let copiedLook = try await store.seriesLooks(accountID: "77", keys: [key]).values[key]
        XCTAssertEqual(copiedLook?.surface, surface)
    }
}

private actor FakeSpineDatabase: SpineCloudDatabase {
    let status: CKAccountStatus
    private var payloads: [String: Data] = [:]
    private var recordTypes: [String: String] = [:]
    private var recordFailures: [String: CKError] = [:]
    private var batchFailure: (number: Int, error: any Error)?
    private var batchCount = 0
    private var saves = 0
    private var holdNext = false
    private var conflictingSaves = 0
    private var heldBatch: CheckedContinuation<Void, Never>?
    private var holdObserver: CheckedContinuation<Void, Never>?
    /// Records this database returned, which `save(_:)` may change.
    private var served: [CKRecord] = []

    init(status: CKAccountStatus = .available) { self.status = status }

    func accountStatus() -> CKAccountStatus { status }

    func put(_ choice: CoverChoiceV1) throws {
        let name =
            SpineCloudIdentity.coverChoiceRecordID(
                accountID: choice.accountID, bookID: choice.bookID
            )
            .recordName
        payloads[name] = try JSONEncoder().encode(choice)
        recordTypes[name] = "CoverChoiceV1"
    }

    func put(payload: Data, type: String, named name: String) {
        payloads[name] = payload
        recordTypes[name] = type
    }

    func deleteCoverChoice(accountID: String, bookID: Int) {
        let name =
            SpineCloudIdentity.coverChoiceRecordID(accountID: accountID, bookID: bookID).recordName
        payloads[name] = nil
        recordTypes[name] = nil
    }

    func put(_ link: SeriesLinkV1) throws {
        let name =
            SpineCloudIdentity.seriesLinkRecordID(accountID: link.accountID, bookID: link.bookID)
            .recordName
        payloads[name] = try JSONEncoder().encode(link)
        recordTypes[name] = "SeriesLinkV1"
    }

    func put(_ look: SeriesLookV1) throws {
        let name =
            SpineCloudIdentity.seriesLookRecordID(accountID: look.accountID, key: look.key)
            .recordName
        payloads[name] = try JSONEncoder().encode(look)
        recordTypes[name] = "SeriesLookV1"
    }

    func put(_ design: SpineDesignV1) throws {
        let name =
            SpineCloudIdentity.designRecordID(
                accountID: design.accountID, bookID: design.bookID
            )
            .recordName
        payloads[name] = try JSONEncoder().encode(design)
        recordTypes[name] = "SpineDesignV1"
    }

    func failRecord(for book: Book, with error: CKError) {
        let name = SpineCloudIdentity.designRecordID(accountID: "42", bookID: book.id).recordName
        recordFailures[name] = error
    }

    func failBatch(number: Int, with error: any Error) {
        batchFailure = (number, error)
    }

    func holdNextBatch() { holdNext = true }

    /// Makes the next `count` saves fail as if another device changed the record meanwhile.
    func failNextSaves(_ count: Int) { conflictingSaves = count }

    func waitForHeldBatch() async {
        if heldBatch != nil { return }
        await withCheckedContinuation { holdObserver = $0 }
    }

    func releaseHeldBatch() {
        heldBatch?.resume()
        heldBatch = nil
    }

    func record(for id: CKRecord.ID) throws -> CKRecord {
        if let error = recordFailures[id.recordName] { throw error }
        guard let payload = payloads[id.recordName], let type = recordTypes[id.recordName]
        else { throw CKError(.unknownItem) }
        let record = CKRecord(recordType: type, recordID: id)
        record["payload"] = payload as NSData
        served.append(record)
        return record
    }

    func records(for ids: [CKRecord.ID]) async throws -> [CKRecord.ID: Result<CKRecord, any Error>]
    {
        batchCount += 1
        if holdNext {
            holdNext = false
            await withCheckedContinuation { continuation in
                heldBatch = continuation
                holdObserver?.resume()
                holdObserver = nil
            }
        }
        if let batchFailure, batchFailure.number == batchCount { throw batchFailure.error }
        return Dictionary(
            uniqueKeysWithValues: ids.map { id in
                (id, Result { try record(for: id) })
            })
    }

    /// Saves like `.ifServerRecordUnchanged`: a new record cannot replace a saved one.
    func save(_ record: CKRecord) throws {
        guard let payload = record["payload"] as? Data else {
            throw CloudStorageError.incomplete
        }
        if conflictingSaves > 0 {
            conflictingSaves -= 1
            throw CKError(.serverRecordChanged)
        }
        if payloads[record.recordID.recordName] != nil, !served.contains(where: { $0 === record }) {
            throw CKError(.serverRecordChanged)
        }
        payloads[record.recordID.recordName] = payload
        recordTypes[record.recordID.recordName] = record.recordType
        saves += 1
    }

    func delete(_ id: CKRecord.ID) {
        payloads[id.recordName] = nil
        recordTypes[id.recordName] = nil
    }

    func payload(named name: String) -> Data? { payloads[name] }
    func saveCount() -> Int { saves }
    func savedType() -> String? { recordTypes[SpineCloudIdentity.worklistRecordID.recordName] }
}
