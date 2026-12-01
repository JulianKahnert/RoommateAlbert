@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// The Edit Suggestion sheet: its Register pickers, its value headers, and why Confirm is disabled.
    @MainActor
    struct CandidateEditTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aSuggestionWithoutMeterAsksForOneAndHidesTheValueReasons() async throws {
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-6), photoCloudIdentifier: "cloud-picked", capturedAt: .utc(2025, 3, 7), tier: .probable, state: .open)
                }
            }
            let store = try await editStore(card: UUID(-6))
            // The empty reading would block too, but the meter comes first.
            #expect(store.state.confirmBlockers == [.noMeter])
            #expect(!store.state.canSave)

            await store.send(\.binding.meterID, UUID(-2)) {
                $0.meterID = UUID(-2)
                $0.values[id: 0]?.registerID = UUID(-3)
            }
            #expect(store.state.confirmBlockers == [.invalidReading(0)])

            await type("106.4", into: 0, store)
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
        }

        @Test func aMeterWithoutDeviceOnTheDayOfThePhotoBlocksUntilAnotherMeterIsChosen() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Gas", kind: .gas)
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Gas", unit: .liter)
                }
            }
            let store = try await editStore(card: UUID(-3))
            #expect(store.state.confirmBlockers.isEmpty)

            await store.send(\.binding.meterID, UUID(-3)) {
                $0.meterID = UUID(-3)
                $0.values[id: 0]?.registerID = UUID(-4)
            }
            #expect(store.state.confirmBlockers == [.noDevice])
            #expect(!store.state.canSave)

            await store.send(\.binding.meterID, UUID(-2)) {
                $0.meterID = UUID(-2)
                $0.values[id: 0]?.registerID = UUID(-3)
            }
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
        }

        @Test func aValueWithoutRegisterBlocksUntilOneIsChosen() async throws {
            let store = try await editStore(card: UUID(-3))

            await store.send(\.binding.meterID, UUID(-1)) {
                $0.meterID = UUID(-1)
                $0.values[id: 0]?.registerID = nil
            }
            #expect(store.state.confirmBlockers == [.noRegister(0)])
            #expect(!store.state.canSave)

            var values = store.state.values
            values[id: 0]?.registerID = UUID(-1)
            await store.send(\.binding.values, values) {
                $0.values = values
            }
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
        }

        @Test func aRegisterUsedTwiceBlocksTheSecondValueUntilItGetsAnother() async throws {
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(
                        id: UUID(-6),
                        photoCloudIdentifier: "cloud-two",
                        capturedAt: .utc(2025, 3, 8),
                        deviceID: UUID(-1),
                        readSerialNumber: "E-1",
                        readValues: [
                            PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_330_000),
                            PhotoCandidate.ReadValue(registerID: UUID(-2), value: 640_000)
                        ],
                        tier: .certain,
                        state: .open
                    )
                }
            }
            let store = try await editStore(card: UUID(-6))
            #expect(store.state.confirmBlockers.isEmpty)

            var values = store.state.values
            values[id: 1]?.registerID = UUID(-1)
            await store.send(\.binding.values, values) {
                $0.values = values
            }
            #expect(store.state.confirmBlockers == [.duplicateRegister(1)])
            #expect(!store.state.canSave)

            values[id: 1]?.registerID = UUID(-2)
            await store.send(\.binding.values, values) {
                $0.values = values
            }
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
        }

        @Test func anEmptyOrUnreadableReadingBlocksUntilAValidOneIsEntered() async throws {
            let store = try await editStore(card: UUID(-2))
            #expect(store.state.confirmBlockers.isEmpty)

            await type("", into: 0, store)
            #expect(store.state.confirmBlockers == [.invalidReading(0)])
            await type("1,100", into: 0, store)
            #expect(store.state.confirmBlockers == [.invalidReading(0)])
            #expect(!store.state.canSave)

            await type("0.62", into: 0, store)
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
        }

        @Test func savingInProgressIsNoBlockerButDisablesConfirm() async throws {
            let store = try await editStore(card: UUID(-2))
            var state = store.state
            state.isSaving = true
            #expect(state.confirmBlockers.isEmpty)
            #expect(!state.canSave)
        }

        @Test func removingTheSecondValueOfAOneRegisterMeterMakesItConfirmable() async throws {
            try await seedWaterCandidate(readValues: [PhotoCandidate.ReadValue(value: 106_200), PhotoCandidate.ReadValue(value: 106_300)])
            let store = try await editStore(card: UUID(-3))
            #expect(store.state.confirmBlockers == [.duplicateRegister(1)])
            #expect(store.state.showsRemoveValue)

            await store.send(.removeValueButtonTapped(1)) {
                $0.values.remove(id: 1)
            }
            #expect(store.state.confirmBlockers.isEmpty)
            #expect(store.state.canSave)
            #expect(!store.state.showsRemoveValue)
            #expect(store.state.header(for: 0) == nil)
        }

        @Test func theLastValueCannotBeRemoved() async throws {
            let store = try await editStore(card: UUID(-3))
            #expect(!store.state.showsRemoveValue)

            await store.send(.removeValueButtonTapped(0))
            #expect(store.state.values.ids == [0])
        }

        @Test func severalValuesAreHeadedByTheirRegisterCodeElseByPosition() async throws {
            try await seedWaterCandidate(readValues: [
                PhotoCandidate.ReadValue(value: 106_200),
                PhotoCandidate.ReadValue(obisCode: "1.8.0", value: 106_300),
                PhotoCandidate.ReadValue(value: 106_400)
            ])
            let store = try await editStore(card: UUID(-3))
            #expect(store.state.header(for: 0) == .position(1))
            #expect(store.state.header(for: 1) == .registerCode("1.8.0"))
            #expect(store.state.header(for: 2) == .position(3))

            await store.send(.removeValueButtonTapped(0)) {
                $0.values.remove(id: 0)
            }
            #expect(store.state.header(for: 1) == .registerCode("1.8.0"))
            #expect(store.state.header(for: 2) == .position(2))
        }

        @Test func oneValueHasNoHeader() async throws {
            let store = try await editStore(card: UUID(-2))
            #expect(store.state.header(for: 0) == nil)
        }

        @Test func openingTheSheetChoosesTheOnlyRegisterAndHidesItsPicker() throws {
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-3) })
            let state = CandidateEditFeature.State(card: card, photo: nil)

            #expect(state.values.map(\.registerID) == [UUID(-3)])
            #expect(state.showsRegisterPicker == false)
        }

        @Test func aValueWithoutRegisterGetsTheOnlyRegisterOfItsMeter() throws {
            var card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-3) })
            // The sheet does not rely on the inbox having filled it in.
            card.values[0].register = nil
            let state = CandidateEditFeature.State(card: card, photo: nil)

            #expect(state.values.map(\.registerID) == [UUID(-3)])
        }

        @Test func aValueWithoutTheOnlyRegisterKeepsThePicker() throws {
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-3) })
            var state = CandidateEditFeature.State(card: card, photo: nil)
            state.values[id: 0]?.registerID = nil

            #expect(state.showsRegisterPicker == true)
        }

        @Test func aMeterWithTwoRegistersShowsThePicker() throws {
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-2) })
            let state = CandidateEditFeature.State(card: card, photo: nil)

            #expect(state.showsRegisterPicker == true)
        }

        @Test func twoValuesOnAMeterWithOneRegisterKeepThePickers() async throws {
            try await seedWaterCandidate(readValues: [PhotoCandidate.ReadValue(value: 106_200), PhotoCandidate.ReadValue(value: 106_300)])
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-3) })
            let state = CandidateEditFeature.State(card: card, photo: nil)

            #expect(state.values.map(\.registerID) == [UUID(-3), UUID(-3)])
            #expect(state.showsRegisterPicker == true)
        }

        @Test func switchingTheMeterClearsAForeignRegisterAndChoosesTheOnlyOne() async throws {
            let store = try await editStore(card: UUID(-2))
            #expect(store.state.values.map(\.registerID) == [UUID(-2)])

            await store.send(\.binding.meterID, UUID(-2)) {
                $0.meterID = UUID(-2)
                $0.values[id: 0]?.registerID = UUID(-3)
            }
            #expect(store.state.showsRegisterPicker == false)
        }

        /// Replaces the read values of the water candidate, which has none with a Register.
        private func seedWaterCandidate(readValues: [PhotoCandidate.ReadValue]) async throws {
            try await database.write { db in
                try PhotoCandidate.find(UUID(-3)).update { $0.readValues = #bind(readValues) }.execute(db)
            }
        }

        private func editStore(card id: PhotoCandidate.ID) async throws -> TestStoreOf<CandidateEditFeature> {
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == id })
            let state = CandidateEditFeature.State(card: card, photo: nil)
            try await state.$choices.load()
            return TestStore(initialState: state) { CandidateEditFeature() }
        }

        private func type(
            _ text: String,
            into id: CandidateEditFeature.EditedValue.ID,
            _ store: TestStoreOf<CandidateEditFeature>
        ) async {
            var values = store.state.values
            values[id: id]?.text = text
            await store.send(\.binding.values, values) {
                $0.values = values
            }
        }
    }
}
