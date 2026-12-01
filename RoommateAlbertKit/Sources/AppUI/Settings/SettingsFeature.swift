import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "Settings")

/// The settings tab in the style of PDF Archiver: photo access, the import of the previous
/// version's data, backups, support, legal pages, version.
///
/// "Contact Support" attaches a Diagnostics report to a mail; without a mail account the report
/// goes to the share sheet instead.
///
/// "Introduction" opens the first launch's introduction again; ``AppFeature`` presents it.
///
/// "Delete All Data" asks first, then deletes the records in iCloud and every row on this device.
///
/// The "Data" section pushes the sync screen, ``CloudSyncFeature``, the import area,
/// ``LegacyImportFeature``, the app's one entry point into `LegacyImport` (ADR-006), which nothing
/// else here knows, and the Export screen, ``BackupFeature``, whose "Import Backup" sits on the
/// import area.
@Reducer
public struct SettingsFeature {
    @Reducer
    public enum Destination {
        case alert(AlertState<Never>)
        case confirmDeleteAllData(AlertState<DeleteAllData>)
        /// The open mail composer, with the report it attaches.
        @ReducerCaseIgnored
        case mail(SupportReport)
        /// The report in the open share sheet, when this device has no mail account.
        @ReducerCaseIgnored
        case share(SharedFile)
    }

    /// The destructive button of "Delete All Data?".
    public enum DeleteAllData: Equatable, Sendable {
        case delete
    }

    /// A screen settings push.
    public enum Route: Hashable, Sendable {
        case cloudSync
        case export
        case legacyImport
    }

    @ObservableState
    public struct State: Equatable {
        public var access = PhotoAccess.unknown
        public var backup = BackupFeature.State()
        public let build: String
        public var cloudSync = CloudSyncFeature.State()
        @Presents public var destination: Destination.State?
        public var isDeletingAllData = false
        public var isPreparingSupportReport = false
        /// Outside ``path``: an import keeps running when the user goes back from its screen.
        public var legacyImport = LegacyImportFeature.State()
        public var path: [Route] = []
        public let version: String

        public init(
            version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        ) {
            self.version = version
            self.build = build
        }
    }

    public enum Action: BindableAction {
        case accessLoaded(Result<PhotoLibraryAuthorization, any Error>)
        case allDataDeleted(inCloud: Bool)
        case backup(BackupFeature.Action)
        case binding(BindingAction<State>)
        case cloudSync(CloudSyncFeature.Action)
        case contactSupportButtonTapped
        case deleteAllDataButtonTapped
        case deletingAllDataFailed(any Error)
        case destination(PresentationAction<Destination.Action>)
        case introButtonTapped
        case legacyImport(LegacyImportFeature.Action)
        case mailComposerFinished(failure: (any Error)?)
        case shareSheetDismissed
        case supportMailReady(SupportReport)
        case supportReportFailed(any Error)
        case supportReportSaved(URL)
        case task
    }

    @Dependency(CloudSyncClient.self) var cloudSync
    @Dependency(\.defaultDatabase) var database
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(SupportClient.self) var support

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Scope(state: \.backup, action: \.backup) {
            BackupFeature()
        }
        Scope(state: \.cloudSync, action: \.cloudSync) {
            CloudSyncFeature()
        }
        Scope(state: \.legacyImport, action: \.legacyImport) {
            LegacyImportFeature()
        }
        Reduce { state, action in
            switch action {
            case let .accessLoaded(.success(authorization)):
                state.access = .status(authorization)
                return .none

            case .accessLoaded(.failure):
                state.access = .unavailable
                return .none

            case let .allDataDeleted(inCloud):
                state.isDeletingAllData = false
                state.destination = .alert(.allDataDeleted(inCloud: inCloud))
                logger.info("All data deleted", metadata: ["inCloud": "\(inCloud)"])
                return .none

            case .backup:
                return .none

            case .binding(\.path):
                logger.info("Settings navigated", metadata: ["path": "\(state.path)"])
                return .none

            case .binding:
                return .none

            case .cloudSync:
                return .none

            case .contactSupportButtonTapped:
                guard !state.isPreparingSupportReport else { return .none }
                state.isPreparingSupportReport = true
                return .run { [support] send in
                    let report = try await support.report()
                    guard await support.canSendMail() else {
                        // A fixed name in the temporary folder: the next report replaces this one.
                        let file = URL.temporaryDirectory.appending(path: report.fileName)
                        try report.data.write(to: file)
                        await send(.supportReportSaved(file))
                        return
                    }
                    await send(.supportMailReady(report))
                } catch: { error, send in
                    await send(.supportReportFailed(error))
                }

            case .deleteAllDataButtonTapped:
                guard !state.isDeletingAllData else { return .none }
                state.destination = .confirmDeleteAllData(.deleteAllData)
                return .none

            case let .deletingAllDataFailed(error):
                state.isDeletingAllData = false
                state.destination = .alert(.deletingAllDataFailed(error))
                logger.error("Deleting all data failed", error: error)
                return .none

            case .destination(.presented(.confirmDeleteAllData(.delete))):
                guard !state.isDeletingAllData else { return .none }
                state.isDeletingAllData = true
                logger.info("Deleting all data")
                return .run { [cloudSync, database] send in
                    let inCloud = try await Self.deleteAllData(cloudSync: cloudSync, database: database)
                    await send(.allDataDeleted(inCloud: inCloud))
                } catch: { error, send in
                    await send(.deletingAllDataFailed(error))
                }

            case .destination:
                return .none

            case .introButtonTapped:
                return .none

            case .legacyImport:
                return .none

            case let .mailComposerFinished(failure):
                state.destination = failure.map { .alert(.supportMailFailed($0)) }
                return .none

            case .shareSheetDismissed:
                state.destination = nil
                return .none

            case let .supportMailReady(report):
                state.isPreparingSupportReport = false
                state.destination = .mail(report)
                return .none

            case let .supportReportFailed(error):
                state.isPreparingSupportReport = false
                state.destination = .alert(.supportReportFailed(error))
                return .none

            case let .supportReportSaved(file):
                state.isPreparingSupportReport = false
                state.destination = .share(SharedFile(url: file))
                return .none

            case .task:
                return .run { [photoLibrary] send in
                    await send(.accessLoaded(Result { try await photoLibrary.authorizationStatus() }))
                }
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }

    /// iCloud goes first, so an iCloud out of reach leaves everything here; `true` when it was deleted.
    private static func deleteAllData(cloudSync: CloudSyncClient, database: any DatabaseWriter) async throws -> Bool {
        let status = try await cloudSync.accountStatus()
        switch status {
        case .available:
            try await cloudSync.deleteCloudData()

        case .noAccount, .restricted, .syncUnavailable:
            // No iCloud data this launch could ever reach.
            break

        case .temporarilyUnavailable, .couldNotDetermine:
            throw ICloudUnreachable()
        }
        try await database.write { try $0.deleteAllData() }
        return status == .available
    }
}

/// The account's iCloud may hold data but cannot be reached now, so "Delete All Data" deletes nothing.
struct ICloudUnreachable: Error {}

extension SettingsFeature.Destination.State: Equatable {}

extension AlertState where Action == SettingsFeature.DeleteAllData {
    static let deleteAllData = AlertState {
        TextState("Delete All Data?", bundle: .module)
    } actions: {
        ButtonState(role: .destructive, action: .delete) {
            TextState("Delete All Data", bundle: .module)
        }
        ButtonState(role: .cancel) {
            TextState("Cancel", bundle: .module)
        }
    } message: {
        TextState("Every meter, reading, tariff and photo is deleted on this device and in iCloud, and with that on every device that syncs with it. This cannot be undone.", bundle: .module)
    }
}

extension AlertState where Action == Never {
    static func allDataDeleted(inCloud: Bool) -> Self {
        AlertState {
            TextState("All Data Deleted", bundle: .module)
        } message: {
            if inCloud {
                TextState("Meters, readings, tariffs and photos are gone from this device and from iCloud.", bundle: .module)
            } else {
                TextState("Meters, readings, tariffs and photos are gone from this device. Without access to iCloud, nothing there was deleted.", bundle: .module)
            }
        }
    }

    static func deletingAllDataFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Deleting failed", bundle: .module)
        } message: {
            if error is ICloudUnreachable {
                TextState("iCloud cannot be reached right now, so nothing was deleted. Try again later.", bundle: .module)
            } else {
                TextState(error.localizedDescription)
            }
        }
    }

    static func supportReportFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Creating the report failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }

    static func supportMailFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Sending the mail failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }
}

enum SettingsLink {
    static let supportAddress = "support@kahnert.me"
    static let support = URL(string: "mailto:\(supportAddress)?subject=Roommate%20Albert")
    static let privacyPolicy = URL(string: "https://juliankahnert.de/roommate/en/privacy")
    static let legalNotice = URL(string: "https://juliankahnert.de/imprint")
}

struct SettingsView: View {
    @Bindable var store: StoreOf<SettingsFeature>

    var body: some View {
        NavigationStack(path: $store.path) {
            Form {
                Section {
                    PhotoAccessRow(access: store.access)
                    NavigationLink(value: SettingsFeature.Route.cloudSync) {
                        HStack {
                            Label { Text("iCloud Sync", bundle: .module) } icon: { Image(systemName: "icloud") }
                            Spacer()
                            Group {
                                if store.cloudSync.showsSyncOn {
                                    Text("On", bundle: .module)
                                } else {
                                    Text("Off", bundle: .module)
                                }
                            }
                            .foregroundStyle(Color.secondary)
                        }
                    }
                    // Its own key: "Import" is the alert button's verb, „Importieren“ in German.
                    NavigationLink(value: SettingsFeature.Route.legacyImport) {
                        Label { Text("Import Area", bundle: .module) } icon: { Image(systemName: "tray.and.arrow.down") }
                    }
                    NavigationLink(value: SettingsFeature.Route.export) {
                        Label { Text("Export", bundle: .module) } icon: { Image(systemName: "tray.and.arrow.up") }
                    }
                } header: {
                    Text("Data", bundle: .module)
                }
                Section {
                    // Styled like the other rows; the alert's button carries the destructive role.
                    Button {
                        store.send(.deleteAllDataButtonTapped)
                    } label: {
                        HStack {
                            Label {
                                Text("Delete All Data", bundle: .module)
                                    .foregroundStyle(Color.primary)
                            } icon: {
                                Image(systemName: "trash")
                            }
                            Spacer()
                            ProgressView()
                                .opacity(store.isDeletingAllData ? 1 : 0)
                        }
                    }
                    .disabled(store.isDeletingAllData)
                } footer: {
                    Text("Deletes all meters, readings, tariffs and photos on this device and in iCloud, and with that on every device that syncs with it. Create a backup first to keep a copy.", bundle: .module)
                }
                Section {
                    Button {
                        store.send(.introButtonTapped)
                    } label: {
                        Label {
                            Text("Introduction", bundle: .module)
                                .foregroundStyle(Color.primary)
                        } icon: {
                            Image(systemName: "book")
                        }
                    }
                    #if canImport(MessageUI)
                        ContactSupportRow(store: store)
                    #else
                        if let url = SettingsLink.support {
                            ExternalLinkRow(url: url, systemImage: "envelope") { Text("Contact Support", bundle: .module) }
                        }
                    #endif
                    if let url = SettingsLink.privacyPolicy {
                        ExternalLinkRow(url: url, systemImage: "hand.raised") { Text("Privacy Policy", bundle: .module) }
                    }
                    if let url = SettingsLink.legalNotice {
                        ExternalLinkRow(url: url, systemImage: "building.columns") { Text("Legal Notice", bundle: .module) }
                    }
                } header: {
                    Text("About", bundle: .module)
                } footer: {
                    Text("Version \(store.version) (\(store.build))", bundle: .module)
                }
            }
            .navigationTitle(Text("Settings", bundle: .module))
            .navigationDestination(for: SettingsFeature.Route.self) { route in
                switch route {
                case .cloudSync:
                    CloudSyncView(store: store.scope(state: \.cloudSync, action: \.cloudSync))

                case .export:
                    ExportView(store: store.scope(state: \.backup, action: \.backup))

                case .legacyImport:
                    LegacyImportView(
                        store: store.scope(state: \.legacyImport, action: \.legacyImport),
                        backup: store.scope(state: \.backup, action: \.backup)
                    )
                }
            }
            .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
            .alert($store.scope(state: \.destination?.confirmDeleteAllData, action: \.destination.confirmDeleteAllData))
            .task { await store.send(.task).finish() }
        }
        // On the stack, not on a row: a row the form recycles would tear its presentations down.
        .legacyImportPresentations(store.scope(state: \.legacyImport, action: \.legacyImport))
        .backupPresentations(store.scope(state: \.backup, action: \.backup))
        #if canImport(MessageUI)
            .sheet(item: $store.destination.mail) { report in
                SupportMailComposer(
                    recipient: SettingsLink.supportAddress,
                    subject: "Roommate Albert",
                    attachments: [report]
                ) { failure in
                    store.send(.mailComposerFinished(failure: failure))
                }
                .ignoresSafeArea()
            }
            .sheet(item: $store.destination.share) { shared in
                ShareSheet(files: [shared.url]) {
                    store.send(.shareSheetDismissed)
                }
                .presentationDetents([.medium, .large])
            }
        #endif
    }
}

#if canImport(MessageUI)
    /// "Contact Support": builds the report, which ``SettingsView`` then opens in the mail
    /// composer or, without a mail account, in the share sheet.
    private struct ContactSupportRow: View {
        let store: StoreOf<SettingsFeature>

        var body: some View {
            Button {
                store.send(.contactSupportButtonTapped)
            } label: {
                HStack {
                    Label {
                        Text("Contact Support", bundle: .module)
                            .foregroundStyle(Color.primary)
                    } icon: {
                        Image(systemName: "envelope")
                    }
                    Spacer()
                    ProgressView()
                        .opacity(store.isPreparingSupportReport ? 1 : 0)
                }
            }
            .disabled(store.isPreparingSupportReport)
        }
    }
#endif

/// A row that leaves the app: primary text like the other rows, an arrow that says where it goes.
private struct ExternalLinkRow<Title: View>: View {
    let url: URL
    let systemImage: String
    @ViewBuilder let title: Title

    var body: some View {
        Link(destination: url) {
            HStack {
                Label {
                    // `.primary` would resolve against the link's tint; the row reads like the others.
                    title
                        .foregroundStyle(Color.primary)
                } icon: {
                    Image(systemName: systemImage)
                }
                Spacer()
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview(traits: .previewCatalog) {
    SettingsView(store: Store(initialState: SettingsFeature.State(version: "2.0.0", build: "1")) { SettingsFeature() })
}
