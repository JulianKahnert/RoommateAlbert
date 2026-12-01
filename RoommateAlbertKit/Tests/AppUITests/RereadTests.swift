@testable import AppUI
import ComposableArchitecture
import CoreGraphics
import Foundation
import Models
import SQLiteData
import Testing

extension AppUISuite {
    /// A changed reading makes the open suggestions of its device read again.
    @MainActor
    @Suite struct RereadTests {
        @Dependency(\.defaultDatabase) var database
        let clock = TestClock()
        let reread = LockIsolated<[RereadCall]>([])

        struct RereadCall: Equatable {
            var devices: Set<MeterDevice.ID>
            var excluding: Set<PhotoCandidate.ID>
        }

        @Test func aChangedReadingAfterLaunchRereadsItsDevice() async throws {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                // The launch's reading-photo backfill asks first and loads nothing without access.
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }

            let task = await store.send(.task)
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-9), registerID: UUID(-3), deviceID: UUID(-2), value: 106_000, readAt: .utc(2025, 3, 5), source: .manual)
                }
            }
            await store.receive(\.inbox.readingsChanged, [UUID(-2)]) {
                $0.inbox.pendingReread = [UUID(-2)]
            }
            try await database.write { db in
                try Reading.find(UUID(-1)).delete().execute(db)
            }
            await store.receive(\.inbox.readingsChanged, [UUID(-1)]) {
                $0.inbox.pendingReread = [UUID(-1), UUID(-2)]
            }
            await clock.advance(by: .seconds(2))
            await store.receive(\.inbox.rereadDebounced) {
                $0.inbox.isRereading = true
                $0.inbox.pendingReread = []
            }
            await store.receive(\.inbox.rereadFinished) {
                $0.inbox.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1), UUID(-2)], excluding: [])])
            await task.cancel()
        }

        @Test func aDisplaySpotArrivingWithAReadingPhotoRereadsItsDevice() async throws {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            let task = await store.send(.task)
            // The photo of a reading another device confirmed, synced after the reading itself.
            try await database.write { db in
                try db.seed {
                    ReadingPhoto(
                        id: UUID(-9),
                        readingID: UUID(-3),
                        image: Data([1]),
                        boundingBox: nil,
                        geometry: PhotoCandidate.ReadingGeometry(
                            serial: Quadrilateral(CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.02)),
                            value: Quadrilateral(CGRect(x: 0.4, y: 0.5, width: 0.2, height: 0.04)),
                            aspectRatio: 0.75
                        )
                    )
                }
            }

            await store.receive(\.inbox.readingsChanged, [UUID(-1)])
            await task.cancel()
        }

        @Test func aCorrectionRereadsTheDeviceItLeftAndTheOneItMovedTo() async throws {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            let task = await store.send(.task)
            try await database.write { db in
                try Reading.find(UUID(-8)).update { $0.deviceID = #bind(UUID(-1)) }.execute(db)
            }

            await store.receive(\.inbox.readingsChanged, [UUID(-1), UUID(-2)])
            await task.cancel()
        }

        @Test func readingsChangedWithinTheDebounceAreReadInOneRun() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }

            await store.send(.readingsChanged([UUID(-1)])) {
                $0.pendingReread = [UUID(-1)]
            }
            await clock.advance(by: .seconds(1))
            await store.send(.readingsChanged([UUID(-2)])) {
                $0.pendingReread = [UUID(-1), UUID(-2)]
            }
            await clock.advance(by: .seconds(1))
            #expect(reread.value.isEmpty)
            await clock.advance(by: .seconds(1))
            await store.receive(\.rereadDebounced) {
                $0.isRereading = true
                $0.pendingReread = []
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1), UUID(-2)], excluding: [])])
        }

        @Test func devicesChangedDuringARunAreReadInTheNextOne() async {
            let firstRun = AsyncStream<Void>.makeStream()
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread { devices in
                    if devices == [UUID(-1)] {
                        for await _ in firstRun.stream {}
                    }
                }
                $0.continuousClock = clock
            }

            await store.send(.readingsChanged([UUID(-1)])) {
                $0.pendingReread = [UUID(-1)]
            }
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadDebounced) {
                $0.isRereading = true
                $0.pendingReread = []
            }
            await store.send(.readingsChanged([UUID(-2)])) {
                $0.pendingReread = [UUID(-2)]
            }
            await clock.advance(by: .seconds(2))
            // One at a time: the second waits for the first.
            await store.receive(\.rereadDebounced)
            firstRun.continuation.finish()

            await store.receive(\.rereadFinished) {
                $0.pendingReread = []
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value.map(\.devices) == [[UUID(-1)], [UUID(-2)]])
        }

        @Test func aReadingChangedDuringASearchIsReadOnceTheSearchHasWrittenItsSuggestions() async {
            var state = InboxFeature.State()
            state.scan = .running(PhotoScanProgress(processed: 3, total: 100))
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }

            await store.send(.readingsChanged([UUID(-1)])) {
                $0.pendingReread = [UUID(-1)]
            }
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadDebounced)
            #expect(reread.value.isEmpty)
            await store.send(.scanEvent(.finished(PhotoScanSummary(scannedPhotos: 100, newCandidates: 40)))) {
                $0.isRereading = true
                $0.pendingReread = []
                $0.scan = .finished(PhotoScanSummary(scannedPhotos: 100, newCandidates: 40))
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1)], excluding: [])])
        }

        @Test func aReadingChangedDuringARematchIsReadOnceTheRematchFinished() async {
            var state = InboxFeature.State()
            state.isRematching = true
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }

            await store.send(.readingsChanged([UUID(-1)])) {
                $0.pendingReread = [UUID(-1)]
            }
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadDebounced)
            #expect(reread.value.isEmpty)
            await store.send(.rematchFinished(.success(PhotoScanSummary(scannedPhotos: 5, newCandidates: 2)))) {
                $0.isRematching = false
                $0.isRereading = true
                $0.pendingReread = []
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1)], excluding: [])])
        }

        enum PassEnd: CaseIterable, Sendable {
            case pickFinished, pickDenied, pickFailed, scanDenied, scanFailed, scanInterrupted

            struct Failure: Error {}

            var action: InboxFeature.Action {
                switch self {
                case .pickFinished: .pickedPhotosEvent(.finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 1)))
                case .pickDenied: .pickAccessResolved(.success(.denied), ["IMG_1"], fallbackMeterID: nil)
                case .pickFailed: .pickFailed(Failure())
                case .scanDenied: .scanAccessResolved(.success(.denied))
                case .scanFailed: .scanFailed(Failure())
                case .scanInterrupted: .scanInterrupted
                }
            }

            /// The state while the pass this end belongs to runs.
            var running: InboxFeature.State {
                var state = InboxFeature.State()
                switch self {
                case .pickFinished, .pickDenied, .pickFailed:
                    state.pick = .running(nil)

                case .scanDenied, .scanFailed, .scanInterrupted:
                    state.scan = .running(nil)
                }
                return state
            }
        }

        @Test(arguments: PassEnd.allCases)
        func aReadingChangedDuringAPassIsReadHoweverThePassEnds(_ end: PassEnd) async {
            let store = TestStore(initialState: end.running) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingsChanged([UUID(-1)]))
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadDebounced)
            #expect(reread.value.isEmpty)
            await store.send(end.action)
            await store.receive(\.rereadFinished)

            #expect(reread.value == [RereadCall(devices: [UUID(-1)], excluding: [])])
        }

        @Test func theSuggestionOpenInTheEditSheetIsLeftAlone() async throws {
            var state = InboxFeature.State()
            let card = try #require(state.inbox.cards.first { $0.id == UUID(-1) })
            state.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }

            await store.send(.readingsChanged([UUID(-1)])) {
                $0.pendingReread = [UUID(-1)]
            }
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadDebounced) {
                $0.isRereading = true
                $0.pendingReread = []
                $0.rereadAfterEdit = UUID(-1)
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1)], excluding: [UUID(-1)])])
        }

        @Test func aSuggestionLeftAloneWhileEditedIsReadOnceTheSheetIsCancelled() async throws {
            var state = InboxFeature.State()
            let card = try #require(state.inbox.cards.first { $0.id == UUID(-1) })
            state.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingsChanged([UUID(-1)]))
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadFinished)
            await store.send(.destination(.dismiss))
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
                $0.pendingReread = []
            }

            #expect(reread.value == [
                RereadCall(devices: [UUID(-1)], excluding: [UUID(-1)]),
                RereadCall(devices: [UUID(-1)], excluding: [])
            ])
        }

        @Test func aSuggestionConfirmedInTheSheetIsNotReadAgainOnDismissal() async throws {
            var state = InboxFeature.State()
            let card = try #require(state.inbox.cards.first { $0.id == UUID(-1) })
            state.destination = .edit(CandidateEditFeature.State(card: card, photo: nil))
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].localIdentifier = { _ in nil }
                $0[PhotoScanClient.self].reread = recordingReread()
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingsChanged([UUID(-1)]))
            await clock.advance(by: .seconds(2))
            await store.receive(\.rereadFinished)
            // The confirmation's new reading re-reads the device by itself, through `readingsChanged`.
            let candidate = PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud-ht", capturedAt: .utc(2025, 3, 2), deviceID: UUID(-1), tier: .certain, state: .open)
            let confirmation = CandidateConfirmation(candidate: candidate, deviceID: UUID(-1), readings: [], referenceID: UUID(-100))
            await store.send(.destination(.presented(.edit(.delegate(.confirmed(confirmation))))))
            await store.send(.destination(.dismiss))
            await store.finish()

            #expect(reread.value == [RereadCall(devices: [UUID(-1)], excluding: [UUID(-1)])])
        }

        @Test func aManualRereadReadsEveryDeviceWithOpenSuggestions() async {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = recordingReread()
            }

            await store.send(.rereadRequested)
            // The rejected suggestion has no device, the dismissed one is not open.
            await store.receive(\.rereadDevicesLoaded, [UUID(-1), UUID(-2)]) {
                $0.isRereading = true
            }
            await store.receive(\.rereadFinished) {
                $0.isRereading = false
            }
            #expect(reread.value == [RereadCall(devices: [UUID(-1), UUID(-2)], excluding: [])])
        }

        private func recordingReread(
            while running: @escaping @Sendable (Set<MeterDevice.ID>) async -> Void = { _ in }
        ) -> @Sendable (Set<MeterDevice.ID>, Set<PhotoCandidate.ID>) async throws -> PhotoRereadSummary {
            { [reread] devices, excluding in
                reread.withValue { $0.append(RereadCall(devices: devices, excluding: excluding)) }
                await running(devices)
                return PhotoRereadSummary(examined: 1, changed: 1, failed: 0)
            }
        }
    }
}
