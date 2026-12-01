import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import LegacyImport
import Testing
import TestSupport

@Suite(.dependency(\.timeZone, .gmt))
struct SourceTests {
    @Test func jsonBackupYieldsMetersDatapointsAndTariffsWithoutPhotos() throws {
        let export = try JSONBackupSource(url: Fixture.jsonBackup).read()

        expectNoDifference(export.comparable, LegacyExport(meters: Fixture.meters, datapoints: Fixture.datapoints, tariffs: Fixture.tariffs))
        #expect(try export.photos().isEmpty)
    }

    @Test func aTariffWithoutPricesInABackupReadsAsFree() throws {
        let url = try temporaryCopy(of: Fixture.jsonBackup)
        try Data(#"{"datapoints": [], "meters": [], "tariffs": [{"id": "\#(Fixture.tariffOne.uuidString)", "consumptionType": "gas"}]}"#.utf8).write(to: url)

        let export = try JSONBackupSource(url: url).read()

        expectNoDifference(export.tariffs, [LegacyTariff(id: Fixture.tariffOne, consumptionType: "gas")])
    }

    @Test func datapointsFileAloneYieldsItsDatapointsWhateverItsName() throws {
        let file = try Fixture.loneFile("RoommateAlbert-datapoints.json", named: "7da776ea-RoommateAlbert-datapoints.json")

        let export = try JSONBackupSource(url: file).read()

        expectNoDifference(export.comparable, LegacyExport(datapoints: Fixture.datapoints))
    }

    @Test(arguments: ["RoommateAlbert-meters.json", "RoommateAlbert-tariffs.json"])
    func metersOrTariffsFileAloneThrowsThatItIsPartOfAFolderExport(file: String) throws {
        let url = try Fixture.loneFile(file)

        #expect(throws: LegacyImportError.partOfFolderExport(path: url.path(percentEncoded: false))) {
            try JSONBackupSource(url: url).read()
        }
    }

    @Test(arguments: [#"{"datapoints": 3}"#, "[1, 2]", #"[{"id": "no UUID", "consumptionType": "gas"}]"#, "no JSON"])
    func jsonOfNoOldFormatThrowsUnsupportedFormat(content: String) throws {
        let url = try temporaryCopy(of: Fixture.jsonBackup)
        try Data(content.utf8).write(to: url)

        #expect(throws: LegacyImportError.unsupportedFormat(path: url.path(percentEncoded: false))) {
            try JSONBackupSource(url: url).read()
        }
    }

    @Test func folderExportAttachesEachPhotoFileToItsDatapoint() throws {
        let export = try FolderExportSource(url: Fixture.folderExport).read()

        expectNoDifference(export.comparable, LegacyExport(meters: Fixture.meters, datapoints: Fixture.datapoints, tariffs: Fixture.tariffs))
        let photos = try export.photos()
        #expect(photos.keys.sorted { $0.uuidString < $1.uuidString } == Fixture.datapointsWithPhotos)
        for id in Fixture.datapointsWithPhotos {
            #expect(photos[id] == (try Fixture.photo(id)))
        }
    }

    @Test func photoWithoutItsDatapointInTheFolderExportIsKeptApart() throws {
        let folder = try temporaryCopy(of: Fixture.folderExport)
        let stray = Fixture.datapoint(10)
        try FileManager.default.copyItem(
            at: folder.appending(path: "\(Fixture.datapoint(1).uuidString).jpeg"),
            to: folder.appending(path: "\(stray.uuidString).jpeg")
        )

        let export = try FolderExportSource(url: folder).read()

        #expect(try export.photos().keys.sorted { $0.uuidString < $1.uuidString } == Fixture.datapointsWithPhotos)
        #expect(Array(export.unattachedPhotos.keys) == [stray])
        #expect(try export.unattachedPhotos[stray]?.load() == Fixture.photo(Fixture.datapoint(1)))
    }

    @Test func folderExportWithoutDatapointsFileYieldsOnlyItsPhotosTariffsAndTheirMeters() throws {
        let export = try FolderExportSource(url: Fixture.folderExportWithoutDatapoints()).read()

        // The meters file only tells the tariffs which meter they belong to.
        expectNoDifference(export.comparable, LegacyExport(tariffs: Fixture.tariffs, tariffMeters: Fixture.meters))
        #expect(export.unattachedPhotos.keys.sorted { $0.uuidString < $1.uuidString } == Fixture.datapointsWithPhotos)
        for id in Fixture.datapointsWithPhotos {
            #expect(try export.unattachedPhotos[id]?.load() == Fixture.photo(id))
        }
    }

    @Test func aMetersFileThatDoesNotDecodeLeavesTheFolderWithItsPhotosAndTariffs() throws {
        let folder = try Fixture.folderExportWithoutDatapoints()
        try Data("no meters".utf8).write(to: folder.appending(path: "RoommateAlbert-meters.json"))

        let export = try FolderExportSource(url: folder).read()

        expectNoDifference(export.comparable, LegacyExport(tariffs: Fixture.tariffs))
        #expect(export.unattachedPhotos.keys.sorted { $0.uuidString < $1.uuidString } == Fixture.datapointsWithPhotos)
    }

    @Test func csvExportYieldsDatapointsWithSecondPrecisionAndQuotedComments() throws {
        let export = try CSVSource(url: Fixture.csvExport).read()

        // The old CSV export writes ISO 8601 without fractional seconds.
        var expected = Fixture.datapoints
        expected[1].date = .utc(2023, 2, 1, hour: 8)
        expectNoDifference(export.comparable, LegacyExport(meters: [], datapoints: expected, tariffs: []))
    }

    @Test func handwrittenCSVReadsAllThreeDateSpellingsAndRowsWithoutID() throws {
        let export = try CSVSource(url: Fixture.handwrittenCSV).read()

        expectNoDifference(
            export.datapoints,
            [
                LegacyDatapoint(id: nil, consumptionType: "gas", date: .utc(2023, 5, 1, hour: 6, minute: 30), value: 4711.25, comment: "ISO 8601 without ID"),
                LegacyDatapoint(id: nil, consumptionType: "gas", date: .utc(2023, 6, 1), value: 4750.5, comment: ""),
                LegacyDatapoint(id: nil, consumptionType: "gas", date: .utc(2023, 7, 1), value: 4801, comment: "Ablesung, geschätzt"),
                LegacyDatapoint(id: Fixture.uuid("6D2F03A8-D669-47B3-987B-0651BA493F65"), consumptionType: "gas", date: .utc(2023, 8, 1), value: 4850, comment: "with ID")
            ]
        )
    }

    @Test(.dependency(\.timeZone, Fixture.berlin))
    func csvDateWithoutTimeIsMidnightInTheDeviceTimeZone() throws {
        let export = try CSVSource(url: Fixture.handwrittenCSV).read()

        #expect(export.datapoints[1].date == .utc(2023, 5, 31, hour: 22))
        #expect(export.datapoints[2].date == .utc(2023, 6, 30, hour: 22))
    }

    @Test func csvLineWithAMissingFieldThrowsWithItsLineNumber() throws {
        let url = try temporaryCopy(of: Fixture.handwrittenCSV)
        try Data("id,date,type,value,comment\n,2023-06-01,gas,4750.5,\n,2023-07-01,gas\n".utf8).write(to: url)

        #expect(throws: LegacyImportError.malformedCSVLine(number: 3, line: ",2023-07-01,gas")) {
            try CSVSource(url: url).read()
        }
    }

    @Test func coreDataStoreYieldsTheSameDataWithInlineAndExternalPhotos() throws {
        let export = try CoreDataStoreSource(url: Fixture.coreDataStore).read()

        expectNoDifference(export.comparable, LegacyExport(meters: Fixture.meters, datapoints: Fixture.datapoints, tariffs: Fixture.tariffs))
        let photos = try export.photos()
        #expect(photos.keys.sorted { $0.uuidString < $1.uuidString } == Fixture.datapointsWithPhotos)
        for id in Fixture.datapointsWithPhotos {
            #expect(photos[id] == (try Fixture.photo(id)))
        }
    }

    @Test func coreDataStoreReadsRowsThatStillSitInTheWriteAheadLog() throws {
        let store = try Fixture.storeWithWriteAheadLog()
        #expect(FileManager.default.fileExists(atPath: store.path(percentEncoded: false) + "-wal"))

        let export = try CoreDataStoreSource(url: store).read()

        #expect(export.datapoints.contains { $0.id == Fixture.loggedDatapoint && $0.value == 110 })
    }

    @Test func coreDataStoreThatDoesNotExistThrows() {
        #expect(throws: (any Error).self) {
            try CoreDataStoreSource(url: Fixture.root.appending(path: "CoreData/missing.sqlite")).read()
        }
    }
}
