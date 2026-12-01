@testable import AppUI
import ComposableArchitecture
import CustomDump
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// "Replaces Another Meter…" in the electricity meter's detail: the old meter, kept as a second
    /// one until 1 January 2025, joins it.
    @MainActor
    @Suite struct MeterMergeFeatureTests {
        @Dependency(\.defaultDatabase) var database

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Electricity old", kind: .electricity, legacyID: UUID(-50))
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), serialNumber: "E-0", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2024, 1, 1))
                    Register(id: UUID(-4), meterID: UUID(-3), name: "HT", unit: .wattHour)
                    Register(id: UUID(-5), meterID: UUID(-3), name: "Day", unit: .wattHour)
                    Reading(id: UUID(-20), registerID: UUID(-4), deviceID: UUID(-3), value: 500_000, readAt: .utc(2024, 6, 1), source: .import)
                    Reading(id: UUID(-21), registerID: UUID(-5), deviceID: UUID(-3), value: 300_000, readAt: .utc(2024, 6, 1), source: .import)
                    Tariff(id: UUID(-3), meterID: UUID(-3), baseFeePerMonth: 1_000_000)
                    TariffPrice(id: UUID(-3), tariffID: UUID(-3), registerID: UUID(-4), pricePerUnit: 300_000)
                }
            }
        }

        @Test func mergingTheReplacedMeterMovesItsDataHereAndDeletesIt() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            // Water is another kind, so only the old electricity meter is offered.
            #expect(store.state.detail.mergeableMeters.map(\.id) == [UUID(-3)])
            let meter = try #require(store.state.detail.meter)
            let old = Meter(id: UUID(-3), name: "Electricity old", kind: .electricity, legacyID: UUID(-50))
            let oldHT = Register(id: UUID(-4), meterID: UUID(-3), name: "HT", unit: .wattHour)
            let oldDay = Register(id: UUID(-5), meterID: UUID(-3), name: "Day", unit: .wattHour)

            await store.send(.mergeButtonTapped)
            await store.receive(\.mergeSheetLoaded) {
                $0.merge = MeterMergeFeature.State(
                    meter: meter,
                    registers: store.state.detail.registers,
                    candidates: [MeterMergeFeature.Candidate(meter: old, registers: [oldDay, oldHT])]
                )
            }
            #expect(store.state.merge?.canSave == false)
            await store.send(\.merge.meterTapped, UUID(-3)) {
                $0.merge?.selectedMeterID = UUID(-3)
                $0.merge?.choices = [
                    MeterMergeFeature.RegisterChoice(id: UUID(-5), name: "Day", target: nil),
                    MeterMergeFeature.RegisterChoice(id: UUID(-4), name: "HT", target: UUID(-1))
                ]
            }
            var choices = try #require(store.state.merge?.choices)
            choices[id: UUID(-5)]?.target = UUID(-2)
            await store.send(\.merge.binding.choices, choices) {
                $0.merge?.choices = choices
            }
            await store.send(\.merge.saveButtonTapped) {
                $0.merge?.alert = .mergeMeters("Electricity old", into: "Electricity")
            }
            await store.send(\.merge.alert.mergeConfirmed) {
                $0.merge?.alert = nil
                $0.merge?.isSaving = true
            }
            await store.receive(\.merge.dismiss) {
                $0.merge = nil
            }

            let (meters, device, readings, tariff) = try await database.read { db in
                (
                    try Meter.order(by: \.name).fetchAll(db),
                    try MeterDevice.find(UUID(-3)).fetchOne(db),
                    try Reading.where { $0.id.in([UUID(-20), UUID(-21)]) }.order(by: \.id).fetchAll(db),
                    try Tariff.find(UUID(-3)).fetchOne(db)
                )
            }
            expectNoDifference(meters.map(\.name), ["Electricity", "Water"])
            #expect(meters.first?.legacyID == UUID(-50))
            #expect(device?.meterID == UUID(-1))
            #expect(device?.removedAt == .utc(2025, 1, 1))
            expectNoDifference(readings.map(\.registerID), [UUID(-1), UUID(-2)])
            #expect(tariff?.meterID == UUID(-1))
        }

        @Test func savingNeedsAChosenMeterWhoseRegistersAreMatchedByName() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.mergeButtonTapped)
            await store.receive(\.mergeSheetLoaded)

            await store.send(\.merge.saveButtonTapped)
            #expect(store.state.merge?.alert == nil)
            await store.send(\.merge.meterTapped, UUID(-3))
            expectNoDifference(store.state.merge?.choices.map(\.target), [nil, UUID(-1)])
        }

        @Test func twoRegistersSentToOneCannotBeSaved() {
            var state = MeterMergeFeature.State(
                meter: Meter(id: UUID(-1), name: "Electricity", kind: .electricity),
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                candidates: []
            )
            state.selectedMeterID = UUID(-3)
            state.choices = [
                MeterMergeFeature.RegisterChoice(id: UUID(-8), name: "Day", target: UUID(-1)),
                MeterMergeFeature.RegisterChoice(id: UUID(-9), name: "Night", target: UUID(-1))
            ]
            #expect(!state.canSave)

            state.choices[id: UUID(-9)]?.target = nil
            #expect(state.canSave)
        }

        @Test func aMeterGoneMeanwhileSaysSavingFailedAndKeepsTheSheet() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.mergeButtonTapped)
            await store.receive(\.mergeSheetLoaded)
            await store.send(\.merge.meterTapped, UUID(-3))
            await store.send(\.merge.saveButtonTapped)
            try await database.write { db in try Meter.find(UUID(-3)).delete().execute(db) }

            await store.send(\.merge.alert.mergeConfirmed)
            await store.receive(\.merge.saveFailed) {
                $0.merge?.isSaving = false
                $0.merge?.alert = .savingFailed(MeterMerge.Failure.meterNotFound)
            }
            #expect(store.state.merge != nil)
        }
    }
}
