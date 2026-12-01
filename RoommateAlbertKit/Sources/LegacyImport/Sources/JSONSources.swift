import Foundation
import Logging

/// A JSON file of the old app, told apart by its content because an upload may be renamed, such as
/// `7da776ea-RoommateAlbert-datapoints.json`:
/// - the daily backup `{ "datapoints", "meters", "tariffs" }` without photos, from
///   `Documents/RoommateAlbertBackups/<ISO date>.json`
/// - the folder export's `RoommateAlbert-datapoints.json` alone, a bare array of datapoints; like a
///   CSV it names meters only by type
///
/// The folder export's meters or tariffs file alone holds no readings and throws
/// ``LegacyImportError/partOfFolderExport(path:)``.
public struct JSONBackupSource: LegacySource {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() throws -> LegacyExport {
        let logger = LegacyImportLog.logger
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        // A shape that does not decode only means another shape; when none fits, the error says so.
        let backupError: any Error
        do {
            let backup = try decoder.decode(OldBackup.self, from: data)
            let export = LegacyExport(
                meters: backup.meters.map(\.legacyMeter),
                datapoints: backup.datapoints.map { $0.legacyDatapoint(photoFile: nil) },
                tariffs: backup.tariffs.map(\.legacyTariff)
            )
            logRead(export, shape: "backup", bytes: data.count, logger: logger)
            return export
        } catch {
            backupError = error
        }
        if let datapoints = try? decoder.decode([OldDatapoint].self, from: data) {
            let export = LegacyExport(datapoints: datapoints.map { $0.legacyDatapoint(photoFile: nil) })
            logRead(export, shape: "datapoints", bytes: data.count, logger: logger)
            return export
        }
        // After the datapoints: an element of any of the three files decodes as a tariff, because
        // only its ID and type are required.
        if (try? decoder.decode([OldTariff].self, from: data)) != nil {
            throw LegacyImportError.partOfFolderExport(path: url.path(percentEncoded: false))
        }
        // Why the most likely shape failed, for a backup the old app wrote in a way this reader misses.
        logger.debug("The JSON file is no backup", metadata: ["path": "\(url.path(percentEncoded: false))", "decodingError": "\(String(describing: backupError))"])
        throw LegacyImportError.unsupportedFormat(path: url.path(percentEncoded: false))
    }

    private func logRead(_ export: LegacyExport, shape: String, bytes: Int, logger: Logger) {
        logger.info(
            "Read a JSON file",
            metadata: [
                "path": "\(url.path(percentEncoded: false))",
                "shape": "\(shape)",
                "bytes": "\(bytes)",
                "meters": "\(export.meters.count)",
                "datapoints": "\(export.datapoints.count)",
                "datapointsWithPhotos": "\(export.datapoints.count { $0.photo != nil })",
                "tariffs": "\(export.tariffs.count)"
            ]
        )
    }
}

/// The folder the old app shared: three JSON files plus one `<datapoint UUID>.jpeg` per photo, the
/// only export with photos.
///
/// A real export turned up without `RoommateAlbert-datapoints.json`. Such a folder yields its
/// photos and tariffs alone: its meters would get devices installed on the day of the import,
/// while the datapoints of another export bring the meters with their dates. Its meters file only
/// tells the tariffs which meter they belong to (``LegacyExport/tariffMeters``).
public struct FolderExportSource: LegacySource {
    public var url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() throws -> LegacyExport {
        let decoder = JSONDecoder()
        let tariffs = try decoder.decode([OldTariff].self, from: Data(contentsOf: url.appending(path: "RoommateAlbert-tariffs.json")))
        var photoFiles: [UUID: URL] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) {
                photoFiles[id] = file
            }
        }

        let datapointsFile = url.appending(path: "RoommateAlbert-datapoints.json")
        guard FileManager.default.fileExists(atPath: datapointsFile.path(percentEncoded: false)) else {
            let metersFile = url.appending(path: "RoommateAlbert-meters.json")
            var meters: [OldMeter] = []
            if FileManager.default.fileExists(atPath: metersFile.path(percentEncoded: false)) {
                // It only helps the tariffs find their meter; the photos come in without it.
                do {
                    meters = try decoder.decode([OldMeter].self, from: Data(contentsOf: metersFile))
                } catch {
                    LegacyImportLog.logger.warning("Reading the meters file failed", error: error, metadata: errorMetadata(error).merging(["path": "\(metersFile.path(percentEncoded: false))"]) { $1 })
                }
            }
            let export = LegacyExport(
                tariffs: tariffs.map(\.legacyTariff),
                unattachedPhotos: photoFiles.mapValues(LegacyPhoto.file),
                tariffMeters: meters.map(\.legacyMeter)
            )
            logRead(export, photoFiles: photoFiles.count, hasDatapointsFile: false)
            return export
        }
        let datapoints = try decoder.decode([OldDatapoint].self, from: Data(contentsOf: datapointsFile))
        let meters = try decoder.decode([OldMeter].self, from: Data(contentsOf: url.appending(path: "RoommateAlbert-meters.json")))
        let datapointIDs = Set(datapoints.map(\.id))
        let export = LegacyExport(
            meters: meters.map(\.legacyMeter),
            datapoints: datapoints.map { $0.legacyDatapoint(photoFile: photoFiles[$0.id]) },
            tariffs: tariffs.map(\.legacyTariff),
            unattachedPhotos: photoFiles.filter { !datapointIDs.contains($0.key) }.mapValues(LegacyPhoto.file)
        )
        logRead(export, photoFiles: photoFiles.count, hasDatapointsFile: true)
        return export
    }

    private func logRead(_ export: LegacyExport, photoFiles: Int, hasDatapointsFile: Bool) {
        LegacyImportLog.logger.info(
            "Read an export folder",
            metadata: [
                "path": "\(url.path(percentEncoded: false))",
                "hasDatapointsFile": "\(hasDatapointsFile)",
                "photoFiles": "\(photoFiles)",
                "meters": "\(export.meters.count)",
                "datapoints": "\(export.datapoints.count)",
                "datapointsWithPhotos": "\(export.datapoints.count { $0.photo != nil })",
                "tariffs": "\(export.tariffs.count)",
                "tariffMeters": "\(export.tariffMeters.count)",
                "unattachedPhotos": "\(export.unattachedPhotos.count)"
            ]
        )
    }
}

// The old app's `Codable` types as its plain `JSONEncoder()` wrote them: dates as seconds since
// 2001-01-01, photos as base64 or left out. Only the fields the import reads are decoded.

private struct OldBackup: Decodable {
    var datapoints: [OldDatapoint]
    var meters: [OldMeter]
    var tariffs: [OldTariff]
}

private struct OldMeter: Decodable {
    struct Location: Decodable {
        var latitude: Double
        var longitude: Double
    }

    var id: UUID
    var consumptionType: String
    var unit: LegacyUnit
    var symbol: String
    var location: Location?

    var legacyMeter: LegacyMeter {
        LegacyMeter(id: id, consumptionType: consumptionType, unit: unit, symbol: symbol, latitude: location?.latitude, longitude: location?.longitude)
    }
}

private struct OldDatapoint: Decodable {
    var id: UUID
    var consumptionType: String
    var date: Date
    var value: Double
    var imageData: Data?
    var comment: String

    func legacyDatapoint(photoFile: URL?) -> LegacyDatapoint {
        let photo = photoFile.map(LegacyPhoto.file) ?? imageData.map(LegacyPhoto.data)
        return LegacyDatapoint(id: id, consumptionType: consumptionType, date: date, value: value, photo: photo, comment: comment)
    }
}

private struct OldTariff: Decodable {
    var id: UUID
    var consumptionType: String
    var startDate: Date?
    var endDate: Date?
    // Optional although the old app always wrote them: `read()` tells a meters or tariffs file
    // picked alone by decoding `[OldTariff]`, which must keep succeeding for the meters file.
    var pricePerUnit: Double?
    var basePrice: Double?
    var previous: UUID?
    var next: UUID?

    var legacyTariff: LegacyTariff {
        LegacyTariff(
            id: id,
            consumptionType: consumptionType,
            startDate: startDate,
            endDate: endDate,
            pricePerUnit: pricePerUnit ?? 0,
            basePrice: basePrice ?? 0,
            previous: previous,
            next: next
        )
    }
}
