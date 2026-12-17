import SwiftUI

/// App-wide and library settings, shown as a sidebar destination.
///
/// Per-view choices such as the comparison reader and ordering live on their views. Ambient
/// timing lives on the Ambient page.
struct SettingsView: View {
    @AppStorage("fontStyle") private var fontStyle = AppFontStyle.serif
    @AppStorage("dateFormat") private var dateFormat = AppDateFormat.monthName
    @Bindable var library: LibraryModel
    let social: SocialLibraryModel
    @Bindable var coordinator: BookwormsCoordinator
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("appearance") private var appearance = AppAppearance.system
    @AppStorage("woodBackground") private var woodBackground = true
    /// Whether spines draw their cover edges; the **Solid cover spines** toggle shows its inverse.
    @AppStorage("coverEdges") private var coverEdges = true
    @AppStorage("spoilerPolicy") private var spoilerPolicy = SpoilerPolicy.alwaysHide
    @State private var apiKey = ""
    @State private var sourceEditor: LibrarySource?
    @State private var cwaDraft = CWAConfiguration()
    @State private var cwaPassword = ""
    enum Section: String, CaseIterable, Identifiable {
        case views = "Views"
        case shelf = "Shelf"
        case spines = "Spines"
        case ai = "AI spines"
        case sources = "Sources"
        case general = "General"
        var id: Self { self }
        static var visibleSections: [Self] {
            allCases.filter { $0 != .ai || BookPresentation.showsGeneratedSpines }
        }
    }
    @Binding var section: Section
    @FocusState private var focusedSection: Section?
    /// Leaves Settings for My Shelf, for example after choosing the sample shelf.
    let onShowShelf: () -> Void
    /// Syncs the library, then social data, bypassing both daily freshness checks.
    let onSyncNow: () async -> Void

    /// The section Settings shows first. Debug builds accept `--settings-tab=NAME`.
    static func initialSection() -> Section {
        #if DEBUG
            if let argument = ProcessInfo.processInfo.arguments.first(where: {
                $0.hasPrefix("--settings-tab=")
            }),
                let requested = Section(
                    rawValue: String(argument.dropFirst("--settings-tab=".count))),
                Section.visibleSections.contains(requested)
            {
                return requested
            }
        #endif
        return .views
    }

    var body: some View {
        ZStack {
            (colorScheme == .dark
                ? Color(red: 0.09, green: 0.12, blue: 0.14)
                : Color(red: 0.95, green: 0.94, blue: 0.91))
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 28) {
                sectionBar
                ScrollView {
                    Group {
                        switch section {
                        case .views: viewsSettings
                        case .shelf: shelfSettings
                        case .spines: spinesSettings
                        case .ai: aiSettings
                        case .sources: sourcesSettings
                        case .general: generalSettings
                        }
                    }
                    .padding(.vertical, 20).padding(.horizontal, 10)
                    // A full-width section catches Down from any section tab, even one with no
                    // control directly below it.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
            }
            // Level with the sidebar's collapsed title.
            .padding(.top, 54)
            .padding(.horizontal, 80)
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
        .sheet(item: $sourceEditor) { source in
            VStack(alignment: .leading, spacing: 25) {
                // Back closes the Hardcover card; the CWA form is long enough to need a button.
                if source == .cwa {
                    Button("Back to Sources") { sourceEditor = nil }
                        .font(.system(size: 26))
                        .performanceGlassButton()
                }
                // The scroll view clips, so inset its content far enough for focused buttons'
                // lift and shadow, then pull it back out to keep the content aligned with Back.
                ScrollView {
                    Group {
                        if source == .hardcover {
                            HardcoverConnectionView(library: library) { sourceEditor = nil }
                                .environment(\.appFontStyle, .sansSerif)
                        } else {
                            cwaSettings
                        }
                    }
                    .padding(Self.focusMargin)
                }
                .padding(.horizontal, -Self.focusMargin)
                .padding(.top, -Self.focusMargin / 2)
            }
            .padding(65)
            .font(.system(size: 26))
            .fontDesign(.default)
            .onExitCommand {
                sourceEditor = nil
            }
            .onDisappear {
                cwaPassword = ""
            }
        }
        #if BOOKWORMS_DIAGNOSTICS
            .onAppear { PerformanceDiagnostics.event("SettingsReady") }
            .onChange(of: section) { PerformanceDiagnostics.event("SettingsSection") }
        #endif
        .font(.system(size: 26))
        // Settings always uses the system font; only the font sample previews a style.
        .fontDesign(.default)
        .onDisappear {
            apiKey = ""
        }
    }

    /// Section tabs in the header row, level with the sidebar title. Focusing a tab shows its
    /// section, like a segmented control. They are separate buttons because tvOS's segmented
    /// control keeps Left at its leading edge; buttons let the focus engine open the sidebar.
    private var sectionBar: some View {
        HStack {
            Spacer()
            HStack(spacing: 0) {
                ForEach(Section.visibleSections) { item in
                    Button(item.rawValue) { section = item }
                        .buttonStyle(SectionTabStyle(isSelected: item == section))
                        .focused($focusedSection, equals: item)
                        .accessibilityAddTraits(item == section ? .isSelected : [])
                }
            }
            .padding(6)
            .frame(width: 1150)
            .background(.regularMaterial, in: .capsule)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("settings-sections")
        }
        .focusSection()
        .defaultFocus($focusedSection, section, priority: .userInitiated)
        .onChange(of: focusedSection) { if let focusedSection { section = focusedSection } }
    }

    private func settingLabel(_ title: String, _ description: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 26, weight: .medium))
            // A column with little else in it can propose one line; wrap instead of truncating.
            Text(description).font(.system(size: 23))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 23)).foregroundStyle(.secondary)
    }

    /// Lays out a section in two equal columns to use widescreen space.
    private func columns<Leading: View, Trailing: View>(
        @ViewBuilder _ leading: () -> Leading, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 24, content: leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 24, content: trailing)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Sets a book limit in steps of five, from 5 to `BookLimit.maximum`.
    ///
    /// The buttons stay enabled at the limits and do nothing there, because disabling the
    /// focused button would force focus to jump elsewhere.
    private func countCard(
        _ title: String, _ description: String, count: Binding<Int>,
        identifiers: (fewer: String, value: String, more: String)
    ) -> some View {
        let value = count.wrappedValue
        return VStack(alignment: .leading, spacing: 20) {
            settingLabel(title, description)
            HStack(spacing: 36) {
                Spacer(minLength: 0)
                countButton("minus", isAtLimit: value <= 5) {
                    count.wrappedValue = max(5, (value - 1) / 5 * 5)
                }
                .accessibilityLabel("Fewer books")
                .accessibilityIdentifier(identifiers.fewer)
                VStack(spacing: 2) {
                    Text("\(value)")
                        .font(.system(size: 64, weight: .semibold)).monospacedDigit()
                        .accessibilityIdentifier(identifiers.value)
                    Text("of \(BookLimit.maximum) books").font(.system(size: 23))
                        .foregroundStyle(.secondary)
                }
                .frame(minWidth: 160)
                .padding(.vertical, 14).padding(.horizontal, 24)
                .background(.regularMaterial, in: .rect(cornerRadius: 32))
                countButton("plus", isAtLimit: value >= BookLimit.maximum) {
                    count.wrappedValue = min(BookLimit.maximum, value / 5 * 5 + 5)
                }
                .accessibilityLabel("More books")
                .accessibilityIdentifier(identifiers.more)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func countButton(
        _ systemImage: String, isAtLimit: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .semibold))
                .frame(width: 56, height: 56)
                .opacity(isAtLimit ? 0.35 : 1)
        }
        .buttonBorderShape(.circle)
        .performanceGlassButton()
        .accessibilityValue(isAtLimit ? "At limit" : "")
    }

    private var shelfSettings: some View {
        columns {
            settingLabel("Collection", "Choose which books appear.")
            Picker(
                "Show",
                selection: Binding(
                    get: { library.activeShelfPreferences.collection },
                    set: { library.shelfPreferences.collection = $0 })
            ) {
                ForEach(library.shelfCollections) {
                    Text($0.rawValue).font(.system(size: 26)).tag($0)
                }
            }
            .pickerStyle(.segmented).accessibilityIdentifier("shelf-collection")
            settingLabel("Order", "Missing values stay last in either order.")
            HStack(spacing: 35) {
                Picker("Sort by", selection: $library.shelfPreferences.sort) {
                    ForEach(ShelfSort.allCases) {
                        Text($0.rawValue).font(.system(size: 26))
                            .tag($0)
                    }
                }
                .pickerStyle(.menu).accessibilityIdentifier("shelf-sort")
                .accessibilityLabel("Sort by")
                .accessibilityValue(library.shelfPreferences.sort.rawValue)
                .font(.system(size: 26))
                Toggle("Reverse order", isOn: $library.shelfPreferences.reversed)
                    .font(.system(size: 26))
            }
            settingLabel("Progress bars", "How current reads show progress, including Top Shelf.")
            Picker("Progress bars", selection: $library.shelfPreferences.progressStyle) {
                ForEach(ProgressStyle.allCases) {
                    Text($0.rawValue).font(.system(size: 26)).tag($0)
                }
            }
            .pickerStyle(.menu).accessibilityIdentifier("shelf-progress")
            .accessibilityValue(library.shelfPreferences.progressStyle.rawValue)
            .font(.system(size: 26))
        } trailing: {
            countCard(
                "Books shown", "Books from enabled sources on My Shelf.",
                count: $library.bookCount,
                identifiers: ("fewer-books", "book-limit", "more-books-count"))
            Button("Reset shelf choices") {
                library.shelfPreferences = ShelfPreferences()
                library.bookCount = BookLimit.maximum
            }
            .font(.system(size: 26))
            .performanceGlassButton()
        }
        .disabled(library.isGenerating)
    }

    private var viewsSettings: some View {
        columns {
            settingLabel(
                "Views",
                "Choose which views appear in the menu. At least one stays on. Choose ambient views on the Ambient page."
            )
            ForEach(BookwormsView.availableCases) { view in
                let isOn = coordinator.preferences.orderedViews.contains(view)
                Toggle(
                    view.rawValue,
                    isOn: Binding(get: { isOn }, set: { coordinator.setEnabled(view, $0) })
                )
                .font(.system(size: 26))
                // The example profile's sidebar is fixed, so its choices would save unseen.
                .disabled(
                    library.isExample || (isOn && coordinator.preferences.orderedViews.count == 1)
                )
                .accessibilityIdentifier("menu-view-\(view)")
            }
        } trailing: {
            countCard(
                "Comparison limit",
                "Books per reader in Compare Shelves and Book Club. Choose the reader and order on each view.",
                count: $coordinator.preferences.comparisonCount,
                identifiers: ("fewer-comparison-books", "comparison-limit", "more-comparison-books")
            )
            spoilerSettings
        }
    }

    /// Which models made the spine designs the library draws, with a count for each, read from
    /// the cached designs (`LibraryModel.designMakers`), which devices design spines, why a book
    /// can look different on another device, and the **Solid cover spines** and
    /// **Match series spines** toggles, which the iPhone and Mac have under the same names. It
    /// fits on one screen.
    private var spinesSettings: some View {
        let designs = library.designMakers
        return columns {
            settingLabel(
                "Where designs come from",
                "Designs sync here through iCloud."
            )
            if !designs.makers.isEmpty {
                VStack(spacing: 0) {
                    ForEach(designs.makers, id: \.name) { maker in
                        HStack(spacing: 24) {
                            Text(maker.name)
                            Spacer(minLength: 0)
                            Text(maker.books == 1 ? "1 book" : "\(maker.books) books")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.system(size: 26))
                        .padding(.vertical, 14).padding(.horizontal, 24)
                        .accessibilityElement(children: .combine)
                    }
                }
                .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 24))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("spine-makers")
            }
            if let spinesNote = library.spinesNote { note(spinesNote) }
            Toggle(
                "Solid cover spines",
                isOn: Binding(get: { !coverEdges }, set: { coverEdges = !$0 })
            )
            .font(.system(size: 26))
            .accessibilityIdentifier("solid-spines-toggle")
            Toggle("Match series spines", isOn: $library.matchSeriesSpines)
                .font(.system(size: 26))
                .accessibilityIdentifier("match-series-spines-toggle")
        } trailing: {
            settingLabel(
                "Which devices design spines",
                "Each iPhone and Mac designs with its own model. To change a device's model, use Choose model in Spines on that device."
            )
            settingLabel(
                "Why a book can look different elsewhere",
                "A device that hasn't synced yet can show an older design or a default look."
            )
        }
    }

    /// Whether Sync now can reach an enabled source: false while the only enabled login is a
    /// rejected Hardcover login, which needs reconnecting first.
    private var canSync: Bool {
        let cwaReady = BookPresentation.offersCWA && library.cwaEnabled && library.hasCWAPassword
        return cwaReady
            || (library.hardcoverEnabled && library.hardcoverConnected
                && !library.hardcoverSessionExpired)
    }

    private var sourcesSettings: some View {
        VStack(alignment: .leading, spacing: 25) {
            note(
                BookPresentation.offersCWA
                    ? "Combine enabled sources. Syncs automatically once a day."
                    : "Syncs automatically once a day.")
            // Source controls wait for a sync to finish; Sync now stays enabled, so pressing it
            // leaves focus on it.
            columns {
                Toggle("Hardcover", isOn: $library.hardcoverEnabled)
                    .font(.system(size: 26))
                    .disabled(!library.hardcoverConnected)
                // A working login needs no sheet: disconnecting is the only account action.
                if needsHardcoverLink {
                    Button(
                        library.hardcoverSessionExpired
                            ? "Reconnect Hardcover" : "Connect Hardcover"
                    ) { sourceEditor = .hardcover }
                    .font(.system(size: 26))
                    .buttonStyle(.glassProminent)
                } else {
                    Button("Disconnect Hardcover", role: .destructive) {
                        library.disconnect()
                    }
                    .font(.system(size: 26))
                    .performanceGlassButton()
                    .disabled(library.isLoading)
                }
                if let status = library.sourceStatus(.hardcover, dateFormat: dateFormat) {
                    note(status)
                }
                // A rejected login fails social sync too; the Hardcover status covers both.
                if !library.hardcoverSessionExpired {
                    note(social.status).accessibilityIdentifier("social-status")
                }
            } trailing: {
                if BookPresentation.offersCWA {
                    Toggle("Calibre Web Automated", isOn: $library.cwaEnabled)
                        .font(.system(size: 26))
                        .disabled(!library.hasCWAPassword)
                    Button(library.hasCWAPassword ? "Update CWA login" : "Connect CWA") {
                        cwaDraft = library.cwaConfiguration
                        sourceEditor = .cwa
                    }
                    .font(.system(size: 26))
                    .performanceGlassButton()
                    note("Owned ebooks from your server.")
                    if let status = library.sourceStatus(.cwa, dateFormat: dateFormat) {
                        note(status)
                    }
                }
            }
            .disabled(library.isLoading || library.isGenerating)
            Button {
                guard !library.isLoading, !library.isGenerating, !social.isLoading else { return }
                Task { await onSyncNow() }
            } label: {
                Label("Sync now", systemImage: "arrow.clockwise")
            }
            .font(.system(size: 26))
            .performanceGlassButton()
            .disabled(!canSync)
            .accessibilityIdentifier("sync-now")
            .syncProgress(library.isLoading || social.isLoading)
            // The Hardcover status above already explains a rejected login.
            if let message = library.message, !library.hardcoverSessionExpired {
                note(message)
            }
        }
    }

    private var generalSettings: some View {
        columns {
            settingLabel("Appearance", "Follow the system or choose a color scheme.")
            Picker("Appearance", selection: $appearance) {
                ForEach(AppAppearance.allCases) {
                    Text($0.title).font(.system(size: 26)).tag($0)
                }
            }
            .pickerStyle(.segmented).accessibilityIdentifier("appearance-picker")
            Toggle("Wood background", isOn: $woodBackground)
                .font(.system(size: 26))
                .accessibilityIdentifier("wood-background-toggle")
            note("Turn off for a plain dark or light background across all views.")
            settingLabel("Font", "Used throughout the app except Settings and the Ambient page.")
            Picker("Font", selection: $fontStyle) {
                ForEach(AppFontStyle.allCases) {
                    Text($0.title).font(.system(size: 26)).tag($0)
                }
            }
            .pickerStyle(.segmented).accessibilityIdentifier("font-style-picker")
            Text(
                "Hardcover.app is a great way to discover new books and share your favorite reads with friends."
            )
            .font(.system(size: 26, weight: .medium, design: .serif))
            .fontDesign(.serif)
            .accessibilityIdentifier("font-sample")
            settingLabel("Date format", "Choose how dates appear.")
            // A menu fits the four formats, which a segmented control truncated.
            Picker("Date format", selection: $dateFormat) {
                ForEach(AppDateFormat.allCases) {
                    Text($0.title).font(.system(size: 26)).tag($0)
                }
            }
            .pickerStyle(.menu).accessibilityIdentifier("date-format-picker")
            .accessibilityLabel("Date format")
            .accessibilityValue(dateFormat.title)
            .font(.system(size: 26))
        } trailing: {
            settingLabel(
                "iCloud storage",
                "Save library data privately in iCloud. Credentials stay on this Apple TV.")
            Toggle("iCloud storage", isOn: $library.iCloudEnabled)
                .font(.system(size: 26))
                .accessibilityIdentifier("icloud-storage")
            if !library.cloudStatus.isEmpty {
                note(library.cloudStatus).accessibilityIdentifier("icloud-status")
            }
            Button("Sync iCloud now") { library.queueCloudSync() }
                .font(.system(size: 26))
                .performanceGlassButton()
                .disabled(!library.iCloudEnabled)
            note(
                library.iCloudEnabled
                    ? "Turning this off doesn't remove data already synced to iCloud. This Apple TV then shows only designs made by the Apple TV app. To delete the data from iCloud, delete it from another device."
                    : "Turn this on to show the spine designs, covers, and series you choose in Bookworms on iPhone and Mac."
            )
            .accessibilityIdentifier("icloud-footer")
        }
    }

    @ViewBuilder
    private var spoilerSettings: some View {
        settingLabel("Spoilers", "Control review spoilers across views.")
        Toggle(
            "Show spoilers for read books",
            isOn: Binding(
                get: { spoilerPolicy == .showIfRead },
                set: { spoilerPolicy = $0 ? .showIfRead : .alwaysHide }
            )
        )
        .font(.system(size: 26))
        .accessibilityIdentifier("spoilers-toggle")
        note(
            spoilerPolicy == .showIfRead
                ? "Automatically showing spoilers for books you have read on Hardcover."
                : "Always hiding review spoilers across all views.")
    }

    private var cwaSettings: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("Calibre Web Automated")
                .font(.system(size: 42, weight: .medium))
            settingLabel("Server", "Your CWA HTTPS address.")
            TextField("HTTPS server address", text: $cwaDraft.server)
                .font(.system(size: 26))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            settingLabel("Username", "Your local CWA account.")
            TextField("CWA username", text: $cwaDraft.username)
                .font(.system(size: 26))
                .textContentType(.username).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            settingLabel("Password", "Stored securely on this Apple TV.")
            SecureField("CWA password", text: $cwaPassword)
                .font(.system(size: 26))
                .textContentType(.password)
            Text(
                "Requires a local account with OPDS access. Books count as owned."
            )
            .font(.system(size: 23)).foregroundStyle(.secondary)
            Button("Connect CWA") {
                Task {
                    if await library.connectCWA(cwaDraft, password: cwaPassword) {
                        cwaPassword = ""
                        sourceEditor = nil
                    }
                }
            }
            .font(.system(size: 26))
            .buttonStyle(.glassProminent).disabled(cwaPassword.isEmpty || library.isLoading)
            if let message = library.message {
                Text(message).font(.system(size: 23))
                    .foregroundStyle(.orange)
            }
        }
    }

    private var aiSettings: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("Provider", selection: $library.aiConfiguration.provider) {
                ForEach(AIProvider.allCases) {
                    Text($0.title).font(.system(size: 26)).tag($0)
                }
            }
            .onChange(of: library.aiConfiguration.provider) { _, provider in
                library.aiConfiguration.model = provider.defaultModel
                apiKey = ""
            }
            HStack(spacing: 30) {
                TextField("Vision model ID", text: $library.aiConfiguration.model)
                    .font(.system(size: 26))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(
                    library.hasAIKey ? "Saved API key (leave blank to keep)" : "API key",
                    text: $apiKey
                )
                .font(.system(size: 26))
                .textContentType(.password).textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            if library.aiConfiguration.provider == .generic {
                TextField(
                    "HTTPS Chat Completions endpoint", text: $library.aiConfiguration.endpoint
                )
                .font(.system(size: 26))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Text(
                "Match cover lettering with cached Google Fonts."
            )
            .font(.system(size: 23)).foregroundStyle(.secondary)
            Text(
                "Spine generation is currently disabled."
            )
            .font(.system(size: 23)).foregroundStyle(.secondary)
            Text(
                "Generation shares book metadata and covers with your provider and may incur charges."
            )
            .font(.system(size: 23)).foregroundStyle(.secondary)
            HStack(spacing: 28) {
                Button("Save provider") { if library.saveAI(key: apiKey) { apiKey = "" } }
                    .font(.system(size: 26))
                    .performanceGlassButton()
                Button("Regenerate spines") {
                    if library.saveAI(key: apiKey) {
                        apiKey = ""
                        library.regenerateSpines()
                    }
                }
                .font(.system(size: 26))
                .buttonStyle(.glassProminent)
                .disabled(library.isSample || library.books.isEmpty || library.isLoading)
            }
            .disabled(library.isGenerating)
            if library.savedAIKeyAvailable {
                Button("Remove saved API key") {
                    library.removeAIKey()
                    apiKey = ""
                }
                .font(.system(size: 26))
                .performanceGlassButton()
            }
            if library.isGenerating {
                Button("Stop generation") { library.cancelGeneration() }
                    .font(.system(size: 26))
                    .performanceGlassButton()
            }
            if let status = library.generationStatus {
                Text(status).font(.system(size: 23)).lineLimit(3)
            }
        }
    }

    /// Space inside the source sheet's scroll view for a focused button's lift and shadow.
    private static let focusMargin: CGFloat = 40

    /// Whether the source needs a login because none is saved or Hardcover rejected it.
    private var needsHardcoverLink: Bool {
        !library.hardcoverConnected || library.hardcoverSessionExpired
    }
}

extension View {
    /// Shows a spinner beside a sync button while its sync runs.
    fileprivate func syncProgress(_ isSyncing: Bool) -> some View {
        HStack(spacing: 20) {
            self
            if isSyncing {
                ProgressView().accessibilityLabel("Syncing")
            }
        }
    }
}

/// A section tab: white with dark text while focused, a soft fill while selected.
private struct SectionTabStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tab(configuration: configuration, isSelected: isSelected)
    }

    private struct Tab: View {
        let configuration: Configuration
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .foregroundStyle(isFocused ? Color.black : Color.primary)
                .background(
                    isFocused
                        ? AnyShapeStyle(Color.white)
                        : AnyShapeStyle(Color.primary.opacity(isSelected ? 0.16 : 0)),
                    in: .capsule
                )
                .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        }
    }
}
