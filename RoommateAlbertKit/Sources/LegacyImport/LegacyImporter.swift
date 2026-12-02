import Dependencies
import DependenciesMacros
import Foundation
import Logging

/// The one entry point the app and the CLI know for importing the old app's data (ADR-006).
///
/// Deleting the import means deleting this target and its two call sites. A dependency client, so
/// a reducer effect calls it and a `TestStore` overrides it. The import runs only when the user
/// starts it, as often as they like: rows an earlier run or another format wrote are skipped and
/// counted. It only reads its sources; stores, backups and exports stay as they are.
///
/// A full run adds whatever is missing, including readings and meters the user deleted since an
/// earlier run. The tariffs-only endpoints add the old tariffs to the meters that exist and leave
/// every other table as it is.
@DependencyClient
public struct LegacyImporter: Sendable {
    /// Imports everything `source` yields.
    public var run: @Sendable (_ source: any LegacySource) async throws -> ImportReport
    /// Detects the format of a file or folder, such as the URL a file importer hands over or
    /// ``containerStore``, and imports it.
    public var importFile: @Sendable (_ url: URL) async throws -> ImportReport
    /// Imports only the tariffs `source` yields, for meters an earlier import made.
    public var runTariffs: @Sendable (_ source: any LegacySource) async throws -> ImportReport
    /// Detects the format like ``importFile`` and imports only the tariffs, like ``runTariffs``.
    public var importTariffs: @Sendable (_ url: URL) async throws -> ImportReport
    /// The old Core Data store the update left in the app container, if it is there, so settings
    /// can offer to import it. Looking never imports.
    public var containerStore: @Sendable () -> URL? = { nil }
    /// The store and the automatic backups the previous version left on this device, found
    /// without importing anything.
    public var previousVersionData: @Sendable () async -> PreviousVersionData = { PreviousVersionData() }
    /// Whether the previous version's data holds at least one reading; see
    /// ``PreviousVersionData/hasReadings()``. Looking never imports.
    public var previousVersionHasReadings: @Sendable () async -> Bool = { false }
}

extension LegacyImporter: DependencyKey {
    public static var liveValue: LegacyImporter {
        .live(containerDirectory: .applicationSupportDirectory, documentsDirectory: .documentsDirectory)
    }

    public static var testValue: LegacyImporter {
        LegacyImporter()
    }

    /// `containerDirectory` is where the old app kept `private.sqlite`:
    /// `NSPersistentContainer.defaultDirectoryURL()`, the container's Application Support folder.
    /// `documentsDirectory` holds its automatic backups in `RoommateAlbertBackups/`.
    static func live(containerDirectory: URL, documentsDirectory: URL = .documentsDirectory) -> LegacyImporter {
        LegacyImporter(
            run: { source in
                try await importLegacyData(from: source)
            },
            importFile: { url in
                try await importDetectedFormat(at: url, onlyTariffs: false)
            },
            runTariffs: { source in
                try await importLegacyData(from: source, onlyTariffs: true)
            },
            importTariffs: { url in
                try await importDetectedFormat(at: url, onlyTariffs: true)
            },
            containerStore: {
                let store = containerDirectory.appending(path: "private.sqlite")
                return FileManager.default.fileExists(atPath: store.path(percentEncoded: false)) ? store : nil
            },
            previousVersionData: {
                PreviousVersionData.find(containerDirectory: containerDirectory, documentsDirectory: documentsDirectory)
            },
            previousVersionHasReadings: {
                PreviousVersionData.find(containerDirectory: containerDirectory, documentsDirectory: documentsDirectory).hasReadings()
            }
        )
    }
}

/// Detects the format of `url` and imports it, all of it or `onlyTariffs`.
private func importDetectedFormat(at url: URL, onlyTariffs: Bool) async throws -> ImportReport {
    // Security-scoped when it comes from a file importer; a plain path otherwise.
    let isAccessing = url.startAccessingSecurityScopedResource()
    defer {
        if isAccessing {
            url.stopAccessingSecurityScopedResource()
        }
    }
    let logger = LegacyImportLog.logger
    let (requested, folderFiles) = fileMetadata(of: url)
    let metadata = requested.merging(["onlyTariffs": "\(onlyTariffs)"]) { $1 }
    logger.info("Import requested", metadata: metadata)
    for (file, size) in folderFiles {
        logger.debug("A file in the picked folder", metadata: ["file": "\(file)", "size": "\(size)"])
    }
    let format: LegacyFormat
    do {
        format = try LegacyFormat.detect(at: url)
    } catch {
        logger.error("Import failed", error: error, metadata: errorMetadata(error))
        throw error
    }
    logger.info("Detected the format", metadata: ["path": "\(url.path(percentEncoded: false))", "format": "\(format.rawValue)"])
    return try await importLegacyData(from: format.source(at: url), onlyTariffs: onlyTariffs)
}

/// The formats the old app wrote, named as the CLI's `--format` takes them.
public enum LegacyFormat: String, CaseIterable, Sendable {
    case coreData = "coredata"
    /// The daily backup, or the datapoints file of a folder export picked alone.
    case json
    case folder
    case csv

    /// The format of a file by its extension, or of a folder by the file that marks it.
    public static func detect(at url: URL) throws -> LegacyFormat {
        if isDirectory(url) {
            // The meters file marks a folder export too: a real one came without its datapoints.
            for marker in ["RoommateAlbert-datapoints.json", "RoommateAlbert-meters.json"]
            where FileManager.default.fileExists(atPath: url.appending(path: marker).path(percentEncoded: false)) {
                return .folder
            }
            if FileManager.default.fileExists(atPath: url.appending(path: "private.sqlite").path(percentEncoded: false)) {
                return .coreData
            }
        } else {
            switch url.pathExtension.lowercased() {
            case "csv":
                return .csv

            case "json":
                return .json

            case "sqlite":
                return .coreData

            default:
                break
            }
        }
        throw LegacyImportError.unsupportedFormat(path: url.path(percentEncoded: false))
    }

    /// The source that reads `url` in this format; for Core Data, `url` may also be its folder.
    public func source(at url: URL) -> any LegacySource {
        switch self {
        case .coreData:
            return CoreDataStoreSource(url: Self.isDirectory(url) ? url.appending(path: "private.sqlite") : url)

        case .json:
            return JSONBackupSource(url: url)

        case .folder:
            return FolderExportSource(url: url)

        case .csv:
            return CSVSource(url: url)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// Path, size and modification date of the file at `url`, or of a folder, with the name and size
/// of each file in the folder. A value that cannot be read goes into the metadata, never thrown.
private func fileMetadata(of url: URL) -> (Logger.Metadata, folderFiles: [(name: String, size: String)]) {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
    var metadata: Logger.Metadata = ["path": "\(url.path(percentEncoded: false))"]
    do {
        let values = try url.resourceValues(forKeys: keys)
        metadata["modifiedAt"] = "\(values.contentModificationDate.map { $0.formatted(.iso8601) } ?? "unknown")"
        metadata["isFolder"] = "\(values.isDirectory == true)"
        guard values.isDirectory == true else {
            metadata["size"] = "\(values.fileSize.map { "\($0)" } ?? "unknown")"
            return (metadata, [])
        }
        // Names, not URLs: `contentsOfDirectory(at:)` resolves `/var` to `/private/var`.
        let files = try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted()
        var size = 0
        var folderFiles: [(name: String, size: String)] = []
        for file in files {
            let fileSize = try url.appending(path: file).resourceValues(forKeys: [.fileSizeKey]).fileSize
            size += fileSize ?? 0
            folderFiles.append((file, fileSize.map { "\($0)" } ?? "unknown"))
        }
        metadata["files"] = "\(files.count)"
        metadata["size"] = "\(size)"
        return (metadata, folderFiles)
    } catch {
        metadata["unreadable"] = "\(String(describing: error))"
        return (metadata, [])
    }
}
