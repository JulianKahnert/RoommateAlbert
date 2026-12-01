import Dependencies
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing

extension BaseSuite {
    @Suite struct DataResetTests {
        @Dependency(\.defaultDatabase) var database

        @Test func deletesTheRowsOfEveryTableAndKeepsTheTables() async throws {
            let date = Date(timeIntervalSince1970: 1_750_000_000)
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 6, fractionDigits: 0, installedAt: date)
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Consumption", unit: .wattHour)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000, readAt: date, source: .manual)
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-1), image: Data([1]))
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data([1]), featurePrint: Data([1]), visionRevision: 1)
                    MatchedReference(id: UUID(-1))
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 0)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 300_000)
                    SearchedPhoto(id: UUID(-1), photoCloudIdentifier: "cloud-1")
                    SearchedPhotoLookup(id: UUID(-1), lookedUpAt: date)
                    ScannedAsset(id: UUID(-1), localIdentifier: "local-1")
                    // Without a device, so no cascade from the meter deletes it.
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud-2", capturedAt: date, tier: .newDevice, state: .open)
                }
            }
            let before = try await database.read { try $0.rowCounts() }
            // Fails once a migration adds a table: seed it above, so the reset is shown to empty it.
            #expect(before.filter { $0.value == 0 }.isEmpty)

            try await database.write { try $0.deleteAllData() }

            let after = try await database.read { try $0.rowCounts() }
            #expect(Set(after.keys) == Set(before.keys))
            #expect(after.filter { $0.value != 0 }.isEmpty)
        }
    }
}
