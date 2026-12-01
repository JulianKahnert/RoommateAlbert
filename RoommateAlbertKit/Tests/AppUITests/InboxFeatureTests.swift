@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    @MainActor
    @Suite(
        .dependencies {
            $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
            $0[PhotoLibraryClient.self].localIdentifier = { "local/\($0)" }
            $0[PhotoLibraryClient.self].image = { _, _ in Data([9]) }
            $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([7]), revision: 2) }
            $0[ScheduledSearchClient.self].schedule = {}
        }
    )
    struct InboxFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aCardNamesWhatKeepsItFromOneTap() throws {
            let inbox = InboxFeature.State().inbox
            var card = try #require(inbox.cards.first)
            #expect(card.gap == nil)
            #expect(inbox.cards[2].gap == .implausibleValue)

            card.values[0].register = nil
            #expect(card.gap == .register)
            card.values = []
            #expect(card.gap == .value)
            // Without a meter nothing else can be chosen, so it comes first.
            card.device = nil
            #expect(card.gap == .meter)
        }

        @Test func showsOneTapSuggestionsFirstThenOldestFirstButNeverRejectedOrDismissedOnes() {
            let inbox = InboxFeature.State().inbox

            #expect(inbox.cards.map(\.id) == [UUID(-1), UUID(-3), UUID(-2)])
            #expect(inbox.cards.map(\.isConfirmableWithOneTap) == [true, true, false])
            #expect(inbox.cards[2].values.map(\.plausibility) == [.decreasing])
            // The water photo names no register, but its meter has only one.
            #expect(inbox.cards[1].values.map(\.register?.id) == [UUID(-3)])
            #expect(inbox.countsPerMeter.map(\.meter.name) == ["Electricity", "Water"])
            #expect(inbox.countsPerMeter.map(\.openCandidates) == [2, 1])
        }

        @Test func confirmingWritesTheReadingsAndKeepsThePhotoAsReference() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].image = { _, maxPixelSize in
                    maxPixelSize == ReadingPhoto.maxPixelSize ? Data([20]) : Data([9])
                }
            }

            await store.send(.confirmButtonTapped(UUID(-1))) {
                $0.confirming = [UUID(-1)]
            }
            // A second tap before the card leaves the list writes nothing more.
            await store.send(.confirmButtonTapped(UUID(-1)))
            await store.finish()

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            let written = try await database.read { db in
                (
                    try Reading.where { $0.photoCloudIdentifier.eq("cloud-ht") }.fetchAll(db),
                    try PhotoCandidate.find(UUID(-1)).fetchOne(db)?.state,
                    try MeterReference.fetchAll(db),
                    try ReadingPhoto.fetchAll(db)
                )
            }
            expectNoDifference(
                written.0,
                [
                    Reading(
                        id: UUID(0),
                        registerID: UUID(-1),
                        deviceID: UUID(-1),
                        value: 1_300_000,
                        readAt: .utc(2025, 3, 2),
                        source: .photo,
                        photoCloudIdentifier: "cloud-ht"
                    )
                ]
            )
            #expect(written.1 == .confirmed)
            expectNoDifference(
                written.2,
                [MeterReference(id: UUID(1), deviceID: UUID(-1), image: Data([9]), featurePrint: Data([7]), visionRevision: 2, capturedAt: .utc(2025, 3, 2))]
            )
            expectNoDifference(
                written.3,
                [ReadingPhoto(id: UUID(2), readingID: UUID(0), image: Data([20]), boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06))]
            )
            try await store.state.$inbox.load()
            #expect(store.state.inbox.cards.map(\.id) == [UUID(-3), UUID(-2)])
        }

        @Test func aPhotoThatCannotBeLoadedStillSavesTheReadings() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].image = { _, _ in throw LibraryOffline() }
            }

            await store.send(.confirmButtonTapped(UUID(-1))) {
                $0.confirming = [UUID(-1)]
            }
            await store.finish()

            let written = try await database.read { db in
                (
                    try Reading.where { $0.photoCloudIdentifier.eq("cloud-ht") }.fetchCount(db),
                    try ReadingPhoto.fetchCount(db),
                    try MeterReference.fetchCount(db)
                )
            }
            #expect(written.0 == 1)
            #expect(written.1 == 0)
            #expect(written.2 == 0)
        }

        @Test func aReadingPhotoKeepsTheBoxOfItsRegistersValue() {
            let high = CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.05)
            let low = CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.05)
            let values = [
                PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1, boundingBox: high),
                PhotoCandidate.ReadValue(registerID: UUID(-2), value: 2, boundingBox: low)
            ]

            func reading(of registerID: Register.ID) -> Reading {
                Reading(id: UUID(-30), registerID: registerID, deviceID: UUID(-1), value: 1, readAt: .utc(2025, 3, 2), source: .photo)
            }

            #expect(values.boundingBox(for: reading(of: UUID(-2)), scales: CorrectedPhoto.scales) == low)
            // The edit sheet moved the value to a register the scan did not name.
            #expect(values.boundingBox(for: reading(of: UUID(-3)), scales: CorrectedPhoto.scales) == high)
            #expect([PhotoCandidate.ReadValue]().boundingBox(for: reading(of: UUID(-1)), scales: CorrectedPhoto.scales) == nil)
        }

        @Test func aPlausibilityViolationTakesAwayTheOneTapPath() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            let card = try #require(store.state.inbox.cards.first { $0.id == UUID(-2) })

            await store.send(.confirmButtonTapped(UUID(-2))) {
                $0.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            }

            let written = try await database.read { db in
                try Reading.where { $0.photoCloudIdentifier.eq("cloud-nt") }.fetchCount(db)
            }
            #expect(written == 0)
        }

        @Test func aCorrectedValueIsConfirmedFromTheEditSheet() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            let card = try #require(store.state.inbox.cards.first { $0.id == UUID(-2) })

            await store.send(.editButtonTapped(UUID(-2))) {
                $0.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            }
            #expect(store.state.destination?.edit?.values.map(\.text) == ["600"])
            #expect(store.state.destination?.edit?.values.map(\.suggestion) == ["600"])
            // Below NT's earlier reading: the hint shows before the suggestion is taken.
            #expect(try store.state.destination?.edit?.plausibility(of: #require(store.state.destination?.edit?.values.first)) == .decreasing)
            var values = try #require(store.state.destination?.edit?.values)
            values[id: 0]?.text = "620"
            await store.send(\.destination.edit.binding.values, values) {
                $0.destination?.modify(\.edit) { $0.values = values }
            }
            #expect(store.state.destination?.edit?.plausibility(of: values[0]) == .plausible)
            await store.send(\.destination.edit.saveButtonTapped) {
                $0.destination?.modify(\.edit) { $0.isSaving = true }
            }
            let confirmation = CandidateConfirmation(
                candidate: card.candidate,
                deviceID: UUID(-1),
                readings: [
                    Reading(
                        id: UUID(0),
                        registerID: UUID(-2),
                        deviceID: UUID(-1),
                        value: 620_000,
                        readAt: .utc(2025, 3, 3),
                        source: .photo,
                        photoCloudIdentifier: "cloud-nt"
                    )
                ],
                referenceID: UUID(1)
            )
            await store.receive(\.destination.edit.delegate.confirmed, confirmation)
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }
            await store.finish()

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            let written = try await database.read { db in
                (
                    try Reading.where { $0.photoCloudIdentifier.eq("cloud-nt") }.fetchAll(db),
                    try PhotoCandidate.find(UUID(-2)).fetchOne(db)?.state,
                    try MeterReference.fetchCount(db),
                    try ReadingPhoto.fetchAll(db)
                )
            }
            expectNoDifference(written.0, confirmation.readings)
            #expect(written.1 == .confirmed)
            #expect(written.2 == 1)
            expectNoDifference(written.3, [ReadingPhoto(id: UUID(2), readingID: UUID(0), image: Data([9]))])
        }

        @Test func aSuggestionFromAMegawattHourDisplayIsShownAndCorrectedInMegawattHours() async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update {
                    $0.displayUnit = MeterDevice.DisplayUnit.megawattHour
                    $0.fractionDigits = 3
                }
                .execute(db)
            }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            let card = try #require(store.state.inbox.cards.first { $0.id == UUID(-2) })
            let style = ReadingValue.style(fractionDigits: try #require(card.device?.fractionDigits)).locale(Locale(identifier: "en_US"))
            #expect(card.displayScale.measurement(600_000).formatted(style) == "0.600 MWh")

            await store.send(.editButtonTapped(UUID(-2)))
            #expect(store.state.destination?.edit?.values.map(\.text) == ["0.6"])
            var values = try #require(store.state.destination?.edit?.values)
            values[id: 0]?.text = "0.62"
            await store.send(\.destination.edit.binding.values, values)
            await store.send(\.destination.edit.saveButtonTapped)
            await store.receive(\.destination.dismiss)
            await store.finish()

            let written = try await database.read { db in try Reading.where { $0.photoCloudIdentifier.eq("cloud-nt") }.fetchAll(db) }
            #expect(written.map(\.value) == [620_000])
        }

        @Test func movingASuggestionToAnotherMeterAsksForItsRegister() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            let card = try #require(store.state.inbox.cards.first { $0.id == UUID(-3) })

            await store.send(.editButtonTapped(UUID(-3))) {
                $0.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            }
            await store.send(\.destination.edit.binding.meterID, UUID(-1)) {
                $0.destination?.modify(\.edit) {
                    $0.meterID = UUID(-1)
                    $0.values[id: 0]?.registerID = nil
                }
            }
            #expect(store.state.destination?.edit?.canSave == false)
        }

        @Test func rejectedPhotosAreNeverProposedAgain() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.rejectButtonTapped(UUID(-3)))
            await store.finish()

            try await store.state.$inbox.load()
            #expect(store.state.inbox.cards.map(\.id) == [UUID(-1), UUID(-2)])
            let state = try await database.read { db in try PhotoCandidate.find(UUID(-3)).fetchOne(db)?.state }
            #expect(state == .dismissed)
        }

        @Test func aRejectedPhotoIsMarkedSearchedSoOtherDevicesSkipItToo() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.rejectButtonTapped(UUID(-3)))
            await store.finish()

            let marker = try #require(SearchedPhoto.id(for: "cloud-water"))
            let markers = try await database.read { db in try SearchedPhoto.fetchAll(db) }
            #expect(markers == [SearchedPhoto(id: marker, photoCloudIdentifier: "cloud-water")])
        }

        @Test func searchingReportsProgressAndTheOutcome() async {
            let schedules = LockIsolated(0)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[ScheduledSearchClient.self].schedule = { schedules.withValue { $0 += 1 } }
                $0[PhotoScanClient.self].scan = {
                    AsyncThrowingStream { continuation in
                        continuation.yield(.progress(PhotoScanProgress(processed: 1, total: 2)))
                        continuation.yield(.progress(PhotoScanProgress(processed: 2, total: 2)))
                        continuation.yield(.finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 1)))
                        continuation.finish()
                    }
                }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            await store.receive(\.scanEvent) {
                $0.scan = .running(PhotoScanProgress(processed: 1, total: 2))
            }
            await store.receive(\.scanEvent) {
                $0.scan = .running(PhotoScanProgress(processed: 2, total: 2))
            }
            await store.receive(\.scanEvent) {
                $0.scan = .finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 1))
            }
            await store.finish()
            #expect(schedules.value == 1)
            #expect(store.state.rereadAfterScheduledSearch == false)
        }

        @Test func cancellingTheSearchEndsItEarly() async {
            let stream = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let streamEnded = LockIsolated(false)
            stream.continuation.onTermination = { _ in streamEnded.setValue(true) }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = { stream.stream }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            stream.continuation.yield(.progress(PhotoScanProgress(processed: 1, total: 24_001)))
            await store.receive(\.scanEvent) {
                $0.scan = .running(PhotoScanProgress(processed: 1, total: 24_001))
            }
            await store.send(.scanCancelButtonTapped) {
                $0.scan = .interrupted(PhotoScanProgress(processed: 1, total: 24_001))
            }
            await store.finish()
            #expect(streamEnded.value)
        }

        @Test func cancellingWithoutARunningSearchDoesNothing() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.scanCancelButtonTapped)
        }

        @Test func aScheduledSearchRunsWithTheSystemsJobAndSchedulesTheNext() async {
            let job = FakeJob()
            let schedules = LockIsolated(0)
            let summary = PhotoScanSummary(scannedPhotos: 2, newCandidates: 1)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[ScheduledSearchClient.self].schedule = { schedules.withValue { $0 += 1 } }
                $0[PhotoScanClient.self].scan = {
                    AsyncThrowingStream { continuation in
                        continuation.yield(.finished(summary))
                        continuation.finish()
                    }
                }
            }

            await store.send(.scheduledSearchStarted(job.processing)) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scheduledSearchAccessResolved) {
                $0.access = .status(.authorized)
                $0.isScheduledSearchRunning = true
                $0.$rereadAfterScheduledSearch.withLock { $0 = true }
            }
            await store.receive(\.scanEvent) {
                $0.isScheduledSearchRunning = false
                $0.scan = .finished(summary)
            }
            await store.finish()
            #expect(job.finishes.value == [true])
            #expect(store.state.rereadAfterScheduledSearch)
            #expect(schedules.value == 1)
        }

        @Test func anExpiredScheduledSearchEndsEarly() async {
            let job = FakeJob()
            let stream = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = { stream.stream }
            }

            await store.send(.scheduledSearchStarted(job.processing)) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scheduledSearchAccessResolved) {
                $0.access = .status(.authorized)
                $0.isScheduledSearchRunning = true
                $0.$rereadAfterScheduledSearch.withLock { $0 = true }
            }
            stream.continuation.yield(.progress(PhotoScanProgress(processed: 1, total: 24_001)))
            await store.receive(\.scanEvent) {
                $0.scan = .running(PhotoScanProgress(processed: 1, total: 24_001))
            }
            job.expire()
            await store.receive(\.scanInterrupted) {
                $0.isScheduledSearchRunning = false
                $0.scan = .interrupted(PhotoScanProgress(processed: 1, total: 24_001))
            }
            await store.finish()
            #expect(store.state.rereadAfterScheduledSearch)
        }

        @Test func aScheduledSearchEndingAfterTheAppWasActiveMarksTheSuggestionsAgain() async {
            let job = FakeJob()
            let stream = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let rereads = LockIsolated<[Set<MeterDevice.ID>]>([])
            let summary = PhotoScanSummary(scannedPhotos: 2, newCandidates: 1)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = { stream.stream }
                $0[PhotoScanClient.self].reread = { devices, _ in
                    rereads.withValue { $0.append(devices) }
                    return PhotoRereadSummary(examined: 3, changed: 0, failed: 0)
                }
            }

            await store.send(.scheduledSearchStarted(job.processing)) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scheduledSearchAccessResolved) {
                $0.access = .status(.authorized)
                $0.isScheduledSearchRunning = true
                $0.$rereadAfterScheduledSearch.withLock { $0 = true }
            }
            // The user opens the app mid-run: the flag is spent, and the re-read waits for the search.
            await store.send(.appBecameActive) {
                $0.$rereadAfterScheduledSearch.withLock { $0 = false }
            }
            await store.receive(\.rereadDevicesLoaded) {
                $0.pendingReread = [UUID(-1), UUID(-2)]
            }
            #expect(rereads.value.isEmpty)

            // The user leaves again and the run goes on: what it writes next was read without the model.
            stream.continuation.yield(.finished(summary))
            stream.continuation.finish()
            await store.receive(\.scanEvent) {
                $0.isScheduledSearchRunning = false
                $0.$rereadAfterScheduledSearch.withLock { $0 = true }
                $0.scan = .finished(summary)
                $0.isRereading = true
                $0.pendingReread = []
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(rereads.value == [[UUID(-1), UUID(-2)]])
        }

        @Test func aScheduledSearchLeavesARunningSearchAloneAndSchedulesTheNext() async {
            let job = FakeJob()
            let schedules = LockIsolated(0)
            var state = InboxFeature.State()
            state.access = .status(.authorized)
            state.scan = .running(nil)
            // The unimplemented scanner fails the test if a second search starts.
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[ScheduledSearchClient.self].schedule = { schedules.withValue { $0 += 1 } }
            }

            await store.send(.scheduledSearchStarted(job.processing))
            await store.finish()
            #expect(job.finishes.value == [true])
            // The system used up the pending request by starting this run.
            #expect(schedules.value == 1)
        }

        @Test(arguments: [PhotoLibraryAuthorization.denied, .notDetermined])
        func aScheduledSearchWithoutAccessNeverAsks(authorization: PhotoLibraryAuthorization) async {
            let job = FakeJob()
            // `requestAuthorization` and `schedule` stay unimplemented: only `.notDetermined` would reach a prompt.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { authorization }
                $0[ScheduledSearchClient.self] = ScheduledSearchClient()
            }

            await store.send(.scheduledSearchStarted(job.processing)) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scheduledSearchAccessResolved) {
                $0.access = .status(authorization)
                $0.scan = .idle
            }
            await store.finish()
            #expect(job.finishes.value == [true])
            #expect(store.state.rereadAfterScheduledSearch == false)
        }

        @Test(arguments: [(PhotoLibraryAuthorization.limited, 1), (.authorized, 1), (.denied, 0)])
        func loadingGrantedAccessSchedulesTheSearch(authorization: PhotoLibraryAuthorization, expected: Int) async {
            let schedules = LockIsolated(0)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { authorization }
                $0[ScheduledSearchClient.self].schedule = { schedules.withValue { $0 += 1 } }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(authorization)
            }
            await store.finish()
            #expect(schedules.value == expected)
        }

        @Test func becomingActiveAfterAScheduledSearchRereadsOpenSuggestions() async {
            let state = InboxFeature.State()
            state.$rereadAfterScheduledSearch.withLock { $0 = true }
            let rereads = LockIsolated<[Set<MeterDevice.ID>]>([])
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = { devices, _ in
                    rereads.withValue { $0.append(devices) }
                    return PhotoRereadSummary(examined: 3, changed: 1, failed: 0)
                }
            }

            await store.send(.appBecameActive) {
                $0.$rereadAfterScheduledSearch.withLock { $0 = false }
            }
            await store.receive(\.rereadDevicesLoaded) {
                $0.isRereading = true
                $0.pendingReread = []
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(rereads.value == [[UUID(-1), UUID(-2)]])

            await store.send(.appBecameActive)
        }

        @Test func becomingActiveWithoutAScheduledSearchChangesNothing() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.appBecameActive)
        }

        @Test func anExpiryAfterTheSearchFinishedChangesNothing() async {
            var state = InboxFeature.State()
            state.scan = .finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 1))
            let store = TestStore(initialState: state) {
                InboxFeature()
            }

            await store.send(.scanInterrupted)
        }

        @Test func theFirstSearchAsksForAccessThenSearches() async {
            let summary = PhotoScanSummary(scannedPhotos: 3, newCandidates: 1, failedPhotos: 1)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
                $0[PhotoLibraryClient.self].requestAuthorization = { .authorized }
                $0[PhotoScanClient.self].scan = {
                    AsyncThrowingStream { continuation in
                        continuation.yield(.finished(summary))
                        continuation.finish()
                    }
                }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            await store.receive(\.scanEvent) {
                $0.scan = .finished(summary)
            }
        }

        @Test func declinedAccessStopsTheSearch() async {
            // The unimplemented scanner fails the test if the search starts anyway.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
                $0[PhotoLibraryClient.self].requestAuthorization = { .denied }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.denied)
                $0.scan = .noAccess
            }
        }

        @Test func accessThatStaysUndeterminedAfterThePromptStopsTheSearch() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
                $0[PhotoLibraryClient.self].requestAuthorization = { .notDetermined }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.notDetermined)
                $0.scan = .noAccess
            }
        }

        @Test func leavingTheAppEndsARunningSearchAsInterrupted() async {
            let stream = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = { stream.stream }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            stream.continuation.yield(.progress(PhotoScanProgress(processed: 1, total: 24_001)))
            await store.receive(\.scanEvent) {
                $0.scan = .running(PhotoScanProgress(processed: 1, total: 24_001))
            }
            await store.send(.appMovedToBackground)
            await store.receive(\.scanCancelButtonTapped) {
                $0.scan = .interrupted(PhotoScanProgress(processed: 1, total: 24_001))
            }
            await store.finish()
        }

        @Test func leavingTheAppWithoutASearchDoesNothing() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.appMovedToBackground)
        }

        @Test func leavingTheAppLeavesTheSearchAtNightRunning() async {
            var state = InboxFeature.State()
            state.scan = .running(nil)
            state.isScheduledSearchRunning = true
            let store = TestStore(initialState: state) {
                InboxFeature()
            }

            await store.send(.appMovedToBackground)
        }

        @Test func deniedAccessIsNotAskedForAgain() async {
            // `requestAuthorization` stays unimplemented: a second prompt would fail the test.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.denied)
                $0.scan = .noAccess
            }
        }

        @Test func theFirstAppearanceAsksWhileAccessIsNotDetermined() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
                $0[PhotoLibraryClient.self].requestAuthorization = { .authorized }
                $0[ScheduledSearchClient.self].schedule = {}
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.notDetermined)
            }
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.authorized)
            }
        }

        @Test(arguments: [PhotoLibraryAuthorization.authorized, .limited, .denied])
        func theFirstAppearanceNeverAsksOnceIOSHasAsked(authorization: PhotoLibraryAuthorization) async {
            // `requestAuthorization` stays unimplemented: a prompt would fail the test.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { authorization }
                $0[ScheduledSearchClient.self].schedule = {}
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(authorization)
            }
        }

        @Test func theFirstAppearanceDoesNotAskWhenTheStatusCannotBeRead() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { throw NotImplemented("authorizationStatus") }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.failure) {
                $0.access = .unavailable
            }
        }

        @Test func theAccessRowsButtonAsks() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].requestAuthorization = { .limited }
                $0[ScheduledSearchClient.self].schedule = {}
            }

            await store.send(.accessRequestButtonTapped)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.limited)
            }
        }

        @Test func grantedAccessClearsTheNoAccessMessage() async {
            var state = InboxFeature.State()
            state.scan = .noAccess
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].requestAuthorization = { .authorized }
                $0[ScheduledSearchClient.self].schedule = {}
            }

            await store.send(.accessRequestButtonTapped)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.authorized)
                $0.scan = .idle
            }
        }

        @Test func limitedAccessSearchesTheSelectedPhotos() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .limited }
                $0[PhotoScanClient.self].scan = {
                    AsyncThrowingStream { continuation in
                        continuation.yield(.finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0)))
                        continuation.finish()
                    }
                }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.limited)
            }
            await store.receive(\.scanEvent) {
                $0.scan = .finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 0))
            }
        }

        @Test func aFailedSearchSaysWhyInTheUsersLanguage() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = {
                    AsyncThrowingStream { $0.finish(throwing: LibraryOffline()) }
                }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            await store.receive(\.scanFailed) {
                $0.scan = .failed("The photo library is offline.")
            }
        }

        @Test func limitedAccessIsShown() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .limited }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.success) {
                $0.access = .status(.limited)
            }
        }

        @Test func anUnreadableLibraryIsShownAsUnavailable() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { throw NotImplemented("PhotoLibraryClient.photoKit.authorizationStatus") }
            }

            await store.send(.task)
            await store.receive(\.accessLoaded.failure) {
                $0.access = .unavailable
            }
        }

        @Test func pickedPhotosRunThroughThePipelineAndReportTheOutcome() async {
            let requests = LockIsolated<[[String]]>([])
            let summary = PhotoScanSummary(scannedPhotos: 2, newCandidates: 1, photosWithoutCaptureDate: 1)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scanPhotos = { localIdentifiers, fallbackMeterID in
                    requests.withValue { $0.append(localIdentifiers) }
                    #expect(fallbackMeterID == nil)
                    return AsyncThrowingStream { continuation in
                        continuation.yield(.progress(PhotoScanProgress(processed: 2, total: 2)))
                        continuation.yield(.finished(summary))
                        continuation.finish()
                    }
                }
            }

            await store.send(.photosPicked(["IMG_1", "IMG_2"], fallbackMeterID: nil)) {
                $0.pick = .running(nil)
            }
            await store.receive(\.pickAccessResolved) {
                $0.access = .status(.authorized)
            }
            await store.receive(\.pickedPhotosEvent) {
                $0.pick = .running(PhotoScanProgress(processed: 2, total: 2))
            }
            await store.receive(\.pickedPhotosEvent) {
                $0.pick = .added(summary)
            }
            #expect(requests.value == [["IMG_1", "IMG_2"]])
        }

        @Test func photosPickedDuringASearchRunNextToItAndTheReadingsAreReadAfterBoth() async {
            let search = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let searchEnded = LockIsolated(false)
            search.continuation.onTermination = { _ in searchEnded.setValue(true) }
            let picked = PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)
            let searched = PhotoScanSummary(scannedPhotos: 40, newCandidates: 3)
            let rereads = LockIsolated<[Set<MeterDevice.ID>]>([])
            var state = InboxFeature.State()
            state.pendingReread = [UUID(-1)]
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scan = { search.stream }
                $0[PhotoScanClient.self].scanPhotos = { _, _ in
                    AsyncThrowingStream { continuation in
                        continuation.yield(.finished(picked))
                        continuation.finish()
                    }
                }
                $0[PhotoScanClient.self].reread = { devices, _ in
                    rereads.withValue { $0.append(devices) }
                    return PhotoRereadSummary(examined: 1, changed: 0, failed: 0)
                }
            }

            await store.send(.scanButtonTapped) {
                $0.scan = .running(nil)
            }
            await store.receive(\.scanAccessResolved.success) {
                $0.access = .status(.authorized)
            }
            await store.send(.photosPicked(["IMG_1"], fallbackMeterID: UUID(-2))) {
                $0.pick = .running(nil)
            }
            await store.receive(\.pickAccessResolved)
            await store.receive(\.pickedPhotosEvent) {
                $0.pick = .added(picked)
            }
            #expect(searchEnded.value == false)
            #expect(rereads.value.isEmpty)

            search.continuation.yield(.finished(searched))
            search.continuation.finish()
            await store.receive(\.scanEvent) {
                $0.isRereading = true
                $0.pendingReread = []
                $0.scan = .finished(searched)
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(rereads.value == [[UUID(-1)]])
        }

        @Test func photosPickedDuringAPickWaitForItAndKeepTheirMeter() async {
            let first = AsyncThrowingStream<PhotoScanEvent, any Error>.makeStream()
            let requests = LockIsolated<[PendingPickRequest]>([])
            let summary = PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scanPhotos = { localIdentifiers, fallbackMeterID in
                    requests.withValue { $0.append(PendingPickRequest(localIdentifiers: localIdentifiers, fallbackMeterID: fallbackMeterID)) }
                    guard localIdentifiers == ["IMG_1"] else {
                        return AsyncThrowingStream { continuation in
                            continuation.yield(.finished(summary))
                            continuation.finish()
                        }
                    }
                    return first.stream
                }
            }

            await store.send(.photosPicked(["IMG_1"], fallbackMeterID: nil)) {
                $0.pick = .running(nil)
            }
            await store.receive(\.pickAccessResolved) {
                $0.access = .status(.authorized)
            }
            await store.send(.photosPicked(["IMG_2"], fallbackMeterID: UUID(-2))) {
                $0.pendingPicks = [InboxFeature.PendingPick(localIdentifiers: ["IMG_2"], fallbackMeterID: UUID(-2))]
            }
            #expect(requests.value == [PendingPickRequest(localIdentifiers: ["IMG_1"], fallbackMeterID: nil)])

            first.continuation.yield(.finished(summary))
            first.continuation.finish()
            await store.receive(\.pickedPhotosEvent) {
                $0.pendingPicks = []
                $0.pick = .running(nil)
                $0.pickQueueSummary = summary
            }
            await store.receive(\.pickAccessResolved)
            await store.receive(\.pickedPhotosEvent) {
                $0.pick = .added(PhotoScanSummary(scannedPhotos: 2, newCandidates: 2))
                $0.pickQueueSummary = nil
            }
            #expect(requests.value == [
                PendingPickRequest(localIdentifiers: ["IMG_1"], fallbackMeterID: nil),
                PendingPickRequest(localIdentifiers: ["IMG_2"], fallbackMeterID: UUID(-2))
            ])
        }

        @Test func aFailedPickStartsThePhotosPickedNextAndIsShownWhenTheyEnd() async {
            var state = InboxFeature.State()
            state.pick = .running(nil)
            state.pendingPicks = [InboxFeature.PendingPick(localIdentifiers: ["IMG_2"], fallbackMeterID: UUID(-2))]
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].scanPhotos = { _, _ in
                    AsyncThrowingStream { continuation in
                        continuation.yield(.finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
                        continuation.finish()
                    }
                }
            }

            await store.send(.pickFailed(LibraryOffline())) {
                $0.pendingPicks = []
                $0.pick = .running(nil)
                $0.pickQueueFailure = "The photo library is offline."
            }
            await store.receive(\.pickAccessResolved) {
                $0.access = .status(.authorized)
            }
            await store.receive(\.pickedPhotosEvent) {
                $0.pick = .failed("The photo library is offline.")
                $0.pickQueueFailure = nil
            }
        }

        @Test func aPickWithoutAccessStartsThePhotosPickedNext() async {
            var state = InboxFeature.State()
            state.pick = .running(nil)
            state.pendingPicks = [InboxFeature.PendingPick(localIdentifiers: ["IMG_2"], fallbackMeterID: nil)]
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
            }

            await store.send(.pickAccessResolved(.success(.denied), ["IMG_1"], fallbackMeterID: nil)) {
                $0.access = .status(.denied)
                $0.pendingPicks = []
                $0.pick = .running(nil)
            }
            await store.receive(\.pickAccessResolved) {
                $0.pick = .idle
            }
        }

        @Test func pickedPhotosAskForAccessFirstAndStopWithoutIt() async {
            // The unimplemented `scanPhotos` fails the test if the pipeline starts anyway.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
                $0[PhotoLibraryClient.self].requestAuthorization = { .denied }
            }

            await store.send(.photosPicked(["IMG_1"], fallbackMeterID: UUID(-2))) {
                $0.pick = .running(nil)
            }
            await store.receive(\.pickAccessResolved) {
                $0.access = .status(.denied)
                $0.pick = .idle
            }
        }

        @Test func pickingNoPhotoChangesNothing() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.photosPicked([], fallbackMeterID: nil))
        }

        @Test func aSuggestionWithoutMeterIsConfirmedOnceTheUserChoosesOne() async throws {
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-6), photoCloudIdentifier: "cloud-picked", capturedAt: .utc(2025, 3, 7), tier: .probable, state: .open)
                }
            }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            let card = try #require(store.state.inbox.cards.first { $0.id == UUID(-6) })
            #expect(card.isConfirmableWithOneTap == false)

            await store.send(.confirmButtonTapped(UUID(-6))) {
                $0.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            }
            #expect(store.state.destination?.edit?.meterID == nil)
            await store.send(\.destination.edit.binding.meterID, UUID(-2)) {
                $0.destination?.modify(\.edit) {
                    $0.meterID = UUID(-2)
                    $0.values[id: 0]?.registerID = UUID(-3)
                }
            }
            var values = try #require(store.state.destination?.edit?.values)
            values[id: 0]?.text = "106.4"
            await store.send(\.destination.edit.binding.values, values) {
                $0.destination?.modify(\.edit) { $0.values = values }
            }
            #expect(store.state.destination?.edit?.canSave == true)
            await store.send(\.destination.edit.saveButtonTapped) {
                $0.destination?.modify(\.edit) { $0.isSaving = true }
            }
            await store.receive(\.destination.edit.delegate.confirmed)
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }
            await store.finish()

            let reading = try await database.read { db in
                try Reading.where { $0.photoCloudIdentifier.eq("cloud-picked") }.fetchOne(db)
            }
            #expect(reading?.deviceID == UUID(-2))
            #expect(reading?.value == 106_400)
        }

        @Test func aCardLoadsItsPhotoOnce() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.photoRequested(UUID(-1)))
            await store.receive(\.photoLoaded) {
                $0.photos[UUID(-1)] = Data([9])
            }
            await store.send(.photoRequested(UUID(-1)))
        }
    }
}

/// A scan error that carries its own localized description, as Foundation and PhotoKit errors do.
private struct LibraryOffline: LocalizedError {
    var errorDescription: String? { "The photo library is offline." }
}

/// What `scanPhotos` was asked for.
private struct PendingPickRequest: Equatable {
    var localIdentifiers: [String]
    var fallbackMeterID: Meter.ID?
}

/// The system's job for a scheduled search; it records its completion and expires when the test says so.
private final class FakeJob: Sendable {
    let finishes = LockIsolated<[Bool]>([])
    private let expiry = AsyncStream<Void>.makeStream()

    var processing: ScheduledSearchJob {
        ScheduledSearchJob(
            expired: {
                for await _ in self.expiry.stream { return }
                throw CancellationError()
            },
            finish: { success in self.finishes.withValue { $0.append(success) } }
        )
    }

    func expire() {
        expiry.continuation.yield()
    }
}
