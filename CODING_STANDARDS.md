# Coding standards

What code in this repo has to look like. Read it before writing code; a reviewer checks a diff against it.

Shared standards: [docs/coding-standards/readme.md](docs/coding-standards/readme.md). The folder is a generated copy of the standards kept in the maintainer's private notes; edit them there, never here.

<!-- BEGIN shared file list: written by sync-coding-standards.py -->
- [`docs/coding-standards/general.md`](docs/coding-standards/general.md)
- [`docs/coding-standards/logging.md`](docs/coding-standards/logging.md)
- [`docs/coding-standards/macos-design.md`](docs/coding-standards/macos-design.md)
- [`docs/coding-standards/readme.md`](docs/coding-standards/readme.md)
- [`docs/coding-standards/swift-deprecations.md`](docs/coding-standards/swift-deprecations.md)
- [`docs/coding-standards/swift-testing.md`](docs/coding-standards/swift-testing.md)
- [`docs/coding-standards/swift.md`](docs/coding-standards/swift.md)
<!-- END shared file list -->

How the features behave, as opposed to how the code has to look, is in the project's folder in the knowledge base, under `references/`.

## This repo

### Comments

- Comments carry the why, in one or two lines, only where a refactor could silently break something. Domain types and ports get `///`.

### Language and localization

- English in code, comments and docs. Every UI string goes through `Localizable.xcstrings` in `AppUI` with a German translation in the same change; in the package, pass `bundle: .module` to `Text`.

### Imports per target

A target imports only what this list allows; `CLAUDE.md`'s Targets table says what each target is for.

- `Models`: SQLiteData, swift-dependencies, Logging.
- `PhotoLibrary`: `Models`, Photos, Logging.
- `MeterRecognition`: `Models`, Vision, FoundationModels.
- `RecognitionDemo`: `Models`.
- `LegacyImport`: `Models`, Logging.
- `AppDiagnostics`: `Models`, SQLiteData, swift-dependencies, Logging, Diagnostics, StoreKit. No other target imports Diagnostics.
- `AppUI`: `Models`, `RecognitionDemo`, TCA, Logging; `LegacyImport` only in `Settings/LegacyImportFeature.swift`, MessageUI only in `Settings/SupportMailComposer.swift`. Never `PhotoLibrary`, `MeterRecognition` or `AppDiagnostics`.
- `CLI`: everything except `AppUI` and `AppDiagnostics`.
- `TestSupport`: `Models`.
- `App/`: the products above, StoreKit (only the review prompt), swift-log's `Logging` through its own package reference in the project, InspectorKit in Debug only.

### Work packages change their own targets

Whoever builds a work package changes only their own targets. `Package.swift`, the schema (`Sources/Models/Tables/`, `Sources/Models/Database/`) and the ports (`Sources/Models/Ports/`) are touched only additively: a new target or dependency, a new migration, a new endpoint. Never rename, drop or change a signature, and name every such change in the package's report.

### Schema, sync and units

- Schema rules, enforced by review because the iCloud sync depends on them (`CloudSyncTests` runs the engine's own check, which covers only unique indexes, foreign keys to unsynced tables and the delete action of a table's lone foreign key): UUID primary keys with `DEFAULT (uuid())` (except `searchedPhotos`, whose key is name-based on purpose, so two devices marking one photo write one row), no other unique index, `ON DELETE CASCADE`, `STRICT` tables, no column named `creationDate`, `modificationDate` or `recordID`, migrations only add, and a NOT NULL column a migration adds to a synced table gets `ON CONFLICT REPLACE DEFAULT`, so a record from a build without the column arrives with the default (`MigrationTests`). Readings are integers in the smallest unit (Wh, liters), money is an integer in millionths of the currency unit.
- **Always ask for the CloudKit schema export after a change to the database or to what syncs**, once per change: a migration that adds a synced table or column, or a change to `bootstrapCloudSync`'s tables. The user gets it in the CloudKit Console, the container's Development database, "Export Schema". Compare it with the migrations: every synced table needs a record type, and every column a field of the matching type (TEXT as `STRING`, or `TIMESTAMP` for a date; INTEGER as `INT64`; REAL as `DOUBLE`; BLOB as `ASSET`), each with its `sqlitedata_icloud_userModificationTime_<column>` field. SQLiteData writes no field for a NULL value, so a column that is NULL in every uploaded record has no field until one carries a value or the user adds it by hand; Production rejects records with a field its schema lacks. On 2026-10-05 `meters.legacyID`, `readings.legacyID`, `meterDevices.removedAt` and `tariffs.validFrom` were missing this way. Deploy to Production only after the export matches, and save the matching export as `docs/cloudkit.ckdb`, the repo's reference of the CloudKit schema (all nine record types). A migration that changes a synced table updates the file in the same commit, as the comment above `Schema` says. The display unit added `meterDevices.displayUnit` (`ENCRYPTED STRING`) and its modification-time field to the file, which still awaits a comparison with the Development export before any Production deploy; every device row has a value, so the field appears there once a device is uploaded from a build with the migration. On 2026-10-06 it was brought up to the migrations by hand (`meterDevices.integerDigits`/`fractionDigits`, `meterReferences.capturedAt`, `meters.isArchived` added, the digits of `registers` removed), then the Development environment was reset and refilled by a Debug build restoring a backup with sync on; that export matched the file byte for byte and was deployed to Production the same day, without indexes. A fresh install restoring a backup searches the whole library again, because the backup leaves out `scannedAssets` and `searchedPhotos`.

### Migrations

- Never edit a registered migration, shipped or not: a database migrated by the old version then has a schema its migrations no longer describe. The migrator has no `eraseDatabaseOnSchemaChange`, not even in DEBUG, because Debug builds run on test devices with real data; one erased such a database when the first migration had been edited. The OBIS column of `registers` therefore leaves in a migration of its own.

### Tables and enum columns

- A table's `Draft` memberwise initializer is internal to `Models`. From another target, insert full values or name the columns (`Meter.insert { ($0.name, $0.kind) } values: { ("Gas", Meter.Kind.gas) }`), or add a `static func` to the draft in `Models`.
- Enum columns store the raw `String`. A row with a case this build does not know fails to decode, so a new case needs a plan for older app versions once sync exists.

### Logging

- Logging goes through swift-log: one `private let logger = Logger(label: "<Category>")` per file, a constant message, values in `metadata:`, the error in swift-log's `error:` parameter. `import OSLog` appears only in `AppDiagnostics/OSLogHandler.swift`. Each label becomes an OSLog category under the subsystem `de.juliankahnert.RoommateAlbert` and a line in Diagnostics' `Application Support/diagnostics_log.txt`, which keeps info and up in App Store builds and debug too in every other build (from `AppTransaction.shared`'s environment). That includes a build whose `AppTransaction.shared` throws: on 2026-10-19 TestFlight build 127 logged `error=unknown` at launch, and the support report built 36 minutes later still named its environment "Unknown". `LoggingSystem.bootstrap` runs once per process, so tests inject handler sinks instead of bootstrapping.
- Imports log under the labels `LegacyImport` and `Backup`: user actions, the start and the summary at `info`, per-row decisions at `debug`, failures at `error` with swift-log's `error:` plus `description` and `localizedDescription` metadata. Only App Store builds leave the per-datapoint lines out of the support report. Tests capture the lines with `InMemoryLogHandler` bound to the task-local `LegacyImportLog.$logger` / `BackupLog.$logger`; a database closure runs outside the task that bound it, so code reads the logger once and passes it into `database.write`.

### Tests

- Every piece of logic has a `TestStore` or unit test (Swift Testing). Database tests extend `BaseSuite` in `ModelsTests` (in-memory database, incrementing UUIDs); seeds use negative `UUID(-n)`, previews positive `UUID(n)`.
- Any `TestStore` that sends `AppFeature.task` stubs `PhotoLibraryClient.authorizationStatus`, because the launch backfill reads it; `.denied` turns the backfill off.
- In tests and previews `bootstrapDatabase(at:)` ignores the path: `SQLiteData.defaultDatabase` opens a temporary `DatabasePool` there. A test that needs the file reads `database.path`.
- A `Result<Void, any Error>` action payload read with `TestStore.receive(\.case.success)` crashes the Xcode 27.2 beta 2 compiler's IRGen; use two plain actions instead.
- A snapshot reference belongs to one Xcode, simulator and iOS triple. Another triple renders differently; re-record deliberately and commit the new PNG in the same change. `CLAUDE.md` names the simulator the references come from.

### Previews

- Previews use `#Preview(traits: .previewCatalog)` for the seeded database and the demo ports. The trait exists in release builds too, because `#Preview` compiles there, and seeds only in DEBUG.

### Debug-only code

- `ScreenshotCase` (`AppUI/Screenshots/`) and `bootstrapScreenshotCatalog` are DEBUG only; their photos live in `App/RoommateAlbertUITests/Photos/` and are CC0 or public domain, listed in `SOURCES.md`.
- The inspector exists in Debug only. Release leaves `InspectorKit.o` and `DebugInspector.swift` out (`EXCLUDED_SOURCE_FILE_NAMES = InspectorKit* DebugInspector.swift` in the app target's Release build settings), so every InspectorKit reference, and the one `DebugInspector.start(root:)` call, has to stay behind `#if DEBUG`. The integration keeps the inspector skill's one-file shape: everything registered from the root store in `DebugInspector.swift`, `serve()` only there, and the touch points marked `DEBUG INSPECTOR` (the call line, the two `Info.plist` keys; the project's package reference cannot carry a marker). `Info.plist` is preprocessed (`INFOPLIST_PREPROCESS`) and wraps `NSBonjourServices` and `NSLocalNetworkUsageDescription` in `#if DEBUG`. Two consequences: a `//` outside quotes in `Info.plist` starts a C comment, and Xcode no longer extracts Info.plist keys into `InfoPlist.xcstrings`, so a new usage description gets its catalog entry by hand.
- A new feature registers its own state and actions with the inspector and lists them in `inspector.md` in the knowledge base's `references/`.

### Settings presentation

- The import area is a screen settings push through `SettingsFeature.State.path` (`[Route]`). The `legacyImport` state lives outside the path, so an import keeps running after the user goes back. Its alert, report sheet and file importer (`legacyImportPresentations`) and the support mail and share sheets (`SettingsFeature.Destination`) are presented from the settings `NavigationStack`, never from a row.

### Review prompt

- Every save that enters readings calls `ReviewPrompt.readingsEntered()`; `intro-and-review-prompt.md` in the knowledge base's `references/` lists which saves count.

### Privacy manifest

- A required-reason API called in code the app links (for example `contentModificationDateKey`) needs an entry in `App/RoommateAlbert/PrivacyInfo.xcprivacy`, or the upload fails with ITMS-91053. File timestamps are declared with C617.1 (the app container) and 3B52.1 (files the user picked), not DDA9.1, because the dates reach the Diagnostics log that the support mail sends; user defaults, the introduction's flag, with CA92.1. `PrivacyManifestTests` fails when the sources use a file timestamp or user defaults symbol and the manifest lacks those reasons; packages such as Diagnostics ship their own manifests.

### File paths

- File system paths come from `URL.path(percentEncoded: false)`. `path()` percent-encodes spaces and umlauts, so `FileManager` and SQLite look for a file that does not exist.

### Package.resolved and macros

- `RoommateAlbertKit/Package.resolved` is committed as the app project resolves it: with the `inspector` pin and the app's `originHash`. After a package build, run `git checkout -- RoommateAlbertKit/Package.resolved`, and never commit the version `swift build` writes. A change to `Package.swift` or to the app's packages gets a fresh resolve through the app project, committed with the change.
- A new macro package gets its `packageIdentity targetName` line in that script. The script is `App/ci_scripts/ci_post_clone.sh`.

### Git flow

- Git flow: `develop` integrates, `main` releases, work happens on `feature/*`.
