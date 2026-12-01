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
    @Suite struct MeterDetailFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func enteringAReadingByHandAddsItToTheHistory() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            let history = store.state.detail.readings
            let devices = store.state.detail.devices

            await store.send(.addReadingButtonTapped) {
                $0.manualReading = ManualReadingFeature.State(
                    deviceID: UUID(-1),
                    devices: devices,
                    registers: registers,
                    history: history,
                    readAt: .utc(2025, 7, 10, hour: 9)
                )
            }
            await store.send(\.manualReading.binding.registerID, UUID(-2)) {
                $0.manualReading?.registerID = UUID(-2)
            }
            await store.send(\.manualReading.binding.value, "1100,5") {
                $0.manualReading?.value = "1100,5"
            }
            #expect(store.state.manualReading?.parsedValue == nil)
            await store.send(\.manualReading.binding.value, "1100.5") {
                $0.manualReading?.value = "1100.5"
            }
            #expect(store.state.manualReading?.plausibility == .plausible)
            await store.send(\.manualReading.saveButtonTapped) {
                $0.manualReading?.isSaving = true
            }
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            @Shared(.enteredReadings) var entered
            #expect(entered == 1)

            try await store.state.$detail.load()
            expectNoDifference(
                store.state.detail.readings.first,
                Reading(
                    id: UUID(0),
                    registerID: UUID(-2),
                    deviceID: UUID(-1),
                    value: 1_100_500,
                    readAt: .utc(2025, 7, 10, hour: 9),
                    source: .manual
                )
            )
        }

        @Test func aLowerValueIsFlaggedButCanStillBeSaved() {
            var state = ManualReadingFeature.State(
                deviceID: UUID(-1),
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                history: [Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_295_000, readAt: .utc(2025, 3, 1), source: .photo)],
                readAt: .utc(2025, 3, 2)
            )

            state.value = "1200"

            #expect(state.plausibility == .decreasing)
            #expect(state.parsedValue == 1_200_000)
        }

        @Test func deletingReadingsRemovesThem() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }

            await store.send(.readingsDeleted([UUID(-8)]))
            await store.finish()

            try await store.state.$detail.load()
            #expect(store.state.detail.readings.map(\.id) == [UUID(-7)])
        }

        @Test func theTariffsAreListedNewestFirstWithTheirPrices() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning, TariffFixtures.dearer], $0) }

            let electricity = MeterDetailFeature.State(meterID: UUID(-1))
            let water = MeterDetailFeature.State(meterID: UUID(-2))

            #expect(electricity.detail.tariffs.map(\.id) == [UUID(-12), UUID(-11)])
            #expect(electricity.detail.tariffs.first?.price(of: UUID(-1)) == 358_000)
            #expect(electricity.detail.tariffs.first?.price(of: UUID(-2)) == 283_000)
            #expect(water.detail.tariffs.isEmpty)
        }

        @Test func addingATariffOpensTheFormPrefilledFromTheLatestOne() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning, TariffFixtures.dearer], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            let tariffs = store.state.detail.tariffs

            await store.send(.addTariffButtonTapped) {
                $0.tariffForm = TariffFormFeature.State(adding: UUID(-1), kind: .electricity, registers: registers, displayUnit: .kilowattHour, tariffs: tariffs, now: .utc(2025, 7, 10, hour: 9))
            }
            #expect(store.state.tariffForm?.tariffID == nil)
            #expect(store.state.tariffForm?.baseFee == "13.9")
            #expect(store.state.tariffForm?.validFrom == .utc(2025, 7, 10))
        }

        @Test func tappingATariffOpensItForEditingAndAnUnknownOneDoesNothing() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            let tariffs = store.state.detail.tariffs

            await store.send(.tariffTapped(UUID(-99)))
            await store.send(.tariffTapped(UUID(-11))) {
                $0.tariffForm = TariffFormFeature.State(editing: tariffs[0], kind: .electricity, registers: registers, displayUnit: .kilowattHour, tariffs: tariffs)
            }
            #expect(store.state.tariffForm?.tariffID == UUID(-11))
            #expect(store.state.tariffForm?.hasStart == false)
        }

        @Test func theTariffFormKnowsTheKindOfItsMeter() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers

            await store.send(.addTariffButtonTapped) {
                $0.tariffForm = TariffFormFeature.State(adding: UUID(-2), kind: .coldWater, registers: registers, displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10, hour: 9))
            }
            #expect(store.state.tariffForm?.kind == .coldWater)
        }

        @Test func deletingTariffsRemovesThemWithTheirPrices() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning, TariffFixtures.dearer], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }

            await store.send(.tariffsDeleted([UUID(-12)]))
            await store.finish()

            try await store.state.$detail.load()
            #expect(store.state.detail.tariffs.map(\.id) == [UUID(-11)])
            #expect(try await database.read { db in try TariffPrice.fetchCount(db) } == 2)
        }

        @Test func aFailedDeleteOfTariffsSaysDeletingFailed() async throws {
            try await database.write { db in
                try TariffFixtures.seed([TariffFixtures.beginning], db)
                try #sql(#"CREATE TRIGGER "keepTariffs" BEFORE DELETE ON "tariffs" BEGIN SELECT RAISE(ABORT, 'kept'); END"#).execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.tariffsDeleted([UUID(-11)]))
            await store.receive(\.deleteFailed)

            struct Kept: Error {}
            #expect(store.state.alert?.title == AlertState<MeterDetailFeature.Action.Alert>.deletingFailed(Kept()).title)
            #expect(try await database.read { db in try Tariff.find(UUID(-11)).fetchCount(db) } == 1)
        }

        @Test func aFallingReadingShowsTwoReadingsBeforeAndAfterItWithTheirChange() async throws {
            // HT runs at 5 kWh a day; 200 kWh on 1 April is a typo, May's reading is back above March's.
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 200_000, readAt: .utc(2025, 4, 1), source: .photo)
                    Reading(id: UUID(-21), registerID: UUID(-1), deviceID: UUID(-1), value: 1_450_000, readAt: .utc(2025, 5, 1), source: .photo)
                    Reading(id: UUID(-22), registerID: UUID(-1), deviceID: UUID(-1), value: 1_600_000, readAt: .utc(2025, 6, 1), source: .photo)
                }
            }
            let detail = try await database.read { db in try MeterDetailRequest(meterID: UUID(-1)).fetch(db) }
            let falling = try #require(detail.fallingReadings.first)

            let surroundings = detail.surroundings(of: falling)

            #expect(surroundings.map(\.reading.id) == [UUID(-2), UUID(-3), UUID(-20), UUID(-21), UUID(-22)])
            #expect(surroundings.map(\.change) == [.perDay(5_000), .perDay(5_000), .fall(-1_095_000), .perDay(41_667), .perDay(4_839)])
            #expect(DeviceSwap.judge(falling, among: detail.readings) == .typo(expected: 1_373_770))
        }

        @Test func correctingAFallingReadingOpensItInEditReading() async throws {
            try await database.write { db in
                try db.seed { Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 200_000, readAt: .utc(2025, 4, 1), source: .photo) }
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let detail = store.state.detail
            let falling = try #require(detail.fallingReadings.first)

            await store.send(.readingTapped(falling.id)) {
                $0.manualReading = ManualReadingFeature.State(editing: falling, devices: detail.devices, registers: detail.registers, history: detail.readings)
            }
            #expect(store.state.manualReading?.readingID == UUID(-20))
        }

        @Test func expandingTheReadingsOfOneRegisterLeavesTheOthersCollapsed() async throws {
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_450_000, readAt: .utc(2025, 4, 1), source: .photo)
                    Reading(id: UUID(-21), registerID: UUID(-1), deviceID: UUID(-1), value: 1_600_000, readAt: .utc(2025, 5, 1), source: .photo)
                }
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            #expect(store.state.shownReadings(of: UUID(-1)).map(\.id) == [UUID(-21), UUID(-20), UUID(-3), UUID(-2)])

            await store.send(.readingsExpansionToggled(UUID(-1))) {
                $0.expandedRegisters = [UUID(-1)]
            }
            #expect(store.state.shownReadings(of: UUID(-1)).count == 5)
            #expect(store.state.shownReadings(of: UUID(-2)).count == 3)

            await store.send(.readingsExpansionToggled(UUID(-1))) {
                $0.expandedRegisters = []
            }
            #expect(store.state.shownReadings(of: UUID(-1)).count == 4)
        }

        @Test func aFailedDeleteOfReadingsSaysDeletingFailed() async throws {
            try await database.write { db in
                try #sql(#"CREATE TRIGGER "keepReadings" BEFORE DELETE ON "readings" BEGIN SELECT RAISE(ABORT, 'kept'); END"#).execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingsDeleted([UUID(-8)]))
            await store.receive(\.deleteFailed)

            struct Kept: Error {}
            #expect(store.state.alert?.title == AlertState<MeterDetailFeature.Action.Alert>.deletingFailed(Kept()).title)
            #expect(try await database.read { db in try Reading.find(UUID(-8)).fetchCount(db) } == 1)
        }
    }
}
