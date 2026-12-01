import Foundation
import LegacyImport
import SQLiteData
import TestSupport

/// Paths into `Fixtures/` and the data set `make-fixtures.swift` writes, as the sources read it.
enum Fixture {
    static let root: URL = {
        guard let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil) else { preconditionFailure("No Fixtures in the test bundle") }
        return url
    }()
    static let jsonBackup = root.appending(path: "JSONBackup/2023-04-02T10-00-00Z.json")
    static let folderExport = root.appending(path: "FolderExport/RoommateAlbertExport", directoryHint: .isDirectory)
    static let csvExport = root.appending(path: "CSV/RoommateAlbert.csv")
    static let handwrittenCSV = root.appending(path: "CSV/handwritten.csv")
    static let coreDataStore = root.appending(path: "CoreData/private.sqlite")

    static let berlin: TimeZone = {
        guard let timeZone = TimeZone(identifier: "Europe/Berlin") else { preconditionFailure("No Europe/Berlin time zone") }
        return timeZone
    }()

    static func uuid(_ string: String) -> UUID {
        guard let uuid = UUID(uuidString: string) else { preconditionFailure("Invalid fixture UUID \(string)") }
        return uuid
    }

    static func photo(_ datapoint: UUID) throws -> Data {
        try Data(contentsOf: folderExport.appending(path: "\(datapoint.uuidString).jpeg"))
    }

    static let electricity = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A61")
    static let water = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A62")
    static let heating = uuid("0B4E5C2A-9D1F-4E57-8A3B-1C2D3E4F5A63")
    static let tariffOne = uuid("7C0D1E2F-3A4B-4C5D-8E6F-708192A3B4C1")
    static let tariffTwo = uuid("7C0D1E2F-3A4B-4C5D-8E6F-708192A3B4C2")

    /// `D0000001-…-00000000000n`, the datapoints in the order `make-fixtures.swift` lists them.
    static func datapoint(_ number: Int) -> UUID {
        uuid(String(format: "D0000001-0000-4000-8000-%012d", number))
    }

    static let meters = [
        LegacyMeter(id: electricity, consumptionType: "electricity", unit: .kilowattHour, symbol: "bolt", latitude: 52.5000, longitude: 13.4000),
        LegacyMeter(id: water, consumptionType: "water", unit: .cubicMeter, symbol: "drop"),
        LegacyMeter(id: heating, consumptionType: "Heizung", unit: .kilowattHour, symbol: "sun.max")
    ]

    /// Sorted by ID, without photos; the sources differ in order and in how they hold a photo.
    static let datapoints = [
        LegacyDatapoint(id: datapoint(1), consumptionType: "electricity", date: .utc(2023, 1, 1, hour: 8), value: 1000.5, comment: ""),
        LegacyDatapoint(id: datapoint(2), consumptionType: "electricity", date: .utc(2023, 2, 1, hour: 8).addingTimeInterval(0.25), value: 1100.25, comment: ""),
        LegacyDatapoint(id: datapoint(3), consumptionType: "electricity", date: .utc(2023, 3, 1, hour: 8), value: 1200.75, comment: "Foto unscharf"),
        LegacyDatapoint(id: datapoint(4), consumptionType: "electricity", date: .utc(2023, 4, 1, hour: 8), value: 20.5, comment: "neuer Zähler?"),
        LegacyDatapoint(id: datapoint(5), consumptionType: "water", date: .utc(2023, 1, 1, hour: 8), value: 100.123, comment: ""),
        LegacyDatapoint(id: datapoint(6), consumptionType: "water", date: .utc(2023, 2, 1, hour: 8), value: 105.5, comment: "Ablesung, nachgetragen"),
        LegacyDatapoint(id: datapoint(7), consumptionType: "Heizung", date: .utc(2023, 1, 15, hour: 12), value: 5000, comment: ""),
        LegacyDatapoint(id: datapoint(8), consumptionType: "water", date: .utc(2023, 2, 15, hour: 8), value: 10.75, comment: ""),
        LegacyDatapoint(id: datapoint(9), consumptionType: "water", date: .utc(2023, 3, 1, hour: 8), value: 110.25, comment: "")
    ]

    /// Two linked electricity tariffs, as `make-fixtures.swift` writes them.
    static let tariffs = [
        LegacyTariff(
            id: tariffOne,
            consumptionType: "electricity",
            startDate: .utc(2023, 1, 1),
            endDate: .utc(2023, 6, 30),
            pricePerUnit: 0.32,
            basePrice: 12.5,
            next: tariffTwo
        ),
        LegacyTariff(
            id: tariffTwo,
            consumptionType: "electricity",
            startDate: .utc(2023, 7, 1),
            pricePerUnit: 0.35,
            basePrice: 13,
            previous: tariffOne
        )
    ]

    /// The datapoints that carry a photo in the folder export and the Core Data store.
    static let datapointsWithPhotos = [datapoint(1), datapoint(3), datapoint(4)]

    /// The folder export as a real one turned up: meters, tariffs and photos, but no
    /// `RoommateAlbert-datapoints.json`.
    static func folderExportWithoutDatapoints() throws -> URL {
        let folder = try temporaryCopy(of: folderExport)
        try FileManager.default.removeItem(at: folder.appending(path: "RoommateAlbert-datapoints.json"))
        return folder
    }

    /// A datapoint that exists only in the write-ahead log of ``storeWithWriteAheadLog()``.
    static let loggedDatapoint = uuid("D0000001-0000-4000-8000-000000000099")

    /// A file of the folder export alone in a fresh folder under `name`, as a file importer hands
    /// over one picked file: its siblings cannot be read.
    static func loneFile(_ file: String, named name: String? = nil) throws -> URL {
        let copy = try temporaryCopy(of: folderExport.appending(path: file))
        guard let name else { return copy }
        let renamed = copy.deletingLastPathComponent().appending(path: name)
        try FileManager.default.moveItem(at: copy, to: renamed)
        return renamed
    }

    /// `datapoints` as the old app wrote its folder export's `RoommateAlbert-datapoints.json`: a
    /// bare array, dates as seconds since 2001-01-01.
    static func datapointsFile(_ datapoints: [LegacyDatapoint]) throws -> URL {
        let file = try loneFile("RoommateAlbert-datapoints.json")
        let objects = datapoints.map { datapoint in
            [
                "id": datapoint.id?.uuidString ?? "",
                "consumptionType": datapoint.consumptionType,
                "date": datapoint.date.timeIntervalSinceReferenceDate,
                "value": datapoint.value,
                "comment": datapoint.comment
            ] as [String: Any]
        }
        try JSONSerialization.data(withJSONObject: objects).write(to: file)
        return file
    }

    /// The fixture store as an app killed mid-use leaves it: in WAL mode, with ``loggedDatapoint``
    /// committed to `private.sqlite-wal` only, a `-shm` beside it, and no process holding it open.
    static func storeWithWriteAheadLog() throws -> URL {
        let open = try temporaryCopy(of: coreDataStore.deletingLastPathComponent())
        // A pool switches the store to WAL mode; while it stays open, nothing is checkpointed.
        let pool = try DatabasePool(path: open.appending(path: "private.sqlite").path(percentEncoded: false))
        try pool.write { db in
            try db.execute(
                sql: "INSERT INTO ZDBDATAPOINT (Z_ENT, Z_OPT, ZID, ZCONSUMPTIONTYPE, ZDATE, ZVALUE, ZCOMMENT) VALUES (1, 1, ?, 'water', ?, 110.0, '')",
                arguments: [withUnsafeBytes(of: loggedDatapoint.uuid) { Data($0) }, Date.utc(2023, 3, 1).timeIntervalSinceReferenceDate]
            )
        }
        let crashed = try temporaryCopy(of: open)
        try pool.close()
        return crashed.appending(path: "private.sqlite")
    }

    /// Every file below `directory`, hidden ones included, by relative path.
    static func contents(of directory: URL) throws -> [String: Data] {
        var contents: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path(percentEncoded: false)) {
            let file = directory.appending(path: path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            contents[path] = try Data(contentsOf: file)
        }
        return contents
    }
}

/// Copies a fixture file or folder into a fresh temporary folder, so a test may change it.
///
/// The folder is named like the container's `Application Support`: real sources sit below paths
/// with spaces, which `URL.path()` percent-encodes into a path no file system call finds.
func temporaryCopy(of url: URL) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "\(UUID().uuidString)/Application Support", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let copy = directory.appending(path: url.lastPathComponent)
    try FileManager.default.copyItem(at: url, to: copy)
    return copy
}

extension LegacyExport {
    /// Datapoints sorted by ID and stripped of photos, so exports of different sources compare.
    var comparable: LegacyExport {
        LegacyExport(
            meters: meters.sorted { $0.id.uuidString < $1.id.uuidString },
            datapoints: datapoints
                .map { LegacyDatapoint(id: $0.id, consumptionType: $0.consumptionType, date: $0.date, value: $0.value, comment: $0.comment) }
                .sorted { ($0.id?.uuidString ?? "") < ($1.id?.uuidString ?? "") },
            tariffs: tariffs.sorted { $0.id.uuidString < $1.id.uuidString },
            tariffMeters: tariffMeters.sorted { $0.id.uuidString < $1.id.uuidString }
        )
    }

    /// Every photo the export carries, loaded, by datapoint ID.
    func photos() throws -> [UUID: Data] {
        var photos: [UUID: Data] = [:]
        for datapoint in datapoints {
            guard let id = datapoint.id, let photo = datapoint.photo else { continue }
            photos[id] = try photo.load()
        }
        return photos
    }
}
