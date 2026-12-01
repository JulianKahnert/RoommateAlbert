@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

/// The app is free: every meter and every reading saves without a purchase. The seed holds
/// electricity `UUID(-1)` and water `UUID(-2)`, so each test below acts on a meter beyond the first.
extension AppUISuite {
    @MainActor
    @Suite(
        .dependencies {
            $0.dismiss = DismissEffect {}
            $0[PhotoLibraryClient.self].image = { _, _ in Data([9]) }
            $0[PhotoLibraryClient.self].localIdentifier = { "local/\($0)" }
            $0[MeterRecognizer.self].featurePrint = { _ in FeaturePrint(data: Data([7]), revision: 2) }
        }
    )
    struct FreeMetersTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aSecondMeterSaves() async throws {
            let store = TestStore(initialState: gasMeterForm()) { MeterFormFeature() }

            await store.send(.saveButtonTapped) {
                $0.isSaving = true
            }
            await store.finish()
            #expect(try await meterCount() == 3)
        }

        @Test func aReadingOfAnotherMeterSaves() async throws {
            let store = TestStore(initialState: manualReading(meter: UUID(-2), register: UUID(-3), device: UUID(-2))) {
                ManualReadingFeature()
            }

            await store.send(.saveButtonTapped) {
                $0.isSaving = true
            }
            await store.finish()
            #expect(try await readingCount(register: UUID(-3)) == 3)
        }

        @Test func confirmingASuggestionOfAnotherMeterConfirmsRightAway() async throws {
            let store = TestStore(initialState: InboxFeature.State()) { InboxFeature() }

            await store.send(.confirmButtonTapped(UUID(-3))) {
                $0.confirming = [UUID(-3)]
            }
            await store.finish()
            #expect(try await readingCount(register: UUID(-3)) == 3)
        }

        @Test func correctingASuggestionOntoAnotherMeterSaves() async throws {
            let card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-3) })
            let state = CandidateEditFeature.State(card: card, photo: nil)
            try await state.$choices.load()
            let store = TestStore(initialState: state) { CandidateEditFeature() }

            await store.send(.saveButtonTapped) {
                $0.isSaving = true
            }
            await store.receive(\.delegate.confirmed)
            await store.finish()
            #expect(try await readingCount(register: UUID(-3)) == 3)
        }

        // A replacement writes a device and its final and installation readings.
        @Test func replacingAnotherMeterSaves() async throws {
            var state = try MeterSwapFeature.State.seededWater(MeterSwapFeature.Prefill(date: .utc(2025, 3, 2)))
            state.serialNumber = "W-2"
            #expect(state.canSave)
            let store = TestStore(initialState: state) { MeterSwapFeature() }

            await store.send(.saveButtonTapped) {
                $0.isSaving = true
            }
            await store.finish()
            #expect(try await deviceCount(meter: UUID(-2)) == 2)
        }

        @Test func keepingADeviceAsASeparateMeterKeepsItRightAway() async throws {
            // Only a meter with a second device can hand one over.
            try await database.write { db in
                try DeviceSwap.record(
                    DeviceSwap.Swap(
                        meterID: UUID(-2),
                        date: .utc(2025, 3, 2),
                        newDevice: MeterDevice(id: UUID(-20), meterID: UUID(-2), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 2))
                    ),
                    uuid: .incrementing,
                    db
                )
            }
            let device = try #require(try await database.read { db in try MeterDevice.find(UUID(-20)).fetchOne(db) })
            var state = DeviceFeature.State(device: device, meterName: "Water", canKeepAsSeparateMeter: true, showsDisplayUnit: false, readingCount: 0)
            state.alert = .keepAsSeparateMeter(name: "Water 2", meterName: "Water")
            let store = TestStore(initialState: state) { DeviceFeature() }

            await store.send(\.alert.keepAsSeparateMeterConfirmed) {
                $0.alert = nil
                $0.isSaving = true
            }
            await store.finish()
            #expect(try await meterCount() == 3)
        }

        // MARK: - Helpers

        private func deviceCount(meter: Meter.ID) async throws -> Int {
            try await database.read { db in try MeterDevice.where { $0.meterID.eq(meter) }.fetchCount(db) }
        }

        private func gasMeterForm() -> MeterFormFeature.State {
            var form = MeterFormFeature.State(firstRegisterID: UUID(100))
            form.name = "Gas"
            form.kind = .gas
            form.registers[id: UUID(100)]?.name = "Gas"
            return form
        }

        private func manualReading(meter: Meter.ID, register: Register.ID, device: MeterDevice.ID) -> ManualReadingFeature.State {
            var state = ManualReadingFeature.State(
                deviceID: device,
                registers: [Register(id: register, meterID: meter, name: "Register", unit: .liter)],
                history: [],
                readAt: .utc(2025, 7, 1)
            )
            state.value = "200000"
            return state
        }

        private func meterCount() async throws -> Int {
            try await database.read { db in try Meter.fetchCount(db) }
        }

        private func readingCount(register: Register.ID) async throws -> Int {
            try await database.read { db in try Reading.where { $0.registerID.eq(register) }.fetchCount(db) }
        }
    }
}
