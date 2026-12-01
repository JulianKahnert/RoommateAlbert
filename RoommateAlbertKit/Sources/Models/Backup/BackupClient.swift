import Dependencies
import DependenciesMacros
import Foundation
import Logging
import SQLiteData

/// Writes a backup of `defaultDatabase` and merges one back in.
///
/// A dependency client, so a reducer effect calls it and a `TestStore` overrides it. A backup is
/// the database file itself, readable without the app by any SQLite tool.
@DependencyClient
public struct BackupClient: Sendable {
    /// Writes a backup to a new temporary file named `RoommateAlbert <yyyy-MM-dd>.sqlite`, after
    /// today in the local time zone, and returns its URL.
    public var create: @Sendable () async throws -> URL
    /// Writes an Import Backup, the backup taken before every import, to `Backups/` in the app's
    /// Documents folder, which the Files app shows, and returns its URL; see
    /// ``SQLiteData/DatabaseWriter/writeImportBackup(into:at:timeZone:)``. The app deletes none.
    public var createImportBackup: @Sendable () async throws -> URL
    /// Merges the backup at `url`, security-scoped when it comes from a file importer, into the
    /// database; see ``SQLiteData/DatabaseWriter/importBackup(from:)``.
    public var importFile: @Sendable (_ url: URL) async throws -> BackupReport
    /// Writes every reading and its photo to a new temporary ZIP archive named
    /// `RoommateAlbert <yyyy-MM-dd>.zip`, after today in the local time zone, and returns its URL;
    /// see ``SQLiteData/DatabaseReader/writeReadingsArchive(named:)``.
    public var exportArchive: @Sendable () async throws -> URL
    /// Writes every reading with the price per unit in force, without photos, to a new temporary
    /// CSV file named `RoommateAlbert <yyyy-MM-dd>.csv`, after today in the local time zone, and
    /// returns its URL; see ``SQLiteData/DatabaseReader/writeReadingsCSV(named:)``.
    public var exportCSV: @Sendable () async throws -> URL
}

/// Where `BackupClient` logs; a test binds a logger that records.
enum BackupLog {
    @TaskLocal static var logger = Logger(label: "Backup")
}

extension BackupClient: DependencyKey {
    public static var liveValue: BackupClient {
        BackupClient(
            create: {
                @Dependency(\.continuousClock) var clock
                @Dependency(\.defaultDatabase) var database
                let logger = BackupLog.logger
                logger.info("Creating a backup")
                do {
                    let directory = try FileManager.default.url(
                        for: .itemReplacementDirectory,
                        in: .userDomainMask,
                        appropriateFor: .temporaryDirectory,
                        create: true
                    )
                    let backup = directory.appending(path: "\(todaysName()).sqlite")
                    let duration = try await clock.timed { try await database.writeBackup(to: backup) }.duration
                    logger.info(
                        "Created a backup",
                        metadata: [
                            "path": "\(backup.path(percentEncoded: false))",
                            "size": "\(fileSize(of: backup))",
                            "duration": "\(duration)"
                        ]
                    )
                    return backup
                } catch {
                    logger.error("Creating a backup failed", error: error, metadata: errorMetadata(error))
                    throw error
                }
            },
            createImportBackup: {
                @Dependency(\.continuousClock) var clock
                @Dependency(\.defaultDatabase) var database
                @Dependency(\.date.now) var now
                @Dependency(\.timeZone) var timeZone
                let logger = BackupLog.logger
                logger.info("Creating an Import Backup")
                do {
                    // Not localized: the import area's footer and report name it as it is.
                    let folder = URL.documentsDirectory.appending(path: "Backups", directoryHint: .isDirectory)
                    let (backup, duration) = try await clock.timed { try await database.writeImportBackup(into: folder, at: now, timeZone: timeZone) }
                    logger.info(
                        "Created an Import Backup",
                        metadata: [
                            "path": "\(backup.path(percentEncoded: false))",
                            "size": "\(fileSize(of: backup))",
                            "duration": "\(duration)"
                        ]
                    )
                    return backup
                } catch {
                    logger.error("Creating an Import Backup failed", error: error, metadata: errorMetadata(error))
                    throw error
                }
            },
            importFile: { url in
                @Dependency(\.continuousClock) var clock
                @Dependency(\.defaultDatabase) var database
                let logger = BackupLog.logger
                let isAccessing = url.startAccessingSecurityScopedResource()
                defer {
                    if isAccessing {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                logger.info("Importing a backup", metadata: ["path": "\(url.path(percentEncoded: false))", "size": "\(fileSize(of: url))"])
                do {
                    let (report, duration) = try await clock.timed { try await database.importBackup(from: url) }
                    var metadata = report.logMetadata
                    metadata["duration"] = "\(duration)"
                    logger.info("Imported a backup", metadata: metadata)
                    return report
                } catch {
                    logger.error("Importing a backup failed", error: error, metadata: errorMetadata(error))
                    throw error
                }
            },
            exportArchive: {
                @Dependency(\.defaultDatabase) var database
                return try await database.writeReadingsArchive(named: todaysName())
            },
            exportCSV: {
                @Dependency(\.defaultDatabase) var database
                return try await database.writeReadingsCSV(named: todaysName())
            }
        )
    }
}

extension BackupReport {
    /// Every count, as `<table>.inserted` and `<table>.skipped`.
    var logMetadata: Logger.Metadata {
        var metadata: Logger.Metadata = [:]
        for table in Self.tables {
            metadata["\(table.name).inserted"] = "\(self[keyPath: table.counts].inserted)"
            metadata["\(table.name).skipped"] = "\(self[keyPath: table.counts].skipped)"
        }
        return metadata
    }
}

/// The byte size of the file at `url`, or `unknown` when it cannot be read; a log line never fails.
private func fileSize(of url: URL) -> String {
    do {
        return try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map { "\($0)" } ?? "unknown"
    } catch {
        return "unknown"
    }
}

private func errorMetadata(_ error: any Error) -> Logger.Metadata {
    ["description": "\(String(describing: error))", "localizedDescription": "\(error.localizedDescription)"]
}

/// `RoommateAlbert <yyyy-MM-dd>`, after today in the local time zone.
private func todaysName() -> String {
    @Dependency(\.date.now) var now
    @Dependency(\.timeZone) var timeZone
    return "RoommateAlbert \(now.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()))"
}
