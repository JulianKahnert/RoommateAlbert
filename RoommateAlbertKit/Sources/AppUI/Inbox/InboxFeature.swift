import ComposableArchitecture
import Logging
import Models
import SQLiteData
import SwiftUI

private let logger = Logger(label: "Inbox")

/// The review tab: suggestions from photos, each confirmed with one tap, edited, or rejected.
///
/// Nothing enters the history without a tap here (ADR-004); "Search Photos" runs the scan that
/// fills the queue while the app is open, and the search at night takes over what stays unsearched
/// (ADR-017). Review asks for photo access when it first appears. "Add Photos" runs the same pipeline over photos picked by hand, next to a search.
/// Photos with another number than their meter's ask whether the meter was replaced, another
/// meter was added, or it is not the user's meter (``InboxRequest/ReplacementCard``).
@Reducer
public struct InboxFeature {
    @Reducer
    public enum Destination {
        case additionalMeter(MeterFormFeature)
        case alert(AlertState<Never>)
        case edit(CandidateEditFeature)
        case replacement(MeterSwapFeature)
        case serialNumberChoice(ConfirmationDialogState<SerialNumberChoice>)
    }

    /// The new meter's number, picked among those a photo with several shows.
    @CasePathable
    public enum SerialNumberChoice: Equatable, Sendable {
        case number(String)
        case noneOfThese
    }

    @ObservableState
    public struct State: Equatable {
        public var access = PhotoAccess.unknown
        /// Suggestions whose readings are being written; a second tap must not write them twice.
        public var confirming: Set<PhotoCandidate.ID> = []
        @Presents public var destination: Destination.State?
        @Fetch(InboxRequest()) public var inbox = InboxRequest.Value()
        /// Photos earlier searches cached are being compared with new reference photos.
        public var isRematching = false
        /// Open suggestions are being read again with what their devices know now.
        public var isRereading = false
        /// Photos picked while an earlier pick runs; they run one after another.
        public var pendingPicks: [PendingPick] = []
        /// The replacement sheet waiting for the user to pick the new meter's number.
        public var pendingReplacement: MeterSwapFeature.State?
        /// What the picks of a queue found so far, shown once the last of them ends.
        public var pickQueueFailure: String?
        public var pickQueueSummary: PhotoScanSummary?
        /// Reference photos added while a re-match runs; the next re-match compares with them.
        public var pendingRematch: Set<MeterReference.ID> = []
        /// Devices whose readings changed since the last re-read started; the next one reads them.
        public var pendingReread: Set<MeterDevice.ID> = []
        public var photos: [PhotoCandidate.ID: Data] = [:]
        public var pick = PickStatus.idle
        /// The question whose photo is being read for the sheet an answer opens.
        public var preparingReplacement: InboxRequest.ReplacementCard.ID?
        /// The device of the suggestion a re-read left out because it was open for editing; read
        /// again when the sheet closes without a confirmation.
        public var rereadAfterEdit: MeterDevice.ID?
        /// A scheduled search ran in the background, where the language model is rate limited; the next
        /// time the app becomes active, every open suggestion is read again.
        @Shared(.appStorage("rereadAfterScheduledSearch")) public var rereadAfterScheduledSearch = false
        /// The running search was started by the system, so its end marks the open suggestions for a re-read.
        public var isScheduledSearchRunning = false
        public var scan = ScanStatus.idle

        public init() {}
    }

    public enum ScanStatus: Equatable, Sendable {
        case idle
        /// `nil` until the scan reports how many photos it looks at.
        case running(PhotoScanProgress?)
        case finished(PhotoScanSummary)
        /// The system or the user ended the search early; the next one continues with the photos left.
        case interrupted(PhotoScanProgress?)
        /// The error's localized description.
        case failed(String)
        /// A search was tapped without access to the photos; the row says why nothing runs.
        case noAccess

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    /// Photos picked by hand on their way through the pipeline, independent of a search.
    public enum PickStatus: Equatable, Sendable {
        case idle
        /// `nil` until the pipeline reports how many photos it looks at.
        case running(PhotoScanProgress?)
        case added(PhotoScanSummary)
        /// The error's localized description.
        case failed(String)

        var isRunning: Bool {
            if case .running = self { return true }
            return false
        }
    }

    /// Photos picked by hand, waiting for the pick before them.
    public struct PendingPick: Equatable, Sendable {
        public var localIdentifiers: [String]
        public var fallbackMeterID: Meter.ID?
    }

    public enum Action {
        case accessLoaded(Result<PhotoLibraryAuthorization, any Error>)
        /// The access row's button for the case that iOS has never asked.
        case accessRequestButtonTapped
        case additionalMeterButtonTapped(InboxRequest.ReplacementCard.ID)
        case additionalMeterPrepared(MeterFormFeature.State)
        case appBecameActive
        /// The scene left the foreground: a search the user started ends as interrupted; the search at night continues it.
        case appMovedToBackground
        case confirmButtonTapped(PhotoCandidate.ID)
        case confirmFailed(PhotoCandidate.ID, any Error)
        case destination(PresentationAction<Destination.Action>)
        /// A device row changed, say a swap recorded on another phone: open suggestions follow it.
        case devicesChanged
        case editButtonTapped(PhotoCandidate.ID)
        case notMyMeterButtonTapped(InboxRequest.ReplacementCard.ID)
        case photoLoaded(PhotoCandidate.ID, Data)
        case photoRequested(PhotoCandidate.ID)
        case referencesAdded(Set<MeterReference.ID>)
        case referencesLoaded(Set<MeterReference.ID>)
        /// From the picker in this tab, or from a meter's detail with that meter as the fallback.
        case photosPicked([String], fallbackMeterID: Meter.ID?)
        case pickAccessResolved(Result<PhotoLibraryAuthorization, any Error>, [String], fallbackMeterID: Meter.ID?)
        case pickedPhotosEvent(PhotoScanEvent)
        case pickFailed(any Error)
        /// Readings of these devices were added, changed or deleted.
        case readingsChanged(Set<MeterDevice.ID>)
        case rejectButtonTapped(PhotoCandidate.ID)
        case rematchFinished(Result<PhotoScanSummary, any Error>)
        case rematchRequested
        case replacementButtonTapped(InboxRequest.ReplacementCard.ID)
        case replacementPhotoUnreadable(any Error)
        /// `nil` for a meter without a current device to replace.
        case replacementPrepared(MeterSwapFeature.State?)
        case replacementUnavailable(any Error)
        case rereadDebounced
        case rereadDevicesLoaded(Set<MeterDevice.ID>)
        case rereadFinished(Result<PhotoRereadSummary, any Error>)
        case rereadRequested
        case scanAccessResolved(Result<PhotoLibraryAuthorization, any Error>)
        case scanButtonTapped
        case scanCancelButtonTapped
        case scanEvent(PhotoScanEvent)
        case scanFailed(any Error)
        /// The system or the user ended the search before it finished.
        case scanInterrupted
        /// The system started a scheduled search; the job ends with it.
        case scheduledSearchStarted(ScheduledSearchJob)
        case scheduledSearchAccessResolved(Result<PhotoLibraryAuthorization, any Error>, ScheduledSearchJob)
        case serialNumberChoicesFound(MeterSwapFeature.State, [String])
        case task
        case writeFailed(any Error)
    }

    private enum CancelID {
        case rereadDebounce
        case scan
    }

    @Dependency(\.continuousClock) var clock
    @Dependency(\.defaultDatabase) var database
    @Dependency(PhotoLibraryClient.self) var photoLibrary
    @Dependency(MeterRecognizer.self) var recognizer
    @Dependency(PhotoScanClient.self) var scanner
    @Dependency(ScheduledSearchClient.self) var scheduledSearch
    @Dependency(\.uuid) var uuid

    public init() {}

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .accessLoaded(result):
                state.access = Self.access(result)
                if state.scan == .noAccess, state.access.isGranted {
                    state.scan = .idle
                }
                return scheduleNextSearch(state.access)

            case .accessRequestButtonTapped:
                return requestAccess()

            case let .additionalMeterButtonTapped(id):
                guard state.preparingReplacement == nil, let card = state.inbox.replacementCards.first(where: { $0.id == id }) else {
                    return .none
                }
                state.preparingReplacement = id
                let registerID = uuid()
                return .run { [photoLibrary, recognizer] send in
                    let processed = try await card.referencePhoto(photoLibrary: photoLibrary, recognizer: recognizer)
                    var form = MeterFormFeature.State(firstRegisterID: registerID)
                    form.apply(card, processed)
                    await send(.additionalMeterPrepared(form))
                } catch: { error, send in
                    await send(.replacementPhotoUnreadable(error))
                }

            case let .additionalMeterPrepared(form):
                state.preparingReplacement = nil
                // Another card's sheet the user opened while the photo loaded stays open.
                guard state.destination == nil else { return .none }
                state.destination = .additionalMeter(form)
                return .none

            case .appBecameActive:
                guard state.rereadAfterScheduledSearch else { return .none }
                state.$rereadAfterScheduledSearch.withLock { $0 = false }
                return rereadOpenSuggestions()

            case .appMovedToBackground:
                // The search at night runs in the background by design and ends by its own expiry.
                guard state.scan.isRunning, !state.isScheduledSearchRunning else { return .none }
                return .send(.scanCancelButtonTapped)

            case let .confirmButtonTapped(id):
                guard !state.confirming.contains(id), let card = state.inbox.cards.first(where: { $0.id == id }) else {
                    return .none
                }
                guard card.isConfirmableWithOneTap, let device = card.device else {
                    // A flagged or incomplete suggestion loses the one-tap path and opens for correction.
                    state.destination = .edit(CandidateEditFeature.State(card: card, photo: state.photos[id]))
                    return .none
                }
                let readings = card.values.compactMap { proposed in
                    proposed.register.map { register in
                        Reading(
                            id: uuid(),
                            registerID: register.id,
                            deviceID: device.id,
                            value: proposed.value,
                            readAt: card.candidate.capturedAt,
                            source: .photo,
                            photoCloudIdentifier: card.candidate.photoCloudIdentifier
                        )
                    }
                }
                let confirmation = CandidateConfirmation(candidate: card.candidate, deviceID: device.id, readings: readings, referenceID: uuid())
                state.confirming.insert(id)
                return .run { _ in
                    try await confirmation.save()
                    if !confirmation.readings.isEmpty { await ReviewPrompt.readingsEntered() }
                    await Self.addPhotos(confirmation)
                } catch: { error, send in
                    await send(.confirmFailed(id, error))
                }

            case let .confirmFailed(id, error):
                state.confirming.remove(id)
                state.destination = .alert(.savingFailed(error))
                return .none

            case let .destination(.presented(.edit(.delegate(.confirmed(confirmation))))):
                // Its new reading re-reads the device through `readingsChanged`.
                state.rereadAfterEdit = nil
                return .run { _ in
                    if !confirmation.readings.isEmpty { await ReviewPrompt.readingsEntered() }
                    await Self.addPhotos(confirmation)
                }

            case let .destination(.presented(.serialNumberChoice(choice))):
                guard var sheet = state.pendingReplacement else { return .none }
                state.pendingReplacement = nil
                state.preparingReplacement = nil
                if case let .number(number) = choice {
                    sheet.prefill.serialNumber = number
                    sheet.serialNumber = number
                }
                state.destination = .replacement(sheet)
                return .none

            case .destination(.dismiss):
                // The choice of number closed without one: no sheet opens.
                if state.destination?.serialNumberChoice != nil {
                    state.pendingReplacement = nil
                    state.preparingReplacement = nil
                }
                guard let deviceID = state.rereadAfterEdit else { return .none }
                state.rereadAfterEdit = nil
                // Closed here already, so the re-read no longer leaves the suggestion out.
                state.destination = nil
                state.pendingReread.insert(deviceID)
                return startReread(&state)

            case .destination:
                return .none

            case let .editButtonTapped(id):
                guard let card = state.inbox.cards.first(where: { $0.id == id }) else { return .none }
                state.destination = .edit(CandidateEditFeature.State(card: card, photo: state.photos[id]))
                return .none

            case let .notMyMeterButtonTapped(id):
                guard let card = state.inbox.replacementCards.first(where: { $0.id == id }) else { return .none }
                let candidateIDs = card.candidates.map(\.id)
                return .run { [database] _ in
                    try await database.write { db in try PhotoCandidate.dismiss(candidateIDs, db) }
                } catch: { error, send in
                    await send(.writeFailed(error))
                }

            case let .photoLoaded(id, data):
                state.photos[id] = data
                return .none

            case let .photoRequested(id):
                let candidate = state.inbox.cards.first { $0.id == id }?.candidate ?? state.inbox.replacementCards.first { $0.id == id }?.earliest
                guard state.photos[id] == nil, let cloudIdentifier = candidate?.photoCloudIdentifier else { return .none }
                return .run { [photoLibrary] send in
                    guard let localIdentifier = try await photoLibrary.localIdentifier(cloudIdentifier) else { return }
                    await send(.photoLoaded(id, try await photoLibrary.image(localIdentifier, 900)))
                } catch: { error, _ in
                    logger.error("Loading a suggestion's photo failed", error: error)
                }

            case let .referencesAdded(referenceIDs), let .referencesLoaded(referenceIDs):
                state.pendingRematch.formUnion(referenceIDs)
                return startRematch(&state)

            case let .photosPicked(localIdentifiers, fallbackMeterID):
                guard !localIdentifiers.isEmpty else { return .none }
                let pick = PendingPick(localIdentifiers: localIdentifiers, fallbackMeterID: fallbackMeterID)
                guard !state.pick.isRunning else {
                    state.pendingPicks.append(pick)
                    return .none
                }
                return startPick(pick, &state)

            case let .pickAccessResolved(result, localIdentifiers, fallbackMeterID):
                state.access = Self.access(result)
                switch state.access {
                case .status(.denied), .status(.notDetermined):
                    state.pick = .idle
                    return pickEnded(&state)

                case .status(.authorized), .status(.limited), .unavailable, .unknown:
                    return .run { [scanner] send in
                        for try await event in scanner.scanPhotos(localIdentifiers, fallbackMeterID) {
                            await send(.pickedPhotosEvent(event))
                        }
                    } catch: { error, send in
                        await send(.pickFailed(error))
                    }
                }

            case let .pickedPhotosEvent(.progress(progress)):
                state.pick = .running(progress)
                return .none

            case let .pickedPhotosEvent(.finished(summary)):
                state.pick = .added(summary)
                return pickEnded(&state)

            case let .pickFailed(error):
                state.pick = .failed(error.localizedDescription)
                logger.error("Adding picked photos failed", error: error)
                return pickEnded(&state)

            case .devicesChanged:
                return reconcileDevices()

            case let .readingsChanged(deviceIDs):
                state.pendingReread.formUnion(deviceIDs)
                // A row of confirmations becomes one re-read instead of one per tap.
                return .run { [clock] send in
                    try await clock.sleep(for: .seconds(2))
                    await send(.rereadDebounced)
                }
                .cancellable(id: CancelID.rereadDebounce, cancelInFlight: true)

            case let .rejectButtonTapped(id):
                return .run { [database] _ in
                    try await database.write { db in try PhotoCandidate.dismiss([id], db) }
                } catch: { error, send in
                    await send(.writeFailed(error))
                }

            case let .rematchFinished(result):
                state.isRematching = false
                switch result {
                case let .success(summary):
                    logger.info("Re-match finished", metadata: ["scannedPhotos": "\(summary.scannedPhotos)", "newCandidates": "\(summary.newCandidates)"])

                case let .failure(error):
                    logger.error("Matching searched photos with new reference photos failed", error: error)
                }
                return .merge(startRematch(&state), startReread(&state), reconcileDevices())

            case .rematchRequested:
                return .run { [database] send in
                    let referenceIDs = try await database.read { db in try MeterReference.select(\.id).fetchAll(db) }
                    await send(.referencesLoaded(Set(referenceIDs)))
                } catch: { error, _ in
                    logger.error("Reading the reference photos failed", error: error)
                }

            case let .replacementButtonTapped(id):
                guard state.preparingReplacement == nil, let card = state.inbox.replacementCards.first(where: { $0.id == id }) else {
                    return .none
                }
                state.preparingReplacement = id
                return .run { [database, photoLibrary, recognizer] send in
                    let processed: MeterFormFeature.ProcessedPhoto
                    do {
                        processed = try await card.referencePhoto(photoLibrary: photoLibrary, recognizer: recognizer)
                    } catch {
                        await send(.replacementPhotoUnreadable(error))
                        return
                    }
                    let prefill = MeterSwapFeature.Prefill.answering(card, with: processed)
                    let sheet = try await database.read { db in try MeterSwapFeature.State.recording(card.meter.id, prefill: prefill, in: db) }
                    let numbers = card.serialNumber == nil ? card.numbers(on: processed) : []
                    if let sheet, numbers.count > 1 {
                        await send(.serialNumberChoicesFound(sheet, numbers))
                    } else {
                        await send(.replacementPrepared(sheet))
                    }
                } catch: { error, send in
                    logger.error("Opening a meter replacement from the review failed", error: error)
                    await send(.replacementUnavailable(error))
                }

            case let .replacementPhotoUnreadable(error):
                state.preparingReplacement = nil
                logger.error("Reading a new meter's photo failed", error: error)
                // A sheet the user opened while the photo loaded stays, as on success.
                if state.destination == nil {
                    state.destination = .alert(.photoUnreadable(error))
                }
                return .none

            case let .replacementPrepared(sheet):
                state.preparingReplacement = nil
                // Another card's sheet the user opened while the photo loaded stays open.
                guard state.destination == nil else { return .none }
                if let sheet {
                    state.destination = .replacement(sheet)
                } else {
                    logger.warning("A meter without a current device was asked about a replacement")
                    state.destination = .alert(.replacementUnavailable(nil))
                }
                return .none

            case let .replacementUnavailable(error):
                state.preparingReplacement = nil
                if state.destination == nil {
                    state.destination = .alert(.replacementUnavailable(error))
                }
                return .none

            case .rereadDebounced:
                return startReread(&state)

            case let .rereadDevicesLoaded(deviceIDs):
                state.pendingReread.formUnion(deviceIDs)
                return startReread(&state)

            case let .rereadFinished(result):
                state.isRereading = false
                switch result {
                case let .success(summary):
                    logger.info("Re-read finished", metadata: ["examined": "\(summary.examined)", "changed": "\(summary.changed)", "failed": "\(summary.failed)"])

                case let .failure(error):
                    logger.error("Reading open suggestions again failed", error: error)
                }
                return startReread(&state)

            case .rereadRequested:
                return rereadOpenSuggestions()

            case let .scanAccessResolved(result):
                state.access = Self.access(result)
                switch state.access {
                case .status(.denied), .status(.notDetermined):
                    // Nothing to search; the row says why and the access row links to Settings.
                    state.scan = .noAccess
                    return startReread(&state)

                case .status(.authorized), .status(.limited), .unavailable, .unknown:
                    // An unreadable status is no reason to skip: the scan reports its own failure.
                    return .merge(scheduleNextSearch(state.access), runSearch { .foreground })
                }

            case .scanButtonTapped:
                if state.scan.isRunning { return .none }
                state.scan = .running(nil)
                // Asked here rather than at launch, when the user sees what the photos are for.
                return .run { [photoLibrary] send in
                    await send(.scanAccessResolved(Result { try await Self.authorization(photoLibrary) }))
                }

            case .scanCancelButtonTapped:
                guard case let .running(progress) = state.scan else { return .none }
                // As an expiry does: the next search continues with the photos this one left.
                state.scan = .interrupted(progress)
                logger.info("Photo search cancelled", metadata: ["processed": "\(progress?.processed ?? 0)"])
                endScheduledSearch(&state)
                return .merge(.cancel(id: CancelID.scan), startReread(&state), reconcileDevices())

            case let .scanEvent(.progress(progress)):
                state.scan = .running(progress)
                return .none

            case let .scanEvent(.finished(summary)):
                state.scan = .finished(summary)
                endScheduledSearch(&state)
                return .merge(startReread(&state), reconcileDevices())

            case let .scanFailed(error):
                state.scan = .failed(error.localizedDescription)
                logger.error("The photo scan failed", error: error)
                endScheduledSearch(&state)
                return .merge(startReread(&state), reconcileDevices())

            case .scanInterrupted:
                guard case let .running(progress) = state.scan else { return .none }
                state.scan = .interrupted(progress)
                logger.info("The photo scan was ended early", metadata: ["processed": "\(progress?.processed ?? 0)"])
                endScheduledSearch(&state)
                return .merge(startReread(&state), reconcileDevices())

            case let .scheduledSearchStarted(job):
                if state.scan.isRunning {
                    // The system just used up the pending request, so this run submits the next one itself.
                    return .merge(.run { _ in await job.finish(true) }, scheduleNextSearch(state.access))
                }
                logger.info("Scheduled photo search started")
                state.scan = .running(nil)
                // Never `Self.authorization(_:)`: its permission prompt cannot appear in the background.
                return .run { [photoLibrary] send in
                    await send(.scheduledSearchAccessResolved(Result { try await photoLibrary.authorizationStatus() }, job))
                }

            case let .scheduledSearchAccessResolved(result, job):
                state.access = Self.access(result)
                switch state.access {
                case .status(.denied), .status(.notDetermined):
                    // Nothing is submitted, so scheduled runs stop until access is granted again.
                    state.scan = .idle
                    return .merge(.run { _ in await job.finish(true) }, startReread(&state))

                case .status(.authorized), .status(.limited), .unavailable, .unknown:
                    state.isScheduledSearchRunning = true
                    state.$rereadAfterScheduledSearch.withLock { $0 = true }
                    // Submitted at the start: an expired task may leave the app suspended before an end runs.
                    return .merge(scheduleNextSearch(state.access), runSearch { job })
                }

            case let .serialNumberChoicesFound(sheet, numbers):
                guard state.destination == nil else {
                    state.preparingReplacement = nil
                    return .none
                }
                state.pendingReplacement = sheet
                state.destination = .serialNumberChoice(.serialNumberChoice(numbers))
                return .none

            case .task:
                return loadAccess()

            case let .writeFailed(error):
                state.destination = .alert(.savingFailed(error))
                return .none
            }
        }
        .ifLet(\.$destination, action: \.destination)
    }

    private static func access(_ result: Result<PhotoLibraryAuthorization, any Error>) -> PhotoAccess {
        switch result {
        case let .success(authorization):
            return .status(authorization)

        case let .failure(error):
            logger.error("Reading the photo library authorization failed", error: error)
            return .unavailable
        }
    }

    /// Marks the suggestions the ended search wrote for a re-read: the app may have been active, and cleared the flag, meanwhile.
    private func endScheduledSearch(_ state: inout State) {
        guard state.isScheduledSearchRunning else { return }
        state.isScheduledSearchRunning = false
        state.$rereadAfterScheduledSearch.withLock { $0 = true }
    }

    /// Only with access the user granted; a scheduled run never asks.
    private func scheduleNextSearch(_ access: PhotoAccess) -> Effect<Action> {
        guard access.isGranted else { return .none }
        return .run { [scheduledSearch] _ in scheduledSearch.schedule() }
    }

    private func runSearch(_ makeJob: @escaping @Sendable () -> ScheduledSearchJob) -> Effect<Action> {
        .run { [scanner] send in
            let job = makeJob()
            // In here, not in `catch:`: TCA skips `catch:` for a cancelled effect.
            do {
                let finished = try await Self.search(scanner, expiringWith: job, send: send)
                await job.finish(finished)
                if !finished {
                    await send(.scanInterrupted)
                }
            } catch {
                await job.finish(false)
                throw error
            }
        } catch: { error, send in
            await send(.scanFailed(error))
        }
        .cancellable(id: CancelID.scan, cancelInFlight: true)
    }

    private func rereadOpenSuggestions() -> Effect<Action> {
        .run { [database] send in
            let deviceIDs = try await database.read { db in
                try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.open) }.select(\.deviceID).fetchAll(db)
            }
            await send(.rereadDevicesLoaded(Set(deviceIDs.compactMap(\.self))))
        } catch: { error, _ in
            logger.error("Reading the devices with open suggestions failed", error: error)
        }
    }

    // One at a time: references added meanwhile wait in `pendingRematch` for the next run.
    private func startRematch(_ state: inout State) -> Effect<Action> {
        guard !state.isRematching, !state.pendingRematch.isEmpty else { return .none }
        let referenceIDs = state.pendingRematch
        state.pendingRematch = []
        state.isRematching = true
        return .run { [scanner] send in
            await send(.rematchFinished(Result { try await scanner.rematch(referenceIDs: referenceIDs) }))
        }
    }

    // One at a time, like the re-match. The suggestion open for editing stays as the sheet shows it.
    // A search, pick or re-match reads the catalog once at its start, so the re-read waits for it:
    // the suggestions it writes meanwhile carry the old history too.
    private func startReread(_ state: inout State) -> Effect<Action> {
        guard
            !state.isRereading, !state.scan.isRunning, !state.pick.isRunning, !state.isRematching, !state.pendingReread.isEmpty
        else { return .none }
        let deviceIDs = state.pendingReread
        let edited = state.destination?.edit?.candidate
        let editedIDs = Set([edited?.id].compactMap(\.self))
        if let deviceID = edited?.deviceID, deviceIDs.contains(deviceID) {
            state.rereadAfterEdit = deviceID
        }
        state.pendingReread = []
        state.isRereading = true
        logger.info("Re-reading suggestions", metadata: ["devices": "\(deviceIDs.count)"])
        return .run { [scanner] send in
            await send(.rereadFinished(Result { try await scanner.reread(devices: deviceIDs, excluding: editedIDs) }))
        }
    }

    private func startPick(_ pick: PendingPick, _ state: inout State) -> Effect<Action> {
        state.pick = .running(nil)
        // Reading a picked photo needs library access, even though the picker itself does not.
        return .run { [photoLibrary] send in
            await send(
                .pickAccessResolved(
                    Result { try await Self.authorization(photoLibrary) },
                    pick.localIdentifiers,
                    fallbackMeterID: pick.fallbackMeterID
                )
            )
        }
    }

    /// Starts the photos picked next, or shows what the whole queue found and starts the re-read the picks held back.
    private func pickEnded(_ state: inout State) -> Effect<Action> {
        switch state.pick {
        case let .added(summary):
            state.pickQueueSummary = state.pickQueueSummary.map { $0.adding(summary) } ?? summary

        case let .failed(message):
            state.pickQueueFailure = state.pickQueueFailure ?? message

        case .idle, .running:
            break
        }
        guard state.pendingPicks.isEmpty else { return startPick(state.pendingPicks.removeFirst(), &state) }
        if let failure = state.pickQueueFailure {
            state.pick = .failed(failure)
        } else if let summary = state.pickQueueSummary {
            state.pick = .added(summary)
        }
        state.pickQueueFailure = nil
        state.pickQueueSummary = nil
        return .merge(startReread(&state), reconcileDevices())
    }

    // A pass writes its suggestions with the devices of its start; a swap recorded meanwhile, here or
    // on another phone, would leave them on the old device.
    private func reconcileDevices() -> Effect<Action> {
        .run { [database] send in
            let changed = try await database.write { db in try DeviceSwap.reconcile(db) }
            if !changed.isEmpty {
                await send(.readingsChanged(changed))
            }
        } catch: { error, _ in
            logger.error("Moving suggestions to the device of their date failed", error: error)
        }
    }

    /// Runs the search until it finishes or the job expires; returns whether it finished.
    private static func search(_ scanner: PhotoScanClient, expiringWith job: ScheduledSearchJob, send: Send<Action>) async throws -> Bool {
        try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                for try await event in scanner.scan() {
                    await send(.scanEvent(event))
                }
                // A cancelled stream ends quietly, which must not read as a finished search.
                try Task.checkCancellation()
                return true
            }
            group.addTask {
                try await job.expired()
                return false
            }
            let finished = try await group.next() ?? false
            group.cancelAll()
            return finished
        }
    }

    /// The current authorization, after the permission prompt while it is not determined yet.
    private static func authorization(_ photoLibrary: PhotoLibraryClient) async throws -> PhotoLibraryAuthorization {
        let authorization = try await photoLibrary.authorizationStatus()
        guard authorization == .notDetermined else { return authorization }
        return try await photoLibrary.requestAuthorization()
    }

    /// Review's first appearance asks while iOS never has; every other status is only read.
    private func loadAccess() -> Effect<Action> {
        .run { [photoLibrary] send in
            let status = await Result { try await photoLibrary.authorizationStatus() }
            await send(.accessLoaded(status))
            guard case .success(.notDetermined) = status else { return }
            await send(.accessLoaded(Result { try await photoLibrary.requestAuthorization() }))
        }
    }

    private func requestAccess() -> Effect<Action> {
        .run { [photoLibrary] send in
            await send(.accessLoaded(Result { try await photoLibrary.requestAuthorization() }))
        }
    }

    // The readings are saved by now; a photo that cannot be loaded only costs the readings' photos
    // and one reference image.
    private static func addPhotos(_ confirmation: CandidateConfirmation) async {
        do {
            try await confirmation.addReadingPhotos()
        } catch {
            logger.error("Storing a confirmed photo with its readings failed", error: error)
        }
        do {
            try await confirmation.addReference()
        } catch {
            logger.error("Adding a confirmed photo as reference failed", error: error)
        }
    }
}

extension InboxFeature.Destination.State: Equatable {}

extension AlertState {
    /// `nil` when the meter has no current device to replace.
    static func replacementUnavailable(_ error: (any Error)?) -> Self {
        AlertState {
            TextState("The meter replacement could not be opened", bundle: .module)
        } message: {
            error.map { TextState($0.localizedDescription) } ?? TextState("The meter has no current device.", bundle: .module)
        }
    }
}

extension ConfirmationDialogState where Action == InboxFeature.SerialNumberChoice {
    static func serialNumberChoice(_ numbers: [String]) -> Self {
        ConfirmationDialogState(titleVisibility: .visible) {
            TextState("Which serial number does the new meter have?", bundle: .module)
        } actions: {
            for number in numbers {
                ButtonState(action: .number(number)) { TextState(number) }
            }
            ButtonState(action: .noneOfThese) { TextState("None of These", bundle: .module) }
            ButtonState(role: .cancel) { TextState("Cancel", bundle: .module) }
        }
    }
}

private extension PhotoScanSummary {
    func adding(_ other: Self) -> Self {
        Self(
            scannedPhotos: scannedPhotos + other.scannedPhotos,
            newCandidates: newCandidates + other.newCandidates,
            failedPhotos: failedPhotos + other.failedPhotos,
            photosWithoutCaptureDate: photosWithoutCaptureDate + other.photosWithoutCaptureDate,
            photosAlreadyInReview: photosAlreadyInReview + other.photosAlreadyInReview,
            photosAlreadyRead: photosAlreadyRead + other.photosAlreadyRead
        )
    }
}

struct InboxView: View {
    @Bindable var store: StoreOf<InboxFeature>

    var body: some View {
        NavigationStack {
            List {
                if showsStatus {
                    Section {
                        if store.scan != .idle {
                            ScanRow(status: store.scan) { store.send(.scanCancelButtonTapped) }
                        }
                        if store.pick != .idle {
                            PickRow(status: store.pick, hasLimitedAccess: store.access == .status(.limited))
                        }
                        if showsAccessRow {
                            PhotoAccessRow(access: store.access) { store.send(.accessRequestButtonTapped) }
                                .labelStyle(.tintedIcon)
                        }
                    }
                }
                if store.inbox.cards.isEmpty, store.inbox.replacementCards.isEmpty {
                    ContentUnavailableView {
                        Label { Text("Nothing to Review", bundle: .module) } icon: { Image(systemName: "tray") }
                    } description: {
                        VStack(spacing: 8) {
                            Text("Take photos of your meters with the Camera app. Search Photos finds the readings in them.", bundle: .module)
                            Text("At night, while your device charges, Roommate Albert also searches for new meter photos.", bundle: .module)
                        }
                    }
                }
                // First: a replacement recorded here settles the later photos of the new meter.
                ForEach(store.inbox.replacementCards) { card in
                    Section {
                        ReplacementCardView(
                            card: card,
                            photo: store.photos[card.id],
                            isPreparing: store.preparingReplacement == card.id,
                            onReplacement: { store.send(.replacementButtonTapped(card.id)) },
                            onAdditionalMeter: { store.send(.additionalMeterButtonTapped(card.id)) },
                            onNotMyMeter: { store.send(.notMyMeterButtonTapped(card.id)) }
                        )
                        .task { store.send(.photoRequested(card.id)) }
                    }
                }
                ForEach(store.inbox.cards) { card in
                    Section {
                        CandidateCardView(
                            card: card,
                            photo: store.photos[card.id],
                            isConfirming: store.confirming.contains(card.id),
                            onConfirm: { store.send(.confirmButtonTapped(card.id)) },
                            onEdit: { store.send(.editButtonTapped(card.id)) },
                            onReject: { store.send(.rejectButtonTapped(card.id)) }
                        )
                        .task { store.send(.photoRequested(card.id)) }
                    }
                }
            }
            .navigationTitle(Text("Review", bundle: .module))
            // The subtitle carries the background runs: a changing text moves no card, a row would.
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { store.send(.scanButtonTapped) } label: {
                        Label { Text("Search Photos", bundle: .module) } icon: { Image(systemName: "magnifyingglass") }
                    }
                    .disabled(store.scan.isRunning)
                    PhotoPickerButton(titleKey: "Add Photos", systemImage: "photo.badge.plus") {
                        store.send(.photosPicked($0, fallbackMeterID: nil))
                    }
                    .disabled(store.pick.isRunning)
                }
            }
            .task { await store.send(.task).finish() }
            #if os(iOS)
                // A long search must not end with the display going dark.
                .onChange(of: store.scan.isRunning && !store.isScheduledSearchRunning) { _, keepsAwake in
                    UIApplication.shared.isIdleTimerDisabled = keepsAwake
                }
                .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            #endif
            .sheet(item: $store.scope(state: \.destination?.edit, action: \.destination.edit)) { store in
                CandidateEditView(store: store)
            }
            .sheet(item: $store.scope(state: \.destination?.replacement, action: \.destination.replacement)) { store in
                MeterSwapView(store: store)
                    .interactiveDismissDisabled()
            }
            .sheet(item: $store.scope(state: \.destination?.additionalMeter, action: \.destination.additionalMeter)) { store in
                MeterFormView(store: store)
                    .interactiveDismissDisabled()
            }
            .confirmationDialog($store.scope(state: \.destination?.serialNumberChoice, action: \.destination.serialNumberChoice))
            .alert($store.scope(state: \.destination?.alert, action: \.destination.alert))
        }
    }

    private var showsStatus: Bool {
        store.scan != .idle || store.pick != .idle || showsAccessRow
    }

    /// Full access needs no row; anything else limits what a search can find. Not while the status
    /// is still loading either, or every launch shows the row once and moves the cards below it.
    private var showsAccessRow: Bool {
        store.access != .status(.authorized) && store.access != .unknown
    }

    private var subtitle: Text {
        if store.isRematching {
            return Text("Looking for new suggestions…", bundle: .module)
        }
        if store.isRereading {
            return Text("Improving suggestions…", bundle: .module)
        }
        let total = store.inbox.count
        guard total > 0 else { return Text(verbatim: "") }
        let perMeter = store.inbox.countsPerMeter.map { "\($0.openCandidates) \($0.meter.name)" }
        // Formatted by the text, so the list's "and" follows the view's locale, not the system's.
        return Text("\(total) to Review · \(perMeter, format: .list(type: .and, width: .narrow))", bundle: .module)
    }
}

/// The progress and outcome of the last search; the toolbar's magnifying glass starts one.
private struct ScanRow: View {
    let status: InboxFeature.ScanStatus
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch status {
            case .idle:
                EmptyView()

            case .running(nil):
                HStack {
                    ProgressView()
                        .progressViewStyle(.linear)
                    cancelButton
                }

            case let .running(progress?):
                HStack {
                    ProgressView(value: Double(progress.processed), total: Double(max(progress.total, 1))) {
                        Text("Searching Photos · \(progress.processed) of \(progress.total)", bundle: .module)
                            .font(.subheadline)
                    }
                    cancelButton
                }

            case let .finished(summary):
                Text("Photos searched: \(summary.scannedPhotos) · New suggestions: \(summary.newCandidates)", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if summary.failedPhotos > 0 {
                    Text("\(summary.failedPhotos) photos could not be read. The next search tries them again.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                SkippedPhotosText(summary: summary)

            case .interrupted:
                Label {
                    Text("The search ended early. Search Photos picks up where it stopped, and so does tonight's search while your device charges.", bundle: .module)
                } icon: {
                    Image(systemName: "pause.circle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

            case .noAccess:
                Label {
                    Text("Search Photos needs access to your photos.", bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)

            case let .failed(message):
                Label {
                    Text("The search stopped: \(message)", bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel, action: onCancel) {
            Text("Cancel", bundle: .module)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
    }
}

/// The progress and outcome of the photos picked by hand; the toolbar's picker adds them.
private struct PickRow: View {
    let status: InboxFeature.PickStatus
    let hasLimitedAccess: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch status {
            case .idle:
                EmptyView()

            case .running(nil):
                ProgressView()
                    .progressViewStyle(.linear)

            case let .running(progress?):
                ProgressView(value: Double(progress.processed), total: Double(max(progress.total, 1))) {
                    Text("Photo \(progress.processed) of \(progress.total)", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

            case let .added(summary):
                Text("Photos searched: \(summary.scannedPhotos) · New suggestions: \(summary.newCandidates)", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if summary.failedPhotos > 0 {
                    Group {
                        Text("\(summary.failedPhotos) photos could not be opened.", bundle: .module)
                        if hasLimitedAccess {
                            Text("With limited access, Roommate Albert can only open the photos you selected.", bundle: .module)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
                SkippedPhotosText(summary: summary)

            case let .failed(message):
                Label {
                    Text("Adding the photos stopped: \(message)", bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
    }
}

/// The photos a search or an addition left out on purpose, and why.
private struct SkippedPhotosText: View {
    let summary: PhotoScanSummary

    var body: some View {
        if summary.photosWithoutCaptureDate > 0 {
            Text("\(summary.photosWithoutCaptureDate) photos have no capture date and were skipped. Screenshots and pictures from messengers often lack one.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.orange)
        }
        if summary.photosAlreadyInReview > 0 {
            Text("\(summary.photosAlreadyInReview) photos are already waiting for review.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if summary.photosAlreadyRead > 0 {
            Text("\(summary.photosAlreadyRead) photos already belong to a reading.", bundle: .module)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// One suggestion: the photo, the value as the largest line, the meter with how sure the match is, and the actions.
private struct CandidateCardView: View {
    let card: InboxRequest.CandidateCard
    let photo: Data?
    let isConfirming: Bool
    let onConfirm: () -> Void
    let onEdit: () -> Void
    let onReject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SuggestionPhoto(photo: photo, focus: card.candidate.readValues.first?.boundingBox)
            ForEach(Array(card.values.enumerated()), id: \.offset) { _, proposed in
                ProposedValueRow(proposed: proposed, scale: card.displayScale, fractionDigits: card.device?.fractionDigits ?? 0)
            }
            HStack(spacing: 8) {
                if let meter = card.meter {
                    MeterKindIcon(kind: meter.kind)
                    Text(meter.name)
                        .font(.subheadline.weight(.semibold))
                } else {
                    Text("Unknown meter", bundle: .module)
                        .font(.subheadline.weight(.semibold))
                }
                Text(card.candidate.capturedAt, format: .dateTime.day().month().year().hour().minute())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            TierLabel(tier: card.candidate.tier, distance: card.candidate.distance)
            actions
        }
        .disabled(isConfirming)
        .padding(.vertical, 4)
    }

    // Styled buttons take their own taps; plain buttons in a List row would all fire at once.
    @ViewBuilder
    private var actions: some View {
        if let gap = card.gap {
            Button(action: onEdit) {
                Group {
                    switch gap {
                    case .meter: Text("Choose Meter", bundle: .module)
                    case .value: Text("Enter Reading", bundle: .module)
                    case .register: Text("Choose Register", bundle: .module)
                    case .implausibleValue: Text("Correct", bundle: .module)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else {
            Button(action: onConfirm) {
                Text("Confirm", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        HStack {
            if card.isConfirmableWithOneTap {
                Button(action: onEdit) {
                    Text("Correct", bundle: .module)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            // Away from Confirm on purpose: rejecting is permanent, the photo never comes back.
            Button(role: .destructive, action: onReject) {
                Text("Reject", bundle: .module)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
        }
    }
}

/// A question about photos with another number: the oldest photo small, the question, the number, the answers.
private struct ReplacementCardView: View {
    let card: InboxRequest.ReplacementCard
    let photo: Data?
    let isPreparing: Bool
    let onReplacement: () -> Void
    let onAdditionalMeter: () -> Void
    let onNotMyMeter: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SuggestionPhoto(photo: photo, focus: card.earliest.readValues.first?.boundingBox, height: 72)
                    .frame(width: 72)
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        if card.isPreviousMeter {
                            Text("Old Meter for \(card.meter.name)?", bundle: .module)
                        } else {
                            Text("New Meter for \(card.meter.name)?", bundle: .module)
                        }
                    }
                    .font(.headline)
                    if let serialNumber = card.serialNumber {
                        Text(serialNumber)
                            .monospaced()
                            .font(.subheadline)
                            .accessibilityLabel(Text("Serial Number \(serialNumber)", bundle: .module))
                    } else {
                        Text("Looks like this meter, but shows several other serial numbers.", bundle: .module)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(card.earliest.capturedAt, format: .dateTime.day().month().year())
                        Text("Photos: \(card.candidates.count)", bundle: .module)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                ProgressView()
                    .opacity(isPreparing ? 1 : 0)
            }
            // Styled buttons take their own taps; plain buttons in a List row would all fire at once.
            Button(action: onReplacement) {
                Text("Record Meter Replacement", bundle: .module)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            HStack {
                Button(action: onAdditionalMeter) {
                    Text("Add as Another Meter", bundle: .module)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(role: .destructive, action: onNotMyMeter) {
                    Text("Not My Meter", bundle: .module)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
            }
        }
        .disabled(isPreparing)
        .padding(.vertical, 4)
    }
}

/// A suggestion's photo, zoomed to the value's box as the edit sheet is; the middle often shows the serial number.
private struct SuggestionPhoto: View {
    let photo: Data?
    let focus: CGRect?
    var height: CGFloat = 180

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.quaternary)
            if let photo {
                FocusedPhotoImage(data: photo, focus: focus)
            } else {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: height)
        .clipShape(.rect(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}

/// How the scan tied the photo to the meter (ADR-004): the number, the look of it, or only the user's pick.
private struct TierLabel: View {
    let tier: PhotoCandidate.Tier
    let distance: Double?

    var body: some View {
        switch tier {
        case .certain:
            Label { Text("Recognized by serial number", bundle: .module) } icon: { Image(systemName: "checkmark.seal.fill") }
                .font(.subheadline)
                .foregroundStyle(.green)

        // The pipeline leaves the distance out when no meter looked alike (`PhotoScan`).
        case .probable where distance == nil:
            Label { Text("Picked by hand", bundle: .module) } icon: { Image(systemName: "hand.point.up.left.fill") }
                .font(.subheadline)
                .foregroundStyle(.orange)

        case .probable:
            Label { Text("Recognized by appearance", bundle: .module) } icon: { Image(systemName: "questionmark.circle.fill") }
                .font(.subheadline)
                .foregroundStyle(.orange)

        case .rejected, .newDevice:
            EmptyView()
        }
    }
}

private struct ProposedValueRow: View {
    let proposed: InboxRequest.ProposedValue
    let scale: DisplayScale
    let fractionDigits: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if let register = proposed.register {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(register.name)
                            .foregroundStyle(.secondary)
                        if proposed.registerChosenByHistory {
                            Text("Register chosen by history", bundle: .module)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    ReadingValueText(value: proposed.value, scale: scale, fractionDigits: fractionDigits)
                        .font(.title.weight(.bold))
                } else {
                    // A problem on the card, not a failure: red like the plausibility hint.
                    Text("This meter has several registers. Choose the one this photo shows.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Spacer()
                    ReadingValueText(value: proposed.value, scale: scale, fractionDigits: fractionDigits)
                        .font(.title.weight(.bold))
                }
            }
            PlausibilityHint(plausibility: proposed.plausibility)
                .font(.footnote)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview(traits: .previewCatalog) {
    InboxView(store: Store(initialState: InboxFeature.State()) { InboxFeature() })
}

#Preview("Search running") {
    List {
        ScanRow(status: .running(PhotoScanProgress(processed: 12, total: 240))) {}
        ScanRow(status: .running(nil)) {}
    }
}

#Preview("New meter question") {
    let meter = Meter(id: UUID(1), name: "Electricity", kind: .electricity)
    let device = MeterDevice(id: UUID(1), meterID: meter.id, serialNumber: "4KRT0291756208", integerDigits: 6, fractionDigits: 0, installedAt: .distantPast)
    let question = PhotoCandidate(id: UUID(1), photoCloudIdentifier: "preview", capturedAt: .now, deviceID: device.id, readSerialNumber: "1ESY1160123456", tier: .newDevice, state: .open)
    List {
        ReplacementCardView(
            card: InboxRequest.ReplacementCard(candidates: [question], device: device, meter: meter, registers: [], serialNumber: "1ESY1160123456"),
            photo: nil,
            isPreparing: false,
            onReplacement: {},
            onAdditionalMeter: {},
            onNotMyMeter: {}
        )
        ReplacementCardView(
            card: InboxRequest.ReplacementCard(candidates: [question, question], device: device, meter: meter, registers: [], serialNumber: nil),
            photo: nil,
            isPreparing: true,
            onReplacement: {},
            onAdditionalMeter: {},
            onNotMyMeter: {}
        )
    }
}
