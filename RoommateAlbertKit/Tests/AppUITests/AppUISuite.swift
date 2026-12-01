@testable import AppUI
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

/// Every reducer suite extends this one: a migrated in-memory database with the seed below,
/// incrementing UUIDs, a fixed clock, and a UTC calendar with an English locale.
///
/// The seed, with daily rates the plausibility check learns from:
/// - Electricity (`UUID(-1)`), device `UUID(-1)`, HT `UUID(-1)` at 5 kWh/day, NT `UUID(-2)` at 2 kWh/day
/// - Water (`UUID(-2)`), device `UUID(-2)`, one register `UUID(-3)` at 100 l/day
/// - open candidates: HT plausible (`UUID(-1)`), NT too low (`UUID(-2)`), water without a register
///   (`UUID(-3)`); a rejected one (`UUID(-4)`) and a dismissed one (`UUID(-5)`) never show
@Suite(
    .dependencies {
        $0.uuid = .incrementing
        $0.date.now = .utc(2025, 7, 10, hour: 9)
        $0.calendar = .utcGregorian
        $0.timeZone = .gmt
        $0.locale = Locale(identifier: "en_US")
        // `AppFeature.task` records the end of every sync; a suite about the sync overrides it.
        $0[CloudSyncClient.self].isSynchronizing = { .finished }
        $0[CloudSyncClient.self].localRecords = { [] }
        $0[CloudSyncClient.self].cloudRecords = { [] }
        try $0.bootstrapDatabase(at: ":memory:")
        try $0.defaultDatabase.write { db in
            try db.seed {
                Meter(id: UUID(-1), name: "Electricity", kind: .electricity)
                MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "E-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1))
                Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
                Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
                Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 1_155_000, readAt: .utc(2025, 2, 1), source: .photo)
                Reading(id: UUID(-3), registerID: UUID(-1), deviceID: UUID(-1), value: 1_295_000, readAt: .utc(2025, 3, 1), source: .photo)
                Reading(id: UUID(-4), registerID: UUID(-2), deviceID: UUID(-1), value: 500_000, readAt: .utc(2025, 1, 1), source: .manual)
                Reading(id: UUID(-5), registerID: UUID(-2), deviceID: UUID(-1), value: 562_000, readAt: .utc(2025, 2, 1), source: .photo)
                Reading(id: UUID(-6), registerID: UUID(-2), deviceID: UUID(-1), value: 618_000, readAt: .utc(2025, 3, 1), source: .photo)

                Meter(id: UUID(-2), name: "Water", kind: .coldWater)
                MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "W-1", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1))
                Register(id: UUID(-3), meterID: UUID(-2), name: "Water", unit: .liter)
                Reading(id: UUID(-7), registerID: UUID(-3), deviceID: UUID(-2), value: 100_000, readAt: .utc(2025, 1, 1), source: .manual)
                Reading(id: UUID(-8), registerID: UUID(-3), deviceID: UUID(-2), value: 105_900, readAt: .utc(2025, 3, 1), source: .manual)

                PhotoCandidate(
                    id: UUID(-1),
                    photoCloudIdentifier: "cloud-ht",
                    capturedAt: .utc(2025, 3, 2),
                    deviceID: UUID(-1),
                    readSerialNumber: "E-1",
                    readValues: [
                        PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: "1.8.1", value: 1_300_000, boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06))
                    ],
                    tier: .certain,
                    state: .open
                )
                PhotoCandidate(
                    id: UUID(-2),
                    photoCloudIdentifier: "cloud-nt",
                    capturedAt: .utc(2025, 3, 3),
                    deviceID: UUID(-1),
                    readSerialNumber: "E-1",
                    readValues: [PhotoCandidate.ReadValue(registerID: UUID(-2), obisCode: "1.8.2", value: 600_000)],
                    tier: .certain,
                    state: .open
                )
                PhotoCandidate(
                    id: UUID(-3),
                    photoCloudIdentifier: "cloud-water",
                    capturedAt: .utc(2025, 3, 4),
                    deviceID: UUID(-2),
                    distance: 0.3,
                    readValues: [PhotoCandidate.ReadValue(value: 106_200)],
                    tier: .probable,
                    state: .open
                )
                PhotoCandidate(
                    id: UUID(-4),
                    photoCloudIdentifier: "cloud-other-meter",
                    capturedAt: .utc(2025, 3, 5),
                    readSerialNumber: "X-9",
                    tier: .rejected,
                    state: .open
                )
                PhotoCandidate(
                    id: UUID(-5),
                    photoCloudIdentifier: "cloud-dismissed",
                    capturedAt: .utc(2025, 3, 6),
                    deviceID: UUID(-1),
                    readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_310_000)],
                    tier: .certain,
                    state: .dismissed
                )
            }
        }
    }
)
struct AppUISuite {}

extension AppUISuite {
    /// Adds reference photos to the electricity device `UUID(-1)`, oldest first.
    static func addReferences(_ images: Data...) async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { db in
            for (offset, image) in images.enumerated() {
                try MeterReference.insert {
                    MeterReference(id: UUID(-10 - offset), deviceID: UUID(-1), image: image, featurePrint: Data([0]), visionRevision: 2)
                }
                .execute(db)
            }
        }
    }
}

extension MeterSwapFeature.State {
    /// The Meter Replacement sheet for the seeded electricity meter, spelled out from the seed; the
    /// history comes from the database as it stands, as the sheet loads it.
    static func seededElectricity(_ prefill: MeterSwapFeature.Prefill) throws -> Self {
        let device = MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "E-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1))
        let registers = [
            Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour),
            Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
        ]
        return try seeded(Meter(id: UUID(-1), name: "Electricity", kind: .electricity), device: device, registers: registers, prefill: prefill)
    }

    /// The Meter Replacement sheet for the seeded water meter, spelled out from the seed; the
    /// history comes from the database as it stands, as the sheet loads it.
    static func seededWater(_ prefill: MeterSwapFeature.Prefill) throws -> Self {
        let device = MeterDevice(id: UUID(-2), meterID: UUID(-2), serialNumber: "W-1", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1))
        let registers = [Register(id: UUID(-3), meterID: UUID(-2), name: "Water", unit: .liter)]
        return try seeded(Meter(id: UUID(-2), name: "Water", kind: .coldWater), device: device, registers: registers, prefill: prefill)
    }

    // Both seeded meters have one device, installed with their first reading on 1 January 2025.
    private static func seeded(_ meter: Meter, device: MeterDevice, registers: [Register], prefill: MeterSwapFeature.Prefill) throws -> Self {
        @Dependency(\.defaultDatabase) var database
        var state = Self(
            meter: meter,
            currentDevice: device,
            registers: registers,
            prefill: prefill,
            firstDevice: device,
            meterRegisters: registers
        )
        state.devices = [device]
        state.earliestDate = .utc(2025, 1, 1)
        state.knownSerialNumbers = [device.serialNumber.map(SerialNumber.normalized) ?? ""]
        let opened = state
        return try database.read { db in
            var loaded = opened
            try loaded.loadHistory(db)
            return loaded
        }
    }
}
