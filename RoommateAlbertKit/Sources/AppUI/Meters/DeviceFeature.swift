import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "Device")

/// The sheet behind a device row of the meter detail: the device's reference photos, number, barcode,
/// display and the span it was installed, and the way out when a replacement put it on the wrong meter.
///
/// New photos become references of the device only on save, in the same transaction as the rest.
///
/// Another display unit keeps the digits of the device's readings and suggestions, so their stored
/// values change a thousandfold in the save's transaction; with readings, Save asks first.
///
/// A date shared with a neighbouring device is a replacement, and moves through
/// `DeviceSwap.moveSwapDate` with the readings, photos and suggestions between old and new date.
@Reducer
public struct DeviceFeature {
    @ObservableState
    public struct State: Equatable {
        @Presents public var alert: AlertState<Action.Alert>?
        public var barcode: String
        /// The meter has another device, so this one can become a meter of its own.
        public let canKeepAsSeparateMeter: Bool
        public let device: MeterDevice
        public var displayUnit: MeterDevice.DisplayUnit
        public var fractionDigits: Int
        public var installedAt: Date
        public var integerDigits: Int
        public var isProcessingPhoto = false
        public var isSaving = false
        public let meterName: String
        /// Photos picked in this sheet, oldest first, stored as references on save.
        public var newPhotos: [MeterFormFeature.ReferencePhoto] = []
        /// The readings another display unit rescales, named in the warning before it does.
        public let readingCount: Int
        /// The stored reference photos, newest first.
        public var referenceImages: [Data] = []
        /// `nil` for the device on the wall.
        public var removedAt: Date?
        public var serialNumber: String
        /// The meter's registers count Wh, so the display shows kWh or MWh.
        public let showsDisplayUnit: Bool

        public init(device: MeterDevice, meterName: String, canKeepAsSeparateMeter: Bool, showsDisplayUnit: Bool, readingCount: Int) {
            self.device = device
            self.meterName = meterName
            self.canKeepAsSeparateMeter = canKeepAsSeparateMeter
            self.showsDisplayUnit = showsDisplayUnit
            self.readingCount = readingCount
            barcode = device.barcode ?? ""
            displayUnit = device.displayUnit
            fractionDigits = device.fractionDigits
            installedAt = device.installedAt
            integerDigits = device.integerDigits
            removedAt = device.removedAt
            serialNumber = device.serialNumber ?? ""
        }

        public var canSave: Bool {
            !isSaving && !isProcessingPhoto && removedAt.map { installedAt < $0 } ?? true
        }

        /// Lines of text in the newest picked photo that could be the serial number.
        var serialNumberSuggestions: [String] {
            newPhotos.last?.serialNumberSuggestions(besides: serialNumber) ?? []
        }

        /// The name of the meter "Keep as Separate Meter" creates; the user renames it in its form.
        var separateMeterName: String {
            String(localized: "\(meterName) 2", bundle: .module)
        }
    }

    public enum Action: BindableAction {
        case alert(PresentationAction<Alert>)
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case keepAsSeparateMeterButtonTapped
        case photoLoadFailed(any Error)
        case photoProcessed(Result<MeterFormFeature.ProcessedPhoto, any Error>)
        case photoSelected(Data)
        case referencesLoaded([Data])
        case saveButtonTapped
        case saveFailed(any Error)
        case task

        @CasePathable
        public enum Alert: Equatable, Sendable {
            case changeDisplayUnitConfirmed
            case keepAsSeparateMeterConfirmed
        }
    }

    /// Keeping a reading's digits in MWh would take a value beyond `Int`, so the switch is refused.
    struct ReadingTooLarge: LocalizedError {
        var errorDescription: String? {
            String(localized: "A reading of this device is too large to count in MWh. Correct it first, then change the display unit.", bundle: .module)
        }
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(MeterRecognizer.self) var recognizer
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
        Reduce { state, action in
            switch action {
            case .alert(.presented(.changeDisplayUnitConfirmed)):
                return save(&state)

            case .alert(.presented(.keepAsSeparateMeterConfirmed)):
                // The device becomes a meter of its own.
                return keepAsSeparateMeter(&state)

            case .alert, .binding:
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .keepAsSeparateMeterButtonTapped:
                guard state.canKeepAsSeparateMeter else { return .none }
                state.alert = .keepAsSeparateMeter(name: state.separateMeterName, meterName: state.meterName)
                return .none

            case let .photoLoadFailed(error), let .photoProcessed(.failure(error)):
                state.isProcessingPhoto = false
                state.alert = .photoUnreadable(error)
                return .none

            case let .photoProcessed(.success(processed)):
                state.isProcessingPhoto = false
                state.newPhotos.append(processed.photo)
                if state.barcode.isEmpty, let barcode = processed.barcode {
                    state.barcode = barcode
                }
                return .none

            case let .photoSelected(data):
                state.isProcessingPhoto = true
                return .run { [recognizer] send in
                    await send(.photoProcessed(Result { try await MeterFormFeature.process(data, recognizer: recognizer) }))
                }

            case let .referencesLoaded(images):
                state.referenceImages = images
                return .none

            case .saveButtonTapped:
                guard state.canSave else { return .none }
                // The rescale would run on the readings before the date move hands some to another device.
                if state.displayUnit != state.device.displayUnit, state.installedAt != state.device.installedAt || state.removedAt != state.device.removedAt {
                    state.alert = .saveDateFirst
                    return .none
                }
                if state.displayUnit != state.device.displayUnit, state.readingCount > 0 {
                    state.alert = .changeDisplayUnit(to: state.displayUnit, readings: state.readingCount)
                    return .none
                }
                return save(&state)

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = error as? DeviceSwap.Failure == .dateOutsideNeighbours ? .dateOutsideNeighbours : .savingFailed(error)
                return .none

            case .task:
                return .run { [database, deviceID = state.device.id] send in
                    let images = try await database.read { db in
                        // A reference's rowid follows the order of insertion; older ones have no capture date.
                        try MeterReference
                            .where { $0.deviceID.eq(deviceID) }
                            .order { _ in #sql("rowid", as: Int.self).desc() }
                            .select(\.image)
                            .fetchAll(db)
                    }
                    await send(.referencesLoaded(images))
                } catch: { error, _ in
                    logger.error("Loading a device's reference photos failed", error: error)
                }
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    private func keepAsSeparateMeter(_ state: inout State) -> Effect<Action> {
        state.isSaving = true
        let meterID = uuid()
        return .run { [database, dismiss, uuid, deviceID = state.device.id, name = state.separateMeterName] _ in
            try await database.write { db in try DeviceDetach.detach(deviceID, into: meterID, named: name, uuid: uuid, db) }
            logger.info("Kept a device as a separate meter", metadata: ["deviceID": "\(deviceID)", "meterID": "\(meterID)"])
            await dismiss()
        } catch: { error, send in
            logger.error("Keeping a device as a separate meter failed", error: error)
            await send(.saveFailed(error))
        }
    }
    private func save(_ state: inout State) -> Effect<Action> {
        state.isSaving = true
        let edit = Edit(state, newReferences: state.newPhotos.map { $0.reference(id: uuid(), deviceID: state.device.id) })
        let changesDisplayUnit = state.displayUnit != state.device.displayUnit
        return .run { [database, dismiss] _ in
            try await database.write { db in try edit.save(db) }
            if changesDisplayUnit {
                logger.info("Changed a device's display unit", metadata: ["deviceID": "\(edit.deviceID)", "displayUnit": "\(edit.displayUnit.rawValue)"])
            }
            await dismiss()
        } catch: { error, send in
            logger.error("Saving a device failed", error: error)
            await send(.saveFailed(error))
        }
    }

    /// What the sheet writes, applied in one transaction.
    private struct Edit: Sendable {
        let deviceID: MeterDevice.ID
        let serialNumber: String?
        let barcode: String?
        let integerDigits: Int
        let fractionDigits: Int
        let displayUnit: MeterDevice.DisplayUnit
        let installedAt: Date
        let removedAt: Date?
        let newReferences: [MeterReference]

        init(_ state: State, newReferences: [MeterReference]) {
            deviceID = state.device.id
            serialNumber = state.serialNumber.trimmed.nilIfEmpty
            barcode = state.barcode.trimmed.nilIfEmpty
            integerDigits = state.integerDigits
            fractionDigits = state.fractionDigits
            displayUnit = state.displayUnit
            installedAt = state.installedAt
            removedAt = state.removedAt
            self.newReferences = newReferences
        }

        func save(_ db: Database) throws {
            guard let stored = try MeterDevice.find(deviceID).fetchOne(db) else { return }
            try MeterDevice.find(deviceID).update {
                $0.serialNumber = #bind(serialNumber)
                $0.barcode = #bind(barcode)
                $0.integerDigits = integerDigits
                $0.fractionDigits = fractionDigits
            }
            .execute(db)
            do {
                try DisplayUnitChange.apply(displayUnit, to: deviceID, db)
            } catch DisplayUnitChange.Failure.valueTooLarge {
                throw ReadingTooLarge()
            }
            if !newReferences.isEmpty {
                try MeterReference.insert { newReferences }.execute(db)
            }
            // A removal moved later goes first, so an installation moved past the old removal fits.
            if let removedAt, let storedRemoval = stored.removedAt, removedAt > storedRemoval {
                try DeviceSwap.moveRemoval(of: deviceID, to: removedAt, db)
                try DeviceSwap.moveInstallation(of: deviceID, to: installedAt, db)
            } else {
                try DeviceSwap.moveInstallation(of: deviceID, to: installedAt, db)
                if let removedAt {
                    try DeviceSwap.moveRemoval(of: deviceID, to: removedAt, db)
                }
            }
        }
    }
}

extension AlertState {
    static var dateOutsideNeighbours: Self {
        AlertState {
            TextState("Date Not Possible", bundle: .module)
        } message: {
            TextState("The date has to lie between the meter replacements before and after it.", bundle: .module)
        }
    }

    static var saveDateFirst: Self {
        AlertState {
            TextState("Save the Date First", bundle: .module)
        } message: {
            TextState("A changed date moves readings between devices, and a changed display unit rescales this device's readings. Save the date change first, then change the display unit.", bundle: .module)
        }
    }
}

extension AlertState where Action == DeviceFeature.Action.Alert {
    static func changeDisplayUnit(to unit: MeterDevice.DisplayUnit, readings: Int) -> Self {
        AlertState {
            TextState("Change Display Unit to \(unit.symbol)?", bundle: .module)
        } actions: {
            ButtonState(role: .destructive, action: .changeDisplayUnitConfirmed) {
                TextState("Change Display Unit", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            TextState("\(readings) readings of this device keep their digits, so their values change by a factor of 1,000. Consumption and costs change with them. Check the meter's tariffs.", bundle: .module)
        }
    }

    static func keepAsSeparateMeter(name: String, meterName: String) -> Self {
        AlertState {
            TextState("Keep as Separate Meter?", bundle: .module)
        } actions: {
            ButtonState(action: .keepAsSeparateMeterConfirmed) {
                TextState("Keep as Separate Meter", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            TextState("“\(name)” is created with this device, its readings and photos. The tariffs stay with “\(meterName)”.", bundle: .module)
        }
    }
}

struct DeviceView: View {
    @Bindable var store: StoreOf<DeviceFeature>

    var body: some View {
        NavigationStack {
            Form {
                ReferencePhotoRows(
                    images: store.newPhotos.reversed().map(\.image) + store.referenceImages,
                    isProcessing: store.isProcessingPhoto,
                    isDisabled: store.isSaving
                ) { store.send(.photoSelected($0)) } onLoadFailed: { store.send(.photoLoadFailed($0)) }
                    .section
                DeviceFields(
                    serialNumber: $store.serialNumber,
                    barcode: $store.barcode,
                    integerDigits: $store.integerDigits,
                    fractionDigits: $store.fractionDigits,
                    displayUnit: store.showsDisplayUnit ? $store.displayUnit : nil,
                    serialNumberSuggestions: store.serialNumberSuggestions
                )
                .section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The serial number tells two meters of the same model apart in photos.", bundle: .module)
                        Text("A changed number corrects this device. If another meter hangs there now, record a meter replacement.", bundle: .module)
                    }
                }
                Section {
                    DatePicker(selection: $store.installedAt) {
                        Text("Installed On", bundle: .module)
                    }
                    if let removedAt = Binding($store.removedAt) {
                        DatePicker(selection: removedAt) {
                            Text("Removed On", bundle: .module)
                        }
                    }
                } footer: {
                    Text("Changing a date moves the readings and photos between the old and the new date to the device they now belong to.", bundle: .module)
                }
                if store.canKeepAsSeparateMeter {
                    Section {
                        Button {
                            store.send(.keepAsSeparateMeterButtonTapped)
                        } label: {
                            Text("Keep as Separate Meter", bundle: .module)
                        }
                    } footer: {
                        Text("If this was no replacement but another meter, the device gets a meter of its own with its readings and photos. The tariffs stay here.", bundle: .module)
                    }
                }
            }
            .navigationTitle(Text("Edit Device", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { store.send(.saveButtonTapped) } label: { Text("Save", bundle: .module) }
                        .disabled(!store.canSave)
                }
            }
            .alert($store.scope(state: \.alert, action: \.alert))
            .task { await store.send(.task).finish() }
        }
    }
}

#Preview(traits: .previewCatalog) {
    let device = MeterDevice(
        id: UUID(1),
        meterID: UUID(1),
        serialNumber: "1ESY1160123456",
        integerDigits: 6,
        fractionDigits: 1,
        installedAt: .now.addingTimeInterval(-86_400 * 400),
        removedAt: .now.addingTimeInterval(-86_400 * 30)
    )
    DeviceView(
        store: Store(
            initialState: DeviceFeature.State(device: device, meterName: "Electricity", canKeepAsSeparateMeter: true, showsDisplayUnit: true, readingCount: 0)
        ) { DeviceFeature() }
    )
}
