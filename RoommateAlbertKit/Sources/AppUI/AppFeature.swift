import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "App")

/// The root: one tab per area, each owned by its own feature.
@Reducer
public struct AppFeature {
    @ObservableState
    public struct State: Equatable {
        public var inbox = InboxFeature.State()
        @Presents public var intro: IntroFeature.State?
        public var meters = MetersFeature.State()
        public var selectedTab = Tab.meters
        public var settings = SettingsFeature.State()
        /// Whether the next launch opens the introduction, as 1.4.4's `showIntro`. A key of its
        /// own: 1.4.4 left its key `false`, and people coming from it are to see the new app once too.
        @Shared(.appStorage("showIntroV2")) public var showIntro = true
        public var statistics = StatisticsFeature.State()

        public init() {
            if showIntro {
                intro = IntroFeature.State()
            }
        }
    }

    /// Raw values are the names the inspector's `app.selectTab` action takes.
    public enum Tab: String, CaseIterable, Codable, Sendable {
        case meters
        case inbox
        case statistics
        case settings
    }

    public enum Action {
        case inbox(InboxFeature.Action)
        case intro(PresentationAction<IntroFeature.Action>)
        case meters(MetersFeature.Action)
        case settings(SettingsFeature.Action)
        case statistics(StatisticsFeature.Action)
        case tabSelected(Tab)
        case task
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(MeterRecognizer.self) var recognizer
    @Dependency(\.uuid) var uuid
    @Dependency(CloudSyncClient.self) var cloudSync
    @Dependency(\.date) var date

    public init() {}

    public var body: some ReducerOf<Self> {
        Scope(state: \.inbox, action: \.inbox) {
            InboxFeature()
        }
        Scope(state: \.meters, action: \.meters) {
            MetersFeature()
        }
        Scope(state: \.settings, action: \.settings) {
            SettingsFeature()
        }
        Scope(state: \.statistics, action: \.statistics) {
            StatisticsFeature()
        }
        Reduce { state, action in
            switch action {
            case let .meters(.destination(.presented(.detail(.photosPicked(localIdentifiers))))):
                guard let meterID = state.meters.destination?.detail?.meterID else { return .none }
                state.selectedTab = .inbox
                return .send(.inbox(.photosPicked(localIdentifiers, fallbackMeterID: meterID)))

            case .intro(.presented(.delegate(.importAreaRequested))):
                state.$showIntro.withLock { $0 = false }
                state.intro = nil
                state.openImportArea()
                return .none

            case .meters(.reimportBanner(.delegate(.importAreaRequested))):
                state.openImportArea()
                return .none

            case .intro(.dismiss):
                // Any way the sheet closes, a swipe included, counts as seen, as in 1.4.4.
                state.$showIntro.withLock { $0 = false }
                return .none

            case .settings(.introButtonTapped):
                state.intro = IntroFeature.State()
                return .none

            case .settings(.destination(.presented(.confirmDeleteAllData(.delete)))):
                // A running search would write suggestions for devices the deletion removes.
                return .send(.inbox(.scanCancelButtonTapped))

            case .statistics(.addTariffButtonTapped):
                guard let meterID = state.statistics.tariffMeter?.id else { return .none }
                state.selectedTab = .meters
                state.meters.destination = .detail(MeterDetailFeature.State(meterID: meterID))
                return .send(.meters(.destination(.presented(.detail(.addTariffButtonTapped)))))

            case .inbox, .intro, .meters, .settings, .statistics:
                return .none

            case let .tabSelected(tab):
                state.selectedTab = tab
                return .none

            case .task:
                // Before the baselines below, so the photos it completes are no change.
                _ = ReadingPhotoBackfill.copyCandidateGeometries(in: database)
                // A swap that arrived through iCloud while the app was closed moves the suggestions it covers.
                var reconciled: Set<MeterDevice.ID> = []
                do {
                    reconciled = try database.write { db in try DeviceSwap.reconcile(db) }
                } catch {
                    logger.error("Moving suggestions to the device of their date failed", error: error)
                }
                let devices = FetchAll(MeterDevice.all)
                // Here, not in the review tab's task, which waits until that tab is first shown.
                // Fetched synchronously: the references and readings present at launch are the baseline.
                let references = FetchAll(MeterReference.select(\.id))
                let readings = FetchAll(Reading.select {
                    ReadingInHistory.Columns(id: $0.id, deviceID: $0.deviceID, registerID: $0.registerID, value: $0.value, readAt: $0.readAt)
                })
                // Its own effect: loading photos must not hold up the observation below.
                let backfill = Effect<Action>.run { [database, photoLibrary, recognizer, uuid] _ in
                    _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: photoLibrary, recognizer: recognizer, uuid: uuid)
                }
                // Every reading added, corrected or deleted changes what its device's suggestions are judged by.
                let readingChanges = Effect<Action>.run { send in
                    var known = Set(readings.wrappedValue)
                    for await rows in readings.publisher.values {
                        let changed = Set(rows).symmetricDifference(known)
                        known = Set(rows)
                        if !changed.isEmpty {
                            await send(.inbox(.readingsChanged(Set(changed.map(\.deviceID)))))
                        }
                    }
                }
                // A spot learned, moved or lost, say by a reading photo from iCloud, re-reads its device.
                let spots = Fetch(wrappedValue: [:], LearnedDisplaySpots())
                let displaySpotChanges = Effect<Action>.run { send in
                    var known = spots.wrappedValue
                    for await current in spots.publisher.values {
                        let changed = DisplayLocation.changedDevices(from: known, to: current)
                        known = current
                        if !changed.isEmpty {
                            await send(.inbox(.readingsChanged(changed)))
                        }
                    }
                }
                let lastSync = Effect<Action>.run { [cloudSync, date] _ in
                    @Shared(.lastCloudSyncAt) var lastCloudSyncAt
                    var wasSynchronizing = false
                    for await isSynchronizing in cloudSync.isSynchronizing() {
                        if wasSynchronizing, !isSynchronizing {
                            $lastCloudSyncAt.withLock { $0 = date.now }
                        }
                        wasSynchronizing = isSynchronizing
                    }
                }
                // A swap recorded on another phone arrives as device rows; the suggestions here follow.
                let deviceChanges = Effect<Action>.run { [reconciled] send in
                    if !reconciled.isEmpty {
                        await send(.inbox(.readingsChanged(reconciled)))
                    }
                    var known = Set(devices.wrappedValue)
                    for await rows in devices.publisher.values where Set(rows) != known {
                        known = Set(rows)
                        await send(.inbox(.devicesChanged))
                    }
                }
                return .merge(backfill, readingChanges, displaySpotChanges, deviceChanges, lastSync, .run { [database, recognizer] send in
                    // A recomputed print may now match photos the scan cached, like a new reference.
                    let refreshed = await ReferenceImage.refreshStalePrints(in: database, recognizer: recognizer)
                    // References that arrived through iCloud while the app was closed: no observation saw them.
                    var added = refreshed
                    do {
                        added.formUnion(try await database.read { db in
                            try MeterReference.where { !$0.id.in(MatchedReference.select(\.id)) }.select(\.id).fetchAll(db)
                        })
                    } catch {
                        logger.error("Finding reference photos not matched yet failed", error: error)
                    }
                    if !added.isEmpty {
                        await send(.inbox(.referencesAdded(added)))
                    }
                    var known = Set(references.wrappedValue)
                    for await referenceIDs in references.publisher.values {
                        let added = Set(referenceIDs).subtracting(known)
                        known = Set(referenceIDs)
                        if !added.isEmpty {
                            await send(.inbox(.referencesAdded(added)))
                        }
                    }
                })
            }
        }
        .ifLet(\.$intro, action: \.intro) {
            IntroFeature()
        }
        // On the state, not on `tabSelected`: the app also switches tabs itself.
        .onChange(of: \.selectedTab) { oldTab, newTab in
            Reduce { _, _ in
                logger.debug("Tab changed", metadata: ["from": "\(oldTab.rawValue)", "to": "\(newTab.rawValue)"])
                return .none
            }
        }
    }
}

extension AppFeature.State {
    /// Shows the import area in settings, as the introduction and the reimport banner ask.
    fileprivate mutating func openImportArea() {
        selectedTab = .settings
        settings.path = [.legacyImport]
    }
}

/// A reading's place in its device's history: what the value reading of a suggestion is judged by.
@Selection
struct ReadingInHistory: Hashable, Sendable {
    var id: Reading.ID
    var deviceID: MeterDevice.ID
    var registerID: Register.ID
    var value: Int
    var readAt: Date
}

public struct AppView: View {
    @Bindable var store: StoreOf<AppFeature>
    @Environment(\.scenePhase) private var scenePhase

    public init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    public var body: some View {
        TabView(selection: $store.selectedTab.sending(\.tabSelected)) {
            SwiftUI.Tab(value: AppFeature.Tab.meters) {
                MetersView(store: store.scope(state: \.meters, action: \.meters))
            } label: {
                Label { Text("Meters", bundle: .module) } icon: { Image(systemName: "gauge.with.dots.needle.33percent") }
            }
            SwiftUI.Tab(value: AppFeature.Tab.inbox) {
                InboxView(store: store.scope(state: \.inbox, action: \.inbox))
            } label: {
                Label { Text("Review", bundle: .module) } icon: { Image(systemName: "tray") }
            }
            .badge(store.inbox.inbox.count)
            SwiftUI.Tab(value: AppFeature.Tab.statistics) {
                StatisticsView(store: store.scope(state: \.statistics, action: \.statistics))
            } label: {
                Label { Text("Statistics", bundle: .module) } icon: { Image(systemName: "chart.bar") }
            }
            SwiftUI.Tab(value: AppFeature.Tab.settings) {
                SettingsView(store: store.scope(state: \.settings, action: \.settings))
            } label: {
                Label { Text("Settings", bundle: .module) } icon: { Image(systemName: "gear") }
            }
        }
        .sheet(item: $store.scope(state: \.intro, action: \.intro)) { store in
            IntroView(store: store)
        }
        .task { await store.send(.task).finish() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                store.send(.inbox(.appBecameActive))
            } else if phase == .background {
                store.send(.inbox(.appMovedToBackground))
            }
        }
    }
}

#Preview(traits: .previewCatalog) {
    AppView(store: Store(initialState: AppFeature.State()) { AppFeature() })
}

/// Every device's learned display spot, as the scan would read it now.
struct LearnedDisplaySpots: FetchKeyRequest {
    func fetch(_ db: Database) throws -> [MeterDevice.ID: DisplayLocation] {
        try DisplayLocation.learned(in: db, readings: Reading.all.fetchAll(db))
    }
}
