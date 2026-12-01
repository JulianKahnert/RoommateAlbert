import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// A meter kept as a second one after its replacement joins the meter that replaced it.
    @Suite struct MeterMergeTests {
        @Dependency(\.defaultDatabase) var database
        @Dependency(\.uuid) var uuid

        /// "Water" (`UUID(-1)`) replaced "Water old" (`UUID(-2)`) on 1 March 2025; "Gas" is another kind.
        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "NEW", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Water", unit: .liter)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 0, readAt: .utc(2025, 3, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 5_000, readAt: .utc(2025, 4, 1), source: .manual)
                    Tariff(id: UUID(-1), meterID: UUID(-1), validFrom: .utc(2025, 3, 1), baseFeePerMonth: 1_000_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 4_000_000)

                    Meter(id: UUID(-2), name: "Water old", kind: .coldWater, legacyID: UUID(-50))
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "OLD", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-2), meterID: UUID(-2), name: "water", unit: .liter)
                    Register(id: UUID(-3), meterID: UUID(-2), name: "Garden", unit: .liter)
                    Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-2), value: 100_000, readAt: .utc(2024, 6, 1), source: .import)
                    Reading(id: UUID(-4), registerID: UUID(-2), deviceID: UUID(-2), value: 120_000, readAt: .utc(2025, 2, 1), source: .import)
                    Reading(id: UUID(-5), registerID: UUID(-3), deviceID: UUID(-2), value: 1_000, readAt: .utc(2025, 2, 1), source: .import)
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-3), image: Data([1]))
                    MeterReference(id: UUID(-1), deviceID: UUID(-2), image: Data([1]), featurePrint: Data([1]), visionRevision: 2)
                    Tariff(id: UUID(-2), meterID: UUID(-2), baseFeePerMonth: 900_000)
                    TariffPrice(id: UUID(-2), tariffID: UUID(-2), registerID: UUID(-2), pricePerUnit: 3_000_000)
                    TariffPrice(id: UUID(-3), tariffID: UUID(-2), registerID: UUID(-3), pricePerUnit: 2_000_000)
                    // Taken after the replacement, still suggested for the old meter.
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud-1",
                        capturedAt: .utc(2025, 3, 15),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-2), value: 2_000)],
                        tier: .probable,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(-2),
                        photoCloudIdentifier: "cloud-2",
                        capturedAt: .utc(2025, 2, 1),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-3), value: 1_000)],
                        tier: .certain,
                        state: .confirmed
                    )

                    Meter(id: UUID(-3), name: "Gas", kind: .gas)
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Gas", unit: .liter)
                }
            }
        }

        @Test func registersMatchByNameRegardlessOfCase() {
            let other = [register(-2, "water", meter: -2), register(-3, "Garden", meter: -2)]
            let registers = [register(-1, " Water ", meter: -1)]

            #expect(MeterMerge.registersMatchedByName(other, to: registers) == [UUID(-2): UUID(-1)])
        }

        @Test func thisMetersTariffFromTheBeginningStartsWithItsFirstDevice() throws {
            // Added in the app with a tariff "from the beginning"; the old meter's own starts later.
            try database.write { db in
                try Tariff.find(UUID(-1)).update { $0.validFrom = #bind(nil) }.execute(db)
                try Tariff.find(UUID(-2)).update { $0.validFrom = #bind(.utc(2024, 7, 1)) }.execute(db)
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1)], calendar: .utcGregorian, uuid: uuid, db)
            }

            let tariffs = try database.read { db in try Tariff.order(by: \.id).fetchAll(db) }
            #expect(tariffs.map(\.validFrom) == [.utc(2025, 3, 1), .utc(2024, 7, 1)])
        }

        @Test func aTariffStartingOnTheFirstDevicesDayLeavesTheOneFromTheBeginningWhereItWas() throws {
            // Moving the earlier one onto 1 March would give the meter two tariffs starting that day.
            try database.write { db in
                try db.seed { Tariff(id: UUID(-3), meterID: UUID(-1), baseFeePerMonth: 800_000) }
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1)], calendar: .utcGregorian, uuid: uuid, db)
            }

            let starts = try database.read { db in try Tariff.where { $0.id.in([UUID(-1), UUID(-3)]) }.fetchAll(db) }
            #expect(Dictionary(uniqueKeysWithValues: starts.map { ($0.id, $0.validFrom) }) == [UUID(-1): .utc(2025, 3, 1), UUID(-3): nil])
        }

        @Test func mergingMovesEverythingOfTheOtherMeterHereAndDeletesIt() throws {
            try database.write { db in
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1)], calendar: .utcGregorian, uuid: uuid, db)
            }

            let (meters, devices, registers, readings, tariffs, prices) = try database.read { db in
                (
                    try Meter.order(by: \.name).fetchAll(db),
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Register.where { $0.meterID.eq(UUID(-1)) }.order(by: \.name).fetchAll(db),
                    try Reading.order(by: \.id).fetchAll(db),
                    try Tariff.order(by: \.id).fetchAll(db),
                    try TariffPrice.order(by: \.id).fetchAll(db)
                )
            }
            expectNoDifference(
                meters,
                [Meter(id: UUID(-3), name: "Gas", kind: .gas), Meter(id: UUID(-1), name: "Water", kind: .coldWater, legacyID: UUID(-50))]
            )
            // The old meter's device comes first and ends where this meter's begins.
            expectNoDifference(
                devices,
                [
                    MeterDevice(
                        id: UUID(-2),
                        meterID: UUID(-1),
                        serialNumber: "OLD",
                        integerDigits: 5,
                        fractionDigits: 3,
                        installedAt: .utc(2024, 1, 1),
                        removedAt: .utc(2025, 3, 1)
                    ),
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "NEW", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 1))
                ]
            )
            // "Garden" has no match, so it comes over as a register of its own.
            expectNoDifference(
                registers,
                [Register(id: UUID(0), meterID: UUID(-1), name: "Garden", unit: .liter), Register(id: UUID(-1), meterID: UUID(-1), name: "Water", unit: .liter)]
            )
            expectNoDifference(readings.map(\.registerID), [UUID(-1), UUID(-1), UUID(-1), UUID(-1), UUID(0)])
            expectNoDifference(readings.map(\.deviceID), [UUID(-1), UUID(-1), UUID(-2), UUID(-2), UUID(-2)])
            expectNoDifference(tariffs.map(\.meterID), [UUID(-1), UUID(-1)])
            expectNoDifference(prices.map(\.registerID), [UUID(-1), UUID(-1), UUID(0)])
            #expect(try database.read { try ReadingPhoto.find(UUID(-1)).fetchCount($0) } == 1)
            #expect(try database.read { try MeterReference.find(UUID(-1)).fetchOne($0)?.deviceID } == UUID(-2))
        }

        @Test func suggestionsFollowTheirRegistersAndTheDeviceOfTheirDate() throws {
            try database.write { db in
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1)], calendar: .utcGregorian, uuid: uuid, db)
            }

            let candidates = try database.read { db in try PhotoCandidate.order(by: \.id).fetchAll(db) }
            expectNoDifference(candidates.map(\.deviceID), [UUID(-1), UUID(-2)])
            expectNoDifference(candidates.map { $0.readValues.map(\.registerID) }, [[UUID(-1)], [UUID(0)]])
        }

        @Test func twoRegistersOnOneKeepOnePricePerTariff() throws {
            try database.write { db in
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1), UUID(-3): UUID(-1)], calendar: .utcGregorian, uuid: uuid, db)
            }

            let prices = try database.read { db in try TariffPrice.where { $0.tariffID.eq(UUID(-2)) }.fetchAll(db) }
            #expect(prices.map(\.registerID) == [UUID(-1)])
            #expect(prices.count == 1)
        }

        @Test func aLegacyIDOfItsOwnStays() throws {
            try database.write { db in
                try Meter.find(UUID(-1)).update { $0.legacyID = #bind(UUID(-60)) }.execute(db)
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [:], calendar: .utcGregorian, uuid: uuid, db)
            }

            #expect(try database.read { try Meter.find(UUID(-1)).fetchOne($0)?.legacyID } == UUID(-60))
        }

        @Test func theOtherMetersDevicesEndBeforeThisMetersFirstDataAndCoverTheirOwn() throws {
            // This meter was added in the app on 1 June with a reading typed in for 15 February;
            // the old one was added on 1 July with readings back to 2024.
            try database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.installedAt = #bind(.utc(2025, 6, 1)) }.execute(db)
                try Reading.insert {
                    Reading(id: UUID(-6), registerID: UUID(-1), deviceID: UUID(-1), value: 0, readAt: .utc(2025, 2, 15), source: .manual)
                }
                .execute(db)
                try MeterDevice.find(UUID(-2)).update { $0.installedAt = #bind(.utc(2025, 7, 1)) }.execute(db)
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [:], calendar: .utcGregorian, uuid: uuid, db)
            }

            let devices = try database.read { db in try MeterDevice.order(by: \.installedAt).fetchAll(db) }
            expectNoDifference(devices.map(\.id), [UUID(-2), UUID(-1)])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 6, 1), .utc(2025, 2, 15)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 2, 15), nil])
        }

        @Test func aMeterOfAnotherKindItselfOrAForeignRegisterIsRefused() throws {
            #expect(throws: MeterMerge.Failure.notMergeable) {
                try database.write { db in try MeterMerge.merge(UUID(-3), into: UUID(-1), registers: [:], calendar: .utcGregorian, uuid: uuid, db) }
            }
            #expect(throws: MeterMerge.Failure.notMergeable) {
                try database.write { db in try MeterMerge.merge(UUID(-1), into: UUID(-1), registers: [:], calendar: .utcGregorian, uuid: uuid, db) }
            }
            #expect(throws: MeterMerge.Failure.unknownRegister) {
                try database.write { db in try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-4)], calendar: .utcGregorian, uuid: uuid, db) }
            }
            #expect(try database.read { try Meter.fetchCount($0) } == 3)
        }

        private func register(_ id: Int, _ name: String, meter: Int) -> Register {
            Register(id: UUID(id), meterID: UUID(meter), name: name, unit: .liter)
        }
    }
}
