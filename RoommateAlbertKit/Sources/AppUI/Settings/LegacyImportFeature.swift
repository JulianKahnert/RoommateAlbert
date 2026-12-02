import ComposableArchitecture
import LegacyImport
import Logging
import Models
import SQLiteData
import SwiftUI
import UniformTypeIdentifiers

private let logger = Logger(label: "LegacyImport")

/// The import area in settings, the app's one call site of `LegacyImport` (ADR-006): the
/// previous version's database and automatic backups found on this device, and any file or
/// folder the user picks.
///
/// Nothing is imported without a tap: what the previous version left asks for confirmation, a
/// file or folder comes from the file importer. Every import first writes an Import Backup into
/// `Backups/` in the Documents folder, which the Files app shows, and starts right after it; the
/// backup is the way back. Running an import again, on this device or on one that received another
/// device's import through iCloud, skips the rows already present, but adds back what the user
/// deleted since; with ``State/onlyTariffs`` it adds only the tariffs. A full import that succeeds records ``LegacyImportRevision/current``, which
/// ``ReimportBannerFeature`` compares against. Deleting the import means deleting this file, its row
/// and scope in ``SettingsFeature``, the banner's scope in ``MetersFeature``, and `AppUI`'s
/// dependency on `LegacyImport`.
@Reducer
public struct LegacyImportFeature {
    @Reducer
    public enum Destination {
        case alert(AlertState<LegacyImportFeature.Action.Alert>)
        case report(LegacyImportReportFeature)
    }

    @ObservableState
    public struct State: Equatable {
        @Presents public var destination: Destination.State?
        /// Where the running import reads from; `nil` while none runs.
        public var importing: Origin?
        /// The revision of the last full import that succeeded on this device.
        @Shared(.legacyImportRevision) public var importRevision
        public var isFileImporterPresented = false
        /// Whether an import adds only the old tariffs, to the meters that exist, and leaves meters
        /// and readings as they are, so what the user deleted since stays deleted.
        public var onlyTariffs = false
        /// What the previous version left on this device; `nil` until the screen looked.
        public var previousVersion: PreviousVersionData?
        /// The previous version's automatic backups, newest first, each one shared as a copy.
        public var shareableBackups: [ShareableBackup] = []
        /// The import waiting for its Import Backup to be written.
        public var pendingImport: PendingImport?

        public init() {}
    }

    public struct PendingImport: Equatable, Sendable {
        public var url: URL
        public var onlyTariffs: Bool
    }

    public enum Origin: Equatable, Sendable {
        /// The previous version's Core Data store.
        case database
        /// The newest of the previous version's automatic JSON backups.
        case automaticBackup
        case file
    }

    public enum Action: BindableAction {
        case automaticBackupImportButtonTapped
        case backupCreated(Result<URL, any Error>)
        case binding(BindingAction<State>)
        case databaseImportButtonTapped
        case destination(PresentationAction<Destination.Action>)
        case fileImportButtonTapped
        case fileImporterCompleted(Result<URL, any Error>)
        /// The import's outcome, with whether it added only the tariffs and the Import Backup written before it.
        case importResponse(Result<ImportReport, any Error>, onlyTariffs: Bool, importBackup: URL)
        case previousVersionLoaded(PreviousVersionData, shareableBackups: [ShareableBackup])
        case task

        public enum Alert: Equatable, Sendable {
            case importCancelled(Origin)
            case importConfirmed(Origin)
        }
    }

    @Dependency(LegacyImporter.self) var legacyImporter
    @Dependency(BackupClient.self) var backupClient

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .automaticBackupImportButtonTapped:
                logger.info("Import of the automatic backup tapped")
                guard state.importing == nil, state.previousVersion?.automaticBackups.first != nil else { return .none }
                state.destination = .alert(.confirmAutomaticBackupImport(onlyTariffs: state.onlyTariffs))
                return .none

            case let .backupCreated(.success(url)):
                guard let pending = state.pendingImport else { return .none }
                state.pendingImport = nil
                return importFile(at: pending.url, onlyTariffs: pending.onlyTariffs, importBackup: url)

            case let .backupCreated(.failure(error)):
                logger.error("Writing the backup before an import failed", error: error)
                state.importing = nil
                state.pendingImport = nil
                state.destination = .alert(.backupBeforeImportFailed(error))
                return .none

            case .binding:
                return .none

            case .databaseImportButtonTapped:
                logger.info("Import of the database tapped")
                guard state.importing == nil, state.previousVersion?.store != nil else { return .none }
                state.destination = .alert(.confirmDatabaseImport(onlyTariffs: state.onlyTariffs))
                return .none

            case let .destination(.presented(.alert(.importCancelled(origin)))):
                logger.info("Import cancelled", metadata: ["origin": "\(origin)"])
                return .none

            case let .destination(.presented(.alert(.importConfirmed(origin)))):
                logger.info("Import confirmed", metadata: ["origin": "\(origin)", "onlyTariffs": "\(state.onlyTariffs)"])
                guard state.importing == nil, let url = state.previousVersion?.url(of: origin) else { return .none }
                state.importing = origin
                return backUp(before: PendingImport(url: url, onlyTariffs: state.onlyTariffs), &state)

            case .destination:
                return .none

            case .fileImportButtonTapped:
                logger.info("Choosing a file to import tapped")
                guard state.importing == nil else { return .none }
                state.isFileImporterPresented = true
                return .none

            case let .fileImporterCompleted(.success(url)):
                logger.info("Picked a file to import", metadata: ["path": "\(url.path(percentEncoded: false))", "onlyTariffs": "\(state.onlyTariffs)"])
                guard state.importing == nil else { return .none }
                state.importing = .file
                return backUp(before: PendingImport(url: url, onlyTariffs: state.onlyTariffs), &state)

            case let .fileImporterCompleted(.failure(error)):
                logger.error("Picking a file to import failed", error: error)
                state.destination = .alert(.importFailed(error))
                return .none

            case let .importResponse(.success(report), onlyTariffs, importBackup):
                // A tariffs-only run adds no readings, so it cannot bring back what an older revision left out.
                let recordsRevision = !onlyTariffs
                logger.info(
                    "Import succeeded",
                    metadata: [
                        "origin": "\(state.importing.map { "\($0)" } ?? "none")",
                        "readingsInserted": "\(report.readings.inserted)",
                        "readingsSkipped": "\(report.readings.skipped)",
                        "tariffsInserted": "\(report.tariffs.inserted)",
                        "recordedRevision": "\(recordsRevision ? "\(LegacyImportRevision.current)" : "none")"
                    ]
                )
                state.importing = nil
                if recordsRevision {
                    state.$importRevision.withLock { $0 = LegacyImportRevision.current }
                }
                state.destination = .report(LegacyImportReportFeature.State(report: report, importBackup: importBackup))
                return .none

            case let .importResponse(.failure(error), _, _):
                // The importer logged the error itself; this line ties it to the tap.
                logger.info("Import ended with an error", metadata: ["origin": "\(state.importing.map { "\($0)" } ?? "none")"])
                state.importing = nil
                state.destination = .alert(.importFailed(error))
                return .none

            case let .previousVersionLoaded(previousVersion, shareableBackups):
                state.previousVersion = previousVersion
                state.shareableBackups = shareableBackups
                return .none

            case .task:
                return .run { [legacyImporter] send in
                    let previousVersion = await legacyImporter.previousVersionData()
                    await send(.previousVersionLoaded(previousVersion, shareableBackups: previousVersion.automaticBackups.map(ShareableBackup.init(reading:))))
                }
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }

    private func backUp(before pending: PendingImport, _ state: inout State) -> Effect<Action> {
        state.pendingImport = pending
        return .run { [backupClient] send in
            await send(.backupCreated(Result { try await backupClient.createImportBackup() }))
        }
    }

    private func importFile(at url: URL, onlyTariffs: Bool, importBackup: URL) -> Effect<Action> {
        .run { [legacyImporter] send in
            let result: Result<ImportReport, any Error>
            if onlyTariffs {
                result = await Result { try await legacyImporter.importTariffs(url: url) }
            } else {
                result = await Result { try await legacyImporter.importFile(url: url) }
            }
            await send(.importResponse(result, onlyTariffs: onlyTariffs, importBackup: importBackup))
        }
    }
}

extension LegacyImportFeature {
    /// Whether the previous version left its database or an automatic backup on this device; the
    /// introduction offers the import only then. Here, because no other file of `AppUI` knows `LegacyImport`.
    static func previousVersionDataExists() async -> Bool {
        @Dependency(LegacyImporter.self) var legacyImporter
        let data = await legacyImporter.previousVersionData()
        return data.store != nil || !data.automaticBackups.isEmpty
    }

    /// Whether the previous version's data holds a reading, which the first-import banner needs
    /// before it speaks: a store and its backups can exist and be empty.
    static func previousVersionHasReadings() async -> Bool {
        @Dependency(LegacyImporter.self) var legacyImporter
        return await legacyImporter.previousVersionHasReadings()
    }
}

/// One of the previous version's automatic JSON backups, as the import area offers it for sharing.
public struct ShareableBackup: Equatable, Sendable {
    public var url: URL
    public var createdAt: Date
    /// In bytes; `nil` when the file's size cannot be read.
    public var size: Int?
}

extension ShareableBackup {
    fileprivate init(reading backup: PreviousVersionData.AutomaticBackup) {
        url = backup.url
        createdAt = backup.createdAt
        do {
            size = try backup.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        } catch {
            logger.debug("Reading an automatic backup's size failed", error: error, metadata: ["file": "\(backup.url.lastPathComponent)"])
            size = nil
        }
    }
}

extension ShareableBackup: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        // The receiver gets a copy: the file is the user's source for the import and stays as it is (ADR-006).
        FileRepresentation(exportedContentType: .json) { backup in
            SentTransferredFile(backup.url, allowAccessingOriginalFile: false)
        }
    }
}

/// The import logic a full import ran with; a device whose last one is older, or carries none,
/// is asked to import again.
enum LegacyImportRevision {
    /// 2 keeps the readings after a meter replacement, which 2.0.0 dropped (#12). Stored, because
    /// datapoints and readings with a `legacyID` never add up after a correct import either: it skips
    /// typos and values repeated within a second, and brings back readings the user deleted.
    static let current = 2
}

extension SharedKey where Self == AppStorageKey<Int?> {
    /// ``LegacyImportRevision`` of the last full import that succeeded; `nil` while every import on
    /// this device ran before revisions were stored, or none ran.
    static var legacyImportRevision: Self { appStorage("legacyImportRevision") }
    /// The revision the user hid the reimport banner at; a key of its own, so hiding is no import.
    static var reimportBannerDismissedRevision: Self { appStorage("reimportBannerDismissedRevision") }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
    /// Whether the user hid the first-import form of the banner; a key of its own, so a later
    /// reimport hint is not swallowed by it.
    static var firstImportBannerDismissed: Self { Self[.appStorage("firstImportBannerDismissed"), default: false] }
}

/// The banner on top of the meters list, in two forms (``Form``), while the previous version's data
/// is still on this device.
///
/// ``Form/importAgain`` speaks only to someone with at least one reading from an import whose last
/// full import ran with an older ``LegacyImportRevision``. ``Form/firstImport`` speaks to someone who
/// never imported and whose old data holds at least one reading; the introduction is the only other
/// place that offers the import. A full import that succeeds records the current revision and hides
/// both; hiding by hand holds for the current revision (``Form/importAgain``) or for good
/// (``Form/firstImport``). Deleting the import deletes this banner with it (ADR-006).
@Reducer
public struct ReimportBannerFeature {
    /// Which question the banner asks; each has its own text and its own way to be hidden.
    public enum Form: Equatable, Sendable {
        case firstImport
        case importAgain
    }

    @ObservableState
    public struct State: Equatable {
        @Shared(.reimportBannerDismissedRevision) public var dismissedRevision
        @Shared(.firstImportBannerDismissed) public var isFirstImportDismissed
        @Fetch(ImportedReadingsRequest()) public var hasImportedReadings = false
        @Shared(.legacyImportRevision) public var importRevision
        /// Whether the previous version's database or an automatic backup is on this device.
        public var previousVersionFound = false
        /// Whether the previous version's data holds at least one reading; answered once per launch.
        public var previousVersionHasReadings = false
        /// Whether this launch already looked for readings in the previous version's data, so the
        /// meters tab does not search the file system at every appearance.
        var hasCheckedForFirstImport = false

        public init() {}

        public var form: Form? {
            if asksToImportAgain, previousVersionFound, hasImportedReadings { return .importAgain }
            if asksForFirstImport, previousVersionHasReadings { return .firstImport }
            return nil
        }

        public var isVisible: Bool {
            form != nil
        }

        /// No full import ran with the current revision, and the user did not hide the banner for it.
        var asksToImportAgain: Bool {
            (importRevision ?? 0) < LegacyImportRevision.current && (dismissedRevision ?? 0) < LegacyImportRevision.current
        }

        /// Nothing was ever imported on this device, and the user did not hide the first form.
        var asksForFirstImport: Bool {
            importRevision == nil && !hasImportedReadings && !isFirstImportDismissed
        }
    }

    public enum Action {
        case delegate(Delegate)
        case hideButtonTapped
        case importButtonTapped
        case previousVersionChecked(found: Bool)
        case previousVersionReadingsChecked(found: Bool)
        case task

        @CasePathable
        public enum Delegate: Equatable, Sendable {
            /// The user wants to import; ``AppFeature`` opens the import area.
            case importAreaRequested
        }
    }

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .delegate:
                return .none

            case .hideButtonTapped:
                switch state.form {
                case .firstImport:
                    logger.info("First import banner hidden")
                    state.$isFirstImportDismissed.withLock { $0 = true }

                case .importAgain:
                    logger.info("Reimport banner hidden", metadata: ["revision": "\(LegacyImportRevision.current)"])
                    state.$dismissedRevision.withLock { $0 = LegacyImportRevision.current }

                case nil:
                    break
                }
                return .none

            case .importButtonTapped:
                logger.info("Import tapped in the banner", metadata: ["form": "\(state.form.map { "\($0)" } ?? "none")"])
                return .send(.delegate(.importAreaRequested))

            case let .previousVersionChecked(found):
                state.previousVersionFound = found
                return .none

            case let .previousVersionReadingsChecked(found):
                state.previousVersionHasReadings = found
                if found {
                    logger.info("First import banner shown")
                }
                return .none

            case .task:
                // Every appearance of the meters tab sends this; most devices have nothing to ask, and
                // one that never imported must not search the file system each time.
                if state.asksToImportAgain, state.hasImportedReadings {
                    return .run { send in
                        await send(.previousVersionChecked(found: LegacyImportFeature.previousVersionDataExists()))
                    }
                }
                guard state.asksForFirstImport, !state.hasCheckedForFirstImport else { return .none }
                state.hasCheckedForFirstImport = true
                return .run { send in
                    await send(.previousVersionReadingsChecked(found: LegacyImportFeature.previousVersionHasReadings()))
                }
            }
        }
    }
}

/// Whether a reading on this device came from an import.
struct ImportedReadingsRequest: FetchKeyRequest {
    func fetch(_ db: Database) throws -> Bool {
        // Stops at the first row, because the request runs again after every write to `readings`.
        try Reading.where { $0.source.eq(Reading.Source.import) }.select(\.id).limit(1).fetchOne(db) != nil
    }
}

/// The banner's section, laid out like the review's photo access row; empty while it has nothing to ask.
struct ReimportBannerSection: View {
    let store: StoreOf<ReimportBannerFeature>

    private var title: Text {
        switch store.form {
        case .firstImport:
            Text("Data From the Previous Version", bundle: .module)

        case .importAgain, nil:
            Text("Readings May Be Missing", bundle: .module)
        }
    }

    private var message: Text {
        switch store.form {
        case .firstImport:
            Text("Your meters and readings from the previous version are still on this device. Import them to see them here.", bundle: .module)

        case .importAgain, nil:
            Text(
                "An import with an earlier version may have left out the readings after a meter replacement. Importing again adds everything that is missing, meters and readings deleted since the last import included.",
                bundle: .module
            )
        }
    }

    var body: some View {
        if store.isVisible {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label { title } icon: { Image(systemName: "tray.and.arrow.down") }
                        .labelStyle(.tintedIcon)
                    message
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    // Borderless, or a tap anywhere in the row triggers both buttons.
                    HStack {
                        Button {
                            store.send(.importButtonTapped)
                        } label: {
                            switch store.form {
                            case .firstImport:
                                Text("Import", bundle: .module)

                            case .importAgain, nil:
                                Text("Import Again", bundle: .module)
                            }
                        }
                        Spacer()
                        Button {
                            store.send(.hideButtonTapped)
                        } label: {
                            Text("Hide", bundle: .module)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote)
                }
            }
        }
    }
}

extension PreviousVersionData {
    fileprivate func url(of origin: LegacyImportFeature.Origin) -> URL? {
        switch origin {
        case .database:
            return store?.url

        case .automaticBackup:
            return automaticBackups.first?.url

        case .file:
            return nil
        }
    }
}

extension LegacyImportFeature.Destination.State: Equatable {}

/// The sheet that says what one import added, found already present, and left out.
///
/// A tap on a possible meter replacement opens "Record Meter Replacement" over it, prefilled
/// with that reading as the new meter's first, so the user can go through them one by one.
@Reducer
public struct LegacyImportReportFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Never>?
        public var report: ImportReport
        /// The Import Backup written before the import; `nil` in previews without one.
        public var importBackup: URL?
        @Presents public var replacement: MeterSwapFeature.State?

        public init(report: ImportReport, importBackup: URL? = nil) {
            self.report = report
            self.importBackup = importBackup
        }
    }

    public enum Action {
        case alert(PresentationAction<Never>)
        case doneButtonTapped
        case possibleReplacementTapped(ImportReport.PossibleDeviceSwap)
        case replacement(PresentationAction<MeterSwapFeature.Action>)
        case replacementFailed(any Error)
        case replacementLoaded(MeterSwapFeature.State?)
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .doneButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case let .possibleReplacementTapped(swap):
                logger.info("Recording a possible meter replacement tapped", metadata: ["meterID": "\(swap.meterID)", "readingID": "\(swap.readingID)"])
                return .run { [database] send in
                    await send(.replacementLoaded(try await database.read { db in try Self.replacementSheet(for: swap, db) }))
                } catch: { error, send in
                    logger.error("Opening the meter replacement sheet failed", error: error)
                    await send(.replacementFailed(error))
                }

            case .alert, .replacement:
                return .none

            case let .replacementFailed(error):
                state.alert = .replacementUnavailable(error)
                return .none

            case let .replacementLoaded(sheet):
                // A second tap's load leaves the sheet the first one opened.
                guard state.replacement == nil else { return .none }
                guard let sheet else {
                    logger.warning("A possible meter replacement has no meter with a device to replace")
                    state.alert = .replacementUnavailable(nil)
                    return .none
                }
                state.replacement = sheet
                return .none
            }
        }
        .ifLet(\.$alert, action: \.alert)
        .ifLet(\.$replacement, action: \.replacement) {
            MeterSwapFeature()
        }
    }

    /// The sheet with the reading as its register's installation reading, as the meter detail
    /// opens it for a falling reading; the reading as stored now, since the user may have edited
    /// or deleted it after the import.
    private static func replacementSheet(for swap: ImportReport.PossibleDeviceSwap, _ db: Database) throws -> MeterSwapFeature.State? {
        guard let reading = try Reading.find(swap.readingID).fetchOne(db) else {
            return try MeterSwapFeature.State.recording(swap.meterID, prefill: MeterSwapFeature.Prefill(date: swap.readAt), in: db)
        }
        let atInstant = try Reading.where { $0.deviceID.eq(reading.deviceID) && $0.readAt.eq(reading.readAt) }.fetchAll(db)
        return try MeterSwapFeature.State.recording(swap.meterID, prefill: .falling(reading, among: atInstant), in: db)
    }
}

extension AlertState where Action == LegacyImportFeature.Action.Alert {
    static func confirmDatabaseImport(onlyTariffs: Bool) -> Self {
        let message = onlyTariffs
            ? TextState(
                "Only the tariffs of the previous version are added, to the meters here. Meters, readings and photos stay as they are, and so does the previous version's data.",
                bundle: .module
            )
            : TextState(
                "Meters, readings, tariffs and photos of the previous version are added. Anything already here is skipped, and the previous version's data stays as it is.",
                bundle: .module
            )
        return AlertState {
            TextState("Import Database?", bundle: .module)
        } actions: {
            ButtonState(action: .importConfirmed(.database)) {
                TextState("Import", bundle: .module)
            }
            ButtonState(role: .cancel, action: .importCancelled(.database)) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            message
        }
    }

    static func confirmAutomaticBackupImport(onlyTariffs: Bool) -> Self {
        let message = onlyTariffs
            ? TextState(
                "Only the tariffs of the newest automatic backup are added, to the meters here. Meters and readings stay as they are, and so does the backup.",
                bundle: .module
            )
            : TextState(
                "Meters, readings and tariffs of the newest automatic backup are added, without photos. Anything already here is skipped, and the backup stays as it is.",
                bundle: .module
            )
        return AlertState {
            TextState("Import Automatic Backup?", bundle: .module)
        } actions: {
            ButtonState(action: .importConfirmed(.automaticBackup)) {
                TextState("Import", bundle: .module)
            }
            ButtonState(role: .cancel, action: .importCancelled(.automaticBackup)) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            message
        }
    }

    static func backupBeforeImportFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Nothing imported", bundle: .module)
        } message: {
            TextState("The backup before the import could not be saved: \(error.localizedDescription)", bundle: .module)
        }
    }

    static func importFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Import failed", bundle: .module)
        } message: {
            failureMessage(error)
        }
    }

    // `LegacyImportError` describes itself in English for the CLI; the app says it in the
    // user's language. Foundation's errors arrive localized already.
    private static func failureMessage(_ error: any Error) -> TextState {
        // A `.sqlite` file without Core Data's tables, most likely a backup of this version.
        if let error = error as? DatabaseError, error.message?.hasPrefix("no such table") == true {
            return TextState("This database is not from the previous version. A backup of this version is imported with “Import Backup”.", bundle: .module)
        }
        guard let error = error as? LegacyImportError else {
            return TextState(error.localizedDescription)
        }
        switch error {
        case .unsupportedFormat:
            return TextState("This is not a backup, export or database of the previous version.", bundle: .module)

        case .partOfFolderExport:
            return TextState(
                "This file holds only the meters or tariffs of an export. Choose the whole export folder, the file RoommateAlbert-datapoints.json in it, or a backup.",
                bundle: .module
            )

        case let .malformedCSVLine(number, _):
            return TextState("Line \(number) of the CSV file cannot be read.", bundle: .module)

        case .incompleteRecord:
            return TextState("The data of the previous version is incomplete.", bundle: .module)

        case let .unknownUnit(unit):
            return TextState("The data contains a meter unit this version does not know: \(unit)", bundle: .module)
        }
    }
}

/// The import area settings push: what the previous version left, a backup of this version, and
/// any file or folder.
///
/// Its alert, report and file importer hang on the settings' navigation stack instead (see
/// `legacyImportPresentations(_:)`), so an import that ends after the user went back still
/// shows its outcome.
struct LegacyImportView: View {
    @Bindable var store: StoreOf<LegacyImportFeature>
    /// "Import Backup" in the "Files" section.
    let backup: StoreOf<BackupFeature>

    var body: some View {
        Form {
            Section {
                PreviousVersionRows(store: store)
            } header: {
                Text("Previous Version", bundle: .module)
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Meters, readings, tariffs and photos are added. Anything already here is skipped, and the previous version's data stays as it is.", bundle: .module)
                    if store.previousVersion?.automaticBackups.isEmpty == false {
                        Text("Automatic backups hold no photos.", bundle: .module)
                    }
                    Text("Before every import, the app backs up the data on this device to the Backups folder, which you find in the Files app under On My iPhone > Roommate Albert.", bundle: .module)
                }
            }
            if !store.shareableBackups.isEmpty {
                Section {
                    ForEach(store.shareableBackups, id: \.url) { backup in
                        ShareableBackupRow(backup: backup)
                    }
                } header: {
                    Text("Automatic Backups", bundle: .module)
                } footer: {
                    Text("The previous version's daily backups. Sharing one sends a copy, for example to support; the file on this device stays as it is.", bundle: .module)
                }
            }
            Section {
                ImportBackupRow(store: backup)
                ImportRow(isImporting: store.importing == .file) {
                    store.send(.fileImportButtonTapped)
                } label: {
                    Label { Text("Choose File or Folder", bundle: .module).foregroundStyle(Color.primary) } icon: { Image(systemName: "folder") }
                }
                .disabled(store.importing != nil)
            } header: {
                Text("Files", bundle: .module)
            } footer: {
                Text(
                    "“Import Backup” takes a backup of this version and adds what is missing here. “Choose File or Folder” takes a JSON backup, an export folder or its RoommateAlbert-datapoints.json, a CSV export, or private.sqlite of the previous version.",
                    bundle: .module
                )
            }
            Section {
                Toggle(isOn: $store.onlyTariffs) {
                    Text("Only Add Tariffs", bundle: .module)
                }
                .disabled(store.importing != nil)
            } footer: {
                Text(
                    "An import adds everything that is missing, readings deleted since the last import included. With this on, it adds only the tariffs and leaves meters and readings as they are.",
                    bundle: .module
                )
            }
        }
        .navigationTitle(Text("Import Area", bundle: .module))
        .task { await store.send(.task).finish() }
    }
}

private struct PreviousVersionRows: View {
    let store: StoreOf<LegacyImportFeature>

    var body: some View {
        if let previousVersion = store.previousVersion {
            if let database = previousVersion.store {
                ImportRow(isImporting: store.importing == .database) {
                    store.send(.databaseImportButtonTapped)
                } label: {
                    RowLabel(title: Text("Import Database", bundle: .module), date: database.modifiedAt, systemImage: "cylinder.split.1x2")
                }
                .disabled(store.importing != nil)
            }
            if let backup = previousVersion.automaticBackups.first {
                ImportRow(isImporting: store.importing == .automaticBackup) {
                    store.send(.automaticBackupImportButtonTapped)
                } label: {
                    RowLabel(title: Text("Import Automatic Backup", bundle: .module), date: backup.createdAt, systemImage: "clock.arrow.circlepath")
                }
                .disabled(store.importing != nil)
            }
            if previousVersion.store == nil, previousVersion.automaticBackups.isEmpty {
                Text("No data of the previous version was found on this device.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity)
        }
    }
}

/// An automatic backup's date with its size below it, sharing the file.
private struct ShareableBackupRow: View {
    let backup: ShareableBackup

    var body: some View {
        ShareLink(item: backup, preview: SharePreview(backup.url.lastPathComponent)) {
            Label {
                VStack(alignment: .leading) {
                    Text(backup.createdAt, format: .dateTime.day().month().year().hour().minute())
                        .foregroundStyle(Color.primary)
                    if let size = backup.size {
                        Text(Int64(size), format: .byteCount(style: .file))
                            .font(.subheadline)
                            .foregroundStyle(Color.secondary)
                    }
                }
            } icon: {
                Image(systemName: "square.and.arrow.up")
            }
        }
        .accessibilityHint(Text("Shares a copy of this backup.", bundle: .module))
    }
}

/// A title with the date of what it imports below it.
private struct RowLabel: View {
    let title: Text
    let date: Date
    let systemImage: String

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                title
                    .foregroundStyle(Color.primary)
                Text(date, format: .dateTime.day().month().year().hour().minute())
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
            }
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

extension View {
    /// The import's alert, report sheet and file importer, for the settings' navigation stack.
    func legacyImportPresentations(_ store: StoreOf<LegacyImportFeature>) -> some View {
        modifier(LegacyImportPresentations(store: store))
    }
}

private struct LegacyImportPresentations: ViewModifier {
    @Bindable var store: StoreOf<LegacyImportFeature>

    // `.sqlite` has no declared system type; the one derived from the extension matches the store.
    private static let importableTypes = [UTType.json, .commaSeparatedText, .folder] + [UTType(filenameExtension: "sqlite")].compactMap(\.self)

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $store.isFileImporterPresented, allowedContentTypes: Self.importableTypes) { result in
                store.send(.fileImporterCompleted(result))
            }
            .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
            .sheet(item: $store.scope(state: \.destination?.report, action: \.destination.report)) { store in
                LegacyImportReportView(store: store)
            }
    }
}

private struct ImportRow<Content: View>: View {
    let isImporting: Bool
    let action: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        Button(action: action) {
            HStack {
                label
                Spacer()
                ProgressView()
                    .opacity(isImporting ? 1 : 0)
            }
        }
    }
}

struct LegacyImportReportView: View {
    @Bindable var store: StoreOf<LegacyImportReportFeature>

    var body: some View {
        NavigationStack {
            Form {
                if let importBackup = store.importBackup {
                    Section {
                        // The folder as the Files app shows it, so the user finds the file there.
                        let path = "\(importBackup.deletingLastPathComponent().lastPathComponent)/\(importBackup.lastPathComponent)"
                        // The path on a line of its own, so it wraps at its spaces, never hyphenated inside the name.
                        Label {
                            VStack(alignment: .leading) {
                                Text("Backed up first (Files app):", bundle: .module)
                                Text(verbatim: path)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "externaldrive")
                        }
                    }
                }
                Section {
                    CountRow(title: Text("Meters", bundle: .module), count: store.report.meters.inserted)
                    CountRow(title: Text("Readings", bundle: .module), count: store.report.readings.inserted)
                    CountRow(title: Text("Tariffs", bundle: .module), count: store.report.tariffs.inserted)
                    CountRow(title: Text("Photos", bundle: .module), count: store.report.readingPhotos.inserted)
                    CountRow(title: Text("Reference Photos", bundle: .module), count: store.report.meterReferences.inserted)
                } header: {
                    Text("Added", bundle: .module)
                }
                Section {
                    CountRow(title: Text("Meters", bundle: .module), count: store.report.meters.skipped)
                    CountRow(title: Text("Readings", bundle: .module), count: store.report.readings.skipped)
                    CountRow(title: Text("Tariffs", bundle: .module), count: store.report.tariffs.skipped)
                    CountRow(title: Text("Photos", bundle: .module), count: store.report.readingPhotos.skipped)
                    CountRow(title: Text("Reference Photos", bundle: .module), count: store.report.meterReferences.skipped)
                } header: {
                    Text("Already Present", bundle: .module)
                }
                if !store.report.possibleDeviceSwaps.isEmpty {
                    possibleReplacements
                }
                Section {
                    CountRow(title: Text("Readings", bundle: .module), count: store.report.skippedOutliers.count)
                    CountRow(title: Text("Photos", bundle: .module), count: store.report.failedReadingPhotos.count)
                    CountRow(title: Text("Reference Photos", bundle: .module), count: store.report.skippedReferences.count)
                    CountRow(title: Text("Tariffs", bundle: .module), count: store.report.skippedTariffs.count)
                } header: {
                    Text("Not Imported", bundle: .module)
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if !store.report.skippedOutliers.isEmpty {
                            Text("A single low reading between two higher ones is taken for a typo and left out with its photo.", bundle: .module)
                        }
                        ForEach(skippedTariffReasons, id: \.self) { reason in
                            SkippedTariffText(reason: reason)
                        }
                    }
                }
            }
            .navigationTitle(Text("Import Complete", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        store.send(.doneButtonTapped)
                    } label: {
                        Text("Done", bundle: .module)
                    }
                }
            }
            .sheet(item: $store.scope(state: \.replacement, action: \.replacement)) { store in
                MeterSwapView(store: store)
                    .interactiveDismissDisabled()
            }
            .alert($store.scope(state: \.alert, action: \.alert))
        }
    }

    private var possibleReplacements: some View {
        Section {
            ForEach(store.report.possibleDeviceSwaps, id: \.readingID) { swap in
                Button {
                    store.send(.possibleReplacementTapped(swap))
                } label: {
                    PossibleReplacementRow(swap: swap)
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text("Possible Meter Replacements", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("These readings were imported but are lower than the one before. If the meter was replaced, tap one to record the replacement.", bundle: .module)
                if store.report.skippedReferences.contains(where: { $0.reason == .possibleDeviceSwap }) {
                    Text("Their photos become reference photos once the replacement is recorded and you import again.", bundle: .module)
                }
            }
        }
    }
}

/// A reading below the one before it: the meter and register it counts on, its date and value.
private struct PossibleReplacementRow: View {
    let swap: ImportReport.PossibleDeviceSwap

    var body: some View {
        let scale = DisplayScale(swap.unit)
        LabeledContent {
            Text(
                scale.measurement(swap.value),
                format: .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...scale.maximumFractionDigits)))
            )
            .monospacedDigit()
        } label: {
            Text(swap.meterName)
            Text("\(swap.registerName) · \(swap.readAt, format: .dateTime.day().month().year())", bundle: .module)
        }
    }
}

extension LegacyImportReportView {
    /// Why the report's tariffs were left out, each reason once, in a fixed order.
    private var skippedTariffReasons: [ImportReport.SkippedTariff.Reason] {
        ImportReport.SkippedTariff.Reason.allCases.filter { reason in
            store.report.skippedTariffs.contains { $0.reason == reason }
        }
    }
}

/// What happened to the tariffs left out for one reason, and what the user can do.
private struct SkippedTariffText: View {
    let reason: ImportReport.SkippedTariff.Reason

    var body: some View {
        switch reason {
        case .noMeter:
            Text("A tariff waits while no meter of its type exists: import the export with the readings, then this one again.", bundle: .module)

        case .meterRemoved:
            Text("A tariff of a meter removed in the previous version is left out.", bundle: .module)

        case .invalidPrice:
            Text("A tariff with a negative price, or one above 100,000, is left out.", bundle: .module)

        case .coveredByExistingTariffs:
            Text("A tariff is left out where the meter's own tariffs already apply; old ones only fill the time before them.", bundle: .module)
        }
    }
}

private struct CountRow: View {
    let title: Text
    let count: Int

    var body: some View {
        LabeledContent {
            Text(count, format: .number)
        } label: {
            title
        }
    }
}

#Preview {
    LegacyImportReportView(
        store: Store(
            initialState: LegacyImportReportFeature.State(
                report: ImportReport(
                    meters: ImportReport.Counts(inserted: 2),
                    readings: ImportReport.Counts(inserted: 128, skipped: 4),
                    readingPhotos: ImportReport.Counts(inserted: 17),
                    meterReferences: ImportReport.Counts(inserted: 16),
                    possibleDeviceSwaps: [
                        ImportReport.PossibleDeviceSwap(
                            meterID: UUID(1),
                            meterName: "Electricity",
                            registerID: UUID(1),
                            registerName: "Main",
                            unit: .wattHour,
                            readingID: UUID(1),
                            legacyID: UUID(7),
                            readAt: Date(timeIntervalSinceReferenceDate: 700_000_000),
                            value: 20_500
                        )
                    ],
                    skippedOutliers: [ImportReport.SkippedOutlier(legacyID: UUID(8), consumptionType: "water", readAt: Date(timeIntervalSinceReferenceDate: 690_000_000), value: 10_750)],
                    skippedReferences: [ImportReport.SkippedReference(legacyID: UUID(7), reason: .possibleDeviceSwap)],
                    tariffs: ImportReport.Counts(inserted: 3),
                    skippedTariffs: [ImportReport.SkippedTariff(legacyID: UUID(), consumptionType: "Gas", reason: .meterRemoved)]
                )
            )
        ) {
            LegacyImportReportFeature()
        }
    )
}

#Preview("Previous Version Found") {
    NavigationStack {
        LegacyImportView(
            store: Store(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = {
                    PreviousVersionData(
                        store: PreviousVersionData.Store(url: URL(filePath: "/private.sqlite"), modifiedAt: Date(timeIntervalSinceReferenceDate: 780_000_000), size: 4_200_000),
                        automaticBackups: [
                            PreviousVersionData.AutomaticBackup(url: URL(filePath: "/2025-09-19T06-40-00Z.json"), createdAt: Date(timeIntervalSinceReferenceDate: 780_000_000))
                        ]
                    )
                }
            },
            backup: Store(initialState: BackupFeature.State()) { BackupFeature() }
        )
    }
}

#Preview("Nothing Found") {
    NavigationStack {
        LegacyImportView(
            store: Store(initialState: LegacyImportFeature.State()) {
                LegacyImportFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { PreviousVersionData() }
            },
            backup: Store(initialState: BackupFeature.State()) { BackupFeature() }
        )
    }
}
