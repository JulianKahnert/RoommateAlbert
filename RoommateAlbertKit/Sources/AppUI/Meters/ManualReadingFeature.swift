import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "ManualReading")

/// Typing a reading by hand: the way out when no photo exists, never the main way. It also
/// corrects or deletes a stored reading, whatever its source, next to the photo it came from.
@Reducer
public struct ManualReadingFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Action.Alert>?
        /// The device the reading was taken from when it was entered or stored.
        public var deviceID: MeterDevice.ID
        /// The meter's devices, so a reading dated across a swap goes to the device of its date.
        public var devices: [MeterDevice] = []
        /// Every reading of the meter, for the plausibility hint.
        public var history: [Reading]
        public var isSaving = false
        /// The stored reading's photo, loaded by `task`; `nil` while entering one or for a reading without.
        public var photo: ReadingPhoto?
        /// The library photo the stored reading was confirmed from; only such a reading can go back to the review.
        public var photoCloudIdentifier: String?
        public var readAt: Date
        /// The stored reading's date; a reading keeps its device until its date changes, so a
        /// removal reading at a swap's instant stays on the old device.
        var storedReadAt: Date?
        /// The stored reading this sheet corrects; `nil` while it enters a new one.
        public var readingID: Reading.ID?
        public var registerID: Register.ID
        public var registers: [Register]
        public var value = ""

        public init(deviceID: MeterDevice.ID, devices: [MeterDevice] = [], registers: [Register], history: [Reading], readAt: Date) {
            guard let first = registers.first else {
                preconditionFailure("Every meter has at least one register")
            }
            self.deviceID = deviceID
            self.devices = devices
            self.history = history
            self.readAt = readAt
            self.registerID = first.id
            self.registers = registers
        }

        /// Prefilled with `reading`, which the plausibility hint leaves out of the history.
        public init(editing reading: Reading, devices: [MeterDevice] = [], registers: [Register], history: [Reading]) {
            @Dependency(\.locale) var locale
            self.init(
                deviceID: reading.deviceID,
                devices: devices,
                registers: registers,
                history: history.filter { $0.id != reading.id },
                readAt: reading.readAt
            )
            storedReadAt = reading.readAt
            readingID = reading.id
            photoCloudIdentifier = reading.photoCloudIdentifier
            registerID = reading.registerID
            value = ReadingValue.text(reading.value, scale: displayScale, locale: locale)
        }

        var register: Register? { registers.first { $0.id == registerID } }

        /// The device installed at `readAt`; a stored reading whose date did not change keeps its own.
        var device: MeterDevice.ID {
            guard readAt != storedReadAt else { return deviceID }
            return MeterDevice.installed(at: readAt, among: devices).first?.id ?? deviceID
        }

        /// The unit the display of the reading's device shows.
        public var displayScale: DisplayScale {
            DisplayScale(of: devices.first { $0.id == device }, for: registers)
        }

        public var parsedValue: Int? {
            @Dependency(\.locale) var locale
            return ReadingValue.parse(value, scale: displayScale, locale: locale)
        }

        /// A hint, never a block: people correct a typo or save what the meter really shows (ADR-004).
        var plausibility: Plausibility? {
            parsedValue.map { value in
                Plausibility.check(
                    value: value,
                    readAt: readAt,
                    deviceID: device,
                    history: history.filter { $0.registerID == registerID }
                )
            }
        }
    }

    public enum Action: BindableAction {
        case alert(PresentationAction<Alert>)
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case deleteButtonTapped
        case deleteFailed(any Error)
        case photoLoaded(ReadingPhoto?)
        case returnToReviewButtonTapped
        case saveButtonTapped
        case saveFailed(any Error)
        case task

        @CasePathable
        public enum Alert: Equatable {
            case deleteConfirmed
            case returnToReviewConfirmed
        }
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .alert(.presented(.deleteConfirmed)):
                guard let id = state.readingID else { return .none }
                state.isSaving = true
                return .run { [database, dismiss] _ in
                    // The photo goes with it (`ON DELETE CASCADE`).
                    try await database.write { db in
                        try Reading.find(id).delete().execute(db)
                    }
                    await dismiss()
                } catch: { error, send in
                    await send(.deleteFailed(error))
                }

            case .alert(.presented(.returnToReviewConfirmed)):
                guard let cloudIdentifier = state.photoCloudIdentifier else { return .none }
                state.isSaving = true
                return .run { [database, dismiss, uuid] _ in
                    try await database.write { db in
                        try PhotoCandidate.returnToReview(cloudIdentifier, uuid: uuid, db)
                    }
                    await dismiss()
                } catch: { error, send in
                    await send(.deleteFailed(error))
                }

            case .alert, .binding:
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .deleteButtonTapped:
                guard state.readingID != nil else { return .none }
                state.alert = .deleteReading(hasPhoto: state.photo != nil)
                return .none

            case let .deleteFailed(error):
                state.isSaving = false
                state.alert = .deletingFailed(error)
                return .none

            case let .photoLoaded(photo):
                state.photo = photo
                return .none

            case .returnToReviewButtonTapped:
                guard state.photoCloudIdentifier != nil else { return .none }
                state.alert = .returnToReview
                return .none

            case .saveButtonTapped:
                guard !state.isSaving, let value = state.parsedValue else { return .none }
                state.isSaving = true
                let write = state.readingID.map { update($0, to: value, state: state) } ?? insert(value, state: state)
                let entersReading = state.readingID == nil
                return .run { [database, dismiss] _ in
                    try await database.write(write)
                    if entersReading { await ReviewPrompt.readingsEntered() }
                    await dismiss()
                } catch: { error, send in
                    await send(.saveFailed(error))
                }

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = .savingFailed(error)
                return .none

            case .task:
                guard let readingID = state.readingID else { return .none }
                return .run { [database] send in
                    let photo = try await database.read { db in
                        try ReadingPhoto.where { $0.readingID.eq(readingID) }.fetchOne(db)
                    }
                    await send(.photoLoaded(photo))
                } catch: { error, _ in
                    logger.error("Loading a reading's photo failed", error: error)
                }
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    private func insert(_ value: Int, state: State) -> @Sendable (Database) throws -> Void {
        let reading = Reading(
            id: uuid(),
            registerID: state.registerID,
            deviceID: state.device,
            value: value,
            readAt: state.readAt,
            source: .manual
        )
        return { db in try Reading.insert { reading }.execute(db) }
    }

    /// Keeps the reading's source and photo, so a corrected photo reading still links its photo.
    private func update(_ id: Reading.ID, to value: Int, state: State) -> @Sendable (Database) throws -> Void {
        let registerID = state.registerID
        let readAt = state.readAt
        let deviceID = state.device
        let scale = state.displayScale
        return { db in
            // The photo's geometry measured the old value's line on the old device's display; another
            // value or another device would teach the display's spot wrong.
            if let old = try Reading.find(id).fetchOne(db), old.deviceID != deviceID || !DisplayLocation.showsSameDisplay(old.value, value, scale: scale) {
                try ReadingPhoto.where { $0.readingID.eq(id) }.update { $0.geometry = #bind(nil) }.execute(db)
            }
            try Reading.find(id).update {
                $0.registerID = registerID
                $0.deviceID = deviceID
                $0.value = value
                $0.readAt = readAt
            }
            .execute(db)
        }
    }
}

extension AlertState where Action == ManualReadingFeature.Action.Alert {
    static func deleteReading(hasPhoto: Bool) -> Self {
        AlertState(
            title: { TextState("Delete this reading?", bundle: .module) },
            actions: {
                ButtonState(role: .destructive, action: .deleteConfirmed) {
                    TextState("Delete Reading", bundle: .module)
                }
                ButtonState(role: .cancel) {
                    TextState("Cancel", bundle: .module)
                }
            },
            message: hasPhoto ? { TextState("The photo is deleted with the reading.", bundle: .module) } : nil
        )
    }
}

extension AlertState where Action == ManualReadingFeature.Action.Alert {
    static var returnToReview: Self {
        AlertState(
            title: { TextState("Return to Review?", bundle: .module) },
            actions: {
                ButtonState(action: .returnToReviewConfirmed) {
                    TextState("Return to Review", bundle: .module)
                }
                ButtonState(role: .cancel) {
                    TextState("Cancel", bundle: .module)
                }
            },
            message: {
                TextState("The photo's readings are deleted, and the photo appears in Review again, where you can assign it to another meter.", bundle: .module)
            }
        )
    }
}

extension AlertState {
    /// Shared by every screen that deletes readings, so each says the same "Deleting failed".
    static func deletingFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Deleting failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }
}

struct ManualReadingView: View {
    @Bindable var store: StoreOf<ManualReadingFeature>

    var body: some View {
        NavigationStack {
            Form {
                if let photo = store.photo {
                    Section {
                        ZoomableImage(data: photo.image, focus: photo.boundingBox)
                            .frame(maxWidth: .infinity)
                            .frame(height: 260)
                            .listRowInsets(EdgeInsets())
                            .accessibilityLabel(Text("Meter photo", bundle: .module))
                    }
                }
                Section {
                    if store.registers.count > 1 {
                        Picker(selection: $store.registerID) {
                            ForEach(store.registers) { register in
                                Text(register.name).tag(register.id)
                            }
                        } label: {
                            Text("Register", bundle: .module)
                        }
                    }
                    LabeledContent {
                        HStack {
                            TextField(text: $store.value, prompt: Text(verbatim: "0")) {
                                Text("Reading", bundle: .module)
                            }
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                                .keyboardType(.decimalPad)
                            #endif
                            // UI automation finds the field by it; its label is hidden behind the row's.
                            .accessibilityIdentifier("readingValue")
                            if store.register != nil {
                                Text(store.displayScale.symbol)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        Text("Reading", bundle: .module)
                    }
                    DatePicker(selection: $store.readAt) {
                        Text("Read On", bundle: .module)
                    }
                } footer: {
                    PlausibilityHint(plausibility: store.plausibility)
                }
                if store.readingID != nil {
                    Section {
                        if store.photoCloudIdentifier != nil {
                            Button {
                                store.send(.returnToReviewButtonTapped)
                            } label: {
                                Text("Return to Review", bundle: .module)
                            }
                            .disabled(store.isSaving)
                        }
                        Button(role: .destructive) {
                            store.send(.deleteButtonTapped)
                        } label: {
                            Text("Delete Reading", bundle: .module)
                        }
                        .disabled(store.isSaving)
                    }
                }
            }
            .task { await store.send(.task).finish() }
            .navigationTitle(store.readingID == nil ? Text("Enter Reading", bundle: .module) : Text("Edit Reading", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { store.send(.saveButtonTapped) } label: { Text("Save", bundle: .module) }
                        .disabled(store.parsedValue == nil || store.isSaving)
                }
            }
            .alert($store.scope(state: \.alert, action: \.alert))
        }
    }
}

/// Why a value does not fit the history, or nothing when it does.
struct PlausibilityHint: View {
    let plausibility: Plausibility?

    var body: some View {
        switch plausibility {
        case .decreasing:
            Label {
                Text("Lower than an earlier reading. Meters never run backwards.", bundle: .module)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.red)

        case .unusualConsumption:
            Label {
                Text("Far more consumption per day than ever before.", bundle: .module)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .foregroundStyle(.red)

        case .plausible, nil:
            EmptyView()
        }
    }
}

#Preview(traits: .previewCatalog) {
    ManualReadingView(
        store: Store(
            initialState: ManualReadingFeature.State(
                deviceID: UUID(1),
                registers: [
                    Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour),
                    Register(id: UUID(2), meterID: UUID(1), name: "NT", unit: .wattHour)
                ],
                history: [],
                readAt: Date(timeIntervalSince1970: 1_751_356_800)
            )
        ) {
            ManualReadingFeature()
        }
    )
}
