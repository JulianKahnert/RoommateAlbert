import ComposableArchitecture
import Models
import SwiftUI
import UniformTypeIdentifiers

/// The Export screen's rows, which write a backup of all data and export the readings as a CSV
/// file or a ZIP archive, and the Import screen's "Import Backup".
///
/// A backup is the database file itself. Importing adds only the rows missing here, so importing
/// the same backup twice is harmless; nothing already here is replaced. The CSV holds every reading
/// with the price per unit in force, the ZIP archive the same CSV and the photos, for people and
/// spreadsheets; neither imports again.
@Reducer
public struct BackupFeature {
    @Reducer
    public enum Destination {
        case alert(AlertState<Never>)
        case report(BackupReportFeature)
    }

    @ObservableState
    public struct State: Equatable {
        @Presents public var destination: Destination.State?
        /// The backup, the CSV file or the ZIP archive just written to a temporary file, until the
        /// user moved it somewhere.
        public var fileToMove: FileToMove?
        public var isCreating = false
        /// The ZIP export runs.
        public var isExporting = false
        public var isExportingCSV = false
        public var isFileImporterPresented = false
        public var isFileMoverPresented = false
        public var isImporting = false

        public init() {}
    }

    /// A file waiting for the file mover; which one it is decides the alert when moving fails.
    public enum FileToMove: Equatable {
        case archive(URL)
        case backup(URL)
        case csv(URL)

        public var url: URL {
            switch self {
            case let .archive(url), let .backup(url), let .csv(url):
                return url
            }
        }
    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case createButtonTapped
        case createResponse(Result<URL, any Error>)
        case destination(PresentationAction<Destination.Action>)
        case exportArchiveButtonTapped
        case exportArchiveResponse(Result<URL, any Error>)
        case exportCSVButtonTapped
        case exportCSVResponse(Result<URL, any Error>)
        case fileImporterCompleted(Result<URL, any Error>)
        case fileMoverCompleted(Result<URL, any Error>)
        case importButtonTapped
        case importResponse(Result<BackupReport, any Error>)
    }

    @Dependency(BackupClient.self) var backupClient

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .binding:
                return .none

            case .createButtonTapped:
                guard !state.isRunning else { return .none }
                state.isCreating = true
                return .run { [backupClient] send in
                    await send(.createResponse(Result { try await backupClient.create() }))
                }

            case let .createResponse(.success(backup)):
                state.isCreating = false
                state.fileToMove = .backup(backup)
                state.isFileMoverPresented = true
                return .none

            case let .createResponse(.failure(error)):
                state.isCreating = false
                state.destination = .alert(.backupFailed(error))
                return .none

            case .destination:
                return .none

            case .exportArchiveButtonTapped:
                guard !state.isRunning else { return .none }
                state.isExporting = true
                return .run { [backupClient] send in
                    await send(.exportArchiveResponse(Result { try await backupClient.exportArchive() }))
                }

            case let .exportArchiveResponse(.success(archive)):
                state.isExporting = false
                state.fileToMove = .archive(archive)
                state.isFileMoverPresented = true
                return .none

            case let .exportArchiveResponse(.failure(error)):
                state.isExporting = false
                state.destination = .alert(.exportFailed(error))
                return .none

            case .exportCSVButtonTapped:
                guard !state.isRunning else { return .none }
                state.isExportingCSV = true
                return .run { [backupClient] send in
                    await send(.exportCSVResponse(Result { try await backupClient.exportCSV() }))
                }

            case let .exportCSVResponse(.success(csv)):
                state.isExportingCSV = false
                state.fileToMove = .csv(csv)
                state.isFileMoverPresented = true
                return .none

            case let .exportCSVResponse(.failure(error)):
                state.isExportingCSV = false
                state.destination = .alert(.exportFailed(error))
                return .none

            case let .fileImporterCompleted(.success(url)):
                guard !state.isRunning else { return .none }
                state.isImporting = true
                return .run { [backupClient] send in
                    await send(.importResponse(Result { try await backupClient.importFile(url) }))
                }

            case let .fileImporterCompleted(.failure(error)):
                state.destination = .alert(.backupImportFailed(error))
                return .none

            case .fileMoverCompleted(.success):
                state.fileToMove = nil
                return .none

            case let .fileMoverCompleted(.failure(error)):
                switch state.fileToMove {
                case .archive, .csv:
                    state.destination = .alert(.exportFailed(error))

                case .backup, nil:
                    state.destination = .alert(.backupFailed(error))
                }
                return .none

            case .importButtonTapped:
                guard !state.isRunning else { return .none }
                state.isFileImporterPresented = true
                return .none

            case let .importResponse(.success(report)):
                state.isImporting = false
                state.destination = .report(BackupReportFeature.State(report: report))
                return .none

            case let .importResponse(.failure(error)):
                state.isImporting = false
                state.destination = .alert(.backupImportFailed(error))
                return .none
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }
}

extension BackupFeature.State {
    /// A backup, an import or an export is running; each blocks the others.
    var isRunning: Bool {
        isCreating || isImporting || isExporting || isExportingCSV
    }
}

extension BackupFeature.Destination.State: Equatable {}

/// The sheet that says what one backup import added and found already present.
@Reducer
public struct BackupReportFeature {
    @ObservableState
    public struct State: Equatable {
        public var report: BackupReport
    }

    public enum Action {
        case doneButtonTapped
    }

    @Dependency(\.dismiss) var dismiss

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { _, action in
            switch action {
            case .doneButtonTapped:
                return .run { [dismiss] _ in await dismiss() }
            }
        }
    }
}

extension AlertState where Action == Never {
    static func backupFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Backup failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }

    static func exportFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Export failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }

    static func backupImportFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Import failed", bundle: .module)
        } message: {
            backupFailureMessage(error)
        }
    }

    // Foundation's errors arrive localized already; `BackupError` is said here.
    private static func backupFailureMessage(_ error: any Error) -> TextState {
        guard let error = error as? BackupError else {
            return TextState(error.localizedDescription)
        }
        switch error {
        case .notABackup:
            return TextState("This file is not a Roommate Albert backup.", bundle: .module)

        case .createdByNewerVersion:
            return TextState("This backup comes from a newer version of Roommate Albert. Update the app, then import it again.", bundle: .module)
        }
    }
}

/// The Export screen settings push: "Create Backup", then the two spreadsheet exports.
///
/// Its file mover and alert hang on the settings' navigation stack instead (see
/// `backupPresentations(_:)`), so an export that ends after the user went back still offers its file.
struct ExportView: View {
    let store: StoreOf<BackupFeature>

    var body: some View {
        Form {
            Section {
                ProgressRow(isRunning: store.isCreating) {
                    store.send(.createButtonTapped)
                } label: {
                    Label { Text("Create Backup", bundle: .module).foregroundStyle(Color.primary) } icon: { Image(systemName: "square.and.arrow.up") }
                }
                .disabled(store.isRunning)
            } header: {
                Text("Backup", bundle: .module)
            } footer: {
                Text("A backup holds all meters, readings, tariffs and photos. Import › Files brings one back in.", bundle: .module)
            }
            Section {
                ProgressRow(isRunning: store.isExportingCSV) {
                    store.send(.exportCSVButtonTapped)
                } label: {
                    Label { Text("Export as CSV", bundle: .module).foregroundStyle(Color.primary) } icon: { Image(systemName: "tablecells") }
                }
                .disabled(store.isRunning)
                ProgressRow(isRunning: store.isExporting) {
                    store.send(.exportArchiveButtonTapped)
                } label: {
                    Label { Text("Export as ZIP", bundle: .module).foregroundStyle(Color.primary) } icon: { Image(systemName: "doc.zipper") }
                }
                .disabled(store.isRunning)
            } header: {
                Text("Spreadsheets", bundle: .module)
            } footer: {
                Text(
                    "The CSV holds every reading with its meter, register, serial number and the price per unit in force, without photos. The ZIP holds the photos of all readings and the same CSV.",
                    bundle: .module
                )
            }
        }
        .navigationTitle(Text("Export", bundle: .module))
    }
}

/// "Import Backup", a row of the Import screen's "Files" section.
struct ImportBackupRow: View {
    let store: StoreOf<BackupFeature>

    var body: some View {
        ProgressRow(isRunning: store.isImporting) {
            store.send(.importButtonTapped)
        } label: {
            Label { Text("Import Backup", bundle: .module).foregroundStyle(Color.primary) } icon: { Image(systemName: "square.and.arrow.down") }
        }
        .disabled(store.isRunning)
    }
}

extension View {
    /// The backup's file mover and file importer, its alert and the import's report, for the
    /// settings' navigation stack.
    func backupPresentations(_ store: StoreOf<BackupFeature>) -> some View {
        modifier(BackupPresentations(store: store))
    }
}

private struct BackupPresentations: ViewModifier {
    @Bindable var store: StoreOf<BackupFeature>

    // `.sqlite` has no declared system type; the one derived from the extension matches a backup.
    private static let backupTypes = [UTType(filenameExtension: "sqlite") ?? .data]

    func body(content: Content) -> some View {
        content
            .fileMover(isPresented: $store.isFileMoverPresented, file: store.fileToMove?.url) { result in
                store.send(.fileMoverCompleted(result))
            }
            .fileImporter(isPresented: $store.isFileImporterPresented, allowedContentTypes: Self.backupTypes) { result in
                store.send(.fileImporterCompleted(result))
            }
            .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
            .sheet(item: $store.scope(state: \.destination?.report, action: \.destination.report)) { store in
                BackupReportView(store: store)
            }
    }
}

private struct ProgressRow<Content: View>: View {
    let isRunning: Bool
    let action: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        Button(action: action) {
            HStack {
                label
                Spacer()
                ProgressView()
                    .opacity(isRunning ? 1 : 0)
            }
        }
    }
}

struct BackupReportView: View {
    let store: StoreOf<BackupReportFeature>

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    countRows(\.inserted)
                } header: {
                    Text("Added", bundle: .module)
                }
                Section {
                    countRows(\.skipped)
                } header: {
                    Text("Already Present", bundle: .module)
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
        }
    }

    @ViewBuilder
    private func countRows(_ count: KeyPath<BackupReport.Counts, Int>) -> some View {
        let report = store.report
        CountRow(title: Text("Meters", bundle: .module), count: report.meters[keyPath: count])
        CountRow(title: Text("Devices", bundle: .module), count: report.meterDevices[keyPath: count])
        CountRow(title: Text("Registers", bundle: .module), count: report.registers[keyPath: count])
        CountRow(title: Text("Readings", bundle: .module), count: report.readings[keyPath: count])
        CountRow(title: Text("Tariffs", bundle: .module), count: report.tariffs[keyPath: count])
        CountRow(title: Text("Photos", bundle: .module), count: report.readingPhotos[keyPath: count])
        CountRow(title: Text("Reference Photos", bundle: .module), count: report.meterReferences[keyPath: count])
        CountRow(title: Text("Suggestions", bundle: .module), count: report.photoCandidates[keyPath: count])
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

#Preview("Export") {
    NavigationStack {
        ExportView(store: Store(initialState: BackupFeature.State()) { BackupFeature() })
    }
}

#Preview("Import Complete") {
    BackupReportView(
        store: Store(
            initialState: BackupReportFeature.State(
                report: BackupReport(
                    meters: BackupReport.Counts(inserted: 2),
                    meterDevices: BackupReport.Counts(inserted: 2),
                    registers: BackupReport.Counts(inserted: 3),
                    readings: BackupReport.Counts(inserted: 128, skipped: 4),
                    readingPhotos: BackupReport.Counts(inserted: 96, skipped: 4),
                    meterReferences: BackupReport.Counts(inserted: 17),
                    photoCandidates: BackupReport.Counts(inserted: 9, skipped: 1),
                    tariffs: BackupReport.Counts(inserted: 3),
                    tariffPrices: BackupReport.Counts(inserted: 5)
                )
            )
        ) {
            BackupReportFeature()
        }
    )
}
