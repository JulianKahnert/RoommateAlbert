import CustomDump
import Dependencies
import Foundation
@testable import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite.CloudSyncTests {
    @Test(arguments: [
        (false, false, "tag" as String?, Int64(5), Int64(5), true),
        (true, true, "tag", 5, 5, true),
        (true, false, nil, 5, 5, true),
        (true, false, "tag", 6, 5, true),
        (true, false, "tag", 5, 5, false),
        (true, false, "tag", 4, 5, false)
    ])
    func pendingUploadFollowsTheMetadata(
        hasMetadata: Bool,
        isDeleted: Bool,
        tag: String?,
        local: Int64,
        server: Int64,
        expected: Bool
    ) {
        let pending = LocalSyncRecord.isPendingUpload(
            hasMetadata: hasMetadata,
            isDeleted: isDeleted,
            changeTag: tag,
            localModification: local,
            serverModification: server
        )
        #expect(pending == expected)
    }

    private func local(_ table: String, _ id: String, onDevice: Bool = true, pending: Bool = false, tag: String? = "a") -> LocalSyncRecord {
        LocalSyncRecord(table: table, id: id, isOnDevice: onDevice, isPendingUpload: pending, confirmedChangeTag: tag)
    }

    private func row(_ category: SyncCategory, _ rows: [SyncStatusRow], sourceLocation: SourceLocation = #_sourceLocation) -> SyncStatusRow {
        guard let row = rows.first(where: { $0.category == category }) else {
            Issue.record("No row for \(category)", sourceLocation: sourceLocation)
            return SyncStatusRow(category: category, onDevice: -1, inCloud: nil, toUpload: -1, toDownload: nil)
        }
        return row
    }

    @Test func equalSidesShowNothingToDo() {
        let rows = SyncStatusRow.rows(
            local: [local("meters", "1"), local("readings", "2")],
            cloud: [CloudSyncRecord(table: "meters", id: "1", changeTag: "a"), CloudSyncRecord(table: "readings", id: "2", changeTag: "a")]
        )
        #expect(rows.map(\.category) == SyncCategory.allCases)
        #expect(rows.allSatisfy { $0.toUpload == 0 && $0.toDownload == 0 })
        #expect(row(.meters, rows).onDevice == 1 && row(.meters, rows).inCloud == 1)
    }

    @Test func aLocalOnlyRecordIsToUpload() {
        let rows = SyncStatusRow.rows(local: [local("readings", "1", pending: true, tag: nil)], cloud: [])
        #expect(row(.readings, rows).toUpload == 1)
        #expect(row(.readings, rows).toDownload == 0)
    }

    @Test func aCloudOnlyRecordIsToDownload() {
        let rows = SyncStatusRow.rows(local: [], cloud: [CloudSyncRecord(table: "readings", id: "1", changeTag: "a")])
        #expect(row(.readings, rows).toDownload == 1)
        #expect(row(.readings, rows).inCloud == 1)
    }

    @Test func aDifferentChangeTagIsToDownload() {
        let rows = SyncStatusRow.rows(local: [local("readings", "1")], cloud: [CloudSyncRecord(table: "readings", id: "1", changeTag: "b")])
        #expect(row(.readings, rows).toDownload == 1)
    }

    @Test func aConfirmedRecordMissingInTheCloudIsToDownload() {
        let rows = SyncStatusRow.rows(local: [local("readings", "1")], cloud: [])
        #expect(row(.readings, rows).toDownload == 1)
    }

    @Test func aPendingDeletionStillInTheCloudIsToUploadOnly() {
        let rows = SyncStatusRow.rows(
            local: [local("readings", "1", onDevice: false, pending: true)],
            cloud: [CloudSyncRecord(table: "readings", id: "1", changeTag: "b")]
        )
        #expect(row(.readings, rows).toUpload == 1)
        #expect(row(.readings, rows).toDownload == 0)
        #expect(row(.readings, rows).onDevice == 0)
    }

    @Test func everyTableCountsOnItsOwn() {
        let rows = SyncStatusRow.rows(
            local: [local("meters", "1"), local("meterDevices", "2", pending: true), local("registers", "3", pending: true),
                    local("tariffs", "4"), local("tariffPrices", "5", pending: true)],
            cloud: [CloudSyncRecord(table: "meters", id: "1", changeTag: "a"), CloudSyncRecord(table: "tariffs", id: "4", changeTag: "a")]
        )
        #expect(row(.meters, rows) == SyncStatusRow(category: .meters, onDevice: 1, inCloud: 1, toUpload: 0, toDownload: 0))
        #expect(row(.meterDevices, rows) == SyncStatusRow(category: .meterDevices, onDevice: 1, inCloud: 0, toUpload: 1, toDownload: 0))
        #expect(row(.tariffPrices, rows) == SyncStatusRow(category: .tariffPrices, onDevice: 1, inCloud: 0, toUpload: 1, toDownload: 0))
        #expect(row(.tariffs, rows) == SyncStatusRow(category: .tariffs, onDevice: 1, inCloud: 1, toUpload: 0, toDownload: 0))
    }

    @Test func aMetadataOnlyRecordIsToDownload() {
        // SQLiteData writes the metadata of a fetched record before its row.
        let rows = SyncStatusRow.rows(
            local: [local("readings", "1", onDevice: false)],
            cloud: [CloudSyncRecord(table: "readings", id: "1", changeTag: "a")]
        )
        #expect(row(.readings, rows).toDownload == 1)
        #expect(row(.readings, rows).onDevice == 0)
    }

    @Test func missingAndNewRecordsAddUpToTheCloudCount() {
        let rows = SyncStatusRow.rows(
            local: [local("readings", "1"), local("readings", "2", pending: true, tag: nil), local("readings", "3", onDevice: false)],
            cloud: [
                CloudSyncRecord(table: "readings", id: "1", changeTag: "a"),
                CloudSyncRecord(table: "readings", id: "3", changeTag: "a"),
                CloudSyncRecord(table: "readings", id: "4", changeTag: "a")
            ]
        )
        let readings = row(.readings, rows)
        #expect(readings.onDevice + (readings.toDownload ?? 0) - readings.toUpload == readings.inCloud)
    }

    @Test func withoutACloudCheckTheCloudColumnsAreUnknown() {
        let rows = SyncStatusRow.rows(local: [local("readings", "1", pending: true)], cloud: nil)
        #expect(row(.readings, rows) == SyncStatusRow(category: .readings, onDevice: 1, inCloud: nil, toUpload: 1, toDownload: nil))
    }

    @Test func aSeededMeterIsOnTheDeviceAndPendingUploadUntilItIsDeleted() throws {
        try withDependencies {
            try $0.bootstrapCloudSync(startImmediately: false) { _ in }
        } operation: {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed { Meter(id: UUID(-1), name: "Gas", kind: .gas) }
            }
            // The in-memory metadatabase is shared, so other tests' records are in the list too.
            let id = UUID(-1).uuidString.lowercased()
            let seeded = try database.read { try $0.localSyncRecords() }.filter { $0.table == "meters" && $0.id == id }
            #expect(seeded.map(\.isOnDevice) == [true])
            #expect(seeded.map(\.isPendingUpload) == [true])

            try database.write { db in try Meter.find(UUID(-1)).delete().execute(db) }
            let deleted = try database.read { try $0.localSyncRecords() }.filter { $0.table == "meters" && $0.id == id }
            #expect(deleted.map(\.isOnDevice) == [false])
            #expect(deleted.map(\.isPendingUpload) == [true])
        }
    }
}
