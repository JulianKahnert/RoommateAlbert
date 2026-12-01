import CloudKit
import CustomDump
import Dependencies
import Foundation
@testable import Models
import SQLiteData
import Testing

extension BaseSuite {
    /// The sync engine runs against SQLiteData's mock container here: `bootstrapCloudSync` validates
    /// the schema and installs its triggers on the synced tables, nothing reaches iCloud. One engine
    /// per test: a second one on the same connection finds the metadatabase attached already.
    /// Serialized: every in-memory database shares one named in-memory metadatabase, which two
    /// engines at once lock against each other.
    @Suite(.serialized) struct CloudSyncTests {
        @Test func theSchemaPassesAndOnlyTheUsersTablesSync() throws {
            try withDependencies {
                try $0.bootstrapCloudSync(startImmediately: false) { _ in }
            } operation: {
                @Dependency(\.defaultDatabase) var database
                // The engine's triggers are temporary, so they show in the connection's temp schema.
                let syncedTables = try database.read { db in
                    try String.fetchAll(db, sql: "SELECT DISTINCT tbl_name FROM sqlite_temp_master WHERE type = 'trigger' AND tbl_name NOT LIKE 'sqlitedata_%' ORDER BY tbl_name")
                }
                expectNoDifference(
                    syncedTables,
                    ["meterDevices", "meterReferences", "meters", "readingPhotos", "readings", "registers", "searchedPhotos", "tariffPrices", "tariffs"]
                )
            }
        }

        @Test func theEngineWaitsWhenSyncIsOff() throws {
            try withDependencies {
                try $0.bootstrapCloudSync(startImmediately: false) { _ in }
            } operation: {
                @Dependency(\.defaultSyncEngine) var syncEngine
                #expect(!syncEngine.isRunning)
            }
        }

        @Test func theEngineRunsWhenSyncIsOn() throws {
            try withDependencies {
                try $0.bootstrapCloudSync(startImmediately: true) { _ in }
            } operation: {
                @Dependency(\.defaultSyncEngine) var syncEngine
                #expect(syncEngine.isRunning)
            }
        }

        @Test func aSignOutStopsTheEngineAndKeepsTheRows() async throws {
            let changes = LockIsolated<[CloudSyncAccountChange]>([])
            let delegate = AccountChangeDelegate { change in changes.withValue { $0.append(change) } }
            try await withDependencies {
                try $0.defaultDatabase.write { db in
                    try db.seed { Meter(id: UUID(-1), name: "Gas", kind: .gas) }
                }
                $0.defaultSyncEngine = try SyncEngine(for: $0.defaultDatabase, tables: Meter.self, startImmediately: true, delegate: delegate)
            } operation: {
                @Dependency(\.defaultSyncEngine) var syncEngine
                @Dependency(\.defaultDatabase) var database

                await delegate.syncEngine(syncEngine, accountChanged: .signOut(previousUser: CKRecord.ID(recordName: "me")))

                let meters = try await database.read { db in try Meter.count().fetchOne(db) }
                #expect(!syncEngine.isRunning)
                #expect(meters == 1)
                expectNoDifference(changes.value, [.signedOut])
            }
        }

        @Test func aSignInLeavesTheEngineRunning() async throws {
            let changes = LockIsolated<[CloudSyncAccountChange]>([])
            let delegate = AccountChangeDelegate { change in changes.withValue { $0.append(change) } }
            try await withDependencies {
                $0.defaultSyncEngine = try SyncEngine(for: $0.defaultDatabase, tables: Meter.self, startImmediately: true, delegate: delegate)
            } operation: {
                @Dependency(\.defaultSyncEngine) var syncEngine

                await delegate.syncEngine(syncEngine, accountChanged: .signIn(currentUser: CKRecord.ID(recordName: "me")))

                #expect(syncEngine.isRunning)
                expectNoDifference(changes.value, [.signedIn])
            }
        }
    }
}
