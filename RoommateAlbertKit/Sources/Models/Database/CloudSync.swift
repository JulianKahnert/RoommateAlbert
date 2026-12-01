import CloudKit
import Dependencies
import Logging
import SQLiteData

private let logger = Logger(label: "CloudSync")

/// A change of the device's iCloud account the sync engine noticed.
public enum CloudSyncAccountChange: Hashable, Sendable {
    case signedIn
    /// The engine has stopped; the rows stay on the device.
    case signedOut
    /// The engine has stopped; the rows stay on the device.
    case switchedAccounts
}

extension DependencyValues {
    /// The names of the tables ``bootstrapCloudSync(startImmediately:accountChanged:)`` syncs, in its order.
    static let syncedTables = [
        Meter.tableName,
        MeterDevice.tableName,
        Register.tableName,
        Reading.tableName,
        ReadingPhoto.tableName,
        MeterReference.tableName,
        Tariff.tableName,
        TariffPrice.tableName,
        SearchedPhoto.tableName
    ]

    /// Creates the sync engine over `defaultDatabase` and installs it as `defaultSyncEngine`.
    ///
    /// Synced are the tables the user's data lives in, and `searchedPhotos`, the markers that let
    /// another device skip a photo already searched. `photoCandidates` stay on the device, since
    /// random keys would let two devices propose one photo twice, and so does `scannedAssets`, keyed
    /// by the device-local identifier and holding a print of every photo (ADR-008). Call it once, after
    /// ``bootstrapDatabase(at:)``; the CLI never does. With `startImmediately` false the engine
    /// waits for `start()`, which the sync settings call when the user turns sync on.
    public mutating func bootstrapCloudSync(
        startImmediately: Bool,
        accountChanged: @escaping @Sendable (CloudSyncAccountChange) async -> Void
    ) throws {
        defaultSyncEngine = try SyncEngine(
            for: defaultDatabase,
            tables: Meter.self,
            MeterDevice.self,
            Register.self,
            Reading.self,
            ReadingPhoto.self,
            MeterReference.self,
            Tariff.self,
            TariffPrice.self,
            SearchedPhoto.self,
            startImmediately: startImmediately,
            delegate: AccountChangeDelegate(accountChanged)
        )
    }
}

/// Keeps the rows when the iCloud account signs out or changes, unlike SQLiteData's default, which
/// deletes every synced row: the readings are the user's whether or not they use iCloud.
final class AccountChangeDelegate: SyncEngineDelegate {
    private let accountChanged: @Sendable (CloudSyncAccountChange) async -> Void

    init(_ accountChanged: @escaping @Sendable (CloudSyncAccountChange) async -> Void) {
        self.accountChanged = accountChanged
    }

    func syncEngine(_ syncEngine: SyncEngine, accountChanged changeType: CKSyncEngine.Event.AccountChange.ChangeType) async {
        switch changeType {
        case .signIn:
            logger.info("iCloud account signed in")
            await accountChanged(.signedIn)

        case .signOut:
            logger.info("iCloud account signed out, sync stopped")
            syncEngine.stop()
            await accountChanged(.signedOut)

        case .switchAccounts:
            logger.info("iCloud account switched, sync stopped")
            syncEngine.stop()
            await accountChanged(.switchedAccounts)

        @unknown default:
            logger.warning("Unknown iCloud account change", metadata: ["change": "\(changeType)"])
        }
    }
}

extension SyncEngine {
    /// Deletes this app's records in iCloud, and with them the synced rows and the sync state on this
    /// device; the engine ends up running or stopped as it was.
    ///
    /// `deletingZones` removes the record zones on the server. Every other device fetches them as
    /// deleted zones, and SQLiteData deletes its synced rows there too.
    public func deleteCloudData(deletingZones: () async throws -> Void) async throws {
        let wasRunning = isRunning
        // Stopped first: a running engine answers a missing zone by saving it again with every record.
        stop()
        do {
            try await deletingZones()
        } catch {
            if wasRunning {
                await restart()
            }
            throw error
        }
        // Also erases the sync metadata. Kept, it would make a later fetch of the deleted zone delete
        // every row entered after this, and would upload deletions of records that are gone.
        try await deleteLocalData()
        // `deleteLocalData()` ends by starting the engine.
        if !wasRunning {
            stop()
        }
    }

    /// The caller reports the failure that stopped the deletion, so this one is only logged.
    private func restart() async {
        do {
            try await start()
        } catch {
            logger.error("Restarting the sync engine failed", error: error)
        }
    }
}

/// Deletes every record zone of the private database except its default one, which the app never
/// writes: SQLiteData keeps all of its records in a zone of its own.
public func deleteCloudSyncZones(in database: CKDatabase) async throws {
    let zoneIDs = try await database.allRecordZones().map(\.zoneID).filter { $0 != CKRecordZone.default().zoneID }
    guard !zoneIDs.isEmpty else { return }
    for result in try await database.modifyRecordZones(saving: [], deleting: zoneIDs).deleteResults.values {
        try result.get()
    }
}
