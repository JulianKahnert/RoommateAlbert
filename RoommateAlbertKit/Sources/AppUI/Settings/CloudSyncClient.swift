import Dependencies
import DependenciesMacros
import Foundation
import Models

/// The device's iCloud account and the sync engine, as the sync settings see them.
///
/// The app registers the live value on `CKContainer` and SQLiteData's `SyncEngine`; AppUI never
/// touches either, so the sync screen tests like every other feature.
@DependencyClient
public struct CloudSyncClient: Sendable {
    public var accountStatus: @Sendable () async throws -> CloudAccountStatus
    /// One element per change of the device's iCloud account, for as long as it is read.
    public var accountChanges: @Sendable () -> AsyncStream<Void> = { .finished }
    /// Starts the engine; it uploads what is here and downloads what iCloud has.
    public var start: @Sendable () async throws -> Void
    /// Stops the engine; edits made from now on wait for the next ``start``.
    public var stop: @Sendable () -> Void
    /// Whether the engine is sending or receiving: the current value first, then every change.
    public var isSynchronizing: @Sendable () -> AsyncStream<Bool> = { .finished }
    /// Fetches and sends every pending change now, instead of waiting for the engine's schedule.
    public var syncNow: @Sendable () async throws -> Void
    /// Every synced record this device holds, with what its sync metadata says about the upload.
    public var localRecords: @Sendable () async throws -> [LocalSyncRecord]
    /// Every synced record iCloud holds, read from the server without fields.
    public var cloudRecords: @Sendable () async throws -> [CloudSyncRecord]
    /// Deletes every record in iCloud, which every device that syncs then deletes too, and the
    /// synced rows here with their sync state; the engine stays running or stopped as it was.
    public var deleteCloudData: @Sendable () async throws -> Void
}

extension CloudSyncClient: TestDependencyKey {
    public static let testValue = CloudSyncClient()

    /// The app's value when the engine could not be built: no switch, no engine, the app runs
    /// on this device alone.
    public static let unavailable = CloudSyncClient(
        accountStatus: { .syncUnavailable },
        accountChanges: { .finished },
        start: { throw CloudSyncUnavailable() },
        stop: {},
        isSynchronizing: { .finished },
        syncNow: { throw CloudSyncUnavailable() },
        localRecords: { throw CloudSyncUnavailable() },
        cloudRecords: { throw CloudSyncUnavailable() },
        deleteCloudData: { throw CloudSyncUnavailable() }
    )

    /// An account that is available and an engine that is never busy.
    public static let previewValue = CloudSyncClient(
        accountStatus: { .available },
        accountChanges: { .finished },
        start: {},
        stop: {},
        isSynchronizing: { .finished },
        syncNow: {},
        // One category waits to upload and one to download, so the preview shows every glyph.
        localRecords: {
            [
                LocalSyncRecord(table: "meters", id: "1", isOnDevice: true, isPendingUpload: false, confirmedChangeTag: "a"),
                LocalSyncRecord(table: "readings", id: "1", isOnDevice: true, isPendingUpload: true, confirmedChangeTag: nil)
            ]
        },
        cloudRecords: {
            [
                CloudSyncRecord(table: "meters", id: "1", changeTag: "a"),
                CloudSyncRecord(table: "tariffs", id: "1", changeTag: "a")
            ]
        },
        deleteCloudData: {}
    )
}

/// `CKAccountStatus`, in the words the sync screen needs.
public enum CloudAccountStatus: String, Sendable {
    case available
    case noAccount
    case restricted
    case temporarilyUnavailable
    case couldNotDetermine
    /// The engine could not be built in this launch; see ``CloudSyncClient/unavailable``.
    case syncUnavailable
}

/// Thrown by ``CloudSyncClient/unavailable`` where the sync screen should never have called.
public struct CloudSyncUnavailable: Error, Sendable {
    public init() {}
}
