import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// Another display unit keeps the digits read off a device's display.
    @Suite struct DisplayUnitChangeTests {
        @Dependency(\.defaultDatabase) var database

        /// "Heat" (`UUID(-1)`) with a kWh device `UUID(-1)` replaced by `UUID(-2)`, and "Water"
        /// (`UUID(-2)`) with device `UUID(-3)`; each device has a reading and a suggestion.
        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Heat", kind: .heat)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1), removedAt: .utc(2025, 3, 1))
                    MeterDevice(id: UUID(-2), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Heat", unit: .wattHour)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 12_345, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 12_500, readAt: .utc(2025, 2, 1), source: .photo)
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-2), value: 13_000_000, readAt: .utc(2025, 4, 1), source: .manual)
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud-1",
                        capturedAt: .utc(2025, 2, 1),
                        deviceID: UUID(-1),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 12_500)],
                        tier: .certain,
                        state: .confirmed
                    )
                    PhotoCandidate(
                        id: UUID(-2),
                        photoCloudIdentifier: "cloud-2",
                        capturedAt: .utc(2025, 4, 2),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 13_001_000)],
                        tier: .certain,
                        state: .open
                    )
                    Meter(id: UUID(-2), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-3), meterID: UUID(-2), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1))
                    Register(id: UUID(-2), meterID: UUID(-2), name: "Water", unit: .liter)
                    Reading(id: UUID(-4), registerID: UUID(-2), deviceID: UUID(-3), value: 100_000, readAt: .utc(2025, 1, 1), source: .manual)
                }
            }
        }

        @Test func megawattHoursMultiplyOnlyThisDevicesValues() throws {
            try database.write { db in try DisplayUnitChange.apply(.megawattHour, to: UUID(-1), db) }

            #expect(try displayUnits() == [UUID(-1): .megawattHour, UUID(-2): .kilowattHour, UUID(-3): .kilowattHour])
            expectNoDifference(try readingValues(), [UUID(-1): 12_345_000, UUID(-2): 12_500_000, UUID(-3): 13_000_000, UUID(-4): 100_000])
            expectNoDifference(try candidateValues(), [UUID(-1): [12_500_000], UUID(-2): [13_001_000]])
        }

        @Test func kilowattHoursDivideRoundingHalfAwayFromZero() throws {
            try database.write { db in
                try MeterDevice.find(UUID(-2)).update { $0.displayUnit = MeterDevice.DisplayUnit.megawattHour }.execute(db)
                try Reading.find(UUID(-3)).update { $0.value = 13_000_500 }.execute(db)
            }

            try database.write { db in try DisplayUnitChange.apply(.kilowattHour, to: UUID(-2), db) }

            #expect(try displayUnits()[UUID(-2)] == .kilowattHour)
            #expect(try readingValues()[UUID(-3)] == 13_001)
            #expect(try candidateValues()[UUID(-2)] == [13_001])
        }

        @Test func aValueTooLargeForMegawattHoursThrowsAndTheTransactionRollsBack() throws {
            try database.write { db in try Reading.find(UUID(-2)).update { $0.value = 10_000_000_000_000_000 }.execute(db) }

            #expect(throws: DisplayUnitChange.Failure.valueTooLarge) {
                try database.write { db in try DisplayUnitChange.apply(.megawattHour, to: UUID(-1), db) }
            }

            #expect(try displayUnits()[UUID(-1)] == .kilowattHour)
            #expect(try readingValues()[UUID(-1)] == 12_345)
        }

        @Test func aWaterMetersDeviceChangesOnlyItsColumn() throws {
            try database.write { db in try DisplayUnitChange.apply(.megawattHour, to: UUID(-3), db) }

            #expect(try displayUnits()[UUID(-3)] == .megawattHour)
            #expect(try readingValues()[UUID(-4)] == 100_000)
        }

        private func displayUnits() throws -> [MeterDevice.ID: MeterDevice.DisplayUnit] {
            try database.read { db in Dictionary(uniqueKeysWithValues: try MeterDevice.fetchAll(db).map { ($0.id, $0.displayUnit) }) }
        }

        private func readingValues() throws -> [Reading.ID: Int] {
            try database.read { db in Dictionary(uniqueKeysWithValues: try Reading.fetchAll(db).map { ($0.id, $0.value) }) }
        }

        private func candidateValues() throws -> [PhotoCandidate.ID: [Int]] {
            try database.read { db in Dictionary(uniqueKeysWithValues: try PhotoCandidate.fetchAll(db).map { ($0.id, $0.readValues.map(\.value)) }) }
        }
    }
}
