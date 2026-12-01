import Foundation
@testable import Models
import SQLiteData
import Testing

/// Databases that earlier builds left on test devices open without losing a row.
@Suite struct MigrationTests {
    @Test func aDatabaseFromBeforeTheOBISRemovalKeepsItsRows() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Create tables")
        try seedMeter(database)

        try Schema.migrator.migrate(database)

        let (meters, registers, columns) = try database.read { db in
            try (Meter.count().fetchOne(db), Register.count().fetchOne(db), db.columns(in: "registers").map(\.name))
        }
        #expect(meters == 1)
        #expect(registers == 1)
        #expect(!columns.contains("obisCode"))
    }

    @Test func aDatabaseWhoseFirstMigrationLackedTheOBISColumnKeepsItsRows() throws {
        // What a development build left behind that removed the column in the first migration.
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Create tables")
        try database.write { db in try db.execute(sql: #"ALTER TABLE "registers" DROP COLUMN "obisCode""#) }
        try seedMeter(database)

        try Schema.migrator.migrate(database)

        let (meters, registers) = try database.read { db in
            try (Meter.count().fetchOne(db), Register.count().fetchOne(db))
        }
        #expect(meters == 1)
        #expect(registers == 1)
    }

    @Test func referencePrintsFromEarlierBuildsAreMarkedForRecomputing() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Drop the OBIS code of registers")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "meterReferences" ("id", "deviceID", "image", "featurePrint", "visionRevision")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', x'00', x'00', 2);
                """)
        }

        try Schema.migrator.migrate(database)

        let revisions = try database.read { db in try MeterReference.select(\.visionRevision).fetchAll(db) }
        #expect(revisions == [MeterReference.staleRevision])
    }

    @Test func aDatabaseFromBeforeReadingPhotosGainsTheTableAndKeepsItsReadings() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Mark reference prints for recomputing")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "readings" ("id", "registerID", "deviceID", "value", "readAt", "source", "photoCloudIdentifier")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 1000, '2026-09-26 21:16:39.458', 'photo', 'cloud-1');
                """)
        }

        try Schema.migrator.migrate(database)

        let (readings, photos) = try database.read { db in
            try (Reading.count().fetchOne(db), ReadingPhoto.count().fetchOne(db))
        }
        #expect(readings == 1)
        #expect(photos == 0)
        try database.write { db in
            try ReadingPhoto.insert {
                ReadingPhoto(id: UUID(1), readingID: UUID(1), image: Data([1]))
            }
            .execute(db)
        }
    }

    @Test func aDatabaseFromBeforeTariffsGainsTheTablesAndKeepsItsRows() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Create reading photos")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "readings" ("id", "registerID", "deviceID", "value", "readAt", "source", "photoCloudIdentifier")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 1000, '2026-09-26 21:16:39.458', 'photo', 'cloud-1');
                INSERT INTO "readingPhotos" ("id", "readingID", "image") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', x'01');
                """)
        }

        try Schema.migrator.migrate(database)

        let (meters, readings, photo, tariffs, prices) = try database.read { db in
            try (
                Meter.count().fetchOne(db),
                Reading.count().fetchOne(db),
                ReadingPhoto.find(UUID(1)).fetchOne(db),
                Tariff.count().fetchOne(db),
                TariffPrice.count().fetchOne(db)
            )
        }
        #expect(meters == 1)
        #expect(readings == 1)
        #expect(photo?.readingID == UUID(1))
        #expect(photo?.image == Data([1]))
        #expect(tariffs == 0)
        #expect(prices == 0)
        try database.write { db in
            try Tariff.insert {
                Tariff(id: UUID(1), meterID: UUID(1), baseFeePerMonth: 12_500_000)
            }
            .execute(db)
            try TariffPrice.insert {
                TariffPrice(id: UUID(1), tariffID: UUID(1), registerID: UUID(1), pricePerUnit: 320_000)
            }
            .execute(db)
        }
    }

    @Test func aDatabaseFromBeforeTheDisplayGeometryKeepsItsPhotosWithoutOne() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Create tariffs")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "readings" ("id", "registerID", "deviceID", "value", "readAt", "source", "photoCloudIdentifier")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 1000, '2026-09-26 21:16:39.458', 'photo', 'cloud-1');
                INSERT INTO "readingPhotos" ("id", "readingID", "image") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', x'01');
                """)
        }

        try Schema.migrator.migrate(database)

        let photo = try database.read { db in try ReadingPhoto.find(UUID(1)).fetchOne(db) }
        #expect(photo?.image == Data([1]))
        #expect(photo?.geometry == nil)
    }

    @Test func referencesFromBeforeTheMatchedListCountAsMatched() throws {
        // Matched at their own launch's baseline already; matching them all again would read every cached print.
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Add the display geometry to reading photos")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "meterReferences" ("id", "deviceID", "image", "featurePrint", "visionRevision")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', x'00', x'00', 2);
                """)
        }

        try Schema.migrator.migrate(database)

        #expect(try database.read { db in try MatchedReference.select(\.id).fetchAll(db) } == [UUID(1)])
    }

    @Test func devicesTakeTheDisplayDigitsOfTheirMetersFirstRegister() throws {
        // The scan read every photo of a meter with its first register's digits, in insertion order.
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Index the scan cache and count marker lookups")
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meters" ("id", "name", "kind") VALUES ('00000000-0000-0000-0000-000000000001', 'Power', 'electricity');
                INSERT INTO "meters" ("id", "name", "kind") VALUES ('00000000-0000-0000-0000-000000000002', 'Gas', 'gas');
                INSERT INTO "registers" ("id", "meterID", "name", "unit", "integerDigits", "fractionDigits")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'NT', 'wattHour', 7, 2);
                INSERT INTO "registers" ("id", "meterID", "name", "unit", "integerDigits", "fractionDigits")
                VALUES ('00000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', 'HT', 'wattHour', 5, 3);
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt", "removedAt")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2024-01-01 00:00:00.000', '2025-01-01 00:00:00.000');
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt")
                VALUES ('00000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', '2025-01-01 00:00:00.000');
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt")
                VALUES ('00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000002', '2025-01-01 00:00:00.000');
                """)
        }

        try Schema.migrator.migrate(database)

        let (devices, columns) = try database.read { db in
            try (MeterDevice.order(by: \.id).fetchAll(db), db.columns(in: "registers").map(\.name))
        }
        #expect(devices.map(\.integerDigits) == [7, 7, 6])
        #expect(devices.map(\.fractionDigits) == [2, 2, 0])
        #expect(!columns.contains("integerDigits"))
        #expect(!columns.contains("fractionDigits"))
    }

    @Test func referencesFromBeforeTheCaptureDateHaveNone() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Index the scan cache and count marker lookups")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458');
                INSERT INTO "meterReferences" ("id", "deviceID", "image", "featurePrint", "visionRevision")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', x'00', x'00', 2);
                """)
        }

        try Schema.migrator.migrate(database)

        let reference = try database.read { db in try MeterReference.find(UUID(1)).fetchOne(db) }
        #expect(reference?.image == Data([0]))
        #expect(reference?.capturedAt == nil)
    }

    @Test func metersFromBeforeTheArchiveAreNotArchived() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Index the capture dates of references")
        try seedMeter(database)

        try Schema.migrator.migrate(database)

        #expect(try database.read { db in try Meter.find(UUID(1)).fetchOne(db)?.isArchived } == false)
    }

    @Test func aMeterSyncedFromABuildWithoutTheArchiveIsNotArchived() throws {
        // SQLiteData writes NULL for a field the record lacks; the column's default replaces it.
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meters" ("id", "name", "kind", "isArchived") VALUES ('00000000-0000-0000-0000-000000000001', 'Gas', 'gas', NULL)
                """)
        }

        #expect(try database.read { db in try Meter.find(UUID(1)).fetchOne(db)?.isArchived } == false)
    }

    @Test func devicesFromBeforeTheDisplayUnitShowKilowattHours() throws {
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database, upTo: "Archive meters")
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458')
                """)
        }

        try Schema.migrator.migrate(database)

        #expect(try database.read { db in try MeterDevice.find(UUID(1)).fetchOne(db)?.displayUnit } == .kilowattHour)
    }

    @Test func aDeviceSyncedFromABuildWithoutTheDisplayUnitShowsKilowattHours() throws {
        // SQLiteData writes NULL for a field the record lacks; the column's default replaces it.
        let database = try temporaryQueue()
        try Schema.migrator.migrate(database)
        try seedMeter(database)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt", "displayUnit")
                VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', '2026-09-26 21:16:39.458', NULL);
                INSERT INTO "meterDevices" ("id", "meterID", "installedAt")
                VALUES ('00000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', '2026-09-27 21:16:39.458')
                """)
        }

        #expect(try database.read { db in try MeterDevice.order(by: \.id).fetchAll(db).map(\.displayUnit) } == [.kilowattHour, .kilowattHour])
    }

    private func temporaryQueue() throws -> DatabaseQueue {
        let url = FileManager.default.temporaryDirectory.appending(path: "migration-\(UUID().uuidString).sqlite")
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in db.add(function: $uuid) }
        return try DatabaseQueue(path: url.path(percentEncoded: false), configuration: configuration)
    }

    private func seedMeter(_ database: DatabaseQueue) throws {
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO "meters" ("id", "name", "kind") VALUES ('00000000-0000-0000-0000-000000000001', 'Gas', 'gas');
                INSERT INTO "registers" ("id", "meterID", "name", "unit") VALUES ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'Main', 'liter');
                """)
        }
    }
}
