# CLAUDE.md — RoommateAlbert

Version 2.0.0, a rewrite of the app released up to 1.4.4. Meter readings come from photos in the library; the user confirms each proposal with one tap. TCA over SwiftUI, SQLiteData without sync, one local package with a target per role.

## Commands

| Task | Command |
|---|---|
| Build the package | `cd RoommateAlbertKit && swift build` |
| Test the package (macOS, no simulator) | `cd RoommateAlbertKit && swift test`; Swift 6.4 prints one summary per test target, so count with `swift test 2>&1 \| grep "Test run with"` |
| One suite | `cd RoommateAlbertKit && swift test --filter ConsumptionTests` |
| Tests on the example photos | `cd RoommateAlbertKit && ROOMMATE_EXAMPLE_IMAGES="<folder with the example photos>" swift test --filter MeterRecognitionTests`; labels and toolchain gates: `docs/agents/testing.md` |
| Release build check | `cd RoommateAlbertKit && swift build -c release` |
| Lint | From the repo root, one directory at a time: `for d in RoommateAlbertKit/Sources/* RoommateAlbertKit/Tests App; do swiftlint lint --strict --quiet --no-cache "$d" \|\| echo "$d failed"; done`. SwiftLint 0.65.1 with Xcode 27.2 crashes in SourceKit (exit 138, no violation printed) now and then when it walks the whole repo or the whole package at once, and from a subdirectory it lints `.build/checkouts` |
| Build the app | Xcode MCP: `XcodeOpenWorkspace` on `App/RoommateAlbert.xcodeproj`, then `BuildProject`. Headless fallback: `xcodebuild -project App/RoommateAlbert.xcodeproj -scheme RoommateAlbert -destination 'generic/platform=iOS Simulator' build` |
| Release app check | A Release build for the simulator, then the binary checks in `docs/agents/release.md` |
| Snapshot tests (iOS simulator) | `cd RoommateAlbertKit && xcodebuild test -scheme RoommateAlbertKit-Package -only-testing:AppUISnapshotTests -destination 'platform=iOS Simulator,id=<UDID>' -skipMacroValidation`, on the reference instance named in `docs/agents/testing.md`, which also says how to re-record |
| App Store screenshots | `scripts/screenshots.sh` (iPhone Air + iPad Pro 13-inch (M5) on iOS 27.0, de-DE + en-US → `assets/screenshots/<locale>/<iphone\|ipad>/`) |
| Edit the Xcode project | In Xcode; `App/RoommateAlbert.xcodeproj` is the source of truth (the xcodegen `project.yml` was removed on 2026-09-28 after a last generation) |
| CLI | `cd RoommateAlbertKit && swift run roommate-albert <calibrate\|fit\|scan\|import> --help`; what each measures and prints: `docs/agents/cli.md` |
| Simulator smoke test | `docs/agents/simulator-smoke-test.md` |
| Xcode Cloud workflows | `docs/agents/release.md` |

Test sets for the verification ladder:

- **Smoke:** the suites of the targets a change touches, `swift test --filter <Suite>`.
- **Regression:** the full `swift test`, plus the snapshot command above when `AppUI` changed.

**`Package.resolved` is committed as the app project resolves it**: with the `inspector` pin and the app's `originHash`. Xcode and `xcodebuild -resolvePackageDependencies -project App/RoommateAlbert.xcodeproj -scheme RoommateAlbert` write that version; `swift build`, `swift test`, `swift run` and `swift package resolve` in the kit rewrite it without the pins and with another `originHash`. After a package build, run `git checkout -- RoommateAlbertKit/Package.resolved`; commit only the version the app project writes. A change to `Package.swift` or to the app's packages gets a fresh resolve through the app project, committed with the change. Why Xcode Cloud depends on it: `docs/agents/release.md`.

## Targets

| Target | Role | May import |
|---|---|---|
| `Models` | Tables, migration, `bootstrapDatabase(at:)`, `bootstrapCloudSync(startImmediately:accountChanged:)` with the synced tables and `AccountChangeDelegate` (`Database/CloudSync.swift`), the ports `PhotoLibraryClient`, `MeterRecognizer`, `PhotoScanClient`, `Consumption`, `Costs`, `Plausibility`; `DisplayScale`, the factor between stored values and a display; the pipeline under `Scan/`; `Backup/` with `BackupClient` and the ZIP export `writeReadingsArchive(named:)`; `Database.rowCounts()`, `Database.deleteAllData()`, `Clock.timed` | SQLiteData, swift-dependencies, Logging |
| `PhotoLibrary` | `PhotoLibraryClient.photoKit`, `.folder(_:)` | `Models`, Photos, Logging |
| `MeterRecognition` | `MeterRecognizer.vision`: Vision, and the counter and its register code read by the on-device language model (`CounterReading.swift`) | `Models`, Vision, FoundationModels |
| `RecognitionDemo` | `.demo` of every port, `bootstrapPreviewCatalog()`; DEBUG only, and its two demo photos are base64 literals in `DemoPhotoJPEGs.swift` because a SwiftPM resource would ship in Release | `Models` |
| `LegacyImport` | `LegacyImporter`, the old app's exports, and `previousVersionData` (the Core Data store and the automatic JSON backups the previous version left); the app knows it in one file, the CLI in `import` | `Models`, Logging |
| `AppDiagnostics` | swift-log's backends `OSLogHandler` and `DiagnosticsLogHandler`, `bootstrapLogging()`, `BuildEnvironment`, `SupportReportFile.create()` (the Diagnostics report with a "Roommate Albert" chapter) | `Models`, SQLiteData, swift-dependencies, Logging, Diagnostics, StoreKit; the only target that imports Diagnostics |
| `AppUI` | `AppFeature`, the introduction and the four tab features, `SupportClient`, `ScheduledSearchClient`, `CloudSyncClient`, `Localizable.xcstrings` | `Models`, `RecognitionDemo`, TCA, Logging, `LegacyImport` only in `Settings/LegacyImportFeature.swift`, MessageUI only in `Settings/SupportMailComposer.swift`; never `PhotoLibrary`, `MeterRecognition` or `AppDiagnostics` |
| `CLI` | `roommate-albert`, the second composition root | everything except `AppUI` and `AppDiagnostics` |
| `TestSupport` | Shared test helpers (`Date.utc`, `Calendar.utcGregorian`) | `Models` |
| `App/` | `@main` (calls `bootstrapLogging()` first), `CompositionRoot.swift` with the live `liveValue`s including `SupportClient`, `ScheduledSearchClient` (the `BGProcessingTask` bridge of the overnight Search), `CloudSyncClient` and `AppReviewClient` (StoreKit's review prompt), DEBUG inspector, `AppIcon.icon`, the Icon Composer app icon (a white glass house with a red bolt on ink, from the website's palette; its renders are kept in the maintainer's private notes) | the products above, StoreKit, swift-log's `Logging` through its own package reference in the project, InspectorKit in Debug only |

## Decisions

The ADRs and the glossary live in the maintainer's private notes and are not part of this repository. Both are written in German; a new ADR takes the next number and the sections of the existing ones, and goes into this list in the same change (`docs/agents/domain.md`).

- ADR-001: one kit package, a target per role, iOS and macOS
- ADR-002: meter, device and register are three tables; every reading is an integer
- ADR-003: PhotoKit and Vision sit behind dependency clients
- ADR-004: the serial number makes the proposal, the user makes the assignment
- ADR-005: system building blocks in SwiftUI, English as base language, German as translation
- ADR-006: a deletable target imports the old data, nothing arrives twice
- ADR-007: the on-device language model reads the counter in the learned display region; text recognition and the history check it
- ADR-008: iCloud sync is on by default and can be turned off, syncs the user's tables and keeps suggestions on the device
- ADR-009: the Edit Suggestion sheet's field starts with the recognized value
- ADR-010: the display unit, kWh or MWh, belongs to the device; readings stay in Wh and tariff prices per kWh
- ADR-011: from photo to Suggestion in four stages; the reading selection scores candidates as log-odds over named features with estimable weights and a threshold
- ADR-012, ADR-013, ADR-014: withdrawn with 2.3.0, the app is free and has no purchase, subscription, license or paywall; the app is a non-commercial open-source hobby project, and an in-app purchase would count as a price under the Produkthaftungsgesetz. Do not add one
- ADR-015: withdrawn, the app carries no advertising and no third-party SDK that collects data (the app is a non-commercial open-source hobby project under the MIT license)
- ADR-016: the register comes from the Register Code the app learned from confirmed Suggestions
- ADR-017: Search runs in the foreground and overnight, without the system's progress display

The data model's field list, the schema's sync rules and the work packages are in the maintainer's private notes, which are not part of this repository.

## Ownership

Whoever builds a work package changes only their own targets. `Package.swift`, the schema (`Sources/Models/Tables/`, `Sources/Models/Database/`) and the ports (`Sources/Models/Ports/`) are touched only additively: a new target or dependency, a new migration, a new endpoint. Never rename, drop or change a signature, and name every such change in the package's report.

| Area | Owner |
|---|---|
| `Package.swift`, `Sources/Models/` except `Scan/`, `App/` shell, tooling, CI, this file | Scaffold (step 0) |
| `Sources/Models/Scan/`, `Sources/MeterRecognition/`, `Sources/PhotoLibrary/`, `Sources/CLI/Commands/Calibrate*`, `Sources/CLI/Commands/Scan*`, `Tests/MeterRecognitionTests/`, `Tests/ModelsTests/Scan*` | 1 Photo matching |
| `Sources/LegacyImport/`, `Tests/LegacyImportTests/`, `Sources/CLI/Commands/Import*` | 2 Legacy import |
| `Sources/AppUI/`, `Sources/RecognitionDemo/` (preview data), `Tests/AppUITests/`, `Tests/AppUISnapshotTests/`, `App/` (Info.plist, composition root) | 3 iOS UI |

## Where things are

- [CODING_STANDARDS.md](CODING_STANDARDS.md): the code rules, the shared ones linked from it and this repo's own. Read it before writing code.
- More on how the features work: the maintainer's private notes, which are not part of this repository. Without them (a cloud session, CI, a contributor's checkout), go on without.

## Agent docs

`docs/agents/` counts as it stands on `develop`. On another branch, read it with `git show origin/develop:docs/agents/<file>`; an older branch may still carry a superseded rule.

### Issue tracker

Specs and tickets live in the maintainer's private notes, not in GitHub Issues; an agent without access asks the maintainer. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context, kept in the maintainer's private notes (not part of this repository): the glossary and the ADRs. This repo has no `GLOSSARY.md` and no `docs/adr/`. See `docs/agents/domain.md`.

## PR evidence
Visual changes: push first, then run `scripts/snapshot-evidence.sh` and paste its output
verbatim under `## Evidence`. Before = base, After = head. Never describe screenshots in prose instead.
Non-visual changes: name the test that went red → green.
