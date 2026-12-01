import Foundation
import SQLiteData

/// What one backup import added and found already present, per table.
public struct BackupReport: Equatable, Sendable {
    public struct Counts: Equatable, Sendable {
        public var inserted: Int
        /// Rows whose primary key was already in the database, and reading photos of a reading
        /// that already had one.
        public var skipped: Int

        public init(inserted: Int = 0, skipped: Int = 0) {
            self.inserted = inserted
            self.skipped = skipped
        }
    }

    public var meters: Counts
    public var meterDevices: Counts
    public var registers: Counts
    public var readings: Counts
    public var readingPhotos: Counts
    public var meterReferences: Counts
    public var photoCandidates: Counts
    public var tariffs: Counts
    public var tariffPrices: Counts

    public init(
        meters: Counts = Counts(),
        meterDevices: Counts = Counts(),
        registers: Counts = Counts(),
        readings: Counts = Counts(),
        readingPhotos: Counts = Counts(),
        meterReferences: Counts = Counts(),
        photoCandidates: Counts = Counts(),
        tariffs: Counts = Counts(),
        tariffPrices: Counts = Counts()
    ) {
        self.meters = meters
        self.meterDevices = meterDevices
        self.registers = registers
        self.readings = readings
        self.readingPhotos = readingPhotos
        self.meterReferences = meterReferences
        self.photoCandidates = photoCandidates
        self.tariffs = tariffs
        self.tariffPrices = tariffPrices
    }

    // Parents before children, so every foreign key finds its row. `scannedAssets` stays out:
    // its local identifiers belong to the device that scanned, and the next scan rebuilds it.
    static var tables: [(name: String, counts: WritableKeyPath<Self, Counts>)] {
        [
            (Meter.tableName, \.meters),
            (MeterDevice.tableName, \.meterDevices),
            (Register.tableName, \.registers),
            (Tariff.tableName, \.tariffs),
            (TariffPrice.tableName, \.tariffPrices),
            (Reading.tableName, \.readings),
            (ReadingPhoto.tableName, \.readingPhotos),
            (MeterReference.tableName, \.meterReferences),
            (PhotoCandidate.tableName, \.photoCandidates)
        ]
    }
}

/// Why a file cannot be imported as a backup. Nothing is imported in either case.
public enum BackupError: Error, Equatable, Sendable {
    /// Not an SQLite file, or one without this app's tables and migrations.
    case notABackup
    /// Its migrations include one this build does not know, so a newer version wrote it.
    case createdByNewerVersion
}

extension DatabaseWriter {
    /// Writes a consistent copy of the whole database, reference images included, to a new file
    /// at `url`, which any SQLite tool can open.
    @concurrent
    public func writeBackup(to url: URL) async throws {
        // `VACUUM` refuses to run inside a transaction.
        try await writeWithoutTransaction { db in
            try #sql("VACUUM INTO \(bind: url.path(percentEncoded: false))").execute(db)
        }
    }

    /// Writes an Import Backup, the backup taken before an import, into `folder`, creating it, and
    /// returns its URL.
    ///
    /// It is named `RoommateAlbert <yyyy-MM-dd HH-mm>.sqlite` after `date` in `timeZone`; when that
    /// name is taken, the first free one of ` 2`, ` 3`, … is appended, so no backup overwrites another.
    @concurrent
    public func writeImportBackup(into folder: URL, at date: Date, timeZone: TimeZone) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let minute = date.formatted(
            Date.VerbatimFormatStyle(
                format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))-\(minute: .twoDigits)",
                timeZone: timeZone,
                calendar: Calendar(identifier: .gregorian)
            )
        )
        let stem = "RoommateAlbert \(minute)"
        var backup = folder.appending(path: "\(stem).sqlite")
        var suffix = 2
        while FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)) {
            backup = folder.appending(path: "\(stem) \(suffix).sqlite")
            suffix += 1
        }
        try await writeBackup(to: backup)
        return backup
    }

    /// Merges the backup at `url` into this database in one transaction and reports what it added.
    ///
    /// Rows are matched by primary key: a row whose ID is already here is skipped, however its
    /// columns differ. A reading photo is also skipped when its reading has one, as each device
    /// stores a reading's photo under its own ID. Into an empty database this restores everything
    /// but the scan cache.
    /// Known limit: data created independently on two devices, including two separate imports
    /// of the previous version's data, has different IDs and arrives twice.
    ///
    /// The file itself is never written: a copy is validated and migrated to this build's schema,
    /// so an older backup gets the later migrations.
    @concurrent
    public func importBackup(from url: URL) async throws -> BackupReport {
        let directory = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: .temporaryDirectory,
            create: true
        )
        // Best effort: the system purges its temporary items anyway.
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appending(path: "backup.sqlite")
        try FileManager.default.copyItem(at: url, to: copy)
        // Committed rows may still sit in `-wal`; SQLite rebuilds `-shm` from it.
        let log = URL(filePath: url.path(percentEncoded: false) + "-wal")
        if FileManager.default.fileExists(atPath: log.path(percentEncoded: false)) {
            try FileManager.default.copyItem(at: log, to: URL(filePath: copy.path(percentEncoded: false) + "-wal"))
        }
        try migrateBackup(at: copy)
        return try await writeWithoutTransaction { db in
            try db.mergeBackup(at: copy)
        }
    }
}

private func migrateBackup(at url: URL) throws {
    let migrator = Schema.migrator
    do {
        let backup = try DatabaseQueue(path: url.path(percentEncoded: false))
        try backup.read { db in
            guard let first = migrator.migrations.first, try migrator.appliedIdentifiers(db).contains(first) else {
                throw BackupError.notABackup
            }
            if try migrator.hasBeenSuperseded(db) {
                throw BackupError.createdByNewerVersion
            }
        }
        try migrator.migrate(backup)
        // After migrating: a backup from before a later migration lacks that migration's tables.
        try backup.read { db in
            guard try BackupReport.tables.allSatisfy({ try db.tableExists($0.name) }) else {
                throw BackupError.notABackup
            }
        }
        try backup.close()
    } catch let error as DatabaseError where error.resultCode == .SQLITE_NOTADB {
        throw BackupError.notABackup
    }
}

extension Database {
    // `ATTACH` refuses to run inside a transaction, so the merge opens its own.
    fileprivate func mergeBackup(at url: URL) throws -> BackupReport {
        try #sql("ATTACH DATABASE \(bind: url.path(percentEncoded: false)) AS \"backup\"").execute(self)
        let merged = Result {
            var report = BackupReport()
            try inTransaction {
                for table in BackupReport.tables {
                    report[keyPath: table.counts] = try mergeRows(of: table.name)
                }
                return .commit
            }
            return report
        }
        try #sql("DETACH DATABASE \"backup\"").execute(self)
        return try merged.get()
    }

    // The live table's columns: a backup from before a column was dropped still has it.
    private func mergeRows(of table: String) throws -> BackupReport.Counts {
        let columns = try columns(in: table, in: "main").map { "\"\($0.name)\"" }.joined(separator: ", ")
        let total = try #sql("SELECT count(*) FROM \"backup\".\"\(raw: table)\"", as: Int.self).fetchOne(self) ?? 0
        let onePhotoPerReading = table == ReadingPhoto.tableName ? #"AND "readingID" NOT IN (SELECT "readingID" FROM "main"."readingPhotos")"# : ""
        try #sql(
            """
            INSERT INTO "main"."\(raw: table)" (\(raw: columns))
            SELECT \(raw: columns) FROM "backup"."\(raw: table)"
            WHERE "id" NOT IN (SELECT "id" FROM "main"."\(raw: table)") \(raw: onePhotoPerReading)
            """
        )
        .execute(self)
        return BackupReport.Counts(inserted: changesCount, skipped: total - changesCount)
    }
}
