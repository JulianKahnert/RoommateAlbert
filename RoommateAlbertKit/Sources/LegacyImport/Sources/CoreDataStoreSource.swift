import Foundation
import Logging
import SQLiteData

/// The old app's Core Data store `private.sqlite`, read as plain SQLite without Core Data.
///
/// After the update it sits in the app container's Application Support folder, where
/// `NSPersistentContainer.defaultDirectoryURL()` put it. Photos larger than 128 KiB lie next to it
/// in `.private_SUPPORT/_EXTERNAL_DATA/`. CloudKit's `ANSCK*` tables are never read.
public struct CoreDataStoreSource: LegacySource {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    /// How many datapoints (readings) the store holds, counted on the same copy ``read()`` uses, so
    /// the original stays as it is. No photo, meter or tariff is decoded.
    public func datapointCount() throws -> Int {
        let copy = try temporaryCopy()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let database = try DatabaseQueue(path: copy.path(percentEncoded: false))
        let count = try database.read { db in
            try #sql("SELECT COUNT(*) FROM \(StoreDatapoint.self)", as: Int.self).fetchOne(db) ?? 0
        }
        try database.close()
        return count
    }

    public func read() throws -> LegacyExport {
        let copy = try temporaryCopy()
        // Best effort: the system purges its temporary items anyway.
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let database = try DatabaseQueue(path: copy.path(percentEncoded: false))
        let (meters, datapoints, tariffs) = try database.read { db in
            // `TIMESTAMP` has NUMERIC affinity, so SQLite stores a whole-second date as INTEGER,
            // which a `Double` column refuses to decode.
            let datapoints = try #sql(
                """
                SELECT \(StoreDatapoint.primaryKey), \(StoreDatapoint.uuid), \(StoreDatapoint.consumptionType),
                  CAST(\(StoreDatapoint.date) AS REAL), \(StoreDatapoint.value), \(StoreDatapoint.image), \(StoreDatapoint.comment)
                FROM \(StoreDatapoint.self)
                """,
                as: StoreDatapoint.self
            )
            .fetchAll(db)
            // The same holds for the tariffs' dates, and the `FLOAT` prices are cast to be sure.
            let tariffs = try #sql(
                """
                SELECT \(StoreTariff.primaryKey), \(StoreTariff.uuid), \(StoreTariff.consumptionType),
                  CAST(\(StoreTariff.startDate) AS REAL), CAST(\(StoreTariff.endDate) AS REAL),
                  CAST(\(StoreTariff.pricePerUnit) AS REAL), CAST(\(StoreTariff.basePrice) AS REAL),
                  \(StoreTariff.previous), \(StoreTariff.next)
                FROM \(StoreTariff.self)
                """,
                as: StoreTariff.self
            )
            .fetchAll(db)
            return try (StoreMeter.all.fetchAll(db), datapoints, tariffs)
        }
        try database.close()

        let externalData = url.deletingLastPathComponent()
            .appending(path: ".\(url.deletingPathExtension().lastPathComponent)_SUPPORT/_EXTERNAL_DATA", directoryHint: .isDirectory)
        let export = try LegacyExport(
            meters: meters.map { try $0.legacyMeter() },
            datapoints: datapoints.map { try $0.legacyDatapoint(externalData: externalData) },
            tariffs: tariffs.map { try $0.legacyTariff() }
        )
        logRead(export, storedPhotos: datapoints.count { $0.image != nil }, externalData: externalData)
        return export
    }

    private func logRead(_ export: LegacyExport, storedPhotos: Int, externalData: URL) {
        let logger = LegacyImportLog.logger
        var inline = 0
        var missing = 0
        for photo in export.datapoints.compactMap(\.photo) {
            switch photo {
            case .data:
                inline += 1

            case let .file(file):
                if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                    missing += 1
                    logger.debug("An old photo's external file is missing", metadata: ["file": "\(file.lastPathComponent)"])
                }
            }
        }
        let externalFiles: String
        do {
            externalFiles = FileManager.default.fileExists(atPath: externalData.path(percentEncoded: false))
                ? "\(try FileManager.default.contentsOfDirectory(atPath: externalData.path(percentEncoded: false)).count)"
                : "0"
        } catch {
            externalFiles = "unreadable: \(String(describing: error))"
        }
        let photos = export.datapoints.count { $0.photo != nil }
        logger.info(
            "Read the Core Data store",
            metadata: [
                "path": "\(url.path(percentEncoded: false))",
                "writeAheadLog": "\(FileManager.default.fileExists(atPath: url.path(percentEncoded: false) + "-wal"))",
                "meters": "\(export.meters.count)",
                "datapoints": "\(export.datapoints.count)",
                "tariffs": "\(export.tariffs.count)",
                "datapointsWithPhotos": "\(photos)",
                "inlinePhotos": "\(inline)",
                "externalPhotos": "\(photos - inline)",
                "externalDataFiles": "\(externalFiles)",
                "missingExternalFiles": "\(missing)",
                // A stored image whose marker names no readable file name.
                "unreadablePhotos": "\(storedPhotos - photos)"
            ]
        )
    }

    // The real store runs in WAL mode, so committed rows may still sit in `-wal`. Opening a copy
    // replays them without writing a byte next to the original; the stale `-shm` is left behind
    // on purpose, SQLite rebuilds it from the log.
    private func temporaryCopy() throws -> URL {
        let directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let copy = directory.appending(path: url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        let log = URL(filePath: url.path(percentEncoded: false) + "-wal")
        if FileManager.default.fileExists(atPath: log.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: log, to: URL(filePath: copy.path(percentEncoded: false) + "-wal"))
        }
        return copy
    }
}

// Core Data's tables for the entities of `DB*.createEntityDescription()` in release 1.4.4. Every
// attribute was optional in the model, so every column is; UUIDs are 16-byte blobs and dates are
// seconds since 2001-01-01.

@Table("ZDBMETER")
private struct StoreMeter {
    @Column("Z_PK") var primaryKey: Int
    @Column("ZID", as: UUID?.BytesRepresentation.self) var uuid: UUID?
    @Column("ZCONSUMPTIONTYPE") var consumptionType: String?
    @Column("ZUNIT") var unit: String?
    @Column("ZSYMBOL") var symbol: String?
    @Column("ZLATITUDE") var latitude: Double?
    @Column("ZLONGITUDE") var longitude: Double?

    func legacyMeter() throws -> LegacyMeter {
        guard let uuid, let consumptionType, let unit else {
            throw LegacyImportError.incompleteRecord(table: "ZDBMETER", primaryKey: primaryKey)
        }
        guard let legacyUnit = LegacyUnit(rawValue: unit) else { throw LegacyImportError.unknownUnit(unit) }
        return LegacyMeter(id: uuid, consumptionType: consumptionType, unit: legacyUnit, symbol: symbol ?? "", latitude: latitude, longitude: longitude)
    }
}

@Table("ZDBDATAPOINT")
private struct StoreDatapoint {
    @Column("Z_PK") var primaryKey: Int
    @Column("ZID", as: UUID?.BytesRepresentation.self) var uuid: UUID?
    @Column("ZCONSUMPTIONTYPE") var consumptionType: String?
    @Column("ZDATE") var date: Double?
    @Column("ZVALUE") var value: Double?
    @Column("ZIMAGE") var image: Data?
    @Column("ZCOMMENT") var comment: String?

    func legacyDatapoint(externalData: URL) throws -> LegacyDatapoint {
        guard let consumptionType, let date, let value else {
            throw LegacyImportError.incompleteRecord(table: "ZDBDATAPOINT", primaryKey: primaryKey)
        }
        return LegacyDatapoint(
            id: uuid,
            consumptionType: consumptionType,
            date: Date(timeIntervalSinceReferenceDate: date),
            value: value,
            photo: photo(externalData: externalData),
            comment: comment ?? ""
        )
    }

    // An attribute with external storage starts with a marker byte:
    // - 0x01: the data follows inline
    // - 0x02: the file name in `_EXTERNAL_DATA` follows, NUL-terminated
    // Anything else is a blob written before external storage was allowed: the data itself.
    private func photo(externalData: URL) -> LegacyPhoto? {
        guard let image, let marker = image.first else { return nil }
        let payload = image.dropFirst()
        switch marker {
        case 0x01:
            return .data(Data(payload))

        case 0x02:
            guard let fileName = String(bytes: payload.prefix { $0 != 0 }, encoding: .utf8) else { return nil }
            return .file(externalData.appending(path: fileName))

        default:
            return .data(image)
        }
    }
}

@Table("ZDBTARIFF")
private struct StoreTariff {
    @Column("Z_PK") var primaryKey: Int
    @Column("ZID", as: UUID?.BytesRepresentation.self) var uuid: UUID?
    @Column("ZCONSUMPTIONTYPE") var consumptionType: String?
    @Column("ZSTARTDATE") var startDate: Double?
    @Column("ZENDDATE") var endDate: Double?
    @Column("ZPRICEPERUNIT") var pricePerUnit: Double?
    @Column("ZBASEPRICE") var basePrice: Double?
    @Column("ZPREVIOUS", as: UUID?.BytesRepresentation.self) var previous: UUID?
    @Column("ZNEXT", as: UUID?.BytesRepresentation.self) var next: UUID?

    func legacyTariff() throws -> LegacyTariff {
        guard let uuid, let consumptionType else {
            throw LegacyImportError.incompleteRecord(table: "ZDBTARIFF", primaryKey: primaryKey)
        }
        return LegacyTariff(
            id: uuid,
            consumptionType: consumptionType,
            startDate: startDate.map { Date(timeIntervalSinceReferenceDate: $0) },
            endDate: endDate.map { Date(timeIntervalSinceReferenceDate: $0) },
            pricePerUnit: pricePerUnit ?? 0,
            basePrice: basePrice ?? 0,
            previous: previous,
            next: next
        )
    }
}
