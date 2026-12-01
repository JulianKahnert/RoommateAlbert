import Foundation
import Logging
import SQLiteData

extension DatabaseReader {
    /// Writes every reading and its photo into a ZIP archive `<name>.zip` in a new temporary
    /// directory and returns its URL.
    ///
    /// The archive holds one folder `<name>` with `readings.csv` and `photos/`, one JPEG per reading
    /// that has a photo. The CSV is the one ``writeReadingsCSV(named:)`` writes, with `photo` as its
    /// last column. It does not import again; the backup from ``DatabaseWriter/writeBackup(to:)``
    /// does.
    @concurrent
    public func writeReadingsArchive(named name: String) async throws -> URL {
        let logger = BackupLog.logger
        let start = ContinuousClock.now
        logger.info("Exporting the readings archive")
        do {
            let work = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: .temporaryDirectory,
                create: true
            )
            // Best effort: the system purges its temporary items anyway.
            defer { try? FileManager.default.removeItem(at: work) }
            let folder = work.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: folder.appending(path: "photos", directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
            let counts = try await read { db in
                try ReadingsArchive.write(db, into: folder)
            }
            let archive = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: .temporaryDirectory,
                create: true
            )
            .appending(path: "\(name).zip")
            try ReadingsArchive.zip(folder, to: archive)
            let size = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            logger.info(
                "Exported the readings archive",
                metadata: [
                    "readings": "\(counts.readings)",
                    "photos": "\(counts.photos)",
                    "bytes": "\(size)",
                    "duration": "\(start.duration(to: .now))"
                ]
            )
            return archive
        } catch {
            logger.error("Exporting the readings archive failed", error: error)
            throw error
        }
    }

    /// Writes every reading into `<name>.csv` in a new temporary directory and returns its URL.
    ///
    /// One row per reading, sorted by meter, register and date: the meter, its kind, the register,
    /// the device's serial number, the value in kWh or m³, where it came from, and the price per
    /// unit and base fee per month of the tariff in force at `readAt`, empty without one. RFC 4180
    /// (comma, CRLF, UTF-8) with ISO 8601 dates in UTC, for people and spreadsheets.
    @concurrent
    public func writeReadingsCSV(named name: String) async throws -> URL {
        let logger = BackupLog.logger
        let start = ContinuousClock.now
        logger.info("Exporting the readings CSV")
        do {
            let file = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: .temporaryDirectory,
                create: true
            )
            .appending(path: "\(name).csv")
            let readings = try await read { db in
                try ReadingsArchive.writeCSV(db, to: file)
            }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            logger.info(
                "Exported the readings CSV",
                metadata: [
                    "readings": "\(readings)",
                    "bytes": "\(size)",
                    "duration": "\(start.duration(to: .now))"
                ]
            )
            return file
        } catch {
            logger.error("Exporting the readings CSV failed", error: error)
            throw error
        }
    }
}

/// A reading with what its CSV row names.
@Selection
private struct ReadingRow {
    var reading: Reading
    var register: String
    var unit: Register.Unit
    var meterID: Meter.ID
    var meter: String
    var kind: Meter.Kind
    var serialNumber: String?
}

private enum ReadingsArchive {
    private static let columns = ["id", "readAt", "meter", "kind", "register", "serialNumber", "value", "unit", "source", "pricePerUnit", "baseFeePerMonth"]

    static func write(_ db: Database, into folder: URL) throws -> (readings: Int, photos: Int) {
        let rows = try rows(db)
        let tariffs = try tariffsByMeter(db)
        var csv = line(columns + ["photo"])
        var photos = 0
        for row in rows {
            var photo = ""
            // One blob at a time: all photos together can outgrow the memory the app gets.
            let image = try ReadingPhoto
                .where { $0.readingID.eq(row.reading.id) }
                .order(by: \.id)
                .select(\.image)
                .limit(1)
                .fetchOne(db)
            if let image {
                photo = "photos/\(photoFileName(readAt: row.reading.readAt, meter: row.meter, register: row.register, id: row.reading.id))"
                try image.write(to: folder.appending(path: photo))
                photos += 1
            }
            csv += line(fields(of: row, tariffs: tariffs) + [photo])
        }
        try Data(csv.utf8).write(to: folder.appending(path: "readings.csv"))
        return (rows.count, photos)
    }

    static func writeCSV(_ db: Database, to file: URL) throws -> Int {
        let rows = try rows(db)
        let tariffs = try tariffsByMeter(db)
        var csv = line(columns)
        for row in rows {
            csv += line(fields(of: row, tariffs: tariffs))
        }
        try Data(csv.utf8).write(to: file)
        return rows.count
    }

    /// Zips `folder` with the system's own zipper: a coordinated read for uploading hands over a
    /// zipped snapshot of a directory, which is deleted once the accessor returns.
    static func zip(_ folder: URL, to archive: URL) throws {
        var coordinationError: NSError?
        var moveError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipped in
            do {
                try FileManager.default.moveItem(at: zipped, to: archive)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError {
            throw error
        }
    }

    private static func rows(_ db: Database) throws -> [ReadingRow] {
        try Reading
            .join(Register.all) { $0.registerID.eq($1.id) }
            .join(Meter.all) { $1.meterID.eq($2.id) }
            .join(MeterDevice.all) { $0.deviceID.eq($3.id) }
            .order { readings, registers, meters, _ in (meters.name, registers.name, readings.readAt) }
            .select { readings, registers, meters, meterDevices in
                ReadingRow.Columns(
                    reading: readings,
                    register: registers.name,
                    unit: registers.unit,
                    meterID: meters.id,
                    meter: meters.name,
                    kind: meters.kind,
                    serialNumber: meterDevices.serialNumber
                )
            }
            .fetchAll(db)
    }

    /// Every meter's tariffs with their prices in the order they apply, from two queries.
    private static func tariffsByMeter(_ db: Database) throws -> [Meter.ID: [PricedTariff]] {
        let prices = Dictionary(grouping: try TariffPrice.all.fetchAll(db), by: \.tariffID)
        let tariffs = try Tariff.all.fetchAll(db).map { PricedTariff(tariff: $0, prices: prices[$0.id] ?? []) }
        return Dictionary(grouping: tariffs, by: \.tariff.meterID).mapValues(Costs.sorted)
    }

    private static func fields(of row: ReadingRow, tariffs: [Meter.ID: [PricedTariff]]) -> [String] {
        let tariff = Costs.tariff(on: row.reading.readAt, in: tariffs[row.meterID] ?? [])
        return [
            row.reading.id.uuidString.lowercased(),
            row.reading.readAt.formatted(.iso8601),
            row.meter,
            row.kind.rawValue,
            row.register,
            row.serialNumber ?? "",
            thousandths(row.reading.value),
            row.unit == .wattHour ? "kWh" : "m³",
            row.reading.source.rawValue,
            tariff?.price(of: row.reading.registerID).map(money) ?? "",
            tariff.map { money($0.tariff.baseFeePerMonth) } ?? ""
        ]
    }

    private static func line(_ fields: [String]) -> String {
        fields.map(field).joined(separator: ",") + "\r\n"
    }

    private static func field(_ text: String) -> String {
        // Scalars, not characters: Swift reads "\r\n" as one character that matches neither.
        guard text.unicodeScalars.contains(where: { ",\"\r\n".unicodeScalars.contains($0) }) else {
            return text
        }
        return "\"\(text.replacing("\"", with: "\"\""))\""
    }

    /// Wh as kWh and liters as m³, exact with three decimals.
    private static func thousandths(_ value: Int) -> String {
        let fraction = String(value.magnitude % 1_000)
        let sign = value < 0 ? "-" : ""
        return "\(sign)\(value.magnitude / 1_000).\(String(repeating: "0", count: 3 - fraction.count))\(fraction)"
    }

    /// Millionths of the currency unit as a decimal with the trailing zeros trimmed, two decimals at
    /// least: `0.30`, `0.3012`, `12.50`.
    private static func money(_ value: Int) -> String {
        let (units, millionths) = value.magnitude.quotientAndRemainder(dividingBy: UInt(Money.scale))
        var fraction = String(millionths)
        fraction = String(repeating: "0", count: 6 - fraction.count) + fraction
        while fraction.count > 2, fraction.hasSuffix("0") {
            fraction.removeLast()
        }
        let sign = value < 0 ? "-" : ""
        return "\(sign)\(units).\(fraction)"
    }

    private static func photoFileName(readAt: Date, meter: String, register: String, id: UUID) -> String {
        let time = readAt.formatted(.iso8601).replacing(":", with: "-")
        return "\(time)_\(portable(meter))_\(portable(register))_\(id.uuidString.prefix(8).lowercased()).jpg"
    }

    private static func portable(_ name: String) -> String {
        // ASCII only: the zipper sets no UTF-8 flag, so Windows shows "ä" as "a╠ê".
        let ascii = name.applyingTransform(StringTransform("Any-Latin; de-ASCII; Latin-ASCII"), reverse: false) ?? name
        return String(ascii.compactMap { character -> Character? in
            if character == " " {
                return "-"
            }
            return character.isASCII && (character.isLetter || character.isNumber || character == "-") ? character : nil
        })
    }
}
