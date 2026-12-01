@testable import AppUI
import ComposableArchitecture
import DependenciesTestSupport
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// The tariff sheet, reached through the meter detail that presents it.
    @MainActor
    @Suite struct TariffFormFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func theFirstTariffAppliesFromTheBeginning() {
            let state = TariffFormFeature.State(adding: UUID(-2), kind: .coldWater, registers: [TariffFixtures.water], displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10, hour: 9))

            #expect(state.tariffID == nil)
            #expect(state.hasStart == false)
            #expect(state.start == nil)
            #expect(state.validFrom == .utc(2025, 7, 10))
            #expect(state.baseFee.isEmpty)
            #expect(state.prices.map(\.text) == [""])
            #expect(state.otherStarts.isEmpty)
            // No base fee is a base fee of 0, but a price is always asked for.
            #expect(state.parsedBaseFee == 0)
            #expect(state.parsedPrices == nil)
            #expect(!state.canSave)
        }

        @Test func aLaterTariffIsPrefilledFromTheLatestOne() {
            // Newest first, as the meter detail lists them.
            let state = TariffFormFeature.State(
                adding: UUID(-1),
                kind: .electricity,
                registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff],
                displayUnit: .kilowattHour,
                tariffs: [TariffFixtures.dearer, TariffFixtures.beginning],
                now: .utc(2025, 7, 10, hour: 9)
            )

            #expect(state.baseFee == "13.9")
            #expect(state.prices.map(\.text) == ["0.358", "0.283"])
            #expect(state.hasStart)
            #expect(state.start == .utc(2025, 7, 10))
            #expect(state.otherStarts == [.utc(2025, 1, 1), nil])
            #expect(state.parsedPrices == [UUID(-1): 358_000, UUID(-2): 283_000])
            #expect(state.canSave)
        }

        @Test func aStartOnTheDayOfAnotherTariffBlocksSaving() async {
            let store = TestStore(
                initialState: TariffFormFeature.State(
                    adding: UUID(-1),
                    kind: .electricity,
                    registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff],
                    displayUnit: .kilowattHour,
                    tariffs: [TariffFixtures.dearer, TariffFixtures.beginning],
                    now: .utc(2025, 7, 10, hour: 9)
                )
            ) {
                TariffFormFeature()
            }

            // The day counts, not the hour.
            await store.send(\.binding.validFrom, .utc(2025, 1, 1, hour: 15)) {
                $0.validFrom = .utc(2025, 1, 1, hour: 15)
            }
            #expect(store.state.start == .utc(2025, 1, 1))
            #expect(store.state.startsWithAnotherTariff)
            #expect(!store.state.canSave)
            await store.send(\.binding.validFrom, .utc(2025, 1, 2)) {
                $0.validFrom = .utc(2025, 1, 2)
            }
            #expect(store.state.canSave)
            // The first tariff already applies from the beginning.
            await store.send(\.binding.hasStart, false) {
                $0.hasStart = false
            }
            #expect(store.state.start == nil)
            #expect(store.state.startsWithAnotherTariff)
            #expect(!store.state.canSave)
        }

        @Test func aPriceOrFeeThatIsNoAmountBlocksSaving() async {
            let store = TestStore(
                initialState: TariffFormFeature.State(
                    adding: UUID(-1),
                    kind: .electricity,
                    registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff],
                    displayUnit: .kilowattHour,
                    tariffs: [TariffFixtures.beginning],
                    now: .utc(2025, 7, 10, hour: 9)
                )
            ) {
                TariffFormFeature()
            }
            #expect(store.state.canSave)

            for text in ["abc", "0,27", "-1", ""] {
                await typePrice(text, for: UUID(-2), in: store)
                #expect(store.state.parsedPrices == nil)
                #expect(!store.state.canSave)
            }
            await typePrice("0.27", for: UUID(-2), in: store)
            #expect(store.state.parsedPrices == [UUID(-1): 342_000, UUID(-2): 270_000])
            #expect(store.state.canSave)
            await store.send(\.binding.baseFee, "x") {
                $0.baseFee = "x"
            }
            #expect(store.state.parsedBaseFee == nil)
            #expect(!store.state.canSave)
            await store.send(\.binding.baseFee, "") {
                $0.baseFee = ""
            }
            #expect(store.state.parsedBaseFee == 0)
            #expect(store.state.canSave)
        }

        @Test func savingTheFirstTariffInsertsItWithAPricePerRegister() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            await store.send(.addTariffButtonTapped) {
                $0.tariffForm = TariffFormFeature.State(adding: UUID(-1), kind: .electricity, registers: registers, displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10, hour: 9))
            }
            await typePrice("0.32", for: UUID(-1), in: store)
            await typePrice("0.25", for: UUID(-2), in: store)
            await store.send(\.tariffForm.binding.baseFee, "12.5") {
                $0.tariffForm?.baseFee = "12.5"
            }

            await store.send(\.tariffForm.saveButtonTapped) {
                $0.tariffForm?.isSaving = true
            }
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let (tariffs, prices) = try await database.read { db in
                try (Tariff.all.fetchAll(db), TariffPrice.all.fetchAll(db))
            }
            expectNoDifference(tariffs, [Tariff(id: UUID(0), meterID: UUID(-1), validFrom: nil, baseFeePerMonth: 12_500_000)])
            expectNoDifference(
                Set(prices),
                [
                    TariffPrice(id: UUID(1), tariffID: UUID(0), registerID: UUID(-1), pricePerUnit: 320_000),
                    TariffPrice(id: UUID(2), tariffID: UUID(0), registerID: UUID(-2), pricePerUnit: 250_000)
                ]
            )
            try await store.state.$detail.load()
            #expect(store.state.detail.tariffs.map(\.id) == [UUID(0)])
        }

        @Test func savingATariffWithAStartStoresTheStartOfItsDay() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.addTariffButtonTapped)
            await store.send(\.tariffForm.binding.validFrom, .utc(2025, 9, 1, hour: 17))
            await store.send(\.tariffForm.saveButtonTapped)
            await store.receive(\.tariffForm.dismiss)

            let starts = try await database.read { db in try Tariff.order(by: \.id).fetchAll(db).map(\.validFrom) }
            // The new tariff's ID counts up from 0 and sorts before the seed's negative IDs.
            #expect(starts == [.utc(2025, 9, 1), nil])
        }

        @Test func editingPrefillsTheStoredTariffAndUpdatesItsPricesInPlace() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning, TariffFixtures.dearer], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            let tariffs = store.state.detail.tariffs
            let dearer = try #require(tariffs.first { $0.id == UUID(-12) })

            await store.send(.tariffTapped(UUID(-12))) {
                $0.tariffForm = TariffFormFeature.State(editing: dearer, kind: .electricity, registers: registers, displayUnit: .kilowattHour, tariffs: tariffs)
            }
            #expect(store.state.tariffForm?.tariffID == UUID(-12))
            #expect(store.state.tariffForm?.baseFee == "13.9")
            #expect(store.state.tariffForm?.prices.map(\.text) == ["0.358", "0.283"])
            #expect(store.state.tariffForm?.hasStart == true)
            #expect(store.state.tariffForm?.validFrom == .utc(2025, 1, 1))
            // Only the other tariff's start is taken.
            let otherStarts = try #require(store.state.tariffForm).otherStarts
            #expect(otherStarts == [nil])

            await typePrice("0.4", for: UUID(-1), in: store)
            await store.send(\.tariffForm.binding.baseFee, "14") {
                $0.tariffForm?.baseFee = "14"
            }
            await store.send(\.tariffForm.binding.validFrom, .utc(2025, 3, 1)) {
                $0.tariffForm?.validFrom = .utc(2025, 3, 1)
            }
            await store.send(\.tariffForm.saveButtonTapped) {
                $0.tariffForm?.isSaving = true
            }
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let (stored, prices) = try await database.read { db in
                try (Tariff.order(by: \.id).fetchAll(db), TariffPrice.all.fetchAll(db))
            }
            expectNoDifference(
                stored,
                [
                    Tariff(id: UUID(-11), meterID: UUID(-1), baseFeePerMonth: 11_900_000),
                    Tariff(id: UUID(-12), meterID: UUID(-1), validFrom: .utc(2025, 3, 1), baseFeePerMonth: 14_000_000)
                ]
            )
            // The edited tariff's prices keep their rows, so a backup merge finds them; the other
            // tariff's stay as they are.
            expectNoDifference(
                Set(prices),
                Set(TariffFixtures.beginning.prices).union([
                    TariffPrice(id: UUID(-23), tariffID: UUID(-12), registerID: UUID(-1), pricePerUnit: 400_000),
                    TariffPrice(id: UUID(-24), tariffID: UUID(-12), registerID: UUID(-2), pricePerUnit: 283_000)
                ])
            )
        }

        @Test func savingAnEditedTariffAddsAMissingPriceAndDropsASecondOne() async throws {
            // HT twice, as an older backup merge left it, and NT without a price.
            try await database.write { db in
                try TariffFixtures.seed(
                    [
                        PricedTariff(
                            tariff: TariffFixtures.beginning.tariff,
                            prices: [
                                TariffPrice(id: UUID(-21), tariffID: UUID(-11), registerID: UUID(-1), pricePerUnit: 342_000),
                                TariffPrice(id: UUID(-25), tariffID: UUID(-11), registerID: UUID(-1), pricePerUnit: 300_000)
                            ]
                        )
                    ],
                    db
                )
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.tariffTapped(UUID(-11)))
            #expect(store.state.tariffForm?.prices.map(\.priceID) == [UUID(-21), nil])

            await typePrice("0.27", for: UUID(-2), in: store)
            await store.send(\.tariffForm.saveButtonTapped)
            await store.receive(\.tariffForm.dismiss)

            let prices = try await database.read { db in try TariffPrice.all.fetchAll(db) }
            expectNoDifference(
                Set(prices),
                [
                    TariffPrice(id: UUID(-21), tariffID: UUID(-11), registerID: UUID(-1), pricePerUnit: 342_000),
                    TariffPrice(id: UUID(0), tariffID: UUID(-11), registerID: UUID(-2), pricePerUnit: 270_000)
                ]
            )
        }

        @Test func aStartOnTheSameDayInAnotherTimeZoneBlocksSavingToo() throws {
            var berlin = Calendar(identifier: .gregorian)
            berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
            let january = try #require(berlin.date(from: DateComponents(year: 2025, month: 1, day: 1, hour: 12)))

            try withDependencies {
                $0.calendar = berlin
            } operation: {
                // The other tariff starts at midnight GMT, which is 1:00 on 1 January in Berlin.
                var state = TariffFormFeature.State(
                    adding: UUID(-1),
                    kind: .electricity,
                    registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff],
                    displayUnit: .kilowattHour,
                    tariffs: [TariffFixtures.dearer, TariffFixtures.beginning],
                    now: january
                )
                #expect(state.start == .utc(2024, 12, 31, hour: 23))
                #expect(state.startsWithAnotherTariff)
                #expect(!state.canSave)
                state.validFrom = try #require(berlin.date(byAdding: .day, value: 1, to: january))
                #expect(!state.startsWithAnotherTariff)
            }
        }

        @Test func deletingATariffAsksFirstThenRemovesItWithItsPrices() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning, TariffFixtures.dearer], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.tariffTapped(UUID(-12)))

            await store.send(\.tariffForm.deleteButtonTapped) {
                $0.tariffForm?.alert = .deleteTariff
            }
            #expect(try await database.read { db in try Tariff.find(UUID(-12)).fetchCount(db) } == 1)
            await store.send(\.tariffForm.alert.deleteConfirmed) {
                $0.tariffForm?.alert = nil
            }
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let left = try await database.read { db in
                try (Tariff.select(\.id).fetchAll(db), TariffPrice.select(\.id).fetchAll(db))
            }
            #expect(left.0 == [UUID(-11)])
            #expect(Set(left.1) == [UUID(-21), UUID(-22)])
        }

        @Test func aFailedDeleteSaysDeletingFailedAndKeepsTheSheet() async throws {
            try await database.write { db in
                try TariffFixtures.seed([TariffFixtures.beginning], db)
                try #sql(#"CREATE TRIGGER "keepTariffs" BEFORE DELETE ON "tariffs" BEGIN SELECT RAISE(ABORT, 'kept'); END"#).execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.tariffTapped(UUID(-11)))
            await store.send(\.tariffForm.deleteButtonTapped)

            await store.send(\.tariffForm.alert.deleteConfirmed) {
                $0.tariffForm?.isSaving = true
            }
            await store.receive(\.tariffForm.deleteFailed)

            #expect(store.state.tariffForm?.isSaving == false)
            struct Kept: Error {}
            #expect(store.state.tariffForm?.alert?.title == AlertState<TariffFormFeature.Action.Alert>.deletingFailed(Kept()).title)
            #expect(try await database.read { db in try Tariff.find(UUID(-11)).fetchCount(db) } == 1)
        }

        @Test func cancellingTheDeleteKeepsTheTariff() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.tariffTapped(UUID(-11)))
            await store.send(\.tariffForm.deleteButtonTapped)

            await store.send(\.tariffForm.alert.dismiss) {
                $0.tariffForm?.alert = nil
            }
            await store.finish()

            #expect(store.state.tariffForm != nil)
            #expect(try await database.read { db in try Tariff.find(UUID(-11)).fetchCount(db) } == 1)
        }

        @Test func aNewTariffHasNothingToDelete() async {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.addTariffButtonTapped)

            await store.send(\.tariffForm.deleteButtonTapped)
            #expect(store.state.tariffForm?.alert == nil)
        }

        @Test func cancellingChangesNothing() async throws {
            try await database.write { try TariffFixtures.seed([TariffFixtures.beginning], $0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.tariffTapped(UUID(-11)))
            await store.send(\.tariffForm.binding.baseFee, "99")
            await store.send(\.tariffForm.cancelButtonTapped)
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let stored = try await database.read { db in try Tariff.all.fetchAll(db) }
            expectNoDifference(stored, [TariffFixtures.beginning.tariff])
        }

        @Test func aFailedSaveSaysSavingFailedAndKeepsTheSheet() async throws {
            try await database.write { db in
                try #sql(#"CREATE TRIGGER "noTariffs" BEFORE INSERT ON "tariffs" BEGIN SELECT RAISE(ABORT, 'refused'); END"#).execute(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-2))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            await store.send(.addTariffButtonTapped)
            await typePrice("4.31", for: UUID(-3), in: store)

            await store.send(\.tariffForm.saveButtonTapped)
            await store.receive(\.tariffForm.saveFailed)

            #expect(store.state.tariffForm?.isSaving == false)
            struct Refused: Error {}
            #expect(store.state.tariffForm?.alert?.title == AlertState<TariffFormFeature.Action.Alert>.savingFailed(Refused()).title)
            #expect(try await database.read { db in try Tariff.fetchCount(db) } == 0)
        }

        /// Types `text` into the price field of `registerID`, as the sheet's text field does.
        private func typePrice(_ text: String, for registerID: Register.ID, in store: TestStoreOf<TariffFormFeature>) async {
            var prices = store.state.prices
            prices[id: registerID]?.text = text
            await store.send(\.binding.prices, prices) {
                $0.prices = prices
            }
        }

        // MARK: Feed-in credit

        @Test func savingAFeedInCreditStoresANegativePrice() async throws {
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            await store.send(.addTariffButtonTapped) {
                $0.tariffForm = TariffFormFeature.State(adding: UUID(-1), kind: .electricity, registers: registers, displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10, hour: 9))
            }
            await typePrice("0.342", for: UUID(-1), in: store)
            await typePrice("0.082", for: UUID(-2), in: store)
            var prices = store.state.tariffForm?.prices ?? []
            prices[id: UUID(-2)]?.isFeedIn = true
            await store.send(\.tariffForm.binding.prices, prices) {
                $0.tariffForm?.prices = prices
            }

            await store.send(\.tariffForm.saveButtonTapped) {
                $0.tariffForm?.isSaving = true
            }
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let stored = try await database.read { db in try TariffPrice.all.fetchAll(db) }
            expectNoDifference(
                Set(stored),
                [
                    TariffPrice(id: UUID(1), tariffID: UUID(0), registerID: UUID(-1), pricePerUnit: 342_000),
                    TariffPrice(id: UUID(2), tariffID: UUID(0), registerID: UUID(-2), pricePerUnit: -82_000)
                ]
            )
        }

        @Test func theMeterDetailNamesACreditInsteadOfAPrice() {
            let locale = Locale(identifier: "en_US")
            let credit = -82_000
            let high = TariffFixtures.highTariff

            #expect(String(localized: TariffRow.priceText(credit, of: high, showsName: false, locale: locale, displayUnit: .kilowattHour)) == "$0.082 credit per kWh")
            #expect(String(localized: TariffRow.priceText(credit, of: high, showsName: true, locale: locale, displayUnit: .kilowattHour)) == "HT: $0.082 credit per kWh")
            #expect(String(localized: TariffRow.priceText(342_000, of: high, showsName: true, locale: locale, displayUnit: .kilowattHour)) == "HT: $0.342 per kWh")
        }

        @Test func aNegativeAmountStaysRefusedWithTheSwitchOn() {
            var state = TariffFormFeature.State(adding: UUID(-1), kind: .electricity, registers: [TariffFixtures.highTariff], displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10))
            state.prices[0].text = "-0.082"
            state.prices[0].isFeedIn = true

            #expect(state.parsedPrices == nil)
            #expect(!state.canSave)
        }

        @Test func editingATariffWithACreditTurnsTheSwitchOn() {
            let credit = PricedTariff(
                tariff: Tariff(id: UUID(-13), meterID: UUID(-1), baseFeePerMonth: 0),
                prices: [
                    TariffPrice(id: UUID(-25), tariffID: UUID(-13), registerID: UUID(-1), pricePerUnit: 342_000),
                    TariffPrice(id: UUID(-26), tariffID: UUID(-13), registerID: UUID(-2), pricePerUnit: -82_000)
                ]
            )
            let state = TariffFormFeature.State(editing: credit, kind: .electricity, registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff], displayUnit: .kilowattHour, tariffs: [credit])

            #expect(state.prices.map(\.isFeedIn) == [false, true])
            #expect(state.prices.map(\.text) == ["0.342", "0.082"])
            #expect(state.parsedPrices == [UUID(-1): 342_000, UUID(-2): -82_000])
        }

        @Test func addingPrefillsTheFeedInSwitchFromTheLatestTariff() {
            let credit = PricedTariff(
                tariff: Tariff(id: UUID(-13), meterID: UUID(-1), baseFeePerMonth: 0),
                prices: [TariffPrice(id: UUID(-26), tariffID: UUID(-13), registerID: UUID(-2), pricePerUnit: -82_000)]
            )
            let state = TariffFormFeature.State(
                adding: UUID(-1),
                kind: .electricity,
                registers: [TariffFixtures.highTariff, TariffFixtures.lowTariff],
                displayUnit: .kilowattHour,
                tariffs: [credit],
                now: .utc(2025, 7, 10)
            )

            #expect(state.prices.map(\.isFeedIn) == [false, true])
        }

        @Test func theSwitchIsOfferedOnlyForElectricity() {
            let gas = TariffFormFeature.State(adding: UUID(-2), kind: .gas, registers: [TariffFixtures.water], displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10))
            let electricity = TariffFormFeature.State(adding: UUID(-1), kind: .electricity, registers: [TariffFixtures.highTariff], displayUnit: .kilowattHour, tariffs: [], now: .utc(2025, 7, 10))

            #expect(!gas.showsFeedInSwitch)
            #expect(electricity.showsFeedInSwitch)
        }

        // MARK: Display unit

        @Test func onAMegawattHourDeviceAPriceIsTypedPerMegawattHourAndStoredPerKilowattHour() async throws {
            try await database.write { try TariffFixtures.showMegawattHours($0) }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            let registers = store.state.detail.registers
            await store.send(.addTariffButtonTapped) {
                $0.tariffForm = TariffFormFeature.State(
                    adding: UUID(-1),
                    kind: .electricity,
                    registers: registers,
                    displayUnit: .megawattHour,
                    tariffs: [],
                    now: .utc(2025, 7, 10, hour: 9)
                )
            }
            #expect(store.state.tariffForm?.prices.map(\.scale) == [.megawattHours, .megawattHours])
            await typePrice("98.765", for: UUID(-1), in: store)
            await typePrice("76.5", for: UUID(-2), in: store)

            await store.send(\.tariffForm.saveButtonTapped) {
                $0.tariffForm?.isSaving = true
            }
            await store.receive(\.tariffForm.dismiss) {
                $0.tariffForm = nil
            }

            let prices = try await database.read { db in try TariffPrice.all.fetchAll(db) }
            expectNoDifference(
                Set(prices),
                [
                    TariffPrice(id: UUID(1), tariffID: UUID(0), registerID: UUID(-1), pricePerUnit: 98_765),
                    TariffPrice(id: UUID(2), tariffID: UUID(0), registerID: UUID(-2), pricePerUnit: 76_500)
                ]
            )
        }

        @Test func editingATariffOnAMegawattHourDeviceShowsThePricePerMegawattHourAndKeepsItAsStored() async throws {
            try await database.write { db in
                try TariffFixtures.seed([TariffFixtures.perMegawattHour], db)
                try TariffFixtures.showMegawattHours(db)
            }
            let store = TestStore(initialState: MeterDetailFeature.State(meterID: UUID(-1))) {
                MeterDetailFeature()
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            await store.send(.tariffTapped(UUID(-13)))
            #expect(store.state.tariffForm?.prices.map(\.text) == ["98.765", "76.5"])
            await store.send(\.tariffForm.saveButtonTapped)
            await store.receive(\.tariffForm.dismiss)

            let prices = try await database.read { db in try TariffPrice.all.fetchAll(db) }
            expectNoDifference(Set(prices), Set(TariffFixtures.perMegawattHour.prices))
        }

        @Test func aFeedInCreditPerMegawattHourIsStoredAsANegativePricePerKilowattHour() {
            var state = TariffFormFeature.State(
                adding: UUID(-1),
                kind: .electricity,
                registers: [TariffFixtures.highTariff],
                displayUnit: .megawattHour,
                tariffs: [],
                now: .utc(2025, 7, 10)
            )
            state.prices[0].text = "82"
            state.prices[0].isFeedIn = true
            #expect(state.parsedPrices == [UUID(-1): -82_000])

            // As per kWh: the rate is typed without a sign.
            state.prices[0].text = "-82"
            #expect(state.parsedPrices == nil)
        }

        @Test func aPricePerMegawattHourIsCappedAtTheMaximumPerKilowattHour() {
            var state = TariffFormFeature.State(
                adding: UUID(-1),
                kind: .electricity,
                registers: [TariffFixtures.highTariff],
                displayUnit: .megawattHour,
                tariffs: [],
                now: .utc(2025, 7, 10)
            )
            // 100,000 per MWh is beyond what a kWh field takes as typed, but only 100 per kWh.
            state.prices[0].text = "100000.5"
            #expect(state.parsedPrices == [UUID(-1): 100_000_500])
            state.prices[0].text = "100000000"
            #expect(state.parsedPrices == [UUID(-1): Money.maximum])
            state.prices[0].text = "100000000.001"
            #expect(state.parsedPrices == nil)
        }

        @Test func theMeterDetailShowsPricesPerMegawattHourOnAMegawattHourDevice() {
            let locale = Locale(identifier: "en_US")
            let high = TariffFixtures.highTariff

            #expect(String(localized: TariffRow.priceText(98_765, of: high, showsName: true, locale: locale, displayUnit: .megawattHour)) == "HT: $98.765 per MWh")
            #expect(String(localized: TariffRow.priceText(-82_000, of: high, showsName: false, locale: locale, displayUnit: .megawattHour)) == "$82.00 credit per MWh")
            // A corrupt row shows the largest amount instead of trapping at × 1,000.
            #expect(String(localized: TariffRow.priceText(.min, of: high, showsName: false, locale: locale, displayUnit: .megawattHour)) == "$9,223,372,036,854.7758 credit per MWh")
            #expect(String(localized: TariffRow.priceText(98_765, of: TariffFixtures.water, showsName: false, locale: locale, displayUnit: .megawattHour)) == "$0.0988 per m³")
        }

        /// The same in the sheet the meter detail presents.
        private func typePrice(_ text: String, for registerID: Register.ID, in store: TestStoreOf<MeterDetailFeature>) async {
            var prices = store.state.tariffForm?.prices ?? []
            prices[id: registerID]?.text = text
            await store.send(\.tariffForm.binding.prices, prices) {
                $0.tariffForm?.prices = prices
            }
        }
    }
}
