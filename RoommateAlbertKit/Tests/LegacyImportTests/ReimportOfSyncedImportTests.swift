import CustomDump
import Dependencies
import Foundation
@testable import LegacyImport
import Models
import Testing
import TestSupport

extension BaseSuite {
    /// A second device that holds the old app's data and receives another device's import through
    /// iCloud is asked to import again, because it stored no revision of its own (#45).
    @Suite struct ReimportOfSyncedImportTests {
        let importer = LegacyImporter.liveValue

        @Test func aFullImportOverTheSameImportSyncedFromAnotherDeviceAddsNothingTwice() async throws {
            let source = FolderExportSource(url: Fixture.folderExport)
            // The other device's rows carry the primary keys its own generator handed out.
            _ = try await withDependencies {
                $0.uuid = UUIDGenerator { UUID() }
            } operation: {
                try await importer.run(source: source)
            }
            let synced = try Tables.fetch()

            let report = try await importer.run(source: source)

            var expected = Expected.secondRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped])
            let falling = try #require(synced.readings.first { $0.legacyID == Expected.fallingReading.legacyID })
            expected.possibleDeviceSwaps[0].meterID = try #require(synced.registers.first { $0.id == falling.registerID }).meterID
            expected.possibleDeviceSwaps[0].registerID = falling.registerID
            expected.possibleDeviceSwaps[0].readingID = falling.id
            expectNoDifference(report, expected)
            expectNoDifference(try Tables.fetch(), synced)
        }
    }
}
