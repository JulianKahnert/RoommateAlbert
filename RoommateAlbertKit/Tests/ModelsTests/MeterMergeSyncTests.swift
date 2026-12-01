import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite.CloudSyncTests {
    /// Another phone deletes the merged meter before it applies the rest of the batch, and its
    /// cascade takes every row of that meter that arrives without a change of its own.
    @Test func mergingQueuesAChangeForEveryRowTheDeletedMeterWouldCascadeTo() throws {
        try withDependencies {
            try $0.bootstrapCloudSync(startImmediately: false) { _ in }
        } operation: {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Water", unit: .liter)

                    Meter(id: UUID(-2), name: "Water old", kind: .coldWater)
                    MeterDevice(id: UUID(-2), meterID: UUID(-2), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-2), meterID: UUID(-2), name: "Water", unit: .liter)
                    Register(id: UUID(-3), meterID: UUID(-2), name: "Garden", unit: .liter)
                    Reading(id: UUID(-1), registerID: UUID(-2), deviceID: UUID(-2), value: 100_000, readAt: .utc(2024, 6, 1), source: .import)
                    Reading(id: UUID(-2), registerID: UUID(-3), deviceID: UUID(-2), value: 1_000, readAt: .utc(2024, 6, 1), source: .import)
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-1), image: Data([1]))
                    MeterReference(id: UUID(-1), deviceID: UUID(-2), image: Data([1]), featurePrint: Data([1]), visionRevision: 2)
                    Tariff(id: UUID(-1), meterID: UUID(-2), baseFeePerMonth: 900_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-2), pricePerUnit: 3_000_000)
                    TariffPrice(id: UUID(-2), tariffID: UUID(-1), registerID: UUID(-3), pricePerUnit: 2_000_000)
                }
            }
            let before = try database.read { db in try SyncMetadata.fetchAll(db) }

            try database.write { db in
                try MeterMerge.merge(UUID(-2), into: UUID(-1), registers: [UUID(-2): UUID(-1)], calendar: .utcGregorian, uuid: .incrementing, db)
            }

            let after = try database.read { db in try SyncMetadata.fetchAll(db) }
            let modified = Dictionary(uniqueKeysWithValues: after.map { ($0.recordName, $0.userModificationTime) })
            let descendants = [
                record(-2, "meterDevices"),
                record(-1, "readings"),
                record(-2, "readings"),
                record(-1, "readingPhotos"),
                record(-1, "meterReferences"),
                record(-1, "tariffs"),
                record(-1, "tariffPrices"),
                record(-2, "tariffPrices")
            ]
            for metadata in before where descendants.contains(metadata.recordName) {
                let time = try #require(modified[metadata.recordName], "\(metadata.recordName) is gone")
                #expect(time > metadata.userModificationTime, "\(metadata.recordName) queued no change")
            }
            #expect(before.count { descendants.contains($0.recordName) } == descendants.count)
            let deleted = after.filter(\._isDeleted).map(\.recordName).sorted()
            expectNoDifference(deleted, [record(-2, "meters"), record(-2, "registers"), record(-3, "registers")].sorted())
        }
    }

    private func record(_ id: Int, _ table: String) -> String {
        "\(UUID(id).uuidString.lowercased()):\(table)"
    }
}
