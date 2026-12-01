import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "MeterForm")

/// The sheet that adds a meter or edits a stored one, in the order of the model: the meter's name and
/// type, its device with reference photos, number and display, and its registers.
///
/// Adding takes each register's first reading. Editing changes the meter and its registers, deletes a
/// removed register's readings on save, and deletes the meter; a stored device changes in its own
/// sheet, so the form shows only its number. A meter without a device gets one here, as when adding.
@Reducer
public struct MeterFormFeature {
    @ObservableState
    public struct State: Equatable, Sendable {
        @Presents public var alert: AlertState<Action.Alert>?
        public var barcode = ""
        /// The unit the new device's display shows energy in; a meter counting liters saves kWh.
        public var displayUnit = MeterDevice.DisplayUnit.kilowattHour
        /// The stored meter this form edits; `nil` while it adds one.
        public var existing: Existing?
        /// The device's display: digits before and after the decimal mark, at first those of `kind`.
        public var fractionDigits = Meter.Kind.electricity.usualDigits.fraction
        public var integerDigits = Meter.Kind.electricity.usualDigits.integer
        public var isArchived = false
        public var isProcessingPhoto = false
        public var isSaving = false
        public var kind = Meter.Kind.electricity
        public var name = ""
        /// A photo picked for the device the form creates.
        public var photo: ReferencePhoto?
        /// The question whose oldest photo is loading after a tap.
        public var preparingSuggestion: InboxRequest.ReplacementCard.ID?
        public var registers: IdentifiedArrayOf<RegisterDraft>
        /// The question the form was filled from.
        public var selectedSuggestion: InboxRequest.ReplacementCard.ID?
        public var serialNumber = ""
        /// The review's questions about photos with another meter's number, while adding a meter.
        public var suggestions: [InboxRequest.ReplacementCard] = []
        public var suggestionPhotos: [InboxRequest.ReplacementCard.ID: Data] = [:]
        public var usesPhotoLocation = true

        public init(firstRegisterID: RegisterDraft.ID) {
            registers = [RegisterDraft(id: firstRegisterID)]
        }

        /// The form for a stored meter, or `nil` when the meter no longer exists.
        static func editing(_ meterID: Meter.ID, in db: Database) throws -> Self? {
            guard let meter = try Meter.find(meterID).fetchOne(db) else { return nil }
            let newest = MeterDevice.where { $0.meterID.eq(meterID) }.order { ($0.installedAt.desc(), $0.id.desc()) }
            let device = try MeterDevice.current(of: meterID, db) ?? newest.fetchOne(db)
            let registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
            var readingCounts: [Register.ID: Int] = [:]
            for register in registers {
                readingCounts[register.id] = try Reading.where { $0.registerID.eq(register.id) }.fetchCount(db)
            }

            var state = State(firstRegisterID: meterID)
            state.existing = Existing(
                meterID: meterID,
                deviceID: device?.id,
                kind: meter.kind,
                readingCounts: readingCounts,
                serialNumber: device?.serialNumber
            )
            state.integerDigits = meter.kind.usualDigits.integer
            state.fractionDigits = meter.kind.usualDigits.fraction
            state.isArchived = meter.isArchived
            state.kind = meter.kind
            state.name = meter.name
            state.registers = IdentifiedArray(uniqueElements: registers.map(RegisterDraft.init))
            return state
        }

        /// Fills the form with the meter the question's photos show: the type and display of the meter
        /// they look like, their number, and the oldest photo as the reference.
        mutating func apply(_ card: InboxRequest.ReplacementCard, _ processed: ProcessedPhoto) {
            selectedSuggestion = card.id
            kind = card.meter.kind
            integerDigits = card.device.integerDigits
            fractionDigits = card.device.fractionDigits
            displayUnit = card.device.displayUnit
            let numbers = card.serialNumber == nil ? card.numbers(on: processed) : []
            serialNumber = card.serialNumber ?? (numbers.count == 1 ? numbers[0] : "")
            barcode = processed.barcode ?? ""
            photo = processed.photo
        }

        /// Adding a meter, or editing one without a device: the form writes a new device and asks for
        /// its display.
        public var createsDevice: Bool { existing?.deviceID == nil }

        /// The picker for the display unit shows while the form creates a device for a meter counting Wh.
        public var showsDisplayUnit: Bool {
            createsDevice && kind.unit == .wattHour
        }

        /// The unit the first readings are typed in, as the new device's display shows them.
        var displayScale: DisplayScale {
            DisplayScale(kind.unit, displayUnit: displayUnit)
        }

        /// The new device's unit; a meter counting liters keeps the default, which its display ignores.
        var newDeviceDisplayUnit: MeterDevice.DisplayUnit {
            kind.unit == .wattHour ? displayUnit : .kilowattHour
        }

        /// Why saving is not possible, most fundamental first; empty when the form is valid.
        public var saveBlockers: [SaveBlocker] {
            @Dependency(\.locale) var locale
            var blockers: [SaveBlocker] = []
            if name.trimmed.isEmpty { blockers.append(.noMeterName) }
            for draft in registers where draft.name.trimmed.isEmpty {
                blockers.append(.noRegisterName(draft.id))
            }
            // Only adding asks for a Current Reading; an edit never reads the field.
            if existing == nil {
                blockers += registers.filter {
                    !$0.firstReading.trimmed.isEmpty
                        && ReadingValue.parse($0.firstReading, scale: displayScale, locale: locale) == nil
                }.map { .invalidCurrentReading($0.id) }
            }
            return blockers
        }

        /// The reasons the Device screen shows, whose Meter sections are out of sight: the most fundamental
        /// one per section. Empty for a valid form and for the busy states, which are no reason.
        public var deviceScreenReasons: [SaveBlocker] {
            let blockers = saveBlockers
            return [SaveBlocker.Section.meter, .registers].compactMap { section in
                blockers.first { $0.section == section }
            }
        }

        /// Saving, a photo being read and a suggestion being prepared disable the actions too, but are no reason to show.
        public var canSave: Bool {
            !isSaving && !isProcessingPhoto && preparingSuggestion == nil && saveBlockers.isEmpty
        }

        /// Every type while the meter has no readings; otherwise only the types counting in its
        /// unit, because the stored values would change their meaning.
        public var selectableKinds: [Meter.Kind] {
            guard let existing, existing.readingCounts.values.contains(where: { $0 > 0 }) else { return Meter.Kind.allCases }
            return Meter.Kind.allCases.filter { $0.unit == existing.kind.unit }
        }

        /// Lines of text in the reference photo that could be the serial number; the user picks.
        var serialNumberSuggestions: [String] {
            photo?.serialNumberSuggestions(besides: serialNumber) ?? []
        }
    }

    /// One reason saving is not possible. The case order is the precedence.
    public enum SaveBlocker: Hashable, Sendable {
        case noMeterName
        case noRegisterName(RegisterDraft.ID)
        /// Only while adding, when the Current Reading is asked for.
        case invalidCurrentReading(RegisterDraft.ID)
    }

    /// The stored rows of an edited meter that the form compares its drafts against.
    public struct Existing: Equatable, Sendable {
        public var meterID: Meter.ID
        /// The device without `removedAt`, else the newest; `nil` for a meter without any device.
        public var deviceID: MeterDevice.ID?
        /// The type as stored, whose unit the stored readings count in.
        public var kind: Meter.Kind
        /// Readings per stored register; a draft missing here is a register added in this form.
        public var readingCounts: [Register.ID: Int]
        /// The device's number, which the form shows and its own sheet changes.
        public var serialNumber: String?
    }

    public struct RegisterDraft: Equatable, Identifiable, Sendable {
        public let id: UUID
        public var firstReading = ""
        public var name = ""

        public init(id: UUID) {
            self.id = id
        }

        init(_ register: Register) {
            id = register.id
            name = register.name
        }
    }

    /// The picked photo, prepared for `MeterReference`.
    public struct ReferencePhoto: Equatable, Sendable {
        /// From the photo's EXIF data; `nil` when it has none.
        public var capturedAt: Date?
        public var detectedTexts: [String]
        public var featurePrint: FeaturePrint
        public var image: Data
        public var location: GeoCoordinate?

        /// Lines of text that could be a serial number, other than the one entered already.
        func serialNumberSuggestions(besides entered: String) -> [String] {
            var seen: Set<String> = []
            return detectedTexts.filter { text in
                text.count >= 5 && text.contains(where: \.isNumber) && text != entered && seen.insert(text).inserted
            }
        }
    }

    public enum Action: BindableAction {
        case addRegisterButtonTapped
        case alert(PresentationAction<Alert>)
        case archiveButtonTapped
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case delegate(Delegate)
        case deleteButtonTapped
        case deleteFailed(any Error)
        case photoLoadFailed(any Error)
        case photoProcessed(Result<ProcessedPhoto, any Error>)
        case photoSelected(Data)
        case removeRegisterButtonTapped(RegisterDraft.ID)
        case saveButtonTapped
        case saveFailed(any Error)
        case suggestionFailed(any Error)
        case suggestionPhotoLoaded(InboxRequest.ReplacementCard.ID, Data)
        case suggestionPrepared(InboxRequest.ReplacementCard, ProcessedPhoto)
        case suggestionsLoaded([InboxRequest.ReplacementCard])
        case suggestionTapped(InboxRequest.ReplacementCard.ID)
        case task

        @CasePathable
        public enum Alert: Equatable, Sendable {
            case deleteConfirmed
            case removeRegisterConfirmed(RegisterDraft.ID)
        }

        @CasePathable
        public enum Delegate: Equatable, Sendable {
            /// The meter is gone, so the detail behind the form closes too.
            case meterDeleted
        }
    }

    public struct ProcessedPhoto: Equatable, Sendable {
        public var barcode: String?
        public var photo: ReferencePhoto
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.locale) var locale
    @Dependency(\.date.now) var now
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(MeterRecognizer.self) var recognizer
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
            .onChange(of: \.kind) { oldKind, newKind in
                Reduce { state, _ in
                    guard state.selectableKinds.contains(newKind) else {
                        state.kind = oldKind
                        return .none
                    }
                    // Digits the user already changed stay; untouched ones of a new device follow the new type.
                    if state.createsDevice, state.hasDigits(of: oldKind) {
                        state.integerDigits = newKind.usualDigits.integer
                        state.fractionDigits = newKind.usualDigits.fraction
                    }
                    return .none
                }
            }
        Reduce { state, action in
            switch action {
            case .addRegisterButtonTapped:
                state.registers.append(RegisterDraft(id: uuid()))
                return .none

            case .alert(.presented(.deleteConfirmed)):
                guard let meterID = state.existing?.meterID else { return .none }
                state.isSaving = true
                return .run { [database] send in
                    // Devices, registers, readings, references and candidates go with it (`ON DELETE CASCADE`).
                    try await database.write { db in
                        try Meter.find(meterID).delete().execute(db)
                    }
                    await send(.delegate(.meterDeleted))
                } catch: { error, send in
                    logger.error("Deleting a meter failed", error: error)
                    await send(.deleteFailed(error))
                }

            case let .alert(.presented(.removeRegisterConfirmed(id))):
                state.registers.remove(id: id)
                return .none

            case .alert, .binding, .delegate:
                return .none

            // Saves the form's other changes too, so archiving never discards what was typed.
            case .archiveButtonTapped:
                guard state.existing != nil, state.canSave else { return .none }
                state.isArchived.toggle()
                return save(&state)

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .deleteButtonTapped:
                guard let existing = state.existing else { return .none }
                state.alert = .deleteMeter(name: state.name, readings: existing.readingCounts.values.reduce(0, +))
                return .none

            case let .deleteFailed(error):
                state.isSaving = false
                state.alert = .deletingFailed(error)
                return .none

            case let .photoLoadFailed(error), let .photoProcessed(.failure(error)):
                state.isProcessingPhoto = false
                state.alert = .photoUnreadable(error)
                return .none

            case let .photoProcessed(.success(processed)):
                state.isProcessingPhoto = false
                state.photo = processed.photo
                if state.barcode.isEmpty, let barcode = processed.barcode {
                    state.barcode = barcode
                }
                return .none

            case let .photoSelected(data):
                state.isProcessingPhoto = true
                return .run { [recognizer] send in
                    await send(.photoProcessed(Result { try await Self.process(data, recognizer: recognizer) }))
                }

            case let .removeRegisterButtonTapped(id):
                guard state.registers.count > 1 else { return .none }
                if let readings = state.existing?.readingCounts[id], readings > 0 {
                    state.alert = .removeRegister(id, name: state.registers[id: id]?.name ?? "", readings: readings)
                    return .none
                }
                state.registers.remove(id: id)
                return .none

            case .saveButtonTapped:
                guard state.canSave else { return .none }
                return save(&state)

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = .savingFailed(error)
                return .none

            case let .suggestionFailed(error):
                state.preparingSuggestion = nil
                logger.error("Reading a found meter's photo failed", error: error)
                state.alert = .photoUnreadable(error)
                return .none

            case let .suggestionPhotoLoaded(id, data):
                state.suggestionPhotos[id] = data
                return .none

            case let .suggestionPrepared(card, processed):
                state.preparingSuggestion = nil
                state.apply(card, processed)
                return .none

            case let .suggestionsLoaded(cards):
                state.suggestions = cards
                return .none

            case let .suggestionTapped(id):
                // A photo being read or a save running would race the question's photo.
                guard
                    state.preparingSuggestion == nil, !state.isProcessingPhoto, !state.isSaving,
                    let card = state.suggestions.first(where: { $0.id == id })
                else { return .none }
                state.preparingSuggestion = id
                return .run { [photoLibrary, recognizer] send in
                    await send(.suggestionPrepared(card, try await card.referencePhoto(photoLibrary: photoLibrary, recognizer: recognizer)))
                } catch: { error, send in
                    await send(.suggestionFailed(error))
                }

            case .task:
                // An edited meter has its number; the questions are about a meter still to add.
                guard state.existing == nil else { return .none }
                return .run { [database, photoLibrary] send in
                    let cards = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
                    await send(.suggestionsLoaded(cards))
                    await InboxRequest.ReplacementCard.loadThumbnails(of: cards, photoLibrary: photoLibrary) { await send(.suggestionPhotoLoaded($0, $1)) }
                } catch: { error, _ in
                    logger.error("Loading the meters found on photos failed", error: error)
                }
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    private func save(_ state: inout State) -> Effect<Action> {
        state.isSaving = true
        let write = state.existing.map { update(from: state, existing: $0) } ?? insert(from: state)
        let entersReadings = state.existing == nil
            && state.registers.contains { ReadingValue.parse($0.firstReading, scale: state.displayScale, locale: locale) != nil }
        return .run { [database, dismiss] _ in
            try await database.write(write)
            if entersReadings { await ReviewPrompt.readingsEntered() }
            await dismiss()
        } catch: { error, send in
            await send(.saveFailed(error))
        }
    }

    private func insert(from state: State) -> @Sendable (Database) throws -> Void {
        let location = state.usesPhotoLocation ? state.photo?.location : nil
        let meter = Meter(
            id: uuid(),
            name: state.name.trimmed,
            kind: state.kind,
            latitude: location?.latitude,
            longitude: location?.longitude
        )
        let device = MeterDevice(
            id: uuid(),
            meterID: meter.id,
            serialNumber: state.serialNumber.trimmed.nilIfEmpty,
            barcode: state.barcode.trimmed.nilIfEmpty,
            integerDigits: state.integerDigits,
            fractionDigits: state.fractionDigits,
            installedAt: now,
            displayUnit: state.newDeviceDisplayUnit
        )
        let registers = state.registers.map { draft in
            Register(id: draft.id, meterID: meter.id, name: draft.name.trimmed, unit: state.kind.unit)
        }
        let readings = state.registers.compactMap { draft in
            ReadingValue.parse(draft.firstReading, scale: state.displayScale, locale: locale).map { value in
                Reading(id: uuid(), registerID: draft.id, deviceID: device.id, value: value, readAt: now, source: .manual)
            }
        }
        let newReference = state.photo.map { $0.reference(id: uuid(), deviceID: device.id) }
        return { db in
            try Meter.insert { meter }.execute(db)
            try MeterDevice.insert { device }.execute(db)
            try Register.insert { registers }.execute(db)
            if !readings.isEmpty {
                try Reading.insert { readings }.execute(db)
            }
            if let newReference {
                try MeterReference.insert { newReference }.execute(db)
            }
        }
    }

    private func update(from state: State, existing: Existing) -> @Sendable (Database) throws -> Void {
        let meterID = existing.meterID
        let name = state.name.trimmed
        let kind = state.kind
        let isArchived = state.isArchived
        let location = state.usesPhotoLocation ? state.photo?.location : nil
        // A stored device changes in its own sheet; only a meter without one gets one here.
        let newDevice = state.createsDevice
            ? MeterDevice(
                id: uuid(),
                meterID: meterID,
                serialNumber: state.serialNumber.trimmed.nilIfEmpty,
                barcode: state.barcode.trimmed.nilIfEmpty,
                integerDigits: state.integerDigits,
                fractionDigits: state.fractionDigits,
                installedAt: now,
                displayUnit: state.newDeviceDisplayUnit
            )
            : nil
        let registers = state.registers.map { draft in
            Register(id: draft.id, meterID: meterID, name: draft.name.trimmed, unit: kind.unit)
        }
        let removedRegisterIDs = existing.readingCounts.keys.filter { state.registers[id: $0] == nil }
        let newReference = newDevice.flatMap { device in state.photo.map { $0.reference(id: uuid(), deviceID: device.id) } }
        return { db in
            try Meter.find(meterID).update {
                $0.name = name
                $0.kind = kind
                $0.isArchived = isArchived
                if let location {
                    $0.latitude = Optional(location.latitude)
                    $0.longitude = Optional(location.longitude)
                }
            }
            .execute(db)
            if let newDevice {
                try MeterDevice.insert { newDevice }.execute(db)
            }
            // Readings of a removed register go with it (`ON DELETE CASCADE`).
            try Register.where { $0.id.in(removedRegisterIDs) }.delete().execute(db)
            try Register.upsert { registers }.execute(db)
            if let newReference {
                try MeterReference.insert { newReference }.execute(db)
            }
        }
    }

    /// Stores a downscaled copy and prints that copy at the scan's print size, so a print recomputed
    /// later from the stored image after an OS update compares like with like (ADR-004). Text is
    /// read from the original, where a serial number's small digits are still legible.
    static func process(_ data: Data, recognizer: MeterRecognizer) async throws -> ProcessedPhoto {
        let image = try ReferenceImage.downscaled(data, maxPixelSize: 1_024)
        let featurePrint = try await recognizer.featurePrint(ReferenceImage.featurePrintImage(image))
        let texts = try await recognizer.text(data)
        let barcodes = try await recognizer.barcodes(data)
        return ProcessedPhoto(
            barcode: barcodes.first?.payload,
            photo: ReferencePhoto(
                capturedAt: ReferenceImage.captureDate(in: data),
                detectedTexts: texts.map(\.string),
                featurePrint: featurePrint,
                image: image,
                location: ReferenceImage.location(in: data)
            )
        )
    }
}

extension AlertState {
    static func photoUnreadable(_ error: any Error) -> Self {
        AlertState {
            TextState("The photo could not be read", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }

    static func savingFailed(_ error: any Error) -> Self {
        AlertState {
            TextState("Saving failed", bundle: .module)
        } message: {
            TextState(error.localizedDescription)
        }
    }
}

extension AlertState where Action == MeterFormFeature.Action.Alert {
    static func deleteMeter(name: String, readings: Int) -> Self {
        AlertState {
            TextState("Delete “\(name)”?", bundle: .module)
        } actions: {
            ButtonState(role: .destructive, action: .deleteConfirmed) {
                TextState("Delete Meter", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            TextState("\(readings) readings are deleted with the meter.", bundle: .module)
        }
    }

    static func removeRegister(_ id: MeterFormFeature.RegisterDraft.ID, name: String, readings: Int) -> Self {
        AlertState {
            TextState("Remove “\(name)”?", bundle: .module)
        } actions: {
            ButtonState(role: .destructive, action: .removeRegisterConfirmed(id)) {
                TextState("Remove Register", bundle: .module)
            }
            ButtonState(role: .cancel) {
                TextState("Cancel", bundle: .module)
            }
        } message: {
            TextState("\(readings) readings of this register are deleted when you save.", bundle: .module)
        }
    }
}

extension MeterFormFeature.ReferencePhoto {
    func reference(id: MeterReference.ID, deviceID: MeterDevice.ID) -> MeterReference {
        MeterReference(
            id: id,
            deviceID: deviceID,
            image: image,
            featurePrint: featurePrint.data,
            visionRevision: featurePrint.revision,
            capturedAt: capturedAt
        )
    }
}

extension MeterFormFeature.State {
    func hasDigits(of kind: Meter.Kind) -> Bool {
        integerDigits == kind.usualDigits.integer && fractionDigits == kind.usualDigits.fraction
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct MeterFormView: View {
    @Bindable var store: StoreOf<MeterFormFeature>

    var body: some View {
        NavigationStack {
            Form {
                if !store.suggestions.isEmpty {
                    FoundMetersSection(
                        cards: store.suggestions,
                        photos: store.suggestionPhotos,
                        selected: store.selectedSuggestion,
                        preparing: store.preparingSuggestion,
                        isDisabled: store.preparingSuggestion != nil || store.isProcessingPhoto || store.isSaving,
                        showsMeter: true
                    ) { id in
                        store.send(.suggestionTapped(id))
                    } footer: {
                        Text("A tap fills in the type, number, digits and photo.", bundle: .module)
                    }
                }
                meterSection
                registersSection
                if store.createsDevice {
                    // The device's fields are rarely typed: a found photo fills them, so they wait one tap away.
                    Section {
                        NavigationLink {
                            deviceForm
                        } label: {
                            LabeledContent {
                                if store.serialNumber.trimmed.isEmpty {
                                    Text("Photo, number, digits", bundle: .module)
                                } else {
                                    Text(store.serialNumber).monospaced()
                                }
                            } label: {
                                Text("Device", bundle: .module)
                            }
                        }
                    }
                } else {
                    storedDeviceSection
                }
                if store.existing != nil {
                    Section {
                        Button {
                            store.send(.archiveButtonTapped)
                        } label: {
                            store.isArchived ? Text("Unarchive Meter", bundle: .module) : Text("Archive Meter", bundle: .module)
                        }
                        .disabled(!store.canSave)
                        Button(role: .destructive) {
                            store.send(.deleteButtonTapped)
                        } label: {
                            Text("Delete Meter", bundle: .module)
                        }
                        .disabled(store.isSaving)
                    }
                }
            }
            .navigationTitle(store.existing == nil ? Text("Add Meter", bundle: .module) : Text("Edit Meter", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Cancelling a running delete would drop the delegate that closes the detail.
                    Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                        .disabled(store.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) { saveButton }
            }
            .alert($store.scope(state: \.alert, action: \.alert))
            .task { await store.send(.task).finish() }
        }
    }

    private var saveButton: some View {
        Button { store.send(.saveButtonTapped) } label: {
            store.existing == nil ? Text("Add", bundle: .module) : Text("Save", bundle: .module)
        }
        .disabled(!store.canSave)
    }

    @ViewBuilder private var meterSection: some View {
        let blockers = store.saveBlockers
        Section {
            LabeledContent {
                TextField(text: $store.name, prompt: Text("Basement electricity", bundle: .module)) {
                    Text("Name", bundle: .module)
                }
                .multilineTextAlignment(.trailing)
                .blockerTint(blockers.first { $0 == .noMeterName }?.reason)
                // UI automation finds the form's fields by identifier, not by their localized texts.
                .accessibilityIdentifier("meterName")
            } label: {
                Text("Name", bundle: .module)
            }
            Picker(selection: $store.kind) {
                ForEach(store.selectableKinds, id: \.self) { kind in
                    Label { Text(kind.name, bundle: .module) } icon: { Image(systemName: kind.systemImage) }
                        .tag(kind)
                }
            } label: {
                Text("Type", bundle: .module)
            }
        } header: {
            Text("Meter", bundle: .module)
        } footer: {
            // No reserved line: this footer is empty when the form is fine, and the spec asks for the reservation in Registers only.
            VStack(alignment: .leading, spacing: 4) {
                if let reason = blockers.first(where: { $0.section == .meter })?.reason {
                    Label {
                        reason
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                }
                if store.selectableKinds.count < Meter.Kind.allCases.count {
                    Text("The meter has readings, so only types with the same unit are offered.", bundle: .module)
                }
            }
        }
    }

    /// One row per register, its name and, while adding, its current reading side by side.
    @ViewBuilder private var registersSection: some View {
        let blockers = store.saveBlockers
        Section {
            ForEach($store.registers) { $draft in
                RegisterDraftRow(
                    draft: $draft,
                    scale: store.displayScale,
                    asksForFirstReading: store.existing == nil,
                    blocker: blockers.first { $0.registerID == draft.id }
                )
            }
            // A closure, not `removeRegisters` itself: the bare method in this ternary fails Swift 6 type checking.
            .onDelete(perform: store.registers.count > 1 ? { removeRegisters(at: $0) } : nil)
            Button {
                store.send(.addRegisterButtonTapped)
            } label: {
                Label { Text("Add Register", bundle: .module) } icon: { Image(systemName: "plus") }
            }
        } header: {
            Text("Registers", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                BlockerReasonLabel(reason: blockers.first { $0.section == .registers }?.reason)
                Text("A meter with day and night tariff has two registers, HT and NT. Swipe a register to remove it.", bundle: .module)
            }
        }
    }

    private func removeRegisters(at offsets: IndexSet) {
        for id in offsets.map({ store.registers[$0].id }) {
            store.send(.removeRegisterButtonTapped(id))
        }
    }

    /// The device the form creates: reference photo, number, barcode and display.
    private var deviceForm: some View {
        Form {
            ReferencePhotoRows(
                images: store.photo.map { [$0.image] } ?? [],
                isProcessing: store.isProcessingPhoto,
                isDisabled: store.preparingSuggestion != nil,
                usesPhotoLocation: store.photo?.location == nil ? nil : $store.usesPhotoLocation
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
                Text("The serial number tells two meters of the same model apart in photos.", bundle: .module)
            }
            let reasons = store.deviceScreenReasons
            if !reasons.isEmpty {
                Section {
                    ForEach(reasons, id: \.self) { reason in
                        Label {
                            reason.reason
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .foregroundStyle(.orange)
                    }
                }
            }
        }
        .navigationTitle(Text("Device", bundle: .module))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { saveButton }
        }
    }

    /// The stored device's number only: the device has a sheet of its own in the meter's details.
    private var storedDeviceSection: some View {
        Section {
            LabeledContent {
                SerialNumberText(serialNumber: store.existing?.serialNumber)
            } label: {
                Text("Serial Number", bundle: .module)
            }
        } header: {
            Text("Device", bundle: .module)
        } footer: {
            Text("To change the serial number, digits or reference photos, tap the device in the meter's details.", bundle: .module)
        }
    }
}

/// One register of the form: its name and, while adding, its current reading.
private struct RegisterDraftRow: View {
    @Binding var draft: MeterFormFeature.RegisterDraft
    let scale: DisplayScale
    let asksForFirstReading: Bool
    let blocker: MeterFormFeature.SaveBlocker?

    var body: some View {
        HStack(spacing: 12) {
            TextField(text: $draft.name, prompt: Text("HT, NT or Total", bundle: .module)) {
                Text("Register Name", bundle: .module)
            }
            .blockerTint(blocker.flatMap { $0.field == .registerName ? $0.reason : nil })
            .accessibilityIdentifier("registerName")
            if asksForFirstReading {
                TextField(text: $draft.firstReading, prompt: Text("Current Reading", bundle: .module)) {
                    Text("Current Reading", bundle: .module)
                }
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .blockerTint(blocker.flatMap { $0.field == .currentReading ? $0.reason : nil })
                #if os(iOS)
                    .keyboardType(.decimalPad)
                #endif
                .accessibilityIdentifier("firstReading")
                Text(scale.symbol)
                    .foregroundStyle(.secondary)
            }
        }
        // A row of text fields has no leading text; the separator would start at the unit.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }
}

#Preview(traits: .previewCatalog) {
    MeterFormView(store: Store(initialState: MeterFormFeature.State(firstRegisterID: UUID())) { MeterFormFeature() })
}

extension MeterFormFeature.SaveBlocker {
    enum Section: Hashable { case meter, registers }
    enum Field { case meterName, registerName, currentReading }

    var section: Section { field == .meterName ? .meter : .registers }

    var field: Field {
        switch self {
        case .noMeterName: return .meterName
        case .noRegisterName: return .registerName
        case .invalidCurrentReading: return .currentReading
        }
    }

    var registerID: MeterFormFeature.RegisterDraft.ID? {
        switch self {
        case .noMeterName: return nil
        case let .noRegisterName(id), let .invalidCurrentReading(id): return id
        }
    }

    var reason: Text {
        switch self {
        case .noMeterName: return Text("Enter a name for the Meter, e.g. Basement electricity.", bundle: .module)
        case .noRegisterName: return Text("Enter a name for the Register, e.g. HT, NT or Total.", bundle: .module)
        case .invalidCurrentReading: return Text("Enter a valid reading.", bundle: .module)
        }
    }
}
