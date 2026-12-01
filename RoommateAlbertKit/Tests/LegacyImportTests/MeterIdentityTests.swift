import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
@testable import LegacyImport
import Models
import Testing
import TestSupport

extension BaseSuite {
    /// One old meter stays one meter, whatever an export calls its `consumptionType` and in which
    /// order the exports come in.
    @Suite struct MeterIdentityTests {
        let importer = LegacyImporter.liveValue

        static let meterID = UUID(-10)

        /// The old app after the user renamed "Water" to "Water (old)": the meter kept its UUID,
        /// and the datapoints were renamed with it.
        static let renamed = LegacyExport(
            meters: [LegacyMeter(id: meterID, consumptionType: "Water (old)", unit: .cubicMeter, symbol: "drop")],
            datapoints: Array(datapoints(typed: "Water (old)").dropLast())
        )

        /// The same datapoints as an export from before the rename holds them, plus a later one
        /// the renamed export lacks.
        static func datapoints(typed consumptionType: String) -> [LegacyDatapoint] {
            [
                LegacyDatapoint(id: UUID(-1), consumptionType: consumptionType, date: .utc(2023, 1, 1), value: 100, comment: ""),
                LegacyDatapoint(id: UUID(-2), consumptionType: consumptionType, date: .utc(2023, 2, 1), value: 110, comment: ""),
                LegacyDatapoint(id: UUID(-3), consumptionType: consumptionType, date: .utc(2023, 3, 1), value: 120, comment: "")
            ]
        }

        static func oneWaterMeter(named name: String) -> Tables {
            Tables(
                meters: [Meter(id: UUID(0), name: name, kind: .coldWater, legacyID: meterID)],
                devices: [MeterDevice(id: UUID(1), meterID: UUID(0), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2023, 1, 1))],
                registers: [Register(id: UUID(2), meterID: UUID(0), name: "Main", unit: .liter)],
                readings: [
                    Reading(id: UUID(3), registerID: UUID(2), deviceID: UUID(1), value: 100_000, readAt: .utc(2023, 1, 1), source: .import, legacyID: UUID(-1)),
                    Reading(id: UUID(4), registerID: UUID(2), deviceID: UUID(1), value: 110_000, readAt: .utc(2023, 2, 1), source: .import, legacyID: UUID(-2)),
                    Reading(id: UUID(5), registerID: UUID(2), deviceID: UUID(1), value: 120_000, readAt: .utc(2023, 3, 1), source: .import, legacyID: UUID(-3))
                ]
            )
        }

        func importInOrder(renamedFirst: Bool, _ other: LegacyExport) async throws {
            for export in renamedFirst ? [Self.renamed, other] : [other, Self.renamed] {
                _ = try await importer.run(source: InMemorySource(export: export))
            }
        }

        @Test(arguments: [(true, "Water (old)"), (false, "Water")])
        func olderBackupAddsToTheMeterWithTheSameOldUUID(renamedFirst: Bool, name: String) async throws {
            let olderBackup = LegacyExport(
                meters: [LegacyMeter(id: Self.meterID, consumptionType: "Water", unit: .cubicMeter, symbol: "drop")],
                datapoints: Self.datapoints(typed: "Water")
            )

            try await importInOrder(renamedFirst: renamedFirst, olderBackup)

            // The first import names the meter; a later one never renames it.
            expectNoDifference(try Tables.fetch(), Self.oneWaterMeter(named: name))
        }

        @Test(arguments: [true, false])
        func olderDatapointsBesideTheRenamedMeterListStayOneMeterInEitherOrder(renamedFirst: Bool) async throws {
            // A datapoints file of an older export dropped into a newer export folder.
            let mixed = LegacyExport(meters: Self.renamed.meters, datapoints: Self.datapoints(typed: "Water"))

            try await importInOrder(renamedFirst: renamedFirst, mixed)

            expectNoDifference(try Tables.fetch(), Self.oneWaterMeter(named: "Water (old)"))
        }

        @Test func csvTypedWithTheOldNameLandsOnTheMeterHoldingItsReadings() async throws {
            _ = try await importer.run(source: InMemorySource(export: Self.renamed))
            let report = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: Self.datapoints(typed: "Water"))))

            #expect(report.meters == .init(skipped: 1))
            #expect(report.readings == .init(inserted: 1, skipped: 2))
            expectNoDifference(try Tables.fetch(), Self.oneWaterMeter(named: "Water (old)"))
        }

        @Test func meterAnEarlierImportKeyedByItsTypeGetsTheReadingsOfItsOldUUID() async throws {
            // Without a meter list the type keys the meter, as every import did before the old
            // meter UUID became the key.
            _ = try await importer.run(source: InMemorySource(export: LegacyExport(datapoints: Self.renamed.datapoints)))
            let olderBackup = LegacyExport(
                meters: [LegacyMeter(id: Self.meterID, consumptionType: "Water", unit: .cubicMeter, symbol: "drop")],
                datapoints: Self.datapoints(typed: "Water")
            )

            let report = try await importer.run(source: InMemorySource(export: olderBackup))

            #expect(report.meters == .init(skipped: 1))
            let tables = try Tables.fetch()
            #expect(tables.meters.map(\.legacyID) == [.legacyMeter("Water (old)")])
            #expect(tables.readings.map(\.legacyID) == [UUID(-1), UUID(-2), UUID(-3)])
        }

        @Test func reimportedBackupReusesTheMetersAnEarlierImportKeyedByTheirType() async throws {
            @Dependency(\.defaultDatabase) var database
            let earlier = [
                Meter(id: UUID(-1), name: "Heizung", kind: .heat, legacyID: .legacyMeter("Heizung")),
                Meter(id: UUID(-2), name: "Electricity", kind: .electricity, legacyID: .legacyMeter("electricity")),
                Meter(id: UUID(-3), name: "Water", kind: .coldWater, legacyID: .legacyMeter("water"))
            ]
            try await database.write { db in
                try Meter.insert { earlier }.execute(db)
            }

            let report = try await importer.run(source: JSONBackupSource(url: Fixture.jsonBackup))

            #expect(report.meters == .init(skipped: 3))
            #expect(report.readings == .init(inserted: 8))
            #expect(Set(try Tables.fetch().meters) == Set(earlier))
        }
    }
}
