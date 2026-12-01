import CustomDump
import Dependencies
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct SchemaTests {
        @Dependency(\.defaultDatabase) var database

        @Test func migrationCreatesTheThirteenTables() throws {
            let tables = try database.read { db in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT name FROM sqlite_master
                        WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name != 'grdb_migrations'
                        ORDER BY name
                        """
                )
            }
            expectNoDifference(
                tables,
                [
                    "matchedReferences", "meterDevices", "meterReferences", "meters", "photoCandidates",
                    "readingPhotos", "readings", "registers", "scannedAssets", "searchedPhotoLookups", "searchedPhotos",
                    "tariffPrices", "tariffs"
                ]
            )
        }

        @Test func rowsRoundTripThroughEveryTable() throws {
            let meter = Meter(id: UUID(-1), name: "Electricity", kind: .electricity, latitude: 52.52, longitude: 13.40, legacyID: UUID(-9))
            let device = MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "1ESY1160123456", barcode: "4711", integerDigits: 6, fractionDigits: 3, installedAt: .utc(2024, 1, 1), removedAt: .utc(2025, 1, 1), displayUnit: .megawattHour)
            let register = Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
            let reading = Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_234_567, readAt: .utc(2024, 6, 1, hour: 18), source: .photo, photoCloudIdentifier: "cloud-1", legacyID: UUID(-8))
            let reference = MeterReference(
                id: UUID(-1),
                deviceID: UUID(-1),
                image: Data([1, 2, 3]),
                featurePrint: Data([4, 5]),
                visionRevision: 2,
                capturedAt: .utc(2025, 3, 2)
            )
            let candidate = PhotoCandidate(
                id: UUID(-1),
                photoCloudIdentifier: "cloud-2",
                capturedAt: .utc(2024, 7, 1, hour: 9),
                deviceID: UUID(-1),
                distance: 0.31,
                readSerialNumber: "1ESY1160123456",
                readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: "1.8.1", value: 1_240_000)],
                tier: .certain,
                state: .open
            )
            let asset = ScannedAsset(id: UUID(-1), localIdentifier: "local-1", assetModifiedAt: .utc(2024, 7, 1, hour: 10), featurePrint: Data([6]), visionRevision: 2)
            let photo = ReadingPhoto(id: UUID(-1), readingID: UUID(-1), image: Data([7, 8]), boundingBox: CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.1))
            let photoWithoutBox = ReadingPhoto(id: UUID(-2), readingID: UUID(-1), image: Data([9]))
            let tariff = Tariff(id: UUID(-1), meterID: UUID(-1), validFrom: .utc(2024, 1, 1), baseFeePerMonth: 12_500_000)
            let tariffFromTheBeginning = Tariff(id: UUID(-2), meterID: UUID(-1), baseFeePerMonth: 0)
            let price = TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 321_500)

            try database.write { db in
                try db.seed {
                    meter
                    device
                    register
                    reading
                    reference
                    candidate
                    asset
                    photo
                    photoWithoutBox
                    tariff
                    tariffFromTheBeginning
                    price
                }
            }

            try database.read { db in
                expectNoDifference(try Meter.all.fetchAll(db), [meter])
                expectNoDifference(try MeterDevice.all.fetchAll(db), [device])
                expectNoDifference(try Register.all.fetchAll(db), [register])
                expectNoDifference(try Reading.all.fetchAll(db), [reading])
                expectNoDifference(try MeterReference.all.fetchAll(db), [reference])
                expectNoDifference(try PhotoCandidate.all.fetchAll(db), [candidate])
                expectNoDifference(try ScannedAsset.all.fetchAll(db), [asset])
                expectNoDifference(try ReadingPhoto.order(by: \.id).fetchAll(db), [photo, photoWithoutBox])
                expectNoDifference(try Tariff.order(by: \.id).fetchAll(db), [tariff, tariffFromTheBeginning])
                expectNoDifference(try TariffPrice.all.fetchAll(db), [price])
            }
        }

        @Test func theScanCacheAndTheDisplayGeometryAreReadThroughIndexes() throws {
            let plans = try database.read { db in
                try [
                    #"SELECT "readingID", "geometry" FROM "readingPhotos" WHERE "geometry" IS NOT NULL"#,
                    #"UPDATE "scannedAssets" SET "markerChecked" = 1 WHERE "localIdentifier" = 'IMG_1'"#
                ].map { sql in try #sql("EXPLAIN QUERY PLAN \(raw: sql)", as: (Int, Int, Int, String).self).fetchAll(db).map(\.3).joined(separator: "; ") }
            }
            // A covering index: reading the geometry never walks the image's overflow pages.
            #expect(plans[0].contains("USING COVERING INDEX index_readingPhotos_on_geometry"))
            #expect(plans[1].contains("USING INDEX index_scannedAssets_on_localIdentifier"))
        }

        @Test func theCaptureDatesOfReferencesAreReadThroughACoveringIndex() throws {
            let plan = try database.read { db in
                try #sql(
                    #"EXPLAIN QUERY PLAN SELECT min("capturedAt") FROM "meterReferences" WHERE "deviceID" = '00000000-0000-0000-0000-000000000001' AND "capturedAt" < '2025-01-01'"#,
                    as: (Int, Int, Int, String).self
                )
                .fetchAll(db)
                .map(\.3)
                .joined(separator: "; ")
            }
            // A meter's history start would otherwise walk every reference image's overflow pages.
            #expect(plan.contains("USING COVERING INDEX index_meterReferences_on_deviceID_capturedAt"))
        }

        @Test func primaryKeysDefaultToTheControlledUUID() throws {
            let meter = try database.write { db in
                // Columns, not a `Draft`: its memberwise init is internal to `Models`.
                try Meter.insert { ($0.name, $0.kind) } values: { ("Gas", Meter.Kind.gas) }
                    .returning(\.self)
                    .fetchOne(db)
            }
            #expect(meter?.id == UUID(0))
        }

        @Test func deletingAMeterCascadesToItsRows() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1000, readAt: .utc(2024, 1, 1), source: .manual)
                }
                try Meter.find(UUID(-1)).delete().execute(db)
            }
            let remaining = try database.read { db in
                try (MeterDevice.count().fetchOne(db), Register.count().fetchOne(db), Reading.count().fetchOne(db))
            }
            #expect(remaining.0 == 0)
            #expect(remaining.1 == 0)
            #expect(remaining.2 == 0)
        }

        @Test func deletingAReadingTakesItsPhotoAlong() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1000, readAt: .utc(2024, 1, 1), source: .photo)
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 2000, readAt: .utc(2024, 2, 1), source: .photo)
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-1), image: Data([1]))
                    ReadingPhoto(id: UUID(-2), readingID: UUID(-2), image: Data([2]))
                }
                try Reading.find(UUID(-1)).delete().execute(db)
            }
            let remaining = try database.read { db in try ReadingPhoto.select(\.id).fetchAll(db) }
            #expect(remaining == [UUID(-2)])
        }

        @Test func deletingAMeterTakesItsTariffsAndPricesAlong() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 8_500_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 4_310_000)
                }
                try Meter.find(UUID(-1)).delete().execute(db)
            }
            let remaining = try database.read { db in
                try (Tariff.count().fetchOne(db), TariffPrice.count().fetchOne(db))
            }
            #expect(remaining.0 == 0)
            #expect(remaining.1 == 0)
        }

        @Test func deletingARegisterTakesOnlyItsPricesAlong() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity)
                    Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
                    Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 11_900_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 342_000)
                    TariffPrice(id: UUID(-2), tariffID: UUID(-1), registerID: UUID(-2), pricePerUnit: 271_000)
                }
                try Register.find(UUID(-1)).delete().execute(db)
            }
            let (tariffs, prices) = try database.read { db in
                try (Tariff.count().fetchOne(db), TariffPrice.select(\.id).fetchAll(db))
            }
            #expect(tariffs == 1)
            #expect(prices == [UUID(-2)])
        }

        @Test func deletingATariffTakesItsPricesAlong() throws {
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Water", kind: .coldWater)
                    Register(id: UUID(-1), meterID: UUID(-1), name: "Main", unit: .liter)
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 8_500_000)
                    Tariff(id: UUID(-2), meterID: UUID(-1), validFrom: .utc(2025, 1, 1), baseFeePerMonth: 9_000_000)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 4_310_000)
                    TariffPrice(id: UUID(-2), tariffID: UUID(-2), registerID: UUID(-1), pricePerUnit: 4_500_000)
                }
                try Tariff.find(UUID(-1)).delete().execute(db)
            }
            let prices = try database.read { db in try TariffPrice.select(\.id).fetchAll(db) }
            #expect(prices == [UUID(-2)])
        }
    }
}
