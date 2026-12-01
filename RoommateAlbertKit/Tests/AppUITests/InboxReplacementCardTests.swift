@testable import AppUI
import ComposableArchitecture
import CustomDump
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// The review card asking whether photos of the water meter `UUID(-2)` with another number show
    /// its replacement, another meter, or none of the user's, and the same questions offered as
    /// choices in the Meter Replacement sheet and the Add Meter form.
    @MainActor
    @Suite(
        .dependencies {
            $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
            $0[PhotoLibraryClient.self].localIdentifier = { "local/\($0)" }
            $0[PhotoLibraryClient.self].image = { _, _ in try ReferenceImageTests.jpeg(width: 300, height: 400) }
            $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([7]), revision: 2) }
            $0[MeterRecognizer.self].text = { _ in [RecognizedText(string: "4471 100 815", confidence: 1, boundingBox: .zero)] }
            $0[MeterRecognizer.self].barcodes = { _ in [] }
        }
    )
    struct InboxReplacementCardTests {
        @Dependency(\.defaultDatabase) var database

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-20),
                        photoCloudIdentifier: "cloud-20",
                        capturedAt: .utc(2025, 3, 20),
                        deviceID: UUID(-2),
                        distance: 0.2,
                        readSerialNumber: "4471100815",
                        readValues: [PhotoCandidate.ReadValue(value: 12_345)],
                        tier: .newDevice,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(-21),
                        photoCloudIdentifier: "cloud-21",
                        capturedAt: .utc(2025, 3, 25),
                        deviceID: UUID(-2),
                        distance: 0.3,
                        readSerialNumber: "4471100815",
                        readValues: [PhotoCandidate.ReadValue(value: 12_845)],
                        tier: .newDevice,
                        state: .open
                    )
                    PhotoCandidate(id: UUID(-22), photoCloudIdentifier: "cloud-22", capturedAt: .utc(2025, 3, 22), deviceID: UUID(-2), tier: .newDevice, state: .open)
                }
            }
        }

        @Test func recordingTheReplacementStartsFromTheOldestPhotoAndSettlesTheLaterOnes() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            #expect(store.state.inbox.replacementCards.map(\.id) == [UUID(-20), UUID(-22)])

            await store.send(.replacementButtonTapped(UUID(-20))) {
                $0.preparingReplacement = UUID(-20)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 3, 20))
            prefill.serialNumber = "4471100815"
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"])
            prefill.photoCloudIdentifier = "cloud-20"
            prefill.consumedCandidateIDs = [UUID(-20)]
            // The water meter has one register, so the value read without one is its.
            prefill.installation = [UUID(-3): 12_345]
            prefill.suggestionID = UUID(-20)
            var expected = try MeterSwapFeature.State.seededWater(prefill)
            expected.suggestions = store.state.inbox.replacementCards
            await store.receive(\.replacementPrepared) {
                $0.preparingReplacement = nil
                $0.destination = .replacement(expected)
            }
            await store.send(\.destination.replacement.saveButtonTapped) {
                $0.destination?.modify(\.replacement) { $0.isSaving = true }
            }
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }

            let (device, candidates, installation) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-2)) && $0.removedAt.is(nil) }.fetchOne(db),
                    try PhotoCandidate.where { $0.id.in([UUID(-20), UUID(-21)]) }.order(by: \.capturedAt).fetchAll(db),
                    try Reading.where { $0.readAt.eq(Date.utc(2025, 3, 20)) && $0.deviceID.neq(UUID(-2)) }.fetchOne(db)
                )
            }
            let newDevice = try #require(device)
            #expect(newDevice.serialNumber == "4471100815")
            #expect(newDevice.installedAt == .utc(2025, 3, 20))
            #expect(installation?.value == 12_345)
            #expect(installation?.photoCloudIdentifier == "cloud-20")
            #expect(candidates.map(\.state) == [.confirmed, .open])
            // The later photo shows the number the new meter now has.
            #expect(candidates.map(\.deviceID) == [newDevice.id, newDevice.id])
            #expect(candidates.map(\.tier) == [.newDevice, .certain])
            let reference = try await database.read { db in try MeterReference.where { $0.deviceID.eq(newDevice.id) }.fetchOne(db) }
            #expect(reference?.capturedAt == .utc(2025, 3, 20))
        }

        @Test func photosOlderThanTheMetersHistoryRecordTheOldMeterAndBecomeItsSuggestions() async throws {
            // The water meter was added with its current number; the search then found the one before.
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-30),
                        photoCloudIdentifier: "cloud-30",
                        capturedAt: .utc(2024, 6, 1),
                        deviceID: UUID(-2),
                        readSerialNumber: "W-0",
                        readValues: [PhotoCandidate.ReadValue(value: 80_000)],
                        tier: .newDevice,
                        state: .open
                    )
                    PhotoCandidate(
                        id: UUID(-31),
                        photoCloudIdentifier: "cloud-31",
                        capturedAt: .utc(2024, 9, 1),
                        deviceID: UUID(-2),
                        readSerialNumber: "W-0",
                        readValues: [PhotoCandidate.ReadValue(value: 90_000)],
                        tier: .newDevice,
                        state: .open
                    )
                }
                .execute(db)
            }
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            #expect(store.state.inbox.replacementCards.map(\.isPreviousMeter) == [true, false, false])

            await store.send(.replacementButtonTapped(UUID(-30))) {
                $0.preparingReplacement = UUID(-30)
            }
            // Replaced when the water meter's history starts at the latest; the values stay suggestions.
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 1, 1))
            prefill.position = .cameBefore
            prefill.serialNumber = "W0"
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"], capturedAt: .utc(2024, 6, 1))
            prefill.suggestionID = UUID(-30)
            var expected = try MeterSwapFeature.State.seededWater(prefill)
            expected.suggestions = store.state.inbox.replacementCards
            await store.receive(\.replacementPrepared) {
                $0.preparingReplacement = nil
                $0.destination = .replacement(expected)
            }
            await store.send(\.destination.replacement.saveButtonTapped) {
                $0.destination?.modify(\.replacement) { $0.isSaving = true }
            }
            await store.receive(\.destination.dismiss) {
                $0.destination = nil
            }

            let (devices, candidates, readings) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-2)) }.order(by: \.installedAt).fetchAll(db),
                    try PhotoCandidate.where { $0.id.in([UUID(-30), UUID(-31)]) }.fetchAll(db),
                    try Reading.where { $0.registerID.eq(UUID(-3)) }.fetchAll(db)
                )
            }
            expectNoDifference(devices.map(\.serialNumber), ["W0", "W-1"])
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 6, 1), .utc(2025, 1, 1)])
            expectNoDifference(devices.map(\.removedAt), [.utc(2025, 1, 1), nil])
            let old = try #require(devices.first)
            #expect(candidates.allSatisfy { $0.deviceID == old.id && $0.tier == .certain && $0.state == .open })
            // The current meter keeps its readings; the old one ends with the value of its newest
            // photo, which filled in its final reading.
            let finalReadings = readings.filter { $0.deviceID != UUID(-2) }
            #expect(finalReadings.map(\.deviceID) == [old.id])
            #expect(finalReadings.map(\.value) == [90_000])
            try await store.state.$inbox.load()
            #expect(Set(store.state.inbox.cards.map(\.id)).isSuperset(of: [UUID(-30), UUID(-31)]))
            #expect(store.state.inbox.replacementCards.map(\.id) == [UUID(-20), UUID(-22)])
        }

        @Test func aPhotoWithSeveralNumbersAsksWhichOneTheNewMeterHas() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[MeterRecognizer.self].text = { _ in
                    // Shaped like the water meter's `W-1`; the counter is no number to choose.
                    ["W-2", "00012.345", "K-7"].map { RecognizedText(string: $0, confidence: 1, boundingBox: .zero) }
                }
            }

            await store.send(.replacementButtonTapped(UUID(-22))) {
                $0.preparingReplacement = UUID(-22)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 3, 22))
            prefill.photo = try Self.referencePhoto(texts: ["W-2", "00012.345", "K-7"], capturedAt: .utc(2025, 3, 22))
            prefill.photoCloudIdentifier = "cloud-22"
            prefill.consumedCandidateIDs = [UUID(-22)]
            prefill.candidatesWithoutNumber = [UUID(-22)]
            prefill.suggestionID = UUID(-22)
            var pending = try MeterSwapFeature.State.seededWater(prefill)
            pending.suggestions = store.state.inbox.replacementCards
            await store.receive(\.serialNumberChoicesFound) {
                $0.pendingReplacement = pending
                $0.destination = .serialNumberChoice(.serialNumberChoice(["W2", "K7"]))
            }
            prefill.serialNumber = "K7"
            var expected = try MeterSwapFeature.State.seededWater(prefill)
            expected.suggestions = store.state.inbox.replacementCards
            await store.send(\.destination.serialNumberChoice.number, "K7") {
                $0.pendingReplacement = nil
                $0.preparingReplacement = nil
                $0.destination = .replacement(expected)
            }
        }

        @Test func closingTheChoiceOfNumberOpensNothing() async throws {
            var state = InboxFeature.State()
            state.preparingReplacement = UUID(-22)
            state.pendingReplacement = try MeterSwapFeature.State.seededWater(MeterSwapFeature.Prefill(date: .utc(2025, 3, 22)))
            state.destination = .serialNumberChoice(.serialNumberChoice(["W2", "K7"]))
            let store = TestStore(initialState: state) {
                InboxFeature()
            }

            await store.send(.destination(.dismiss)) {
                $0.destination = nil
                $0.pendingReplacement = nil
                $0.preparingReplacement = nil
            }
        }

        @Test func anotherMeterIsAddedWithThePhotoAndItsNumber() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.additionalMeterButtonTapped(UUID(-20))) {
                $0.preparingReplacement = UUID(-20)
            }
            var form = MeterFormFeature.State(firstRegisterID: UUID(0))
            form.kind = .coldWater
            form.integerDigits = 5
            form.fractionDigits = 3
            form.serialNumber = "4471100815"
            form.photo = try Self.referencePhoto(texts: ["4471 100 815"])
            form.selectedSuggestion = UUID(-20)
            await store.receive(\.additionalMeterPrepared) {
                $0.preparingReplacement = nil
                $0.destination = .additionalMeter(form)
            }
        }

        @Test func notMyMeterDismissesEveryPhotoOfTheQuestionAndMarksThemSearched() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }

            await store.send(.notMyMeterButtonTapped(UUID(-20)))
            await store.finish()

            let (states, markers) = try await database.read { db in
                (
                    try PhotoCandidate.where { $0.id.in([UUID(-20), UUID(-21), UUID(-22)]) }.order(by: \.capturedAt).select(\.state).fetchAll(db),
                    try SearchedPhoto.order(by: \.photoCloudIdentifier).select(\.photoCloudIdentifier).fetchAll(db)
                )
            }
            // The question without a number is another card and stays.
            #expect(states == [.dismissed, .open, .dismissed])
            #expect(markers == ["cloud-20", "cloud-21"])
            try await store.state.$inbox.load()
            #expect(store.state.inbox.replacementCards.map(\.id) == [UUID(-22)])
        }

        @Test func aPhotoThatCannotBeLoadedSaysSoAndOpensNothing() async throws {
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].localIdentifier = { _ in nil }
            }

            await store.send(.replacementButtonTapped(UUID(-20))) {
                $0.preparingReplacement = UUID(-20)
            }
            await store.receive(\.replacementPhotoUnreadable) {
                $0.preparingReplacement = nil
                $0.destination = .alert(.photoUnreadable(CocoaError(.fileNoSuchFile)))
            }
        }

        @Test func aPhotoThatFailsWhileAnotherSheetIsOpenLeavesThatSheet() async throws {
            // A slow photo of a question, and meanwhile the user opened a normal card to edit.
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.editButtonTapped(UUID(-1)))
            let edit = store.state.destination

            await store.send(.replacementPhotoUnreadable(CocoaError(.fileNoSuchFile)))

            #expect(store.state.destination == edit)
            #expect(edit != nil)
        }

        // MARK: - The questions as choices in the replacement sheet and the meter form

        @Test func theReplacementSheetOffersTheMetersQuestionsAndATapAnswersOne() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            await store.send(.swapButtonTapped)
            let questions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: UUID(-2), db) }
            #expect(questions.map(\.id) == [UUID(-20), UUID(-22)])
            var opened = try MeterSwapFeature.State.seededWater(MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)))
            opened.suggestions = questions
            await store.receive(\.swapLoaded) {
                $0.swap = opened
            }

            await store.send(\.swap.suggestionTapped, UUID(-20)) {
                $0.swap?.preparingSuggestion = UUID(-20)
            }
            // The sheet the review's "Record Meter Replacement" opens for the question.
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 3, 20))
            prefill.serialNumber = "4471100815"
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"])
            prefill.photoCloudIdentifier = "cloud-20"
            prefill.consumedCandidateIDs = [UUID(-20)]
            prefill.installation = [UUID(-3): 12_345]
            prefill.suggestionID = UUID(-20)
            var answered = try MeterSwapFeature.State.seededWater(prefill)
            answered.suggestions = questions
            await store.receive(\.swap.suggestionPrepared) {
                $0.swap = answered
            }
            await store.receive(\.swap.movesLoaded) {
                $0.swap?.moves = DeviceSwap.Moves(suggestions: 3)
            }
            await store.send(\.swap.saveButtonTapped) {
                $0.swap?.isSaving = true
            }
            await store.receive(\.swap.dismiss) {
                $0.swap = nil
            }

            let later = try await database.read { db in try PhotoCandidate.find(UUID(-21)).fetchOne(db) }
            #expect(later?.tier == .certain)
            #expect(later?.deviceID != UUID(-2))
        }

        @Test func aQuestionAboutTheMeterBeforeTurnsTheSheetToCameBefore() async throws {
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-30),
                        photoCloudIdentifier: "cloud-30",
                        capturedAt: .utc(2024, 6, 1),
                        deviceID: UUID(-2),
                        readSerialNumber: "W-0",
                        tier: .newDevice,
                        state: .open
                    )
                }
                .execute(db)
            }
            let store = try await Self.waterReplacement(database)

            await store.send(.suggestionTapped(UUID(-30))) {
                $0.preparingSuggestion = UUID(-30)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 1, 1))
            prefill.position = .cameBefore
            prefill.serialNumber = "W0"
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"], capturedAt: .utc(2024, 6, 1))
            prefill.suggestionID = UUID(-30)
            var answered = try MeterSwapFeature.State.seededWater(prefill)
            answered.suggestions = store.state.suggestions
            await store.receive(\.suggestionPrepared) {
                $0 = answered
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 1)
            }
            #expect(store.state.canSave)
        }

        @Test func photosWithoutNumberFromBeforeTheMetersDataAreOfferedAsItsOldMeterInTheSheetOnly() async throws {
            // Looks like the water meter, no number legible, taken before its first data on 1 January 2025.
            try await database.write { db in
                try PhotoCandidate.insert {
                    PhotoCandidate(
                        id: UUID(-40),
                        photoCloudIdentifier: "cloud-40",
                        capturedAt: .utc(2024, 6, 1),
                        deviceID: UUID(-2),
                        distance: 0.4,
                        readValues: [PhotoCandidate.ReadValue(value: 80_000)],
                        tier: .probable,
                        state: .open
                    )
                }
                .execute(db)
            }
            let store = try await Self.waterReplacement(database)
            // The probable photo of 4 March comes after the first data: no question there.
            #expect(store.state.suggestions.map(\.id) == [UUID(-20), UUID(-22), UUID(-40)])
            #expect(store.state.suggestions.map(\.showsNoNumber) == [false, false, true])
            #expect(store.state.suggestions.last?.isPreviousMeter == true)
            let everyMeter = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
            #expect(everyMeter.map(\.id) == [UUID(-20), UUID(-22)])

            await store.send(.suggestionTapped(UUID(-40))) {
                $0.preparingSuggestion = UUID(-40)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 1, 1))
            prefill.position = .cameBefore
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"], capturedAt: .utc(2024, 6, 1))
            prefill.candidatesWithoutNumber = [UUID(-40)]
            prefill.suggestionID = UUID(-40)
            var answered = try MeterSwapFeature.State.seededWater(prefill)
            answered.suggestions = store.state.suggestions
            await store.receive(\.suggestionPrepared) {
                $0 = answered
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 1)
            }
            await store.send(.saveButtonTapped) {
                $0.isSaving = true
            }
            await store.finish()

            let (devices, candidate) = try await database.read { db in
                (
                    try MeterDevice.where { $0.meterID.eq(UUID(-2)) }.order(by: \.installedAt).fetchAll(db),
                    try PhotoCandidate.find(UUID(-40)).fetchOne(db)
                )
            }
            expectNoDifference(devices.map(\.installedAt), [.utc(2024, 6, 1), .utc(2025, 1, 1)])
            // Still a suggestion to check, now of the old meter.
            #expect(candidate?.deviceID == devices.first?.id)
            #expect(candidate?.tier == .probable)
            #expect(candidate?.state == .open)
        }

        @Test func aQuestionWithSeveralNumbersOffersThemAtTheSerialNumber() async throws {
            let store = try await Self.waterReplacement(database)
            store.dependencies[MeterRecognizer.self].text = { _ in
                ["W-2", "00012.345", "K-7"].map { RecognizedText(string: $0, confidence: 1, boundingBox: .zero) }
            }

            await store.send(.suggestionTapped(UUID(-22))) {
                $0.preparingSuggestion = UUID(-22)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 3, 22))
            prefill.photo = try Self.referencePhoto(texts: ["W-2", "00012.345", "K-7"], capturedAt: .utc(2025, 3, 22))
            prefill.photoCloudIdentifier = "cloud-22"
            prefill.consumedCandidateIDs = [UUID(-22)]
            prefill.candidatesWithoutNumber = [UUID(-22)]
            prefill.suggestionID = UUID(-22)
            var answered = try MeterSwapFeature.State.seededWater(prefill)
            answered.suggestions = store.state.suggestions
            await store.receive(\.suggestionPrepared) {
                $0 = answered
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 2)
            }
            // Numbers shaped like the water meter's first, then other lines that could be one.
            #expect(store.state.serialNumberSuggestions == ["W2", "K7", "00012.345"])
        }

        @Test func aTapKeepsWhatTheQuestionDoesNotKnow() async throws {
            let store = try await Self.waterReplacement(database)
            var removal = store.state.removal
            removal[id: UUID(-3)]?.text = "106"
            await store.send(.binding(.set(\.removal, removal))) {
                $0.removal = removal
            }
            await store.send(.addRegisterButtonTapped) {
                $0.installation.append(MeterSwapFeature.Entry(id: UUID(0), name: "", text: "0", isNew: true))
            }
            var installation = store.state.installation
            installation[id: UUID(0)]?.name = "Garden"
            await store.send(.binding(.set(\.installation, installation))) {
                $0.installation = installation
            }

            await store.send(.suggestionTapped(UUID(-20))) {
                $0.preparingSuggestion = UUID(-20)
            }
            var prefill = MeterSwapFeature.Prefill(date: .utc(2025, 3, 20))
            prefill.serialNumber = "4471100815"
            prefill.photo = try Self.referencePhoto(texts: ["4471 100 815"])
            prefill.photoCloudIdentifier = "cloud-20"
            prefill.consumedCandidateIDs = [UUID(-20)]
            prefill.installation = [UUID(-3): 12_345]
            prefill.suggestionID = UUID(-20)
            var answered = try MeterSwapFeature.State.seededWater(prefill)
            answered.suggestions = store.state.suggestions
            // The old meter's final reading and the register added by hand were typed, not read.
            answered.removal[id: UUID(-3)]?.text = "106"
            answered.installation.append(MeterSwapFeature.Entry(id: UUID(0), name: "Garden", text: "0", isNew: true))
            await store.receive(\.suggestionPrepared) {
                $0 = answered
            }
            await store.receive(\.movesLoaded) {
                $0.moves = DeviceSwap.Moves(suggestions: 3)
            }
        }

        @Test func aTapWaitsForAPhotoBeingRead() async throws {
            var state = try await Self.waterReplacementState(database)
            state.isProcessingPhoto = true
            let store = TestStore(initialState: state) {
                MeterSwapFeature()
            }

            await store.send(.suggestionTapped(UUID(-20)))
        }

        @Test func theReplacementSheetLoadsEachQuestionsOldestPhoto() async throws {
            let store = try await Self.waterReplacement(database)
            store.exhaustivity = .off

            await store.send(.task)
            let image = try ReferenceImageTests.jpeg(width: 300, height: 400)
            await store.receive(\.suggestionPhotoLoaded) {
                $0.suggestionPhotos[UUID(-20)] = image
            }
            await store.receive(\.suggestionPhotoLoaded) {
                $0.suggestionPhotos[UUID(-22)] = image
            }
        }

        @Test func withoutAccessTheSheetShowsNoPhotosAndAsksForNone() async throws {
            let store = try await Self.waterReplacement(database)
            store.dependencies[PhotoLibraryClient.self].authorizationStatus = { .notDetermined }
            store.dependencies[PhotoLibraryClient.self].image = { _, _ in
                Issue.record("Showing the choices loaded a photo without access")
                return Data()
            }

            await store.send(.task)
            await store.receive(\.movesLoaded)
            // The history's stored photos load too; this meter has none, and the library is not asked.
            await store.finish()
        }

        @Test func addingAMeterOffersEveryQuestionAndATapFillsTheForm() async throws {
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(-90))) {
                MeterFormFeature()
            }
            let questions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
            let image = try ReferenceImageTests.jpeg(width: 300, height: 400)

            await store.send(.task)
            await store.receive(\.suggestionsLoaded) {
                $0.suggestions = questions
            }
            await store.receive(\.suggestionPhotoLoaded) {
                $0.suggestionPhotos[UUID(-20)] = image
            }
            await store.receive(\.suggestionPhotoLoaded) {
                $0.suggestionPhotos[UUID(-22)] = image
            }
            await store.send(.suggestionTapped(UUID(-20))) {
                $0.preparingSuggestion = UUID(-20)
            }
            await store.receive(\.suggestionPrepared) {
                $0.preparingSuggestion = nil
                $0.selectedSuggestion = UUID(-20)
                $0.kind = .coldWater
                $0.integerDigits = 5
                $0.fractionDigits = 3
                $0.serialNumber = "4471100815"
                $0.photo = try Self.referencePhoto(texts: ["4471 100 815"])
            }
        }

        @Test func aQuestionWithoutNumberFillsTheFormWithTheOneNumberOnItsPhoto() async throws {
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(-90))) {
                MeterFormFeature()
            } withDependencies: {
                $0[MeterRecognizer.self].text = { _ in [RecognizedText(string: "00012.345", confidence: 1, boundingBox: .zero)] }
                $0[MeterRecognizer.self].barcodes = { _ in [RecognizedBarcode(payload: "W-5", symbology: "Code128", boundingBox: .zero)] }
            }
            let questions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
            await store.send(.suggestionsLoaded(questions)) {
                $0.suggestions = questions
            }

            await store.send(.suggestionTapped(UUID(-22))) {
                $0.preparingSuggestion = UUID(-22)
            }
            await store.receive(\.suggestionPrepared) {
                $0.preparingSuggestion = nil
                $0.selectedSuggestion = UUID(-22)
                $0.kind = .coldWater
                $0.integerDigits = 5
                $0.fractionDigits = 3
                // The barcode is the only number of the water meter's shape on the photo.
                $0.serialNumber = "W5"
                $0.barcode = "W-5"
                $0.photo = try Self.referencePhoto(texts: ["00012.345"], capturedAt: .utc(2025, 3, 22))
            }
        }

        @Test func aQuestionAboutAMegawattHourMeterFillsTheFormWithItsUnit() async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.displayUnit = MeterDevice.DisplayUnit.megawattHour }.execute(db)
                try PhotoCandidate.insert {
                    PhotoCandidate(id: UUID(-30), photoCloudIdentifier: "cloud-30", capturedAt: .utc(2025, 3, 10), deviceID: UUID(-1), readSerialNumber: "E-9", tier: .newDevice, state: .open)
                }
                .execute(db)
            }
            let store = TestStore(initialState: MeterFormFeature.State(firstRegisterID: UUID(-90))) {
                MeterFormFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            let questions = try await database.read { db in try InboxRequest.ReplacementCard.load(meterID: nil, db) }
            await store.send(.suggestionsLoaded(questions))

            await store.send(.suggestionTapped(UUID(-30)))
            await store.receive(\.suggestionPrepared)
            #expect(store.state.kind == .electricity)
            #expect(store.state.displayUnit == .megawattHour)
        }

        @Test func editingAMeterOffersNoQuestions() async throws {
            let editing = try await database.read { db in try MeterFormFeature.State.editing(UUID(-2), in: db) }
            let form = try #require(editing)
            let store = TestStore(initialState: form) {
                MeterFormFeature()
            }

            await store.send(.task)
        }

        /// The Meter Replacement sheet for the water meter as the meter detail opens it today.
        private static func waterReplacement(_ database: any DatabaseReader) async throws -> TestStoreOf<MeterSwapFeature> {
            let state = try await waterReplacementState(database)
            return TestStore(initialState: state) {
                MeterSwapFeature()
            }
        }

        private static func waterReplacementState(_ database: any DatabaseReader) async throws -> MeterSwapFeature.State {
            try #require(
                try await database.read { db in
                    try MeterSwapFeature.State.recording(UUID(-2), prefill: MeterSwapFeature.Prefill(date: .utc(2025, 7, 10, hour: 9)), in: db)
                }
            )
        }

        private static func referencePhoto(texts: [String], capturedAt: Date = .utc(2025, 3, 20)) throws -> MeterFormFeature.ReferencePhoto {
            MeterFormFeature.ReferencePhoto(
                capturedAt: capturedAt,
                detectedTexts: texts,
                featurePrint: FeaturePrint(data: Data([7]), revision: 2),
                image: try ReferenceImage.downscaled(try ReferenceImageTests.jpeg(width: 300, height: 400), maxPixelSize: 1_024)
            )
        }
    }
}
