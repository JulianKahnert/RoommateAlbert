import ComposableArchitecture
import Logging
import Models
import SwiftUI

private let logger = Logger(label: "CloudSync")

extension SharedKey where Self == AppStorageKey<Bool>.Default {
    /// Settings → iCloud Sync, on until the user turns it off. The app starts the engine with it at
    /// launch and clears it when the iCloud account signs out or changes.
    public static var isCloudSyncEnabled: Self {
        Self[.appStorage("isCloudSyncEnabled"), default: true]
    }
}

extension SharedKey where Self == AppStorageKey<Date?> {
    /// When the engine last finished an exchange with iCloud; `AppFeature` records it in every launch.
    public static var lastCloudSyncAt: Self {
        appStorage("lastCloudSyncAt")
    }
}

/// The sync screen under Settings: one switch, the account's state, and "Sync Now".
///
/// Sync is on by default and waits for an iCloud account. Off, or without an account, the app works
/// on this device alone. On, the engine starts at every launch and uploads once an account signs
/// in; a sign-out turns it off from the app's side (`CloudSyncAccountChange`), and the rows stay.
/// Turning it on merges what is here with what iCloud has, by primary key.
@Reducer
public struct CloudSyncFeature {
    @ObservableState
    public struct State: Equatable {
        /// `nil` until the status has been read.
        public var accountStatus: CloudAccountStatus?
        @Presents public var alert: AlertState<Never>?
        @Shared(.isCloudSyncEnabled) public var isEnabled
        @SharedReader(.lastCloudSyncAt) public var lastSyncedAt
        /// The switch was turned on and the engine is starting.
        public var isStarting = false
        /// The engine is sending or receiving right now.
        public var isSynchronizing = false
        /// "Sync Now" is waiting for the engine.
        public var isSyncingNow = false

        /// Every synced record on this device; `nil` until loaded, which hides the data section.
        public var localRecords: [LocalSyncRecord]?
        public var cloudCheck = CloudCheck.notChecked

        public init() {}

        /// The result of a check against the server.
        public struct Checked: Equatable {
            public var records: [CloudSyncRecord]
            public var at: Date
        }

        /// A failed or running check keeps the last successful one, so the numbers do not vanish.
        public enum CloudCheck: Equatable {
            case notChecked
            case checking(previous: Checked?)
            case checked(Checked)
            case failed(previous: Checked?)

            var isChecked: Bool {
                switch self {
                case .checked: return true
                case let .checking(previous): return previous != nil
                case .notChecked, .failed: return false
                }
            }

            public var lastChecked: Checked? {
                switch self {
                case .notChecked: return nil
                case let .checked(checked): return checked
                case let .checking(previous), let .failed(previous): return previous
                }
            }
        }

        /// One row per synced table; empty until the local records are loaded. Without sync the iCloud
        /// column stays unknown, since the last check no longer says what iCloud holds.
        public var rows: [SyncStatusRow] {
            guard let localRecords else { return [] }
            return SyncStatusRow.rows(local: localRecords, cloud: isEnabled ? cloudCheck.lastChecked?.records : nil)
        }

        /// What the status line says, decided from the account, the engine and the counts.
        public enum Status: Equatable {
            case checkingAccount
            case noAccount
            case restricted
            case temporarilyUnavailable
            case couldNotDetermine
            case syncUnavailable
            case off
            case syncing
            case uploading
            case downloading
            case notInCloud(Int)
            case notOnDevice(Int)
            case everythingInCloud
            case syncOn
        }

        public var status: Status {
            switch accountStatus {
            case nil: return .checkingAccount
            case .noAccount: return .noAccount
            case .restricted: return .restricted
            case .temporarilyUnavailable: return .temporarilyUnavailable
            case .couldNotDetermine: return .couldNotDetermine
            case .syncUnavailable: return .syncUnavailable
            case .available where !isEnabled: return .off
            case .available: break
            }
            let rows = rows
            let upload = rows.reduce(0) { $0 + $1.toUpload }
            let download = rows.reduce(0) { $0 + ($1.toDownload ?? 0) }
            if isStarting { return .syncing }
            if isSynchronizing {
                if upload > 0 { return .uploading }
                if download > 0 { return .downloading }
                return .syncing
            }
            if upload > 0 { return .notInCloud(upload) }
            if download > 0 { return .notOnDevice(download) }
            // A re-check keeps the last result on screen, and without local records nothing is known.
            if localRecords != nil, cloudCheck.isChecked { return .everythingInCloud }
            return .syncOn
        }

        /// The setting, except in a launch without an engine, where nothing can sync.
        public var showsSyncOn: Bool {
            isEnabled && accountStatus != .syncUnavailable
        }

        /// Turning on needs an account; turning off waits for a start in flight, because stopping
        /// midway hands the pending changes to no engine, and is possible otherwise.
        public var canToggle: Bool {
            accountStatus != .syncUnavailable && (isEnabled || accountStatus == .available) && !isStarting
        }

        /// "Sync Now" needs the switch on, an account, and no run of its own in flight.
        public var canSyncNow: Bool {
            isEnabled && !isSyncingNow && accountStatus == .available
        }
    }

    public enum Action {
        case accountStatusLoaded(Result<CloudAccountStatus, any Error>)
        case alert(PresentationAction<Never>)
        case cloudRecordsLoaded(Result<[CloudSyncRecord], any Error>)
        case localRecordsLoaded(Result<[LocalSyncRecord], any Error>)
        case refreshStatus
        case started
        case startFailed(any Error)
        case synchronizingChanged(Bool)
        case syncNowButtonTapped
        case syncNowFailed(any Error)
        case syncNowFinished
        case syncToggled(Bool)
        case task
    }

    @Dependency(CloudSyncClient.self) var cloudSync
    @Dependency(\.date) var date

    private enum CancelID {
        case local
        case cloud
    }

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .accountStatusLoaded(.success(status)):
                state.accountStatus = status
                logger.info("iCloud account status read", metadata: ["status": "\(status)"])
                return .send(.refreshStatus)

            case let .accountStatusLoaded(.failure(error)):
                state.accountStatus = .couldNotDetermine
                logger.warning("Reading the iCloud account status failed", error: error)
                return .none

            case .alert:
                return .none

            case let .cloudRecordsLoaded(.success(records)):
                state.cloudCheck = .checked(State.Checked(records: records, at: date.now))
                return .none

            case let .cloudRecordsLoaded(.failure(error)):
                state.cloudCheck = .failed(previous: state.cloudCheck.lastChecked)
                logger.warning("Checking iCloud failed", error: error)
                return .none

            case let .localRecordsLoaded(.success(records)):
                state.localRecords = records
                return .none

            case let .localRecordsLoaded(.failure(error)):
                state.localRecords = nil
                logger.error("Reading the local sync records failed", error: error)
                return .none

            case .refreshStatus:
                let local = Effect<Action>.run { [cloudSync] send in
                    await send(.localRecordsLoaded(Result { try await cloudSync.localRecords() }))
                }
                .cancellable(id: CancelID.local, cancelInFlight: true)
                guard state.isEnabled, state.accountStatus == .available else {
                    state.cloudCheck = .notChecked
                    return .merge(local, .cancel(id: CancelID.cloud))
                }
                state.cloudCheck = .checking(previous: state.cloudCheck.lastChecked)
                return .merge(
                    local,
                    .run { [cloudSync] send in
                        await send(.cloudRecordsLoaded(Result { try await cloudSync.cloudRecords() }))
                    }
                    .cancellable(id: CancelID.cloud, cancelInFlight: true)
                )

            case .started:
                state.isStarting = false
                // Turned off again while the engine started: the engine must not run on.
                guard state.isEnabled else {
                    return .run { [cloudSync] _ in cloudSync.stop() }
                }
                logger.info("Sync started")
                return .send(.refreshStatus)

            case let .startFailed(error):
                state.isStarting = false
                state.$isEnabled.withLock { $0 = false }
                state.alert = .syncStartFailed(error)
                logger.error("Starting sync failed", error: error)
                return .none

            case let .synchronizingChanged(isSynchronizing):
                let exchangeEnded = state.isSynchronizing && !isSynchronizing
                state.isSynchronizing = isSynchronizing
                return exchangeEnded ? .send(.refreshStatus) : .none

            case .syncNowButtonTapped:
                guard state.canSyncNow else { return .none }
                state.isSyncingNow = true
                logger.info("Sync now requested")
                return .run { [cloudSync] send in
                    try await cloudSync.syncNow()
                    await send(.syncNowFinished)
                } catch: { error, send in
                    await send(.syncNowFailed(error))
                }

            case let .syncNowFailed(error):
                state.isSyncingNow = false
                state.alert = .syncFailed(error)
                logger.error("Sync now failed", error: error)
                return .none

            case .syncNowFinished:
                state.isSyncingNow = false
                return .send(.refreshStatus)

            case .syncToggled(true):
                guard !state.isEnabled, state.accountStatus == .available else { return .none }
                state.$isEnabled.withLock { $0 = true }
                state.isStarting = true
                logger.info("Sync turned on")
                return .run { [cloudSync] send in
                    try await cloudSync.start()
                    await send(.started)
                } catch: { error, send in
                    await send(.startFailed(error))
                }

            case .syncToggled(false):
                guard state.isEnabled else { return .none }
                state.$isEnabled.withLock { $0 = false }
                state.isStarting = false
                logger.info("Sync turned off")
                return .merge(
                    .run { [cloudSync] _ in cloudSync.stop() },
                    .send(.refreshStatus)
                )

            case .task:
                return .merge(
                    .run { [cloudSync] send in
                        await send(.accountStatusLoaded(Result { try await cloudSync.accountStatus() }))
                    },
                    .run { [cloudSync] send in
                        for await _ in cloudSync.accountChanges() {
                            await send(.accountStatusLoaded(Result { try await cloudSync.accountStatus() }))
                        }
                    },
                    .run { [cloudSync] send in
                        for await isSynchronizing in cloudSync.isSynchronizing() {
                            await send(.synchronizingChanged(isSynchronizing))
                        }
                    }
                )
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }
}

extension AlertState where Action == Never {
    static func syncStartFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Turning on sync failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }

    static func syncFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Sync failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }
}

struct CloudSyncView: View {
    @Bindable var store: StoreOf<CloudSyncFeature>

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { store.showsSyncOn }, set: { store.send(.syncToggled($0)) })) {
                    Label { Text("Sync with iCloud", bundle: .module) } icon: { Image(systemName: "icloud") }
                }
                .disabled(!store.canToggle)
            } footer: {
                Text("Meters, readings, tariffs and photos are stored in your iCloud and appear on every device signed in with the same Apple Account. Suggestions stay on each device, but a photo one device has searched is not searched again on another. When you sign out of iCloud or switch accounts, sync turns off and your data stays here.", bundle: .module)
            }
            Section {
                HStack {
                    statusText
                    Spacer()
                    ProgressView()
                        .opacity(store.isSynchronizing || store.isStarting ? 1 : 0)
                }
                // Dimmed by hand: the explicit primary color, which keeps the row from reading as a
                // link, also keeps `.disabled` from greying it.
                Button {
                    store.send(.syncNowButtonTapped)
                } label: {
                    Label {
                        Text("Sync Now", bundle: .module)
                            .foregroundStyle(store.canSyncNow ? Color.primary : Color.secondary)
                    } icon: {
                        Image(systemName: "arrow.triangle.2.circlepath.icloud")
                            .foregroundStyle(store.canSyncNow ? Color.accentColor : Color.secondary)
                    }
                }
                .disabled(!store.canSyncNow)
            } header: {
                Text("Status", bundle: .module)
            } footer: {
                if case .uploading = store.status {
                    Text("Keep the app open until everything is in iCloud.", bundle: .module)
                } else {
                    lastSyncText
                }
            }
            if store.localRecords != nil, store.accountStatus != .syncUnavailable {
                dataSection
            }
        }
        .navigationTitle(Text("iCloud Sync", bundle: .module))
        .alert($store.scope(state: \.$alert, action: \.alert))
        .task { await store.send(.task).finish() }
    }

    // Ended, not succeeded: the engine reports no outcome, so an exchange that failed counts too.
    private var lastSyncText: Text {
        guard let lastSyncedAt = store.lastSyncedAt else {
            return Text("Not synced yet.", bundle: .module)
        }
        return Text("Last synced: \(lastSyncedAt.formatted(date: .abbreviated, time: .shortened))", bundle: .module)
    }

    private var statusText: Text {
        switch store.status {
        case .checkingAccount:
            return Text("Checking the iCloud account…", bundle: .module)

        case .noAccount:
            return Text("Not signed in to iCloud. Sign in in the Settings app to sync.", bundle: .module)

        case .restricted:
            return Text("iCloud is restricted on this device.", bundle: .module)

        case .temporarilyUnavailable:
            return Text("iCloud is temporarily unavailable.", bundle: .module)

        case .couldNotDetermine:
            return Text("The iCloud account could not be checked.", bundle: .module)

        case .syncUnavailable:
            return Text("Sync is not available in this build.", bundle: .module)

        case .off:
            return Text("Sync is off. Your data stays on this device.", bundle: .module)

        case .syncing:
            return Text("Syncing…", bundle: .module)

        case .uploading:
            return Text("Uploading…", bundle: .module)

        case .downloading:
            return Text("Downloading from iCloud…", bundle: .module)

        case let .notInCloud(count):
            return Text("\(count) changes not in iCloud yet", bundle: .module)

        case let .notOnDevice(count):
            return Text("\(count) changes from iCloud not here yet", bundle: .module)

        case .everythingInCloud:
            return Text("Everything is in iCloud.", bundle: .module)

        case .syncOn:
            return Text("Sync is on.", bundle: .module)
        }
    }

    private var deviceName: String {
        #if canImport(UIKit)
        return UIDevice.current.localizedModel
        #else
        return String(localized: "Mac", bundle: .module)
        #endif
    }

    private var dataSection: some View {
        Section {
            ForEach(store.rows, id: \.category) { row in
                HStack {
                    categoryName(row.category)
                    Spacer()
                    Text(row.onDevice, format: .number)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: Column.count, alignment: .trailing)
                    cloudCount(row.inCloud)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: Column.count, alignment: .trailing)
                    state(of: row)
                        .frame(width: Column.state, alignment: .leading)
                }
                .monospacedDigit()
            }
        } header: {
            HStack {
                Text("Data", bundle: .module)
                Spacer()
                Text(deviceName)
                    .frame(width: Column.count, alignment: .trailing)
                Text("iCloud", bundle: .module)
                    .frame(width: Column.count, alignment: .trailing)
                Color.clear.frame(width: Column.state, height: 0)
            }
        } footer: {
            dataFooter
        }
    }

    private enum Column {
        // Wide enough for "100,000" and for "↑9,999 ↓9,999" at their sizes.
        static let count: CGFloat = 60
        static let state: CGFloat = 88
    }

    private func categoryName(_ category: SyncCategory) -> Text {
        switch category {
        case .meters: return Text("Meters", bundle: .module)
        case .meterDevices: return Text("Devices", bundle: .module)
        case .registers: return Text("Registers", bundle: .module)
        case .readings: return Text("Meter Readings", bundle: .module)
        case .readingPhotos: return Text("Photos", bundle: .module)
        case .meterReferences: return Text("Reference Photos", bundle: .module)
        case .tariffs: return Text("Tariffs", bundle: .module)
        case .tariffPrices: return Text("Tariff Prices", bundle: .module)
        case .searchedPhotos: return Text("Searched Photos", bundle: .module)
        }
    }

    // The progress view and the dash share the number's space, so the row does not reflow.
    @ViewBuilder
    private func cloudCount(_ count: Int?) -> some View {
        if let count {
            Text(count, format: .number)
        } else if case .checking(previous: nil) = store.cloudCheck {
            ProgressView()
        } else {
            Text(verbatim: "–")
        }
    }

    // The marks stay in the layout and fade, so the row keeps its size as counts change; the check
    // never shows beside an arrow, so it shares their space.
    private func state(of row: SyncStatusRow) -> some View {
        let toDownload = row.toDownload ?? 0
        // No check while the iCloud column still spins: the row is not known to be in sync yet.
        var isChecking = false
        if case .checking(previous: nil) = store.cloudCheck { isChecking = true }
        let isInSync = row.toUpload == 0 && toDownload == 0 && !isChecking
        return ZStack(alignment: .leading) {
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.green)
                .opacity(isInSync ? 1 : 0)
                .accessibilityLabel(Text("In sync", bundle: .module))
                .accessibilityHidden(!isInSync)
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    Image(systemName: "arrow.up.circle")
                    Text(row.toUpload, format: .number)
                }
                .opacity(row.toUpload > 0 ? 1 : 0)
                .accessibilityLabel(Text("\(row.toUpload) not in iCloud yet", bundle: .module))
                .accessibilityHidden(row.toUpload == 0)
                HStack(spacing: 2) {
                    Image(systemName: "arrow.down.circle")
                    Text(toDownload, format: .number)
                }
                .opacity(toDownload > 0 ? 1 : 0)
                .accessibilityLabel(Text("\(toDownload) not on this device yet", bundle: .module))
                .accessibilityHidden(toDownload == 0)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder
    private var dataFooter: some View {
        if !store.isEnabled {
            Text("iCloud is not checked while sync is off.", bundle: .module)
        } else {
            switch store.cloudCheck {
            case .notChecked:
                EmptyView()

            case .checking(previous: nil):
                Text("Checking with iCloud…", bundle: .module)

            case let .checking(previous: previous?), let .checked(previous):
                Text("Checked with iCloud at \(previous.at.formatted(date: .omitted, time: .shortened)).", bundle: .module)

            case let .failed(previous):
                if let previous {
                    VStack(alignment: .leading) {
                        Text("iCloud could not be reached.", bundle: .module)
                        Text("Last checked: \(previous.at.formatted(date: .abbreviated, time: .shortened))", bundle: .module)
                    }
                } else {
                    Text("iCloud could not be reached.", bundle: .module)
                }
            }
        }
    }
}

#Preview(traits: .previewCatalog) {
    NavigationStack {
        CloudSyncView(store: Store(initialState: CloudSyncFeature.State()) { CloudSyncFeature() })
    }
}
