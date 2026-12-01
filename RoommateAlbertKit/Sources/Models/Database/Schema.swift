import Dependencies
import Foundation
import Logging
import SQLiteData

private let logger = Logger(label: "CloudSync")

extension DependencyValues {
    /// Opens the database at `path`, migrates it, and installs it as `defaultDatabase`.
    ///
    /// The app passes a file in its container, the CLI its `--database` argument, and tests and
    /// previews `":memory:"`. Call it once, inside `prepareDependencies` or a test trait.
    public mutating func bootstrapDatabase(at path: String) throws {
        try bootstrapDatabase(at: path, attachingSyncMetadata: false)
    }

    /// Like ``bootstrapDatabase(at:)``, and with `attachingSyncMetadata` the sync metadatabase joins
    /// every connection, which is what lets ``SyncMetadata`` queries run on the pool's readers.
    ///
    /// A process without the iCloud entitlement logs the failure and goes on without the metadata.
    public mutating func bootstrapDatabase(at path: String, attachingSyncMetadata: Bool) throws {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        configuration.prepareDatabase { db in
            db.add(function: $uuid)
            guard attachingSyncMetadata else { return }
            do {
                try db.attachMetadatabase()
            } catch {
                logger.error("Attaching the sync metadatabase failed", error: error)
            }
        }
        let database: any DatabaseWriter
        // `DatabasePool` needs a file for its WAL, so an in-memory database is a plain queue.
        if path == ":memory:" {
            database = try DatabaseQueue(configuration: configuration)
        } else {
            database = try SQLiteData.defaultDatabase(path: path, configuration: configuration)
        }
        try Schema.migrator.migrate(database)
        defaultDatabase = database
    }
}

/// Primary keys default to this, so tests control them through `@Dependency(\.uuid)`.
@DatabaseFunction
func uuid() -> UUID {
    @Dependency(\.uuid) var uuid
    return uuid()
}

// Every table follows the rules the later iCloud sync enforces (see the sync note in the vault):
// - UUID primary keys, no other unique index, no `ON DELETE RESTRICT`
// - no column named `creationDate`, `modificationDate` or `recordID`
// - migrations only add, and a shipped migration is never edited; the two drops of register
//   columns came before any build synced
//
// `docs/cloudkit.ckdb` is the CloudKit schema these migrations need; deploying it to Production is
// what lets records through. A migration that adds or drops a column of a table `bootstrapCloudSync`
// syncs, or adds such a table, updates that file in the same commit: one field per column (TEXT as
// STRING or, for a date, TIMESTAMP; INTEGER as INT64; REAL as DOUBLE; BLOB as ASSET), each with its
// `sqlitedata_icloud_userModificationTime_<column>` field. Production rejects a record carrying a
// field its schema lacks, and a field deployed there can never be removed.
enum Schema {
    static var migrator: DatabaseMigrator {
        // No `eraseDatabaseOnSchemaChange`, not even in DEBUG: Debug builds run on test devices
        // with real data, and one erased such a database when a migration had been edited.
        var migrator = DatabaseMigrator()
        migrator.registerMigration("Create tables") { db in
            try createTables(db)
        }
        migrator.registerMigration("Drop the OBIS code of registers") { db in
            // A development build that removed the column in the first migration left it out.
            guard try db.columns(in: "registers").contains(where: { $0.name == "obisCode" }) else { return }
            try #sql(#"ALTER TABLE "registers" DROP COLUMN "obisCode""#).execute(db)
        }
        // Earlier builds printed references from 1,024 px images, which never come near the 256 px
        // prints of a scan; the app recomputes a stale print from the stored image.
        migrator.registerMigration("Mark reference prints for recomputing") { db in
            try MeterReference.update { $0.visionRevision = MeterReference.staleRevision }.execute(db)
        }
        migrator.registerMigration("Create reading photos") { db in
            try createReadingPhotos(db)
        }
        migrator.registerMigration("Create tariffs") { db in
            try createTariffs(db)
        }
        migrator.registerMigration("Add the display geometry to reading photos") { db in
            try #sql(#"ALTER TABLE "readingPhotos" ADD COLUMN "geometry" TEXT"#).execute(db)
        }
        // The references present so far were each launch's baseline, so they count as matched.
        migrator.registerMigration("Remember matched references") { db in
            try #sql(
                """
                CREATE TABLE "matchedReferences" (
                  "id" TEXT PRIMARY KEY NOT NULL REFERENCES "meterReferences"("id") ON DELETE CASCADE
                ) STRICT
                """
            )
            .execute(db)
            try #sql(#"INSERT INTO "matchedReferences" ("id") SELECT "id" FROM "meterReferences""#).execute(db)
        }
        migrator.registerMigration("Mark searched photos") { db in
            try createSearchedPhotos(db)
        }
        migrator.registerMigration("Index the scan cache and count marker lookups") { db in
            // Markers update cache rows by local identifier; without it each update scans every print.
            try #sql(#"CREATE INDEX "index_scannedAssets_on_localIdentifier" ON "scannedAssets"("localIdentifier")"#).execute(db)
            // Covering: the learned spots read the geometry without walking each image's overflow pages.
            try #sql(#"CREATE INDEX "index_readingPhotos_on_geometry" ON "readingPhotos"("geometry", "readingID")"#).execute(db)
            try #sql(#"ALTER TABLE "searchedPhotoLookups" ADD COLUMN "attempts" INTEGER NOT NULL DEFAULT 1"#).execute(db)
        }
        // A swap can bring another display, so the digits belong to the device (ADR-002). Each device
        // takes its meter's first register's digits, which the scan read every photo with so far.
        migrator.registerMigration("Keep display digits on devices") { db in
            try #sql(#"ALTER TABLE "meterDevices" ADD COLUMN "integerDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 6"#).execute(db)
            try #sql(#"ALTER TABLE "meterDevices" ADD COLUMN "fractionDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0"#).execute(db)
            try #sql(
                """
                UPDATE "meterDevices" SET
                  "integerDigits" = COALESCE((
                    SELECT "integerDigits" FROM "registers" WHERE "registers"."meterID" = "meterDevices"."meterID" ORDER BY "registers"."rowid" LIMIT 1
                  ), 6),
                  "fractionDigits" = COALESCE((
                    SELECT "fractionDigits" FROM "registers" WHERE "registers"."meterID" = "meterDevices"."meterID" ORDER BY "registers"."rowid" LIMIT 1
                  ), 0)
                """
            )
            .execute(db)
        }
        // Dropping a synced column is safe only while no released build syncs; this one ships with
        // the first release that does, before the CloudKit schema reaches Production.
        migrator.registerMigration("Drop the display digits of registers") { db in
            try #sql(#"ALTER TABLE "registers" DROP COLUMN "integerDigits""#).execute(db)
            try #sql(#"ALTER TABLE "registers" DROP COLUMN "fractionDigits""#).execute(db)
        }
        migrator.registerMigration("Date reference photos") { db in
            try #sql(#"ALTER TABLE "meterReferences" ADD COLUMN "capturedAt" TEXT"#).execute(db)
        }
        // Covering: a meter's history start reads the capture dates without walking each image's overflow pages.
        migrator.registerMigration("Index the capture dates of references") { db in
            try #sql(#"CREATE INDEX "index_meterReferences_on_deviceID_capturedAt" ON "meterReferences"("deviceID", "capturedAt")"#).execute(db)
        }
        // Synced: a record from a build without the column arrives with NULL, which the default replaces.
        migrator.registerMigration("Archive meters") { db in
            try #sql(#"ALTER TABLE "meters" ADD COLUMN "isArchived" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0"#).execute(db)
        }
        // Synced: a record from a build without the column arrives with NULL, which the default replaces.
        migrator.registerMigration("Give devices a display unit") { db in
            try #sql(#"ALTER TABLE "meterDevices" ADD COLUMN "displayUnit" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT 'kilowattHour'"#).execute(db)
        }
        return migrator
    }

    // `searchedPhotos` syncs; the cache's link and the lookups stay on the device. A marker deleted
    // through iCloud takes the cache row along, so this device searches the photo again.
    private static func createSearchedPhotos(_ db: Database) throws {
        try #sql(
            """
            CREATE TABLE "searchedPhotos" (
              "id" TEXT PRIMARY KEY NOT NULL,
              "photoCloudIdentifier" TEXT NOT NULL
            ) STRICT
            """
        )
        .execute(db)
        try #sql(#"ALTER TABLE "scannedAssets" ADD COLUMN "searchedPhotoID" TEXT REFERENCES "searchedPhotos"("id") ON DELETE CASCADE"#).execute(db)
        try #sql(#"ALTER TABLE "scannedAssets" ADD COLUMN "markerChecked" INTEGER NOT NULL DEFAULT 0"#).execute(db)
        try #sql(#"CREATE INDEX "index_scannedAssets_on_searchedPhotoID" ON "scannedAssets"("searchedPhotoID")"#).execute(db)
        try #sql(
            """
            CREATE TABLE "searchedPhotoLookups" (
              "id" TEXT PRIMARY KEY NOT NULL REFERENCES "searchedPhotos"("id") ON DELETE CASCADE,
              "lookedUpAt" TEXT NOT NULL
            ) STRICT
            """
        )
        .execute(db)
    }

    private static func createTariffs(_ db: Database) throws {
        try #sql(
            """
            CREATE TABLE "tariffs" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "meterID" TEXT NOT NULL REFERENCES "meters"("id") ON DELETE CASCADE,
              "validFrom" TEXT,
              "baseFeePerMonth" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "tariffPrices" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "tariffID" TEXT NOT NULL REFERENCES "tariffs"("id") ON DELETE CASCADE,
              "registerID" TEXT NOT NULL REFERENCES "registers"("id") ON DELETE CASCADE,
              "pricePerUnit" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)
        try #sql(#"CREATE INDEX "index_tariffs_on_meterID" ON "tariffs"("meterID")"#).execute(db)
        try #sql(#"CREATE INDEX "index_tariffPrices_on_tariffID" ON "tariffPrices"("tariffID")"#).execute(db)
        try #sql(#"CREATE INDEX "index_tariffPrices_on_registerID" ON "tariffPrices"("registerID")"#).execute(db)
    }

    private static func createReadingPhotos(_ db: Database) throws {
        try #sql(
            """
            CREATE TABLE "readingPhotos" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "readingID" TEXT NOT NULL REFERENCES "readings"("id") ON DELETE CASCADE,
              "image" BLOB NOT NULL,
              "boundingBox" TEXT
            ) STRICT
            """
        )
        .execute(db)
        try #sql(#"CREATE INDEX "index_readingPhotos_on_readingID" ON "readingPhotos"("readingID")"#).execute(db)
    }

    private static func createTables(_ db: Database) throws {
        try #sql(
            """
            CREATE TABLE "meters" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "name" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
              "kind" TEXT NOT NULL,
              "latitude" REAL,
              "longitude" REAL,
              "legacyID" TEXT
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "meterDevices" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "meterID" TEXT NOT NULL REFERENCES "meters"("id") ON DELETE CASCADE,
              "serialNumber" TEXT,
              "barcode" TEXT,
              "installedAt" TEXT NOT NULL,
              "removedAt" TEXT
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "registers" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "meterID" TEXT NOT NULL REFERENCES "meters"("id") ON DELETE CASCADE,
              "name" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '',
              "obisCode" TEXT,
              "unit" TEXT NOT NULL,
              "integerDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 6,
              "fractionDigits" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "readings" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "registerID" TEXT NOT NULL REFERENCES "registers"("id") ON DELETE CASCADE,
              "deviceID" TEXT NOT NULL REFERENCES "meterDevices"("id") ON DELETE CASCADE,
              "value" INTEGER NOT NULL,
              "readAt" TEXT NOT NULL,
              "source" TEXT NOT NULL,
              "photoCloudIdentifier" TEXT,
              "legacyID" TEXT
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "meterReferences" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "deviceID" TEXT NOT NULL REFERENCES "meterDevices"("id") ON DELETE CASCADE,
              "image" BLOB NOT NULL,
              "featurePrint" BLOB NOT NULL,
              "visionRevision" INTEGER NOT NULL
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "photoCandidates" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "photoCloudIdentifier" TEXT NOT NULL,
              "capturedAt" TEXT NOT NULL,
              "deviceID" TEXT REFERENCES "meterDevices"("id") ON DELETE CASCADE,
              "distance" REAL,
              "readSerialNumber" TEXT,
              "readValues" TEXT NOT NULL ON CONFLICT REPLACE DEFAULT '[]',
              "tier" TEXT NOT NULL,
              "state" TEXT NOT NULL
            ) STRICT
            """
        )
        .execute(db)
        try #sql(
            """
            CREATE TABLE "scannedAssets" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "localIdentifier" TEXT NOT NULL,
              "assetModifiedAt" TEXT,
              "featurePrint" BLOB,
              "visionRevision" INTEGER
            ) STRICT
            """
        )
        .execute(db)
        for (table, column) in [
            ("meterDevices", "meterID"),
            ("registers", "meterID"),
            ("readings", "registerID"),
            ("readings", "deviceID"),
            ("meterReferences", "deviceID"),
            ("photoCandidates", "deviceID")
        ] {
            try #sql(
                """
                CREATE INDEX "index_\(raw: table)_on_\(raw: column)" ON "\(raw: table)"("\(raw: column)")
                """
            )
            .execute(db)
        }
    }
}
