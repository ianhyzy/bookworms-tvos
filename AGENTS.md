# Contributor instructions

These instructions apply throughout this repository. Follow explicit user instructions when they change the task's scope or requirements.

The owner's standing rules for tests, review, merging, design sign-off, devices, and sessions are in the Standing rules section of the workspace `AGENTS.md` (`~/Developer/BookwormsApps/AGENTS.md`). Read that section before you work in this checkout or in a worktree of it, because a worktree is outside the workspace folder.

`README.md` is the owner's public overview. Never edit it; put technical documentation in `docs/`.

## Start here

This repository contains **Bookworms - eBook Display**, a Swift 6 and SwiftUI app for tvOS 26 and later. It reads Hardcover and Calibre Web Automated libraries without a companion rendering server. Each platform app has its own folder and Git repository; keep tvOS changes here.

| Task | Starting points |
| --- | --- |
| App lifecycle and library state | [BookwormsApp.swift](Bookworms/BookwormsApp.swift), [LibraryModel.swift](Bookworms/Services/LibraryModel.swift) |
| Navigation and view preparation | [ShelfView.swift](Bookworms/Views/ShelfView.swift) |
| Focus and remote navigation | [FOCUS_NAVIGATION.md](docs/FOCUS_NAVIGATION.md), [RemoteNavigation.swift](BookwormsUITests/RemoteNavigation.swift) |
| Book Wall 3D models, motion, and rendering | [Implementation and change constraints](docs/BOOK_WALL.md), [current development handoff](docs/handoffs/2026-09-29-book-wall.md) |
| Year in Review | [YearInReview.swift](Bookworms/Models/YearInReview.swift), [YearInReviewView.swift](Bookworms/Views/YearInReviewView.swift) |
| Social data and comparisons | [SocialLibraryModel.swift](Bookworms/Services/SocialLibraryModel.swift), [SocialPresentation.swift](Bookworms/Models/SocialPresentation.swift) |
| Cover caching and appearance | [ArtworkStore.swift](Bookworms/Services/ArtworkStore.swift), [CoverView.swift](Bookworms/Views/CoverView.swift) |
| Snapshots and iCloud | [SourceLibraryStore.swift](Bookworms/Services/SourceLibraryStore.swift), [CloudLibraryStore.swift](Bookworms/Services/CloudLibraryStore.swift) |
| iPhone and Mac companion records (spine designs, cover choices, `SeriesLookV1` series looks, `SeriesLinkV1` series links) | [SpineCloudStore.swift](Bookworms/Services/SpineCloudStore.swift), [Book Wall companion designs](docs/BOOK_WALL.md#companion-designs), [series links and looks](docs/BOOK_WALL.md#series-links-and-looks), [handoff](docs/handoffs/2026-10-06-spine-companion.md) |
| Home Screen extension | [ContentProvider.swift](BookwormsTopShelf/ContentProvider.swift), [TopShelfSnapshot.swift](Shared/TopShelfSnapshot.swift) |
| Targets and build settings | [project.yml](project.yml) |

Read [architecture](docs/ARCHITECTURE.md) for data flow, [development setup](docs/DEVELOPMENT.md) for local and device workflows, [testing](docs/TESTING.md) for verification, and [release instructions](docs/RELEASING.md) for distribution. Check [privacy](docs/PRIVACY.md) before changing external transfers or retention. Record proposed features in [feature ideas](docs/IDEAS.md), not in the reference documents. Preserve [texture attribution](docs/TEXTURE_CREDITS.md) and [icon source documentation](design/icon/README.md).

Run commands from the repository root:

| Purpose | Command |
| --- | --- |
| Regenerate the Xcode project | `xcodegen generate` |
| Check formatting on an edited file | `xcrun swift-format lint --strict path/to/ChangedFile.swift` |
| Compile for the simulator | `xcodebuild -project Bookworms.xcodeproj -scheme Bookworms -destination 'generic/platform=tvOS Simulator' -derivedDataPath .build-compilecheck build CODE_SIGNING_ALLOWED=NO -quiet` |
| Run a test plan | `python3 scripts/test-worker.py --detach`, with `--profile unit` for the Unit plan or `--profile major` for the runtime matrix |
| Check a commit before its pull request merges | `python3 scripts/premerge.py`; see [the pre-merge check](docs/TESTING.md#pre-merge-check) |
| Capture the views a change touches, before and after | `python3 scripts/visual-check.py`; see [the visual check](docs/TESTING.md#visual-check) |
| Build and install on the Apple TV (when the owner asks, outside TV quiet hours) | `python3 scripts/device-build.py` |

`device-build.py` reads the Apple TV UDID and team ID from the ignored `.local/device-build.json` (`{"device": "…", "team": "…"}`) when `--device` and `--team` are omitted.

Inspect generated changes after modifying project settings or target membership. Xcode signing edits can cause generated files to differ from `project.yml`.

## View and source reference

Maintain [VIEWS.md](VIEWS.md) for tvOS view options and [DATASOURCES.md](DATASOURCES.md) for providers, merging rules, defaults, and limits. Update these references when behavior changes; link to them instead of duplicating their inventories in technical guides.

## Current feature constraints

- Keep the CWA source hidden in Settings (`BookPresentation.offersCWA`) while preserving its client, configuration, credentials, and tests.
- Keep the empty-shelf photos hidden (`BookPresentation.showsShelfPhotos`) while preserving `ShelfPhoto`, its assets, and its layout.
- Keep generated-spine views, AI provider settings, generation entry points, and spine font restoration disabled. Preserve retained implementations, designs, and credentials. The feature switches live in [BookPresentation.swift](Bookworms/Models/BookPresentation.swift).
- While `BookPresentation.showsCompanionSpines` is on, Book Wall draws a book in its group's `SeriesLookV1` series look, else in its series source's or its own companion `SpineDesignV1` design, else in its local spine. Download companion fonts during Book Wall preparation, never while browsing.
- The Apple TV has no spine model; Foundation Models is unavailable on tvOS. The iPhone and Mac companions design its worklist through iCloud with the best tier each has: Private Cloud Compute, then the reader's backup model, then Apple's on-device model, then local defaults. They record the tier in `provenance`. A better tier upgrades designs and looks from Apple's on-device model or local defaults, and a run at the same tier upgrades ones that await a font (`font:system`). Other designs, and designs and looks the reader edited (`SpineDesignV1.hasReaderEdits`, `SeriesLookV1.editedAt`), change only for a cover or redesign the reader chose. Don't add model requests to the Apple TV. A look it copies from a design keeps only the design's model token and any `font:system` token as its `provenance`, and one with the reader's colors or font (`SpineDesignV1.hasReaderEdits`) counts as edited at its creation; a `tvos-local-v1` look records none.
- Show a companion `CoverChoiceV1` cover before a Hardcover book's default covers while `BookPresentation.showsCompanionCovers` is on. Set it only on displayed books (`Book.chosenCoverURL`); never write it into source snapshots or companion work-item hashes.
- Use shared cover components for consistent focus effects across sizes and views. Respect Reduce Motion. On shelves, stand covers on `ShelfBoard` and pass `standsOnShelf: true` to `CoverView`. Keep shelf effects subtle and static: fade prebuilt shadows with opacity instead of animating a blur radius.
- Leave out readers the user blocked on Hardcover wherever the app shows other readers' content, including future views, settings, and pickers. `HardcoverSocialClient.blockedReaders(owner:token:)` supplies the list; `following(owner:token:)` and `reviews(book:token:)` apply it. If the list fails to load, fail the request rather than show unfiltered content.
- Show a reader's name with `ReaderLabel`, which adds their Hardcover profile photo. Include any new reader's avatar URL in artwork preparation so photos never download while browsing.
- Keep sidebar visibility (`ViewPreferences.enabled`) and ambient views (`ambientViews`, chosen on the Ambient page) independent. Load data and artwork for `activeViews`, which covers both. Per-view choices belong on their views, not in Settings.
- Set user-visible app text with `appFont(size:weight:)`, not `.font(.system(size:))`, so the serif style (New York) uses medium weight for regular text. Settings always uses the system font. Hidden test probes and other text users never see are exempt.
- Limit displayed collections to `BookLimit.maximum` (40) items, except Feed at 20 and Book Wall, which shows every book finished in the current year. Retain complete metadata for sorting and intersections. Prepare artwork for enabled views before browsing; do not introduce per-cover Hardcover queries or network calls during scrolling or detail rendering.
- Preserve refresh gates, download sharing, and cache bounds. Consult [storage and performance](docs/STORAGE_AND_PERFORMANCE.md), [sources and iCloud](docs/SOURCES_AND_ICLOUD.md), and [social views](docs/SOCIAL_VIEWS_AND_AMBIENT.md) for detailed behavior.

## Writing

- Follow [Google's technical writing guidance](https://developers.google.com/style/highlights) in responses, documentation, and code comments. Use [Google's Swift comment guidance](https://google.github.io/swift/#documentation-comments) for Swift documentation comments.
- Use active voice, precise terms, short sentences, and sentence-case headings. Prefer plain language to jargon. Use descriptive links, code formatting for identifiers, and bold text for UI labels.
- State the outcome first. Explain relevant limitations and distinguish verified results from assumptions or pending checks.

## Documentation accuracy

- Describe the current implementation. Verify behavior, defaults, commands, paths, and limits against the code before documenting them.
- Update affected documentation when behavior changes. Check this entry point and the affected reference documents together.
- Remove obsolete instructions, resolved-issue narratives, superseded plans, and historical before-and-after descriptions. Retain a compatibility constraint or pitfall only when it still affects correct use or maintenance.
- Keep proposed features and release requirements separate from implemented behavior. Never describe a planned capability as available.
- Keep test logs, traces, and dated measurements in result artifacts. Document repeatable testing procedures instead of presenting an old successful run as evidence for the current build.
- Preserve applicable license notices and attribution. Check relative links after moving or replacing documents.

## Code comments

- Explain intent, constraints, invariants, and non-obvious behavior. Document coordinate conversions, focus timing, credential boundaries, and recovery behavior when the code alone does not explain them.
- Do not narrate obvious operations or record the history of an edit. Avoid comments such as “now fixed” or “changed from the old implementation.”
- Describe a type or function's responsibility in documentation comments. Add details about side effects or failure behavior when callers need them.
- Keep comments consistent with the code. Do not add comments to compensate for an unclear name or unnecessarily complex implementation; improve the code when the task includes that change.

## Review and verification

- **Run the tests a change touches before it merges, without asking.** While coding, lint each edited Swift file with `xcrun swift-format lint --strict` and run only the test classes for the piece you are changing, on a slim simulator. Run UI tests only for a change to what is on screen or to how focus moves, and let `python3 scripts/test-local.py --changed` choose them. After the review's fixes are committed, run `python3 scripts/premerge.py` once as the final build and unit test run. The whole Local plan runs only before a release, or when the owner asks to verify a major change. Report which checks ran and any failure with its output. Install on the Apple TV with `python3 scripts/device-build.py`, which compiles a Release build, or run `device-build.py --test`, only when the owner asks and outside TV quiet hours.
- For a test-plan run, follow [the local test worker instructions](SUBAGENT-TEST-INSTRUCTIONS.md): start `python3 scripts/test-worker.py --detach` once, then wait for the printed worker PID to exit in a background command that the agent harness tracks. Without one, end the turn with the dispatch-log path. Do not poll with repeated checks. Read only `handoff.md` afterward. Do not open `build.log`, `coverage.json`, `test-tree.json`, or result bundles unless the user asks; search them with bounded `grep` output instead of reading them whole. Do not retry or rerun single tests to investigate; report the failure.

- Keep review findings distinct from fixes. Track App Store requirements in [the release workflow](docs/RELEASING.md).
- Keep [the testing procedure](docs/TESTING.md) current when behavior changes, and update and run the affected tests. For documentation-only changes, check accuracy and links; do not claim runtime verification that was not performed.
- Use the repository's `.swift-format` configuration when editing Swift. Report which checks ran and any material checks that remain pending.

## Before you push

Check each item that your change touches. These are the problems that reviews have found most often here.

- **After an `await` or a delay,** recheck the state the action needs before acting, and cancel the task when its view resets. Run a cache lookup, match, and insert under the same lock that invalidation takes, as `GoogleFontLibrary.registeredFacesLock` does.
- **Hardcover tokens.** Only HTTP 400 or 401 with OAuth error `invalid_grant` ends a login. Keep the token for `invalid_client`, other OAuth errors, timeouts, and malformed replies. Renew at most once per social load. When a renewal finishes after the login was removed or replaced, revoke the rotated refresh token. Release checks never replay a spent refresh token, which revokes the login.
- **Shared records.** Keep the series rules and tables in `Bookworms/Models/SeriesDesigns.swift` the same as the iPhone app's copy; each copy keeps its own types. Keep fields the iPhone app writes when you re-encode its records, reject malformed values instead of replacing them, and trim archived text with `.whitespacesAndNewlines`. A failed fetch is a failure, never an empty list.
- **Legibility.** User-visible text is at least 23 pt and uses `appFont(size:weight:)`. Text drawn into a Book Wall texture counts by its size on screen.
- **Tests.** When you change a table that tests pin, such as `slantedReplacements`, search the tests for its entries and update their expectations. Fixtures use invented titles and names.
- **Docs.** Search `docs/` for each name your change touches and correct every statement. State the settings and limits a checklist step assumes.

## Review

- Before a pull request merges into `main`, run the `defect-review` and `slop-review` skills once on its diff. For a change to how the app looks, run them after the owner approves the design.
- High-severity findings block a merge. Lower findings never block testing, merging, or installs, but fix them, because they include real bugs: the small ones in the same pull request, and the larger ones in one follow-up pull request.
- Review again at most once, and only after a fix that changes credentials, a shared record, or concurrency, or that fixes a blocking finding. Put findings that appear later in the follow-up pull request, not in another round on the same one.
- When you decline a finding, give the reason in the pull request.
- The Standing rules section of the workspace `AGENTS.md` holds the full review and merge rules.

## tvOS architecture and performance

- Target tvOS 26 and later. Prefer current, nondeprecated Apple APIs and verify tvOS availability; an API available on iOS is not necessarily available on tvOS. Do not add compatibility branches for older tvOS versions.
- Use native SwiftUI controls, navigation, focus, and system materials where they fit the interaction. Follow [Apple's tvOS design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-tvos) and [focus guidance](https://developer.apple.com/design/human-interface-guidelines/focus-and-selection). Keep UIKit bridges narrow and explain why they are needed.
- Design for Siri Remote input and TV viewing distance. Preserve stable book identity, directional page entry, and focus when returning from details. Verify that every control is reachable. Respect VoiceOver, Reduce Motion, and system appearance unless the user selects an override.
- Let the tvOS focus engine own directional movement; follow [focus and remote navigation](docs/FOCUS_NAVIGATION.md). Shape movement with layout, `.focusSection()`, and `.defaultFocus`, and show horizontal collections with `PagedRow` so every item stays mounted. Never set focus from `.onMoveCommand`, timers, data changes, or loading completion, or at launch; assign it only at the entry events that guide lists. If a focus bug survives one fix, report the conflicting focus writers instead of adding another.
- Keep the sidebar reachable with Left from the leftmost item and with Back; do not intercept either. Add a navigation test using `RemoteNavigation.press(_:in:expecting:)` for every direction out of every section whenever introducing or changing a view.
- Treat the library as a read-only snapshot between explicit syncs. Prepare sorting, intersections, eligibility, and page layouts when their data or configuration changes. Remote movement and focus changes must not query Keychain, poll sources, sort libraries, or restart layout preparation. Cache credential-presence flags, not secrets, and refresh them at lifecycle or credential-change boundaries.
- Track idle deadlines without publishing an observed revision for each press. Defer pending artwork repacking until input settles, but do not create new repacking work merely because input occurred.
- Verify ordinary Release executables have no LLVM coverage sections; disabling the build setting alone can be insufficient when the default test plan enables coverage. Use the BookwormsDevice scheme for device builds. Disable XCTest video and checker injection for timing comparisons. Separate focus-notification latency from animation hitches and actual frame presentation; preserve comparable input sequences and measurement overhead.
- Keep view bodies cheap and dependencies narrow. Move networking, decoding, image analysis, and repeated text measurement out of view rendering. Use Observation deliberately; exclude internal caches and task handles from observed state.
- Use Swift concurrency with explicit isolation. Keep UI state on the main actor; isolate service state in actors. Do not assume that creating a `Task` moves expensive work off the main actor. Handle cancellation and prevent stale asynchronous results from replacing newer state.
- Bound memory and disk caches, downsample images, share duplicate in-flight requests, and reuse computed layouts. Preserve saved design choices when reconstructible images or fonts are evicted. Avoid new timers, blur layers, offscreen rendering, or whole-view rasterization without evidence that they improve the experience.
- Measure performance in optimized Release builds on Apple TV. Use Instruments and a repeatable interaction sequence to assess launch time, hitches, CPU, and memory. Do not infer physical-device performance from simulator or coverage-instrumented timings. Follow [Apple's SwiftUI performance guidance](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance).
- Keep local tests deterministic and independent of live credentials or paid AI. Focus, typography, rendering, and performance changes need the owner's manual check on the Apple TV; install there when he asks.
- When the user asks to verify a major change, run the minimum/current simulator matrix with `python3 scripts/test-worker.py --detach --profile major`. An unexpected skip, missing evidence, or blocked runtime is not a pass. Report pending visual, live-service, and device checks separately.
- Control asynchronous completion and inject clocks in tests. Keep real parsing, application state, rendering, and local persistence under test; substitute external services at their boundaries. Do not add arbitrary sleeps or retry a failing test until it passes. Keep simulator scenario hooks inside `DEBUG && targetEnvironment(simulator)`.

## Source account scope

- Support one active account per provider, with books from multiple enabled providers combined into one shelf. Do not add multiple simultaneous Hardcover accounts or an account-switching interface unless requested.
- Hardcover and CWA are implemented providers. Treat other providers, including Bookorbit, as future integrations until their code and tests exist.
- `ExampleProfile/` holds the owner's real reading history for **View example profile** (`scripts/export-example-profile.py`). This repository is public: Git ignores the folder apart from its placeholder, so never commit it, print its contents, publish screenshots made from it, or load it in tests. Scenarios and tests use fictional profiles.
- Keep literal credentials out of repository files, command arguments, logs, screenshots, and test fixtures. Use Keychain and authorized 1Password references; see [Hardcover authentication](docs/HARDCOVER_AUTHENTICATION.md).
- Keep credentials provider-specific and library access read-only. Preserve source provenance when merging books. A credential replacement is not permission to combine unrelated accounts from the same provider.
- Each person has one Hardcover account. Never mix another Hardcover account's iCloud data into this account's without the reader's **Merge** (`LibraryModel.mergeOtherAccounts()`); see [sources and iCloud](docs/SOURCES_AND_ICLOUD.md#icloud).

## Versioning and releases

- Follow [the release workflow](docs/RELEASING.md). `project.yml` is the sole source for `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`; both app and extension Info.plists must reference these settings. Never edit generated version literals or change bundle IDs for a release.
- Use three numeric components for the marketing version. Use a positive sequential build integer (1–9999). Check the highest uploaded build in App Store Connect before selecting the next number; never claim a local number is available without that check. Build 1 is the initial local candidate, not a confirmed available upload number.
- Increment the build for every new upload candidate, not every code edit. Choose the marketing version yourself, raise it when App Store Connect has closed the current one, and say which you chose. Regenerate with `xcodegen generate` and inspect both generated Info.plists and the packaged app and extension.
- Archive Release with `BookwormsDevice`, whose default test plan disables coverage. Run `scripts/verify-release-archive.py` with explicit expected version and build; it rejects coverage sections and version mismatches. A passing development-signed archive is not distribution validation.
- Keep each candidate archive and dSYMs in a unique ignored `.local/releases/` directory. Record the source commit, Xcode and XcodeGen versions, test results, expected version/build, and archive verification there. Never overwrite an uploaded candidate or commit signing credentials, provisioning profiles, archives, or private test data.
- Test the exact candidate; prior test passes do not validate later changes. Use Xcode Organizer validation for distribution signing and App Store checks. Verify CloudKit production separately.
- Local preparation does not authorize an upload, external invitation, or production CloudKit deployment. Follow the user's explicit release scope; do not ask again for actions already authorized.

- Use `python3 scripts/release.py prepare --highest-uploaded-build N` for new candidates after checking App Store Connect and receiving the user's explicit test request. This increments the build, dispatches one detached Local test worker, waits in the harness-tracked release command, requires a passing exact-source handoff, then archives and verifies; do not separately bump the number first or rerun tests. Do not modify candidate sources while preparation runs. Read only the worker's compact `handoff.md` afterward.
- Use the release script's `validate` command for Apple checks. Run `upload` only with user authorization; it requires validation, a clean working tree, and the recorded source digest. Treat `upload-requested` as uncertain and check App Store Connect before retrying. The signed-in Xcode account or a private API key outside the repository supplies credentials.

## Visual revision evidence

- For each major visual revision, when the owner asks and outside TV quiet hours, capture the main views on the owner’s Apple TV with the real library: launch with `--start-view=shelf|yearInReview|following|comparison|shared` and use `xcrun devicectl device capture screenshot`. Store the original PNGs and a `capture.json` (commit, date, device) in a new dated folder under the ignored `.local/screenshots/`; never overwrite prior captures. These images contain real library and reader data; do not publish them without authorization.
- The tracked `screenshots/` folder holds only images the README displays.
- Local installs through `scripts/device-build.py` use the LOCAL icon and Bookworms Local display name. Keep the standard icon and public name for release archives.
