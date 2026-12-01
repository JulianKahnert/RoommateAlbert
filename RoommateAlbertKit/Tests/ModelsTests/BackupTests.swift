import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    @Suite struct BackupTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aBackupRestoresEveryTableButTheScanCacheIntoAnEmptyDatabase() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "RoommateAlbert 2025-07-10.sqlite")

            try await source.writeBackup(to: backup)
            let report = try await database.importBackup(from: backup)

            let (restored, original) = try await (Rows(database), Rows(source))
            expectNoDifference(restored, original)
            #expect(try await database.read { try ScannedAsset.count().fetchOne($0) } == 0)
            expectNoDifference(
                report,
                BackupReport(
                    meters: BackupReport.Counts(inserted: 2),
                    meterDevices: BackupReport.Counts(inserted: 2),
                    registers: BackupReport.Counts(inserted: 2),
                    readings: BackupReport.Counts(inserted: 3),
                    readingPhotos: BackupReport.Counts(inserted: 2),
                    meterReferences: BackupReport.Counts(inserted: 2),
                    photoCandidates: BackupReport.Counts(inserted: 3),
                    tariffs: BackupReport.Counts(inserted: 3),
                    tariffPrices: BackupReport.Counts(inserted: 3)
                )
            )
        }

        @Test func importBackupsAreNamedAfterTheirMinuteAndNeverOverwriteEachOther() async throws {
            try await database.write { try seedEveryTable($0) }
            let folder = try temporaryDirectory().appending(path: "Backups")
            let minute = Date.utc(2026, 11, 24, hour: 7, minute: 26)

            let first = try await database.writeImportBackup(into: folder, at: minute, timeZone: .gmt)
            let second = try await database.writeImportBackup(into: folder, at: minute.addingTimeInterval(30), timeZone: .gmt)
            let third = try await database.writeImportBackup(into: folder, at: minute.addingTimeInterval(59), timeZone: .gmt)

            #expect(first == folder.appending(path: "RoommateAlbert 2026-11-24 07-26.sqlite"))
            #expect(second == folder.appending(path: "RoommateAlbert 2026-11-24 07-26 2.sqlite"))
            #expect(third == folder.appending(path: "RoommateAlbert 2026-11-24 07-26 3.sqlite"))
            for backup in [first, second, third] {
                #expect(FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))
            }
            // Each one is a whole backup.
            let restored = try temporaryPool()
            _ = try await restored.importBackup(from: second)
            let (restoredRows, originalRows) = try await (Rows(restored), Rows(database))
            expectNoDifference(restoredRows, originalRows)
        }

        @Test func anImportBackupIsNamedAfterTheLocalTime() async throws {
            let folder = try temporaryDirectory().appending(path: "Backups")

            let backup = try await database.writeImportBackup(
                into: folder,
                at: .utc(2026, 11, 24, hour: 23, minute: 5),
                timeZone: try #require(TimeZone(identifier: "Europe/Berlin"))
            )

            #expect(backup.lastPathComponent == "RoommateAlbert 2026-11-25 00-05.sqlite")
        }

        @Test func anImportAddsOnlyTheMissingRows() async throws {
            try await database.write { try seedEveryTable($0) }
            let complete = try await Rows(database)
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await database.writeBackup(to: backup)
            try await database.write { db in
                // The water meter takes its device, register, reading, its photo, reference, candidate and
                // tariff along.
                try Meter.find(UUID(-2)).delete().execute(db)
                try Reading.find(UUID(-1)).delete().execute(db)
            }

            let report = try await database.importBackup(from: backup)

            let merged = try await Rows(database)
            expectNoDifference(merged, complete)
            expectNoDifference(
                report,
                BackupReport(
                    meters: BackupReport.Counts(inserted: 1, skipped: 1),
                    meterDevices: BackupReport.Counts(inserted: 1, skipped: 1),
                    registers: BackupReport.Counts(inserted: 1, skipped: 1),
                    readings: BackupReport.Counts(inserted: 2, skipped: 1),
                    readingPhotos: BackupReport.Counts(inserted: 1, skipped: 1),
                    meterReferences: BackupReport.Counts(inserted: 1, skipped: 1),
                    photoCandidates: BackupReport.Counts(inserted: 1, skipped: 2),
                    tariffs: BackupReport.Counts(inserted: 1, skipped: 2),
                    tariffPrices: BackupReport.Counts(inserted: 1, skipped: 2)
                )
            )
        }

        @Test func aSecondImportAddsNothing() async throws {
            try await database.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await database.writeBackup(to: backup)
            let destination = try temporaryPool()
            _ = try await destination.importBackup(from: backup)

            let report = try await destination.importBackup(from: backup)

            let (merged, original) = try await (Rows(destination), Rows(database))
            expectNoDifference(merged, original)
            expectNoDifference(
                report,
                BackupReport(
                    meters: BackupReport.Counts(skipped: 2),
                    meterDevices: BackupReport.Counts(skipped: 2),
                    registers: BackupReport.Counts(skipped: 2),
                    readings: BackupReport.Counts(skipped: 3),
                    readingPhotos: BackupReport.Counts(skipped: 2),
                    meterReferences: BackupReport.Counts(skipped: 2),
                    photoCandidates: BackupReport.Counts(skipped: 3),
                    tariffs: BackupReport.Counts(skipped: 3),
                    tariffPrices: BackupReport.Counts(skipped: 3)
                )
            )
        }

        @Test func aReadingThatHasAPhotoKeepsItsOwnWhenTheBackupsPhotoHasAnotherID() async throws {
            try await database.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await database.writeBackup(to: backup)
            let before = try await Rows(database)
            // Each device's backfill stores the same reading's photo under its own random ID.
            let other = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await other.write { db in
                try ReadingPhoto.find(UUID(-1)).update { $0.id = UUID(-10) }.execute(db)
            }
            try other.close()

            let report = try await database.importBackup(from: backup)

            #expect(report.readingPhotos == BackupReport.Counts(skipped: 2))
            let after = try await Rows(database)
            expectNoDifference(after, before)
        }

        @Test func theImportLeavesThePickedFileAsItIs() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            let before = try Data(contentsOf: backup)

            _ = try await database.importBackup(from: backup)

            #expect(try Data(contentsOf: backup) == before)
            #expect(!FileManager.default.fileExists(atPath: backup.path(percentEncoded: false) + "-wal"))
        }

        @Test func aColumnThisBuildNoLongerHasIsLeftBehind() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            let older = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await older.write { db in
                try #sql(#"ALTER TABLE "registers" ADD COLUMN "dropped" TEXT"#).execute(db)
            }
            try older.close()

            let report = try await database.importBackup(from: backup)

            #expect(report.registers == BackupReport.Counts(inserted: 2))
        }

        @Test func aBackupFromBeforeReadingPhotosIsMigratedAndImported() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            // What a build before the migration wrote: no table, no applied migration.
            let older = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await older.write { db in
                try #sql(#"DROP TABLE "readingPhotos""#).execute(db)
                // The table's later column came after it, so that migration was not applied either.
                try #sql(#"DELETE FROM "grdb_migrations" WHERE "identifier" IN ('Create reading photos', 'Add the display geometry to reading photos')"#).execute(db)
            }
            try older.close()

            let report = try await database.importBackup(from: backup)

            #expect(report.readings == BackupReport.Counts(inserted: 3))
            #expect(report.readingPhotos == BackupReport.Counts())
            #expect(try await database.read { try Reading.count().fetchOne($0) } == 3)
        }

        @Test func aBackupFromBeforeTheDigitsMovedToDevicesIsMigratedAndImported() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            // What a build before the migrations wrote: the digits on the registers, references without a date.
            let older = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await older.write { db in
                try #sql(#"ALTER TABLE "registers" ADD COLUMN "integerDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 6"#).execute(db)
                try #sql(#"ALTER TABLE "registers" ADD COLUMN "fractionDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0"#).execute(db)
                try #sql(#"UPDATE "registers" SET "integerDigits" = 7, "fractionDigits" = 2 WHERE "name" = 'Total'"#).execute(db)
                try #sql(#"ALTER TABLE "meterDevices" DROP COLUMN "integerDigits""#).execute(db)
                try #sql(#"ALTER TABLE "meterDevices" DROP COLUMN "fractionDigits""#).execute(db)
                try #sql(#"DROP INDEX "index_meterReferences_on_deviceID_capturedAt""#).execute(db)
                try #sql(#"ALTER TABLE "meterReferences" DROP COLUMN "capturedAt""#).execute(db)
                try #sql(
                    #"""
                    DELETE FROM "grdb_migrations" WHERE "identifier" IN (
                      'Keep display digits on devices', 'Drop the display digits of registers', 'Date reference photos', 'Index the capture dates of references'
                    )
                    """#
                )
                .execute(db)
            }
            try older.close()

            _ = try await database.importBackup(from: backup)

            let (electricity, water, references) = try await database.read { db in
                (
                    try MeterDevice.find(UUID(-1)).fetchOne(db),
                    try MeterDevice.find(UUID(-2)).fetchOne(db),
                    try MeterReference.select(\.capturedAt).fetchAll(db)
                )
            }
            #expect(electricity?.integerDigits == 7)
            #expect(electricity?.fractionDigits == 2)
            #expect(water?.integerDigits == 6)
            #expect(water?.fractionDigits == 0)
            #expect(references == [nil, nil])
        }

        @Test func aBackupFromBeforeTheDisplayUnitIsMigratedAndImportedInKilowattHours() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            let older = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await older.write { db in
                try #sql(#"ALTER TABLE "meterDevices" DROP COLUMN "displayUnit""#).execute(db)
                try #sql(#"DELETE FROM "grdb_migrations" WHERE "identifier" = 'Give devices a display unit'"#).execute(db)
            }
            try older.close()

            _ = try await database.importBackup(from: backup)

            let units = try await database.read { db in try MeterDevice.order(by: \.id).select(\.displayUnit).fetchAll(db) }
            #expect(units == [.kilowattHour, .kilowattHour])
        }

        @Test func aBackupFromBeforeTariffsIsMigratedAndImported() async throws {
            let source = try temporaryPool()
            try await source.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await source.writeBackup(to: backup)
            // What a build before the migration wrote: no tables, no applied migration.
            let older = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await older.write { db in
                try #sql(#"DROP TABLE "tariffPrices""#).execute(db)
                try #sql(#"DROP TABLE "tariffs""#).execute(db)
                try #sql(#"DELETE FROM "grdb_migrations" WHERE "identifier" = 'Create tariffs'"#).execute(db)
            }
            try older.close()

            let report = try await database.importBackup(from: backup)

            #expect(report.readings == BackupReport.Counts(inserted: 3))
            #expect(report.tariffs == BackupReport.Counts())
            #expect(report.tariffPrices == BackupReport.Counts())
            #expect(try await database.read { try Tariff.count().fetchOne($0) } == 0)
        }

        @Test func aFileThatIsNotSQLiteIsNotABackup() async throws {
            try await database.write { try seedEveryTable($0) }
            let before = try await Rows(database)
            let notes = try temporaryDirectory().appending(path: "notes.sqlite")
            try Data("Gas 1234,5 m³".utf8).write(to: notes)

            await #expect(throws: BackupError.notABackup) {
                try await database.importBackup(from: notes)
            }
            let after = try await Rows(database)
            expectNoDifference(after, before)
        }

        @Test func anSQLiteFileWithoutTheAppsTablesIsNotABackup() async throws {
            try await database.write { try seedEveryTable($0) }
            let before = try await Rows(database)
            let other = try temporaryDirectory().appending(path: "other.sqlite")
            let otherDatabase = try DatabaseQueue(path: other.path(percentEncoded: false))
            try await otherDatabase.write { db in
                try #sql(#"CREATE TABLE "meters" ("id" TEXT PRIMARY KEY NOT NULL)"#).execute(db)
            }
            try otherDatabase.close()

            await #expect(throws: BackupError.notABackup) {
                try await database.importBackup(from: other)
            }
            let after = try await Rows(database)
            expectNoDifference(after, before)
        }

        @Test func aBackupFromANewerVersionImportsNothing() async throws {
            try await database.write { try seedEveryTable($0) }
            let backup = try temporaryDirectory().appending(path: "backup.sqlite")
            try await database.writeBackup(to: backup)
            try await database.write { try Meter.find(UUID(-2)).delete().execute($0) }
            let before = try await Rows(database)
            let newer = try DatabaseQueue(path: backup.path(percentEncoded: false))
            try await newer.write { db in
                try #sql(#"INSERT INTO "grdb_migrations" ("identifier") VALUES ('Added in a later version')"#).execute(db)
            }
            try newer.close()

            await #expect(throws: BackupError.createdByNewerVersion) {
                try await database.importBackup(from: backup)
            }
            let after = try await Rows(database)
            expectNoDifference(after, before)
        }

        @Test(.dependencies {
            $0.date.now = .utc(2025, 7, 10, hour: 23, minute: 30)
            $0.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        })
        func theBackupFileIsNamedAfterTheLocalDay() async throws {
            let backup = try await BackupClient.liveValue.create()

            #expect(backup.lastPathComponent == "RoommateAlbert 2025-07-11.sqlite")
            #expect(FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)))
        }
    }
}

/// Every table but `scannedAssets`, ordered by primary key, to compare two databases.
private struct Rows: Equatable {
    var meters: [Meter]
    var meterDevices: [MeterDevice]
    var registers: [Register]
    var readings: [Reading]
    var readingPhotos: [ReadingPhoto]
    var meterReferences: [MeterReference]
    var photoCandidates: [PhotoCandidate]
    var tariffs: [Tariff]
    var tariffPrices: [TariffPrice]
}

extension Rows {
    init(_ database: any DatabaseReader) async throws {
        self = try await database.read { db in
            try Rows(
                meters: Meter.order(by: \.id).fetchAll(db),
                meterDevices: MeterDevice.order(by: \.id).fetchAll(db),
                registers: Register.order(by: \.id).fetchAll(db),
                readings: Reading.order(by: \.id).fetchAll(db),
                readingPhotos: ReadingPhoto.order(by: \.id).fetchAll(db),
                meterReferences: MeterReference.order(by: \.id).fetchAll(db),
                photoCandidates: PhotoCandidate.order(by: \.id).fetchAll(db),
                tariffs: Tariff.order(by: \.id).fetchAll(db),
                tariffPrices: TariffPrice.order(by: \.id).fetchAll(db)
            )
        }
    }
}

/// Electricity (`UUID(-1)`) with two readings and water (`UUID(-2)`) with one, each with a device,
/// a register, a reading photo, a reference and a candidate; a rejected candidate and one scanned asset.
/// Electricity has two tariffs, water one, each with a price for the meter's register.
private func seedEveryTable(_ db: Database) throws {
    try db.seed {
        Meter(id: UUID(-1), name: "Electricity", kind: .electricity, latitude: 52.52, longitude: 13.40, legacyID: UUID(-9))
        MeterDevice(
            id: UUID(-1),
            meterID: UUID(-1),
            serialNumber: "1ESY1160123456",
            barcode: "4711",
            integerDigits: 6,
            fractionDigits: 1,
            installedAt: .utc(2024, 1, 1),
            displayUnit: .megawattHour
        )
        Register(id: UUID(-1), meterID: UUID(-1), name: "Total", unit: .wattHour)
        Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 12_500_000)
        Tariff(id: UUID(-2), meterID: UUID(-1), validFrom: .utc(2025, 1, 1), baseFeePerMonth: 13_000_000)
        TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 320_000)
        TariffPrice(id: UUID(-2), tariffID: UUID(-2), registerID: UUID(-1), pricePerUnit: 350_000)
        Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000_000, readAt: .utc(2024, 1, 1), source: .import, legacyID: UUID(-8))
        Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 1_150_000, readAt: .utc(2024, 2, 1), source: .photo, photoCloudIdentifier: "cloud-1")
        ReadingPhoto(id: UUID(-1), readingID: UUID(-2), image: Data([10, 11]), boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.2, height: 0.05))
        MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data([1, 2, 3]), featurePrint: Data([4, 5]), visionRevision: 2, capturedAt: .utc(2024, 2, 1))
        PhotoCandidate(
            id: UUID(-1),
            photoCloudIdentifier: "cloud-2",
            capturedAt: .utc(2024, 3, 1, hour: 9),
            deviceID: UUID(-1),
            distance: 0.31,
            readSerialNumber: "1ESY1160123456",
            readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_300_000)],
            tier: .certain,
            state: .open
        )

        Meter(id: UUID(-2), name: "Water", kind: .coldWater)
        MeterDevice(id: UUID(-2), meterID: UUID(-2), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2024, 1, 1), removedAt: .utc(2025, 1, 1))
        Register(id: UUID(-2), meterID: UUID(-2), name: "Water", unit: .liter)
        Tariff(id: UUID(-3), meterID: UUID(-2), validFrom: .utc(2024, 1, 1), baseFeePerMonth: 8_500_000)
        TariffPrice(id: UUID(-3), tariffID: UUID(-3), registerID: UUID(-2), pricePerUnit: 4_310_000)
        Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-2), value: 100_000, readAt: .utc(2024, 1, 1), source: .manual)
        ReadingPhoto(id: UUID(-2), readingID: UUID(-3), image: Data([12]))
        MeterReference(id: UUID(-2), deviceID: UUID(-2), image: Data([6]), featurePrint: Data([7]), visionRevision: 2)
        PhotoCandidate(
            id: UUID(-2),
            photoCloudIdentifier: "cloud-3",
            capturedAt: .utc(2024, 3, 2),
            deviceID: UUID(-2),
            readValues: [PhotoCandidate.ReadValue(value: 101_000)],
            tier: .probable,
            state: .dismissed
        )

        PhotoCandidate(id: UUID(-3), photoCloudIdentifier: "cloud-4", capturedAt: .utc(2024, 3, 3), readSerialNumber: "X-9", tier: .rejected, state: .open)
        ScannedAsset(id: UUID(-1), localIdentifier: "local-1", assetModifiedAt: .utc(2024, 3, 3), featurePrint: Data([8]), visionRevision: 2)
    }
}

private func temporaryDirectory() throws -> URL {
    try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: .temporaryDirectory, create: true)
}

/// A second, migrated database in WAL mode, like the app's. In tests SQLiteData opens a temporary
/// pool whatever the path.
private func temporaryPool() throws -> any DatabaseWriter {
    var dependencies = DependencyValues()
    try dependencies.bootstrapDatabase(at: temporaryDirectory().appending(path: "RoommateAlbert.sqlite").path(percentEncoded: false))
    return dependencies.defaultDatabase
}
