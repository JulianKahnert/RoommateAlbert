@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import LegacyImport
import Models
import SQLiteData
import Testing

extension AppUISuite {
    @MainActor
    @Suite struct SettingsFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func showsThePhotoAccess() async {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .limited }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.limited)
            }
            #expect([store.state.version, store.state.build] == ["2.0.0", "7"])
        }

        @Test func anUnreadableLibraryIsUnavailable() async {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { throw NotImplemented("PhotoLibraryClient.photoKit.authorizationStatus") }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.failure) {
                $0.access = .unavailable
            }
        }

        @Test func theImportAreaIsPushedAndPoppedByState() async {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            }

            await store.send(.binding(.set(\.path, [.legacyImport]))) {
                $0.path = [.legacyImport]
            }
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
        }

        @Test func theExportScreenIsPushedAndPoppedByState() async {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            }

            await store.send(.binding(.set(\.path, [.export]))) {
                $0.path = [.export]
            }
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
        }

        @Test func aCSVExportKeepsRunningWhenTheUserGoesBack() async {
            let csv = URL(filePath: "/tmp/RoommateAlbert 2026-10-19.csv")
            let exportFinished = AsyncStream.makeStream(of: Void.self)
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.path = [.export]
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[BackupClient.self].exportCSV = {
                    for await _ in exportFinished.stream {}
                    return csv
                }
            }

            await store.send(.backup(.exportCSVButtonTapped)) {
                $0.backup.isExportingCSV = true
            }
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
            exportFinished.continuation.finish()
            await store.receive(\.backup.exportCSVResponse.success) {
                $0.backup.isExportingCSV = false
                $0.backup.fileToMove = .csv(csv)
                $0.backup.isFileMoverPresented = true
            }
        }

        @Test func anImportKeepsRunningWhenTheUserGoesBack() async {
            let picked = URL(filePath: "/Files/RoommateAlbert.csv")
            let report = ImportReport(readings: ImportReport.Counts(inserted: 3))
            let importFinished = AsyncStream.makeStream(of: Void.self)
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.path = [.legacyImport]
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[LegacyImporter.self].importFile = { _ in
                    for await _ in importFinished.stream {}
                    return report
                }
                $0[BackupClient.self].createImportBackup = { URL(filePath: "/Container/Documents/Backups/RoommateAlbert 2026-10-05 07-26.sqlite") }
            }

            await store.send(.legacyImport(.fileImporterCompleted(.success(picked)))) {
                $0.legacyImport.importing = .file
                $0.legacyImport.pendingImport = LegacyImportFeature.PendingImport(url: picked, onlyTariffs: false)
            }
            await store.receive(\.legacyImport.backupCreated.success) {
                $0.legacyImport.pendingImport = nil
            }
            await store.send(.binding(.set(\.path, []))) {
                $0.path = []
            }
            importFinished.continuation.finish()
            await store.receive(\.legacyImport.importResponse) {
                $0.legacyImport.importing = nil
                $0.legacyImport.$importRevision.withLock { $0 = LegacyImportRevision.current }
                $0.legacyImport.destination = .report(
                    LegacyImportReportFeature.State(report: report, importBackup: URL(filePath: "/Container/Documents/Backups/RoommateAlbert 2026-10-05 07-26.sqlite"))
                )
            }
        }

        @Test func contactSupportOpensTheMailWithTheReport() async {
            let report = SupportReport(data: Data("<html/>".utf8), mimeType: "text/html", fileName: "Diagnostics-Report.html")
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            } withDependencies: {
                $0[SupportClient.self].canSendMail = { true }
                $0[SupportClient.self].report = { report }
            }

            await store.send(.contactSupportButtonTapped) {
                $0.isPreparingSupportReport = true
            }
            await store.receive(\.supportMailReady) {
                $0.isPreparingSupportReport = false
                $0.destination = .mail(report)
            }
            await store.send(.mailComposerFinished(failure: nil)) {
                $0.destination = nil
            }
        }

        @Test func withoutAMailAccountTheReportIsShared() async throws {
            let report = SupportReport(data: Data("<html/>".utf8), mimeType: "text/html", fileName: "Diagnostics-Report.html")
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            } withDependencies: {
                $0[SupportClient.self].canSendMail = { false }
                $0[SupportClient.self].report = { report }
            }
            let file = URL.temporaryDirectory.appending(path: "Diagnostics-Report.html")

            await store.send(.contactSupportButtonTapped) {
                $0.isPreparingSupportReport = true
            }
            await store.receive(\.supportReportSaved) {
                $0.isPreparingSupportReport = false
                $0.destination = .share(SharedFile(url: file))
            }
            #expect(try Data(contentsOf: file) == report.data)
            await store.send(.shareSheetDismissed) {
                $0.destination = nil
            }
        }

        @Test func aSecondTapWhileTheReportIsBuiltStartsNoSecondReport() async {
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.isPreparingSupportReport = true
            let store = TestStore(initialState: state) {
                SettingsFeature()
            }

            await store.send(.contactSupportButtonTapped)
        }

        @Test func aFailingReportShowsAnAlert() async {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            } withDependencies: {
                $0[SupportClient.self].report = { throw NotImplemented("report") }
            }

            await store.send(.contactSupportButtonTapped) {
                $0.isPreparingSupportReport = true
            }
            await store.receive(\.supportReportFailed) {
                $0.isPreparingSupportReport = false
                $0.destination = .alert(.supportReportFailed(NotImplemented("report")))
            }
        }

        @Test func aComposerErrorShowsAnAlert() async {
            let report = SupportReport(data: Data(), mimeType: "text/html", fileName: "Diagnostics-Report.html")
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.destination = .mail(report)
            let store = TestStore(initialState: state) {
                SettingsFeature()
            }

            await store.send(.mailComposerFinished(failure: NotImplemented("send"))) {
                $0.destination = .alert(.supportMailFailed(NotImplemented("send")))
            }
        }

        @Test func deleteAllDataAsksFirst() async throws {
            let store = TestStore(initialState: SettingsFeature.State(version: "2.0.0", build: "7")) {
                SettingsFeature()
            }

            await store.send(.deleteAllDataButtonTapped) {
                $0.destination = .confirmDeleteAllData(.deleteAllData)
            }
            await store.send(.destination(.dismiss)) {
                $0.destination = nil
            }
            let meters = try await database.read { try Meter.count().fetchOne($0) }
            #expect(meters == 2)
        }

        @Test func deleteAllDataDeletesICloudFirstThenEverythingHere() async throws {
            let metersAtCloudDeletion = LockIsolated<Int?>(nil)
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.destination = .confirmDeleteAllData(.deleteAllData)
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .available }
                $0[CloudSyncClient.self].deleteCloudData = { [database] in
                    let meters = try await database.read { try Meter.count().fetchOne($0) }
                    metersAtCloudDeletion.setValue(meters)
                }
            }

            await store.send(.destination(.presented(.confirmDeleteAllData(.delete)))) {
                $0.destination = nil
                $0.isDeletingAllData = true
            }
            await store.receive(\.allDataDeleted) {
                $0.isDeletingAllData = false
                $0.destination = .alert(.allDataDeleted(inCloud: true))
            }
            #expect(metersAtCloudDeletion.value == 2)
            let counts = try await database.read { try $0.rowCounts() }
            #expect(counts.filter { $0.value != 0 }.isEmpty)
        }

        @Test(arguments: [CloudAccountStatus.noAccount, .restricted, .syncUnavailable])
        func withoutICloudInReachDeleteAllDataDeletesWhatIsHere(status: CloudAccountStatus) async throws {
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.destination = .confirmDeleteAllData(.deleteAllData)
            // `deleteCloudData` stays unimplemented: a call fails the test.
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { status }
            }

            await store.send(.destination(.presented(.confirmDeleteAllData(.delete)))) {
                $0.destination = nil
                $0.isDeletingAllData = true
            }
            await store.receive(\.allDataDeleted) {
                $0.isDeletingAllData = false
                $0.destination = .alert(.allDataDeleted(inCloud: false))
            }
            let meters = try await database.read { try Meter.count().fetchOne($0) }
            #expect(meters == 0)
        }

        @Test(arguments: [CloudAccountStatus.temporarilyUnavailable, .couldNotDetermine])
        func anUnreachableICloudDeletesNothing(status: CloudAccountStatus) async throws {
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.destination = .confirmDeleteAllData(.deleteAllData)
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { status }
            }

            await store.send(.destination(.presented(.confirmDeleteAllData(.delete)))) {
                $0.destination = nil
                $0.isDeletingAllData = true
            }
            await store.receive(\.deletingAllDataFailed) {
                $0.isDeletingAllData = false
                $0.destination = .alert(.deletingAllDataFailed(ICloudUnreachable()))
            }
            let meters = try await database.read { try Meter.count().fetchOne($0) }
            #expect(meters == 2)
        }

        @Test func aFailedICloudDeletionKeepsEverythingHere() async throws {
            var state = SettingsFeature.State(version: "2.0.0", build: "7")
            state.destination = .confirmDeleteAllData(.deleteAllData)
            let store = TestStore(initialState: state) {
                SettingsFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .available }
                $0[CloudSyncClient.self].deleteCloudData = { throw NotImplemented("deleteCloudData") }
            }

            await store.send(.destination(.presented(.confirmDeleteAllData(.delete)))) {
                $0.destination = nil
                $0.isDeletingAllData = true
            }
            await store.receive(\.deletingAllDataFailed) {
                $0.isDeletingAllData = false
                $0.destination = .alert(.deletingAllDataFailed(NotImplemented("deleteCloudData")))
            }
            let meters = try await database.read { try Meter.count().fetchOne($0) }
            #expect(meters == 2)
        }
    }
}
