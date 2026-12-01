import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// A device that a replacement put on the wrong meter moves to a meter of its own.
    @Suite struct DeviceDetachTests {
        @Dependency(\.defaultDatabase) var database
        @Dependency(\.uuid) var uuid

        /// "Electricity" (`UUID(-1)`) with HT and NT on its first device, replaced on 1 March 2025 by
        /// a device showing MWh with one register "Total".
        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity, latitude: 52.5, longitude: 13.4, legacyID: UUID(-50))
                    MeterDevice(
                        id: UUID(-1),
                        meterID: UUID(-1),
                        serialNumber: "OLD",
                        integerDigits: 6,
                        fractionDigits: 1,
                        installedAt: .utc(2024, 1, 1),
                        removedAt: .utc(2025, 3, 1)
                    )
                    MeterDevice(
                        id: UUID(-2),
                        meterID: UUID(-1),
                        serialNumber: "NEW",
                        integerDigits: 6,
                        fractionDigits: 0,
                        installedAt: .utc(2025, 3, 1),
                        displayUnit: .megawattHour
                    )
                    Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
                    Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
                    Register(id: UUID(-3), meterID: UUID(-1), name: "Total", unit: .wattHour)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-2), registerID: UUID(-2), deviceID: UUID(-1), value: 500_000, readAt: .utc(2025, 1, 1), source: .manual)
                    Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 1_100_000, readAt: .utc(2025, 3, 1), source: .manual)
                    Reading(id: UUID(-4), registerID: UUID(-3), deviceID: UUID(-2), value: 0, readAt: .utc(2025, 3, 1), source: .manual)
                    Reading(id: UUID(-5), registerID: UUID(-3), deviceID: UUID(-2), value: 100_000, readAt: .utc(2025, 4, 1), source: .photo)
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-5), image: Data([1]))
                    MeterReference(id: UUID(-1), deviceID: UUID(-2), image: Data([1]), featurePrint: Data([1]), visionRevision: 2)
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 1_000_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-3), pricePerUnit: 300_000)
                    PhotoCandidate(
                        id: UUID(-1),
                        photoCloudIdentifier: "cloud-1",
                        capturedAt: .utc(2025, 4, 15),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-3), value: 110_000)],
                        tier: .certain,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(-2),
                        photoCloudIdentifier: "cloud-2",
                        capturedAt: .utc(2025, 4, 16),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_200_000)],
                        tier: .probable,
                        state: .open
                    )
                }
            }
        }

        @Test func theCurrentDeviceTakesItsDataToANewMeterAndTheOneBeforeIsCurrentAgain() throws {
            try database.write { db in
                try DeviceDetach.detach(UUID(-2), into: UUID(-9), named: "Electricity 2", uuid: uuid, db)
            }

            let (meters, devices, registers, readings, candidates, tariffs) = try database.read { db in
                (
                    try Meter.order(by: \.name).fetchAll(db),
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Register.where { $0.meterID.eq(UUID(-9)) }.fetchAll(db),
                    try Reading.where { $0.deviceID.eq(UUID(-2)) }.order(by: \.readAt).fetchAll(db),
                    try PhotoCandidate.order(by: \.id).fetchAll(db),
                    try Tariff.fetchAll(db)
                )
            }
            expectNoDifference(
                meters,
                [
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity, latitude: 52.5, longitude: 13.4, legacyID: UUID(-50)),
                    Meter(id: UUID(-9), name: "Electricity 2", kind: .electricity, latitude: 52.5, longitude: 13.4)
                ]
            )
            expectNoDifference(devices.map(\.meterID), [UUID(-1), UUID(-9)])
            expectNoDifference(devices.map(\.removedAt), [nil, nil])
            expectNoDifference(devices.map(\.displayUnit), [.kilowattHour, .megawattHour])
            expectNoDifference(registers, [Register(id: UUID(0), meterID: UUID(-9), name: "Total", unit: .wattHour)])
            expectNoDifference(readings.map(\.registerID), [UUID(0), UUID(0)])
            // HT was never read on the new device, so the user picks a register on confirmation.
            expectNoDifference(candidates.map { $0.readValues.map(\.registerID) }, [[UUID(0)], [nil]])
            expectNoDifference(candidates.map(\.deviceID), [UUID(-2), UUID(-2)])
            expectNoDifference(tariffs.map(\.meterID), [UUID(-1)])
            #expect(try database.read { try ReadingPhoto.find(UUID(-1)).fetchOne($0)?.readingID } == UUID(-5))
            #expect(try database.read { try MeterReference.find(UUID(-1)).fetchOne($0)?.deviceID } == UUID(-2))
            #expect(try database.read { try Register.where { $0.meterID.eq(UUID(-1)) }.fetchCount($0) } == 3)
        }

        @Test func anEarlierDeviceGoesAndTheNextOneStaysCurrent() throws {
            try database.write { db in
                try DeviceDetach.detach(UUID(-1), into: UUID(-9), named: "Electricity 2", uuid: uuid, db)
            }

            let (devices, registers, readings) = try database.read { db in
                (
                    try MeterDevice.order(by: \.installedAt).fetchAll(db),
                    try Register.where { $0.meterID.eq(UUID(-9)) }.order(by: \.name).fetchAll(db),
                    try Reading.where { $0.deviceID.eq(UUID(-1)) }.order(by: \.id).fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.meterID), [UUID(-9), UUID(-1)])
            expectNoDifference(devices.map(\.removedAt), [nil, nil])
            expectNoDifference(registers.map(\.name), ["HT", "NT"])
            expectNoDifference(readings.map(\.registerID), [UUID(0), UUID(1), UUID(0)])
        }

        @Test func aDeviceWithoutReadingsTakesCopiesOfEveryRegister() throws {
            try database.write { db in
                try Reading.where { $0.deviceID.eq(UUID(-2)) }.delete().execute(db)
                try DeviceDetach.detach(UUID(-2), into: UUID(-9), named: "Electricity 2", uuid: uuid, db)
            }

            let names = try database.read { db in try Register.where { $0.meterID.eq(UUID(-9)) }.order(by: \.name).fetchAll(db).map(\.name) }
            #expect(names == ["HT", "NT", "Total"])
        }

        @Test func aMetersOnlyDeviceStays() throws {
            try database.write { db in try MeterDevice.find(UUID(-1)).delete().execute(db) }

            #expect(throws: DeviceDetach.Failure.onlyDevice) {
                try database.write { db in try DeviceDetach.detach(UUID(-2), into: UUID(-9), named: "Electricity 2", uuid: uuid, db) }
            }
        }
    }
}
