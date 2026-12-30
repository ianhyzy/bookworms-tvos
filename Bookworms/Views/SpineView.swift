import SwiftUI
import UIKit

struct SpineView: View {
    let book: Book
    let style: SpineStyle
    let dimensions: SpineDimensions
    /// The lettering `SpineTextMetrics.lettering(for:style:dimensions:)` measured when the
    /// shelf's pages were prepared. The view draws it as measured.
    let lettering: SpineLettering
    let isFocused: Bool
    /// The book whose automatic edge style the cover edge paints (`SpineEdgeSource`), such as its
    /// series' source volume, or `nil` for the book itself.
    var edgeSource: SpineEdgeSource? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let width = dimensions.width
        let height = dimensions.height
        let corner = Self.cornerRadius(thickness: width)
        ZStack {
            // Shadow the book shape only; shadowing the text layers creates costly offscreen passes.
            // Solid spines fill flat so lettering contrast holds against this color; edge surfaces
            // draw their precomputed grid above it.
            RoundedRectangle(cornerRadius: corner).fill(style.background.color)
                .shadow(
                    color: .black.opacity(isFocused ? 0.42 : 0.24), radius: isFocused ? 16 : 5,
                    x: 3, y: isFocused ? 6 : 2)
            if let image = edgeImage(length: height, thickness: width) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: height, height: width)
                    .rotationEffect(.degrees(90))
                    .frame(width: width, height: height)
                    .clipShape(.rect(cornerRadius: corner))
            }
            relief.clipShape(.rect(cornerRadius: corner))
            if Self.stamps(book) {
                Self.stampedBands(on: style.background, length: height, thickness: width)
                    .padding(.horizontal, width * 0.1)
            }
            if let ruleColor = style.solidRuleColor {
                // Only a style decoded from an older cache carries a surface here, with no design
                // to hold a reader choice, so the book's default pick decides.
                let rules = SpineSurface.RuleLayout(
                    book: book, length: height, thickness: width, lettering: lettering,
                    separatorDot: SeparatorDot.isPicked(seed: book.id))
                solidRulesOverlay(rules, color: ruleColor, length: height, thickness: width)
                    .rotationEffect(.degrees(90))
                    .frame(width: width, height: height)
            }
            // Lettered lying flat, head on the left, then turned to read top to bottom.
            letteringRow
                .frame(width: lettering.length, height: width)
                .frame(width: height, height: width, alignment: .leading)
                .rotationEffect(.degrees(90))
                .frame(width: width, height: height)
                .foregroundStyle(style.foreground.color)
            if book.hasReadingFormat {
                // Upright on the standing book, in the room the lettering leaves at the tail.
                // Hierarchical, as each format symbol draws by default, and as Book Wall's
                // texture draws it (`BookWallSpineTexture`).
                Image(systemName: book.formatSymbol)
                    .symbolRenderingMode(.hierarchical)
                    .appFont(size: SpineTextMetrics.formatIconSize)
                    .foregroundStyle(style.authorColor.color)
                    .frame(width: width, height: SpineTextMetrics.formatIconSize)
                    .padding(
                        .bottom,
                        SpineTextMetrics.formatIconMargin(
                            for: book, length: height, thickness: width)
                    )
                    .frame(width: width, height: height, alignment: .bottom)
            }
        }
        .frame(width: width, height: height)
        .overlay {
            RoundedRectangle(cornerRadius: corner).fill(.white.opacity(isFocused ? 0.09 : 0))
        }
        .scaleEffect(isFocused && !reduceMotion ? 1.045 : 1, anchor: .bottom)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isFocused)
    }

    /// The title at the head end and the author at the tail end, at their measured sizes.
    /// Measured text sizes itself (`fixedSize`), so SwiftUI never rewraps or scales it.
    ///
    /// Each measured line is a text of its own. `SpineTextRenderer`'s display padding moves the
    /// lines of a center-aligned or trailing-aligned text past its frame, by the padding or
    /// twice it, so a stack aligns the lines instead.
    private var letteringRow: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                let lines = lettering.title.components(separatedBy: "\n")
                ForEach(Array(lines.enumerated()), id: \.offset) { line in
                    spineTitle(line.element)
                        .lineLimit(1)
                        .fixedSize()
                        // Shorter than the line's own height where a filled title's letters
                        // fill the box; the letters draw past it, unclipped.
                        .frame(height: lettering.titlePitch)
                        .offset(y: lettering.titleShift)
                }
            }
            .font(SpineTextMetrics.font(name: lettering.fontName, size: lettering.titleSize))
            .textRenderer(SpineTextRenderer(fontSize: lettering.titleSize))
            .frame(width: lettering.titleWidth, alignment: .leading)
            Spacer(minLength: 0)
            authorText
                .font(SpineTextMetrics.font(name: lettering.fontName, size: lettering.authorSize))
                .foregroundStyle(style.authorColor.color)
                .textRenderer(SpineTextRenderer(fontSize: lettering.authorSize))
                .frame(width: lettering.authorWidth, alignment: .trailing)
        }
        .padding(.leading, lettering.leadingInset)
        .padding(.trailing, lettering.inset)
    }

    /// The cover edge painted lying flat, head at the left, as `SpineEdgeRenderer` paints it,
    /// or `nil` without one. Shelf styles come from this device's own generator, which records
    /// no edge-style pick, so the book's automatic style paints.
    private func edgeImage(length: CGFloat, thickness: CGFloat) -> CGImage? {
        guard let surface = style.surface,
            let paint = SpineEdgePaint(
                surface: surface,
                source: edgeSource ?? SpineEdgeSource(bookID: book.id, title: book.spineTitle),
                choice: nil,
                cloth: style.background.hex, ink: style.foreground.hex,
                titleEnd: lettering.titleEnd(spineLength: length))
        else { return nil }
        let (pixelWidth, pixelHeight) = SpineEdgeRenderer.pixelSize(
            length: length, thickness: thickness, scale: displayScale)
        return SpineEdgeRenderer.image(paint, width: pixelWidth, height: pixelHeight)
    }

    /// Subtle head/tail hairline rules (omitted on stamped thick books) and center separator dot
    /// (omitted when the title-to-author gap is tight) for `"solidRuled"` spines, laid flat before
    /// rotating upright.
    private func solidRulesOverlay(
        _ rules: SpineSurface.RuleLayout, color: StyleColor, length: CGFloat, thickness: CGFloat
    ) -> some View {
        ZStack(alignment: .leading) {
            ForEach(
                Array([rules.headRuleX, rules.tailRuleX].compactMap(\.self).enumerated()),
                id: \.offset
            ) { _, x in
                Rectangle()
                    .fill(color.color.opacity(SpineSurface.RuleLayout.ruleOpacity))
                    .frame(width: SpineSurface.RuleLayout.ruleWidth, height: rules.ruleHeight)
                    .position(x: x, y: thickness / 2)
            }
            if let dotX = rules.dotCenterX {
                Circle()
                    .fill(color.color.opacity(SpineSurface.RuleLayout.dotOpacity))
                    .frame(width: rules.dotDiameter, height: rules.dotDiameter)
                    .position(x: dotX, y: thickness / 2)
            }
        }
        .frame(width: length, height: thickness)
    }

    /// The author's lines, centered on each other, or a surname that doesn't fit, truncated.
    @ViewBuilder private var authorText: some View {
        if lettering.authorFits {
            VStack(spacing: 0) {
                let lines = lettering.author.components(separatedBy: "\n")
                ForEach(Array(lines.enumerated()), id: \.offset) { line in
                    Text(verbatim: line.element).lineLimit(1).fixedSize()
                }
            }
        } else {
            Text(verbatim: lettering.author).lineLimit(1).truncationMode(.tail)
        }
    }

    /// The corner radius of a spine `thickness` points across: nearly square, as a flat cloth
    /// spine's corners are.
    nonisolated static func cornerRadius(thickness: CGFloat) -> CGFloat {
        min(1, thickness * 0.025)
    }

    /// Shading across the thickness: the long edges darken where the cloth turns onto the
    /// boards, with no highlight between them, so the face reads as a flat spine. The front
    /// board's edge, on the lettering's top side, takes the full shade.
    private var relief: some View {
        let shade = Self.relief(on: style.background)
        return LinearGradient(
            stops: [
                .init(color: .black.opacity(shade), location: 0),
                .init(color: .clear, location: 0.05),
                .init(color: .clear, location: 0.95),
                .init(color: .black.opacity(shade * 0.65), location: 1),
            ], startPoint: .trailing, endPoint: .leading)
    }

    /// The relief's black opacity at the front board's edge on `cloth`. Darker cloth takes
    /// more.
    nonisolated static func relief(on cloth: StyleColor) -> Double {
        0.025 + 0.12 * (1 - cloth.luminance)
    }

    /// The thinnest book, in millimeters from back to front cover, whose spine has
    /// blind-stamped bands: about 700 pages. A thinner spine draws them too small to read.
    nonisolated static let stampedThickness = 48

    /// Whether `book`'s spine has blind-stamped bands. It depends on the book alone, so the
    /// shelf, Book Wall, and the iPhone companion agree whatever size each draws the spine.
    nonisolated static func stamps(_ book: Book) -> Bool {
        thickness(of: book) >= stampedThickness
    }

    /// The book's thickness in millimeters, as the iPhone companion's `BookShape` sizes it: a
    /// real hardcover's 6.5 mm plus 0.0575 mm a page, rounded to 4 mm. Page counts count from
    /// 100 to 1,400, and a book without one counts as 320 pages. The arithmetic follows the
    /// companion's single-precision decimeters, so both apps round a borderline book alike.
    nonisolated static func thickness(of book: Book) -> Int {
        let pages = Float(min(1_400, max(100, book.pages ?? 320)))
        let decimeters = 0.065 + pages * 0.000_575
        return Int((decimeters / 0.04).rounded()) * 4
    }

    /// The blind-stamped bands on a spine `length` long and `thickness` across: each line's
    /// width, the slot each pair of lines is centered in, and the slot's inset from each end.
    nonisolated static func bands(length: CGFloat, thickness: CGFloat)
        -> (line: CGFloat, slot: CGFloat, inset: CGFloat)
    {
        (max(1.2, thickness * 0.03), max(2, thickness * 0.07), max(3, length * 0.0175))
    }

    /// The opacities of a band's black shadow and white highlight on `cloth`. A highlight
    /// barely shows on light cloth, so the shadow deepens with the cloth's lightness to keep
    /// the band readable there.
    nonisolated static func bandShades(on cloth: StyleColor) -> (shadow: Double, light: Double) {
        (0.22 + 0.22 * cloth.luminance, 0.15 * (1 - cloth.luminance))
    }

    /// Bands pressed into `cloth` near the head and tail of an upright spine, with no ink:
    /// each band is shadowed on its head side, away from the light, and caught by the light on
    /// its tail side.
    static func stampedBands(on cloth: StyleColor, length: CGFloat, thickness: CGFloat)
        -> some View
    {
        let size = bands(length: length, thickness: thickness)
        let shades = bandShades(on: cloth)
        let band = VStack(spacing: 0) {
            Color.black.opacity(shades.shadow).frame(height: size.line)
            Color.white.opacity(shades.light).frame(height: size.line)
        }
        .frame(height: size.slot)
        return VStack(spacing: 0) {
            band
            Spacer(minLength: 0)
            band
        }
        .padding(.vertical, size.inset)
    }

    /// The title, with House of Leaves' "house" in blue on this cloth. The spine's own text
    /// renderer draws it, so the blue has no glow; the blue passes without one.
    private func spineTitle(_ title: String) -> Text {
        guard HouseOfLeaves.isNovel(book) else { return Text(verbatim: title) }
        let lettering = HouseOfLeaves.lettering(on: style.background, ink: style.foreground)
        return HouseOfLeaves.text(title, blue: lettering.blue.color)
    }

    // The author forms below are the iPhone and Mac app's (`SpineView` in
    // `ios/Bookworms/Views/SpineView.swift`). Keep the two copies the same.

    /// Shortens a long contributor list to its first name, since a spine has little room.
    nonisolated static func shortAuthor(_ author: String) -> String {
        let names = author.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard names.count > 2 || (names.count == 2 && author.count > 32), let first = names.first
        else { return author }
        return first + " et al."
    }

    /// Words that belong to the surname that follows them, such as "Le" in "Ursula K. Le Guin".
    private nonisolated static let surnameParticles: Set<String> = [
        "al", "bin", "da", "de", "del", "della", "der", "di", "du", "el", "la", "le", "st.",
        "ten", "ter", "van", "von",
    ]
    /// Words that follow a surname, such as "Jr." in "Walter M. Miller Jr.".
    private nonisolated static let nameSuffixes: Set<String> = [
        "jr.", "jr", "sr.", "sr", "ii", "iii", "iv",
    ]

    /// `author` with each name shortened to its surname, such as "Le Guin" for "Ursula K. Le
    /// Guin" or "Gaiman, Pratchett" for "Neil Gaiman, Terry Pratchett", keeping the "et al."
    /// that `shortAuthor(_:)` adds. Returns `nil` when no name has a shorter form.
    nonisolated static func surname(_ author: String) -> String? {
        let (names, others) = names(of: author)
        let surnames = names.map(lastName)
        guard surnames != names else { return nil }
        return surnames.joined(separator: ", ") + others
    }

    /// `author` on two lines: a pair of names one over the other, or one name broken before
    /// its surname, such as "David Foster" over "Wallace". Returns `nil` for anything else.
    nonisolated static func twoLines(_ author: String) -> String? {
        let (names, others) = names(of: author)
        if names.count == 2 { return names[0] + ",\n" + names[1] + others }
        guard let name = names.first, names.count == 1 else { return nil }
        let surname = lastName(name)
        guard name.hasSuffix(surname) else { return nil }
        let given = name.dropLast(surname.count).trimmingCharacters(in: .whitespaces)
        return given.isEmpty ? nil : given + "\n" + surname + others
    }

    /// The names in `author`, and " et al." when `shortAuthor(_:)` ended it with that.
    private nonisolated static func names(of author: String) -> (names: [String], others: String) {
        let others = " et al."
        let hasOthers = author.hasSuffix(others)
        let names = author.dropLast(hasOthers ? others.count : 0).split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        return (names, hasOthers ? others : "")
    }

    /// One name's surname, with the particles before it and any suffix after it, or the whole
    /// name when it is a single word.
    private nonisolated static func lastName(_ name: String) -> String {
        var words = name.split(separator: " ").map(String.init)
        guard words.count > 1 else { return name }
        var surname = [words.removeLast()]
        if nameSuffixes.contains(surname[0].lowercased()), words.count > 1 {
            surname.insert(words.removeLast(), at: 0)
        }
        while words.count > 1, let word = words.last, surnameParticles.contains(word.lowercased()) {
            surname.insert(words.removeLast(), at: 0)
        }
        return surname.joined(separator: " ")
    }
}
