import CloudKit
import Foundation
import SQLiteData

/// A synced table, in the order the sync screen lists them; the raw value is the table's name.
public enum SyncCategory: String, CaseIterable, Sendable {
    case meters
    case meterDevices
    case registers
    case readings
    case readingPhotos
    case meterReferences
    case tariffs
    case tariffPrices
    case searchedPhotos
}

/// One synced record as this device knows it: the row, and what the sync metadata says about it.
public struct LocalSyncRecord: Hashable, Sendable {
    public var table: String
    /// The primary key, lowercased.
    public var id: String
    /// The row exists; `false` for a deletion the server has not confirmed yet.
    public var isOnDevice: Bool
    public var isPendingUpload: Bool
    /// The change tag of the server record this device last saw; `nil` before the first confirmation.
    public var confirmedChangeTag: String?

    public init(table: String, id: String, isOnDevice: Bool, isPendingUpload: Bool, confirmedChangeTag: String?) {
        self.table = table
        self.id = id
        self.isOnDevice = isOnDevice
        self.isPendingUpload = isPendingUpload
        self.confirmedChangeTag = confirmedChangeTag
    }

    /// Whether the server lacks this record or an edit of it.
    ///
    /// A record is confirmed once the server's record carries a change tag and the edit time it
    /// stores is not older than the local one.
    static func isPendingUpload(
        hasMetadata: Bool,
        isDeleted: Bool,
        changeTag: String?,
        localModification: Int64,
        serverModification: Int64
    ) -> Bool {
        !hasMetadata || isDeleted || changeTag == nil || localModification > serverModification
    }
}

/// One record of the private database, from its system fields alone.
public struct CloudSyncRecord: Hashable, Sendable {
    public var table: String
    /// The primary key, lowercased.
    public var id: String
    public var changeTag: String?

    public init(table: String, id: String, changeTag: String?) {
        self.table = table
        self.id = id
        self.changeTag = changeTag
    }

    init?(_ record: CKRecord) {
        // The record name is "<primary key>:<table>".
        guard let separator = record.recordID.recordName.lastIndex(of: ":") else { return nil }
        let name = record.recordID.recordName
        table = String(name[name.index(after: separator)...])
        id = name[..<separator].lowercased()
        changeTag = record.recordChangeTag
    }
}

extension Database {
    /// Every synced record this device has a row or sync metadata for.
    ///
    /// Needs the metadatabase attached to the connection (`bootstrapDatabase(at:attachingSyncMetadata:)`).
    public func localSyncRecords() throws -> [LocalSyncRecord] {
        let tables = DependencyValues.syncedTables
        let metadata = try SyncMetadata.where { $0.recordType.in(tables) }.fetchAll(self)
        var metadataByRecord: [String: SyncMetadata] = [:]
        for row in metadata {
            metadataByRecord["\(row.recordType):\(row.recordPrimaryKey.lowercased())"] = row
        }

        var records: [LocalSyncRecord] = []
        var seen: Set<String> = []
        for table in tables {
            let ids = try String.fetchAll(self, sql: "SELECT lower(\"id\") FROM \"\(table)\"")
            for id in ids {
                let key = "\(table):\(id)"
                seen.insert(key)
                records.append(record(table: table, id: id, isOnDevice: true, metadata: metadataByRecord[key]))
            }
        }
        for (key, row) in metadataByRecord where !seen.contains(key) {
            records.append(record(table: row.recordType, id: row.recordPrimaryKey.lowercased(), isOnDevice: false, metadata: row))
        }
        return records
    }

    private func record(table: String, id: String, isOnDevice: Bool, metadata: SyncMetadata?) -> LocalSyncRecord {
        let tag = metadata?.lastKnownServerRecord?.recordChangeTag
        let serverModification = metadata?._lastKnownServerRecordAllFields?
            .encryptedValues["sqlitedata_icloud_userModificationTime"] as? Int64 ?? -1
        return LocalSyncRecord(
            table: table,
            id: id,
            isOnDevice: isOnDevice,
            isPendingUpload: LocalSyncRecord.isPendingUpload(
                hasMetadata: metadata != nil,
                isDeleted: metadata?._isDeleted ?? false,
                changeTag: tag,
                localModification: metadata?.userModificationTime ?? 0,
                serverModification: serverModification
            ),
            confirmedChangeTag: tag
        )
    }
}

/// The synced records the private database holds, without their fields, so no photo is downloaded.
public func fetchCloudSyncRecords(in database: CKDatabase) async throws -> [CloudSyncRecord] {
    let tables = Set(DependencyValues.syncedTables)
    // A record changed on the server between two pages shows up on both; the last page wins.
    var records: [String: CloudSyncRecord] = [:]
    // The default zone answers "AppDefaultZone does not support getChanges call".
    let zones = try await database.allRecordZones().filter { $0.zoneID != CKRecordZone.default().zoneID }
    for zone in zones {
        var token: CKServerChangeToken?
        var moreComing = true
        while moreComing {
            try Task.checkCancellation()
            let changes = try await database.recordZoneChanges(inZoneWith: zone.zoneID, since: token, desiredKeys: [])
            for result in changes.modificationResultsByID.values {
                if case let .success(modification) = result,
                   let record = CloudSyncRecord(modification.record),
                   tables.contains(record.table) {
                    records["\(record.table):\(record.id)"] = record
                }
            }
            token = changes.changeToken
            moreComing = changes.moreComing
        }
    }
    return Array(records.values)
}

/// One line of the sync screen's data section.
public struct SyncStatusRow: Equatable, Sendable {
    public var category: SyncCategory
    public var onDevice: Int
    /// `nil` while there is no check against iCloud.
    public var inCloud: Int?
    /// Records of this table iCloud lacks or has an older version of.
    public var toUpload: Int
    /// Records of this table iCloud has that this device lacks or has an older version of; `nil`
    /// while there is no check against iCloud.
    public var toDownload: Int?

    public init(category: SyncCategory, onDevice: Int, inCloud: Int?, toUpload: Int, toDownload: Int?) {
        self.category = category
        self.onDevice = onDevice
        self.inCloud = inCloud
        self.toUpload = toUpload
        self.toDownload = toDownload
    }

    /// One row per synced table. Without `cloud` the iCloud column and the downloads stay unknown.
    public static func rows(local: [LocalSyncRecord], cloud: [CloudSyncRecord]?) -> [SyncStatusRow] {
        var cloudByRecord: [String: CloudSyncRecord] = [:]
        for record in cloud ?? [] {
            cloudByRecord["\(record.table):\(record.id)"] = record
        }
        let localByRecord = Dictionary(local.map { ("\($0.table):\($0.id)", $0) }, uniquingKeysWith: { first, _ in first })

        return SyncCategory.allCases.map { category in
            let table = category.rawValue
            let localInTable = local.filter { $0.table == table }
            let onDevice = localInTable.filter(\.isOnDevice).count
            let upload = localInTable.filter(\.isPendingUpload).count
            guard let cloud else {
                return SyncStatusRow(category: category, onDevice: onDevice, inCloud: nil, toUpload: upload, toDownload: nil)
            }
            let cloudInTable = cloud.filter { $0.table == table }
            var download = 0
            for record in cloudInTable {
                // SQLiteData writes a fetched record's metadata before its row, so metadata alone is not here yet.
                guard let known = localByRecord["\(record.table):\(record.id)"], known.isPendingUpload || known.isOnDevice else {
                    download += 1
                    continue
                }
                if !known.isPendingUpload, known.confirmedChangeTag != record.changeTag { download += 1 }
            }
            // Confirmed here, gone from iCloud: deleted on another device.
            download += localInTable.filter {
                !$0.isPendingUpload && $0.confirmedChangeTag != nil && cloudByRecord["\($0.table):\($0.id)"] == nil
            }.count
            return SyncStatusRow(category: category, onDevice: onDevice, inCloud: cloudInTable.count, toUpload: upload, toDownload: download)
        }
    }
}
