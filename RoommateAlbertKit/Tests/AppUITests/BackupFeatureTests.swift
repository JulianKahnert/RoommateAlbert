@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import Testing

extension AppUISuite {
    /// `BackupClient` stays unimplemented unless a test overrides an endpoint, so a backup or an
    /// import that starts without a tap fails the test.
    @MainActor
    @Suite struct BackupFeatureTests {
        nonisolated static let backup = URL(filePath: "/tmp/RoommateAlbert 2025-07-10.sqlite")
        nonisolated static let archive = URL(filePath: "/tmp/RoommateAlbert 2025-07-10.zip")
        nonisolated static let csv = URL(filePath: "/tmp/RoommateAlbert 2025-07-10.csv")
        nonisolated static let pickedFile = URL(filePath: "/Files/RoommateAlbert 2025-07-01.sqlite")
        nonisolated static let report = BackupReport(
            meters: BackupReport.Counts(inserted: 1, skipped: 2),
            readings: BackupReport.Counts(inserted: 40, skipped: 3),
            tariffs: BackupReport.Counts(inserted: 2)
        )

        @Test func writesABackupAndLetsTheUserChooseWhereItGoes() async {
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].create = { Self.backup }
            }

            await store.send(.createButtonTapped) {
                $0.isCreating = true
            }
            await store.receive(\.createResponse.success) {
                $0.isCreating = false
                $0.fileToMove = .backup(Self.backup)
                $0.isFileMoverPresented = true
            }
            await store.send(.binding(.set(\.isFileMoverPresented, false))) {
                $0.isFileMoverPresented = false
            }
            await store.send(.fileMoverCompleted(.success(URL(filePath: "/Files/RoommateAlbert 2025-07-10.sqlite")))) {
                $0.fileToMove = nil
            }
        }

        @Test func aFailedBackupSaysWhatWentWrong() async {
            let error = CocoaError(.fileWriteOutOfSpace)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].create = { throw error }
            }

            await store.send(.createButtonTapped) {
                $0.isCreating = true
            }
            await store.receive(\.createResponse.failure) {
                $0.isCreating = false
                $0.destination = .alert(.backupFailed(error))
            }
        }

        @Test func exportsTheArchiveAndLetsTheUserChooseWhereItGoes() async {
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportArchive = { Self.archive }
            }

            await store.send(.exportArchiveButtonTapped) {
                $0.isExporting = true
            }
            await store.receive(\.exportArchiveResponse.success) {
                $0.isExporting = false
                $0.fileToMove = .archive(Self.archive)
                $0.isFileMoverPresented = true
            }
            await store.send(.binding(.set(\.isFileMoverPresented, false))) {
                $0.isFileMoverPresented = false
            }
            await store.send(.fileMoverCompleted(.success(URL(filePath: "/Files/RoommateAlbert 2025-07-10.zip")))) {
                $0.fileToMove = nil
            }
        }

        @Test func aBackupThatCannotBeMovedSaysTheBackupFailed() async {
            let error = CocoaError(.fileWriteNoPermission)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].create = { Self.backup }
            }

            await store.send(.createButtonTapped) {
                $0.isCreating = true
            }
            await store.receive(\.createResponse.success) {
                $0.isCreating = false
                $0.fileToMove = .backup(Self.backup)
                $0.isFileMoverPresented = true
            }
            await store.send(.fileMoverCompleted(.failure(error))) {
                $0.destination = .alert(.backupFailed(error))
            }
        }

        @Test func anArchiveThatCannotBeMovedSaysTheExportFailed() async {
            let error = CocoaError(.fileWriteNoPermission)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportArchive = { Self.archive }
            }

            await store.send(.exportArchiveButtonTapped) {
                $0.isExporting = true
            }
            await store.receive(\.exportArchiveResponse.success) {
                $0.isExporting = false
                $0.fileToMove = .archive(Self.archive)
                $0.isFileMoverPresented = true
            }
            await store.send(.fileMoverCompleted(.failure(error))) {
                $0.destination = .alert(.exportFailed(error))
            }
        }

        @Test func aFailedExportSaysWhatWentWrong() async {
            let error = CocoaError(.fileWriteOutOfSpace)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportArchive = { throw error }
            }

            await store.send(.exportArchiveButtonTapped) {
                $0.isExporting = true
            }
            await store.receive(\.exportArchiveResponse.failure) {
                $0.isExporting = false
                $0.destination = .alert(.exportFailed(error))
            }
        }

        @Test func exportsTheCSVAndLetsTheUserChooseWhereItGoes() async {
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportCSV = { Self.csv }
            }

            await store.send(.exportCSVButtonTapped) {
                $0.isExportingCSV = true
            }
            await store.receive(\.exportCSVResponse.success) {
                $0.isExportingCSV = false
                $0.fileToMove = .csv(Self.csv)
                $0.isFileMoverPresented = true
            }
            await store.send(.binding(.set(\.isFileMoverPresented, false))) {
                $0.isFileMoverPresented = false
            }
            await store.send(.fileMoverCompleted(.success(URL(filePath: "/Files/RoommateAlbert 2025-07-10.csv")))) {
                $0.fileToMove = nil
            }
        }

        @Test func aCSVThatCannotBeMovedSaysTheExportFailed() async {
            let error = CocoaError(.fileWriteNoPermission)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportCSV = { Self.csv }
            }

            await store.send(.exportCSVButtonTapped) {
                $0.isExportingCSV = true
            }
            await store.receive(\.exportCSVResponse.success) {
                $0.isExportingCSV = false
                $0.fileToMove = .csv(Self.csv)
                $0.isFileMoverPresented = true
            }
            await store.send(.fileMoverCompleted(.failure(error))) {
                $0.destination = .alert(.exportFailed(error))
            }
        }

        @Test func aFailedCSVExportSaysWhatWentWrong() async {
            let error = CocoaError(.fileWriteOutOfSpace)
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].exportCSV = { throw error }
            }

            await store.send(.exportCSVButtonTapped) {
                $0.isExportingCSV = true
            }
            await store.receive(\.exportCSVResponse.failure) {
                $0.isExportingCSV = false
                $0.destination = .alert(.exportFailed(error))
            }
        }

        @Test func importsTheFileTheUserPicked() async {
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].importFile = { url in
                    #expect(url == Self.pickedFile)
                    return Self.report
                }
            }

            await store.send(.importButtonTapped) {
                $0.isFileImporterPresented = true
            }
            await store.send(.binding(.set(\.isFileImporterPresented, false))) {
                $0.isFileImporterPresented = false
            }
            await store.send(.fileImporterCompleted(.success(Self.pickedFile))) {
                $0.isImporting = true
            }
            await store.receive(\.importResponse.success) {
                $0.isImporting = false
                $0.destination = .report(BackupReportFeature.State(report: Self.report))
            }
            await store.send(.destination(.presented(.report(.doneButtonTapped))))
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }
        }

        @Test func aFailedImportSaysWhatWentWrong() async {
            let store = TestStore(initialState: BackupFeature.State()) {
                BackupFeature()
            } withDependencies: {
                $0[BackupClient.self].importFile = { _ in throw BackupError.notABackup }
            }

            await store.send(.fileImporterCompleted(.success(Self.pickedFile))) {
                $0.isImporting = true
            }
            await store.receive(\.importResponse.failure) {
                $0.isImporting = false
                $0.destination = .alert(.backupImportFailed(BackupError.notABackup))
            }
        }

        @Test(arguments: [
            (BackupError.notABackup, "This file is not a Roommate Albert backup."),
            (BackupError.createdByNewerVersion, "This backup comes from a newer version of Roommate Albert. Update the app, then import it again.")
        ])
        func theImportFailureNamesTheReason(error: BackupError, message: String) {
            let alert = AlertState<Never>.backupImportFailed(error)

            #expect(alert.message.map { String(state: $0) } == message)
        }

        @Test func aRunningBackupBlocksAnImportTheExportsAndAnotherBackup() async {
            var state = BackupFeature.State()
            state.isCreating = true
            let store = TestStore(initialState: state) {
                BackupFeature()
            }

            await store.send(.createButtonTapped)
            await store.send(.exportArchiveButtonTapped)
            await store.send(.exportCSVButtonTapped)
            await store.send(.importButtonTapped)
            await store.send(.fileImporterCompleted(.success(Self.pickedFile)))
        }

        @Test func aRunningImportBlocksABackupTheExportsAndAnotherImport() async {
            var state = BackupFeature.State()
            state.isImporting = true
            let store = TestStore(initialState: state) {
                BackupFeature()
            }

            await store.send(.createButtonTapped)
            await store.send(.exportArchiveButtonTapped)
            await store.send(.exportCSVButtonTapped)
            await store.send(.importButtonTapped)
            await store.send(.fileImporterCompleted(.success(Self.pickedFile)))
        }

        @Test func aRunningArchiveExportBlocksABackupAnImportAndTheExports() async {
            var state = BackupFeature.State()
            state.isExporting = true
            let store = TestStore(initialState: state) {
                BackupFeature()
            }

            await store.send(.createButtonTapped)
            await store.send(.exportArchiveButtonTapped)
            await store.send(.exportCSVButtonTapped)
            await store.send(.importButtonTapped)
            await store.send(.fileImporterCompleted(.success(Self.pickedFile)))
        }

        @Test func aRunningCSVExportBlocksABackupAnImportAndTheExports() async {
            var state = BackupFeature.State()
            state.isExportingCSV = true
            let store = TestStore(initialState: state) {
                BackupFeature()
            }

            await store.send(.createButtonTapped)
            await store.send(.exportArchiveButtonTapped)
            await store.send(.exportCSVButtonTapped)
            await store.send(.importButtonTapped)
            await store.send(.fileImporterCompleted(.success(Self.pickedFile)))
        }
    }
}
