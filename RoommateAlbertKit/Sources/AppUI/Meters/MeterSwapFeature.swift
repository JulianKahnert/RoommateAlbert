import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "MeterSwap")

/// Records that the utility replaced the meter's device: the old one's final readings, the new
/// one's number, display and first readings, and what moves to it (ADR-002).
///
/// The meter detail opens it, and so do the places that find a swap nobody recorded: a falling
/// reading, a suggestion with another number, an import's falling value. They prefill it. The
/// entered meter either replaced the current one or came before the first one, as older photos
/// with its number show (`DeviceSwap.Position`).
@Reducer
public struct MeterSwapFeature {
    /// What the opener already knows about the swap.
    public struct Prefill: Equatable, Sendable {
        public var date: Date
        public var serialNumber = ""
        public var barcode = ""
        public var photo: MeterFormFeature.ReferencePhoto?
        /// The photo the installation values were read from, which their readings keep.
        public var photoCloudIdentifier: String?
        /// Suggestions the swap uses up; they are confirmed with it.
        public var consumedCandidateIDs: [PhotoCandidate.ID] = []
        /// Suggestions of the answered question whose photos show several numbers.
        public var candidatesWithoutNumber: [PhotoCandidate.ID] = []
        public var installation: [Register.ID: Int] = [:]
        public var position = DeviceSwap.Position.afterCurrent
        /// The review's question this answers; the sheet ticks it among the meters found on photos.
        public var suggestionID: InboxRequest.ReplacementCard.ID?

        public init(date: Date) {
            self.date = date
        }

        /// The replacement a falling reading suggests: at its instant, with it and every other
        /// register's reading of its device at that instant as the new meter's first readings.
        static func falling(_ reading: Reading, among readings: [Reading]) -> Self {
            var prefill = Self(date: reading.readAt)
            prefill.installation = Dictionary(
                readings.filter { $0.deviceID == reading.deviceID && $0.readAt == reading.readAt }.map { ($0.registerID, $0.value) },
                uniquingKeysWith: { first, _ in first }
            )
            return prefill
        }

        /// The replacement as the question's oldest photo shows it: the latest the new meter can have
        /// gone in, and the values it showed then. Photos older than the meter's history show the meter
        /// before it, replaced at the history's start at the latest; their values stay suggestions.
        static func answering(_ card: InboxRequest.ReplacementCard, with processed: MeterFormFeature.ProcessedPhoto) -> Self {
            var prefill = Self(date: card.earliest.capturedAt)
            prefill.suggestionID = card.id
            prefill.serialNumber = card.serialNumber ?? ""
            prefill.barcode = processed.barcode ?? ""
            prefill.photo = processed.photo
            if card.serialNumber == nil {
                // Answered with the number of the oldest photo; the others stay suggestions.
                prefill.candidatesWithoutNumber = card.candidates.map(\.id)
                let numbers = card.numbers(on: processed)
                if numbers.count == 1 {
                    prefill.serialNumber = numbers[0]
                }
            }
            if card.isPreviousMeter, let historyStart = card.historyStart {
                prefill.date = historyStart
                prefill.position = .cameBefore
                return prefill
            }
            prefill.photoCloudIdentifier = card.earliest.photoCloudIdentifier
            prefill.consumedCandidateIDs = [card.earliest.id]
            // A value without a register belongs to the only one the device shows, if it shows one.
            let soleRegister = card.registers.count == 1 ? card.registers.first?.id : nil
            for value in card.earliest.readValues {
                if let registerID = value.registerID ?? soleRegister, prefill.installation[registerID] == nil {
                    prefill.installation[registerID] = value.value
                }
            }
            return prefill
        }
    }

    /// One register's value in the sheet, typed as text.
    public struct Entry: Equatable, Identifiable, Sendable {
        public let id: Register.ID
        public var name: String
        public var text: String
        /// A register the new device brings; it is created with the swap.
        public var isNew = false
    }

    @ObservableState
    public struct State: Equatable, Sendable {
        @Presents public var alert: AlertState<Never>?
        public var barcode = ""
        public let currentDevice: MeterDevice
        /// The registers the current device shows, the old device's in a replacement.
        public let currentRegisters: [Register]
        public var date: Date
        /// The meter's devices; a meter that came before goes in front of the one installed at ``date``.
        public var devices: [MeterDevice] = []
        /// The unit the entered device's display shows energy in; a meter counting liters ignores it.
        public var displayUnit: MeterDevice.DisplayUnit
        /// A replacement lies after it: when a swap installed the current device, or when the
        /// meter's history starts for its first device. `nil` accepts every date.
        public var earliestDate: Date?
        /// Every reading instant and open suggestion of the meter, oldest first; the first step lists
        /// those of ``listedDevice``.
        public var entries: [HistoryEntry] = []
        public var entryPhotos: [HistoryEntry.ID: Photo] = [:]
        /// Sides of the list that show every entry, not only the two next to the swap; they stay
        /// expanded when the date moves.
        public var expandedSides: Set<Side> = []
        /// The date of the reading below the one before that the sheet opened at.
        public var fallingReadingDate: Date?
        public let firstDevice: MeterDevice
        public var fractionDigits: Int
        /// The new device's first values; an empty one is a register the new device does not have.
        public var installation: IdentifiedArrayOf<Entry>
        public var integerDigits: Int
        public var isProcessingPhoto = false
        public var isSaving = false
        public let kind: Meter.Kind
        /// The meter's devices' serial numbers, normalized; the entered meter is none of them.
        public var knownSerialNumbers: [String] = []
        /// Every register of the meter; the meter before the first one may have had any of them.
        public let meterRegisters: [Register]
        public let meterID: Meter.ID
        /// What a swap at `date` moves to the entered device, loaded for the date and position shown.
        public var moves = DeviceSwap.Moves()
        /// The pages pushed over the first step.
        public var path: [Route] = []
        public var photo: MeterFormFeature.ReferencePhoto?
        public var position: DeviceSwap.Position
        public var prefill: Prefill
        /// The question whose oldest photo is loading after a tap.
        public var preparingSuggestion: InboxRequest.ReplacementCard.ID?
        /// Each device's newest reference photo, a card's photo when its entry has none.
        public var referencePhotos: [MeterDevice.ID: Data] = [:]
        /// The earlier device's final values; an empty one is skipped.
        public var removal: IdentifiedArrayOf<Entry>
        /// What the suggestion newest before the swap filled into ``removal``.
        public var removalPrefill: RemovalPrefill?
        public var serialNumber: String
        /// The page the sheet shows; the values of every page stay while the user moves between them.
        public var step = Step.when
        /// The review's questions about this meter's photos: a tap answers one in this sheet.
        public var suggestions: [InboxRequest.ReplacementCard] = []
        public var suggestionPhotos: [InboxRequest.ReplacementCard.ID: Data] = [:]

        public init(
            meter: Meter,
            currentDevice: MeterDevice,
            registers: [Register],
            prefill: Prefill,
            firstDevice: MeterDevice? = nil,
            meterRegisters: [Register]? = nil
        ) {
            meterID = meter.id
            kind = meter.kind
            self.currentDevice = currentDevice
            self.firstDevice = firstDevice ?? currentDevice
            currentRegisters = registers
            self.meterRegisters = meterRegisters ?? registers
            date = prefill.date
            position = prefill.position
            serialNumber = ""
            // The other display usually looks like this one; the user corrects what differs.
            integerDigits = currentDevice.integerDigits
            fractionDigits = currentDevice.fractionDigits
            displayUnit = currentDevice.displayUnit
            installation = []
            removal = []
            self.prefill = prefill
            apply(prefill)
        }

        /// Takes over what `prefill` knows; the rows of values start anew from it.
        mutating func apply(_ prefill: Prefill) {
            @Dependency(\.locale) var locale
            self.prefill = prefill
            date = prefill.date
            position = prefill.position
            serialNumber = prefill.serialNumber
            barcode = prefill.barcode
            photo = prefill.photo
            installation = IdentifiedArray(uniqueElements: currentRegisters.map { register in
                Entry(id: register.id, name: register.name, text: ReadingValue.text(prefill.installation[register.id] ?? 0, scale: installationScale, locale: locale))
            })
            positionChanged()
        }

        /// Applies a question's prefill. What the question cannot know stays as typed: the final
        /// readings while the order stays, and the registers added by hand.
        mutating func answer(with prefill: Prefill) {
            // What a suggestion filled in was not typed; the new date's boundary fills in anew.
            let typedRemoval = position == prefill.position
                ? removal.filter { !$0.text.trimmed.isEmpty && $0.text != removalPrefill?.texts[$0.id] }
                : []
            let addedRegisters = installation.filter(\.isNew)
            apply(prefill)
            for entry in typedRemoval {
                removal[id: entry.id]?.text = entry.text
            }
            installation.append(contentsOf: addedRegisters)
        }

        /// The sheet for `meterID`'s current device and the registers it shows, or `nil` when the
        /// meter has none to replace.
        static func recording(_ meterID: Meter.ID, prefill: Prefill, in db: Database) throws -> Self? {
            guard
                let meter = try Meter.find(meterID).fetchOne(db),
                let device = try MeterDevice.current(of: meterID, db),
                let firstDevice = try MeterDevice.first(of: meterID, db)
            else { return nil }
            let registers = try Register.where { $0.meterID.eq(meterID) }.order(by: \.name).fetchAll(db)
            let readings = try Reading.where { $0.registerID.in(registers.map(\.id)) }.fetchAll(db)
            let devices = try MeterDevice.where { $0.meterID.eq(meterID) }.fetchAll(db)
            var state = Self(
                meter: meter,
                currentDevice: device,
                registers: Register.shown(by: device, registers: registers, readings: readings),
                prefill: prefill,
                firstDevice: firstDevice,
                meterRegisters: registers
            )
            state.devices = devices
            state.earliestDate = try DeviceSwap.currentDeviceStart(of: meterID, db)
            state.knownSerialNumbers = devices.compactMap { $0.serialNumber.map(SerialNumber.normalized) }
            state.suggestions = try InboxRequest.ReplacementCard.load(meterID: meterID, db)
                + [InboxRequest.ReplacementCard.withoutNumberBeforeHistory(of: meterID, db)].compactMap(\.self)
            try state.loadHistory(db)
            return state
        }

        /// Loads the meter's entries, and what the sheet opens with from them: the final readings
        /// the suggestion before the swap fills in, and whether it opened at a falling reading.
        ///
        /// A suggestion whose photo already has a reading is left out, as in the review: another
        /// device confirmed it (ADR-008).
        mutating func loadHistory(_ db: Database) throws {
            let registerIDs = meterRegisters.map(\.id)
            let readings = try Reading.where { $0.registerID.in(registerIDs) }.fetchAll(db)
            let deviceIDs = Set((devices + [currentDevice, firstDevice]).map(\.id)).map { Optional($0) }
            let readPhotos = Set(try Reading.select(\.photoCloudIdentifier).fetchAll(db).compactMap(\.self))
            let candidates = try PhotoCandidate
                .where { $0.state.eq(PhotoCandidate.State.open) && $0.deviceID.in(deviceIDs) }
                // Rejected photos show another meter; every other tier is a suggestion of this one.
                .where { $0.tier.in([PhotoCandidate.Tier.certain, PhotoCandidate.Tier.probable, PhotoCandidate.Tier.newDevice]) }
                .fetchAll(db)
                .filter { !readPhotos.contains($0.photoCloudIdentifier) }
            entries = HistoryEntry.chronicle(readings: readings, candidates: candidates)
            if prefill.suggestionID == nil, DeviceSwap.fallingReadings(readings).contains(where: { $0.readAt == date }) {
                fallingReadingDate = date
            }
            prefillRemoval()
        }

        /// The device a meter that came before goes in front of: the one installed at ``date``.
        var followingDevice: MeterDevice {
            listedDevice
        }

        /// A replacement lies after ``earliestDate``; a meter that came before lies after the
        /// replacement that installed ``followingDevice``, or anywhere before the first device ends.
        var isDateValid: Bool {
            switch position {
            case .afterCurrent:
                return earliestDate.map { date > $0 } ?? true

            case .cameBefore:
                return followingDevice.id == firstDevice.id || date > followingDevice.installedAt
            }
        }

        /// The device whose final values ``removal`` holds: the current one in a replacement, else the
        /// one entered, which may have shown every register.
        var removalRegisters: [Register] {
            position == .afterCurrent ? currentRegisters : meterRegisters
        }

        /// The entered number belongs to one of the meter's devices already.
        var isSerialNumberKnown: Bool {
            let number = SerialNumber.normalized(serialNumber)
            return !number.isEmpty && knownSerialNumbers.contains(number)
        }

        /// Numbers on the photo the entered meter may have: those shaped like the meter's own first,
        /// then other lines that could be one.
        public var serialNumberSuggestions: [String] {
            guard let photo else { return [] }
            let shaped = MeterIdentification.newNumbers(
                texts: photo.detectedTexts,
                barcodes: barcode.isEmpty ? [] : [barcode],
                lookalike: position == .afterCurrent ? currentDevice : followingDevice,
                excluding: knownSerialNumbers
            )
            let lines = photo.serialNumberSuggestions(besides: serialNumber).filter { !shaped.contains(SerialNumber.normalized($0)) }
            let entered = SerialNumber.normalized(serialNumber)
            return (shaped + lines).filter { SerialNumber.normalized($0) != entered }
        }

        /// Rebuilds ``removal`` for ``position``: the final values belong to another device now, and
        /// only the suggestion before the swap fills them in.
        mutating func positionChanged() {
            removal = IdentifiedArray(uniqueElements: removalRegisters.map { Entry(id: $0.id, name: $0.name, text: "") })
            removalPrefill = nil
            prefillRemoval()
        }

        /// The last page: the new meter in a replacement; a meter that came before is entered with
        /// its final readings, since it installs nothing.
        public var lastStep: Step {
            position == .afterCurrent ? .newMeter : .oldMeter
        }

        /// The picker for the entered device's display unit shows for a meter counting Wh.
        public var showsDisplayUnit: Bool {
            kind.unit == .wattHour
        }

        /// The unit ``installation`` is typed in: the entered device's display.
        var installationScale: DisplayScale {
            DisplayScale(kind.unit, displayUnit: displayUnit)
        }

        /// The unit ``removal`` is typed in: the display of the device whose final values they are.
        var removalScale: DisplayScale {
            position == .afterCurrent ? DisplayScale(kind.unit, displayUnit: currentDevice.displayUnit) : installationScale
        }

        /// The current page holds nothing that would keep the save from going through.
        public var canContinue: Bool {
            @Dependency(\.locale) var locale
            switch step {
            case .when:
                return isDateValid && preparingSuggestion == nil && !isProcessingPhoto

            case .oldMeter:
                return removal.allSatisfy { $0.text.trimmed.isEmpty || ReadingValue.parse($0.text, scale: removalScale, locale: locale) != nil }

            case .newMeter:
                return canSave
            }
        }

        public var canSave: Bool {
            @Dependency(\.locale) var locale
            // The installation values belong to a device a replacement installs; before the first they are hidden.
            let installation = position == .afterCurrent ? installation : []
            let parses = { (entries: IdentifiedArrayOf<Entry>, scale: DisplayScale) in
                entries.allSatisfy { $0.text.trimmed.isEmpty || ReadingValue.parse($0.text, scale: scale, locale: locale) != nil }
            }
            return !isSaving
                && !isProcessingPhoto
                && preparingSuggestion == nil
                && isDateValid
                && !isSerialNumberKnown
                && parses(removal, removalScale)
                && parses(installation, installationScale)
                && installation.filter(\.isNew).allSatisfy { !$0.name.trimmed.isEmpty }
        }
    }

    /// The sheet's pages, one question each: when, what the old meter showed last, which meter is new.
    public enum Step: Int, CaseIterable, Equatable, Sendable {
        case when
        case oldMeter
        case newMeter
    }

    public enum Action: BindableAction {
        case addRegisterButtonTapped
        case alert(PresentationAction<Never>)
        case backButtonTapped
        case binding(BindingAction<State>)
        case cancelButtonTapped
        case entryPhotoLoaded(HistoryEntry.ID, Photo)
        case nextButtonTapped
        case movesLoaded(DeviceSwap.Moves)
        case photoLoadFailed(any Error)
        case photoProcessed(Result<MeterFormFeature.ProcessedPhoto, any Error>)
        case photoSelected(Data)
        case referencePhotoLoaded(MeterDevice.ID, Data)
        case removePhotoButtonTapped
        case saveButtonTapped
        case saveFailed(any Error)
        /// The row under or over a collapsed side of the list.
        case showAllEntriesTapped(Side)
        case suggestionFailed(any Error)
        case suggestionPhotoLoaded(InboxRequest.ReplacementCard.ID, Data)
        case suggestionPrepared(Prefill)
        case suggestionTapped(InboxRequest.ReplacementCard.ID)
        case task
    }

    @Dependency(\.defaultDatabase) var database
    @Dependency(\.dismiss) var dismiss
    @Dependency(\.locale) var locale
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(MeterRecognizer.self) var recognizer
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        CombineReducers {
            BindingReducer()
                .onChange(of: \.date) { _, _ in
                    Reduce { state, _ in
                        // Another entry may now be the newest before the swap: no reload, the entries are here.
                        state.prefillRemoval()
                        return loadMoves(state)
                    }
                }
                .onChange(of: \.position) { _, _ in
                    Reduce { state, _ in
                        state.positionChanged()
                        return loadMoves(state)
                    }
                }
                .onChange(of: \.path) { _, state in
                    loadOpenEntryPhoto(state)
                }
            core
        }
        // Another device's span lists other entries: the cards' photos load anew.
        .onChange(of: \.listedDevice.id) { _, state in
            loadBoundaryPhotos(state)
        }
    }

    private var core: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .addRegisterButtonTapped:
                state.installation.append(Entry(id: uuid(), name: "", text: ReadingValue.text(0, scale: state.installationScale, locale: locale), isNew: true))
                return .none

            case .alert, .binding:
                return .none

            case .backButtonTapped:
                state.step = Step(rawValue: state.step.rawValue - 1) ?? .when
                return .none

            case .cancelButtonTapped:
                return .run { [dismiss] _ in await dismiss() }

            case let .entryPhotoLoaded(id, photo):
                state.entryPhotos[id] = photo
                return .none

            case .nextButtonTapped:
                // A pushed page hides Next; the steps go on from the first step's page only.
                guard state.path.isEmpty, state.canContinue, state.step != state.lastStep else { return .none }
                state.step = Step(rawValue: state.step.rawValue + 1) ?? state.lastStep
                return .none

            case let .movesLoaded(moves):
                state.moves = moves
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
                    await send(.photoProcessed(Result { try await MeterFormFeature.process(data, recognizer: recognizer) }))
                }

            case let .referencePhotoLoaded(deviceID, data):
                state.referencePhotos[deviceID] = data
                return .none

            case .removePhotoButtonTapped:
                state.photo = nil
                return .none

            case .saveButtonTapped:
                guard state.path.isEmpty, state.canSave else { return .none }
                // A replacement writes a device and its final and installation readings.
                state.isSaving = true
                let swap = swap(from: state)
                // Mirrors `DeviceSwap.record`: a `.cameBefore` swap ignores the installation values.
                let entersReadings = !swap.removal.isEmpty || (swap.position == .afterCurrent && !swap.installation.isEmpty)
                return .run { [database, dismiss, uuid] _ in
                    try await database.write { db in try DeviceSwap.record(swap, uuid: uuid, db) }
                    logger.info("Recorded a meter replacement", metadata: ["meterID": "\(swap.meterID)", "fromSuggestions": "\(swap.consumedCandidateIDs.count)"])
                    if entersReadings { await ReviewPrompt.readingsEntered() }
                    await dismiss()
                } catch: { error, send in
                    logger.error("Recording a meter replacement failed", error: error)
                    await send(.saveFailed(error))
                }

            case let .saveFailed(error):
                state.isSaving = false
                state.alert = .savingFailed(error)
                return .none

            case let .showAllEntriesTapped(side):
                state.expandedSides.insert(side)
                return .none

            case let .suggestionFailed(error):
                state.preparingSuggestion = nil
                logger.error("Reading a found meter's photo failed", error: error)
                state.alert = .photoUnreadable(error)
                return .none

            case let .suggestionPhotoLoaded(id, data):
                state.suggestionPhotos[id] = data
                return .none

            case let .suggestionPrepared(prefill):
                state.preparingSuggestion = nil
                state.answer(with: prefill)
                return loadMoves(state)

            case let .suggestionTapped(id):
                // A photo being read or a save running would race the question's photo and prefill.
                guard
                    state.preparingSuggestion == nil, !state.isProcessingPhoto, !state.isSaving,
                    let card = state.suggestions.first(where: { $0.id == id })
                else { return .none }
                state.preparingSuggestion = id
                return .run { [photoLibrary, recognizer] send in
                    let processed = try await card.referencePhoto(photoLibrary: photoLibrary, recognizer: recognizer)
                    await send(.suggestionPrepared(.answering(card, with: processed)))
                } catch: { error, send in
                    await send(.suggestionFailed(error))
                }

            case .task:
                return .merge(loadMoves(state), loadSuggestionPhotos(state.suggestions), loadBoundaryPhotos(state))
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    /// Loads the photos the cards show: the entries next to the swap and the listed device's newest
    /// reference photo, those not loaded yet.
    private func loadBoundaryPhotos(_ state: State) -> Effect<Action> {
        let boundary = MeterSwapFeature.Side.allCases
            .compactMap { state.boundaryEntry(on: $0) }
            .filter { state.entryPhotos[$0.id] == nil }
        let deviceID = state.listedDevice.id
        let needsReference = state.referencePhotos[deviceID] == nil
        return .run { [database, photoLibrary] send in
            await Self.loadPhotos(of: boundary, database: database, photoLibrary: photoLibrary, send: send)
            guard needsReference else { return }
            do {
                let reference = try await database.read { db in
                    // A reference's rowid follows the order of insertion; older ones have no capture date.
                    try MeterReference.where { $0.deviceID.eq(deviceID) }.order { _ in #sql("rowid", as: Int.self).desc() }.select(\.image).fetchOne(db)
                }
                if let reference {
                    await send(.referencePhotoLoaded(deviceID, reference))
                }
            } catch {
                logger.error("Loading a device's reference photo failed", error: error)
            }
        }
        .cancellable(id: CancelID.boundaryPhotos, cancelInFlight: true)
    }

    /// Loads the photo of the entry whose page was just pushed, unless it is loaded already.
    private func loadOpenEntryPhoto(_ state: State) -> Effect<Action> {
        guard
            let id = state.openEntry,
            state.entryPhotos[id] == nil,
            let entry = state.entries.first(where: { $0.id == id })
        else { return .none }
        return .run { [database, photoLibrary] send in
            await Self.loadPhotos(of: [entry], database: database, photoLibrary: photoLibrary, send: send)
        }
        .cancellable(id: CancelID.entryPhoto, cancelInFlight: true)
    }

    /// Each entry's photo: the one stored with its reading, else its library photo, which loads only
    /// with access, so the sheet never asks for it. A photo that fails is logged and left out.
    private static func loadPhotos(of entries: [HistoryEntry], database: any DatabaseReader, photoLibrary: PhotoLibraryClient, send: Send<Action>) async {
        var canReadLibrary: Bool?
        for entry in entries {
            do {
                if !entry.readingIDs.isEmpty {
                    let stored = try await database.read { db in
                        try ReadingPhoto.where { $0.readingID.in(entry.readingIDs) }.fetchOne(db)
                    }
                    if let stored {
                        await send(.entryPhotoLoaded(entry.id, Photo(data: stored.image, focus: stored.boundingBox)))
                        continue
                    }
                }
                guard let cloudIdentifier = entry.photoCloudIdentifier else { continue }
                if canReadLibrary == nil {
                    canReadLibrary = [.authorized, .limited].contains(try await photoLibrary.authorizationStatus())
                }
                guard
                    canReadLibrary == true,
                    let localIdentifier = try await photoLibrary.localIdentifier(cloudIdentifier)
                else { continue }
                let data = try await photoLibrary.image(localIdentifier, Self.photoPixelSize)
                await send(.entryPhotoLoaded(entry.id, Photo(data: data, focus: entry.focus)))
            } catch {
                logger.error("Loading an entry's photo failed", error: error)
            }
        }
    }

    /// Large enough to read the digits when zoomed in, small enough to keep many entries' photos.
    static let photoPixelSize = 1_024

    private enum CancelID { case boundaryPhotos, entryPhoto, moves }

    // A later date's or position's count replaces an earlier one still loading.
    private func loadMoves(_ state: State) -> Effect<Action> {
        .run { [database, meterID = state.meterID, date = state.date, position = state.position] send in
            await send(.movesLoaded(try await database.read { db in try DeviceSwap.moves(of: meterID, at: date, position: position, db) }))
        } catch: { error, _ in
            logger.error("Counting what a meter replacement moves failed", error: error)
        }
        .cancellable(id: CancelID.moves, cancelInFlight: true)
    }

    private func loadSuggestionPhotos(_ cards: [InboxRequest.ReplacementCard]) -> Effect<Action> {
        .run { [photoLibrary] send in
            await InboxRequest.ReplacementCard.loadThumbnails(of: cards, photoLibrary: photoLibrary) { await send(.suggestionPhotoLoaded($0, $1)) }
        }
    }

    private func swap(from state: State) -> DeviceSwap.Swap {
        let deviceID = uuid()
        let values = { (entries: IdentifiedArrayOf<Entry>, scale: DisplayScale) in
            entries.compactMap { entry in
                ReadingValue.parse(entry.text, scale: scale, locale: locale).map { DeviceSwap.Value(registerID: entry.id, value: $0) }
            }
        }
        return DeviceSwap.Swap(
            meterID: state.meterID,
            date: state.date,
            newDevice: MeterDevice(
                id: deviceID,
                meterID: state.meterID,
                serialNumber: state.serialNumber.trimmed.nilIfEmpty,
                barcode: state.barcode.trimmed.nilIfEmpty,
                integerDigits: state.integerDigits,
                fractionDigits: state.fractionDigits,
                installedAt: state.date,
                displayUnit: state.displayUnit
            ),
            newRegisters: state.installation.filter(\.isNew).map { entry in
                Register(id: entry.id, meterID: state.meterID, name: entry.name.trimmed, unit: state.kind.unit)
            },
            removal: values(state.removal, state.removalScale),
            installation: values(state.installation, state.installationScale),
            photoCloudIdentifier: state.prefill.photoCloudIdentifier,
            reference: state.photo.map { $0.reference(id: uuid(), deviceID: deviceID) },
            consumedCandidateIDs: state.prefill.consumedCandidateIDs,
            candidatesWithoutNumber: state.prefill.candidatesWithoutNumber,
            position: state.position
        )
    }
}

struct MeterSwapView: View {
    @Bindable var store: StoreOf<MeterSwapFeature>
    @Environment(\.locale) private var locale
    @State private var zoomed: ZoomedPhoto?

    var body: some View {
        NavigationStack(path: $store.path) {
            Form {
                Section {
                    StepHeader(step: store.step, count: store.lastStep.rawValue + 1, hint: store.step == .when ? store.hint : nil)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                switch store.step {
                case .when: whenPage
                case .oldMeter: oldMeterPage
                case .newMeter: newMeterPage
                }
            }
            .navigationTitle(Text("Meter Replacement", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                // One button on the leading edge: Cancel on the first step, Back on the later ones.
                if store.step == .when {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { store.send(.cancelButtonTapped) } label: { Text("Cancel", bundle: .module) }
                    }
                } else {
                    ToolbarItem(placement: .navigation) {
                        Button { store.send(.backButtonTapped) } label: {
                            Label { Text("Back", bundle: .module) } icon: { Image(systemName: "chevron.backward") }
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if store.step == store.lastStep {
                        Button { store.send(.saveButtonTapped) } label: { Text("Save", bundle: .module) }
                            .disabled(!store.canSave)
                    } else {
                        Button { store.send(.nextButtonTapped) } label: { Text("Next", bundle: .module) }
                            .disabled(!store.canContinue)
                    }
                }
            }
            .navigationDestination(for: MeterSwapFeature.Route.self) { route in
                switch route {
                case let .entry(id):
                    SwapEntryPage(store: store, entryID: id) { photo in
                        zoomed = ZoomedPhoto(id: "entry", photo: photo)
                    }

                case .foundMeters:
                    SwapFoundMetersPage(store: store)
                }
            }
            .alert($store.scope(state: \.alert, action: \.alert))
        }
        // On the stack, not its root: a pushed page would end the root's task and restart it on Back.
        .task { await store.send(.task).finish() }
        #if os(iOS)
            .fullScreenCover(item: $zoomed) { ZoomedPhotoView(zoomed: $0) }
        #else
            .sheet(item: $zoomed) { ZoomedPhotoView(zoomed: $0) }
        #endif
    }

    /// When the meter was replaced: which side the entered meter is on, both meters with the photos
    /// next to the swap, and the entries on either side of it with the date between them.
    @ViewBuilder private var whenPage: some View {
        Section {
            Picker(selection: $store.position) {
                Text("Replaces Current", bundle: .module)
                    .tag(DeviceSwap.Position.afterCurrent)
                Text("Came Before", bundle: .module)
                    .tag(DeviceSwap.Position.cameBefore)
            } label: {
                Text("Order", bundle: .module)
            }
            .pickerStyle(.segmented)
            .listRowSeparator(.hidden)
            SwapMeterCards(before: meterCard(.before), after: meterCard(.after))
                .padding(.vertical, 4)
        }
        if !store.suggestions.isEmpty {
            Section {
                NavigationLink(value: MeterSwapFeature.Route.foundMeters) {
                    SwapFoundMetersRow(count: store.suggestions.count, answered: answeredNumber)
                }
            }
        }
        historySections
    }

    private func meterCard(_ side: MeterSwapFeature.Side) -> SwapMeterCard {
        let state = store.state
        let photo = state.cardPhoto(of: side)
        let boundary = state.boundaryEntry(on: side)
        let showsEntryPhoto = boundary.map { state.entryPhotos[$0.id] != nil } ?? false
        return SwapMeterCard(
            role: state.role(of: side),
            side: side,
            date: state.date,
            serialNumber: state.meterNumber(of: side),
            photo: photo,
            // Dated only while the photo is the entry's own, not the device's reference.
            boundaryDate: showsEntryPhoto ? boundary?.date : nil,
            photoPicking: state.isEntered(side) ? photoPicking(showsPickedPhoto: photo != nil && !showsEntryPhoto) : nil
        ) {
            if let photo {
                zoomed = ZoomedPhoto(id: side.rawValue, photo: photo)
            }
        }
    }

    /// The entered meter's card picks its reference photo as the "New Meter" page does; the picked
    /// one comes off again only while the card shows it, not an entry's photo.
    private func photoPicking(showsPickedPhoto: Bool) -> SwapMeterCard.PhotoPicking {
        SwapMeterCard.PhotoPicking(
            isProcessing: store.isProcessingPhoto,
            isDisabled: store.preparingSuggestion != nil,
            remove: showsPickedPhoto ? { store.send(.removePhotoButtonTapped) } : nil,
            onPhoto: { store.send(.photoSelected($0)) },
            onLoadFailed: { store.send(.photoLoadFailed($0)) }
        )
    }

    /// The number of the question the sheet answers.
    private var answeredNumber: String? {
        guard let card = store.suggestions.first(where: { $0.id == store.prefill.suggestionID }) else { return nil }
        return card.serialNumber ?? store.serialNumber.trimmed.nilIfEmpty
    }

    /// The listed device's entries, oldest first, a section per meter with the swap between them:
    /// two entries on each side stay in view, the rest folds behind a row, so the long confirmed
    /// side never pushes the swap away. What the swap moves is told under the entered meter.
    @ViewBuilder private var historySections: some View {
        let state = store.state
        let hiddenBefore = state.hiddenEntries(on: .before)
        let hiddenAfter = state.hiddenEntries(on: .after)
        Section {
            if state.sideEntries(on: .before).isEmpty {
                Text("No entries before the replacement.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            if !hiddenBefore.isEmpty {
                SwapShowAllRow(side: .before, hidden: hiddenBefore) { store.send(.showAllEntriesTapped(.before)) }
            }
            ForEach(state.shownEntries(on: .before)) { entry in
                entryRow(entry, in: state)
            }
        } header: {
            SwapGroupHeader(role: state.role(of: .before), serialNumber: state.meterNumber(of: .before))
        } footer: {
            if store.position == .cameBefore {
                movesSummary
            }
        }
        Section {
            cutRow
        }
        Section {
            if state.sideEntries(on: .after).isEmpty {
                Text("No entries from the replacement on.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            ForEach(state.shownEntries(on: .after)) { entry in
                entryRow(entry, in: state)
            }
            if !hiddenAfter.isEmpty {
                SwapShowAllRow(side: .after, hidden: hiddenAfter) { store.send(.showAllEntriesTapped(.after)) }
            }
        } header: {
            SwapGroupHeader(role: state.role(of: .after), serialNumber: state.meterNumber(of: .after))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if store.position == .afterCurrent {
                    movesSummary
                }
                if !state.listedEntries.isEmpty {
                    Text("A tap on an entry opens it with its photo.", bundle: .module)
                }
            }
        }
    }

    private func entryRow(_ entry: MeterSwapFeature.HistoryEntry, in state: MeterSwapFeature.State) -> some View {
        NavigationLink(value: MeterSwapFeature.Route.entry(entry.id)) {
            SwapEntryRow(values: state.valuesText(of: entry, locale: locale), date: entry.date, kind: entry.kind)
        }
    }

    /// The swap instant between the two sides, and the entries it lies between, marked with the
    /// symbol of "Record Meter Replacement".
    private var cutRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Replaced On", bundle: .module)
                        .font(.headline)
                    betweenText
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                DatePicker(selection: $store.date) {
                    Text("Replaced On", bundle: .module)
                }
                .labelsHidden()
                .datePickerStyle(.compact)
            }
            dateHint
                .font(.footnote)
                .foregroundStyle(.orange)
        }
        .padding(.vertical, 4)
    }

    /// The dates of the entries next to the swap; only the one there is when a side has none.
    @ViewBuilder private var betweenText: some View {
        let format = Date.FormatStyle.dateTime.day().month().year()
        let before = store.state.boundaryEntry(on: .before)?.date
        let after = store.state.boundaryEntry(on: .after)?.date
        if let before, let after {
            Text("between \(before, format: format) and \(after, format: format)", bundle: .module)
        } else if let before {
            Text("after \(before, format: format)", bundle: .module)
        } else if let after {
            Text("before \(after, format: format)", bundle: .module)
        }
    }

    /// The old meter's final readings; a meter that came before is entered here too, since nothing follows.
    @ViewBuilder private var oldMeterPage: some View {
        if store.position == .cameBefore {
            Section {
                enteredMeterFields
            } header: {
                Text("Old Meter", bundle: .module)
            }
        }
        Section {
            ForEach($store.removal) { $entry in
                valueField($entry, prompt: Text("Final Reading", bundle: .module), scale: store.removalScale)
            }
        } header: {
            Text("Final Readings", bundle: .module)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let prefill = store.removalPrefill, store.removal.contains(where: { prefill.texts[$0.id] == $0.text }) {
                    Text("Prefilled from the suggestion of \(prefill.date, format: .dateTime.day().month().year()).", bundle: .module)
                }
                Text("Without a final reading, the consumption between the last reading and the replacement is missing.", bundle: .module)
                if store.position == .cameBefore {
                    movesSummary
                }
            }
        }
    }

    /// The new meter's number, photo, display and first readings, and what moves to it.
    @ViewBuilder private var newMeterPage: some View {
        newMeterSection
        if store.moves != DeviceSwap.Moves() {
            Section {
                movesSummary
            }
        }
    }

    /// What the swap hands over, as one line rather than three rows of numbers.
    @ViewBuilder private var movesSummary: some View {
        let moves = store.moves
        if moves != DeviceSwap.Moves() {
            if store.position == .afterCurrent {
                Text("\(moves.readings) readings, \(moves.photos) photos and \(moves.suggestions) suggestions from after the replacement move to the new meter.", bundle: .module)
            } else {
                Text("\(moves.readings) readings, \(moves.photos) photos and \(moves.suggestions) suggestions from before the replacement move to the old meter.", bundle: .module)
            }
        }
    }

    @ViewBuilder private var dateHint: some View {
        let format = Date.FormatStyle.dateTime.day().month().year().hour().minute()
        if !store.isDateValid {
            switch store.position {
            case .afterCurrent:
                if let earliestDate = store.earliestDate {
                    if store.currentDevice.id == store.firstDevice.id {
                        Text("The current meter has data from \(earliestDate, format: format) on; a replacement lies after that. For an older meter, choose “Came Before”.", bundle: .module)
                    } else {
                        Text("A replacement lies after \(earliestDate, format: format), when the current meter was installed.", bundle: .module)
                    }
                }

            case .cameBefore:
                Text("The meter after it was installed on \(store.followingDevice.installedAt, format: format); the replacement lies after that.", bundle: .module)
            }
        }
    }

    private var newMeterSection: some View {
        Section {
            enteredMeterFields
            ForEach($store.installation) { $entry in
                if entry.isNew {
                    TextField(text: $entry.name, prompt: Text("HT, NT or Total", bundle: .module)) {
                        Text("Name", bundle: .module)
                    }
                }
                valueField($entry, prompt: Text("Initial Reading", bundle: .module), scale: store.installationScale)
            }
            Button {
                store.send(.addRegisterButtonTapped)
            } label: {
                Label { Text("Add Register", bundle: .module) } icon: { Image(systemName: "plus") }
            }
        } header: {
            Text("New Meter", bundle: .module)
        } footer: {
            Text("Leave a register empty if the new meter doesn't have it.", bundle: .module)
        }
    }

    /// Number, display and photo of the meter the user enters, whichever side of the replacement it is on.
    @ViewBuilder private var enteredMeterFields: some View {
        DeviceFields(
            serialNumber: $store.serialNumber,
            barcode: $store.barcode,
            integerDigits: $store.integerDigits,
            fractionDigits: $store.fractionDigits,
            displayUnit: store.showsDisplayUnit ? $store.displayUnit : nil,
            serialNumberSuggestions: store.serialNumberSuggestions
        )
        if store.isSerialNumberKnown {
            Text("This meter already has a device with this number. Change when it was installed or removed under Devices.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.orange)
        }
        ReferencePhotoRows(
            images: store.photo.map { [$0.image] } ?? [],
            isProcessing: store.isProcessingPhoto,
            isDisabled: store.preparingSuggestion != nil
        ) { store.send(.photoSelected($0)) } onLoadFailed: { store.send(.photoLoadFailed($0)) }
    }

    private func valueField(_ entry: Binding<MeterSwapFeature.Entry>, prompt: Text, scale: DisplayScale) -> some View {
        LabeledContent {
            HStack {
                TextField(text: entry.text, prompt: prompt) {
                    Text(entry.wrappedValue.name)
                }
                .multilineTextAlignment(.trailing)
                #if os(iOS)
                    .keyboardType(.decimalPad)
                #endif
                Text(scale.symbol)
                    .foregroundStyle(.secondary)
            }
        } label: {
            Text(entry.wrappedValue.name)
        }
    }
}

/// "Step 2 of 3" and the page's question, over a bar of the steps, and why the sheet opened.
private struct StepHeader: View {
    let step: MeterSwapFeature.Step
    let count: Int
    let hint: MeterSwapFeature.Hint?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(0..<count, id: \.self) { index in
                    Capsule()
                        .fill(index <= step.rawValue ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
            Text("Step \(step.rawValue + 1) of \(count)", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Group {
                switch step {
                case .when: Text("When was the meter replaced?", bundle: .module)
                case .oldMeter: Text("What did the old meter show last?", bundle: .module)
                case .newMeter: Text("Which meter is new?", bundle: .module)
                }
            }
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            if let hint {
                SwapHintText(hint: hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        // The row has no insets; without this the section's corners clip the bar's ends.
        .padding(.horizontal)
    }
}

#Preview(traits: .previewCatalog) {
    let state = MeterSwapFeature.State(
        meter: Meter(id: UUID(1), name: "Electricity", kind: .electricity),
        currentDevice: MeterDevice(id: UUID(1), meterID: UUID(1), serialNumber: "1ESY1160123456", integerDigits: 6, fractionDigits: 1, installedAt: .now),
        registers: [
            Register(id: UUID(1), meterID: UUID(1), name: "HT", unit: .wattHour),
            Register(id: UUID(2), meterID: UUID(1), name: "NT", unit: .wattHour)
        ],
        prefill: MeterSwapFeature.Prefill(date: .now)
    )
    MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() })
}

#Preview("History", traits: .previewCatalog) {
    // The seeded electricity meter's entries around a replacement on 10 July 2025, as the snapshot
    // tests show them: suggestions and readings on both sides of the swap.
    let state: MeterSwapFeature.State? = {
        @Dependency(\.defaultDatabase) var database
        var prefill = MeterSwapFeature.Prefill(date: Date(timeIntervalSince1970: 1_752_138_000))
        prefill.serialNumber = "1ESY1160765432"
        return try? database.read { db in try MeterSwapFeature.State.recording(UUID(1), prefill: prefill, in: db) }
    }()
    if let state {
        MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() })
    }
}

#Preview("Came Before", traits: .previewCatalog) {
    let prefill = {
        var prefill = MeterSwapFeature.Prefill(date: .now)
        prefill.position = .cameBefore
        prefill.serialNumber = "1ESY1160098765"
        return prefill
    }()
    let state = MeterSwapFeature.State(
        meter: Meter(id: UUID(1), name: "Electricity", kind: .electricity),
        currentDevice: MeterDevice(id: UUID(1), meterID: UUID(1), serialNumber: "1ESY1160123456", integerDigits: 6, fractionDigits: 1, installedAt: .now),
        registers: [Register(id: UUID(1), meterID: UUID(1), name: "Total", unit: .wattHour)],
        prefill: prefill
    )
    MeterSwapView(store: Store(initialState: state) { MeterSwapFeature() })
}
