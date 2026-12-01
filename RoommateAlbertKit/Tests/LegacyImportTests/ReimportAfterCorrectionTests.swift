import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import LegacyImport
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// The old data can be imported again after the user corrected a replacement: nothing a
    /// correction moved or deleted comes back (ADR-006).
    @Suite struct ReimportAfterCorrectionTests {
        @Dependency(\.defaultDatabase) var database
        @Dependency(\.uuid) var uuid
        let importer = LegacyImporter.liveValue

        @Test func aReRunAfterKeepingTheNewDeviceAsItsOwnMeterAddsNoMeterAndNoReading() async throws {
            let source = FolderExportSource(url: Fixture.folderExport)
            _ = try await importer.run(source: source)
            let falling = Expected.fallingReading
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: falling.meterID,
                        date: falling.readAt,
                        newDevice: MeterDevice(id: UUID(-1), meterID: falling.meterID, integerDigits: 6, fractionDigits: 2, installedAt: falling.readAt)
                    ),
                    uuid: uuid,
                    db
                )
                try DeviceDetach.detach(UUID(-1), into: UUID(-50), named: "Electricity 2", uuid: uuid, db)
            }
            let corrected = try Tables.fetch()

            let report = try await importer.run(source: source)

            #expect(report.meters.inserted == 0)
            #expect(report.readings.inserted == 0)
            expectNoDifference(report.possibleDeviceSwaps, [])
            let after = try Tables.fetch()
            expectNoDifference(after.meters, corrected.meters)
            expectNoDifference(after.devices, corrected.devices)
            expectNoDifference(after.readings, corrected.readings)
            // The falling datapoint's photo shows the new meter, so it becomes a reference there.
            #expect(after.references.first { $0.id == .legacyReference(Fixture.datapoint(4)) }?.deviceID == UUID(-1))
        }

        @Test func aReRunAfterMergingTheImportedMeterIntoItsSuccessorAddsNoMeterAndNoReading() async throws {
            let source = JSONBackupSource(url: Fixture.jsonBackup)
            _ = try await importer.run(source: source)
            // The new meter, kept as a second one in the app before replacements could be recorded.
            try await database.write { db in
                try Meter.insert { Meter(id: UUID(-60), name: "Electricity new", kind: .electricity) }.execute(db)
                try MeterDevice.insert {
                    MeterDevice(id: UUID(-61), meterID: UUID(-60), integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1))
                }
                .execute(db)
                try Register.insert { Register(id: UUID(-62), meterID: UUID(-60), name: "Main", unit: .wattHour) }.execute(db)
                try Reading.insert {
                    Reading(id: UUID(-63), registerID: UUID(-62), deviceID: UUID(-61), value: 5_000, readAt: .utc(2025, 2, 1), source: .manual)
                }
                .execute(db)
                try MeterMerge.merge(Expected.fallingReading.meterID, into: UUID(-60), registers: [Expected.fallingReading.registerID: UUID(-62)], calendar: .utcGregorian, uuid: uuid, db)
            }
            let merged = try Tables.fetch()

            let report = try await importer.run(source: source)

            #expect(report.meters.inserted == 0)
            #expect(report.readings.inserted == 0)
            let after = try Tables.fetch()
            expectNoDifference(after.meters, merged.meters)
            expectNoDifference(after.devices, merged.devices)
            expectNoDifference(after.readings, merged.readings)
            #expect(after.meters.first { $0.id == UUID(-60) }?.legacyID == Fixture.electricity)
        }
    }
}
