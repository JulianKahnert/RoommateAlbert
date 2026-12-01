@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import LegacyImport
import Models
import SQLiteData
import Testing
import TestSupport

/// The Import Backup `BackupClient.createImportBackup` writes before every import in these tests.
private let backupBeforeImport = URL(filePath: "/Container/Documents/Backups/RoommateAlbert 2026-10-05 07-26.sqlite")

extension AppUISuite {
    /// `LegacyImporter` stays unimplemented unless a test overrides an endpoint, so an import that
    /// starts without a tap fails the test.
    @MainActor
    @Suite(.dependencies { $0[BackupClient.self].createImportBackup = { backupBeforeImport } })
    struct LegacyImportFeatureTests {
        @Dependency(\.defaultDatabase) var database

        nonisolated static let backupFile = backupBeforeImport
        nonisolated static let database = URL(filePath: "/Container/Library/Application Support/private.sqlite")
        nonisolated static let newestBackup = URL(filePath: "/Container/Documents/RoommateAlbertBackups/2025-07-09T06-00-00Z.json")
        nonisolated static let previousVersion = PreviousVersionData(
            store: PreviousVersionData.Store(url: database, modifiedAt: .utc(2025, 7, 9, hour: 7), size: 4_096),
            automaticBackups: [
                PreviousVersionData.AutomaticBackup(url: newestBackup, createdAt: .utc(2025, 7, 9, hour: 6)),
                PreviousVersionData.AutomaticBackup(url: URL(filePath: "/Container/Documents/RoommateAlbertBackups/2025-07-08T06-00-00Z.json"), createdAt: .utc(2025, 7, 8, hour: 6))
            ]
        )
        nonisolated static let pickedFile = URL(filePath: "/Files/RoommateAlbert.csv")
        nonisolated static let report = ImportReport(
            meters: ImportReport.Counts(inserted: 2),
            readings: ImportReport.Counts(inserted: 40, skipped: 3),
            meterReferences: ImportReport.Counts(inserted: 5),
            skippedReferences: [ImportReport.SkippedReference(legacyID: UUID(9), reason: .unreadableImage)],
            tariffs: ImportReport.Counts(inserted: 1)
        )

        static func found(_ previousVersion: PreviousVersionData = Self.previousVersion) -> LegacyImportFeature.State {
            var state = LegacyImportFeature.State()
            state.previousVersion = previousVersion
            return state
        }

        @Test func looksForWhatThePreviousVersionLeft() async {
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { Self.previousVersion }
            }

            await store.send(.task)
            await store.receive(\.previousVersionLoaded) {
                $0.previousVersion = Self.previousVersion
                // Neither file exists here, so neither row knows its size.
                $0.shareableBackups = Self.previousVersion.automaticBackups.map { ShareableBackup(url: $0.url, createdAt: $0.createdAt, size: nil) }
            }
        }

        @Test func listsEveryAutomaticBackupToShareWithItsSize() async throws {
            let folder = try Self.backupFolder(["2025-07-09T06-00-00Z.json": #"{"datapoints":[]}"#, "2025-07-08T06-00-00Z.json": "[]"])
            let previousVersion = PreviousVersionData(
                automaticBackups: [
                    PreviousVersionData.AutomaticBackup(url: folder.appending(path: "2025-07-09T06-00-00Z.json"), createdAt: .utc(2025, 7, 9, hour: 6)),
                    PreviousVersionData.AutomaticBackup(url: folder.appending(path: "2025-07-08T06-00-00Z.json"), createdAt: .utc(2025, 7, 8, hour: 6))
                ]
            )
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { previousVersion }
            }

            await store.send(.task)
            await store.receive(\.previousVersionLoaded) {
                $0.previousVersion = previousVersion
                $0.shareableBackups = [
                    ShareableBackup(url: folder.appending(path: "2025-07-09T06-00-00Z.json"), createdAt: .utc(2025, 7, 9, hour: 6), size: 17),
                    ShareableBackup(url: folder.appending(path: "2025-07-08T06-00-00Z.json"), createdAt: .utc(2025, 7, 8, hour: 6), size: 2)
                ]
            }
        }

        @Test func offersNoBackupToShareWhenThePreviousVersionLeftOnlyItsDatabase() async {
            let onlyDatabase = PreviousVersionData(store: Self.previousVersion.store)
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { onlyDatabase }
            }

            await store.send(.task)
            await store.receive(\.previousVersionLoaded) {
                $0.previousVersion = onlyDatabase
            }
            #expect(store.state.shareableBackups.isEmpty)
        }

        @Test func sharingABackupHandsOverACopyAndLeavesTheFileAsItIs() async throws {
            let folder = try Self.backupFolder(["2025-07-09T06-00-00Z.json": #"{"datapoints":[]}"#])
            let file = folder.appending(path: "2025-07-09T06-00-00Z.json")
            let before = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let backup = ShareableBackup(url: file, createdAt: .utc(2025, 7, 9, hour: 6), size: 17)
            let destination = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            let shared = try await backup.export(to: destination, contentType: .json)

            #expect(shared != file)
            #expect(shared.lastPathComponent == "2025-07-09T06-00-00Z.json")
            #expect(try Data(contentsOf: shared) == Data(#"{"datapoints":[]}"#.utf8))
            #expect(try Data(contentsOf: file) == Data(#"{"datapoints":[]}"#.utf8))
            let after = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            #expect(after.contentModificationDate == before.contentModificationDate)
            #expect(after.fileSize == before.fileSize)
        }

        /// A fresh folder holding `files`, by name, with their text as content.
        private static func backupFolder(_ files: [String: String]) throws -> URL {
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in files {
                try Data(text.utf8).write(to: folder.appending(path: name))
            }
            return folder
        }

        @Test func withoutDataOfThePreviousVersionNothingIsOffered() async {
            let store = TestStore(initialState: Self.found(PreviousVersionData())) {
                LegacyImportFeature()
            }

            await store.send(.databaseImportButtonTapped)
            await store.send(.automaticBackupImportButtonTapped)
        }

        @Test func importsTheDatabaseOnlyAfterTheUserConfirms() async {
            let store = TestStore(initialState: Self.found()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].importFile = { url in
                    #expect(url == Self.database)
                    return Self.report
                }
            }

            await store.send(.databaseImportButtonTapped) {
                $0.destination = .alert(.confirmDatabaseImport(onlyTariffs: false))
            }
            await store.send(.destination(.presented(.alert(.importConfirmed(.database))))) {
                $0.destination = nil
                $0.importing = .database
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.database, onlyTariffs: false)
            }
            await writeImportBackup(store, recordsRevision: true)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .report(LegacyImportReportFeature.State(report: Self.report, importBackup: Self.backupFile))
            }
            await store.send(.destination(.presented(.report(.doneButtonTapped))))
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }
        }

        @Test func importsTheNewestAutomaticBackupAfterTheUserConfirms() async {
            let store = TestStore(initialState: Self.found()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].importFile = { url in
                    #expect(url == Self.newestBackup)
                    return Self.report
                }
            }

            await store.send(.automaticBackupImportButtonTapped) {
                $0.destination = .alert(.confirmAutomaticBackupImport(onlyTariffs: false))
            }
            await store.send(.destination(.presented(.alert(.importConfirmed(.automaticBackup))))) {
                $0.destination = nil
                $0.importing = .automaticBackup
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.newestBackup, onlyTariffs: false)
            }
            await writeImportBackup(store, recordsRevision: true)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .report(LegacyImportReportFeature.State(report: Self.report, importBackup: Self.backupFile))
            }
        }

        @Test(arguments: [LegacyImportFeature.Origin.database, .automaticBackup])
        func cancellingTheConfirmationImportsNothing(origin: LegacyImportFeature.Origin) async {
            let store = TestStore(initialState: Self.found()) {
                LegacyImportFeature()
            }

            await store.send(origin == .database ? .databaseImportButtonTapped : .automaticBackupImportButtonTapped) {
                $0.destination = .alert(origin == .database ? .confirmDatabaseImport(onlyTariffs: false) : .confirmAutomaticBackupImport(onlyTariffs: false))
            }
            await store.send(.destination(.presented(.alert(.importCancelled(origin))))) {
                $0.destination = nil
            }
        }

        @Test func importsTheFileTheUserPicked() async {
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].importFile = { url in
                    #expect(url == Self.pickedFile)
                    return Self.report
                }
            }

            await store.send(.fileImportButtonTapped) {
                $0.isFileImporterPresented = true
            }
            await store.send(.binding(.set(\.isFileImporterPresented, false))) {
                $0.isFileImporterPresented = false
            }
            await store.send(.fileImporterCompleted(.success(Self.pickedFile))) {
                $0.importing = .file
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.pickedFile, onlyTariffs: false)
            }
            await writeImportBackup(store, recordsRevision: true)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .report(LegacyImportReportFeature.State(report: Self.report, importBackup: Self.backupFile))
            }
        }

        @Test func aFailedImportSaysWhatWentWrong() async {
            let error = LegacyImportError.unsupportedFormat(path: "/Files/notes.txt")
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].importFile = { _ in throw error }
            }

            await store.send(.fileImporterCompleted(.success(URL(filePath: "/Files/notes.txt")))) {
                $0.importing = .file
                $0.pendingImport = LegacyImportFeature.PendingImport(url: URL(filePath: "/Files/notes.txt"), onlyTariffs: false)
            }
            await writeImportBackup(store)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .alert(.importFailed(error))
            }
            #expect(store.state.importRevision == nil)
        }

        @Test func aFailingFilePickerSaysWhatWentWrong() async {
            let error = CocoaError(.fileReadNoPermission)
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            }

            await store.send(.fileImporterCompleted(.failure(error))) {
                $0.destination = .alert(.importFailed(error))
            }
        }

        @Test func theFailureMessageIsLocalizedTextInsteadOfTheErrorDescription() {
            let alert = AlertState<LegacyImportFeature.Action.Alert>.importFailed(LegacyImportError.malformedCSVLine(number: 7, line: "x"))

            #expect(alert.message.map { String(state: $0) } == "Line 7 of the CSV file cannot be read.")
        }

        @Test func aLoneMetersOrTariffsFileSaysWhatToChooseInstead() {
            let alert = AlertState<LegacyImportFeature.Action.Alert>.importFailed(LegacyImportError.partOfFolderExport(path: "/Files/RoommateAlbert-meters.json"))

            #expect(
                alert.message.map { String(state: $0) }
                    == "This file holds only the meters or tariffs of an export. Choose the whole export folder, the file RoommateAlbert-datapoints.json in it, or a backup."
            )
        }

        @Test func aDatabaseWithoutThePreviousVersionsTablesPointsToTheBackupImport() {
            // What the Core Data reader throws for a backup of this version.
            let error = DatabaseError(resultCode: .SQLITE_ERROR, message: "no such table: ZDBDATAPOINT")
            let alert = AlertState<LegacyImportFeature.Action.Alert>.importFailed(error)

            #expect(
                alert.message.map { String(state: $0) }
                    == "This database is not from the previous version. A backup of this version is imported with “Import Backup”."
            )
        }

        @Test(
            .enabled(
                if: Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings") == nil,
                "SwiftPM without Swift Build (Xcode 26) copies the string catalog uncompiled, so the bundle has no translations"
            ),
            arguments: [("en", "Import"), ("de", "Import")]
        )
        func theImportAreaIsCalledImportInEveryLanguage(language: String, title: String) throws {
            let localization = try #require(Bundle.module.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))

            #expect(localization.localizedString(forKey: "Import Area", value: nil, table: nil) == title)
        }

        @Test func withOnlyTariffsOnEveryImportAddsOnlyTheTariffs() async {
            let tariffsOnly = ImportReport(tariffs: ImportReport.Counts(inserted: 2))
            let store = TestStore(initialState: Self.found()) {
                LegacyImportFeature()
            } withDependencies: {
                // `importFile` stays unimplemented: a full import would fail the test.
                $0[LegacyImporter.self].importTariffs = { _ in tariffsOnly }
            }

            await store.send(.binding(.set(\.onlyTariffs, true))) {
                $0.onlyTariffs = true
            }
            await store.send(.databaseImportButtonTapped) {
                $0.destination = .alert(.confirmDatabaseImport(onlyTariffs: true))
            }
            await store.send(.destination(.presented(.alert(.importConfirmed(.database))))) {
                $0.destination = nil
                $0.importing = .database
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.database, onlyTariffs: true)
            }
            await writeImportBackup(store)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .report(LegacyImportReportFeature.State(report: tariffsOnly, importBackup: Self.backupFile))
            }
            await store.send(.destination(.dismiss)) {
                $0.destination = nil
            }
            await store.send(.automaticBackupImportButtonTapped) {
                $0.destination = .alert(.confirmAutomaticBackupImport(onlyTariffs: true))
            }
            await store.send(.destination(.presented(.alert(.importCancelled(.automaticBackup))))) {
                $0.destination = nil
            }
            await store.send(.fileImporterCompleted(.success(Self.pickedFile))) {
                $0.importing = .file
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.pickedFile, onlyTariffs: true)
            }
            await writeImportBackup(store)
            await store.receive(\.importResponse) {
                $0.importing = nil
                $0.destination = .report(LegacyImportReportFeature.State(report: tariffsOnly, importBackup: Self.backupFile))
            }
            // Only a full import adds the readings an earlier revision left out.
            #expect(store.state.importRevision == nil)
        }

        @Test func theConfirmationSaysWhenOnlyTariffsAreAdded() {
            let database = AlertState<LegacyImportFeature.Action.Alert>.confirmDatabaseImport(onlyTariffs: true)
            let backup = AlertState<LegacyImportFeature.Action.Alert>.confirmAutomaticBackupImport(onlyTariffs: true)

            #expect(database.message.map { String(state: $0) }?.hasPrefix("Only the tariffs of the previous version") == true)
            #expect(backup.message.map { String(state: $0) }?.hasPrefix("Only the tariffs of the newest automatic backup") == true)
            #expect(database != .confirmDatabaseImport(onlyTariffs: false))
        }

        @Test func aRunningImportBlocksAnotherOne() async {
            var state = Self.found()
            state.importing = .file
            let store = TestStore(initialState: state) {
                LegacyImportFeature()
            }

            await store.send(.databaseImportButtonTapped)
            await store.send(.automaticBackupImportButtonTapped)
            await store.send(.fileImportButtonTapped)
            await store.send(.fileImporterCompleted(.success(Self.pickedFile)))
        }

        /// The Import Backup every import writes first; the import starts right after it, with no dialog.
        ///
        /// A full import that succeeds records the revision while this action is asserted, because the
        /// import ran already and `@Shared` state is compared as it is now.
        private func writeImportBackup(_ store: TestStoreOf<LegacyImportFeature>, recordsRevision: Bool = false) async {
            await store.receive(\.backupCreated.success) {
                $0.pendingImport = nil
                if recordsRevision {
                    $0.$importRevision.withLock { $0 = LegacyImportRevision.current }
                }
            }
        }

        @Test func aBackupThatCannotBeWrittenStopsTheImport() async {
            let error = CocoaError(.fileWriteOutOfSpace)
            let store = TestStore(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[BackupClient.self].createImportBackup = { throw error }
            }

            await store.send(.fileImporterCompleted(.success(Self.pickedFile))) {
                $0.importing = .file
                $0.pendingImport = LegacyImportFeature.PendingImport(url: Self.pickedFile, onlyTariffs: false)
            }
            await store.receive(\.backupCreated.failure) {
                $0.importing = nil
                $0.pendingImport = nil
                $0.destination = .alert(.backupBeforeImportFailed(error))
            }
        }

        // MARK: Possible meter replacements

        @Test func tappingAPossibleReplacementOpensTheSheetWithItsReadingAsTheNewMetersFirst() async throws {
            try await database.write { db in try db.seed { Self.fallingReading } }
            let store = TestStore(initialState: LegacyImportReportFeature.State(report: ImportReport(possibleDeviceSwaps: [Self.possibleReplacement]))) {
                LegacyImportReportFeature()
            }

            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 4, 1))
            prefill.installation = [UUID(-1): 500]
            let expected = try MeterSwapFeature.State.seededElectricity(prefill)
            await store.receive(\.replacementLoaded) {
                $0.replacement = expected
            }
            await store.send(\.replacement.saveButtonTapped) {
                $0.replacement?.isSaving = true
            }
            await store.receive(\.replacement.dismiss) {
                $0.replacement = nil
            }

            let reading = try await database.read { db in try Reading.find(UUID(-20)).fetchOne(db) }
            let newDevice = try await database.read { db in try MeterDevice.where { $0.meterID.eq(UUID(-1)) && $0.removedAt.is(nil) }.fetchOne(db) }
            #expect(newDevice?.installedAt == .utc(2025, 4, 1))
            #expect(reading?.deviceID == newDevice?.id)
            #expect(newDevice?.id != UUID(-1))
        }

        @Test func aPossibleReplacementKeepsEveryRegistersReadingAtItsInstantAsTheNewMetersFirst() async throws {
            // NT fell at the same instant; a value of 0 typed over it would lose it.
            try await database.write { db in
                try db.seed {
                    Self.fallingReading
                    Reading(id: UUID(-21), registerID: UUID(-2), deviceID: UUID(-1), value: 50, readAt: .utc(2025, 4, 1), source: .import)
                }
            }
            let store = TestStore(initialState: LegacyImportReportFeature.State(report: ImportReport(possibleDeviceSwaps: [Self.possibleReplacement]))) {
                LegacyImportReportFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            await store.receive(\.replacementLoaded)

            #expect(store.state.replacement?.prefill.installation == [UUID(-1): 500, UUID(-2): 50])
        }

        @Test func aSecondTapOnAPossibleReplacementKeepsTheSheetTheFirstOpened() async throws {
            try await database.write { db in try db.seed { Self.fallingReading } }
            let store = TestStore(initialState: LegacyImportReportFeature.State(report: ImportReport(possibleDeviceSwaps: [Self.possibleReplacement]))) {
                LegacyImportReportFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            await store.receive(\.replacementLoaded)
            await store.send(\.replacement.binding.serialNumber, "TYPED")

            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            await store.receive(\.replacementLoaded)

            #expect(store.state.replacement?.serialNumber == "TYPED")
        }

        @Test func aPossibleReplacementWhoseReadingWasDeletedOpensTheSheetAtItsDate() async {
            let store = TestStore(initialState: LegacyImportReportFeature.State(report: ImportReport(possibleDeviceSwaps: [Self.possibleReplacement]))) {
                LegacyImportReportFeature()
            }

            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            await store.receive(\.replacementLoaded) {
                $0.replacement = try .seededElectricity(MeterSwapFeature.Prefill(date: .utc(2025, 4, 1)))
            }
        }

        @Test func aPossibleReplacementOfADeletedMeterSaysItCannotBeOpened() async throws {
            try await database.write { db in try Meter.find(UUID(-1)).delete().execute(db) }
            let store = TestStore(initialState: LegacyImportReportFeature.State(report: ImportReport(possibleDeviceSwaps: [Self.possibleReplacement]))) {
                LegacyImportReportFeature()
            }

            await store.send(.possibleReplacementTapped(Self.possibleReplacement))
            await store.receive(\.replacementLoaded) {
                $0.alert = .replacementUnavailable(nil)
            }
        }

        /// An HT reading the import put on the seed's electricity device, below the one before it.
        nonisolated static let fallingReading = Reading(
            id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 500, readAt: .utc(2025, 4, 1), source: .import, legacyID: UUID(-30)
        )
        nonisolated static let possibleReplacement = ImportReport.PossibleDeviceSwap(
            meterID: UUID(-1),
            meterName: "Electricity",
            registerID: UUID(-1),
            registerName: "HT",
            unit: .wattHour,
            readingID: UUID(-20),
            legacyID: UUID(-30),
            readAt: .utc(2025, 4, 1),
            value: 500
        )
    }
}
