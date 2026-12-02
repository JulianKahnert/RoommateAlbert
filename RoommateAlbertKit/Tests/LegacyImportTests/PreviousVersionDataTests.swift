import Foundation
@testable import LegacyImport
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct PreviousVersionDataTests {
        @Test func findsTheStoreWithItsDateAndTheSizeOfStoreAndLog() async throws {
            let container = try emptyFolder(named: "Application Support")
            let store = container.appending(path: "private.sqlite")
            try Data(count: 1_000).write(to: store)
            try Data(count: 24).write(to: URL(filePath: store.path(percentEncoded: false) + "-wal"))
            try setModificationDate(.utc(2024, 11, 3, hour: 7), of: store)
            try setModificationDate(.utc(2024, 11, 5, hour: 20), of: URL(filePath: store.path(percentEncoded: false) + "-wal"))

            let found = await LegacyImporter.live(containerDirectory: container, documentsDirectory: try emptyFolder(named: "Documents")).previousVersionData()

            #expect(found.store == PreviousVersionData.Store(url: store, modifiedAt: .utc(2024, 11, 5, hour: 20), size: 1_024))
        }

        @Test func findsTheAutomaticBackupsNewestFirstByTheDateInTheirName() async throws {
            let documents = try emptyFolder(named: "Documents")
            let backups = documents.appending(path: "RoommateAlbertBackups", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
            for name in ["2023-04-02T10-00-00Z.json", "2024-01-05T08-30-15Z.json", "2023-12-31T23-59-59Z.json", "notes.json", "2024-02-01T00-00-00Z.txt"] {
                try Data("{}".utf8).write(to: backups.appending(path: name))
            }

            let found = await LegacyImporter.live(containerDirectory: try emptyFolder(named: "Application Support"), documentsDirectory: documents).previousVersionData()

            #expect(found.store == nil)
            #expect(
                found.automaticBackups == [
                    PreviousVersionData.AutomaticBackup(url: backups.appending(path: "2024-01-05T08-30-15Z.json"), createdAt: .utc(2024, 1, 5, hour: 8, minute: 30).addingTimeInterval(15)),
                    PreviousVersionData.AutomaticBackup(url: backups.appending(path: "2023-12-31T23-59-59Z.json"), createdAt: .utc(2023, 12, 31, hour: 23, minute: 59).addingTimeInterval(59)),
                    PreviousVersionData.AutomaticBackup(url: backups.appending(path: "2023-04-02T10-00-00Z.json"), createdAt: .utc(2023, 4, 2, hour: 10))
                ]
            )
        }

        @Test func withoutTheFoldersNothingIsFound() async {
            let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

            let found = await LegacyImporter.live(containerDirectory: missing, documentsDirectory: missing).previousVersionData()

            #expect(found == PreviousVersionData())
        }
    }
}

extension BaseSuite {
    /// `hasReadings` asks what a file's existence does not: whether the old data holds a reading. The
    /// previous version's empty store and backups were 42 bytes each (case 2).
    @Suite struct PreviousVersionReadingsTests {
        private static let emptyBackup = #"{"datapoints":[],"meters":[],"tariffs":[]}"#

        @Test func aBackupWithReadingsAnswersYes() async throws {
            let (container, documents) = try emptyContainer()
            try addBackup(Data(contentsOf: Fixture.jsonBackup), named: "2023-04-02T10-00-00Z.json", in: documents)

            #expect(await hasReadings(container, documents))
        }

        @Test func anEmptyBackupWithoutAStoreAnswersNo() async throws {
            let (container, documents) = try emptyContainer()
            try addBackup(Data(Self.emptyBackup.utf8), named: "2024-01-05T08-30-15Z.json", in: documents)

            #expect(await !hasReadings(container, documents))
        }

        @Test func aStoreWithReadingsAnswersYesWithoutABackup() async throws {
            let (container, documents) = try emptyContainer()
            try FileManager.default.copyItem(at: Fixture.coreDataStore, to: container.appending(path: "private.sqlite"))

            #expect(await hasReadings(container, documents))
        }

        @Test func anEmptyBackupFallsBackToTheStore() async throws {
            let (container, documents) = try emptyContainer()
            try addBackup(Data(Self.emptyBackup.utf8), named: "2024-01-05T08-30-15Z.json", in: documents)
            try FileManager.default.copyItem(at: Fixture.coreDataStore, to: container.appending(path: "private.sqlite"))

            #expect(await hasReadings(container, documents))
        }

        @Test func anEmptyStoreAndAnEmptyBackupAnswerNo() async throws {
            let (container, documents) = try emptyContainer()
            let store = container.appending(path: "private.sqlite")
            try FileManager.default.copyItem(at: Fixture.coreDataStore, to: store)
            let database = try DatabaseQueue(path: store.path(percentEncoded: false))
            try await database.write { try $0.execute(sql: "DELETE FROM ZDBDATAPOINT") }
            try database.close()
            try addBackup(Data(Self.emptyBackup.utf8), named: "2024-01-05T08-30-15Z.json", in: documents)

            #expect(await !hasReadings(container, documents))
        }

        @Test func anUnreadableStoreAnswersNo() async throws {
            let (container, documents) = try emptyContainer()
            try Data(count: 42).write(to: container.appending(path: "private.sqlite"))

            #expect(await !hasReadings(container, documents))
        }

        @Test func nothingOnTheDeviceAnswersNo() async throws {
            let (container, documents) = try emptyContainer()

            #expect(await !hasReadings(container, documents))
        }

        @Test func countingLeavesTheStoreByteForByteAsItWas() async throws {
            let (container, documents) = try emptyContainer()
            let store = container.appending(path: "private.sqlite")
            try FileManager.default.copyItem(at: Fixture.coreDataStore, to: store)
            let before = try Data(contentsOf: store)

            #expect(await hasReadings(container, documents))

            #expect(try Data(contentsOf: store) == before)
            #expect(try FileManager.default.contentsOfDirectory(atPath: container.path(percentEncoded: false)) == ["private.sqlite"])
        }

        private func hasReadings(_ container: URL, _ documents: URL) async -> Bool {
            await LegacyImporter.live(containerDirectory: container, documentsDirectory: documents).previousVersionHasReadings()
        }

        private func emptyContainer() throws -> (container: URL, documents: URL) {
            (try emptyFolder(named: "Application Support"), try emptyFolder(named: "Documents"))
        }

        private func addBackup(_ data: Data, named name: String, in documents: URL) throws {
            let folder = documents.appending(path: "RoommateAlbertBackups", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: name))
        }
    }
}

/// A new empty folder named `name`, with a space in its path like the app container's folders.
private func emptyFolder(named name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/\(name)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func setModificationDate(_ date: Date, of file: URL) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
}
