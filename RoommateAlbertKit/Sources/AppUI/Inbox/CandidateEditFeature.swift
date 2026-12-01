import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "RecognitionFeedback")

/// Every meter with the device it had when the photo was taken, that device's registers and the
/// meter's readings: the choices when a suggestion is corrected.
public struct MeterChoicesRequest: FetchKeyRequest {
    public struct MeterChoice: Equatable, Identifiable, Sendable {
        public var meter: Meter
        public var device: MeterDevice?
        public var registers: [Register]
        public var readings: [Reading]

        public var id: Meter.ID { meter.id }

        /// The unit the device's display shows.
        var displayScale: DisplayScale {
            DisplayScale(of: device, for: registers)
        }
    }

    /// When the photo was taken; a photo from before a swap belongs to the old device.
    public let capturedAt: Date

    public init(capturedAt: Date) {
        self.capturedAt = capturedAt
    }

    public func fetch(_ db: Database) throws -> [MeterChoice] {
        let devices = MeterDevice.installed(at: capturedAt, among: try MeterDevice.fetchAll(db))
        let registers = try Register.order(by: \.name).fetchAll(db)
        let readings = try Reading.fetchAll(db)
        let readingsByRegister = Dictionary(grouping: readings, by: \.registerID)
        return try Meter.order(by: \.name).fetchAll(db).map { meter in
            let device = devices.first { $0.meterID == meter.id }
            let meterRegisters = device.map { Register.shown(by: $0, registers: registers, readings: readings) }
                ?? registers.filter { $0.meterID == meter.id }
            return MeterChoice(
                meter: meter,
                device: device,
                registers: meterRegisters,
                readings: meterRegisters.flatMap { readingsByRegister[$0.id] ?? [] }
            )
        }
    }
}

/// "Correct" on a suggestion: another meter, another register or a corrected value, then confirm.
@Reducer
public struct CandidateEditFeature {
    @Reducer
    public enum Destination {
        case alert(AlertState<Never>)
        /// The open mail composer, with the report and the photo it attaches.
        @ReducerCaseIgnored
        case mail(SupportMail)
        /// The same files in the share sheet, when this device has no mail account.
        @ReducerCaseIgnored
        case share(SharedFiles)
    }

    @ObservableState
    public struct State: Equatable {
        public let candidate: PhotoCandidate
        @Fetch public var choices: [MeterChoicesRequest.MeterChoice]
        @Presents public var destination: Destination.State?
        public var isPreparingFeedback = false
        public var isSaving = false
        public var meterID: Meter.ID?
        public var photo: Data?
        /// What the scan proposed, kept apart from `meterID`, which the user may change.
        public let proposedDevice: MeterDevice?
        public let proposedMeter: Meter?
        public var values: IdentifiedArrayOf<EditedValue>

        public init(card: InboxRequest.CandidateCard, photo: Data?) {
            @Dependency(\.locale) var locale
            candidate = card.candidate
            _choices = Fetch(wrappedValue: [], MeterChoicesRequest(capturedAt: card.candidate.capturedAt))
            proposedDevice = card.device
            proposedMeter = card.meter
            meterID = card.meter?.id
            self.photo = photo
            // The field starts with what the scan read, so a misread digit is fixed in place, not retyped.
            // A value without a Register gets the meter's only one, as a change of meter gives it.
            let onlyRegisterID = card.registers.count == 1 ? card.registers.first?.id : nil
            var values = card.values.enumerated().map { index, proposed in
                let suggestion = ReadingValue.text(proposed.value, scale: card.displayScale, locale: locale)
                return EditedValue(
                    id: index,
                    registerCode: proposed.registerCode,
                    registerID: proposed.register?.id ?? onlyRegisterID,
                    suggestion: suggestion,
                    text: suggestion
                )
            }
            if values.isEmpty {
                values = [EditedValue(id: 0, registerID: onlyRegisterID)]
            }
            self.values = IdentifiedArray(uniqueElements: values)
        }

        /// The report needs the photo; the user may report a misread before typing the correction.
        public var showsRecognitionFeedback: Bool { photo != nil }

        var selectedChoice: MeterChoicesRequest.MeterChoice? { choices.first { $0.id == meterID } }

        /// One Register and one value leave nothing to choose; two values compete for it, so the pickers stay.
        /// Shown again while the value lacks that Register, so the user can still pick it.
        var showsRegisterPicker: Bool {
            guard values.count == 1, let registers = selectedChoice?.registers, registers.count == 1 else { return true }
            return values.first?.registerID != registers.first?.id
        }

        /// A photo with several values needs each told apart; the last one cannot go.
        var showsRemoveValue: Bool { values.count > 1 }

        /// The heading of a value's section; `nil` with a single value, which needs none.
        func header(for id: EditedValue.ID) -> ValueHeader? {
            guard values.count > 1, let index = values.index(id: id) else { return nil }
            if let code = values[index].registerCode { return .registerCode(code) }
            return .position(index + 1)
        }

        /// Why Confirm is disabled, most fundamental first; empty when the suggestion can be confirmed.
        var confirmBlockers: [ConfirmBlocker] {
            @Dependency(\.locale) var locale
            guard let choice = selectedChoice else { return [.noMeter] }
            let meterBlockers: [ConfirmBlocker] = choice.device == nil ? [.noDevice] : []
            var missing: [ConfirmBlocker] = []
            var duplicates: [ConfirmBlocker] = []
            var invalid: [ConfirmBlocker] = []
            var usedRegisterIDs: Set<Register.ID> = []
            for edited in values {
                // A Register of another meter counts as missing: the picker cannot show it, so the user could not see it.
                if let registerID = edited.registerID, choice.registers.contains(where: { $0.id == registerID }) {
                    if !usedRegisterIDs.insert(registerID).inserted {
                        duplicates.append(.duplicateRegister(edited.id))
                    }
                } else {
                    missing.append(.noRegister(edited.id))
                }
                if ReadingValue.parse(edited.text, scale: choice.displayScale, locale: locale) == nil {
                    invalid.append(.invalidReading(edited.id))
                }
            }
            return meterBlockers + missing + duplicates + invalid
        }

        /// The reason shown in a value's section: its most fundamental blocker.
        func confirmBlocker(for id: EditedValue.ID) -> ConfirmBlocker? {
            confirmBlockers.first { $0.valueID == id }
        }

        /// The reason shown in the meter section.
        var meterConfirmBlocker: ConfirmBlocker? {
            confirmBlockers.first { $0.valueID == nil }
        }

        /// Saving in progress disables Confirm too, but is no reason to show.
        var canSave: Bool {
            !isSaving && confirmBlockers.isEmpty
        }

        /// Shown, never enforced: the photo is the evidence, and the user has looked at it.
        ///
        /// Judges the suggestion while the reading is still empty, so a doubtful one shows before it is taken.
        func plausibility(of edited: EditedValue) -> Plausibility? {
            @Dependency(\.locale) var locale
            let text = edited.text.isEmpty ? edited.suggestion ?? "" : edited.text
            guard
                let choice = selectedChoice,
                let device = choice.device,
                let registerID = edited.registerID,
                let value = ReadingValue.parse(text, scale: choice.displayScale, locale: locale)
            else { return nil }
            return Plausibility.check(
                value: value,
                readAt: candidate.capturedAt,
                deviceID: device.id,
                history: choice.readings.filter { $0.registerID == registerID }
            )
        }
    }

    public struct EditedValue: Equatable, Identifiable, Sendable {
        public let id: Int
        /// The Register Code the photo showed next to the value, e.g. 1.8.0.
        public var registerCode: String?
        public var registerID: Register.ID?
        /// What the scan read, as the reading field would show it; `nil` when it read nothing.
        public var suggestion: String?
        public var text = ""
    }

    /// How a value's section is headed when the photo has several.
    public enum ValueHeader: Equatable, Sendable {
        case registerCode(String)
        /// One-based position among the remaining values.
        case position(Int)
    }

    /// One reason Confirm is disabled. The case order is the precedence: per section only the first shows.
    public enum ConfirmBlocker: Equatable, Sendable {
        /// No meter chosen; hides the reasons of the values, which depend on the meter.
        case noMeter
        /// The chosen meter had no device installed on the day of the photo.
        case noDevice
        /// A value without a Register of the chosen meter.
        case noRegister(EditedValue.ID)
        /// A value whose Register an earlier value already uses.
        case duplicateRegister(EditedValue.ID)
        /// An empty or unreadable reading.
        case invalidReading(EditedValue.ID)

        /// The field a blocker tints orange.
        public enum Field: Equatable, Sendable {
            case meter
            case register
            case reading
        }

        /// The value whose section shows it; `nil` for the meter section.
        var valueID: EditedValue.ID? {
            switch self {
            case .noMeter, .noDevice: return nil
            case let .noRegister(id), let .duplicateRegister(id), let .invalidReading(id): return id
            }
        }

        var field: Field {
            switch self {
            case .noMeter, .noDevice: return .meter
            case .noRegister, .duplicateRegister: return .register
            case .invalidReading: return .reading
            }
        }
    }

    public enum Action: BindableAction {
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case delegate(Delegate)
        case destination(PresentationAction<Destination.Action>)
        case feedbackFailed(any Error)
        case feedbackFilesSaved(SharedFiles)
        case feedbackMailReady(SupportMail)
        case mailComposerFinished(failure: (any Error)?)
        case removeValueButtonTapped(EditedValue.ID)
        case reportRecognitionErrorButtonTapped
        case saveButtonTapped
        case saveFailed(any Error)
        case shareSheetDismissed
        case suggestionTapped(EditedValue.ID)

        @CasePathable
        public enum Delegate {
            case confirmed(CandidateConfirmation)
        }
    }

    @Dependency(\.dismiss) var dismiss
    @Dependency(\.locale) var locale
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(SupportClient.self) var support
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        BindingReducer()
            .onChange(of: \.meterID) { _, _ in
                Reduce { state, _ in
                    let registers = state.selectedChoice?.registers ?? []
                    for id in state.values.ids where !registers.contains(where: { $0.id == state.values[id: id]?.registerID }) {
                        state.values[id: id]?.registerID = registers.count == 1 ? registers.first?.id : nil
                    }
                    return .none
                }
            }
        Reduce { state, action in
            switch action {
            case .binding, .delegate, .destination:
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case .saveButtonTapped:
                guard state.canSave, let choice = state.selectedChoice, let device = choice.device else { return .none }
                state.isSaving = true
                let candidate = state.candidate
                let readings = state.values.compactMap { edited in
                    edited.registerID.flatMap { registerID in
                        ReadingValue.parse(edited.text, scale: choice.displayScale, locale: locale).map { value in
                            Reading(
                                id: uuid(),
                                registerID: registerID,
                                deviceID: device.id,
                                value: value,
                                readAt: candidate.capturedAt,
                                source: .photo,
                                photoCloudIdentifier: candidate.photoCloudIdentifier
                            )
                        }
                    }
                }
                let confirmation = CandidateConfirmation(candidate: candidate, deviceID: device.id, readings: readings, referenceID: uuid())
                return .run { [dismiss] send in
                    try await confirmation.save()
                    // The parent adds the reference photo: this sheet's effects end with it.
                    await send(.delegate(.confirmed(confirmation)))
                    await dismiss()
                } catch: { error, send in
                    await send(.saveFailed(error))
                }

            case let .feedbackFailed(error):
                state.isPreparingFeedback = false
                state.destination = .alert(.supportReportFailed(error))
                return .none

            case let .feedbackFilesSaved(files):
                state.isPreparingFeedback = false
                state.destination = .share(files)
                return .none

            case let .feedbackMailReady(mail):
                state.isPreparingFeedback = false
                state.destination = .mail(mail)
                return .none

            case let .mailComposerFinished(failure):
                state.destination = failure.map { .alert(.supportMailFailed($0)) }
                return .none

            case let .removeValueButtonTapped(id):
                guard state.showsRemoveValue else { return .none }
                state.values.remove(id: id)
                return .none

            case .reportRecognitionErrorButtonTapped:
                guard !state.isPreparingFeedback, state.showsRecognitionFeedback else { return .none }
                state.isPreparingFeedback = true
                // Before the report is built, so the line is part of it.
                logger.info("Reporting a recognition error", metadata: RecognitionFeedback.metadata(for: state))
                let cloudIdentifier = state.candidate.photoCloudIdentifier
                let fileName = RecognitionFeedback.photoFileName(capturedAt: state.candidate.capturedAt)
                return .run { [photoLibrary, support] send in
                    guard let localIdentifier = try await photoLibrary.localIdentifier(cloudIdentifier) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    // The size the scan read, not the sheet's 900 px preview.
                    let photo = try RecognitionFeedback.strippedPhoto(
                        try await photoLibrary.image(localIdentifier, ReadingPhoto.maxPixelSize)
                    )
                    let report = try await support.report()
                    let attachments = [report, SupportReport(data: photo, mimeType: "image/jpeg", fileName: fileName)]
                    guard await support.canSendMail() else {
                        // Fixed names in the temporary folder: the next report replaces these.
                        let urls = try attachments.map { attachment in
                            let url = URL.temporaryDirectory.appending(path: attachment.fileName)
                            try attachment.data.write(to: url)
                            return url
                        }
                        await send(.feedbackFilesSaved(SharedFiles(urls: urls)))
                        return
                    }
                    await send(.feedbackMailReady(SupportMail(attachments: attachments)))
                } catch: { error, send in
                    await send(.feedbackFailed(error))
                }

            case let .saveFailed(error):
                state.isSaving = false
                state.destination = .alert(.savingFailed(error))
                return .none

            case .shareSheetDismissed:
                state.destination = nil
                return .none

            case let .suggestionTapped(id):
                guard let suggestion = state.values[id: id]?.suggestion else { return .none }
                state.values[id: id]?.text = suggestion
                return .none
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }
}

extension CandidateEditFeature.Destination.State: Equatable {}

struct CandidateEditView: View {
    @Bindable var store: StoreOf<CandidateEditFeature>

    var body: some View {
        NavigationStack {
            Form {
                // The photo first and kept short, so it stays above the keyboard next to the fields.
                if let photo = store.photo {
                    Section {
                        ZoomableImage(data: photo, focus: store.candidate.readValues.first?.boundingBox)
                            .frame(maxWidth: .infinity)
                            .frame(height: 160)
                            .listRowInsets(EdgeInsets())
                            .accessibilityLabel(Text("Meter photo", bundle: .module))
                    } footer: {
                        #if canImport(MessageUI)
                            if store.showsRecognitionFeedback {
                                Button { store.send(.reportRecognitionErrorButtonTapped) } label: {
                                    HStack {
                                        Label {
                                            Text("Report Recognition Error", bundle: .module)
                                        } icon: {
                                            Image(systemName: "exclamationmark.bubble")
                                        }
                                        ProgressView().opacity(store.isPreparingFeedback ? 1 : 0)
                                    }
                                }
                                .font(.footnote)
                                .frame(minHeight: 44)
                                .disabled(store.isPreparingFeedback)
                                .accessibilityHint(Text("Sends this photo and a diagnostics report to support.", bundle: .module))
                            }
                        #endif
                    }
                }
                ForEach($store.values) { $edited in
                    let blocker = store.state.confirmBlocker(for: edited.id)
                    Section {
                        // Its own row with a visible label, so a long Register name never squeezes the reading.
                        if store.showsRegisterPicker {
                            Picker(selection: $edited.registerID) {
                                Text("Choose", bundle: .module).tag(Register.ID?.none)
                                ForEach(store.selectedChoice?.registers ?? []) { register in
                                    Text(register.name).tag(Optional(register.id))
                                }
                            } label: {
                                Text("Register", bundle: .module)
                            }
                            .blockerTint(blocker?.field == .register ? blocker?.reason : nil)
                        }
                        HStack(spacing: 12) {
                            TextField(text: $edited.text, prompt: Text(verbatim: "0")) {
                                Text("Reading", bundle: .module)
                            }
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                            #if os(iOS)
                                .keyboardType(.decimalPad)
                            #endif
                            .blockerTint(blocker?.field == .reading ? blocker?.reason : nil)
                            if let choice = store.selectedChoice, choice.registers.contains(where: { $0.id == edited.registerID }) {
                                Text(choice.displayScale.symbol)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        ValueSectionHeader(header: store.state.header(for: edited.id))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            BlockerReasonLabel(reason: blocker?.reason)
                            if let suggestion = edited.suggestion {
                                HStack {
                                    Text("Recognized: \(suggestion)", bundle: .module)
                                    Spacer()
                                    if edited.text != suggestion {
                                        Button { store.send(.suggestionTapped(edited.id)) } label: {
                                            Text("Use \(suggestion)", bundle: .module)
                                        }
                                        .accessibilityHint(Text("Takes the suggestion as the reading.", bundle: .module))
                                    }
                                }
                            }
                            PlausibilityHint(plausibility: store.state.plausibility(of: edited))
                            if store.showsRemoveValue {
                                Button(role: .destructive) { store.send(.removeValueButtonTapped(edited.id)) } label: {
                                    Text("Remove Value", bundle: .module)
                                }
                                .frame(minHeight: 44)
                            }
                        }
                    }
                }
                Section {
                    Picker(selection: $store.meterID) {
                        // A photo picked by hand may match no meter; the user names it here.
                        if store.meterID == nil {
                            Text("Choose", bundle: .module).tag(Meter.ID?.none)
                        }
                        ForEach(store.choices) { choice in
                            Text(choice.meter.name).tag(Optional(choice.id))
                        }
                    } label: {
                        Text("Meter", bundle: .module)
                    }
                    .blockerTint(store.meterConfirmBlocker?.reason)
                    LabeledContent {
                        Text(store.candidate.capturedAt, format: .dateTime.day().month().year().hour().minute())
                    } label: {
                        Text("Taken", bundle: .module)
                    }
                } footer: {
                    BlockerReasonLabel(reason: store.meterConfirmBlocker?.reason)
                }
            }
            .navigationTitle(Text("Edit Suggestion", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button { store.send(.saveButtonTapped) } label: { Text("Confirm", bundle: .module) }
                        .disabled(!store.canSave)
                }
            }
            .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
            #if canImport(MessageUI)
                .sheet(item: $store.destination.mail) { mail in
                    SupportMailComposer(recipient: SettingsLink.supportAddress, subject: RecognitionFeedback.subject, attachments: mail.attachments) { failure in
                        store.send(.mailComposerFinished(failure: failure))
                    }
                    .ignoresSafeArea()
                }
                .sheet(item: $store.destination.share) { shared in
                    ShareSheet(files: shared.urls) { store.send(.shareSheetDismissed) }
                        .presentationDetents([.medium, .large])
                }
            #endif
        }
    }
}

extension CandidateEditFeature.ConfirmBlocker {
    var reason: Text {
        switch self {
        case .noMeter: return Text("Choose a meter.", bundle: .module)
        case .noDevice: return Text("No device was installed on this meter on the day of the photo.", bundle: .module)
        case .noRegister: return Text("Choose a register.", bundle: .module)
        case .duplicateRegister: return Text("This register is already used by another value.", bundle: .module)
        case .invalidReading: return Text("Enter a valid reading.", bundle: .module)
        }
    }
}

/// A value section's heading when the photo has several values; nothing with one.
private struct ValueSectionHeader: View {
    let header: CandidateEditFeature.ValueHeader?

    var body: some View {
        switch header {
        case let .registerCode(code): Text(verbatim: code)
        case let .position(position): Text("Value \(position)", bundle: .module)
        case nil: EmptyView()
        }
    }
}

#Preview(traits: .previewCatalog) {
    if let card = InboxFeature.State().inbox.cards.first {
        CandidateEditView(store: Store(initialState: CandidateEditFeature.State(card: card, photo: nil)) { CandidateEditFeature() })
    }
}
