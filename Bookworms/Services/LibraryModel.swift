import CoreText
import Foundation
import Observation
import UIKit

/// The work performed after Hardcover authorizes this Apple TV.
enum HardcoverConnectionPhase: Equatable {
    case validatingAccount
    case downloadingLibrary
    case savingLibrary

    var title: String {
        switch self {
        case .validatingAccount: "Connecting to Hardcover"
        case .downloadingLibrary: "Downloading your library"
        case .savingLibrary: "Saving your library"
        }
    }

    var detail: String {
        switch self {
        case .validatingAccount: "Checking your account…"
        case .downloadingLibrary: "Gathering your books and reading history…"
        case .savingLibrary: "Keeping your books available on this Apple TV…"
        }
    }
}

/// A series pick of this session (`LibraryModel.pickSeries(_:for:)`): the link it shows until a
/// link read reflects its save.
private struct SeriesPick {
    let link: SeriesLinkV1?
    /// The account the pick was made for, which a pick of the default series has no link to name.
    let accountID: String
    /// Tells the pick from a later pick of the same book.
    let number: Int
    /// How many link reads had started when the pick's save finished; `nil` while it saves.
    var savedAfterReads: Int? = nil

    /// Whether link read number `read` may have missed the pick, because it started before the
    /// pick's save finished.
    func outlasts(read: Int) -> Bool { savedAfterReads.map { $0 >= read } ?? true }
}

@MainActor @Observable
final class LibraryModel {
    private(set) var books: [Book] = [] {
        didSet { if books != oldValue { presentationRevision += 1 } }
    }
    @ObservationIgnored private var allBooks: [Book] = [] {
        didSet {
            let years = YearInReview.all(from: allBooks)
            if years != readingYears { readingYears = years }
            let offersOwned =
                BookPresentation.offersCWA && allBooks.contains { $0.isOwned == true }
            if offersOwned != offersOwnedBooks { offersOwnedBooks = offersOwned }
            let read = Set(allBooks.filter { $0.isHardcoverBook && $0.isMarkedRead }.map(\.id))
            if read != readBookIDs { readBookIDs = read }
            refreshSeriesSources()
            refreshSeriesListings()
            refreshOnThisDay()
        }
    }
    /// The Hardcover books the library marks read or finished, for Friends' Picks.
    private(set) var readBookIDs: Set<Int> = []
    /// Each book that shares a series design, by ID, mapped to the book whose design it draws
    /// with (`SeriesDesigns.sources`); a source maps to itself. Prepared with the library, never
    /// on focus or remote input.
    private(set) var seriesSources: [Int: Book] = [:]
    /// The series look each book draws as its design, by ID, in place of its companion design
    /// (`spineDesigns`). Prepared with `seriesSources`.
    private(set) var lookDesigns: [Int: SpineDesignV1] = [:]
    /// The books that draw one shared design, by the ID of each of them: a look group's books, or
    /// a series source and the books that draw its design. Book Wall checks the shared face
    /// against all of them, including books outside the wall. Each mate keeps only its ID, title,
    /// and author, which the check reads (`SeriesDesigns.lettering(of:uppercase:)`). Prepared
    /// with `seriesSources`.
    private(set) var seriesMates: [Int: [Book]] = [:]
    /// The source volume whose automatic edge style each book that draws a shared design paints
    /// (`SpineEdgeSource`), so a series' volumes match. Prepared with `seriesSources`.
    private(set) var edgeSources: [Int: SpineEdgeSource] = [:]
    /// Who made the designs the library's books draw, for **Settings → Spines**. Prepared with
    /// `seriesSources`.
    private(set) var designMakers = SpineDesignMakers()

    /// The note under **Settings → Spines**' model counts. With storage off, designs are hidden
    /// rather than missing, so it says Book Wall uses the Apple TV's own looks; with storage on,
    /// it counts the books with no design yet. The example profile keeps its own designs either
    /// way, so it has no note.
    var spinesNote: String? {
        guard !isExample else { return nil }
        guard iCloudEnabled else {
            return
                "iCloud storage is off, so Book Wall uses the Apple TV's own looks. Turn it on in General."
        }
        switch designMakers.undesigned {
        case 0: return nil
        case 1: return "1 book has no design yet, so it gets the Apple TV's own look."
        case let count:
            return "\(count) books have no design yet, so they get the Apple TV's own look."
        }
    }

    /// The `UserDefaults` key of `matchSeriesSpines`.
    nonisolated static let matchSeriesSpinesKey = "matchSeriesSpines"

    /// Whether books in a series match their series' spine by default on this Apple TV: off by
    /// default, and on where **Settings → Spines → Match series spines** is on. Per-book choices
    /// in `SeriesLinkV1` override this (`SeriesDesigns.matchesSeries(link:default:)`).
    var matchSeriesSpines: Bool {
        didSet {
            guard matchSeriesSpines != oldValue else { return }
            dependencies.defaults.set(matchSeriesSpines, forKey: Self.matchSeriesSpinesKey)
            refreshSeriesSources()
            if matchSeriesSpines { queueSpineDesignRefresh(restarting: true) }
        }
    }

    /// What Book Wall draws `books` with, by book ID.
    ///
    /// Only books that match their series' spine (`SeriesDesigns.matchesSeries(link:default:)`)
    /// join a look group: a book whose look group (`SeriesDesigns.lookKey(of:link:)`, with
    /// `links`) has a series look in `looks` draws the look as its design (`looks` in the result).
    /// Every other matching book draws its companion design from `designs`, if any, and `sources`
    /// gives the books that draw another matching book's design instead
    /// (`SeriesDesigns.sources(books:designs:links:matchSeriesSpines:)` over groups without a
    /// look). Non-matching books draw their own designs. `mates` gives, for each book that draws a
    /// shared design, every book that draws it, so Book Wall can check once, where spines are
    /// prepared, that the shared face letters all of them
    /// (`BookWallPreparation.drawnDesigns(of:designs:looks:sources:mates:)`). Each mate keeps only
    /// its ID, title, and author, so a sync that changes another field, such as a current read's
    /// progress, leaves `mates` equal and doesn't rebuild the wall. `edges` gives the volume whose
    /// automatic edge style each of those books paints: its look's source book, even outside the
    /// library, or its series source.
    nonisolated static func seriesDrawing(
        of books: [Book], designs: [Int: SpineDesignV1] = [:], links: [Int: SeriesLinkV1] = [:],
        looks: [SeriesLookKey: SeriesLookV1] = [:], matchSeriesSpines: Bool = false
    ) -> (
        sources: [Int: Book], looks: [Int: SpineDesignV1], mates: [Int: [Book]],
        edges: [Int: SpineEdgeSource]
    ) {
        var drawn: [Int: SpineDesignV1] = [:]
        var ranked: [Int: Book] = [:]
        var looked: [SeriesLookKey: [Book]] = [:]
        var edges: [Int: SpineEdgeSource] = [:]
        let titles = Dictionary(
            books.map { ($0.id, $0.spineTitle) }, uniquingKeysWith: { first, _ in first })
        for book in books {
            let link = links[book.id]
            guard SeriesDesigns.matchesSeries(link: link, default: matchSeriesSpines) else {
                continue
            }
            if let key = SeriesDesigns.lookKey(of: book, link: link), let look = looks[key] {
                if drawn[book.id] == nil { looked[key, default: []].append(book) }
                // Each member's copy carries the look's dot pick, so the series agrees.
                drawn[book.id] = look.design(for: book)
                    .pickingSeparatorDot(seed: look.sourceBookID)
                edges[book.id] = SpineEdgeSource(
                    bookID: look.sourceBookID, title: titles[look.sourceBookID] ?? "")
            } else if ranked[book.id] == nil {
                ranked[book.id] = book
            }
        }
        let sources =
            SeriesDesigns.sources(
                books: Array(ranked.values), designs: designs, links: links,
                matchSeriesSpines: matchSeriesSpines
            )
            .compactMapValues { ranked[$0] }
        func lettering(_ books: [Book]) -> [Book] {
            books.map { Book(id: $0.id, title: $0.title, author: $0.author) }
        }
        var mates: [Int: [Book]] = [:]
        for members in looked.values {
            let members = lettering(members)
            for book in members { mates[book.id] = members }
        }
        var drawers: [Int: [Book]] = [:]
        for (id, source) in sources {
            drawers[source.id, default: []].append(ranked[id] ?? source)
            edges[id] = SpineEdgeSource(bookID: source.id, title: source.spineTitle)
        }
        for members in drawers.values {
            // Sorted, so an unchanged library prepares equal mates and never rebuilds the wall.
            let members = lettering(members.sorted { $0.id < $1.id })
            for book in members { mates[book.id] = members }
        }
        return (sources, drawn, mates, edges)
    }

    private func refreshSeriesSources() {
        let drawing =
            BookPresentation.showsCompanionSpines
            ? Self.seriesDrawing(
                of: allBooks, designs: spineDesigns, links: seriesLinks, looks: seriesLooks,
                matchSeriesSpines: matchSeriesSpines)
            : Self.seriesDrawing(
                of: allBooks, links: seriesLinks, matchSeriesSpines: matchSeriesSpines)
        if drawing.sources != seriesSources { seriesSources = drawing.sources }
        if drawing.looks != lookDesigns { lookDesigns = drawing.looks }
        if drawing.mates != seriesMates { seriesMates = drawing.mates }
        if drawing.edges != edgeSources { edgeSources = drawing.edges }
        let makers = SpineDesignMakers(
            books: allBooks, designs: BookPresentation.showsCompanionSpines ? spineDesigns : [:],
            sources: drawing.sources, looks: drawing.looks)
        if makers != designMakers { designMakers = makers }
    }

    /// Series from the active Hardcover snapshot, by series ID. Prepared with the library.
    private(set) var seriesByID: [Int: SeriesInfo] = [:] {
        didSet { if seriesByID != oldValue { refreshSeriesListings() } }
    }

    /// Each series' books as book details list them (`SeriesEntry.listings(infos:library:)`), by
    /// series ID. Prepared with the library and its series, so details never walk the library.
    private(set) var seriesListings: [Int: [SeriesEntry]] = [:]

    private func refreshSeriesListings() {
        let listings = SeriesEntry.listings(infos: seriesByID, library: allBooks)
        if listings != seriesListings { seriesListings = listings }
    }

    /// Covers of every series book, for the browsing artwork tier, which skips covers the library
    /// tier already has. Owned books use their library cover. Series of books on My Shelf come
    /// first. Prepared with the library.
    private(set) var browsingCoverURLs: [URL] = []

    /// `book`'s series for its details: the series its label names, which its link chooses, else
    /// its shortest series, and every series it belongs to, with their Hardcover lists when synced
    /// and their listings. `nil` for a book without a named series.
    func series(for book: Book) -> ShownSeries? {
        guard let shown = SeriesDesigns.shownSeries(of: book, link: seriesLinks[book.id]) else {
            return nil
        }
        var seen = Set<Int>()
        var all = (book.seriesMemberships ?? []).filter { seen.insert($0.seriesID).inserted }
        if !seen.contains(shown.seriesID) { all.insert(shown, at: 0) }
        return ShownSeries(
            membership: shown, all: all,
            infos: Dictionary(
                uniqueKeysWithValues: all.compactMap { series in
                    seriesByID[series.seriesID].map { (series.seriesID, $0) }
                }),
            listings: Dictionary(
                uniqueKeysWithValues: all.compactMap { series in
                    seriesListings[series.seriesID].map { (series.seriesID, $0) }
                }))
    }

    /// Whether picking a series in `book`'s details can save it: always in the sample library,
    /// which keeps picks in memory, never in the read-only example profile, and otherwise for a
    /// Hardcover book with iCloud storage on while companion records apply (`companionAccountID`)
    /// and the Hardcover account check is clear (`cloudAccountsCleared`).
    func canPickSeries(for book: Book) -> Bool {
        guard !isExample else { return false }
        return isSample
            || (iCloudEnabled && cloudAccountsCleared && hardcoverEnabled
                && companionAccountID != nil && book.isHardcoverBook)
    }

    /// Makes `seriesID` the series `book`'s details name and its spine's look follows, saved as
    /// the book's `SeriesLinkV1` as the iPhone and Mac save it: the link keeps any per-book
    /// series style choice (`ownLook` / `matchSeries`) iCloud holds, and picking the book's
    /// shortest series names no series, which deletes
    /// a link that then changes nothing (`SpineCloudStore.setSeriesLink(_:accountID:bookID:)`).
    /// The pick shows at once.
    ///
    /// Saves run in the order of the picks. A failed save restores the choice iCloud holds: the
    /// earlier pick if its save succeeded, else what that pick's own failed save would have
    /// restored (`failedSeriesPicks`). A pick that a storage toggle or an account change cleared
    /// before its save started isn't saved. A saved pick reads the companion records again
    /// (`queueSpineDesignRefresh(restarting:)`), so the book draws its new group's look, or the
    /// group gets one. The sample library keeps picks in memory.
    func pickSeries(_ seriesID: Int, for book: Book) {
        guard canPickSeries(for: book) else { return }
        let accountID = isSample ? "" : companionAccountID ?? ""
        let old = seriesLinks[book.id]
        let chosen = SeriesLinkV1(
            accountID: accountID, bookID: book.id,
            linkedSeriesID: seriesID == SeriesDesigns.styleSeries(of: book, link: nil)?.id
                ? nil : seriesID,
            ownLook: old?.ownLook == true, matchSeries: old?.matchSeries,
            chosenAt: dependencies.now())
        let link = chosen.changesNothing ? nil : chosen
        guard link?.linkedSeriesID != old?.linkedSeriesID || old?.standsAlone == true else {
            return
        }
        let earlierPick = pickedLinks[book.id]
        let toggles = iCloudToggles
        seriesPickCount += 1
        let number = seriesPickCount
        seriesLinks[book.id] = link
        pickedLinks[book.id] = SeriesPick(link: link, accountID: accountID, number: number)
        refreshSeriesSources()
        guard !isSample else { return }
        let previous = seriesLinkSave
        seriesLinkSave = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            // Only this pick's failed save reads the earlier pick's entry.
            defer { if let earlierPick { failedSeriesPicks[earlierPick.number] = nil } }
            do {
                // A check that finds another iCloud user turns storage off, which clears the
                // pick, so the save waits for it and never reaches that user's records.
                await waitForCloudUserChecks()
                // A check that turns storage off, any other toggle, or an account change clears
                // the pick, so it never reaches the records of the user or account that follows.
                // A pick that a later pick replaced still saves, so a failed later save can
                // restore it.
                guard iCloudEnabled, cloudAccountsCleared, iCloudToggles == toggles,
                    companionAccountID == accountID
                else { return }
                try await dependencies.saveSeriesLink(chosen, accountID, book.id)
                // A check that began during the save decides whether the pick stays.
                await waitForCloudUserChecks()
            } catch {
                // Turning iCloud storage off or changing accounts clears the links; keep them clear.
                guard iCloudEnabled, companionAccountID == accountID else { return }
                // Saves run in order, so the earlier picks' saves have finished; one that failed
                // gives way to what it would have restored.
                var restored = (link: old, pick: earlierPick)
                while let pick = restored.pick, let failed = failedSeriesPicks[pick.number] {
                    restored = failed
                }
                // A later pick shows; its own failed save restores this choice instead. A pick
                // cleared some other way, such as by a cache prune, leaves nothing to restore.
                guard pickedLinks[book.id]?.number == number else {
                    if pickedLinks[book.id] != nil { failedSeriesPicks[number] = restored }
                    return
                }
                seriesLinks[book.id] = restored.link
                pickedLinks[book.id] = restored.pick.map {
                    SeriesPick(
                        link: $0.link, accountID: $0.accountID, number: $0.number,
                        savedAfterReads: $0.savedAfterReads ?? seriesLinkReads)
                }
                refreshSeriesSources()
                return
            }
            guard pickedLinks[book.id]?.number == number else { return }
            pickedLinks[book.id]?.savedAfterReads = seriesLinkReads
            queueSpineDesignRefresh(restarting: true)
        }
    }

    /// `links`, from link read number `read`, with each pick that read may have missed
    /// (`SeriesPick.outlasts(read:)`) in place of the link it replaces.
    private func applyingPicks(to links: [Int: SeriesLinkV1], read: Int) -> [Int: SeriesLinkV1] {
        var values = links
        for (id, pick) in pickedLinks where pick.outlasts(read: read) { values[id] = pick.link }
        return values
    }

    /// Books finished on today's date in earlier years, for ambient mode. Prepared when the
    /// library changes and when the app becomes active, so a new day is picked up.
    private(set) var onThisDay: [Book] = []
    /// The year `onThisDay` was chosen in, for "N years ago" labels.
    private(set) var onThisDayYear = Calendar.current.component(.year, from: .now)
    /// Year in Review statistics for every year with a finished book, most recent first.
    /// Prepared when the library changes, so the view only reads them.
    private(set) var readingYears: [YearInReview] = []
    /// Whether **Owned Books** can show anything: CWA, the only source that marks books owned,
    /// is offered, and the library has an owned book. Prepared with the library.
    private(set) var offersOwnedBooks = false
    /// The collections **Settings → Shelf** offers.
    var shelfCollections: [ShelfCollection] {
        ShelfCollection.allCases.filter { $0 != .owned || offersOwnedBooks }
    }
    /// The shelf choices in effect. A saved **Owned Books** shows the default collection while
    /// Owned Books isn't offered, and returns when it is.
    var activeShelfPreferences: ShelfPreferences {
        var preferences = shelfPreferences
        if !shelfCollections.contains(preferences.collection) {
            preferences.collection = ShelfPreferences().collection
        }
        return preferences
    }
    private(set) var hasLoadedLibrarySnapshot = false
    /// Whether launch's companion record read has applied, no read will run, as with iCloud
    /// storage off, or 10 seconds have passed since launch started the read. Book Wall waits for
    /// it, so its first preparation includes the companion designs and series looks instead of
    /// preparing every spine again when they arrive. The time limit covers a stalled read and a
    /// read that a newer snapshot replaced; records that arrive later rebuild the wall.
    private(set) var hasReadCompanionRecords = false
    /// The connected Hardcover account's permanent profile link, for the profile code in ambient
    /// mode. `nil` without a connected, enabled account.
    var hardcoverProfileURL: URL? {
        guard hardcoverEnabled, hardcoverConnected, !isSample,
            let id = activeHardcoverAccountID.flatMap(Int.init), id > 0
        else { return nil }
        return HardcoverLink.user(id)
    }
    /// Limits My Shelf to one author or genre until cleared. Not saved.
    var shelfFilter: ShelfFilter? {
        didSet { if shelfFilter != oldValue { updateShelf() } }
    }
    @ObservationIgnored private let dependencies: LibraryDependencies
    @ObservationIgnored private let persistence: LibraryPersistence
    @ObservationIgnored private let hardcoverSession: HardcoverSession
    @ObservationIgnored private var sourceRevision = 0
    @ObservationIgnored private var sourceSaveRevision = 0
    @ObservationIgnored private var styleSaveRevision = 0
    @ObservationIgnored private var topShelfRevision = 0
    @ObservationIgnored private var topShelfTask: Task<Void, Never>?
    @ObservationIgnored private var cloudRevision = 0
    /// The `cloudAccountChanged()` calls still reading the iCloud user; cloud work waits for them.
    @ObservationIgnored private var cloudUserChecks = 0
    /// Work waiting for `cloudUserChecks` to reach zero (`waitForCloudUserChecks()`).
    @ObservationIgnored private var cloudUserCheckWaiters: [CheckedContinuation<Void, Never>] = []
    /// Counts `iCloudEnabled` changes, so `cloudAccountChanged()` sees a toggle that ends where
    /// it began.
    @ObservationIgnored private var iCloudToggles = 0
    /// Whether the Hardcover account check (`applyAccountCheck(to:worklist:)`) found no other
    /// account's data in iCloud for the account in use. Until it does, this Apple TV doesn't
    /// sync, read or save companion records, or publish a worklist. It starts `false` at launch
    /// and returns to `false` when storage turns on, the account changes, or Hardcover
    /// disconnects.
    private(set) var cloudAccountsCleared = false
    /// The accounts the **Merge** prompt names, while it shows.
    private(set) var otherICloudAccounts: [CloudAccount] = []
    /// The libraries the **Choose a library** prompt lists, while it shows.
    private(set) var iCloudLibraryChoices: [CloudAccount] = []
    /// Why **Merge** failed, for the **Couldn't merge** alert.
    var mergeFailure: String?
    /// Whether the alert that explains deleting Bookworms data from iCloud shows, after **Keep
    /// iCloud off**.
    var showsICloudDeletionHelp = false
    /// The archive's merges this Apple TV knows: each old Hardcover account and the account it
    /// merged into. Saved, so a merge recorded offline uploads with the next sync.
    @ObservationIgnored private var accountMerges: [String: String] = [:] {
        didSet { dependencies.defaults.set(accountMerges, forKey: "iCloudAccountMerges") }
    }
    /// The Hardcover account whose library shows. Unsaved series picks belong to the account
    /// they were made for, so a change drops other accounts' picks, including picks of the
    /// default series, which no link marks with an account. A credential-free shelf's picks,
    /// made for `companionAccountID`, outlast that account's adoption.
    @ObservationIgnored private var activeHardcoverAccountID: String? {
        didSet {
            if activeHardcoverAccountID != oldValue {
                pickedLinks = pickedLinks.filter { $0.value.accountID == activeHardcoverAccountID }
                cloudAccountsCleared = false
            }
        }
    }
    /// The account whose companion records apply: the active account, which is the signed-in
    /// account or the library a reader without a credential chose, else, without a Hardcover
    /// credential, the account of the snapshot the shelf shows: the only library in iCloud, such
    /// as one an iPhone saved. The legacy `"hardcover"` placeholder has no records. A shown
    /// snapshot's account isn't saved and never lists work (`SpineWorklistV1`).
    private var companionAccountID: String? {
        if let activeHardcoverAccountID { return activeHardcoverAccountID }
        guard !hardcoverConnected, let id = activeHardcoverSnapshot()?.accountID,
            id != "hardcover"
        else { return nil }
        return id
    }
    @ObservationIgnored private var spineDesignTask: Task<Void, Never>?
    @ObservationIgnored private var spineDesignTaskIdentity:
        (
            accountID: String, syncedAt: Date, cachedOnly: Bool, requestID: UUID
        )?
    private var schedule: SourceSyncSchedule { SourceSyncSchedule(defaults: dependencies.defaults) }
    var bookCount: Int {
        didSet {
            let bounded = Self.clampedBookCount(bookCount)
            if bookCount != bounded { bookCount = bounded }
            dependencies.defaults.set(bounded, forKey: "bookCount")
            updateShelf()
        }
    }
    static func clampedBookCount(_ value: Int) -> Int { min(BookLimit.maximum, max(1, value)) }
    var aiConfiguration: AIConfiguration {
        didSet {
            if aiConfiguration.credentialAccount != oldValue.credentialAccount {
                credentials.reload(aiConfiguration.credentialAccount)
            }
        }
    }
    let credentials: CredentialAvailability
    private(set) var isGenerating = false
    private(set) var generationStatus: String?
    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var automaticGenerationTask: Task<Void, Never>?
    @ObservationIgnored private var automaticGenerationPaused = false
    @ObservationIgnored private var aiRecords: [Int: AIStyleRecord] = [:]
    @ObservationIgnored private var fontTask: Task<Void, Never>?
    private var progressURL: URL {
        dependencies.diagnosticsDirectory.appending(path: "ai-progress.json")
    }
    private(set) var fontRevision = 0
    /// Validated companion designs for the active Hardcover snapshot, keyed by book ID.
    private(set) var spineDesigns: [Int: SpineDesignV1] = [:] {
        didSet { if spineDesigns != oldValue { refreshSeriesSources() } }
    }
    /// Validated companion cover choices for the active Hardcover snapshot, keyed by book ID.
    /// `rebuildLibrary` applies them to displayed books.
    @ObservationIgnored private var coverChoices: [Int: CoverChoiceV1] = [:]
    /// Validated companion series links for the active Hardcover snapshot, keyed by book ID.
    /// Look groups read them when the library is rebuilt (`refreshSeriesSources`), and details
    /// observe them through `series(for:)`, so a pick shows at once.
    private var seriesLinks: [Int: SeriesLinkV1] = [:]
    /// This session's series picks (`pickSeries(_:for:)`), by book ID, so a CloudKit read that
    /// started before a pick's save finished doesn't undo it. The first link read to start after
    /// the save drops the pick and shows the link iCloud holds, whichever device saved it.
    @ObservationIgnored private var pickedLinks: [Int: SeriesPick] = [:]
    /// The picks made this session, which number each `SeriesPick`.
    @ObservationIgnored private var seriesPickCount = 0
    /// The link reads started this session, which number each read.
    @ObservationIgnored private var seriesLinkReads = 0
    /// The choice that a replaced pick's failed save would have restored, by pick number, for
    /// the failed save of the pick that replaced it (`pickSeries(_:for:)`).
    @ObservationIgnored private var failedSeriesPicks:
        [Int: (link: SeriesLinkV1?, pick: SeriesPick?)] = [:]
    /// The latest series-link save, which the next one waits for.
    @ObservationIgnored private var seriesLinkSave: Task<Void, Never>?
    /// Validated series looks of the active Hardcover snapshot's look groups.
    @ObservationIgnored private var seriesLooks: [SeriesLookKey: SeriesLookV1] = [:]
    private(set) var presentationRevision = 0
    private(set) var artworkRevision = 0
    private(set) var savedAIKeyAvailable = false
    private(set) var coverRatios: [Int: Double] = [:]
    @ObservationIgnored private var ambientActive = false

    func recordCoverRatio(_ ratio: Double, for id: Int) {
        guard ratio.isFinite, ratio > 0, abs((coverRatios[id] ?? 0) - ratio) > 0.01 else { return }
        coverRatios[id] = ratio
        presentationRevision += 1
    }

    /// The style a saved spine draws `book` with: its series source's, when the source has a
    /// usable saved style (`SeriesDesigns`), otherwise its own.
    func savedSpineStyle(for book: Book) -> SpineStyle? {
        if let source = seriesSources[book.id], source.id != book.id,
            let style = ownSavedSpineStyle(for: source),
            SpineFontPolicy.allows(style.fontName)
        {
            return style
        }
        return ownSavedSpineStyle(for: book)
    }

    private func ownSavedSpineStyle(for book: Book) -> SpineStyle? {
        let font = aiRecords[book.id].flatMap { UIFont(name: $0.style.fontName, size: 23) }
        guard let record = aiRecords[book.id],
            BookPresentation.usesSpine(
                hasSavedKey: savedAIKeyAvailable, fontAvailable: font != nil)
        else { return nil }
        var style = styles[book.id] ?? record.style
        // A registered face with the italic trait or a slant never renders, whatever its name.
        if let font,
            !SpineFontPolicy.isUpright(CTFontCreateWithName(font.fontName as CFString, 23, nil))
        {
            style.fontName = SpineFontPolicy.uprightFallback
        }
        return style
    }

    /// Reads the active Hardcover credential only at an explicit synchronization boundary,
    /// renewing it first when it's due (`HardcoverSession`). A request that Hardcover rejects
    /// renews with `renewHardcoverToken(rejected:)`.
    func hardcoverTokenForSync() async -> String? {
        guard hardcoverEnabled, hardcoverConnected, !isSample else { return nil }
        #if DEBUG && targetEnvironment(simulator)
            // Matches `saveHardcoverCredential`: an unsigned simulator may keep the authorized
            // bootstrap token only in this process, so social sync uses it too.
            if dependencies.allowLaunchOverrides,
                let token = ProcessInfo.processInfo.environment["HARDCOVER_BOOTSTRAP_TOKEN"]
            {
                return hardcoverSession.storedAccessToken() ?? token
            }
        #endif
        let token = await hardcoverSession.accessToken()
        // A disconnect during the renewal wins.
        return hardcoverConnected ? token : nil
    }

    /// Replaces an access token that Hardcover rejected during social sync or a reviews request,
    /// sharing any renewal in progress. Shows **Reconnect Hardcover** and rethrows the rejection
    /// when the login can't be renewed.
    func renewHardcoverToken(rejected token: String) async throws -> String {
        do {
            if let renewed = try await hardcoverSession.renew(rejected: token), renewed != token {
                return renewed
            }
        } catch HardcoverError.invalidToken {}
        if hardcoverConnected { hardcoverSessionExpired = true }
        throw HardcoverError.invalidToken
    }

    /// The Hardcover account of the active snapshot. Social sync keys its cache on it, so a
    /// renewed token keeps the cached social data.
    var hardcoverAccountID: String? { activeHardcoverAccountID }

    func reloadCredentialAvailability() {
        credentials.reload("cwa-password")
        credentials.reload(aiConfiguration.credentialAccount)
        reloadSavedAIAvailability()
    }

    func reloadSavedAIAvailability() {
        let configuration = dependencies.defaults.data(forKey: "aiConfiguration")
            .flatMap { try? JSONDecoder().decode(AIConfiguration.self, from: $0) }
        if let configuration { credentials.reload(configuration.credentialAccount) }
        let available =
            configuration.map {
                (try? $0.validatedURL()) != nil && credentials.contains($0.credentialAccount)
            } ?? false
        if savedAIKeyAvailable != available {
            savedAIKeyAvailable = available
            presentationRevision += 1
        }
    }

    func removeAIKey() {
        guard let data = dependencies.defaults.data(forKey: "aiConfiguration"),
            let saved = try? JSONDecoder().decode(AIConfiguration.self, from: data)
        else { return }
        cancelGeneration()
        do {
            try dependencies.removeCredential(saved.credentialAccount)
        } catch {
            generationStatus = "The API key could not be removed. Try again."
            return
        }
        reloadSavedAIAvailability()
        generationStatus = "API key removed. Saved designs are retained; books use covers."
    }

    func setAmbientActive(_ active: Bool) {
        ambientActive = active
        if active {
            automaticGenerationTask?.cancel()
            if isGenerating { cancelGeneration() }
        }
    }

    private(set) var styles: [Int: SpineStyle] = [:] {
        didSet { if styles != oldValue { presentationRevision += 1 } }
    }
    private(set) var isLoading = false
    private(set) var hardcoverConnectionPhase: HardcoverConnectionPhase?
    private(set) var hasCompletedWelcome: Bool

    /// Offer setup only after startup has checked local snapshots and the saved account.
    var shouldOfferWelcome: Bool {
        hasLoadedLibrarySnapshot && !hasCompletedWelcome && !hardcoverConnected && !hasCWAPassword
            && !isSample
            && sourceSnapshots.isEmpty && allBooks.isEmpty
    }

    func completeWelcome() {
        hasCompletedWelcome = true
        dependencies.defaults.set(true, forKey: "hasCompletedWelcome")
        if cloudSyncSuppressedForWelcome {
            cloudSyncSuppressedForWelcome = false
            queueCloudSync()
        }
    }

    /// Removes the local Hardcover login and library before startup for a fresh sign-in check.
    /// Other provider accounts, artwork, saved designs, and display preferences are retained.
    func resetHardcoverSetup() async throws {
        guard !hasStarted else { throw SetupResetError.alreadyStarted }
        guard (try? hardcoverSession.remove()) != nil,
            dependencies.readCredential(HardcoverSession.accessAccount) == nil,
            dependencies.readCredential(HardcoverSession.refreshAccount) == nil
        else {
            throw SetupResetError.credentialRemovalFailed
        }
        sourceSaveRevision &+= 1
        sourceSnapshots = try await persistence.resetHardcoverSnapshot(
            legacyURL: snapshotURL, revision: sourceSaveRevision)
        let defaults = dependencies.defaults
        for key in [
            "activeHardcoverAccountID", "hasCompletedWelcome", "syncAttempt.hardcover",
            "syncSuccess.hardcover",
        ] {
            defaults.removeObject(forKey: key)
        }
        activeHardcoverAccountID = nil
        hasCompletedWelcome = false
        hardcoverConnected = false
        hardcoverSessionExpired = false
        sourceErrors[LibrarySource.hardcover.rawValue] = nil
        // Remote snapshots must not restore the account while its first-run flow is open.
        cloudSyncSuppressedForWelcome = true
        hardcoverEnabled = true
    }

    private enum SetupResetError: LocalizedError {
        case alreadyStarted
        case credentialRemovalFailed

        var errorDescription: String? {
            switch self {
            case .alreadyStarted: "Restart Bookworms before resetting Hardcover setup."
            case .credentialRemovalFailed: "The saved Hardcover login could not be removed."
            }
        }
    }

    private(set) var hardcoverConnected = false
    /// Whether Hardcover rejected the saved login during the latest sync. The credential stays
    /// saved; Settings offers a new link code instead of showing the account as connected.
    private(set) var hardcoverSessionExpired = false
    /// Whether the reader has to sign in to Hardcover again: Hardcover rejected the saved login
    /// of a source that is on. A source the reader turned off needs nothing. Neither does an
    /// Apple TV that never connected Hardcover, because a CWA library alone is a complete setup:
    /// only a request made with a saved login sets `hardcoverSessionExpired`, and disconnecting
    /// clears it.
    var hardcoverNeedsReconnect: Bool { hardcoverEnabled && hardcoverSessionExpired }
    private(set) var connectionRevision = 0
    var isConnected: Bool { !isSample && LibrarySource.allCases.contains { syncs($0) } }
    /// Whether a refresh syncs `source`: it is on and has a saved login. The cached flags
    /// answer without a Keychain read.
    private func syncs(_ source: LibrarySource) -> Bool {
        switch source {
        case .hardcover: hardcoverEnabled && hardcoverConnected
        case .cwa: cwaEnabled && hasCWAPassword
        }
    }
    /// The empty shelf's hint: how to connect a source, which setting to change when shelf
    /// choices hide every book, or that a connected library has no books.
    var emptyShelfHint: String {
        guard isConnected else { return "Connect a source in Settings to explore your books." }
        guard allBooks.isEmpty else {
            return "No books match your shelf choices. Change Collection in Settings → Shelf."
        }
        if !sourceErrors.isEmpty {
            return "Your books couldn't load. Check Settings → Sources, then sync again."
        }
        if isLoading || enabledSnapshots().isEmpty { return "Loading your books…" }
        return "Your library has no books yet. Books you add appear after the next sync."
    }
    var hardcoverEnabled: Bool {
        didSet {
            dependencies.defaults.set(hardcoverEnabled, forKey: "hardcoverEnabled")
            sourceConfigurationChanged()
        }
    }
    var cwaEnabled: Bool {
        didSet {
            dependencies.defaults.set(cwaEnabled, forKey: "cwaEnabled")
            sourceConfigurationChanged()
        }
    }
    var cwaConfiguration: CWAConfiguration {
        didSet {
            guard cwaConfiguration != oldValue else { return }
            sourceConfigurationChanged()
        }
    }
    var hasCWAPassword: Bool { credentials.contains("cwa-password") }
    var shelfPreferences: ShelfPreferences {
        didSet {
            if let data = try? JSONEncoder().encode(shelfPreferences) {
                dependencies.defaults.set(data, forKey: "shelfPreferences")
            }
            updateShelf()
        }
    }
    var iCloudEnabled: Bool {
        didSet {
            iCloudToggles += 1
            dependencies.defaults.set(iCloudEnabled, forKey: "iCloudEnabled")
            invalidateCloudSync()
            // Turning storage on checks the Hardcover accounts again; off, nothing asks.
            cloudAccountsCleared = false
            otherICloudAccounts = []
            iCloudLibraryChoices = []
            // Book Wall stops waiting for the cancelled read; a later read rebuilds it.
            hasReadCompanionRecords = true
            if iCloudEnabled {
                // The example profile never syncs, so turning storage on asks for the iCloud
                // library instead.
                if isExample { isSample = false }
                // Turning storage on syncs with the current iCloud user, so a sync's user check
                // (`cloudAccountChanged()`) compares later users with that one.
                dependencies.defaults.removeObject(forKey: Self.cloudUserKey)
                queueCloudSync()
            } else {
                // Companion designs, covers, and series looks apply only with iCloud storage
                // on. The on-disk caches stay, so turning iCloud back on restores them. The
                // example profile's own records stay.
                if !isExample {
                    spineDesigns = [:]
                    seriesLinks = [:]
                    pickedLinks = [:]
                    seriesLooks = [:]
                    refreshSeriesSources()
                    if !coverChoices.isEmpty {
                        coverChoices = [:]
                        rebuildLibrary()
                    }
                }
                // The toggle shows Off and the footer explains the rest, so no status shows.
                cloudStatus = ""
            }
        }
    }
    private(set) var cloudStatus = "Waiting for iCloud…" { didSet { writeSyncDiagnostics() } }
    private(set) var sourceErrors: [String: String] {
        didSet { dependencies.defaults.set(sourceErrors, forKey: "sourceErrors") }
    }
    @ObservationIgnored private var sourceSnapshots: [SourceSnapshot] = []
    @ObservationIgnored private var cloudTask: Task<Void, Never>?
    @ObservationIgnored private var cloudPending = false
    @ObservationIgnored private var cloudBacked = false
    private(set) var isSample = false {
        didSet {
            guard oldValue, !isSample else { return }
            if isExample {
                // Example records are keyed by real book IDs and draw without revalidation, so
                // they must never reach a real library, even with iCloud storage off. Its
                // filter names the example's authors and genres, so the library opens unfiltered.
                isExample = false
                shelfFilter = nil
                seriesLinks = [:]
                pickedLinks = [:]
                seriesLooks = [:]
                spineDesigns = [:]
            }
            // Every way out, including a verified token that skips the download, shows the
            // saved library in place of the sample's books.
            rebuildLibrary()
        }
    }
    /// Whether the shelf shows the bundled example profile (`showExample()`), a sample library of
    /// real books that lives in memory only. `isSample` is set with it, so syncing, generation,
    /// saved styles, and Top Shelf skip it; it also never reads companion records, loads social
    /// data, or saves series picks. Leaving sample mode, by connecting a source or turning on
    /// iCloud storage, ends it.
    private(set) var isExample = false
    /// Whether the welcome and the empty shelf offer **View example profile**: the build bundles
    /// it and no source has a saved login, even a turned-off one, since the example never syncs.
    var offersExample: Bool {
        dependencies.exampleProfile != nil && !hasSavedLogin && !isExample
    }
    private var hasSavedLogin: Bool { hardcoverConnected || hasCWAPassword }
    /// The date the year views treat as today: the example profile's sync date, so its Book Wall
    /// doesn't empty as the bundled snapshot ages.
    var now: Date { isExample ? syncedAt ?? .now : .now }
    private(set) var syncedAt: Date?
    var message: String?
    private(set) var hardcoverDeviceAuth: HardcoverDeviceAuth?
    private(set) var hardcoverDeviceAuthLoading = false
    var hardcoverDeviceAuthMessage: String?
    @ObservationIgnored private var hardcoverPollingTask: Task<Void, Never>?
    var requestedBookID: Int?
    func book(withID id: Int) -> Book? { allBooks.first { $0.id == id } }
    /// The review for `year`, or the most recent year's when `year` is `nil` or has no books.
    func yearInReview(_ year: Int?) -> YearInReview? {
        readingYears.first { $0.year == year } ?? readingYears.first
    }
    func isBookReadByUser(_ id: Int) -> Bool {
        guard hardcoverConnected || isSample else { return false }
        return allBooks.first { $0.id == id }?.isMarkedRead == true
    }
    private var snapshotURL: URL { dependencies.legacySnapshotURL }
    @ObservationIgnored private var analysisTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var cloudSyncSuppressedForWelcome = false
    @ObservationIgnored private var lastManualRefresh: Date?

    init(dependencies: LibraryDependencies = LibraryDependencies()) {
        self.dependencies = dependencies
        hardcoverSession = HardcoverSession(dependencies: dependencies)
        persistence = LibraryPersistence(
            sourceStore: dependencies.sourceStore,
            styleCacheURL: dependencies.styleStore.cacheURL,
            writeTopShelf: dependencies.writeTopShelf)
        let defaults = dependencies.defaults
        hasCompletedWelcome = defaults.bool(forKey: "hasCompletedWelcome")
        credentials = CredentialAvailability(read: dependencies.readCredential)
        bookCount = Self.clampedBookCount(
            defaults.object(forKey: "bookCount") as? Int ?? BookLimit.maximum)
        aiConfiguration =
            defaults.data(forKey: "aiConfiguration")
            .flatMap { try? JSONDecoder().decode(AIConfiguration.self, from: $0) }
            ?? AIConfiguration()
        hardcoverEnabled = defaults.object(forKey: "hardcoverEnabled") as? Bool ?? true
        cwaEnabled = defaults.bool(forKey: "cwaEnabled")
        cwaConfiguration =
            defaults.data(forKey: "cwaConfiguration")
            .flatMap { try? JSONDecoder().decode(CWAConfiguration.self, from: $0) }
            ?? CWAConfiguration()
        shelfPreferences =
            defaults.data(forKey: "shelfPreferences")
            .flatMap { try? JSONDecoder().decode(ShelfPreferences.self, from: $0) }
            ?? ShelfPreferences()
        // Opt-in: the published privacy policy describes iCloud storage as off by default.
        iCloudEnabled = defaults.object(forKey: "iCloudEnabled") as? Bool ?? false
        matchSeriesSpines = defaults.bool(forKey: Self.matchSeriesSpinesKey)
        activeHardcoverAccountID = defaults.string(forKey: "activeHardcoverAccountID")
        accountMerges =
            defaults.dictionary(forKey: "iCloudAccountMerges") as? [String: String] ?? [:]
        sourceErrors = defaults.dictionary(forKey: "sourceErrors") as? [String: String] ?? [:]
    }

    private func sourceConfigurationChanged() {
        sourceRevision += 1
        invalidateCloudSync()
        // Book Wall stops waiting for the cancelled read; a later read rebuilds it.
        hasReadCompanionRecords = true
        rebuildLibrary()
        if hasStarted {
            if !hardcoverEnabled { queueSpineCachePrune() }
            queueCloudSync()
        }
    }

    /// Cancels the cloud sync and companion-record read. It leaves Book Wall's wait
    /// (`hasReadCompanionRecords`) to callers, since some of them restart the read.
    private func invalidateCloudSync() {
        cloudRevision += 1
        cloudTask?.cancel()
        cloudTask = nil
        cloudPending = false
        spineDesignTask?.cancel()
        spineDesignTask = nil
        spineDesignTaskIdentity = nil
    }

    func start() async {
        guard !hasStarted, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        if dependencies.allowLaunchOverrides,
            ProcessInfo.processInfo.arguments.contains("--reset-hardcover-setup")
        {
            do {
                try await resetHardcoverSetup()
            } catch {
                message = readable(error)
            }
        }
        hasStarted = true
        #if DEBUG && targetEnvironment(simulator)
            // `--test-hardcover-rejected` marks the sidebar as it is after Hardcover rejects the
            // saved login, for captures. A simulator has no login to reject, so this sets the
            // flag without one, which no sync can do: Settings → Sources then shows **Reconnect
            // Hardcover** beside a Hardcover toggle that is unavailable, as it is while signed
            // out.
            if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.arguments.contains("--test-hardcover-rejected")
            {
                hardcoverSessionExpired = true
            }
        #endif
        if dependencies.allowLaunchOverrides,
            ProcessInfo.processInfo.arguments.contains("--sample-library")
        {
            showSample()
            hasLoadedLibrarySnapshot = true
            hasReadCompanionRecords = true
            // The sample library never syncs, so nothing replaces the launch status.
            cloudStatus = ""
            #if DEBUG
                showAccountPromptPreview()
            #endif
            return
        }
        aiRecords = dependencies.styleStore.load()
        reloadCredentialAvailability()
        #if DEBUG
            if dependencies.allowLaunchOverrides,
                let key = ProcessInfo.processInfo.environment["GEMINI_BOOTSTRAP_TOKEN"]
            {
                aiConfiguration = AIConfiguration()
                _ = saveAI(key: key)
                bookCount = BookLimit.maximum
            }
        #endif
        if let data = try? Data(contentsOf: snapshotURL),
            let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data)
        {
            allBooks = snapshot.books
            books = Array(allBooks.prefix(bookCount))
            syncedAt = snapshot.syncedAt
            restoreSavedStyles(books)
            publishTopShelf()
        }
        sourceSnapshots = dependencies.sourceStore.load()
        if sourceSnapshots.isEmpty, !allBooks.isEmpty, let syncedAt {
            sourceSnapshots = [
                SourceSnapshot(
                    source: .hardcover, accountID: "hardcover", books: allBooks, syncedAt: syncedAt)
            ]
            _ = try? await saveSources()
        }
        seedSchedule()
        if let savedToken = hardcoverSession.storedAccessToken() {
            hardcoverConnected = (try? HardcoverToken(savedToken)) != nil
            if !hardcoverConnected {
                message = HardcoverError.invalidToken.localizedDescription
            }
        }
        rebuildLibrary()
        #if DEBUG
            // `--example-profile` opens the bundled example profile in place of the welcome, for
            // device checks and captures, when no source is connected and no library is saved.
            if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.arguments.contains("--example-profile")
            {
                await showExample()
            }
        #endif
        hasLoadedLibrarySnapshot = true
        if !hardcoverEnabled { queueSpineCachePrune() }
        if cloudSyncSuppressedForWelcome, !shouldOfferWelcome {
            // A retained provider can skip setup, so no welcome completion will release this gate.
            cloudSyncSuppressedForWelcome = false
        }
        if iCloudEnabled {
            if cloudSyncSuppressedForWelcome {
                cloudStatus = "iCloud storage waits until setup finishes."
            } else {
                // The account may have changed while the app wasn't running, so the sync and the
                // companion read wait for the iCloud user check. The check counts at once, so
                // work the refresh below queues waits for it too. Until the sync's Hardcover
                // account check clears, the companion read shows only the disk caches.
                if let previous = dependencies.defaults.string(forKey: Self.cloudUserKey) {
                    cloudUserChecks += 1
                    Task { [weak self] in await self?.checkCloudUserAtLaunch(previous: previous) }
                } else {
                    queueSpineDesignRefresh()
                    // A due refresh below waits for this sync, so it starts at once.
                    queueCloudSync(delay: .zero)
                }
            }
        } else {
            cloudStatus = ""
        }
        // Book Wall waits for the CloudKit read that follows the sync's Hardcover account check.
        if spineDesignTask == nil, cloudTask == nil, cloudUserChecks == 0 {
            hasReadCompanionRecords = true
        } else {
            let limit = dependencies.companionReadLimit
            Task { [weak self] in
                await limit()
                self?.hasReadCompanionRecords = true
            }
        }
        #if DEBUG
            if dependencies.allowLaunchOverrides,
                let token = ProcessInfo.processInfo.environment["HARDCOVER_BOOTSTRAP_TOKEN"]
            {
                _ = await connect(token)
            }
            if dependencies.allowLaunchOverrides,
                let server = ProcessInfo.processInfo.environment["CWA_BOOTSTRAP_SERVER"],
                let username = ProcessInfo.processInfo.environment["CWA_BOOTSTRAP_USERNAME"],
                let password = ProcessInfo.processInfo.environment["CWA_BOOTSTRAP_PASSWORD"]
            {
                _ = await connectCWA(
                    CWAConfiguration(server: server, username: username), password: password)
            }
        #endif
        if isConnected { await refresh() }
        #if DEBUG
            if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.arguments.contains("--regenerate-spines")
            {
                regenerateSpines()
            } else if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.arguments.contains("--regenerate-missing-spines")
            {
                regenerateSpines(onlyMissing: true)
            }
        #endif
    }

    private func restoreVisibleFonts() {
        fontTask?.cancel()
        guard BookPresentation.showsGeneratedSpines else { return }
        let ids = Set(books.map(\.id))
        let records = ids.compactMap { aiRecords[$0] }
        fontTask = Task { [weak self] in
            for record in records {
                guard !Task.isCancelled else { return }
                guard
                    let font = try? await GoogleFontLibrary.shared.restore(
                        record.font, weight: record.weight)
                else { continue }
                guard !Task.isCancelled, let self else { return }
                // A completed download must not replace a newer generated choice.
                guard aiRecords[record.bookID]?.generatedAt == record.generatedAt else { continue }
                // A blocked family, such as Bangers, restores as its upright stand-in. Only the
                // in-memory record changes here; `GoogleFontLibrary.restore` maps the family on
                // every restore, so a stored record in the blocked family restores the same way.
                var updated = record
                updated.font = font
                updated.style.fontName = font.postScriptName
                aiRecords[record.bookID] = updated
                styles[record.bookID] = updated.style
                fontRevision += 1
            }
        }
    }

    func startHardcoverDeviceAuth() {
        hardcoverPollingTask?.cancel()
        hardcoverPollingTask = nil
        hardcoverDeviceAuth = nil
        hardcoverDeviceAuthLoading = true
        hardcoverDeviceAuthMessage = nil

        hardcoverPollingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let auth = try await dependencies.requestHardcoverDeviceAuth()
                guard !Task.isCancelled else { return }
                self.hardcoverDeviceAuth = auth
                self.hardcoverDeviceAuthLoading = false
                self.hardcoverDeviceAuthMessage = "Waiting for authorization…"

                var interval = Duration.seconds(auth.interval > 0 ? auth.interval : 5)
                while !Task.isCancelled {
                    try await dependencies.sleep(interval)
                    guard !Task.isCancelled else { break }

                    do {
                        let pollResult = try await dependencies.pollHardcoverDeviceToken(
                            auth.deviceCode)
                        guard !Task.isCancelled else { break }
                        switch pollResult {
                        case .pending:
                            continue
                        case .slowDown:
                            interval += .seconds(5)
                            continue
                        case .expired:
                            self.startHardcoverDeviceAuth()
                            return
                        case .accessDenied:
                            self.hardcoverDeviceAuthMessage = "Hardcover authorization was denied."
                            self.hardcoverDeviceAuth = nil
                            return
                        case .success(let tokens):
                            guard !self.isLoading else {
                                // Approval consumes the code; show a retry instead of a stopped waiter.
                                self.revokeUnsaved(tokens)
                                self.hardcoverDeviceAuth = nil
                                self.hardcoverDeviceAuthMessage =
                                    "A library sync is finishing. Request a new link code to connect."
                                return
                            }
                            self.hardcoverDeviceAuth = nil
                            self.hardcoverDeviceAuthMessage = nil
                            self.isLoading = true
                            defer { self.isLoading = false }
                            _ = await self.connectValidatedToken(
                                tokens, revision: self.sourceRevision)
                            return
                        }
                    } catch {
                        guard !Task.isCancelled else { break }
                        self.hardcoverDeviceAuthMessage = UserFacingError.hardcoverMessage(error)
                        // Hardcover won't accept a rejected code again; the message offers a new one.
                        if case HardcoverError.invalidAuthorizationCode = error { return }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.hardcoverDeviceAuthLoading = false
                self.hardcoverDeviceAuthMessage = UserFacingError.hardcoverMessage(error)
            }
        }
    }

    func cancelHardcoverDeviceAuth() {
        hardcoverPollingTask?.cancel()
        hardcoverPollingTask = nil
        hardcoverDeviceAuthLoading = false
        hardcoverDeviceAuth = nil
        hardcoverDeviceAuthMessage = nil
    }

    /// Connects with a token that has no refresh token, such as a personal access token.
    func connect(_ rawToken: String) async -> Bool {
        guard !isLoading else { return false }
        let token: String
        do { token = try HardcoverToken(rawToken).value } catch {
            message = readable(error)
            return false
        }
        isLoading = true
        let revision = sourceRevision
        defer { isLoading = false }
        return await connectValidatedToken(HardcoverTokens(accessToken: token), revision: revision)
    }

    /// Validates `tokens` and saves the login, downloading the account's library first unless it
    /// is the active account's and less than a day old. A login that isn't saved, because the
    /// download fails, the account changes, or another source change wins, is revoked
    /// (`revokeUnsaved(_:)`).
    private func connectValidatedToken(_ tokens: HardcoverTokens, revision: Int) async -> Bool {
        hardcoverConnectionPhase = .validatingAccount
        message = nil
        var saved = false
        defer {
            hardcoverConnectionPhase = nil
            if !saved { revokeUnsaved(tokens) }
        }
        let token = tokens.accessToken
        do {
            let accountID = try await dependencies.validateHardcover(token)
            guard revision == sourceRevision, !Task.isCancelled else { return false }
            // The validated account's own newest snapshot, whose covers a download keeps; the
            // active account may be another one.
            let previous =
                sourceSnapshots.filter {
                    $0.source == .hardcover && $0.accountID == accountID
                }
                .max { $0.syncedAt < $1.syncedAt }
            // The active account's fresh library isn't downloaded again: the replacement login
            // is saved, and the library keeps its daily schedule.
            if activeHardcoverAccountID == accountID, let previous,
                RefreshPolicy.isFresh(previous.syncedAt, now: dependencies.now())
            {
                try saveHardcoverCredential(tokens)
                saved = true
                hardcoverConnected = true
                hardcoverSessionExpired = false
                connectionRevision += 1
                isSample = false
                hardcoverEnabled = true
                sourceErrors[LibrarySource.hardcover.rawValue] = nil
                message = Self.verifiedTokenMessage
                return true
            }
            schedule.recordAttempt(.hardcover, now: dependencies.now())
            hardcoverConnectionPhase = .downloadingLibrary
            let result = try await dependencies.fetchHardcover(token, previous)
            guard revision == sourceRevision, !Task.isCancelled else { return false }
            guard result.accountID == accountID else { throw HardcoverError.invalidToken }
            try saveHardcoverCredential(tokens)
            saved = true
            hardcoverConnected = true
            hardcoverSessionExpired = false
            connectionRevision += 1
            hardcoverEnabled = true
            hardcoverConnectionPhase = .savingLibrary
            await install(
                result.books, source: .hardcover, accountID: accountID, series: result.series,
                username: result.username)
            return true
        } catch {
            guard revision == sourceRevision, !Task.isCancelled else { return false }
            // This login isn't saved, so no Disconnect button appears; the reader connects again.
            message =
                if case HardcoverError.insufficientScope = error {
                    Self.unsavedScopeMessage
                } else {
                    UserFacingError.hardcoverMessage(error)
                }
            sourceErrors[LibrarySource.hardcover.rawValue] = message
            return false
        }
    }

    /// Ends a device-flow login that the Apple TV won't keep, in its own task, so Hardcover's
    /// Authorized Apps page doesn't list it. A failure is ignored, as when the reader removes a
    /// saved login (`HardcoverSession.remove()`). A personal access token has no refresh token
    /// and isn't revoked, since the reader may use it elsewhere.
    private func revokeUnsaved(_ tokens: HardcoverTokens) {
        guard let refreshToken = tokens.refreshToken else { return }
        Task { try? await dependencies.revokeHardcoverToken(refreshToken) }
    }

    private func saveHardcoverCredential(_ tokens: HardcoverTokens) throws {
        #if DEBUG && targetEnvironment(simulator)
            if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.environment["HARDCOVER_BOOTSTRAP_TOKEN"] != nil
            {
                // An unsigned simulator can lack Keychain access. The authorized bootstrap
                // token remains in this process only; the source snapshot is saved separately.
                try? hardcoverSession.save(tokens)
                return
            }
        #endif
        try hardcoverSession.save(tokens)
    }

    func refresh(manual: Bool = false) async {
        guard !PerformanceDiagnostics.isolates("background") else { return }
        guard !isLoading, !isGenerating, !isExample else { return }
        if manual {
            guard lastManualRefresh.map({ dependencies.now().timeIntervalSince($0) >= 10 }) ?? true
            else {
                return
            }
            lastManualRefresh = dependencies.now()
        }
        isLoading = true
        defer {
            isLoading = false
            artworkRevision += 1
            queueAutomaticGeneration()
        }
        let revision = sourceRevision
        // Another device may have saved a fresh snapshot of the same account, so a due automatic
        // check reads iCloud first. Each source's gate is checked again afterward, and only the
        // sources still due are fetched. A source without a saved credential can't fetch, so it
        // doesn't hold `isLoading` through the read.
        let pullsCloud =
            !manual && iCloudEnabled && !cloudSyncSuppressedForWelcome
            && LibrarySource.allCases.contains { syncs($0) && isDue($0) }
        if pullsCloud {
            if cloudTask == nil { queueCloudSync(delay: .zero) }
            await waitForCloudSync(atMost: .seconds(10))
            guard revision == sourceRevision, !Task.isCancelled else { return }
        }
        var failures: [String] = []
        if hardcoverEnabled, manual || isDue(.hardcover),
            let savedToken = hardcoverSession.storedAccessToken()
        {
            do {
                schedule.recordAttempt(.hardcover, now: dependencies.now())
                let token = await hardcoverSession.renewedIfExpiring(savedToken)
                let result: HardcoverLibrary
                do {
                    result = try await dependencies.fetchHardcover(token, activeHardcoverSnapshot())
                } catch HardcoverError.invalidToken {
                    // Hardcover can reject a token before its stated expiry. Renew it once.
                    guard let renewed = try await hardcoverSession.renew(rejected: token),
                        renewed != token
                    else { throw HardcoverError.invalidToken }
                    result = try await dependencies.fetchHardcover(
                        renewed, activeHardcoverSnapshot())
                }
                guard revision == sourceRevision, !Task.isCancelled else { return }
                await install(
                    result.books, source: .hardcover, accountID: result.accountID,
                    series: result.series, username: result.username)
            } catch {
                guard revision == sourceRevision, !Task.isCancelled else { return }
                let text = UserFacingError.hardcoverMessage(error)
                sourceErrors[LibrarySource.hardcover.rawValue] = text
                failures.append(text.hasPrefix("Hardcover") ? text : "Hardcover: " + text)
                switch error as? HardcoverError {
                case .invalidToken: hardcoverSessionExpired = true
                default: break
                }
            }
        }
        if cwaEnabled, manual || isDue(.cwa),
            let password = dependencies.readCredential("cwa-password")
        {
            do {
                schedule.recordAttempt(.cwa, now: dependencies.now())
                let configuration = cwaConfiguration
                let result = try await dependencies.fetchCWA(configuration, password)
                // A response belongs to the configuration captured before suspension.
                guard revision == sourceRevision, !Task.isCancelled else { return }
                await install(result, source: .cwa, accountID: configuration.identity)
            } catch {
                guard revision == sourceRevision, !Task.isCancelled else { return }
                sourceErrors[LibrarySource.cwa.rawValue] = readable(error)
                failures.append("CWA: " + readable(error))
            }
        }
        if !failures.isEmpty {
            message = failures.joined(separator: "\n")
        }
        // Each refresh reads iCloud once, which also retries an upload that failed. An installed
        // snapshot queues its own upload.
        if !pullsCloud { queueCloudSync() }
    }

    /// The snapshot of the source's active account, which decides the source's schedule.
    private func activeSnapshot(_ source: LibrarySource) -> SourceSnapshot? {
        switch source {
        case .hardcover: activeHardcoverSnapshot()
        case .cwa: activeCWASnapshot()
        }
    }

    /// The snapshot of the configured CWA account, which decides CWA's schedule; another CWA
    /// account's snapshot never does.
    private func activeCWASnapshot() -> SourceSnapshot? {
        sourceSnapshots.first { $0.source == .cwa && $0.accountID == cwaConfiguration.identity }
    }

    /// Whether an automatic check of `source` is due. Without a snapshot of the source's active
    /// account, the daily gate ignores the last success; a Hardcover snapshot shown before an
    /// account is active doesn't count.
    private func isDue(_ source: LibrarySource) -> Bool {
        let hasSnapshot =
            activeSnapshot(source) != nil
            && (source != .hardcover || activeHardcoverAccountID != nil)
        return schedule.isDue(source, now: dependencies.now(), hasSnapshot: hasSnapshot)
    }

    func connectCWA(_ configuration: CWAConfiguration, password: String) async -> Bool {
        guard !isLoading, !isGenerating else { return false }
        isLoading = true
        let revision = sourceRevision
        defer { isLoading = false }
        do {
            _ = try configuration.baseURL()
            guard !configuration.username.isEmpty, !configuration.username.contains(":"),
                !password.isEmpty
            else { throw SourceError.invalidCredentials }
            if sourceSnapshots.contains(where: { $0.source == .cwa }) {
                schedule.recordAttempt(.cwa, now: dependencies.now())
            } else {
                // A failed first connection has no library to sync; allow corrected login details.
                schedule.seed(.cwa, date: dependencies.now())
            }
            let result = try await dependencies.fetchCWA(configuration, password)
            guard revision == sourceRevision, !Task.isCancelled else { return false }
            try dependencies.saveCredential(password, "cwa-password")
            credentials.reload("cwa-password")
            cwaConfiguration = configuration
            dependencies.defaults.set(
                try JSONEncoder().encode(configuration), forKey: "cwaConfiguration")
            cwaEnabled = true
            await install(result, source: .cwa, accountID: configuration.identity)
            return true
        } catch {
            guard revision == sourceRevision, !Task.isCancelled else { return false }
            message = readable(error)
            sourceErrors[LibrarySource.cwa.rawValue] = readable(error)
            writeSyncDiagnostics()
            return false
        }
    }

    /// A rejected Hardcover login, else the source's sync error, else the next scheduled check.
    /// `nil` when no check is scheduled: one is already due, or no refresh syncs the source.
    func sourceStatus(_ source: LibrarySource, dateFormat: AppDateFormat = .monthName) -> String? {
        // The rejection comes first because Settings shows **Reconnect Hardcover** beside this
        // status. The saved error can be an older one of another kind, or none: social sync can
        // find the rejection, and a sync error ends when iCloud brings a newer library.
        if source == .hardcover, hardcoverSessionExpired {
            return HardcoverError.invalidToken.localizedDescription
        }
        if let error = sourceErrors[source.rawValue] { return error }
        guard syncs(source), let last = schedule.lastAttempt(source) else { return nil }
        let successful = activeSnapshot(source)?.syncedAt
        let next = successful.map { $0.addingTimeInterval(86400) } ?? last.addingTimeInterval(300)
        return next > dependencies.now()
            ? "Next check: " + dateFormat.string(from: next) + " · "
                + next.formatted(date: .omitted, time: .shortened)
            : nil
    }

    func refreshOnThisDay() {
        var date = Date.now
        #if DEBUG && targetEnvironment(simulator)
            if let argument = ProcessInfo.processInfo.arguments.first(where: {
                $0.hasPrefix("--on-this-day-date=")
            }),
                let override = ISO8601DateFormatter()
                    .date(
                        from: argument.dropFirst("--on-this-day-date=".count) + "T12:00:00Z")
            {
                date = override
            }
        #endif
        let books = Book.finishedOnThisDay(allBooks, date: date, calendar: .current)
        let year = Calendar.current.component(.year, from: date)
        if year != onThisDayYear { onThisDayYear = year }
        if books != onThisDay { onThisDay = books }
    }

    func becameActive() async {
        refreshOnThisDay()
        guard hasStarted, !isSample else { return }
        await refresh()
        queueSpineDesignRefresh()
    }

    #if DEBUG && targetEnvironment(simulator)
        /// Scenario hook: changes a detail of every book, as a sync does when a book's community
        /// numbers have moved.
        func changeBooksAsASyncDoes() {
            allBooks = allBooks.map { book in
                var book = book
                book.ratingsCount = (book.ratingsCount ?? 0) + 1
                return book
            }
        }
    #endif

    #if DEBUG
        /// `--account-prompt=STATE` with `--sample-library`: shows one Hardcover account prompt
        /// with invented accounts, for wording and layout review. STATE is `other`, `deletion`,
        /// `mergeFailed`, or `choose`. The sample library never syncs, so nothing clears the
        /// prompt until the reader answers it.
        private func showAccountPromptPreview() {
            guard
                let argument = ProcessInfo.processInfo.arguments.first(where: {
                    $0.hasPrefix("--account-prompt=")
                })
            else { return }
            func account(_ id: String, _ username: String) -> CloudAccount {
                CloudAccount(id: id, username: username, bookIDs: [], syncedAt: .now)
            }
            switch argument.dropFirst("--account-prompt=".count) {
            case "other": otherICloudAccounts = [account("9001", "maple_reader")]
            case "deletion": showsICloudDeletionHelp = true
            case "mergeFailed": mergeFailure = Self.mergeFailedMessage
            case "choose":
                iCloudLibraryChoices = [
                    account("9001", "maple_reader"), account("9002", "birch_pages"),
                ]
            default: preconditionFailure("Unknown --account-prompt state")
            }
        }
    #endif

    /// Shows the fictional sample library, for `--sample-library` and tests.
    func showSample() {
        guard !isLoading else { return }
        var books = SampleLibrary.books
        #if DEBUG
            if dependencies.allowLaunchOverrides,
                ProcessInfo.processInfo.arguments.contains("--sample-pages")
            {
                books = (0..<24)
                    .map { index in
                        let book = SampleLibrary.books[index % SampleLibrary.books.count]
                        return Book(
                            id: index + 1, title: book.title, author: book.author,
                            description: book.description, pages: book.pages,
                            finished: book.finished)
                    }
            }
        #endif
        presentSample(books: books, series: SampleLibrary.allSeries)
    }

    /// Shows the bundled example profile (`ExampleProfile`) read-only, in sample mode, when the
    /// build has it and no source is connected. Returns whether it shows.
    ///
    /// `isExample` and `isLoading` are set before the read, so a refresh that starts meanwhile
    /// returns at once. A connection, or a library that iCloud brings, during the read wins: the
    /// example then doesn't show. Callers report a profile that can't be read.
    @discardableResult
    func showExample() async -> Bool {
        guard offersExample, let load = dependencies.exampleProfile, !isLoading, !isSample,
            allBooks.isEmpty
        else { return false }
        isExample = true
        isLoading = true
        let profile = await load()
        isLoading = false
        guard isExample, !hasSavedLogin, allBooks.isEmpty, let profile else {
            isExample = false
            return false
        }
        // Links and looks first: assigning the designs prepares the series drawing once with all.
        seriesLinks = profile.links
        seriesLooks = profile.looks
        spineDesigns = profile.designs
        syncedAt = profile.syncedAt
        presentSample(books: profile.books, series: profile.series)
        return true
    }

    /// Shows `books` as the sample library and completes the welcome. Sample mode keeps the
    /// books in memory: nothing saves, syncs, or generates for them.
    private func presentSample(books: [Book], series: [SeriesInfo]) {
        cancelShelfWork()
        allBooks = books
        seriesByID = Dictionary(
            series.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        styles = [:]
        isSample = true
        completeWelcome()
        message = nil
        updateShelf()
    }

    /// The status after a replacement login is saved for a fresh library, shown while the
    /// reconnection's social load runs.
    static let verifiedTokenMessage = "Hardcover token verified. Loading library…"
    static let unsavedScopeMessage =
        "Hardcover didn't give Bookworms permission to read your library. Connect again and allow access to your library."

    /// Removes `verifiedTokenMessage` once the reconnection's social load ends, keeping any
    /// later message.
    func clearVerifiedTokenMessage() {
        if message == Self.verifiedTokenMessage { message = nil }
    }

    func disconnect() {
        guard !isLoading else { return }
        cancelShelfWork()
        message = nil
        do { try hardcoverSession.remove() } catch { message = readable(error) }
        hardcoverConnected = false
        hardcoverSessionExpired = false
        sourceErrors[LibrarySource.hardcover.rawValue] = nil
        cloudAccountsCleared = false
        hardcoverEnabled = false
        isSample = false
        rebuildLibrary()
    }

    private func cancelShelfWork() {
        analysisTask?.cancel()
        fontTask?.cancel()
        generationTask?.cancel()
        automaticGenerationTask?.cancel()
        cancelHardcoverDeviceAuth()
    }

    /// The book's saved style, or its series source's when that source has a usable one
    /// (`SeriesDesigns`).
    func style(for book: Book) -> SpineStyle {
        if let source = seriesSources[book.id], source.id != book.id, let style = styles[source.id],
            SpineFontPolicy.allows(style.fontName)
        {
            return style
        }
        return styles[book.id] ?? .fallback(for: book)
    }

    private func install(
        _ result: [Book], source: LibrarySource, accountID: String, series: [SeriesInfo]? = nil,
        username: String? = nil
    ) async {
        sourceErrors[source.rawValue] = nil
        if source == .hardcover {
            setActiveHardcoverAccountID(accountID)
            hardcoverSessionExpired = false
        }
        let previous = sourceSnapshots.last {
            $0.source == source && $0.accountID == accountID
        }
        let snapshot = SourceSnapshot(
            source: source, accountID: accountID, books: result, syncedAt: dependencies.now(),
            series: series ?? previous?.series, username: username ?? previous?.username)
        // A complete Hardcover sync replaces snapshots from older builds and accounts.
        sourceSnapshots.removeAll {
            $0.source == source && (source == .hardcover || $0.accountID == accountID)
        }
        sourceSnapshots.append(snapshot)
        schedule.seed(source, date: snapshot.syncedAt)
        isSample = false
        message = nil
        rebuildLibrary()
        queueCloudSync()
        let snapshots = sourceSnapshots
        sourceSaveRevision &+= 1
        let saveRevision = sourceSaveRevision
        do {
            try await persistence.saveSources(snapshots, revision: saveRevision)
        } catch {
            if saveRevision == sourceSaveRevision {
                message = "Books loaded, but the offline library could not be saved."
            }
        }
    }

    private func saveSources() async throws -> Int {
        sourceSaveRevision &+= 1
        let revision = sourceSaveRevision
        try await persistence.saveSources(sourceSnapshots, revision: revision)
        return revision
    }

    private func setActiveHardcoverAccountID(_ id: String) {
        guard !id.isEmpty else { return }
        activeHardcoverAccountID = id
        dependencies.defaults.set(id, forKey: "activeHardcoverAccountID")
    }

    /// Seeds each source's sync schedule from the snapshot its active account uses, never from
    /// another account's: an older snapshot, such as the legacy `"hardcover"` placeholder that
    /// merges never remove, would set the last success and make the source look due again five
    /// minutes after each attempt.
    ///
    /// A snapshot newer than the source's last attempt, such as one another device saved to
    /// iCloud after a failed sync here, also ends that attempt's sync error and the `message`
    /// that reported it, as a sync here does (`install`).
    private func seedSchedule() {
        for source in LibrarySource.allCases {
            guard let synced = activeSnapshot(source)?.syncedAt else { continue }
            if let attempt = schedule.lastAttempt(source), attempt < synced,
                sourceErrors[source.rawValue] != nil
            {
                sourceErrors[source.rawValue] = nil
                message = nil
            }
            schedule.seed(source, date: synced)
        }
    }

    private func activeHardcoverSnapshot() -> SourceSnapshot? {
        let snapshots = sourceSnapshots.filter { $0.source == .hardcover }
        if let activeHardcoverAccountID {
            return snapshots.filter { $0.accountID == activeHardcoverAccountID }
                .max { $0.syncedAt < $1.syncedAt }
        }
        // Preserve existing cached covers before a legacy account can be verified.
        if hardcoverConnected {
            return snapshots.filter { $0.accountID == "hardcover" }
                .max { $0.syncedAt < $1.syncedAt }
        }
        // A newly restored device without a credential uses its newest library, which is its
        // only one unless the reader still has to choose (`chooseLibrary(_:)`).
        let libraries = CloudLibraryArchive.libraryIDs(of: snapshots, merges: accountMerges)
        return snapshots.filter { libraries.isEmpty || libraries.contains($0.accountID) }
            .max { $0.syncedAt < $1.syncedAt }
    }

    private func rebuildLibrary() {
        let measurement = PerformanceDiagnostics.begin("RebuildLibrary")
        defer { measurement.end() }
        guard !isSample else { return }
        let enabled = enabledSnapshots()
        let hardcover = enabled.first { $0.source == .hardcover }
        // Assigned once: each assignment prepares series designs again, with `seriesLinks`.
        var merged = LibraryMerge.books(from: enabled)
        if BookPresentation.showsCompanionCovers, let accountID = hardcover?.accountID,
            !coverChoices.isEmpty
        {
            for index in merged.indices where merged[index].isHardcoverBook {
                if let choice = coverChoices[merged[index].id], choice.accountID == accountID {
                    merged[index].chosenCoverURL = choice.coverURL
                }
            }
        }
        allBooks = merged
        seriesByID = Dictionary(
            (hardcover?.series ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        syncedAt = enabled.map(\.syncedAt).max()
        styles = aiRecords.mapValues(\.style)
        updateShelf()
    }

    /// The snapshots the shelf merges: one active Hardcover snapshot, so an older copy cannot
    /// supply stale covers, and the configured CWA library, each while its source is on.
    private func enabledSnapshots() -> [SourceSnapshot] {
        [hardcoverEnabled ? activeHardcoverSnapshot() : nil].compactMap(\.self)
            + sourceSnapshots.filter {
                $0.source == .cwa && cwaEnabled && $0.accountID == cwaConfiguration.identity
            }
    }

    private func updateShelf() {
        let measurement = PerformanceDiagnostics.begin("UpdateShelf")
        defer { measurement.end() }
        let source = shelfFilter.map { filter in allBooks.filter(filter.matches) } ?? allBooks
        // The fictional sample keeps its order; the example profile follows the shelf choices
        // like a real library.
        books =
            isSample && !isExample
            ? Array(source.prefix(bookCount))
            : activeShelfPreferences.select(source, limit: bookCount)
        if !isSample {
            restoreSavedStyles(books)
            restoreVisibleFonts()
            queueAutomaticGeneration()
        }
        publishTopShelf()
        updateBrowsingCovers()
    }

    private func updateBrowsingCovers() {
        let owned = Dictionary(
            allBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shelfSeries = books.compactMap {
            SeriesDesigns.styleSeries(of: $0, link: seriesLinks[$0.id])?.id
        }
        let order = shelfSeries + seriesByID.keys.sorted().filter { !shelfSeries.contains($0) }
        var seen = Set<URL>()
        let urls = order.compactMap { seriesByID[$0] }.flatMap(\.books)
            .compactMap { entry in
                owned[entry.id].map(\.preferredCoverURL) ?? entry.coverURL
            }
            .filter { seen.insert($0).inserted }
        if urls != browsingCoverURLs { browsingCoverURLs = urls }
    }

    private func writeSyncDiagnostics() {
        #if DEBUG
            let report: [String: Any] = [
                "cloudStatus": cloudStatus, "cloudBacked": cloudBacked,
                "iCloudEnabled": iCloudEnabled,
                "sources": sourceSnapshots.map {
                    ["source": $0.source.rawValue, "books": $0.books.count] as [String: Any]
                },
                "designs": aiRecords.count, "visibleBooks": books.count,
                "sourceErrors": sourceErrors,
                "updatedAt": dependencies.now().timeIntervalSince1970,
            ]
            let url = dependencies.diagnosticsDirectory.appending(path: "sync-status.json")
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
                .write(to: url, options: .atomic)
        #endif
    }

    /// The iCloud user that the last successful sync used (`cloudAccountChanged()`).
    static let cloudUserKey = "iCloudUserRecordName"
    /// The library that the last clear Hardcover account check used on an Apple TV without a
    /// credential, whose cached companion records show until the next check clears.
    static let clearedLibraryKey = "iCloudClearedLibraryID"

    /// Handles `CKAccountChanged`, which CloudKit also posts when the same account's state
    /// changes. Storage that is off stays off; turning it on clears the saved user anyway.
    /// Storage stays on while the signed-in user is the one the last sync used, or when no sync
    /// saved a user; otherwise, including when the user can't be read, it turns off.
    ///
    /// Cloud syncs and companion-record reads and writes stop while the user is read, so none
    /// of them exchanges this library with another account's iCloud data. They resume when the
    /// user is unchanged, including a series pick's save, which waits for the check
    /// (`waitForCloudUserChecks()`).
    func cloudAccountChanged() async {
        guard iCloudEnabled else { return }
        let toggles = iCloudToggles
        // Waiters resume after the outcome below, so a changed user's storage is already off.
        defer { resumeCloudUserCheckWaiters() }
        if let previous = dependencies.defaults.string(forKey: Self.cloudUserKey) {
            cloudUserChecks += 1
            // Book Wall keeps waiting for launch's read: it resumes below, or turning storage
            // off ends the wait.
            if hasStarted { invalidateCloudSync() }
            let user = await dependencies.cloudUserRecordName()
            cloudUserChecks -= 1
            if user == previous {
                resumeCloudWork()
                return
            }
        } else {
            // No sync saved a user, as before a reader signs in to iCloud when a failed sync asks
            // them to, so storage stays on. A sync that read no user, such as one offline, saves
            // none either; storage then stays on for whichever user follows, as such syncs do.
            resumeCloudWork()
            return
        }
        // A storage toggle made while CloudKit answered is the reader's newer choice.
        guard iCloudToggles == toggles else {
            resumeCloudWork()
            return
        }
        stopSyncingForChangedAccount()
    }

    /// Checks for an iCloud account change made while the app wasn't running, which posts no
    /// notice, against `previous`, the user the last sync saved. `start()` counts this check in
    /// `cloudUserChecks` before it starts the task, so launch doesn't wait for CloudKit while the
    /// companion read and sync do. Another user turns storage off; a user that can't be read, as
    /// when the Apple TV is offline, keeps it on.
    private func checkCloudUserAtLaunch(previous: String) async {
        let toggles = iCloudToggles
        defer { resumeCloudUserCheckWaiters() }
        let user = await dependencies.cloudUserRecordName()
        cloudUserChecks -= 1
        // A storage toggle made while CloudKit answered is the reader's newer choice.
        if let user, user != previous, iCloudEnabled, iCloudToggles == toggles {
            stopSyncingForChangedAccount()
        } else {
            resumeCloudWork(syncDelay: .zero)
        }
    }

    /// Resumes the work waiting for the iCloud user checks once none is reading the user.
    private func resumeCloudUserCheckWaiters() {
        guard cloudUserChecks == 0 else { return }
        let waiters = cloudUserCheckWaiters
        cloudUserCheckWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Turns storage off for a new iCloud user, so this library and that user's iCloud data
    /// stay apart until the reader turns storage on again.
    private func stopSyncingForChangedAccount() {
        dependencies.defaults.removeObject(forKey: Self.cloudUserKey)
        dependencies.defaults.removeObject(forKey: Self.clearedLibraryKey)
        cloudBacked = false
        iCloudEnabled = false
        if !hardcoverConnected {
            activeHardcoverAccountID = nil
            dependencies.defaults.removeObject(forKey: "activeHardcoverAccountID")
            rebuildLibrary()
        }
        cloudStatus =
            "Your iCloud account changed, so iCloud storage turned off. Turn it on to sync this library with the current account."
    }

    /// The archive a sync merges into the local copy: the local snapshots, legacy designs, and
    /// known merges.
    private var localArchive: CloudLibraryArchive {
        CloudLibraryArchive(
            sources: sourceSnapshots, designs: aiRecords,
            merges: accountMerges.isEmpty ? nil : accountMerges)
    }

    /// The archive a sync uploads: `localArchive` with a real Hardcover account's snapshot only
    /// when this Apple TV is signed in to that account or to one it merged into. A
    /// credential-free shelf's Hardcover snapshots came from iCloud, so uploading them again
    /// could restore an account whose data the reader deleted from iCloud.
    private var uploadArchive: CloudLibraryArchive {
        let signedIn = hardcoverConnected ? activeHardcoverAccountID : nil
        var archive = localArchive
        archive.sources.removeAll { snapshot in
            snapshot.source == .hardcover && snapshot.accountID != "hardcover"
                && signedIn.map {
                    CloudLibraryArchive.absorbs(snapshot.accountID, accountMerges, into: $0)
                } != true
        }
        return archive
    }

    /// Runs the Hardcover account check on `archive`, with the merges this Apple TV knows, and
    /// `worklist`. Returns whether the sync may use iCloud; otherwise it sets the prompt and the
    /// paused status.
    ///
    /// Signed in, the account in use is the active one. Without a credential, it is the library
    /// the reader chose, and a choice that is no longer a library is forgotten.
    private func applyAccountCheck(
        to archive: CloudLibraryArchive, worklist: SpineWorklistV1?
    ) -> Bool {
        var archive = archive
        archive.merges = (archive.merges ?? [:]).merging(accountMerges) { stored, _ in stored }
        if !hardcoverConnected, let chosen = activeHardcoverAccountID {
            let libraries = CloudLibraryArchive.libraryIDs(
                of: archive.sources, merges: archive.merges ?? [:])
            if !libraries.isEmpty, !libraries.contains(chosen) {
                activeHardcoverAccountID = nil
                dependencies.defaults.removeObject(forKey: "activeHardcoverAccountID")
                rebuildLibrary()
            }
        }
        let result = archive.check(
            worklist: worklist,
            signedInAccountID: hardcoverConnected ? activeHardcoverAccountID : nil,
            chosenAccountID: hardcoverConnected ? nil : activeHardcoverAccountID)
        otherICloudAccounts = []
        iCloudLibraryChoices = []
        switch result {
        case .clear(let accountID):
            cloudAccountsCleared = true
            if !hardcoverConnected {
                dependencies.defaults.set(accountID, forKey: Self.clearedLibraryKey)
            }
            return true
        case .otherAccounts(let accounts):
            otherICloudAccounts = accounts
            cloudStatus = "iCloud sync is paused until you choose Merge or Keep iCloud Off."
        case .chooseLibrary(let accounts):
            iCloudLibraryChoices = accounts
            cloudStatus = "iCloud sync is paused until you choose a library."
        }
        cloudAccountsCleared = false
        // The companion read that a clear check before the sync started stops with the sync. A
        // read of the disk caches alone goes on.
        if spineDesignTaskIdentity?.cachedOnly != true {
            spineDesignTask?.cancel()
            spineDesignTask = nil
            spineDesignTaskIdentity = nil
        }
        return false
    }

    /// The **Couldn't merge** alert's message for a failed copy or save.
    static let mergeFailedMessage = "Bookworms couldn't finish the merge. Try again later."

    /// **Merge**: copies each other account's companion records to the books it shares with
    /// this account's library (`copyAccountRecords`), newest account first so it wins a shared
    /// book, then records the merges and syncs, which uploads them. A failed copy records no
    /// merge and shows `mergeFailure`; the prompt returns at the next sync's check.
    func mergeOtherAccounts() async {
        let accounts = otherICloudAccounts
        otherICloudAccounts = []
        guard hardcoverConnected, let accountID = activeHardcoverAccountID, !accounts.isEmpty
        else { return }
        guard let library = activeHardcoverSnapshot(), library.accountID == accountID else {
            mergeFailure =
                "Your Hardcover library hasn't downloaded yet. Bookworms asks again when it has."
            return
        }
        do {
            for account in accounts.sorted(by: { $0.syncedAt > $1.syncedAt }) {
                let shared = library.books.filter { account.bookIDs.contains($0.id) }
                try await dependencies.copyAccountRecords(account.id, accountID, shared)
            }
        } catch {
            mergeFailure = Self.mergeFailedMessage
            return
        }
        // Storage turned off or the account changed while copying: that check decides.
        guard iCloudEnabled, hardcoverConnected, activeHardcoverAccountID == accountID else {
            return
        }
        for account in accounts { accountMerges[account.id] = accountID }
        cloudAccountsCleared = true
        // The sync reads the companion records once it uploads the merges.
        queueCloudSync(delay: .zero)
    }

    /// **Keep iCloud Off**: turns iCloud storage off, which ends the prompt until the reader
    /// turns storage on again, and explains how to delete Bookworms data from iCloud.
    func keepICloudOff() {
        iCloudEnabled = false
        showsICloudDeletionHelp = true
    }

    /// Shows the library of `accountID`, one the **Choose a library** prompt lists, on an Apple
    /// TV without a Hardcover credential, and saves the choice as the active account.
    func chooseLibrary(_ accountID: String) {
        guard !hardcoverConnected, iCloudLibraryChoices.contains(where: { $0.id == accountID })
        else { return }
        iCloudLibraryChoices = []
        setActiveHardcoverAccountID(accountID)
        rebuildLibrary()
        queueCloudSync(delay: .zero)
    }

    /// Returns once no `cloudAccountChanged()` call is reading the iCloud user.
    func waitForCloudUserChecks() async {
        while cloudUserChecks > 0 {
            await withCheckedContinuation { cloudUserCheckWaiters.append($0) }
        }
    }

    /// Restarts the cloud sync and companion-record read that an iCloud user check held back.
    /// The read uses CloudKit only when the Hardcover account check is already clear; otherwise
    /// it shows the disk caches and the sync's check starts the CloudKit read.
    private func resumeCloudWork(syncDelay: Duration = .seconds(2)) {
        guard hasStarted else { return }
        queueCloudSync(delay: syncDelay)
        queueSpineDesignRefresh()
        // An account-change check still reading the user holds the read back; Book Wall waits
        // for the read it resumes, or for `companionReadLimit`. With no read to run, it stops.
        if spineDesignTask == nil, cloudTask == nil, cloudUserChecks == 0 {
            hasReadCompanionRecords = true
        }
    }

    /// Queues a cloud sync, which uploads local snapshots and merges the archive's newer ones.
    /// `delay` batches the changes that follow one another; a sync already queued keeps its own.
    func queueCloudSync(delay: Duration = .seconds(2)) {
        guard !PerformanceDiagnostics.isolates("background") else { return }
        guard hasStarted, iCloudEnabled, !isSample, !cloudSyncSuppressedForWelcome else { return }
        cloudPending = true
        guard cloudTask == nil, cloudUserChecks == 0 else { return }
        let revision = cloudRevision
        cloudTask = Task { [weak self] in
            guard let self else { return }
            defer { if revision == cloudRevision { cloudTask = nil } }
            if delay > .zero {
                do { try await dependencies.sleep(delay) } catch { return }
            }
            while cloudPending && iCloudEnabled && revision == cloudRevision && !Task.isCancelled {
                cloudPending = false
                cloudStatus = "Syncing with iCloud…"
                do {
                    let archive = uploadArchive
                    // The user is read on both sides of the sync and saved only when both reads
                    // agree, so an account switch during the sync can't record the new user as
                    // the one this library synced with (`cloudAccountChanged()`).
                    let userBefore = await dependencies.cloudUserRecordName()
                    guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                        return
                    }
                    // A user other than the last sync's means the account changed, perhaps while
                    // launch couldn't read the user.
                    if let userBefore,
                        let previous = dependencies.defaults.string(forKey: Self.cloudUserKey),
                        userBefore != previous
                    {
                        stopSyncingForChangedAccount()
                        return
                    }
                    if !cloudAccountsCleared {
                        // A connected credential that validation hasn't tied to an account yet
                        // waits for it; validation's install queues another sync.
                        if hardcoverConnected, activeHardcoverAccountID == nil {
                            cloudStatus = "iCloud storage waits until Hardcover connects."
                            return
                        }
                        let stored = try await dependencies.readCloudArchive()
                        let worklist = try await dependencies.readSpineWorklist()
                        guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                            return
                        }
                        guard
                            applyAccountCheck(
                                to: stored ?? CloudLibraryArchive(), worklist: worklist)
                        else { return }
                        // The companion read, held back until now, runs beside the sync.
                        queueSpineDesignRefresh()
                    }
                    let remote = try await dependencies.syncCloud(archive)
                    let userAfter = await dependencies.cloudUserRecordName()
                    let cloudUser = userBefore == userAfter ? userAfter : nil
                    // Disabling storage or changing accounts invalidates even uncancellable replies.
                    guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                        return
                    }
                    // The user switched during the sync, so `remote` may hold another user's
                    // library. Merging it would upload it to the wrong user on a later sync, even
                    // with no saved user for `cloudAccountChanged()` to compare. A first read that
                    // failed leaves the saved user to compare.
                    if let userAfter,
                        let expected = userBefore
                            ?? dependencies.defaults.string(forKey: Self.cloudUserKey),
                        userAfter != expected
                    {
                        stopSyncingForChangedAccount()
                        return
                    }
                    // Another device may have added an account's data since the check above. The
                    // archive is in hand, so each sync checks it again before the merge, the
                    // worklist, and the companion read use it. A snapshot installed during the
                    // worklist read is kept, because the merge below reads the local copy after.
                    let worklist = try await dependencies.readSpineWorklist()
                    guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                        return
                    }
                    guard applyAccountCheck(to: remote, worklist: worklist) else { return }
                    let merged = remote.merging(localArchive)
                    sourceSnapshots = merged.sources
                    aiRecords = merged.designs
                    accountMerges = merged.merges ?? [:]
                    cloudBacked = true
                    if let cloudUser {
                        dependencies.defaults.set(cloudUser, forKey: Self.cloudUserKey)
                    }
                    do {
                        let savedSourceRevision = try await saveSources()
                        guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                            return
                        }
                        // A source installed during the save wrote newer snapshots; sync again
                        // so they upload and the status settles.
                        guard savedSourceRevision == sourceSaveRevision else {
                            cloudPending = true
                            continue
                        }
                        styleSaveRevision &+= 1
                        let styleRevision = styleSaveRevision
                        if let data = try await persistence.saveStyleCache(
                            aiRecords, revision: styleRevision)
                        {
                            guard iCloudEnabled, revision == cloudRevision,
                                styleRevision == styleSaveRevision, !Task.isCancelled
                            else { return }
                            try dependencies.styleStore.savePreferences(data, cloudBacked: true)
                        }
                    } catch {
                        cloudStatus =
                            "iCloud synced, but the local copy could not be saved. "
                            + UserFacingError.message(error)
                        rebuildLibrary()
                        return
                    }
                    guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled else {
                        return
                    }
                    seedSchedule()
                    // A library from iCloud, from a sync that started before the example
                    // profile, replaces the example.
                    if isExample, enabledSnapshots().contains(where: { !$0.books.isEmpty }) {
                        isSample = false
                    }
                    rebuildLibrary()
                    // Publish from the archive this sync uploaded, because the iPhone and Mac
                    // companion requires the worklist's sync date to match that archive's
                    // snapshot to within a millisecond. A snapshot installed since then sets
                    // `cloudPending`, so the next loop iteration uploads it and republishes, even
                    // after a failed publish.
                    if let accountID = activeHardcoverAccountID,
                        let snapshot = remote.sources.first(where: {
                            $0.source == .hardcover && $0.accountID == accountID
                        })
                    {
                        // Only a connected, enabled, unexpired credential lists work, and that
                        // credential's authenticated validate or fetch set the active account
                        // ID, so no Hardcover request is needed here. An explicit local disable
                        // clears the list. A credential-free shelf never lists work, so it cannot
                        // reactivate a worklist that another Apple TV cleared.
                        let listsWork =
                            hardcoverConnected && hardcoverEnabled && !hardcoverSessionExpired
                        if listsWork || !hardcoverEnabled {
                            let worklist = SpineWorklistV1(
                                accountID: accountID, syncedAt: snapshot.syncedAt,
                                bookIDs: listsWork ? snapshot.books.map(\.id) : [])
                            do {
                                try await dependencies.publishSpineWorklist(
                                    worklist, accountMerges)
                                guard iCloudEnabled, revision == cloudRevision, !Task.isCancelled
                                else { return }
                            } catch {
                                guard revision == cloudRevision, !Task.isCancelled else { return }
                                cloudStatus =
                                    "Library saved to iCloud, but the spine worklist could not sync. "
                                    + UserFacingError.message(error)
                                if cloudPending { continue }
                                return
                            }
                        }
                    }
                    queueSpineDesignRefresh()
                    cloudStatus =
                        "Saved to iCloud. Updated "
                        + dependencies.now().formatted(date: .omitted, time: .shortened)
                } catch {
                    guard revision == cloudRevision, !Task.isCancelled else { return }
                    cloudStatus =
                        "iCloud could not sync. Local data is retained. "
                        + UserFacingError.message(error)
                    return
                }
            }
        }
    }

    /// Reads companion designs, cover choices, series links, and series looks for the active
    /// Hardcover snapshot into their local caches, then creates missing series looks
    /// (`createMissingSeriesLooks`) when CloudKit answered for every design, link, and look.
    /// Looks sampled from covers also wait for a complete cover-choice read. One task runs per
    /// account and sync date; a newer selection cancels an older one, as does `restarting`, which
    /// a saved series pick sets because a running read may have missed its new look group.
    ///
    /// Until the Hardcover account check clears (`cloudAccountsCleared`), it reads only the disk
    /// caches, with no CloudKit request or save, and only for this Apple TV's own account: the
    /// signed-in one, or without a credential, the library the reader chose or the last clear
    /// check used (`clearedLibraryKey`). An Apple TV offline at launch thus still shows the
    /// records it read before.
    private func queueSpineDesignRefresh(restarting: Bool = false) {
        guard !PerformanceDiagnostics.isolates("background"), cloudUserChecks == 0 else { return }
        // Sample mode draws its own records; an account that a disconnect kept must not replace
        // them or save looks for the sample's books.
        guard !isSample, iCloudEnabled, hardcoverEnabled,
            let accountID = companionAccountID,
            let snapshot = activeHardcoverSnapshot(), snapshot.accountID == accountID
        else { return }
        let cachedOnly = !cloudAccountsCleared
        let ownAccountID =
            activeHardcoverAccountID ?? dependencies.defaults.string(forKey: Self.clearedLibraryKey)
        if cachedOnly, accountID != ownAccountID { return }
        if !restarting, let identity = spineDesignTaskIdentity, spineDesignTask != nil,
            identity.accountID == accountID, identity.syncedAt == snapshot.syncedAt,
            identity.cachedOnly == cachedOnly
        {
            return
        }
        spineDesignTask?.cancel()
        if spineDesigns.values.contains(where: { $0.accountID != accountID }) {
            spineDesigns = [:]
        }
        if seriesLinks.values.contains(where: { $0.accountID != accountID })
            || seriesLooks.values.contains(where: { $0.accountID != accountID })
        {
            seriesLinks = [:]
            pickedLinks = [:]
            seriesLooks = [:]
            refreshSeriesSources()
        }
        // The account can change with no record of it to clear, as when a credential-free
        // shelf shows a newer snapshot of another account. Another account's picks, including
        // unsaved picks of the default series, never apply to this account's links.
        pickedLinks = pickedLinks.filter { $0.value.accountID == accountID }
        let requestID = UUID()
        spineDesignTaskIdentity = (accountID, snapshot.syncedAt, cachedOnly, requestID)
        spineDesignTask = Task { [weak self] in
            guard let self else { return }
            let books = snapshot.books
            if cachedOnly {
                await showCachedCompanionRecords(of: books, accountID: accountID, requestID)
                return
            }
            let designs = try? await dependencies.fetchSpineDesigns(accountID, books)
            let choices = try? await dependencies.fetchCoverChoices(accountID, books)
            seriesLinkReads += 1
            let linkRead = seriesLinkReads
            let links = try? await dependencies.fetchSeriesLinks(accountID, books)
            let shownLinks =
                links.map { applyingPicks(to: $0.values, read: linkRead) } ?? seriesLinks
            let keys = Set(
                books.compactMap { SeriesDesigns.lookKey(of: $0, link: shownLinks[$0.id]) })
            let looks = try? await dependencies.fetchSeriesLooks(accountID, keys.sorted())
            guard spineDesignTaskIdentity?.requestID == requestID else { return }
            // A failed or cancelled read keeps the records already shown.
            if let designs, designs.values != spineDesigns { spineDesigns = designs.values }
            var rebuild = false
            if let choices, choices.values != coverChoices {
                coverChoices = choices.values
                rebuild = true
            }
            if let links {
                pickedLinks = pickedLinks.filter { $0.value.outlasts(read: linkRead) }
                let values = applyingPicks(to: links.values, read: linkRead)
                if values != seriesLinks {
                    seriesLinks = values
                    rebuild = true
                }
            }
            if let looks, looks.values != seriesLooks {
                seriesLooks = looks.values
                if !rebuild { refreshSeriesSources() }
            }
            if rebuild { rebuildLibrary() }
            hasReadCompanionRecords = true
            // A design or link missing from a partial read could decide a look for good, and a
            // look missing from one would be created again.
            if designs?.isComplete == true, links?.isComplete == true, looks?.isComplete == true {
                await createMissingSeriesLooks(
                    of: books, accountID: accountID,
                    samplesCovers: choices?.isComplete == true, requestID: requestID)
            }
            guard spineDesignTaskIdentity?.requestID == requestID else { return }
            spineDesignTask = nil
            spineDesignTaskIdentity = nil
        }
    }

    /// Shows `accountID`'s cached companion records for `books`
    /// (`queueSpineDesignRefresh(restarting:)`). It saves nothing and leaves Book Wall waiting
    /// for the CloudKit read that follows a clear check.
    private func showCachedCompanionRecords(
        of books: [Book], accountID: String, _ requestID: UUID
    ) async {
        let cached = await dependencies.readCachedCompanionRecords(accountID, books)
        guard spineDesignTaskIdentity?.requestID == requestID else { return }
        spineDesignTask = nil
        spineDesignTaskIdentity = nil
        if cached.designs != spineDesigns { spineDesigns = cached.designs }
        var rebuild = false
        if cached.coverChoices != coverChoices {
            coverChoices = cached.coverChoices
            rebuild = true
        }
        let links = applyingPicks(to: cached.seriesLinks, read: seriesLinkReads)
        if links != seriesLinks {
            seriesLinks = links
            rebuild = true
        }
        if cached.seriesLooks != seriesLooks {
            seriesLooks = cached.seriesLooks
            if !rebuild { refreshSeriesSources() }
        }
        if rebuild { rebuildLibrary() }
    }

    /// Saves a series look for each active look group of `books` that has none, so other devices
    /// draw the group alike. Saving never replaces a look another device saved first; that look is
    /// kept instead. Books that don't match their series don't count toward a group.
    ///
    /// A group with a usable companion design copies the design that
    /// `SeriesDesigns.lookDesign(of:designs:)` picks. When `samplesCovers` is set, because
    /// CloudKit answered for every cover choice, a group of two or more books without one takes
    /// Book Wall's cover-sampled look of its best-ranked book, whose cover must already be
    /// cached. Each save is tried on its own; a failed one leaves its group without a look until
    /// the next read.
    private func createMissingSeriesLooks(
        of books: [Book], accountID: String, samplesCovers: Bool, requestID: UUID
    ) async {
        let groups =
            SeriesDesigns.lookGroups(
                books, links: seriesLinks, matchSeriesSpines: matchSeriesSpines
            )
            .filter { seriesLooks[$0.key] == nil }
        guard !groups.isEmpty else { return }
        let shown = Dictionary(
            allBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rasterizer = BookWallRasterizer()
        var created: [SeriesLookKey: SeriesLookV1] = [:]
        for (key, members) in groups.sorted(by: { $0.key < $1.key }) {
            var look: SeriesLookV1?
            if let design = SeriesDesigns.lookDesign(of: members, designs: spineDesigns) {
                look = SeriesLookV1(key: key, design: design, createdAt: dependencies.now())
            } else if samplesCovers, members.count >= 2,
                let lead = members.min(by: {
                    SeriesDesigns.ranksBefore($0, $1, links: seriesLinks)
                })
            {
                // The displayed book carries the reader's chosen cover, which Book Wall samples.
                let book = shown[lead.id] ?? lead
                guard
                    let cover = try? await ArtworkStore.shared.detailImage(
                        for: book, maximumPixelSize: 400, allowsNetwork: false)
                else { continue }
                let style = await rasterizer.style(for: book, cover: cover, design: nil)
                look = SeriesLookV1(
                    key: key, localStyle: style, book: book, accountID: accountID,
                    createdAt: dependencies.now())
            }
            guard spineDesignTaskIdentity?.requestID == requestID else { return }
            guard let look, look.isValid(accountID: accountID, key: key) else { continue }
            guard let saved = try? await dependencies.createSeriesLook(look) else { continue }
            created[key] = saved
        }
        guard spineDesignTaskIdentity?.requestID == requestID, !created.isEmpty else { return }
        seriesLooks.merge(created) { current, _ in current }
        refreshSeriesSources()
    }

    /// Clears the companion design, cover-choice, series-link, and series-look caches once
    /// Hardcover is disabled or disconnected. The example profile keeps its in-memory records,
    /// which leaving it clears.
    private func queueSpineCachePrune() {
        guard !PerformanceDiagnostics.isolates("background") else { return }
        spineDesignTask?.cancel()
        if !isExample {
            spineDesigns = [:]
            coverChoices = [:]
            seriesLinks = [:]
            pickedLinks = [:]
            seriesLooks = [:]
            refreshSeriesSources()
        }
        hasReadCompanionRecords = true
        let requestID = UUID()
        spineDesignTaskIdentity = ("", .distantPast, false, requestID)
        spineDesignTask = Task { [weak self] in
            guard let self else { return }
            _ = try? await dependencies.fetchSpineDesigns("", [])
            _ = try? await dependencies.fetchCoverChoices("", [])
            _ = try? await dependencies.fetchSeriesLinks("", [])
            _ = try? await dependencies.fetchSeriesLooks("", [])
            guard spineDesignTaskIdentity?.requestID == requestID else { return }
            spineDesignTask = nil
            spineDesignTaskIdentity = nil
        }
    }

    /// Waits for the currently queued cloud operation without scheduling another upload.
    func waitForCloudSync() async {
        await cloudTask?.value
    }

    /// Waits for the currently queued cloud operation for at most `limit`. A running iCloud user
    /// check holds the sync back (`cloudUserChecks`), so the wait covers the check and the sync
    /// it then queues, including one that an account-change notice cancels and requeues. A sync
    /// that takes longer keeps running; only the wait ends.
    private func waitForCloudSync(atMost limit: Duration) async {
        guard cloudTask != nil || cloudUserChecks > 0 else { return }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        let sleep = dependencies.sleep
        let timer = Task {
            try? await sleep(limit)
            end.finish()
        }
        Task { [weak self] in
            while let self, self.cloudUserChecks > 0 || self.cloudTask != nil {
                await self.waitForCloudUserChecks()
                await self.cloudTask?.value
            }
            end.finish()
        }
        for await _ in ended {}
        timer.cancel()
    }

    /// Waits for the current companion record read and series-look creation.
    func waitForCompanionRecords() async {
        await spineDesignTask?.value
    }

    /// Waits for the queued series-link saves (`pickSeries(_:for:)`).
    func waitForSeriesLinkSaves() async {
        await seriesLinkSave?.value
    }

    /// Waits for queued Top Shelf renders and publications.
    func waitForTopShelf() async {
        await topShelfTask?.value
    }

    private func publishTopShelf() {
        let cached = Dictionary(
            dependencies.readTopShelf().map { ($0.id, $0.imageURL) },
            uniquingKeysWith: { first, _ in first })
        let style = shelfPreferences.progressStyle
        // Top Shelf mirrors the unfiltered shelf.
        let shelf =
            shelfFilter == nil || isSample
            ? books : activeShelfPreferences.select(allBooks, limit: bookCount)
        let items: [TopShelfBook] =
            isSample
            ? []
            : shelf.prefix(10)
                .compactMap { book in
                    guard book.isHardcoverBook,
                        let url = book.preferredCoverURL ?? cached[book.id],
                        url.scheme == "https"
                    else { return nil }
                    return TopShelfBook(
                        id: book.id, title: book.title, imageURL: url,
                        // A current read without progress shows its cover undimmed, as on
                        // My Shelf.
                        progress: book.isReading == true ? book.progress : nil,
                        isReading: book.isReading == true ? true : nil,
                        showsNativeProgress: style == .horizontal ? true : nil)
                }
        topShelfRevision &+= 1
        let revision = topShelfRevision
        let persistence = persistence
        topShelfTask = Task.detached(priority: .utility) {
            await persistence.beginTopShelf(revision: revision)
            let items =
                style == .vertical
                ? await TopShelfPoster.render(items, artwork: .shared) : items
            await persistence.publishTopShelf(items, revision: revision)
        }
    }

    private func restoreSavedStyles(_ books: [Book]) {
        // Retain paid choices; books without a saved design are rendered as covers.
        for book in books { if let record = aiRecords[book.id] { styles[book.id] = record.style } }
    }

    var hasAIKey: Bool { credentials.contains(aiConfiguration.credentialAccount) }

    @discardableResult func saveAI(key: String) -> Bool {
        do {
            _ = try aiConfiguration.validatedURL()
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                guard !trimmed.contains(where: \.isWhitespace) else { throw AIError.invalidKey }
                try dependencies.saveCredential(trimmed, aiConfiguration.credentialAccount)
            }
            dependencies.defaults.set(
                try JSONEncoder().encode(aiConfiguration), forKey: "aiConfiguration")
            reloadSavedAIAvailability()
            generationStatus = "Provider settings saved."
            queueAutomaticGeneration()
            return true
        } catch {
            generationStatus = UserFacingError.message(error)
            return false
        }
    }

    private func queueAutomaticGeneration() {
        automaticGenerationTask?.cancel()
        guard BookPresentation.spineGenerationEnabled else { return }
        guard !isSample, !automaticGenerationPaused, !ambientActive, hasStarted else { return }
        let sleep = dependencies.sleep
        automaticGenerationTask = Task { [weak self] in
            do { try await sleep(.seconds(1)) } catch { return }
            guard let self else { return }
            // Wait for the cloud restoration attempt before checking for missing designs.
            if let cloudTask { await cloudTask.value }
            guard !Task.isCancelled, !isLoading, !isGenerating, !isSample, !ambientActive else {
                return
            }
            regenerateSpines(onlyMissing: true, automatically: true)
        }
    }

    func regenerateSpines(onlyMissing: Bool = false, automatically: Bool = false) {
        guard BookPresentation.spineGenerationEnabled else {
            cancelGeneration()
            generationStatus = "Spine generation is disabled."
            return
        }
        guard !PerformanceDiagnostics.enabled else { return }
        guard !isGenerating, !isSample, !books.isEmpty, !ambientActive else { return }
        let configuration: AIConfiguration
        if automatically {
            guard !automaticGenerationPaused,
                let data = dependencies.defaults.data(forKey: "aiConfiguration"),
                let saved = try? JSONDecoder().decode(AIConfiguration.self, from: data),
                (try? saved.validatedURL()) != nil
            else { return }
            configuration = saved
        } else {
            guard saveAI(key: "") else { return }
            automaticGenerationPaused = false
            configuration = aiConfiguration
        }
        guard let key = dependencies.readCredential(configuration.credentialAccount) else {
            generationStatus = AIError.missingKey.localizedDescription
            return
        }
        let selected =
            automatically
            ? AutomaticSpineGeneration(defaults: dependencies.defaults)
                .candidates(in: books, savedIDs: Set(aiRecords.keys))
            : (onlyMissing ? books.filter { aiRecords[$0.id] == nil } : books)
        guard !selected.isEmpty else {
            if !automatically { generationStatus = "All selected spines are saved." }
            return
        }
        AutomaticSpineGeneration(defaults: dependencies.defaults).recordAttempt(selected)
        analysisTask?.cancel()
        fontTask?.cancel()
        isGenerating = true
        generationStatus = "Matching covers and fonts…"
        generationTask = Task { [weak self] in
            guard let self else { return }
            let generator = AIStyleGenerator()
            var completed = 0
            var failures: [String] = []
            defer {
                isGenerating = false
                queueAutomaticGeneration()
                writeProgress(
                    completed: completed, total: selected.count, failures: failures, running: false)
            }
            writeProgress(completed: 0, total: selected.count, failures: [], running: true)
            for book in selected {
                guard !Task.isCancelled else {
                    generationStatus = "Generation stopped. Saved spines are ready to use."
                    return
                }
                generationStatus =
                    "Matching \(completed + failures.count + 1) of \(selected.count): \(book.title)"
                do {
                    if !cloudBacked || !iCloudEnabled {
                        try dependencies.styleStore.checkGenerationCapacity()
                    }
                    guard let url = book.detailCoverURL ?? book.coverURL else {
                        throw AIError.missingCover
                    }
                    let cover = try await ArtworkStore.shared.data(for: url)
                    let record = try await generator.generate(
                        book: book, cover: cover, configuration: configuration, key: key)
                    try Task.checkCancellation()
                    var updated = aiRecords
                    updated[book.id] = record
                    if cloudBacked && iCloudEnabled && cloudAccountsCleared {
                        var archive = uploadArchive
                        archive.designs = updated
                        let saved = try await dependencies.syncCloud(archive)
                        updated = saved.designs
                    }
                    try dependencies.styleStore.save(
                        updated, cloudBacked: cloudBacked && iCloudEnabled)
                    aiRecords = updated
                    styles[book.id] = record.style
                    presentationRevision += 1
                    completed += 1
                    queueCloudSync()
                } catch {
                    if Task.isCancelled {
                        generationStatus = "Generation stopped. Saved spines are ready to use."
                        return
                    }
                    let detail = UserFacingError.message(error)
                    failures.append("\(book.title): \(detail)")
                }
                writeProgress(
                    completed: completed, total: selected.count, failures: failures, running: true)
            }
            generationStatus =
                failures.isEmpty
                ? "Updated all \(completed) spines."
                : "Updated \(completed) spines. \(failures.count) could not be updated. \(failures.first ?? "")"
        }
    }

    func cancelGeneration() {
        automaticGenerationPaused = true
        automaticGenerationTask?.cancel()
        generationTask?.cancel()
    }

    private func writeProgress(completed: Int, total: Int, failures: [String], running: Bool) {
        let report: [String: Any] = [
            "completed": completed, "total": total, "failures": failures,
            "running": running, "bookLimit": bookCount,
            "updatedAt": dependencies.now().timeIntervalSince1970,
        ]
        try? FileManager.default.createDirectory(
            at: progressURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: progressURL, options: .atomic)
    }

    private func readable(_ error: Error) -> String {
        UserFacingError.message(error)
    }
}
