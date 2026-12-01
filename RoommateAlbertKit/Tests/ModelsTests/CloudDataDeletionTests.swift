import Dependencies
import Foundation
import Models
import SQLiteData
import Testing

extension BaseSuite.CloudSyncTests {
    // On a file, as in the app: with an in-memory database SQLiteData keeps the metadatabase in
    // memory too, and its `deleteLocalData()` then fails to attach it again.
    @Test(arguments: [true, false])
    func deletingTheCloudDataEmptiesTheSyncedTablesAndForgetsTheirSyncState(isRunning: Bool) async throws {
        let zoneDeletions = LockIsolated(0)
        try await withDependencies {
            try $0.bootstrapDatabase(at: "RoommateAlbert.sqlite")
            try $0.bootstrapCloudSync(startImmediately: false) { _ in }
        } operation: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            @Dependency(\.defaultDatabase) var database
            // Awaited, unlike a start at init: a reset comes long after launch, with the engine idle.
            if isRunning {
                try await syncEngine.start()
            }
            try await database.write { db in
                try db.seed { Meter(id: UUID(-1), name: "Gas", kind: .gas) }
            }
            let metadataBefore = try await database.write { db in try SyncMetadata.count().fetchOne(db) }

            try await syncEngine.deleteCloudData { zoneDeletions.withValue { $0 += 1 } }

            let meters = try await database.write { db in try Meter.count().fetchOne(db) }
            // No metadata, not even of a deletion: a later fetch of the deleted zone finds nothing to delete.
            let metadata = try await database.write { db in try SyncMetadata.count().fetchOne(db) }
            #expect(metadataBefore == 1)
            #expect(zoneDeletions.value == 1)
            #expect(meters == 0)
            #expect(metadata == 0)
            #expect(syncEngine.isRunning == isRunning)
        }
    }

    @Test func aFailedZoneDeletionKeepsTheRowsAndTheRunningEngine() async throws {
        struct Offline: Error {}
        try await withDependencies {
            try $0.bootstrapDatabase(at: "RoommateAlbert.sqlite")
            try $0.bootstrapCloudSync(startImmediately: false) { _ in }
        } operation: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            @Dependency(\.defaultDatabase) var database
            try await syncEngine.start()
            try await database.write { db in
                try db.seed { Meter(id: UUID(-1), name: "Gas", kind: .gas) }
            }

            await #expect(throws: Offline.self) {
                try await syncEngine.deleteCloudData { throw Offline() }
            }

            let meters = try await database.write { db in try Meter.count().fetchOne(db) }
            let metadata = try await database.write { db in try SyncMetadata.count().fetchOne(db) }
            #expect(meters == 1)
            #expect(metadata == 1)
            #expect(syncEngine.isRunning)
        }
    }
}
