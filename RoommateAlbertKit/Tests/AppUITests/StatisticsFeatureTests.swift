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
    @MainActor
    @Suite struct StatisticsFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func startsOnTheLatestMonthOfTheFirstMeter() throws {
            let state = StatisticsFeature.State()

            #expect(state.meter?.meter.name == "Electricity")
            #expect(state.year == 2025)
            #expect(state.month == .utc(2025, 2, 1))
            let highTariff = try #require(state.meter?.series.first)
            #expect(highTariff.register.name == "HT")
            #expect(highTariff.monthly == [
                ConsumptionValue(start: .utc(2025, 1, 1), value: 155_000),
                ConsumptionValue(start: .utc(2025, 2, 1), value: 140_000)
            ])
            #expect(highTariff.daily.count == 59)
            #expect(state.meter?.deviceSwaps == [])
        }

        @Test func startsOnTheFirstMeterWithConsumption() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Attic", kind: .heat)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 1, 1))
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Heat", unit: .wattHour)
                    Reading(id: UUID(-9), registerID: UUID(-4), deviceID: UUID(-3), value: 1_000, readAt: .utc(2025, 1, 1), source: .manual)
                }
            }

            let state = StatisticsFeature.State()

            #expect(state.statistics.first?.meter.name == "Attic")
            #expect(state.meter?.meter.name == "Electricity")
            #expect(state.year == 2025)
        }

        @Test func aMeterWithoutConsumptionShowsNoYearOrMonth() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Attic", kind: .heat)
                }
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.meterSelected(UUID(-3))) {
                $0.selectedMeterID = UUID(-3)
            }
            #expect(store.state.meter?.meter.name == "Attic")
            #expect(store.state.year == nil)
            #expect(store.state.month == nil)
            await store.send(.meterSelected(UUID(-1))) {
                $0.selectedMeterID = UUID(-1)
            }
            #expect(store.state.year == 2025)
        }

        @Test func tappingAMonthAndADayChoosesThem() async {
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.monthSelected(.utc(2025, 1, 17, hour: 8))) {
                $0.selectedMonth = .utc(2025, 1, 1)
            }
            await store.send(.daySelected(.utc(2025, 1, 10, hour: 13))) {
                $0.selectedDay = .utc(2025, 1, 10)
            }
            #expect(store.state.day == .utc(2025, 1, 10))
            // Lifting the finger clears Charts' selection; the chosen day stays.
            await store.send(.daySelected(nil))
            await store.send(.monthSelected(.utc(2025, 1, 3)))
            await store.send(.monthSelected(.utc(2025, 2, 3))) {
                $0.selectedMonth = .utc(2025, 2, 1)
                $0.selectedDay = nil
            }
        }

        @Test func anotherMeterOrYearStartsFromItsLatestMonth() async {
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.monthSelected(.utc(2025, 1, 17))) {
                $0.selectedMonth = .utc(2025, 1, 1)
            }
            await store.send(.meterSelected(UUID(-2))) {
                $0.selectedMeterID = UUID(-2)
                $0.selectedMonth = nil
            }
            #expect(store.state.meter?.meter.name == "Water")
            #expect(store.state.month == .utc(2025, 2, 1))
            await store.send(.yearSelected(2024)) {
                $0.selectedYear = 2024
            }
            // No consumption in 2024: the latest year stays shown.
            #expect(store.state.year == 2025)
        }

        @Test func aDeviceSwapIsMarkedAndNeverSpannedByConsumption() async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-2)).update { $0.removedAt = #bind(.utc(2025, 2, 1)) }.execute(db)
                try db.seed {
                    MeterDevice(id: UUID(-3), meterID: UUID(-2), serialNumber: "W-2", integerDigits: 6, fractionDigits: 0, installedAt: .utc(2025, 2, 1))
                    Reading(id: UUID(-9), registerID: UUID(-3), deviceID: UUID(-2), value: 103_100, readAt: .utc(2025, 2, 1), source: .manual)
                    Reading(id: UUID(-10), registerID: UUID(-3), deviceID: UUID(-3), value: 10, readAt: .utc(2025, 2, 1), source: .manual)
                }
                try Reading.find(UUID(-8)).update {
                    $0.deviceID = UUID(-3)
                    $0.value = 2_810
                }
                .execute(db)
            }

            let water = try #require(StatisticsFeature.State().statistics.first { $0.meter.name == "Water" })

            #expect(water.deviceSwaps == [.utc(2025, 2, 1)])
            #expect(water.series.first?.monthly == [
                ConsumptionValue(start: .utc(2025, 1, 1), value: 3_100),
                ConsumptionValue(start: .utc(2025, 2, 1), value: 2_800)
            ])
        }

        @Test func aSwapWithoutAFinalReadingLeavesAGapThatTheMonthNamesAndTheDailyLineSkips() async throws {
            try await database.write { db in try seedWaterSwapWithoutFinalReading(db) }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.meterSelected(UUID(-2))) {
                $0.selectedMeterID = UUID(-2)
            }
            #expect(store.state.month == .utc(2025, 2, 1))

            let meter = try #require(store.state.meter)
            let gap = StatisticsFeature.Gap(meterName: "Water", interval: DateInterval(start: .utc(2025, 2, 10), end: .utc(2025, 2, 20)))
            expectNoDifference(store.state.gaps(of: [meter], in: store.state.monthInterval), [gap])
            expectNoDifference(store.state.gaps(of: [meter], in: DateInterval(start: .utc(2025, 1, 1), end: .utc(2025, 2, 1))), [])
            let daily = try #require(meter.series.first.map { store.state.values($0.daily, in: store.state.monthInterval) })
            expectNoDifference(
                store.state.segments(of: daily).map { segment in segment.map(\.start) },
                [
                    (1...9).map { Date.utc(2025, 2, $0) },
                    (20...28).map { Date.utc(2025, 2, $0) }
                ]
            )
        }

        @Test func theMonthsReadingsAreListedNewestFirstAcrossRegisters() async throws {
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-9), registerID: UUID(-2), deviceID: UUID(-1), value: 530_000, readAt: .utc(2025, 1, 15), source: .manual)
                }
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            #expect(store.state.monthReadings.map(\.id) == [UUID(-2), UUID(-5)])
            #expect(store.state.monthReadings.map(\.register.name) == ["HT", "NT"])
            await store.send(.monthSelected(.utc(2025, 1, 20))) {
                $0.selectedMonth = .utc(2025, 1, 1)
            }
            #expect(store.state.monthReadings.map(\.id) == [UUID(-9), UUID(-1), UUID(-4)])
            await store.send(.meterSelected(UUID(-2))) {
                $0.selectedMeterID = UUID(-2)
                $0.selectedMonth = nil
            }
            // Water has no reading in February; its consumption is interpolated across it.
            #expect(store.state.month == .utc(2025, 2, 1))
            #expect(store.state.monthReadings.isEmpty)
        }

        @Test func aReadingInAYearWithoutAFullDayOfConsumptionCanBeListed() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Gas", kind: .gas)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2026, 1, 1))
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Gas", unit: .liter)
                    Reading(id: UUID(-9), registerID: UUID(-4), deviceID: UUID(-3), value: 1_000, readAt: .utc(2026, 12, 1), source: .manual)
                    Reading(id: UUID(-10), registerID: UUID(-4), deviceID: UUID(-3), value: 4_100, readAt: .utc(2027, 1, 1, hour: 10), source: .manual)
                }
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.meterSelected(UUID(-3))) {
                $0.selectedMeterID = UUID(-3)
            }
            #expect(store.state.meter?.years == [2026, 2027])
            // The default stays on the latest consumption, not on the reading's empty year.
            #expect(store.state.year == 2026)
            await store.send(.yearSelected(2027)) {
                $0.selectedYear = 2027
            }
            #expect(store.state.month == .utc(2027, 1, 1))
            #expect(store.state.monthReadings.map(\.id) == [UUID(-10)])
        }

        @Test func anMWhDisplayShowsTheKilowattHoursItResolvesWithoutDecimals() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Heat", kind: .heat)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 1, 1), displayUnit: .megawattHour)
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Heat", unit: .wattHour)
                    Reading(id: UUID(-9), registerID: UUID(-4), deviceID: UUID(-3), value: 12_345_000, readAt: .utc(2025, 1, 1), source: .manual)
                }
            }

            let statistics = StatisticsFeature.State().statistics
            let heat = try #require(statistics.first { $0.meter.name == "Heat" })
            let electricity = try #require(statistics.first { $0.meter.name == "Electricity" })

            // 12.345 MWh resolves 1 kWh: 12,345 kWh, not 12,345.000 kWh.
            #expect(heat.fractionDigits(of: try #require(heat.series.first?.readings.first)) == 0)
            #expect(heat.currentFractionDigits == 0)
            // A kWh display with one decimal keeps it.
            #expect(electricity.fractionDigits(of: try #require(electricity.series.first?.readings.first)) == 1)
            #expect(electricity.currentFractionDigits == 1)
        }

        @Test func aMeterWithASingleReadingHasNoYear() async throws {
            try await database.write { db in
                try db.seed {
                    Meter(id: UUID(-3), name: "Gas", kind: .gas)
                    MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2026, 1, 1))
                    Register(id: UUID(-4), meterID: UUID(-3), name: "Gas", unit: .liter)
                    Reading(id: UUID(-9), registerID: UUID(-4), deviceID: UUID(-3), value: 1_000, readAt: .utc(2026, 12, 1), source: .manual)
                }
            }

            let gas = try #require(StatisticsFeature.State().statistics.first { $0.meter.name == "Gas" })

            #expect(gas.years == [])
        }

        @Test func tappingAReadingOpensItPrefilled() async throws {
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }
            let meter = try #require(store.state.meter)
            let reading = try #require(store.state.monthReadings.first?.reading)

            await store.send(.readingTapped(reading.id)) {
                $0.manualReading = ManualReadingFeature.State(
                    editing: reading,
                    devices: meter.devices,
                    registers: meter.series.map(\.register),
                    history: meter.series.flatMap(\.readings)
                )
            }
            #expect(store.state.manualReading?.registers.map(\.name) == ["HT", "NT"])
            #expect(store.state.manualReading?.history.count == 5)
        }

        @Test func savingTheSheetUpdatesTheList() async throws {
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }
            let meter = try #require(store.state.meter)
            let reading = try #require(store.state.monthReadings.first?.reading)
            await store.send(.readingTapped(reading.id)) {
                $0.manualReading = ManualReadingFeature.State(
                    editing: reading,
                    devices: meter.devices,
                    registers: meter.series.map(\.register),
                    history: meter.series.flatMap(\.readings)
                )
            }

            await store.send(\.manualReading.binding.value, "1160") {
                $0.manualReading?.value = "1160"
            }
            await store.send(\.manualReading.saveButtonTapped) {
                $0.manualReading?.isSaving = true
            }
            await store.receive(\.manualReading.dismiss) {
                $0.manualReading = nil
            }

            try await store.state.$statistics.load()
            #expect(store.state.monthReadings.first?.reading.value == 1_160_000)
        }

        @Test func deletingAReadingRemovesItFromTheList() async throws {
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.readingsDeleted([UUID(-2)]))
            await store.finish()

            try await store.state.$statistics.load()
            #expect(store.state.monthReadings.map(\.id) == [UUID(-5)])
        }

        @Test func aFailedDeleteSaysDeletingFailed() async throws {
            try await database.write { db in
                try #sql(#"CREATE TRIGGER "keepReadings" BEFORE DELETE ON "readings" BEGIN SELECT RAISE(ABORT, 'kept'); END"#).execute(db)
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.readingsDeleted([UUID(-2)]))
            await store.receive(\.deleteFailed)

            struct Kept: Error {}
            #expect(store.state.alert?.title == AlertState<Never>.deletingFailed(Kept()).title)
            #expect(try await database.read { db in try Reading.find(UUID(-2)).fetchCount(db) } == 1)
        }

        // MARK: Costs

        @Test func costsFollowTheTariffOfEachMeter() async throws {
            try await database.write { try seedElectricityTariff($0) }

            let state = StatisticsFeature.State()

            // HT 5 kWh at 0.30 and NT 2 kWh at 0.20 a day, and a base fee of 31 a month.
            let electricity = try #require(state.meter)
            #expect(electricity.tariffs.map(\.id) == [UUID(-1)])
            #expect(electricity.dailyCosts.count == 59)
            #expect(electricity.monthlyCosts == [
                CostValue(start: .utc(2025, 1, 1), usage: 58_900_000, baseFee: 31_000_000),
                CostValue(start: .utc(2025, 2, 1), usage: 53_200_000, baseFee: 31_000_000)
            ])
            let water = try #require(state.statistics.first { $0.meter.name == "Water" })
            #expect(water.tariffs.isEmpty)
            #expect(water.dailyCosts.isEmpty)
            #expect(water.monthlyCosts.isEmpty)
        }

        @Test func aNewTariffAppliesFromItsFirstDay() async throws {
            try await database.write { db in
                try db.seed {
                    Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 0)
                    Tariff(id: UUID(-2), meterID: UUID(-1), validFrom: .utc(2025, 2, 1), baseFeePerMonth: 0)
                    TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 300_000)
                    TariffPrice(id: UUID(-2), tariffID: UUID(-2), registerID: UUID(-1), pricePerUnit: 600_000)
                }
            }

            let electricity = try #require(StatisticsFeature.State().meter)

            // HT runs 5 kWh a day; NT has no price in either tariff and costs nothing.
            #expect(electricity.tariffs.map(\.id) == [UUID(-1), UUID(-2)])
            #expect(electricity.monthlyCosts.map(\.usage) == [31 * 1_500_000, 28 * 3_000_000])
        }

        @Test func aMeterWithoutATariffIsLeftOutOfTheCosts() async throws {
            let without = StatisticsFeature.State()
            #expect(without.costMeters.isEmpty)
            #expect(without.costYears.isEmpty)
            #expect(without.costYear == nil)
            #expect(without.costMonth == nil)
            #expect(without.costAveragePerMonth == nil)

            try await database.write { try seedElectricityTariff($0) }
            let with = StatisticsFeature.State()

            #expect(with.costMeters.map(\.meter.name) == ["Electricity"])
        }

        @Test func theCostsModeStartsOnTheLatestMonthWithCosts() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWaterTariff(db)
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            #expect(store.state.mode == .consumption)
            await store.send(.modeSelected(.costs)) {
                $0.mode = .costs
            }
            #expect(store.state.costMeters.map(\.meter.name) == ["Electricity", "Water"])
            #expect(store.state.costYears == [2025])
            #expect(store.state.costYear == 2025)
            // Water has costs from February on, electricity from January.
            #expect(store.state.costMonth == .utc(2025, 2, 1))
            #expect(store.state.costYearInterval == DateInterval(start: .utc(2025, 1, 1), end: .utc(2026, 1, 1)))
            #expect(store.state.costMonthInterval == DateInterval(start: .utc(2025, 2, 1), end: .utc(2025, 3, 1)))
            await store.send(.modeSelected(.consumption)) {
                $0.mode = .consumption
            }
        }

        @Test func theCostsOfAMonthAndAYearAddUpAcrossTheMeters() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWaterTariff(db)
            }

            let state = StatisticsFeature.State()

            let meters = state.costMeters
            let february = meters.map { state.costs($0.monthlyCosts, in: state.costMonthInterval) }
            #expect(february.map(\.total) == [84_200_000, 14_200_000])
            #expect(february.map(\.usage) == [53_200_000, 11_200_000])
            #expect(february.map(\.baseFee) == [31_000_000, 3_000_000])
            #expect(meters.map { state.costs($0.monthlyCosts, in: state.costYearInterval).total } == [174_100_000, 14_200_000])
            // Each meter's average per month over its days with costs, added up.
            #expect(state.costAveragePerMonth == 89_816_419 + 15_436_161)
            #expect(state.costComparison == nil)
        }

        @Test func theCostsOfAnIntervalKeepTheFeedInCredit() {
            let state = StatisticsFeature.State()
            let day = Date(timeIntervalSince1970: 0)
            let values = [
                CostValue(start: day, usage: 5_000_000, baseFee: 2_000_000, feedIn: -3_000_000),
                CostValue(start: day + 86_400, usage: 1_000_000, baseFee: 1_000_000, feedIn: -1_000_000)
            ]

            let sum = state.costs(values, in: DateInterval(start: day, duration: 2 * 86_400))

            #expect(sum.feedIn == -4_000_000)
            #expect(sum.total == 5_000_000)
        }

        @Test func aYearIsComparedWithTheYearBeforeOverTheDaysBothHaveCostsFor() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWood(db)
            }
            var state = StatisticsFeature.State()

            // Wood costs 1 kWh a day; its tariff is 10 % dearer from 2026 on, and 2026 has 59 days so far.
            #expect(state.costYear == 2026)
            #expect(state.costComparison == CostComparison(current: 6_490_000, previous: 5_900_000))
            #expect(state.costComparison?.change == 0.1)
            state.selectedYear = 2025
            #expect(state.costComparison == nil)
        }

        @Test func tappingAMonthInTheCostsModeChoosesItAmongTheMonthsWithCosts() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWood(db)
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.modeSelected(.costs)) {
                $0.mode = .costs
            }
            #expect(store.state.costYears == [2025, 2026])
            #expect(store.state.costYear == 2026)
            #expect(store.state.costMonth == .utc(2026, 2, 1))
            // The consumption mode shows the first meter's latest month, which is another one.
            #expect(store.state.month == .utc(2025, 2, 1))
            // The month shown in the costs mode is already chosen.
            await store.send(.monthSelected(.utc(2026, 2, 10)))
            await store.send(.monthSelected(.utc(2026, 1, 10))) {
                $0.selectedMonth = .utc(2026, 1, 1)
            }
            #expect(store.state.costMonth == .utc(2026, 1, 1))
            await store.send(.yearSelected(2025)) {
                $0.selectedYear = 2025
                $0.selectedMonth = nil
            }
            // Wood has costs in every month of 2025, electricity only in January and February.
            #expect(store.state.costYear == 2025)
            #expect(store.state.costMonth == .utc(2025, 12, 1))
            // No costs in 2024: the latest year with costs stays shown.
            await store.send(.yearSelected(2024)) {
                $0.selectedYear = 2024
            }
            #expect(store.state.costYear == 2026)
        }

        @Test func switchingTheModeKeepsTheChosenYearAndMonth() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWood(db)
            }
            let store = TestStore(initialState: StatisticsFeature.State()) {
                StatisticsFeature()
            }

            await store.send(.yearSelected(2025)) {
                $0.selectedYear = 2025
            }
            await store.send(.monthSelected(.utc(2025, 1, 10))) {
                $0.selectedMonth = .utc(2025, 1, 1)
            }
            await store.send(.modeSelected(.costs)) {
                $0.mode = .costs
            }
            #expect(store.state.costYear == 2025)
            #expect(store.state.costMonth == .utc(2025, 1, 1))
            await store.send(.monthSelected(.utc(2025, 3, 10))) {
                $0.selectedMonth = .utc(2025, 3, 1)
            }
            await store.send(.modeSelected(.consumption)) {
                $0.mode = .consumption
            }
            // Electricity has no consumption in March, but the chosen month stays.
            #expect(store.state.year == 2025)
            #expect(store.state.month == .utc(2025, 3, 1))
        }

        @Test func aMeterWithoutCostsInAMonthHasNoRowForIt() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWaterTariff(db)
            }

            let state = StatisticsFeature.State()

            // Water's tariff starts in February.
            let january = DateInterval(start: .utc(2025, 1, 1), end: .utc(2025, 2, 1))
            let february = DateInterval(start: .utc(2025, 2, 1), end: .utc(2025, 3, 1))
            #expect(state.costMeters(in: january).map(\.meter.name) == ["Electricity"])
            #expect(state.costMeters(in: february).map(\.meter.name) == ["Electricity", "Water"])
        }

        @Test func metersOfOneKindGetShadesOfTheKindsColor() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                try seedWaterTariff(db)
                try db.seed {
                    Meter(id: UUID(-4), name: "Bath Water", kind: .coldWater)
                    Tariff(id: UUID(-5), meterID: UUID(-4), baseFeePerMonth: 0)
                    Meter(id: UUID(-5), name: "Water", kind: .coldWater)
                    Tariff(id: UUID(-6), meterID: UUID(-5), baseFeePerMonth: 0)
                }
            }

            let state = StatisticsFeature.State()

            // By name: Bath Water, Electricity, Water, Water; two meters may share a name.
            #expect(state.costMeters.map(\.id) == [UUID(-4), UUID(-1), UUID(-2), UUID(-5)])
            #expect(state.costShades == [UUID(-4): 0, UUID(-1): 0, UUID(-2): 1, UUID(-5): 2])
        }

        @Test func aMonthWithCostsOnSomeDaysOnlySaysWhichDays() async throws {
            try await database.write { db in
                try seedElectricityTariff(db)
                // Gas read on 1 and 11 March: costs for 1 to 10 March.
                try db.seed {
                    Meter(id: UUID(-4), name: "Gas", kind: .gas)
                    MeterDevice(id: UUID(-4), meterID: UUID(-4), integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 3, 1))
                    Register(id: UUID(-5), meterID: UUID(-4), name: "Gas", unit: .liter)
                    Reading(id: UUID(-12), registerID: UUID(-5), deviceID: UUID(-4), value: 100_000, readAt: .utc(2025, 3, 1), source: .manual)
                    Reading(id: UUID(-13), registerID: UUID(-5), deviceID: UUID(-4), value: 110_000, readAt: .utc(2025, 3, 11), source: .manual)
                    Tariff(id: UUID(-5), meterID: UUID(-4), baseFeePerMonth: 0)
                }
            }

            let state = StatisticsFeature.State()

            let february = DateInterval(start: .utc(2025, 2, 1), end: .utc(2025, 3, 1))
            let march = DateInterval(start: .utc(2025, 3, 1), end: .utc(2025, 4, 1))
            #expect(state.partialCostDays(in: february) == nil)
            #expect(state.partialCostDays(in: march) == Date.utc(2025, 3, 1) ..< Date.utc(2025, 3, 10))
            #expect(state.partialCostDays(in: DateInterval(start: .utc(2024, 1, 1), end: .utc(2024, 2, 1))) == nil)
        }

        @Test func theCostsOfAMonthWithAGapPriceOnlyTheCoveredDaysAndNameTheGap() async throws {
            try await database.write { db in
                try seedWaterTariff(db)
                try seedWaterSwapWithoutFinalReading(db)
            }

            let state = StatisticsFeature.State()

            let february = DateInterval(start: .utc(2025, 2, 1), end: .utc(2025, 3, 1))
            let water = try #require(state.costMeters.first { $0.id == UUID(-2) })
            // 100 l a day on 1 to 9 and 20 to 28 February at 4.00 per m³, and those 18 days' base fee.
            expectNoDifference(state.costs(water.monthlyCosts, in: february), CostValue(start: .utc(2025, 2, 1), usage: 7_200_000, baseFee: 1_928_571))
            expectNoDifference(
                state.gaps(of: state.costMeters, in: february),
                [StatisticsFeature.Gap(meterName: "Water", interval: DateInterval(start: .utc(2025, 2, 10), end: .utc(2025, 2, 20)))]
            )
        }
    }
}

/// Electricity (`UUID(-1)`) with a tariff from the beginning: HT 0.30 and NT 0.20 per kWh, and a base
/// fee of 31 a month.
private func seedElectricityTariff(_ db: Database) throws {
    try db.seed {
        Tariff(id: UUID(-1), meterID: UUID(-1), baseFeePerMonth: 31_000_000)
        TariffPrice(id: UUID(-1), tariffID: UUID(-1), registerID: UUID(-1), pricePerUnit: 300_000)
        TariffPrice(id: UUID(-2), tariffID: UUID(-1), registerID: UUID(-2), pricePerUnit: 200_000)
    }
}

/// Water (`UUID(-2)`) with a tariff from 1 February 2025: 4.00 per m³ and a base fee of 3 a month.
private func seedWaterTariff(_ db: Database) throws {
    try db.seed {
        Tariff(id: UUID(-2), meterID: UUID(-2), validFrom: .utc(2025, 2, 1), baseFeePerMonth: 3_000_000)
        TariffPrice(id: UUID(-3), tariffID: UUID(-2), registerID: UUID(-3), pricePerUnit: 4_000_000)
    }
}

/// Water (`UUID(-2)`) replaced on 20 February 2025 by device `UUID(-3)` without a final reading of
/// the old one, whose last reading is from 10 February: no device covers the days between.
private func seedWaterSwapWithoutFinalReading(_ db: Database) throws {
    try MeterDevice.find(UUID(-2)).update { $0.removedAt = #bind(.utc(2025, 2, 20)) }.execute(db)
    try db.seed {
        MeterDevice(id: UUID(-3), meterID: UUID(-2), serialNumber: "W-2", integerDigits: 5, fractionDigits: 3, installedAt: .utc(2025, 2, 20))
        Reading(id: UUID(-9), registerID: UUID(-3), deviceID: UUID(-2), value: 104_000, readAt: .utc(2025, 2, 10), source: .manual)
        Reading(id: UUID(-10), registerID: UUID(-3), deviceID: UUID(-3), value: 0, readAt: .utc(2025, 2, 20), source: .manual)
    }
    try Reading.find(UUID(-8)).update {
        $0.deviceID = UUID(-3)
        $0.value = 900
    }
    .execute(db)
}

/// A wood heating meter (`UUID(-3)`) that counts 1 kWh a day from 1 January 2025 to 1 March 2026, with
/// a tariff of 0.10 per kWh that gets 10 % dearer on 1 January 2026.
private func seedWood(_ db: Database) throws {
    try db.seed {
        Meter(id: UUID(-3), name: "Wood", kind: .heat)
        MeterDevice(id: UUID(-3), meterID: UUID(-3), integerDigits: 7, fractionDigits: 0, installedAt: .utc(2025, 1, 1))
        Register(id: UUID(-4), meterID: UUID(-3), name: "Heat", unit: .wattHour)
        Reading(id: UUID(-9), registerID: UUID(-4), deviceID: UUID(-3), value: 1_000_000, readAt: .utc(2025, 1, 1), source: .manual)
        Reading(id: UUID(-10), registerID: UUID(-4), deviceID: UUID(-3), value: 1_365_000, readAt: .utc(2026, 1, 1), source: .manual)
        Reading(id: UUID(-11), registerID: UUID(-4), deviceID: UUID(-3), value: 1_424_000, readAt: .utc(2026, 3, 1), source: .manual)
        Tariff(id: UUID(-3), meterID: UUID(-3), baseFeePerMonth: 0)
        Tariff(id: UUID(-4), meterID: UUID(-3), validFrom: .utc(2026, 1, 1), baseFeePerMonth: 0)
        TariffPrice(id: UUID(-4), tariffID: UUID(-3), registerID: UUID(-4), pricePerUnit: 100_000)
        TariffPrice(id: UUID(-5), tariffID: UUID(-4), registerID: UUID(-4), pricePerUnit: 110_000)
    }
}
