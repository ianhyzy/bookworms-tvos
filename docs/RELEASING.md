# Release workflow

## Apple account setup

1. In Xcode → Settings → Apple Accounts, sign in with the Apple Account enrolled in the Apple Developer Program. Verify the membership team is selected for both targets. The current configured team ID is `KSZ7QR8Y88`; confirm it matches the membership before changing it in `project.yml`.
2. Keep automatic signing enabled. In Certificates, Identifiers & Profiles, verify explicit App IDs `gay.ian.Bookworms` and `gay.ian.Bookworms.TopShelf`. Both need App Group `group.gay.ian.Bookworms`; the app also needs CloudKit container `iCloud.gay.ian.Bookworms` and Push Notifications for the required `aps-environment` entitlement. Development signing uses `development`; distribution signing must use `production`. These identifiers must remain stable to preserve app data and Keychain access.
3. In App Store Connect → Apps → + → New App, select tvOS, name `Bookworms - eBook Display`, primary language English, bundle ID `gay.ian.Bookworms`, and a unique internal SKU such as `bookworms-tvos`. The extension does not need a separate store listing. Accept any pending developer agreements.
4. Xcode Organizer can manage distribution signing during distribution. A local Apple Development identity alone does not establish distribution readiness. Never put signing keys or account credentials into this repository.

See Apple's [app record instructions](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app) and [capability setup](https://developer.apple.com/help/account/identifiers/enable-app-capabilities).

## Version policy

`project.yml` is the only version source. Set `MARKETING_VERSION` to a three-component release version, such as `1.0.0`, and `CURRENT_PROJECT_VERSION` to a positive sequential integer from 1 through 9999. Both Info.plists reference these settings; Xcode expands them during the build.

Before an upload, check App Store Connect for existing builds and choose an unused build greater than previous uploads. Earlier TestFlight uploads count. Increment once for each new upload candidate. Routine source edits do not require a bump. Change the marketing version intentionally for a new release.

After changing `project.yml`, run `xcodegen generate`. Verify that both generated Info.plists still contain `$(MARKETING_VERSION)` and `$(CURRENT_PROJECT_VERSION)` rather than hardcoded numbers. Keep the generated Xcode project consistent with the specification.

## Automated release commands

Check the highest uploaded build in App Store Connect, then run:

```sh
python3 scripts/release.py prepare --highest-uploaded-build 2
```

Use the actual highest uploaded number. Obtain the user's explicit test request before preparation, as required by [AGENTS.md](../AGENTS.md). The command increments beyond both that number and the current local build, preserves the marketing version, regenerates the project, dispatches one detached Local test worker, archives Release, and verifies the archive.

The agent harness tracks the release command while it waits for the worker, for at most two bounded two-hour waits. It reads the dispatch log only after the worker exits and requires a passing compact handoff for the exact candidate sources. Failed, blocked, or incomplete tests stop preparation before archiving; the command does not retry them. Read the worker's `handoff.md` for the result; keep visual review and live-provider checks separate.

Preparation records the source snapshot and digest, source commit, tool versions, worker PID and evidence paths, test counts, dSYMs, and verification in a unique ignored `.local/releases/` candidate directory. Do not edit source files while it runs.

The candidate snapshot and test handoff share [source selection and hashing](../scripts/source-identity.py). They include tracked files and untracked files allowed by `.gitignore` and `.git/info/exclude`. They ignore global and system Git configuration and external excludes files, so personal Git settings cannot change the candidate's source list. Put local artifact exclusions in the repository ignore rules.

Use the printed candidate directory for the next commands:

```sh
python3 scripts/release.py validate .local/releases/CANDIDATE
# Commit the exact candidate sources before an authorized upload.
python3 scripts/release.py upload .local/releases/CANDIDATE
```

`validate` uses Xcode's validation export method to perform Apple distribution checks. `upload` requires successful validation, a clean working tree, and the same source contents used to prepare the candidate. Committing those unchanged contents is allowed. It disables automatic build-number changes and requests production CloudKit signing. An interrupted upload is marked `upload-requested`; check App Store Connect before retrying to avoid duplicate submissions. Apple must finish processing an uploaded build before you can select it for an App Store version.

Authenticate with the team's App Store Connect API key. Before `prepare`, `validate`, or `upload`, run `. ~/.appstoreconnect/bookworms.env` in the same shell; the file sets `ASC_KEY_PATH`, `ASC_KEY_ID`, and `ASC_ISSUER_ID`, and the commands need all three or none. The key needs the Admin role: distribution signing with an App Manager key fails with "Cloud signing permission error". Keep the private `.p8` key outside the repository. Never put it in a command argument as literal key content, commit it, or include it in release artifacts. A signed export with the key is verified; an upload with the key and a run with the Mac's screen locked aren't. See [Apple's command-line distribution guidance](https://developer.apple.com/videos/play/wwdc2021/10204/).

Without the three variables, the commands use the account signed in to Xcode. Don't start them while the Mac's screen is locked: an `xcodebuild` archive that can't read the account's saved sign-in makes Xcode remove the account, and every later archive, validation, and upload fails with "No Accounts" until the owner signs in again under **Xcode > Settings > Apple Accounts**.

No GitHub workflow or recurring upload is enabled by these commands. Source changes are not automatically committed or pushed.

## Example profile

Before `release.py prepare`, open the signed-in Bookworms Mac app so its launch cache is current, then run:

```sh
python3 -I scripts/export-example-profile.py --out ExampleProfile
```

It reads the launch cache of the Mac's TestFlight copy, `library-snapshot.json` in the container under `~/Library/Containers/` whose metadata names `gay.ian.Bookworms.iOS`, which holds the Production designs, keeps the **Read** books finished since 2024, and prints only counts. The folder holds private reading history and stays out of Git, the source digest, and the candidate's source snapshot; see [privacy](PRIVACY.md). An archive fails with "ExampleProfile/ is missing" until the folder has `library-v1.json`; other Release builds, such as `scripts/device-build.py`, only warn. Export again before each release, so Book Wall's year stays recent. Don't export while preparation runs.

## Archive verification

Both targets must provide `CFBundleDisplayName` and require `arm64` in their Info.plists. Keep these values and the app's push entitlement in `project.yml` so regeneration preserves them.

The verifier checks that the app bundles the example profile, display names, the arm64 requirement, the CloudKit push entitlement against its profile, both executable images for LLVM coverage, both packaged versions, signatures, entitlements, privacy manifests, and extension packaging. Development signing is reported, not treated as App Store approval. Preserve the complete candidate directory. Local verification does not replace Apple distribution validation.

## App Store submission

Local preparation ends before upload. Before uploading, deploy any new CloudKit record type or field to production. When the [privacy policy text](#privacy-policy-text) has changed, publish the same wording and effective date at ian.gay/bookworms-privacy-policy, and paste the text into the **Apple TV Privacy Policy** field in App Store Connect. The production schema needs `LibraryArchive` with its `archive` asset and the companion records; the owner confirms in CloudKit Console that each is deployed.

The companion records are `SpineWorklistV1`, `SpineDesignV1`, `CoverChoiceV1`, `SeriesLinkV1`, `SeriesLookV1`, and `TopFivePinsV1`, each with a `payload` Bytes field. The Apple TV writes the `SpineWorklistV1` record, reads `SpineDesignV1` and `CoverChoiceV1` records, and both reads and writes `SeriesLookV1` and `SeriesLinkV1` records. It never shows Top Five pins: it reads and writes `TopFivePinsV1` only for **Merge**, which copies another Hardcover account's designs, cover choices, series links, series looks, and pins to this account as new records; see [sources and iCloud](SOURCES_AND_ICLOUD.md#icloud). The iPhone and Mac app also saves `SpineClaimV1` records, with the same `payload` Bytes field, to keep two of its devices from designing one book at once; the Apple TV never reads or writes them, and that app's release workflow lists the type for Production.

Once TestFlight builds of the iPhone and Mac app exist, install them and a TestFlight build of this Apple TV version on devices signed in to one iCloud account and one Hardcover account, and turn on **iCloud storage** in **Settings > General** on the Apple TV, so the check runs in Production. Confirm that a companion writes a design and the Apple TV reads and caches it from the same private container, that a series look saved on one device is the look the other draws, that a series picked in Apple TV book details names the book on the iPhone and Mac, and the reverse, and that a design or look a companion upgrades from a lower model tier replaces the one the Apple TV draws after its next read.

After an authorized upload:

1. Wait for Apple to finish processing the build.
2. In App Store Connect, open the tvOS version whose number matches `MARKETING_VERSION`, or create it. Under **Build**, select the uploaded build. If Xcode changed the build number, record and verify the final number.
3. Complete the listing, including **What's New in This Version**, **App Privacy**, **Age Rating**, **App Review Information**, and **Pricing and Availability** from [App Store information](#app-store-information).
4. Under **App Store Version Release**, choose **Manually release this version** so an approved build goes live only when you release it.
5. Select **Add for Review**, then **Submit to App Review**.
6. For 1.2.0, keep the manual release and release it together with or after the iPhone and Mac app, because **Settings > Spines** sends readers to that app.

To check the exact candidate with production signing and production CloudKit before submission, export it from Xcode Organizer with **Release Testing** and install it on the registered Apple TV. Verify launch, navigation, source credentials, refresh and cache behavior, Top Shelf, offline recovery, and production iCloud.

Compilation and local signature verification do not establish distribution or physical-device readiness.

## TestFlight

A processed build can go to TestFlight testers before it goes to App Review. Inviting testers and deploying the production CloudKit schema each need the owner's authorization, as an upload does. The owner confirms every App Store Connect state this section names: groups, testers, review status, and saved fields.

1. **Deploy the CloudKit schema.** `release.py upload` signs the build for the Production CloudKit environment, so a TestFlight build reads and writes Production, not Development. Deploy every record type and field that [App Store submission](#app-store-submission) lists before inviting testers to either app, because the iPhone and Mac app uses iCloud without a setting. Production keeps every record type and field deployed to it, so deploy only a schema that the released apps will keep.
2. **Internal testers first.** Add the build to an internal group. Internal testers are App Store Connect users on the team, at most 100; see [Add internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers). Run the companion check in [App Store submission](#app-store-submission) with this build.
3. **Then external testers.** Create an external group, which App Store Connect allows once an internal group exists, add the build, and submit it to TestFlight App Review. The first build of a version needs a full review; later builds of that version might not. See [Invite external testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers).
4. **Invite the same people to the iPhone and Mac build.** **Settings > Spines** sends readers to the iPhone and Mac app, and companion designs reach the Apple TV only from it. Put each Apple TV tester in the matching group of that app, internal with internal and external with external. Tell testers to use one iCloud account and one Hardcover account on all their devices, and to turn on **iCloud storage** in **Settings > General** on the Apple TV.

### Test information

Fill in **Test Information** on the app's TestFlight tab before submitting a build for external testing; see [Provide test information](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information). That page names only **Beta App Description** and **Feedback Email**; confirm the other field names in App Store Connect.

| Field | Value |
| --- | --- |
| Beta App Description | Required. The owner writes it: what Bookworms shows on Apple TV, and that it only reads the Hardcover account. |
| Feedback Email | bookworms@ian.gay |
| Marketing URL | https://ian.gay/bookworms-an-app-to-show-off-your-e-books/ |
| Privacy Policy URL | https://ian.gay/bookworms-privacy-policy/ |
| Contact information | The owner's name, phone number, and email address. Enter them only in App Store Connect. |
| Sign-in information | The demo Hardcover account from [App Store information](#app-store-information). Enter its credentials only in App Store Connect. |
| Review notes | The App Review notes in [App Store information](#app-store-information), adjusted to the build. For TestFlight, replace "is in App Review at the same time" with where testers get the iPhone and Mac build. |
| What to Test | Entered for each build. Use the newest text below: [What to Test for 1.2.1](#what-to-test-for-121), which follows [What to Test for 1.2.0](#what-to-test-for-120). |

### What to Test for 1.2.1

App Store Connect closed 1.2.0 to new builds once that version was approved, so builds after 17 carry 1.2.1. This draft covers the one change since build 17; the owner edits the text.

```text
New since 1.2.0:

- Book Wall (Apple TV 4K, 2nd generation or later; turn it on in Settings > Views) is drawn a new way and should move more smoothly. Watch the books fall, move focus across the spines, open a book, and press Back. Report any stutter, flicker, or a book that looks wrong.
```

### What to Test for 1.2.0

This text covers changes merged after build 11, which shipped as 1.1.0. The owner edits the text.

```text
New since 1.1.0:

- Example profile. "View example profile" in the welcome popup replaces the sample library with a read-only example library.
- Sign-in. The QR code now fills in the code for you, and logins renew by themselves.
- Navigation. The app opens on My Shelf with the first book focused. Press Left from the leftmost book, or Back, to open the sidebar.
- Book Wall (Apple TV 4K, 2nd generation or later; turn it on in Settings > Views). A large year splits into pages, with a page menu at the top right.
- Spine designs from Bookworms on iPhone and Mac. Install that TestFlight build, sign in to the same iCloud and Hardcover accounts, and turn on iCloud storage in Settings > General on the Apple TV. Book Wall then draws your designs, books in a series share one look, and a cover you choose on iPhone or Mac shows here too. Settings > Spines lists which models made the designs.
- Book details. Select the series label to list the book's series and choose the one it names. "Friends who read this" lists the readers you follow who read the book.
- iCloud. If iCloud holds Bookworms data from another Hardcover account, the app asks whether to merge it or keep iCloud off.

Please report books or buttons the remote can't reach, text that's hard to read from the couch, and sync or iCloud errors. Settings > Sources and Settings > General show their status.
```

## Public storefront availability

Keep **China mainland** unavailable for the public App Store release. Apple's [regional requirements](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information) require an NPPA internet publishing permit for apps with book or magazine content there. Enable that storefront only after supplying the required permit and receiving the owner's approval.

In App Store Connect → **Pricing and Availability** → **App Availability** → **Manage Availability**:

1. Select the current countries and regions, with **China mainland** deselected. Hong Kong, Macau, and Taiwan remain selected.
2. Clear **Make your app automatically available in all future App Store countries or regions**. Check regional requirements before adding a new storefront.
3. Confirm the changes. Verify that **China mainland** shows **Not Available** on the saved availability page.

Apple documents the selection controls in [Manage availability for your app](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/manage-availability-for-your-app-on-the-app-store).

## App Store information

| Field | Value |
| --- | --- |
| Name | `Bookworms - ebook Display` through 1.2.0. With the next version, 1.2.1, change it to `Bookworms: more social reading` so that it matches the iPhone and Mac listing. App Store Connect accepts a name change only while a version is editable. If it refuses the name because the iPhone and Mac listing already uses it, ask the owner for another name. |
| Privacy policy URL | https://ian.gay/bookworms-privacy-policy/ |
| Apple TV privacy policy | Required for tvOS, because Apple TV has no browser. Paste the plain text from [privacy policy text](#privacy-policy-text). App Review reviews it, and the Apple TV App Store displays it. |
| Support and marketing URL | https://ian.gay/bookworms-an-app-to-show-off-your-e-books/ |
| Contact | bookworms@ian.gay |
| Version | Same as `MARKETING_VERSION` in `project.yml` |
| What's New in This Version | Required for every version after the first; at most 4,000 characters. The owner approves it. Use the newest text below: [What's New for 1.2.1](#whats-new-for-121), which the owner approved. |
| Price | Free, with no in-app purchases. Bookworms is free and open source. |
| Availability | All current storefronts except China mainland; automatic availability in future storefronts is off. Follow [public storefront availability](#public-storefront-availability). |
| Apple TV screenshots | 1920×1080 or 3840×2160 only. The README images in `screenshots/` are 2560×1440 and are rejected; create the output folder with `mkdir -p .local/app-store-screenshots`, then resize them with `sips -z 1080 1920 screenshots/*.jpg --out .local/app-store-screenshots` |
| App Privacy | **Data Not Collected**; see [privacy implementation](PRIVACY.md) |
| Age rating | The app shows Hardcover reviews, which are user-generated content. Answer the questionnaire accordingly. |
| Content rights | The app shows third-party content: Hardcover metadata, covers, profile photos, and reviews. |
| App Review sign-in | A demo Hardcover account with a current read, followed readers, and read books that have finish dates, some of them in the current calendar year. Book Wall shows only books finished this year, and Year in Review shows only books with a finish date, so without them both are empty. Enter its credentials only in App Store Connect. |

### What's New for 1.2.1

The owner approved this text on 2026-11-25:

```text
- Book Wall is drawn a new way, so books fall, slide out, and open more smoothly.
```

### What's New for 1.2.0

The owner approved this text for 1.2.0:

```text
- Spine designs from Bookworms for iPhone and Mac. Turn on iCloud storage in Settings > General, and Book Wall draws the spines that app designs from each cover, with one look for each series. A cover you choose there shows here too.
- Book Wall splits a big reading year into pages, with a page menu at the top right.
- Book details: select the series label to see every series a book belongs to, and see which friends read the book.
- An example profile replaces the sample library, so you can look around before you connect Hardcover.
- Sign-in: the QR code now fills in the code for you, and logins renew by themselves.
- Ambient mode can include Year in Review and show a QR code for your Hardcover profile.
- A new icon, and larger text throughout.
```

Use these App Review notes, adjusted to the build:

```text
Bookworms shows a Hardcover (hardcover.app) reading library on Apple TV. It only reads the account; it never changes it.

The app opens on My Shelf with the first book focused and the sidebar closed. To open the sidebar, press Left from the leftmost book, or press Back.

Without an account: select "View example profile" in the welcome popup. If the popup has already been dismissed, select "View example profile" on My Shelf. It shows a read-only copy of the developer's own reading that ships in the app, without social views, so use the demo account to review sign-in and social views.

With the demo account: select "Connect Hardcover" in the welcome popup, or open Settings > Sources > Connect Hardcover. Scan the QR code, or open hardcover.app/link on a phone or computer, sign in with the demo account, enter the code shown on the TV, and select Authorize. The TV connects automatically and shows progress while the library downloads and the shelf prepares.

Social views show only readers the account follows. Book details can also show public Hardcover reviews of that book. Hardcover moderates all reviews; users report and block readers in the Hardcover app and website. Bookworms reads the account's block list and never shows readers the account blocked.

Book Wall requires Apple TV 4K (2nd generation) or later. The example profile already shows it in the sidebar, and its Settings > Views toggles are disabled. With the demo account, Book Wall starts off; turn it on in Settings > Views. Book Wall shows the books finished this calendar year. When a year has more books than one wall holds, a "Page 1 of 2" menu at the top right chooses the page.

The companion Bookworms app for iPhone and Mac is in App Review at the same time. It designs the book spines that Settings > Spines describes. The example profile's Book Wall already draws such designs. With the demo account, they arrive through iCloud: turn on "iCloud storage" in Settings > General, which is off by default, on an Apple TV that shares an iCloud account with an iPhone or Mac running Bookworms on the same Hardcover account. Without them, Book Wall draws the Apple TV's own spine looks.
```

### Privacy policy text

One policy covers Bookworms on Apple TV, iPhone, and Mac. The text below is the policy published at [ian.gay/bookworms-privacy-policy](https://ian.gay/bookworms-privacy-policy/), word for word. Paste it into the **Apple TV Privacy Policy** field; the owner confirms what that field holds. To change the policy, change this text and its effective date, publish the same text on the web page, and paste it into the field again.

```text
Bookworms privacy policy

Effective November 23, 2026. Contact: bookworms@ian.gay
Web version: ian.gay/bookworms-privacy-policy

Summary
This policy covers Bookworms on Apple TV, iPhone, and Mac, which shows your Hardcover reading library. The developer doesn't operate a server and doesn't receive your data. There's no account with the developer, and Bookworms has no advertising, analytics, or tracking. If you choose to share analytics with app developers in your device's settings, Apple may give the developer anonymous crash and usage reports.

Hardcover
When you connect Hardcover, Bookworms saves your sign-in in your device's Keychain and uses it to read the following directly from Hardcover:
- Your profile, library, and reading history, such as books, reading status and progress, dates, ratings, and your reviews.
- Social information from readers you follow, such as profiles, profile photos, libraries, activity, ratings, and reviews. On Apple TV, it also shows a book's public Hardcover reviews when you ask. On iPhone and Mac, it also reads the public profile, ratings, and library of a reader you look up by username.
- The list of readers you blocked, so Bookworms can hide them.

Bookworms only reads this information and never changes your Hardcover account. Hardcover's policies govern the data it holds, including review moderation.

Spine designs
On iPhone and Mac, default spine styling and series copies send nothing. Apple's on-device model designs on your device. When Apple's Private Cloud Compute designs a book, it receives the book's cover, title, and author, and the cover text your device read. If you set up Anthropic, OpenAI, or Google Gemini with your own API key, or your own OpenAI-compatible endpoint, it receives the same, but only after you allow it. Your API key stays in your device's Keychain and goes only to that provider. Each provider's policy governs what it receives. On Apple TV, Bookworms makes its own spine looks on the device.

Other requests
Covers and profile photos download from the addresses Hardcover provides. Fonts for spine designs download from Google Fonts, which receives the names of those fonts. On iPhone and Mac, this includes the font catalog and the fonts the font picker lists. On Apple TV, Book Wall downloads the fonts that iPhone and Mac designs and the example profile use, sometimes before you open it. Each server receives standard connection information, such as your IP address.

Sharing and Photos
On iPhone and Mac, share images and videos are made on your device. Bookworms saves them to Photos only when you ask, with add-only access, and never reads your photo library. Shared images and text can include your Hardcover username and profile and book links; With friends images name the readers they compare. Where Show profile link appears, turning it off leaves your link out. The app you share to receives what you share.
On iPhone, View in my room uses the camera to show your books in your room. Camera images and the shape of your room stay on your iPhone; Bookworms never stores or uploads them. A photo you take goes only where you share or save it.

Example profile
Bookworms includes an example profile of the developer's own Hardcover reading from recent years, such as books, ratings, finish dates, and series, with his spine designs, series looks, cover choices, and series choices. It has no reviews, and you can view it without connecting Hardcover. Viewing it downloads its covers and fonts as described above. Bookworms doesn't save it to your Hardcover account or iCloud. On Apple TV, connecting Hardcover or turning on iCloud storage closes it. On iPhone and Mac, Leave example profile or any change to your Hardcover account closes it.

Where data is stored
Downloaded information, images, and settings stay on your device, except for the iCloud copy below. Bookworms and the system may remove cached data to save space; Bookworms downloads it again when needed. The Apple TV also keeps each source's latest sync error on the device.

iCloud
On Apple TV, iCloud storage is optional and off by default; turn it on in Settings > General. On iPhone and Mac, Bookworms uses iCloud whenever the device is signed in to iCloud. If iCloud already holds Bookworms data from another Hardcover account, Bookworms asks first, and Keep iCloud Off stops that device from using iCloud until you choose Turn on iCloud storage in Bookworms' Hardcover settings. Bookworms saves a copy of your Hardcover library, including your Hardcover account ID and username, your own reviews, and the time of the last sync, to your private iCloud database so your Apple devices can share and restore it. It also saves spine designs (which can include a cover's title text), series looks, cover choices, series choices, a list of books to design, and, from iPhone and Mac, your Top Five pins. The copy excludes your sign-in, API keys, images, and friends' information. The developer can't access any of it. Apple's privacy policy governs iCloud.

Your choices
- On Apple TV, Settings > Sources > Disconnect Hardcover removes your saved sign-in from the Apple TV and asks Hardcover to end it. Your downloaded information stays on the Apple TV until tvOS clears it or you delete Bookworms, and the iCloud copy stays in iCloud. If Settings shows Reconnect Hardcover instead, reconnect first, then disconnect.
- On iPhone or Mac, Sign out in Bookworms' Hardcover settings removes your saved sign-in, the downloaded library, and friends' information from that device and asks Hardcover to end the sign-in. Bookworms can still show the copy in iCloud.
- Revoke Bookworms' access at any time on Hardcover's Authorized Apps page.
- Turning off iCloud storage stops syncing on that Apple TV. An iPhone or Mac stops when it signs out of iCloud or when you choose Keep iCloud Off. None of these removes the iCloud copy, which stays until you remove Bookworms' data in your Apple Account's iCloud storage settings, and any device still using iCloud with Bookworms can save it again.
- Deleting Bookworms from a device removes its files and settings, but not the iCloud copy, and your sign-in and API keys may remain in that device's Keychain. To remove them, disconnect or sign out of Hardcover and remove your API key first.

Children
Bookworms isn't directed to children and doesn't knowingly collect information from them.

Changes
Changes will be posted here and at ian.gay/bookworms-privacy-policy with a new effective date.
```

The text relies on the iPhone and Mac app's consent alert, which asks before a third-party provider's first API key, or an OpenAI-compatible endpoint's address, saves on a device (`SpineDesigner.hasConsent(of:)` in that app's repository). Don't release an iPhone or Mac build without the alert while this text is published.

Keep the published policy and this text consistent with both apps' builds. For every app, it describes an iCloud copy that includes the Hardcover username and the time of the last sync. For the Apple TV, it describes Hardcover as the only source, iCloud storage as off by default, the latest sync error kept on the device, no design-model requests, and Google Fonts requests for the fonts of companion designs and series looks (`BookPresentation.showsCompanionSpines`) and the example profile's designs. For the iPhone and Mac, it describes iCloud saves whenever the device is signed in to iCloud, **Keep iCloud Off** when iCloud holds another Hardcover account's data and **Turn on iCloud storage** in the Hardcover settings to undo it, Top Five pins, readers looked up by username, design-model requests and the reader's consent before a third-party provider receives book data, Google Fonts requests, add-only Photos saves, and the iPhone's camera for **View in my room**, whose images and room shape are never stored or uploaded. Update it before enabling CWA (`BookPresentation.offersCWA`) or generated spines (`BookPresentation.showsGeneratedSpines`) on the Apple TV, and whenever either app sends data somewhere new. The iPhone and Mac app's release workflow lists its requests in more detail.

## Verify the release candidate

Follow [the testing procedure](TESTING.md) and keep results with the exact candidate build:

- The minimum/current simulator matrix (`python3 scripts/test-worker.py --detach --profile major`). Missing runtimes and unexpected skips block verification.
- On Apple TV: navigation and focus, covers and shelf layout, both appearances, Reduce Motion, Top Shelf, and ambient sessions.
- From viewing distance on Apple TV: legible captions and headings, with no user-visible text below 23 points, in details, the series pop-up, Feed cards, and the Ambient page. Also check Book Wall's shelf label on a wall with the most columns the library produces. Where the label would letter below 23 points, the shelf front extends downward and the label grows with it. Pass when the label reads from viewing distance, sits within the shelf front, and the shelf's bottom edge stays on screen.
- Hardcover connection, explicit sync, automatic daily limits, offline recovery, and social views with spoiler controls.
- On a signed Apple TV, a real Hardcover sign-in and a token renewal through `api.hardcover.app/oauth2/device` and `api.hardcover.app/oauth2/token`. Tests answer these endpoints with stubs, so only a real login shows that Hardcover serves them there. Don't replay a spent refresh token to see Hardcover's reply: that revokes the login. The tests cover the reply instead.
- Release-build launch and interaction profiling without coverage instrumentation.

## Encryption declaration

The app declares `ITSAppUsesNonExemptEncryption: false` in `project.yml`, which generates a Boolean `false` in its Info.plist. The current implementation relies on Apple-provided cryptography and includes no custom or third-party encryption implementation. Reassess this declaration when adding cryptography or dependencies. It applies to future builds; answer the compliance questions separately for an already uploaded build that lacks the declaration.
