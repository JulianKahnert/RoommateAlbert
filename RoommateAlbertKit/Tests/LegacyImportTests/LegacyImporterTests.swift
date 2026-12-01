import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import LegacyImport
import Models
import Testing

extension BaseSuite {
    @Suite struct LegacyImporterTests {
        @Test(arguments: [
            (Fixture.jsonBackup, LegacyFormat.json),
            (Fixture.folderExport, .folder),
            (Fixture.csvExport, .csv),
            (Fixture.coreDataStore, .coreData),
            (Fixture.coreDataStore.deletingLastPathComponent(), .coreData)
        ])
        func formatIsDetectedFromExtensionOrFolderContent(url: URL, format: LegacyFormat) throws {
            #expect(try LegacyFormat.detect(at: url) == format)
        }

        @Test(arguments: ["RoommateAlbert-datapoints.json", "RoommateAlbert-meters.json", "RoommateAlbert-tariffs.json"])
        func everyJSONFileIsDetectedAsJSONAndItsSourceTellsTheShape(file: String) throws {
            #expect(try LegacyFormat.detect(at: Fixture.loneFile(file)) == .json)
        }

        @Test func importFileImportsALoneDatapointsFileWhateverItsName() async throws {
            let file = try Fixture.loneFile("RoommateAlbert-datapoints.json", named: "7da776ea-RoommateAlbert-datapoints.json")

            let report = try await LegacyImporter.liveValue.importFile(url: file)

            expectNoDifference(report, Expected.firstRun().withTariffs(.init()))
        }

        @Test func importFileOfALoneMetersFileSaysWhatToPickInstead() async throws {
            let file = try Fixture.loneFile("RoommateAlbert-meters.json")

            await #expect(throws: LegacyImportError.partOfFolderExport(path: file.path(percentEncoded: false))) {
                try await LegacyImporter.liveValue.importFile(url: file)
            }
            #expect(try Tables.fetch() == Tables())
        }

        @Test func folderWithoutItsDatapointsFileIsStillAFolderExport() throws {
            #expect(try LegacyFormat.detect(at: Fixture.folderExportWithoutDatapoints()) == .folder)
        }

        @Test func fileOfAnotherFormatThrows() {
            let readme = Fixture.root.appending(path: "README.md")

            #expect(throws: LegacyImportError.unsupportedFormat(path: readme.path(percentEncoded: false))) {
                try LegacyFormat.detect(at: readme)
            }
        }

        @Test func importFileImportsWhatAFileImporterHandsOver() async throws {
            let report = try await LegacyImporter.liveValue.importFile(url: Fixture.folderExport)

            expectNoDifference(report, Expected.firstRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func containerStoreIsOfferedWhenTheUpdateLeftOneBehind() throws {
            let container = try temporaryCopy(of: Fixture.coreDataStore.deletingLastPathComponent())

            #expect(LegacyImporter.live(containerDirectory: container).containerStore() == container.appending(path: "private.sqlite"))
        }

        @Test func containerWithoutOldStoreOffersNothing() {
            let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

            #expect(LegacyImporter.live(containerDirectory: container).containerStore() == nil)
        }

        @Test func offeredContainerStoreImportsAsOftenAsTheUserAsks() async throws {
            let container = try temporaryCopy(of: Fixture.coreDataStore.deletingLastPathComponent())
            let importer = LegacyImporter.live(containerDirectory: container)
            let store = try #require(importer.containerStore())

            let first = try await importer.importFile(url: store)
            let second = try await importer.importFile(url: store)

            expectNoDifference(first, Expected.firstRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(second, Expected.secondRun(photos: 3, references: 2, skippedReferences: [Expected.swapPhotoSkipped]))
            expectNoDifference(try Tables.fetch(), try Expected.tablesWithPhotos)
        }

        @Test func importLeavesAStoreWithWriteAheadLogByteForByteAsItWas() async throws {
            let store = try Fixture.storeWithWriteAheadLog()
            let folder = store.deletingLastPathComponent()
            let before = try Fixture.contents(of: folder)
            #expect(Set(before.keys).isSuperset(of: ["private.sqlite", "private.sqlite-wal", "private.sqlite-shm"]))
            #expect(before.keys.contains { $0.hasPrefix(".private_SUPPORT/_EXTERNAL_DATA/") })

            let report = try await LegacyImporter.liveValue.importFile(url: store)
            _ = try await LegacyImporter.liveValue.importFile(url: store)

            #expect(report.readings.inserted == 9)
            expectNoDifference(try Fixture.contents(of: folder), before)
        }

        @Test func importLeavesAFolderExportAsItWas() async throws {
            let folder = try temporaryCopy(of: Fixture.folderExport)
            let before = try Fixture.contents(of: folder)

            _ = try await LegacyImporter.liveValue.importFile(url: folder)

            expectNoDifference(try Fixture.contents(of: folder), before)
        }
    }
}
