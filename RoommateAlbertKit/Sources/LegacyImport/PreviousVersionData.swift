import Foundation
import Logging

/// What the previous version left on this device, so settings can offer to import it.
public struct PreviousVersionData: Equatable, Sendable {
    /// The Core Data store `private.sqlite` in Application Support, photos included.
    public struct Store: Equatable, Sendable {
        public var url: URL
        /// The later of the store's and its write-ahead log's; the log holds the latest writes.
        public var modifiedAt: Date
        /// In bytes, store and write-ahead log together.
        public var size: Int

        public init(url: URL, modifiedAt: Date, size: Int) {
            self.url = url
            self.modifiedAt = modifiedAt
            self.size = size
        }
    }

    /// One of the up to 90 daily JSON backups in `Documents/RoommateAlbertBackups/`. They hold
    /// meters, readings and tariffs, no photos.
    public struct AutomaticBackup: Equatable, Sendable {
        public var url: URL
        /// From the file name, `Date.ISO8601Format()` with every `:` replaced by `-`.
        public var createdAt: Date

        public init(url: URL, createdAt: Date) {
            self.url = url
            self.createdAt = createdAt
        }
    }

    public var store: Store?
    /// Newest first.
    public var automaticBackups: [AutomaticBackup]

    public init(store: Store? = nil, automaticBackups: [AutomaticBackup] = []) {
        self.store = store
        self.automaticBackups = automaticBackups
    }
}

extension PreviousVersionData {
    /// Whether the data holds at least one reading, which a file's existence does not say: a store
    /// and every backup can be empty, 42 bytes each. The newest automatic backup answers first, a JSON
    /// file without photos; when it is empty, unreadable or missing, the store's datapoints are counted
    /// on a copy. Nothing is imported, and a source that cannot be read counts as empty; the log says why.
    func hasReadings() -> Bool {
        let logger = LegacyImportLog.logger
        if let backup = automaticBackups.first {
            do {
                if try !JSONBackupSource(url: backup.url).read().datapoints.isEmpty { return true }
            } catch {
                logger.error("Reading the newest automatic backup failed", error: error, metadata: errorMetadata(error))
            }
        }
        guard let store else { return false }
        do {
            return try CoreDataStoreSource(url: store.url).datapointCount() > 0
        } catch {
            logger.error("Counting the previous version's readings failed", error: error, metadata: errorMetadata(error))
            return false
        }
    }

    /// Looks in `containerDirectory` for the store and in `documentsDirectory` for the backups.
    /// A folder that cannot be read counts as empty; the log says why.
    static func find(containerDirectory: URL, documentsDirectory: URL) -> PreviousVersionData {
        let logger = LegacyImportLog.logger
        let data = PreviousVersionData(
            store: findStore(at: containerDirectory.appending(path: "private.sqlite"), logger: logger),
            automaticBackups: findAutomaticBackups(in: documentsDirectory.appending(path: "RoommateAlbertBackups", directoryHint: .isDirectory), logger: logger)
        )
        logger.info(
            "Looked for the previous version's data",
            metadata: [
                "store": "\(data.store?.url.path(percentEncoded: false) ?? "none")",
                "storeModifiedAt": "\(data.store.map { $0.modifiedAt.formatted(.iso8601) } ?? "none")",
                "storeSize": "\(data.store.map { "\($0.size)" } ?? "none")",
                "automaticBackups": "\(data.automaticBackups.count)",
                "newestAutomaticBackup": "\(data.automaticBackups.first?.url.lastPathComponent ?? "none")"
            ]
        )
        return data
    }

    private static func findStore(at url: URL, logger: Logger) -> Store? {
        let log = URL(filePath: url.path(percentEncoded: false) + "-wal")
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        do {
            var modifiedAt = Date.distantPast
            var size = 0
            for file in [url, log] where FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                let values = try file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                modifiedAt = max(modifiedAt, values.contentModificationDate ?? .distantPast)
                size += values.fileSize ?? 0
            }
            return Store(url: url, modifiedAt: modifiedAt, size: size)
        } catch {
            logger.error("Reading the previous version's store failed", error: error, metadata: errorMetadata(error))
            return nil
        }
    }

    private static func findAutomaticBackups(in folder: URL, logger: Logger) -> [AutomaticBackup] {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return [] }
        // Names, not URLs: `contentsOfDirectory(at:)` resolves `/var` to `/private/var`.
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).map { folder.appending(path: $0) }
        } catch {
            logger.error("Listing the previous version's automatic backups failed", error: error, metadata: errorMetadata(error))
            return []
        }
        var backups: [AutomaticBackup] = []
        for file in files where file.pathExtension == "json" {
            guard let createdAt = backupDate(fromName: file.deletingPathExtension().lastPathComponent) else {
                logger.debug("Skipped a file among the automatic backups", metadata: ["file": "\(file.lastPathComponent)"])
                continue
            }
            backups.append(AutomaticBackup(url: file, createdAt: createdAt))
        }
        return backups.sorted { $0.createdAt > $1.createdAt }
    }

    // `2023-04-02T10-00-00Z` back to `2023-04-02T10:00:00Z`: only the time part had its `:` replaced.
    private static func backupDate(fromName name: String) -> Date? {
        let parts = name.split(separator: "T", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        return try? Date("\(parts[0])T\(parts[1].replacingOccurrences(of: "-", with: ":"))", strategy: .iso8601)
    }
}
