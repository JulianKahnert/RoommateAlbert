@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import LegacyImport
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// `LegacyImporter` stays unimplemented unless a test overrides it, so a banner that looks for the
    /// previous version's data when it has no reason to fails the test.
    @MainActor
    @Suite struct ReimportBannerTests {
        @Dependency(\.defaultDatabase) var database

        nonisolated static let previousVersion = PreviousVersionData(
            store: PreviousVersionData.Store(url: URL(filePath: "/Container/Library/Application Support/private.sqlite"), modifiedAt: .utc(2025, 7, 9, hour: 7), size: 4_096)
        )
        nonisolated static let backupFile = URL(filePath: "/Container/Documents/Backups/RoommateAlbert 2026-10-18 07-26.sqlite")
        nonisolated static let pickedFile = URL(filePath: "/Files/RoommateAlbert.csv")

        @Test(arguments: [nil, 1] as [Int?])
        func showsAfterAnImportOfAnEarlierRevisionWhileThePreviousVersionsDataIsHere(revision: Int?) async throws {
            try insertImportedReading()
            @Shared(.legacyImportRevision) var stored
            $stored.withLock { $0 = revision }
            let store = TestStore(initialState: ReimportBannerFeature.State()) {
                ReimportBannerFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { Self.previousVersion }
            }

            #expect(!store.state.isVisible)
            await store.send(.task)
            await store.receive(\.previousVersionChecked) {
                $0.previousVersionFound = true
            }
            #expect(store.state.isVisible)
        }

        @Test func staysHiddenAtTheCurrentRevision() async throws {
            try insertImportedReading()
            @Shared(.legacyImportRevision) var stored
            $stored.withLock { $0 = LegacyImportRevision.current }
            var state = ReimportBannerFeature.State()
            state.previousVersionFound = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            }

            #expect(!store.state.isVisible)
            // Nothing to ask, so nothing to look for: `previousVersionData` stays unimplemented.
            await store.send(.task)
        }

        @Test func staysHiddenWithoutThePreviousVersionsData() async throws {
            try insertImportedReading()
            let store = TestStore(initialState: ReimportBannerFeature.State()) {
                ReimportBannerFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { PreviousVersionData() }
            }

            await store.send(.task)
            await store.receive(\.previousVersionChecked)
            #expect(!store.state.isVisible)
        }

        @Test func staysHiddenWithoutImportedReadingsAndOnlyAsksTheFirstImportQuestion() async {
            // The seed's readings were entered by hand or confirmed from photos. Only the first form's
            // question is asked: `previousVersionData` stays unimplemented.
            var state = ReimportBannerFeature.State()
            state.previousVersionFound = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionHasReadings = { false }
            }

            #expect(!store.state.isVisible)
            await store.send(.task) {
                $0.hasCheckedForFirstImport = true
            }
            await store.receive(\.previousVersionReadingsChecked)
            #expect(!store.state.isVisible)
        }

        @Test func firstImportShowsWithoutAnImportWhenThePreviousVersionHasReadings() async {
            let store = TestStore(initialState: ReimportBannerFeature.State()) {
                ReimportBannerFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionHasReadings = { true }
            }

            #expect(store.state.form == nil)
            await store.send(.task) {
                $0.hasCheckedForFirstImport = true
            }
            await store.receive(\.previousVersionReadingsChecked) {
                $0.previousVersionHasReadings = true
            }
            #expect(store.state.form == .firstImport)
        }

        @Test func firstImportSearchesAtMostOncePerLaunch() async {
            let searches = LockIsolated(0)
            let store = TestStore(initialState: ReimportBannerFeature.State()) {
                ReimportBannerFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionHasReadings = {
                    searches.withValue { $0 += 1 }
                    return false
                }
            }

            await store.send(.task) {
                $0.hasCheckedForFirstImport = true
            }
            await store.receive(\.previousVersionReadingsChecked)
            // The meters tab appears again: nothing is looked for.
            await store.send(.task)
            await store.send(.task)
            #expect(searches.value == 1)
        }

        @Test func firstImportStaysHiddenAfterAnImport() async {
            @Shared(.legacyImportRevision) var stored
            $stored.withLock { $0 = LegacyImportRevision.current }
            var state = ReimportBannerFeature.State()
            state.previousVersionHasReadings = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            }

            #expect(store.state.form == nil)
            // Nothing to ask: neither search is implemented.
            await store.send(.task)
        }

        @Test func firstImportStaysHiddenOnceTheUserHidIt() async {
            @Shared(.firstImportBannerDismissed) var dismissed
            $dismissed.withLock { $0 = true }
            var state = ReimportBannerFeature.State()
            state.previousVersionHasReadings = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            }

            #expect(store.state.form == nil)
            await store.send(.task)
        }

        @Test func hidingTheFirstImportFormKeepsItHiddenAndLeavesTheReimportHintAlone() async {
            var state = ReimportBannerFeature.State()
            state.previousVersionHasReadings = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            }
            #expect(store.state.form == .firstImport)

            await store.send(.hideButtonTapped) {
                $0.$isFirstImportDismissed.withLock { $0 = true }
            }
            #expect(!store.state.isVisible)
            #expect(store.state.dismissedRevision == nil)
            #expect(store.state.importRevision == nil)
        }

        @Test func firstImportOpensTheImportAreaAndASuccessfulImportHidesIt() async {
            var state = AppFeature.State()
            state.intro = nil
            state.meters.reimportBanner.previousVersionHasReadings = true
            let store = TestStore(initialState: state) {
                AppFeature()
            }
            #expect(store.state.meters.reimportBanner.form == .firstImport)

            await store.send(\.meters.reimportBanner.importButtonTapped)
            await store.receive(\.meters.reimportBanner.delegate.importAreaRequested) {
                $0.selectedTab = .settings
                $0.settings.path = [.legacyImport]
            }
            let report = ImportReport(meters: ImportReport.Counts(inserted: 1), readings: ImportReport.Counts(inserted: 12))
            await store.send(\.settings.legacyImport.importResponse, (.success(report), onlyTariffs: false, importBackup: Self.backupFile)) {
                $0.settings.legacyImport.$importRevision.withLock { $0 = LegacyImportRevision.current }
                $0.settings.legacyImport.destination = .report(LegacyImportReportFeature.State(report: report, importBackup: Self.backupFile))
            }
            #expect(!store.state.meters.reimportBanner.isVisible)
        }

        @Test func hidingItKeepsItHiddenWithoutCountingAsAnImport() async throws {
            try insertImportedReading()
            var state = ReimportBannerFeature.State()
            state.previousVersionFound = true
            let store = TestStore(initialState: state) {
                ReimportBannerFeature()
            }
            #expect(store.state.isVisible)

            await store.send(.hideButtonTapped) {
                $0.$dismissedRevision.withLock { $0 = LegacyImportRevision.current }
            }
            #expect(!store.state.isVisible)
            #expect(store.state.importRevision == nil)
            // The next launch has nothing to ask either.
            await store.send(.task)
        }

        @Test func importAgainOpensTheImportAreaAndASuccessfulImportHidesIt() async throws {
            try insertImportedReading()
            var state = AppFeature.State()
            state.intro = nil
            state.meters.reimportBanner.previousVersionFound = true
            let store = TestStore(initialState: state) {
                AppFeature()
            }
            #expect(store.state.meters.reimportBanner.isVisible)

            await store.send(\.meters.reimportBanner.importButtonTapped)
            await store.receive(\.meters.reimportBanner.delegate.importAreaRequested) {
                $0.selectedTab = .settings
                $0.settings.path = [.legacyImport]
            }
            // What the import area's database import, with its backup, ends with.
            let report = ImportReport(meters: ImportReport.Counts(skipped: 1), readings: ImportReport.Counts(inserted: 12, skipped: 30))
            await store.send(\.settings.legacyImport.importResponse, (.success(report), onlyTariffs: false, importBackup: Self.backupFile)) {
                $0.settings.legacyImport.$importRevision.withLock { $0 = LegacyImportRevision.current }
                $0.settings.legacyImport.destination = .report(LegacyImportReportFeature.State(report: report, importBackup: Self.backupFile))
            }
            #expect(!store.state.meters.reimportBanner.isVisible)
        }

        @Test func aFullImportOfAPickedFileHidesIt() async throws {
            let store = try importArea {
                $0[LegacyImporter.self].importFile = { _ in ImportReport(readings: ImportReport.Counts(inserted: 12)) }
            }

            await store.send(\.settings.legacyImport.fileImporterCompleted, .success(Self.pickedFile))
            await writeImportBackup(store)
            await store.receive(\.settings.legacyImport.importResponse)
            #expect(store.state.settings.legacyImport.importRevision == LegacyImportRevision.current)
            #expect(!store.state.meters.reimportBanner.isVisible)
        }

        @Test func aTariffsOnlyImportLeavesItShowing() async throws {
            let store = try importArea {
                // `importFile` stays unimplemented: a full import would fail the test.
                $0[LegacyImporter.self].importTariffs = { _ in ImportReport(tariffs: ImportReport.Counts(inserted: 2)) }
            }

            await store.send(\.settings.legacyImport.binding.onlyTariffs, true)
            await store.send(\.settings.legacyImport.fileImporterCompleted, .success(Self.pickedFile))
            await writeImportBackup(store)
            await store.receive(\.settings.legacyImport.importResponse)
            #expect(store.state.settings.legacyImport.importRevision == nil)
            #expect(store.state.meters.reimportBanner.isVisible)
        }

        @Test func aFailedImportLeavesItShowing() async throws {
            let store = try importArea {
                $0[LegacyImporter.self].importFile = { url in throw LegacyImportError.unsupportedFormat(path: url.path()) }
            }

            await store.send(\.settings.legacyImport.fileImporterCompleted, .success(Self.pickedFile))
            await writeImportBackup(store)
            await store.receive(\.settings.legacyImport.importResponse)
            #expect(store.state.settings.legacyImport.importRevision == nil)
            #expect(store.state.meters.reimportBanner.isVisible)
        }

        @Test func cancellingTheConfirmationLeavesItShowing() async throws {
            let store = try importArea()

            await store.send(\.settings.legacyImport.databaseImportButtonTapped)
            await store.send(.settings(.legacyImport(.destination(.presented(.alert(.importCancelled(.database)))))))
            #expect(store.state.settings.legacyImport.importRevision == nil)
            #expect(store.state.meters.reimportBanner.isVisible)
        }

        @Test func aBackupThatCannotBeWrittenLeavesItShowing() async throws {
            // `importFile` stays unimplemented: an import would fail the test.
            let store = try importArea {
                $0[BackupClient.self].createImportBackup = { throw CocoaError(.fileWriteOutOfSpace) }
            }

            await store.send(\.settings.legacyImport.databaseImportButtonTapped)
            await store.send(.settings(.legacyImport(.destination(.presented(.alert(.importConfirmed(.database)))))))
            await store.receive(\.settings.legacyImport.backupCreated.failure)
            #expect(store.state.settings.legacyImport.importing == nil)
            #expect(store.state.settings.legacyImport.importRevision == nil)
            #expect(store.state.meters.reimportBanner.isVisible)
        }

        /// The app with the banner shown and the import area open on the previous version's data;
        /// non-exhaustive, because these tests ask only what an import run leaves of the banner.
        private func importArea(
            _ updateDependencies: (inout DependencyValues) -> Void = { _ in }
        ) throws -> TestStoreOf<AppFeature> {
            try insertImportedReading()
            var state = AppFeature.State()
            state.intro = nil
            state.meters.reimportBanner.previousVersionFound = true
            state.selectedTab = .settings
            state.settings.path = [.legacyImport]
            state.settings.legacyImport.previousVersion = Self.previousVersion
            let store = TestStore(initialState: state) {
                AppFeature()
            } withDependencies: {
                $0[BackupClient.self].createImportBackup = { Self.backupFile }
                updateDependencies(&$0)
            }
            store.exhaustivity = .off
            #expect(store.state.meters.reimportBanner.isVisible)
            return store
        }

        /// The Import Backup every import writes first.
        private func writeImportBackup(_ store: TestStoreOf<AppFeature>) async {
            await store.receive(\.settings.legacyImport.backupCreated.success)
        }

        private func insertImportedReading() throws {
            try database.write { db in
                try Reading.insert {
                    Reading(id: UUID(-20), registerID: UUID(-3), deviceID: UUID(-2), value: 99_000, readAt: .utc(2024, 12, 1), source: .import)
                }
                .execute(db)
            }
        }
    }
}
