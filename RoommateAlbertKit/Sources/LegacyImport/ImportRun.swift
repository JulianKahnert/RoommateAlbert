import Dependencies
import Foundation
import Logging
import Models
import SQLiteData

/// Reads `source` and maps it onto the new model, skipping every row an earlier run wrote.
///
/// With `onlyTariffs`, it writes only tariffs and their prices, for meters that exist already.
/// Off the caller's actor: a store with hundreds of photos takes a while, and the app calls this
/// from a reducer effect. `countRows` reads the row counts logged before and after the run.
@concurrent
func importLegacyData(
    from source: any LegacySource,
    onlyTariffs: Bool = false,
    countRows: @Sendable (any DatabaseWriter) async throws -> [String: Int] = { database in try await database.read { try $0.rowCounts() } }
) async throws -> ImportReport {
    @Dependency(\.continuousClock) var clock
    @Dependency(\.defaultDatabase) var database

    let logger = LegacyImportLog.logger
    logger.info("Import started", metadata: ["source": "\(source)", "onlyTariffs": "\(onlyTariffs)"])
    do {
        await logRowCounts("Rows before the import", countRows, database, logger)
        let (report, duration) = try await clock.timed { try await importRows(from: source, onlyTariffs: onlyTariffs, database, logger) }
        var metadata = report.logMetadata
        metadata["duration"] = "\(duration)"
        logger.info("Import finished", metadata: metadata)
        await logRowCounts("Rows after the import", countRows, database, logger)
        return report
    } catch {
        logger.error("Import failed", error: error, metadata: errorMetadata(error))
        throw error
    }
}

private func logRowCounts(
    _ message: Logger.Message,
    _ countRows: @Sendable (any DatabaseWriter) async throws -> [String: Int],
    _ database: any DatabaseWriter,
    _ logger: Logger
) async {
    // Only logged: a failed count must neither stop an import nor fail one already committed.
    do {
        let counts = try await countRows(database)
        logger.info(message, metadata: counts.mapValues { "\($0)" })
    } catch {
        logger.warning("Counting rows failed", error: error, metadata: errorMetadata(error).merging(["for": "\(message)"]) { $1 })
    }
}

private func importRows(from source: any LegacySource, onlyTariffs: Bool, _ database: any DatabaseWriter, _ logger: Logger) async throws -> ImportReport {
    @Dependency(MeterRecognizer.self) var recognizer

    let export = try source.read()
    logger.info(
        "Read the source",
        metadata: [
            "meters": "\(export.meters.count)",
            "datapoints": "\(export.datapoints.count)",
            "datapointsWithPhotos": "\(export.datapoints.count { $0.photo != nil })",
            "datapointsWithoutID": "\(export.datapoints.count { $0.id == nil })",
            "tariffs": "\(export.tariffs.count)",
            "tariffMeters": "\(export.tariffMeters.count)",
            "unattachedPhotos": "\(export.unattachedPhotos.count)"
        ]
    )
    if onlyTariffs {
        return try await database.write { db in
            try writeOnlyTariffs(of: export, logger: logger, db)
        }
    }
    var (report, photos) = try await database.write { db in
        try writeRows(of: export, logger: logger, db)
    }
    logger.info("Queued photos", metadata: ["photos": "\(photos.count)"])

    // Feature prints are async, so they run between two transactions; a failure costs only the
    // reference, and the next run tries again because the reference is still missing. Each photo
    // is written on its own, so hundreds of them never sit in memory at once.
    for pending in photos {
        let readingPhoto: ReadingPhoto?
        let referenceImage: Data?
        do {
            let data = try pending.photo.load()
            readingPhoto = try pending.readingID.map { readingID in
                ReadingPhoto(
                    id: .legacyReadingPhoto(pending.legacyID),
                    readingID: readingID,
                    image: try ReferenceImage.prepare(data, maxPixelSize: ReadingPhoto.maxPixelSize)
                )
            }
            referenceImage = try pending.referenceDeviceID.map { _ in try ReferenceImage.prepare(data) }
        } catch {
            logger.error("Reading an old photo failed", error: error, metadata: errorMetadata(error).merging(["datapoint": "\(pending.legacyID)"]) { $1 })
            if pending.referenceDeviceID != nil {
                report.skippedReferences.append(ImportReport.SkippedReference(legacyID: pending.legacyID, reason: .unreadableImage))
            }
            if pending.readingID != nil {
                report.failedReadingPhotos.append(pending.legacyID)
            }
            continue
        }
        var reference: MeterReference?
        if let deviceID = pending.referenceDeviceID, let referenceImage {
            do {
                // At the scan's print size: a print of the 1,024 px image never comes near a photo's.
                let featurePrint = try await recognizer.featurePrint(
                    ReferenceImage.prepare(referenceImage, maxPixelSize: PhotoScan.Configuration.calibrated.featurePrintPixelSize)
                )
                reference = MeterReference(
                    id: .legacyReference(pending.legacyID),
                    deviceID: deviceID,
                    image: referenceImage,
                    featurePrint: featurePrint.data,
                    visionRevision: featurePrint.revision,
                    capturedAt: pending.capturedAt
                )
            } catch {
                logger.error("Computing a reference's feature print failed", error: error, metadata: errorMetadata(error).merging(["datapoint": "\(pending.legacyID)"]) { $1 })
                report.skippedReferences.append(
                    ImportReport.SkippedReference(legacyID: pending.legacyID, reason: .featurePrintFailed(String(describing: error)))
                )
            }
        }
        guard readingPhoto != nil || reference != nil else { continue }
        // The rows are committed by now: a failed photo must not end the import.
        do {
            try await database.write { [readingPhoto, reference] db in
                if let readingPhoto {
                    try ReadingPhoto.insert { readingPhoto }.execute(db)
                }
                if let reference {
                    try MeterReference.insert { reference }.execute(db)
                }
            }
        } catch {
            logger.error("Storing an old photo failed", error: error, metadata: errorMetadata(error).merging(["datapoint": "\(pending.legacyID)"]) { $1 })
            if reference != nil {
                report.skippedReferences.append(ImportReport.SkippedReference(legacyID: pending.legacyID, reason: .storingFailed(String(describing: error))))
            }
            if readingPhoto != nil {
                report.failedReadingPhotos.append(pending.legacyID)
            }
            continue
        }
        report.readingPhotos.inserted += readingPhoto == nil ? 0 : 1
        report.meterReferences.inserted += reference == nil ? 0 : 1
        logger.debug(
            "Stored an old photo",
            metadata: [
                "datapoint": "\(pending.legacyID)",
                "readingPhoto": "\(readingPhoto == nil ? "none" : "inserted")",
                "reference": "\(reference == nil ? "none" : "inserted")"
            ]
        )
    }
    return report
}

/// A photo whose reference or reading photo does not exist yet.
private struct PendingPhoto {
    var legacyID: UUID
    var photo: LegacyPhoto
    /// The datapoint's date, which the old app took the photo at.
    var capturedAt: Date
    /// The device the photo becomes a reference of; `nil` when an earlier run added it.
    var referenceDeviceID: MeterDevice.ID?
    /// The reading made from the photo's datapoint; `nil` when that reading has a photo, or an
    /// earlier run stored this one.
    var readingID: Reading.ID?
}

/// A datapoint of this export with the reading it maps to, inserted now or by an earlier run.
private struct MappedDatapoint {
    var datapoint: LegacyDatapoint
    /// The reading's meter, which after a split or merge need not be the type's.
    var meterID: Meter.ID
    var deviceID: MeterDevice.ID
    var readingID: Reading.ID
}

/// A reading below the one before it on its device and register, with what the report names.
private struct FallingReading {
    var reading: Reading
    var register: Register
    var meterName: String
}

/// The meter, device and reading an import made from an old datapoint.
private struct ImportedReading {
    var meterID: Meter.ID
    var deviceID: MeterDevice.ID
    var readingID: Reading.ID
    var readAt: Date
}

// One meter with one device and one register per old meter, as the old app knew no more.
private func writeRows(of export: LegacyExport, logger: Logger, _ db: Database) throws -> (ImportReport, [PendingPhoto]) {
    @Dependency(\.calendar) var calendar
    @Dependency(\.uuid) var uuid
    @Dependency(\.date.now) var now

    var report = ImportReport()
    var photos: [PendingPhoto] = []
    var meterByType: [String: Meter.ID] = [:]
    var imported = try importedReadings(db)
    var mapped: [MappedDatapoint] = []
    let datapointsByType = Dictionary(grouping: export.datapoints, by: \.consumptionType)
    let metersByType = listMeters(of: export)

    func queue(_ photo: LegacyPhoto, of datapoint: UUID, takenAt capturedAt: Date, deviceID: MeterDevice.ID, readingID: Reading.ID, isFalling: Bool) throws {
        var pending = PendingPhoto(legacyID: datapoint, photo: photo, capturedAt: capturedAt)
        var metadata: Logger.Metadata = ["datapoint": "\(datapoint)", "readingID": "\(readingID)", "deviceID": "\(deviceID)"]
        if try MeterReference.find(UUID.legacyReference(datapoint)).fetchCount(db) > 0 {
            report.meterReferences.skipped += 1
            metadata["reference"] = "skipped: already imported"
        } else if isFalling {
            // It likely shows the new device; once the swap is recorded, its reading is the new
            // device's and a later run adds the reference there.
            report.skippedReferences.append(ImportReport.SkippedReference(legacyID: datapoint, reason: .possibleDeviceSwap))
            metadata["reference"] = "skipped: possible device swap"
        } else {
            pending.referenceDeviceID = deviceID
            metadata["reference"] = "queued"
        }
        // The photo's ID says whether a run stored it, even with a reading the datapoint no longer maps to.
        if try ReadingPhoto.find(UUID.legacyReadingPhoto(datapoint)).fetchCount(db) > 0 {
            report.readingPhotos.skipped += 1
            metadata["readingPhoto"] = "skipped: already imported"
        } else if try ReadingPhoto.where({ $0.readingID.eq(readingID) }).fetchCount(db) > 0 || photos.contains(where: { $0.readingID == readingID }) {
            // One photo per reading: a reading confirmed in the app, or matched by two datapoints, keeps its first.
            report.readingPhotos.skipped += 1
            metadata["readingPhoto"] = "skipped: the reading has a photo"
        } else {
            pending.readingID = readingID
            metadata["readingPhoto"] = "queued"
        }
        if pending.referenceDeviceID != nil || pending.readingID != nil {
            photos.append(pending)
        }
        logger.debug("Queued an old photo", metadata: metadata)
    }

    // Sorted, so the same export always inserts in the same order.
    for consumptionType in Set(datapointsByType.keys).union(metersByType.keys).sorted() {
        let datapoints = (datapointsByType[consumptionType] ?? []).sorted { $0.date < $1.date }
        let legacyMeter = metersByType[consumptionType]
        // A list meter paired with a renamed type names the meter: it is the meter the old app kept.
        let meterType = legacyMeter?.consumptionType ?? consumptionType
        let defaults = MeterMapping.defaults(for: consumptionType)
        let unit = legacyMeter?.unit ?? defaults.unit

        let meter: Meter
        let meterRule: String
        // A meter found again keeps the kind an earlier run gave it.
        var kindRule = "existing meter"
        if let (existing, rule) = try existingMeter(for: consumptionType, legacyMeter: legacyMeter, datapoints: datapoints, imported: imported, db) {
            meter = existing
            meterRule = rule.rawValue
            report.meters.skipped += 1
        } else {
            let kind = legacyMeter.map { MeterMapping.kind(for: $0.consumptionType, symbol: $0.symbol, unit: $0.unit) }
                ?? (defaults.kind, .nameDefaults)
            kindRule = kind.rule.rawValue
            meter = Meter(
                id: uuid(),
                name: MeterMapping.name(for: meterType),
                kind: kind.kind,
                latitude: legacyMeter?.latitude,
                longitude: legacyMeter?.longitude,
                legacyID: legacyMeter?.id ?? .legacyMeter(consumptionType)
            )
            try Meter.insert { meter }.execute(db)
            meterRule = "inserted"
            report.meters.inserted += 1
        }

        var devices = try MeterDevice.where { $0.meterID.eq(meter.id) }.order(by: \.installedAt).fetchAll(db)
        let deviceDecision: String
        if devices.isEmpty {
            let device = MeterMapping.device(id: uuid(), meterID: meter.id, unit: unit, installedAt: datapoints.first?.date ?? now)
            try MeterDevice.insert { device }.execute(db)
            devices = [device]
            deviceDecision = "inserted"
            report.meterDevices.inserted += 1
        } else {
            deviceDecision = "reused"
            report.meterDevices.skipped += 1
        }

        var meterReadings = try Reading
            .join(Register.all) { $0.registerID.eq($1.id) }
            .where { $1.meterID.eq(meter.id) }
            .select { readings, _ in readings }
            .fetchAll(db)
        let register: Register
        let registerDecision: String
        if let existing = try oldSeriesRegister(of: meter.id, readings: meterReadings, db) {
            register = existing
            registerDecision = "reused"
            report.registers.skipped += 1
        } else {
            register = MeterMapping.register(id: uuid(), meterID: meter.id, unit: unit)
            try Register.insert { register }.execute(db)
            registerDecision = "inserted"
            report.registers.inserted += 1
        }
        record(meter.id, for: consumptionType, legacyMeter: legacyMeter, in: &meterByType)
        logger.info(
            "Mapped a consumption type",
            metadata: [
                "consumptionType": "\(consumptionType)",
                "listMeter": "\(legacyMeter.map { "\($0.id)" } ?? "none")",
                "datapoints": "\(datapoints.count)",
                "meterRule": "\(meterRule)",
                "meterName": "\(meter.name)",
                "meterID": "\(meter.id)",
                "meterLegacyID": "\(meter.legacyID.map { "\($0)" } ?? "none")",
                "kind": "\(meter.kind.rawValue)",
                "kindRule": "\(kindRule)",
                "unit": "\(unit.rawValue)",
                "symbol": "\(legacyMeter?.symbol ?? "none")",
                "device": "\(deviceDecision)",
                "devices": "\(devices.count)",
                "register": "\(registerDecision)",
                "registerID": "\(register.id)",
                "registerUnit": "\(register.unit.rawValue)"
            ]
        )

        let before = report
        for (index, datapoint) in datapoints.enumerated() {
            let value = smallestUnit(datapoint.value)
            var metadata: Logger.Metadata = [
                "id": "\(datapoint.id.map { "\($0)" } ?? "none")",
                "consumptionType": "\(consumptionType)",
                "date": "\(datapoint.date.formatted(.iso8601))",
                "value": "\(value)"
            ]
            // The photo goes to the datapoint's reading and its device, wherever an import put it.
            var meterID = meter.id
            let deviceID: MeterDevice.ID
            let readingID: Reading.ID
            if let id = datapoint.id, let reading = imported[id] {
                meterID = reading.meterID
                deviceID = reading.deviceID
                readingID = reading.readingID
                report.readings.skipped += 1
                report.readingsSkippedKnownUUID += 1
                metadata["decision"] = "skipped: known UUID"
            } else if let match = meterReadings.first(where: { $0.value == value && abs($0.readAt.timeIntervalSince(datapoint.date)) < 1 }) {
                // Without a known UUID a reading exists when the meter has the same value within a
                // second; the old CSV export drops the sub-seconds a backup keeps.
                deviceID = match.deviceID
                readingID = match.id
                report.readings.skipped += 1
                report.readingsSkippedSameValue += 1
                metadata["decision"] = "skipped: same value within 1 s"
                metadata["readingID"] = "\(match.id)"
            } else {
                // The device of the datapoint's date, so a run after a recorded swap writes to the right
                // one; a date after every device's removal goes to the newest.
                let device = MeterDevice.installed(at: datapoint.date, among: devices).first ?? devices[devices.count - 1]
                let previous = meterReadings
                    .filter { $0.registerID == register.id && $0.deviceID == device.id && $0.readAt <= datapoint.date }
                    .max { $0.readAt < $1.readAt }
                if let previous, value < previous.value {
                    metadata["previousValue"] = "\(previous.value)"
                    // One low value with the next one back up is a typo; one that stays low may be a swap.
                    if let next = datapoints.dropFirst(index + 1).first.map({ smallestUnit($0.value) }), next >= previous.value {
                        metadata["nextValue"] = "\(next)"
                        metadata["decision"] = "skipped: outlier"
                        logger.debug("Mapped a datapoint", metadata: metadata)
                        report.skippedOutliers.append(
                            ImportReport.SkippedOutlier(legacyID: datapoint.id, consumptionType: consumptionType, readAt: datapoint.date, value: value)
                        )
                        continue
                    }
                }
                let reading = Reading(id: uuid(), registerID: register.id, deviceID: device.id, value: value, readAt: datapoint.date, source: .import, legacyID: datapoint.id)
                try Reading.insert { reading }.execute(db)
                meterReadings.append(reading)
                if let id = datapoint.id {
                    imported[id] = ImportedReading(meterID: meter.id, deviceID: device.id, readingID: reading.id, readAt: reading.readAt)
                }
                deviceID = device.id
                readingID = reading.id
                report.readings.inserted += 1
                metadata["decision"] = "inserted"
                metadata["readingID"] = "\(reading.id)"
                metadata["deviceID"] = "\(device.id)"
            }
            logger.debug("Mapped a datapoint", metadata: metadata)
            mapped.append(MappedDatapoint(datapoint: datapoint, meterID: meterID, deviceID: deviceID, readingID: readingID))
        }
        // Counted from the type's datapoints rather than the branches above: a datapoint that leaves
        // the loop uncounted, as 2.0.0's falling values did, shows as a gap in App Store builds' log.
        report.datapointsRead += datapoints.count
        logger.info(
            "Mapped the datapoints of a consumption type",
            metadata: [
                "consumptionType": "\(consumptionType)",
                "datapoints.read": "\(datapoints.count)",
                "readings.inserted": "\(report.readings.inserted - before.readings.inserted)",
                "readings.skipped.knownUUID": "\(report.readingsSkippedKnownUUID - before.readingsSkippedKnownUUID)",
                "readings.skipped.sameValue": "\(report.readingsSkippedSameValue - before.readingsSkippedSameValue)",
                "skippedOutliers": "\(report.skippedOutliers.count - before.skippedOutliers.count)"
            ]
        )
    }

    // Judged once every reading is written, against all readings of the device, so a run reports
    // a falling value until the user recorded the swap and its reading became the new device's first.
    let unattachedMeters = export.unattachedPhotos.keys.compactMap { imported[$0]?.meterID }
    let falling = try fallingReadings(ofMeters: Set(mapped.map(\.meterID) + unattachedMeters), db)
    var reported: Set<Reading.ID> = []
    for entry in mapped {
        if let found = falling[entry.readingID], reported.insert(found.reading.id).inserted {
            report.possibleDeviceSwaps.append(
                ImportReport.PossibleDeviceSwap(
                    meterID: found.register.meterID,
                    meterName: found.meterName,
                    registerID: found.register.id,
                    registerName: found.register.name,
                    unit: found.register.unit,
                    readingID: found.reading.id,
                    legacyID: entry.datapoint.id,
                    readAt: found.reading.readAt,
                    value: found.reading.value
                )
            )
        }
        // Only photos with a datapoint UUID can be recognized again; every format that has
        // photos also has the UUIDs.
        guard let photo = entry.datapoint.photo, let id = entry.datapoint.id else { continue }
        try queue(photo, of: id, takenAt: entry.datapoint.date, deviceID: entry.deviceID, readingID: entry.readingID, isFalling: falling[entry.readingID] != nil)
    }

    for (datapoint, photo) in export.unattachedPhotos.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
        if let reading = imported[datapoint] {
            try queue(photo, of: datapoint, takenAt: reading.readAt, deviceID: reading.deviceID, readingID: reading.readingID, isFalling: falling[reading.readingID] != nil)
        } else {
            logger.debug("Skipped an old photo", metadata: ["datapoint": "\(datapoint)", "reason": "noReadingYet"])
            report.skippedReferences.append(ImportReport.SkippedReference(legacyID: datapoint, reason: .noReadingYet))
        }
    }

    try writeTariffs(of: export, meterByType: meterByType, calendar: calendar, logger: logger, report: &report, db)
    return (report, photos)
}

/// Writes the old tariffs alone, for the meters an earlier import made; every other table stays
/// as it is, so readings and meters the user deleted since do not come back.
private func writeOnlyTariffs(of export: LegacyExport, logger: Logger, _ db: Database) throws -> ImportReport {
    @Dependency(\.calendar) var calendar

    var report = ImportReport()
    let imported = try importedReadings(db)
    let datapointsByType = Dictionary(grouping: export.datapoints, by: \.consumptionType)
    let metersByType = listMeters(of: export)
    var meterByType: [String: Meter.ID] = [:]
    for consumptionType in Set(datapointsByType.keys).union(metersByType.keys).sorted() {
        let legacyMeter = metersByType[consumptionType]
        let found = try existingMeter(
            for: consumptionType,
            legacyMeter: legacyMeter,
            datapoints: datapointsByType[consumptionType] ?? [],
            imported: imported,
            db
        )
        logger.debug(
            "Looked up the meter of a consumption type",
            metadata: [
                "consumptionType": "\(consumptionType)",
                "meterRule": "\(found.map(\.1.rawValue) ?? "none")",
                "meterID": "\(found.map { "\($0.0.id)" } ?? "none")"
            ]
        )
        if let (meter, _) = found {
            record(meter.id, for: consumptionType, legacyMeter: legacyMeter, in: &meterByType)
        }
    }
    try writeTariffs(of: export, meterByType: meterByType, calendar: calendar, logger: logger, report: &report, db)
    return report
}

/// Maps `consumptionType` to `meterID`, and for a list meter also its own type: the old tariffs name
/// the meter's own type, which a renamed type leaves behind.
private func record(_ meterID: Meter.ID, for consumptionType: String, legacyMeter: LegacyMeter?, in meterByType: inout [String: Meter.ID]) {
    meterByType[consumptionType] = meterID
    if let legacyMeter, meterByType[legacyMeter.consumptionType] == nil {
        meterByType[legacyMeter.consumptionType] = meterID
    }
}

/// Turns each old tariff into a ``Tariff`` with a ``TariffPrice`` for every register of its meter.
///
/// Every tariff is decided on its own and keyed by ``Foundation/UUID/legacyTariff(_:meter:)``, so a
/// run adds only the tariffs an earlier run did not, whatever else that run wrote. A tariff whose
/// meter does not exist yet writes nothing and comes back on the next run. The meter's tariffs this
/// export did not make, such as ones the user entered, win: an old tariff only fills the time
/// before the earliest of them.
private func writeTariffs(
    of export: LegacyExport,
    meterByType: [String: Meter.ID],
    calendar: Calendar,
    logger: Logger,
    report: inout ImportReport,
    _ db: Database
) throws {
    let namedMeters = export.meters + export.tariffMeters
    // Types the export has readings or a meter of: a tariff of any other type outlived its meter.
    let exportTypes = Set(export.datapoints.map(\.consumptionType) + export.meters.map(\.consumptionType))
    let starts = firstDays(of: export.tariffs, calendar: calendar)
    var meterIDs: [UUID: Meter.ID] = [:]
    for tariff in export.tariffs {
        meterIDs[tariff.id] = try findMeterID(of: tariff.consumptionType, meterByType: meterByType, namedMeters: namedMeters, db)
    }
    // The IDs this export's tariffs take on each meter: every other tariff of the meter is someone else's.
    let ownIDs = Dictionary(grouping: meterIDs.map { legacyID, meterID in (meterID, UUID.legacyTariff(legacyID, meter: meterID)) }) { $0.0 }
        .mapValues { Set($0.map(\.1)) }
    var otherStarts: [Meter.ID: [Date?]] = [:]

    for tariff in export.tariffs.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
        var metadata: Logger.Metadata = ["tariff": "\(tariff.id)", "consumptionType": "\(tariff.consumptionType)"]
        func skip(_ reason: ImportReport.SkippedTariff.Reason, _ decision: String) {
            report.skippedTariffs.append(ImportReport.SkippedTariff(legacyID: tariff.id, consumptionType: tariff.consumptionType, reason: reason))
            metadata["decision"] = "skipped: \(decision)"
            logger.debug("Mapped a tariff", metadata: metadata)
        }
        guard let price = millionths(tariff.pricePerUnit), let baseFee = millionths(tariff.basePrice) else {
            skip(.invalidPrice, "invalid price")
            continue
        }
        guard let meterID = meterIDs[tariff.id] else {
            let hasRemovedMeter = !exportTypes.isEmpty && !exportTypes.contains(tariff.consumptionType)
            skip(hasRemovedMeter ? .meterRemoved : .noMeter, hasRemovedMeter ? "meter removed in the previous version" : "no meter")
            continue
        }
        let id = UUID.legacyTariff(tariff.id, meter: meterID)
        let validFrom = starts[tariff.id]
        metadata["tariffID"] = "\(id)"
        metadata["meterID"] = "\(meterID)"
        metadata["validFrom"] = "\(validFrom.map { $0.formatted(.iso8601) } ?? "none")"
        if try Tariff.find(id).fetchCount(db) > 0 {
            report.tariffs.skipped += 1
            metadata["decision"] = "skipped: already imported"
            logger.debug("Mapped a tariff", metadata: metadata)
            continue
        }
        if otherStarts[meterID] == nil {
            let own = ownIDs[meterID] ?? []
            otherStarts[meterID] = try Tariff.where { $0.meterID.eq(meterID) }.fetchAll(db).filter { !own.contains($0.id) }.map(\.validFrom)
        }
        guard liesBefore(validFrom, otherStarts[meterID] ?? []) else {
            skip(.coveredByExistingTariffs, "covered by the meter's other tariffs")
            continue
        }

        try Tariff.insert { Tariff(id: id, meterID: meterID, validFrom: validFrom, baseFeePerMonth: baseFee) }.execute(db)
        // The old app knew one price per meter, so every register gets it.
        let registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
        for register in registers {
            try TariffPrice.insert {
                TariffPrice(id: .legacyTariffPrice(tariff.id, register: register.id), tariffID: id, registerID: register.id, pricePerUnit: price)
            }
            .execute(db)
        }
        report.tariffs.inserted += 1
        metadata["decision"] = "inserted"
        metadata["registers"] = "\(registers.count)"
        logger.debug("Mapped a tariff", metadata: metadata)
    }
    logSharedStarts(of: export.tariffs, meterIDs: meterIDs, starts: starts, logger: logger)
}

/// Whether an old tariff starting at `start` begins before every one of `otherStarts`, the starts of
/// the meter's tariffs the export did not make; `nil` is the earliest start there is.
private func liesBefore(_ start: Date?, _ otherStarts: [Date?]) -> Bool {
    otherStarts.allSatisfy { other in
        guard let other else { return false }
        guard let start else { return true }
        return start < other
    }
}

/// Two old tariffs of a meter that start together leave it to their IDs which one applies; the old
/// app took the one it fetched first. Logged, so a support report shows it.
private func logSharedStarts(of tariffs: [LegacyTariff], meterIDs: [UUID: Meter.ID], starts: [UUID: Date], logger: Logger) {
    let byStart = Dictionary(grouping: tariffs.filter { meterIDs[$0.id] != nil }) { tariff in
        "\(meterIDs[tariff.id].map { "\($0)" } ?? "none") \(starts[tariff.id].map { $0.formatted(.iso8601) } ?? "none")"
    }
    for (key, shared) in byStart.sorted(by: { $0.key < $1.key }) where shared.count > 1 {
        logger.info(
            "Old tariffs of a meter share a start",
            metadata: ["meterAndStart": "\(key)", "tariffs": "\(shared.map(\.id.uuidString).sorted().joined(separator: ", "))"]
        )
    }
}

/// An old amount in millionths of the currency unit; `nil` when it is negative, no finite number,
/// or beyond ``Money/maximum``, all of which the old app's form refused as well.
private func millionths(_ amount: Double) -> Int? {
    guard let value = Int(exactly: (amount * Double(Money.scale)).rounded()), (0...Money.maximum).contains(value) else {
        return nil
    }
    return value
}

/// The start of the first day each old tariff applies, per `consumptionType`, the chain the old
/// app kept per type; a tariff without an entry applies from the beginning:
/// 1. the start of its `startDate`'s day;
/// 2. else the day after the `endDate` of the tariff `previous` names;
/// 3. else, when it has an `endDate`, `nil`: it is the first;
/// 4. else the day after the latest `endDate` of the type's other tariffs, as the old app never
///    wrote `previous` and a new tariff was added without dates after the old one got an end;
/// 5. else `nil`, from the beginning.
///
/// The old app read the dates in the device's calendar, as `calendar` does.
private func firstDays(of tariffs: [LegacyTariff], calendar: Calendar) -> [UUID: Date] {
    let byID = Dictionary(tariffs.map { ($0.id, $0) }) { first, _ in first }
    let byType = Dictionary(grouping: tariffs, by: \.consumptionType)
    func dayAfter(_ date: Date) -> Date? {
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
    }
    var starts: [UUID: Date] = [:]
    for tariff in tariffs {
        if let startDate = tariff.startDate {
            starts[tariff.id] = calendar.startOfDay(for: startDate)
        } else if let endDate = tariff.previous.flatMap({ byID[$0] })?.endDate {
            starts[tariff.id] = dayAfter(endDate)
        } else if tariff.endDate == nil {
            let latestEnd = (byType[tariff.consumptionType] ?? []).filter { $0.id != tariff.id }.compactMap(\.endDate).max()
            starts[tariff.id] = latestEnd.flatMap(dayAfter)
        }
    }
    return starts
}

/// The meter an old tariff of `consumptionType` belongs to: the one this run mapped the type to, else
/// the one an earlier import keyed by the old UUID of the export's meter of that type, else the one
/// keyed by the name-based UUID of the type.
private func findMeterID(
    of consumptionType: String,
    meterByType: [String: Meter.ID],
    namedMeters: [LegacyMeter],
    _ db: Database
) throws -> Meter.ID? {
    if let meterID = meterByType[consumptionType] {
        return meterID
    }
    if let legacyMeter = namedMeters.first(where: { $0.consumptionType == consumptionType }),
       let meter = try Meter.where({ $0.legacyID.eq(legacyMeter.id) }).fetchOne(db) {
        return meter.id
    }
    return try Meter.where { $0.legacyID.eq(UUID.legacyMeter(consumptionType)) }.fetchOne(db)?.id
}

/// Every reading an import made from an old datapoint, by the datapoint's UUID.
private func importedReadings(_ db: Database) throws -> [UUID: ImportedReading] {
    let rows = try Reading
        .where { $0.legacyID.isNot(nil) }
        .join(Register.all) { $0.registerID.eq($1.id) }
        .select { ($0.legacyID, $1.meterID, $0.deviceID, $0.id, $0.readAt) }
        .fetchAll(db)
    var imported: [UUID: ImportedReading] = [:]
    for (legacyID, meterID, deviceID, readingID, readAt) in rows {
        guard let legacyID else { continue }
        imported[legacyID] = ImportedReading(meterID: meterID, deviceID: deviceID, readingID: readingID, readAt: readAt)
    }
    return imported
}

/// The export's own meter of each `consumptionType`.
///
/// The old app re-created a meter for every datapoint type that had none, so a type missing from
/// the list means datapoints and meters come from two exports with a rename in between. When
/// exactly one listed meter has no datapoints, it is the renamed one.
private func listMeters(of export: LegacyExport) -> [String: LegacyMeter] {
    var meters = Dictionary(export.meters.map { ($0.consumptionType, $0) }) { first, _ in first }
    let datapointTypes = Set(export.datapoints.map(\.consumptionType))
    let unlistedTypes = datapointTypes.subtracting(meters.keys)
    let idleMeters = meters.values.filter { !datapointTypes.contains($0.consumptionType) }
    if unlistedTypes.count == 1, let type = unlistedTypes.first, idleMeters.count == 1, let meter = idleMeters.first {
        meters[meter.consumptionType] = nil
        meters[type] = meter
    }
    return meters
}

/// The meter an earlier import made for an old `consumptionType` of this export, if there is one.
///
/// One old meter stays one meter whatever an export calls its type and in which order the exports
/// come in. The first rule that finds a meter wins:
/// 1. `legacyMeter`, the export's own meter of the type: the meter keyed by its old UUID, which
///    survives a rename of the type.
/// 2. The meter holding most readings made from the type's datapoints: for a type without a list
///    meter (CSV), an old UUID no import has keyed yet, and meters imported before the old UUID
///    became the key.
/// 3. The meter keyed by the name-based UUID of the type, as those earlier imports keyed a meter
///    without readings.
///
/// Without a match the caller inserts a meter keyed by the old UUID, or by the name-based one.
private func existingMeter(
    for consumptionType: String,
    legacyMeter: LegacyMeter?,
    datapoints: [LegacyDatapoint],
    imported: [UUID: ImportedReading],
    _ db: Database
) throws -> (Meter, MeterRule)? {
    if let legacyMeter, let meter = try Meter.where({ $0.legacyID.eq(legacyMeter.id) }).fetchOne(db) {
        return (meter, .legacyUUID)
    }
    let readingsPerMeter = Dictionary(grouping: datapoints.compactMap { $0.id.flatMap { imported[$0]?.meterID } }, by: \.self).mapValues(\.count)
    // A tie goes to the lower meter ID, so the choice never depends on dictionary order.
    if let majority = readingsPerMeter.max(by: { ($0.value, $1.key.uuidString) < ($1.value, $0.key.uuidString) }),
       let meter = try Meter.find(majority.key).fetchOne(db) {
        return (meter, .mostReadings)
    }
    return try Meter.where { $0.legacyID.eq(UUID.legacyMeter(consumptionType)) }.fetchOne(db).map { ($0, .nameBasedUUID) }
}

/// Which rule of ``existingMeter(for:legacyMeter:datapoints:imported:_:)`` found a meter, as logged.
private enum MeterRule: String {
    case legacyUUID
    case mostReadings
    case nameBasedUUID
}

/// An old value in the smallest unit: kWh to Wh and m³ to liters are both a factor of 1,000.
private func smallestUnit(_ value: Double) -> Int {
    Int((value * 1_000).rounded())
}

/// The register an import adds an old meter's datapoints to: the one most imported readings are
/// on, so a register a swap brought never takes them; ties go by name, then ID, for a fixed choice.
private func oldSeriesRegister(of meterID: Meter.ID, readings: [Reading], _ db: Database) throws -> Register? {
    let imports = Dictionary(grouping: readings.filter { $0.legacyID != nil }, by: \.registerID).mapValues(\.count)
    return try Register.where { $0.meterID.eq(meterID) }
        .fetchAll(db)
        .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
        .max { imports[$0.id, default: 0] < imports[$1.id, default: 0] }
}

/// The readings of `meterIDs` below the one before them on their device and register
/// (``DeviceSwap/fallingReadings(_:)``), by ID.
private func fallingReadings(ofMeters meterIDs: Set<Meter.ID>, _ db: Database) throws -> [Reading.ID: FallingReading] {
    let names = Dictionary(uniqueKeysWithValues: try Meter.where { $0.id.in(Array(meterIDs)) }.fetchAll(db).map { ($0.id, $0.name) })
    let registers = Dictionary(uniqueKeysWithValues: try Register.where { $0.meterID.in(Array(meterIDs)) }.fetchAll(db).map { ($0.id, $0) })
    let readings = try Reading.where { $0.registerID.in(Array(registers.keys)) }.fetchAll(db)
    var falling: [Reading.ID: FallingReading] = [:]
    for reading in DeviceSwap.fallingReadings(readings) {
        guard let register = registers[reading.registerID] else { continue }
        falling[reading.id] = FallingReading(reading: reading, register: register, meterName: names[register.meterID] ?? "")
    }
    return falling
}
