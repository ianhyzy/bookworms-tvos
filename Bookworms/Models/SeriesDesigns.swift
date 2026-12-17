import CoreText
import Foundation

/// The books that share one series look: the same style series and Discworld group
/// (`SeriesDesigns.subseries`), and the same first author.
struct SeriesLookKey: Hashable, Comparable, Sendable {
    let seriesID: Int
    /// The Discworld group, or "", then "|" and the first author's `SeriesDesigns.authorKeys(of:)`
    /// key, such as "City Watch|terrypratchett".
    let group: String

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.seriesID, lhs.group) < (rhs.seriesID, rhs.group)
    }
}

/// Decides which books in a series draw with one spine look, so opted-in series books look alike
/// on the shelf: the same font and colors, with only the title, author, and thickness changing.
/// The rules match the iPhone companion's `SeriesDesigns`, and so do the names of `matchesSeries`,
/// `styleSeries`, `lookKey`, `authorKeys`, and `lookGroups`, though this app's helpers take its
/// own types.
///
/// By default, each book draws its own spine design. A book joins its series' look group
/// (`SeriesLookKey`) only when `matchesSeries(link:default:)` is `true` — either because the
/// reader opted the book in on iPhone or Mac (`SeriesLinkV1.matchSeries == true`), or because this
/// Apple TV's **Match series spines** setting is on and the book has not opted out. A look group
/// draws its synced series look (`SeriesLookV1`) when one exists; without one, each matching book
/// draws the design of the group's best-ranked matching book that can lend it
/// (`sources(books:designs:links:matchSeriesSpines:)`). Each book keeps its own saved style either
/// way.
///
/// Books that draw one design share its font. They letter it in its face only when the face has
/// a glyph for every one of them (`canLetter(_:font:uppercase:)`); otherwise all of them letter
/// it in its system typeface (`SpineDesignV1.inSystemTypeface`), which letters any book. No book
/// leaves its series' design, or takes another book's, because the shared face lacks a glyph.
/// The look key names the look's record (`SeriesLookV1`), so keep `matchesSeries`, `styleSeries`,
/// `lookKey`, and `subseries` in step with the iPhone companion: keys that differ between the apps
/// give one group two looks, and a changed rule leaves earlier looks unused. Keep the series label
/// (`shownSeries(of:link:)` and `label(of:)`) in step too, so both apps name the same series.
enum SeriesDesigns {
    /// Whether a book with `link` matches its series' spine when this Apple TV's
    /// **Match series spines** setting is `matchSeriesSpines`: the link's explicit per-book choice
    /// (`SeriesLinkV1.seriesStyleChoice`), else `matchSeriesSpines`.
    static func matchesSeries(link: SeriesLinkV1?, default matchSeriesSpines: Bool = false) -> Bool
    {
        link?.seriesStyleChoice ?? matchSeriesSpines
    }
    /// The series whose look `book` draws: its link, else its shortest series.
    ///
    /// A link that stands alone gives `nil`, and a link to a series gives that series with the
    /// book's position from the matching membership. Otherwise the book's shortest membership
    /// wins: a compilation, such as an omnibus, last; then the fewest books, with an unknown or
    /// one-book size last; then a featured series; then the lower series ID. A book saved before
    /// memberships were fetched uses its featured `seriesID`.
    static func styleSeries(of book: Book, link: SeriesLinkV1?) -> (id: Int, position: Double?)? {
        if let link {
            if link.standsAlone { return nil }
            if let id = link.linkedSeriesID {
                return (id, book.seriesMemberships?.first { $0.seriesID == id }?.position)
            }
        }
        guard let memberships = book.seriesMemberships else {
            return book.seriesID.map { ($0, book.seriesPosition) }
        }
        func order(_ series: SeriesMembership) -> (Int, Int, Int, Int) {
            let size = series.size.flatMap { $0 >= 2 ? $0 : nil } ?? .max
            return (series.compilation ? 1 : 0, size, series.featured ? 0 : 1, series.seriesID)
        }
        return memberships.min { order($0) < order($1) }.map { ($0.seriesID, $0.position) }
    }

    /// The look group `book` belongs to, or `nil` when it draws its own design: a book with no
    /// style series, or a book of a series with groups (`subseries`) that no group names.
    static func lookKey(of book: Book, link: SeriesLinkV1?) -> SeriesLookKey? {
        guard let series = styleSeries(of: book, link: link)?.id else { return nil }
        var subseries = ""
        if let groups = Self.subseries[series] {
            guard let group = groups[titleKey(book.title)] else { return nil }
            subseries = group
        }
        return SeriesLookKey(
            seriesID: series, group: subseries + "|" + (authorKeys(of: book).first ?? ""))
    }

    /// Groups `books` by look key (`lookKey(of:link:)`, with `links`), leaving out books without
    /// one and books that do not match their series' spine (`matchesSeries(link:default:)`), as
    /// the iPhone companion's `lookGroups(_:matchSeriesSpines:)` does.
    static func lookGroups(
        _ books: [Book], links: [Int: SeriesLinkV1] = [:], matchSeriesSpines: Bool = false
    ) -> [SeriesLookKey: [Book]] {
        var groups: [SeriesLookKey: [Book]] = [:]
        for book in books
        where matchesSeries(link: links[book.id], default: matchSeriesSpines) {
            if let key = lookKey(of: book, link: links[book.id]) {
                groups[key, default: []].append(book)
            }
        }
        return groups
    }

    /// Groups within long series that Hardcover does not record, keyed by Hardcover series ID
    /// and then by `titleKey(_:)`: each group shares a design instead of the whole series.
    /// Books of a listed series that no group names keep their own designs.
    ///
    /// Discworld (series 1018) follows the owner's choice of the common reading-order groups.
    /// The grouping is loose; adjust it here, and in the iPhone companion's copy of this table.
    static let subseries: [Int: [String: String]] = [
        1018: groups([
            "Rincewind": [
                "The Colour of Magic", "The Color of Magic", "The Light Fantastic", "Sourcery",
                "Eric", "Faust Eric", "Interesting Times", "The Last Continent", "The Last Hero",
                "Unseen Academicals",
            ],
            "Industrial Revolution": [
                "Moving Pictures", "The Truth", "Monstrous Regiment", "Going Postal",
                "Making Money", "Raising Steam",
            ],
            "City Watch": [
                "Guards! Guards!", "Men at Arms", "Feet of Clay", "Jingo", "The Fifth Elephant",
                "Night Watch", "Thud!", "Snuff", "Where's My Cow?", "The World of Poo",
            ],
            "Death": ["Mort", "Reaper Man", "Soul Music", "Hogfather", "Thief of Time"],
            "Ancient Civilizations": ["Pyramids", "Small Gods"],
            "Witches": [
                "Equal Rites", "Wyrd Sisters", "Witches Abroad", "Lords and Ladies", "Maskerade",
                "Carpe Jugulum", "Nanny Ogg's Cookbook",
            ],
            "Tiffany Aching": [
                "The Wee Free Men", "A Hat Full of Sky", "Wintersmith", "I Shall Wear Midnight",
                "The Shepherd's Crown",
            ],
            "Science of Discworld": [
                "The Science of Discworld", "The Science of Discworld II",
                "The Science of Discworld III", "The Science of Discworld IV",
            ],
        ])
    ]

    private static func groups(_ titles: [String: [String]]) -> [String: String] {
        var keyed: [String: String] = [:]
        for (group, members) in titles {
            for title in members { keyed[titleKey(title)] = group }
        }
        return keyed
    }

    /// A title compared without case, diacritics, punctuation, or a subtitle after a colon, so
    /// "Thud!" matches "THUD" and "The Science of Discworld II: The Globe" matches its group.
    static func titleKey(_ title: String) -> String {
        let main = title.split(separator: ":", maxSplits: 1).first.map(String.init) ?? title
        return main.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber || $0 == " " }
            .split(separator: " ").joined(separator: " ")
    }

    /// The book's authors in order, compared without case, diacritics, spaces, or punctuation.
    /// Libraries join several authors with ", ".
    static func authorKeys(of book: Book) -> [String] {
        book.author.components(separatedBy: ", ")
            .map {
                String(
                    $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                        .filter { $0.isLetter || $0.isNumber })
            }
            .filter { !$0.isEmpty }
    }

    /// Returns whether `lhs` ranks before `rhs` in a look group: the lower position in its style
    /// series (`styleSeries(of:link:)`), then the earlier finish date, then the lower book ID. A
    /// missing position ranks last, as does a finish that is missing or doesn't parse, so reading
    /// the first book or a prequel later moves the group to its design.
    static func ranksBefore(_ lhs: Book, _ rhs: Book, links: [Int: SeriesLinkV1] = [:]) -> Bool {
        rank(lhs, link: links[lhs.id]) < rank(rhs, link: links[rhs.id])
    }

    private static func rank(_ book: Book, link: SeriesLinkV1?) -> (Double, Date, Int) {
        (
            styleSeries(of: book, link: link)?.position ?? .infinity,
            finishedDate(of: book) ?? .distantFuture, book.id
        )
    }

    /// The finish date, parsed from the first 10 characters of `finished` (`yyyy-MM-dd`) at noon
    /// UTC, as the iPhone companion's `CloudBook.finishedDate` does. `nil` when the finish is
    /// missing or doesn't parse, so such a book ranks as unfinished.
    private static func finishedDate(of book: Book) -> Date? {
        guard let finished = book.finished, finished.count >= 10 else { return nil }
        return try? Date(String(finished.prefix(10)) + "T12:00:00Z", strategy: .iso8601)
    }

    /// Returns whether a new series look may copy `design`: never one whose family or PostScript
    /// name is blocked, such as Impact or a slanted script, as the iPhone companion's
    /// `isUsableSource(_:)` rules.
    static func isUsableSource(_ design: SpineDesignV1) -> Bool {
        (design.fontFamily.map(SpineFontPolicy.allows) ?? true)
            && (design.fontPostScriptName.map(SpineFontPolicy.allows) ?? true)
    }

    /// The saved design a new look for a group copies, as stored: the earliest `generatedAt`
    /// among the `members`' usable original designs, else among their usable `series-reuse`
    /// copies, with the lower book ID breaking a tie. `nil` when no member has a usable design.
    ///
    /// A usable design passes `isUsableSource(_:)` and was made for the member as it is now
    /// (`isCurrent(_:for:)`).
    static func lookDesign(of members: [Book], designs: [Int: SpineDesignV1]) -> SpineDesignV1? {
        let usable = members.compactMap { book -> SpineDesignV1? in
            guard let design = designs[book.id], isUsableSource(design),
                isCurrent(design, for: book)
            else { return nil }
            return design
        }
        let originals = usable.filter { !$0.isSeriesReuse }
        return (originals.isEmpty ? usable : originals)
            .min { ($0.generatedAt, $0.bookID) < ($1.generatedAt, $1.bookID) }
    }

    /// Returns whether `design` was made for `book` as it is now: its `workItemHash` matches the
    /// book's current one. A stale design still draws its own book, but it neither lends to other
    /// books by rank nor starts a look.
    static func isCurrent(_ design: SpineDesignV1, for book: Book) -> Bool {
        design.workItemHash
            == SpineCloudIdentity.workItemHash(accountID: design.accountID, book: book)
    }

    /// Maps each book that draws another book's spine design to that book, its source; a
    /// source maps to itself, and a book that draws its own design and lends it to no one is
    /// absent. This is the rule for look groups without a saved look.
    ///
    /// Each look group (`lookGroups(_:links:matchSeriesSpines:)`) is decided in `ranksBefore`
    /// order, so a book that doesn't match its series neither lends nor borrows. A book lends when
    /// it has a
    /// companion design in `designs` made for it as it is now (`isCurrent(_:for:)`), in any face,
    /// since Book Wall draws a blocked one in its upright stand-in, as the iPhone does. Every
    /// book ranked after a group's best-ranked lender draws that lender's design; earlier books
    /// draw their own. A book without a design, or with a stale one, lends to no one. The result
    /// doesn't depend on the order of `books`.
    static func sources(
        books: [Book], designs: [Int: SpineDesignV1], links: [Int: SeriesLinkV1] = [:],
        matchSeriesSpines: Bool = false
    ) -> [Int: Int] {
        var sources: [Int: Int] = [:]
        for books in lookGroups(books, links: links, matchSeriesSpines: matchSeriesSpines).values {
            var source: Book?
            for book in books.sorted(by: { ranksBefore($0, $1, links: links) }) {
                if let source {
                    sources[book.id] = source.id
                    sources[source.id] = source.id
                } else if let design = designs[book.id], isCurrent(design, for: book) {
                    source = book
                }
            }
        }
        return sources
    }

    /// The text glyph checks cover for `book`: its full title, subtitle included, and its full
    /// author, uppercased when the design draws in capitals. Shelf and Book Wall spines letter
    /// only `SpineTextMetrics.text(of:uppercase:)`, the shorter `Book.spineTitle` and
    /// shortened author, so the check is stricter than the lettering.
    static func lettering(of book: Book, uppercase: Bool = false) -> String {
        let text = book.title + " " + book.author
        return uppercase ? text.uppercased() : text
    }

    /// Whether `font` has a glyph for every letter `book`'s spine draws, in capitals when
    /// `uppercase` is set. The check uses the precomposed form, as the iPhone companion's
    /// `DownloadedFont.covers(_:)` does, and lettering that is all whitespace passes.
    static func canLetter(_ book: Book, font: CTFont, uppercase: Bool = false) -> Bool {
        let text = lettering(of: book, uppercase: uppercase).precomposedStringWithCanonicalMapping
        let characters = Array(String(text.filter { !$0.isWhitespace }).utf16)
        guard !characters.isEmpty else { return true }
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        return CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)
    }
}

extension SpineDesignV1 {
    /// The design without its face, so it letters in its system typeface (`typeface`) at its
    /// weight. Books that share a design whose face lacks a glyph one of them needs draw this
    /// (`SeriesDesigns`).
    var inSystemTypeface: SpineDesignV1 {
        var design = self
        design.fontFamily = nil
        design.fontPostScriptName = nil
        design.instanceWeight = nil
        return design
    }

    /// Whether the design copies another book's (`provenance` "series-reuse:<bookID>").
    var isSeriesReuse: Bool {
        provenance?.split(separator: " ").contains { $0.hasPrefix("series-reuse:") } == true
    }

    /// Whether the reader chose the design's colors (a `provenance` token that starts with
    /// "generated-colors:", which records the generator's colors).
    var hasReaderColors: Bool {
        provenance?.split(separator: " ").contains { $0.hasPrefix("generated-colors:") } == true
    }

    /// Whether the reader chose the design's font on the iPhone or Mac (a "reader-font"
    /// `provenance` token).
    var hasReaderFont: Bool {
        provenance?.split(separator: " ").contains("reader-font") == true
    }

    /// Whether the reader chose the design's colors or font, which the iPhone's generation runs
    /// keep.
    var hasReaderEdits: Bool { hasReaderColors || hasReaderFont }

    /// The reader's `toggle` choice from the iPhone or Mac: `true` for on, `false` for off, or
    /// `nil` when the reader hasn't chosen, so this app's default decides.
    func choice(_ toggle: SpineToggle) -> Bool? {
        let tokens = provenance?.split(separator: " ") ?? []
        if tokens.contains(where: { $0 == toggle.tokens.on }) { return true }
        if tokens.contains(where: { $0 == toggle.tokens.off }) { return false }
        return nil
    }

    /// The reader's pick of how the cover edge paints on the iPhone or Mac, or `nil` for the
    /// book's automatic style (`SpineEdgeStyle.choice(in:)`).
    var edgeStyleChoice: SpineEdgeStyle? { SpineEdgeStyle.choice(in: provenance) }

    /// This design with the separator dot's default pick for `seed` recorded as its choice,
    /// unless the reader chose: a series look's copy for one book, drawn but never saved, which
    /// takes the look's source book as `seed` so every book in the series agrees, as on the
    /// iPhone (`SpineDesignV1.pickingSeparatorDot(seed:)` in the iOS app).
    func pickingSeparatorDot(seed: Int) -> SpineDesignV1 {
        guard choice(.separatorDot) == nil else { return self }
        var design = self
        let token = SpineToggle.separatorDot.tokens
        design.provenance = [
            provenance, SeparatorDot.isPicked(seed: seed) ? token.on : token.off,
        ]
        .compactMap(\.self).joined(separator: " ")
        return design
    }

    /// This design as Book Wall draws it: a cover-edge `surface` (`extendedEdge` or
    /// `bandedEdge`) that the reader's choice, or without one `coverEdges` or a patchy edge,
    /// turns off becomes plain ruled cloth in `backgroundHex` that keeps the edge's top-board
    /// tint, as the iPhone and Mac draw it (`SpineDesignV1.drawnSurface(coverEdges:)` in the iOS app).
    /// `backgroundHex` already reads against the lettering, because the builder checks it for
    /// readers that ignore `surface`.
    func drawn(coverEdges: Bool) -> SpineDesignV1 {
        guard let edge = surface, ["extendedEdge", "bandedEdge"].contains(edge.style),
            !(choice(.coverEdge) ?? (coverEdges && edge.patchy != true))
        else { return self }
        var design = self
        design.surface = SpineSurface(style: "solidRuled", headBoard: edge.headBoard)
        return design
    }

    /// The `provenance` token that names the model that made the design, such as
    /// "model:apple/on-device", as the iPhone and Mac read it (`SpineDesignV1.modelToken` in the
    /// iOS app), so a look copied from the design records the same tier on every device.
    ///
    /// Without a `model:` token, the generator decides: `nil`, for Private Cloud Compute, from
    /// any `ios-pcc-` version, whose Private Cloud Compute designs record none;
    /// "model:apple/on-device" from any version of the retired Mac companion's generator
    /// (`mac-foundation-models-`); and "model:local" from any other generator, such as Book
    /// Wall's `tvos-local-v1` looks. The Mac companion used no other model, so its "model:local"
    /// token also reads as "model:apple/on-device".
    var modelToken: String? {
        let isCompanion = generatorVersion.hasPrefix("mac-foundation-models-")
        if let token = provenance?.split(separator: " ").first(where: { $0.hasPrefix("model:") }) {
            return isCompanion && token == "model:local" ? "model:apple/on-device" : String(token)
        }
        if generatorVersion.hasPrefix("ios-pcc-") { return nil }
        return isCompanion ? "model:apple/on-device" : "model:local"
    }
}

extension SeriesDesigns {
    /// The series that `book`'s series label names: its style series (`styleSeries(of:link:)`),
    /// the series its link names, else its shortest series, as the book's membership in it. A
    /// book without memberships, from an older archive or cache, names its featured series.
    /// `nil` when the book has no named series or its link takes it out of every series
    /// (`SeriesLinkV1.standsAlone`).
    static func shownSeries(of book: Book, link: SeriesLinkV1?) -> SeriesMembership? {
        guard let id = styleSeries(of: book, link: link)?.id else { return nil }
        if let membership = book.seriesMemberships?.first(where: { $0.seriesID == id }) {
            return membership
        }
        guard id == book.seriesID, let name = book.seriesName, !name.isEmpty else { return nil }
        return SeriesMembership(
            seriesID: id, name: name, position: book.seriesPosition, featured: true,
            compilation: false)
    }

    /// A book's place in `series`, such as "5 of 6", or "Book 5" when the series' size is
    /// unknown or doesn't include the position. `nil` without a position.
    static func place(in series: SeriesMembership) -> String? {
        guard let position = series.position else { return nil }
        let number = position.formatted(.number.precision(.fractionLength(0...1)))
        guard let size = series.size, position >= 1, position <= Double(size) else {
            return "Book \(number)"
        }
        return "\(number) of \(size)"
    }

    /// A series label, such as "Discworld - Industrial Revolution 5 of 6": the series' name, then
    /// the book's place in it (`place(in:)`) when known.
    static func label(of series: SeriesMembership) -> String {
        [series.name, place(in: series)].compactMap(\.self).joined(separator: " ")
    }
}

/// One book of a series as the details' series pop-up lists it, with the library's copy when the
/// reader has the book. The iPhone and Mac list a series the same way (`SeriesEntry` in the iOS
/// app).
struct SeriesEntry: Identifiable, Hashable, Sendable {
    /// The Hardcover book ID.
    let id: Int
    let title: String
    let position: Double
    let releaseYear: Int?
    /// Hardcover's cover of the listed book. The reader's copy draws its own cover.
    let coverURL: URL?
    /// The reader's copy, or `nil` when the book isn't in the library.
    let book: Book?

    /// The books of every series in reading order, by series ID: each series in `infos`, and each
    /// series a library book belongs to. A series with nothing to list has no entry.
    ///
    /// `infos`, Hardcover's lists from the last sync, give one main book per whole-number
    /// position. Hardcover lists one edition at each position, so the library book with the
    /// entry's ID, else a library book at that position, stands in for the entry, and library
    /// books at other positions, such as a novella at 2.5, join in order. Without a list, the
    /// library's own books in the series show.
    static func listings(infos: [Int: SeriesInfo], library: [Book]) -> [Int: [SeriesEntry]] {
        var owned: [Int: [Double: Book]] = [:]
        for book in library {
            // Memberships decide; a book from an older snapshot has only its featured series.
            let places =
                book.seriesMemberships.map { all in all.map { ($0.seriesID, $0.position) } }
                ?? [(book.seriesID, book.seriesPosition)]
                .compactMap { id, position in
                    id.map { ($0, position) }
                }
            var seen = Set<Int>()
            for (id, position) in places where seen.insert(id).inserted {
                if let position, owned[id]?[position] == nil {
                    owned[id, default: [:]][position] = book
                }
            }
        }
        let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var listings: [Int: [SeriesEntry]] = [:]
        for id in Set(infos.keys).union(owned.keys) {
            let owned = owned[id] ?? [:]
            var entries = (infos[id]?.books ?? [])
                .map {
                    SeriesEntry(
                        id: $0.id, title: $0.title, position: $0.position,
                        releaseYear: $0.releaseYear, coverURL: $0.coverURL,
                        book: byID[$0.id] ?? owned[$0.position])
                }
            let listed = Set(entries.map(\.position))
            let listedBooks = Set(entries.compactMap(\.book?.id))
            for (position, book) in owned
            where !listed.contains(position) && !listedBooks.contains(book.id) {
                entries.append(
                    SeriesEntry(
                        id: book.id, title: book.title, position: position,
                        releaseYear: book.publicationYear, coverURL: book.coverURL, book: book))
            }
            if !entries.isEmpty {
                listings[id] = entries.sorted { ($0.position, $0.id) < ($1.position, $1.id) }
            }
        }
        return listings
    }
}

/// A drawing detail the reader turns on or off for one book's spine on the iPhone or Mac,
/// recorded in the design's `provenance` as one of two tokens, as the iOS app's `SpineToggle`
/// records it.
enum SpineToggle: CaseIterable, Sendable {
    /// `reader-edge` draws a cover-edge `surface`, and `reader-solid` draws the design's own
    /// cloth instead (`SpineDesignV1.drawn(coverEdges:)`).
    case coverEdge
    /// `reader-dot` draws the separator dot, and `reader-no-dot` leaves it out (`SeparatorDot`).
    case separatorDot

    /// The tokens that turn the detail on and off.
    var tokens: (on: String, off: String) {
        switch self {
        case .coverEdge: ("reader-edge", "reader-solid")
        case .separatorDot: ("reader-dot", "reader-no-dot")
        }
    }
}

/// The dot between a solid spine's title and author: an occasional detail on about one in five
/// longer books, which the reader turns on or off per book on the iPhone or Mac. These rules
/// match the iOS app's `SeparatorDot`, so each book draws the same on every device.
enum SeparatorDot {
    /// The fewest pages for which a plain ruled (`solidRuled`) spine offers the dot, which
    /// `SpineSurface.RuleLayout` checks.
    static let minimumPages = 400

    /// Whether the dot draws by default for the design that `seed` names: the series source's
    /// book ID, so a series agrees, or the book's own. About one ID in five, picked by a
    /// SplitMix64 hash so that neighboring IDs don't fall into a pattern.
    static func isPicked(seed: Int) -> Bool {
        var z = UInt64(bitPattern: Int64(seed)) &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (z ^ (z >> 31)) % 5 == 0
    }

    /// Whether `design` turns the dot on: the reader's choice, else the default pick for the
    /// design's book, which is the series source's for a design a series shares. A series
    /// look's copies carry the look's pick (`SpineDesignV1.pickingSeparatorDot(seed:)`).
    static func isOn(in design: SpineDesignV1) -> Bool {
        design.choice(.separatorDot) ?? isPicked(seed: design.bookID)
    }
}
