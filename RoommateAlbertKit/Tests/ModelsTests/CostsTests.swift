import CustomDump
import Dependencies
import Foundation
import Models
import Testing
import TestSupport

@Suite struct CostsTests {
    // MARK: Usage

    @Test func usageIsConsumptionTimesThePricePerKilowattHour() {
        // 250 Wh at 0.3215 per kWh is exactly 0.080375.
        #expect(Costs.usage(250, pricePerUnit: 321_500) == 80_375)
        #expect(Costs.usage(1_000, pricePerUnit: 320_000) == 320_000)
        #expect(Costs.usage(0, pricePerUnit: 320_000) == 0)
    }

    @Test func usageRoundsHalfAwayFromZero() {
        #expect(Costs.usage(1, pricePerUnit: 499) == 0)
        #expect(Costs.usage(1, pricePerUnit: 500) == 1)
        #expect(Costs.usage(3, pricePerUnit: 500) == 2)
        #expect(Costs.usage(-1, pricePerUnit: 499) == 0)
        #expect(Costs.usage(-1, pricePerUnit: 500) == -1)
        #expect(Costs.usage(-3, pricePerUnit: 500) == -2)
    }

    // MARK: Base fee

    @Test(arguments: [28, 29, 30, 31])
    func theBaseFeeSharesOfAMonthAddUpToTheFee(days: Int) {
        for fee in [0, 1, 11_900_000, 12_500_000] {
            let shares = (1...days).map { Costs.baseFeeShare(fee, day: $0, of: days) }
            #expect(shares.reduce(0, +) == fee)
        }
    }

    @Test func theBaseFeeIsSpreadEvenlyOverTheDays() {
        #expect(Costs.baseFeeShare(30_000_000, day: 1, of: 30) == 1_000_000)
        #expect(Costs.baseFeeShare(30_000_000, day: 17, of: 30) == 1_000_000)
        // 10 over 3 days: 3, 3, 4.
        #expect((1...3).map { Costs.baseFeeShare(10, day: $0, of: 3) } == [3, 3, 4])
    }

    // MARK: Tariffs in order

    @Test func tariffsApplyInTheOrderOfTheirStartWithNoStartFirst() {
        let tariffs = [
            tariff(3, from: .utc(2025, 7, 1)),
            tariff(2, from: .utc(2025, 1, 1)),
            tariff(1, from: nil),
            tariff(5, from: .utc(2025, 7, 1)),
            tariff(4, from: nil)
        ]

        #expect(Costs.sorted(tariffs).map(\.id) == [UUID(1), UUID(4), UUID(2), UUID(3), UUID(5)])
    }

    @Test func theLatestTariffThatHasStartedAppliesToADay() {
        let tariffs = Costs.sorted([
            tariff(1, from: nil),
            tariff(2, from: .utc(2025, 1, 1)),
            tariff(3, from: .utc(2025, 7, 1))
        ])

        #expect(Costs.tariff(on: .utc(2024, 6, 1), in: tariffs)?.id == UUID(1))
        #expect(Costs.tariff(on: .utc(2024, 12, 31), in: tariffs)?.id == UUID(1))
        #expect(Costs.tariff(on: .utc(2025, 1, 1), in: tariffs)?.id == UUID(2))
        #expect(Costs.tariff(on: .utc(2025, 6, 30), in: tariffs)?.id == UUID(2))
        #expect(Costs.tariff(on: .utc(2025, 7, 1), in: tariffs)?.id == UUID(3))
        #expect(Costs.tariff(on: .utc(2030, 1, 1), in: tariffs)?.id == UUID(3))
    }

    @Test func noTariffAppliesBeforeTheFirstOneThatHasAStart() {
        let tariffs = Costs.sorted([tariff(1, from: .utc(2025, 1, 1))])

        #expect(Costs.tariff(on: .utc(2024, 12, 31), in: tariffs) == nil)
        #expect(Costs.tariff(on: .utc(2025, 1, 1), in: tariffs)?.id == UUID(1))
        #expect(Costs.tariff(on: .utc(2025, 1, 1), in: []) == nil)
    }

    @Test func aTariffFindsThePriceOfItsRegister() {
        let priced = tariff(1, from: nil, prices: [UUID(1): 340_000, UUID(2): 270_000])

        #expect(priced.price(of: UUID(1)) == 340_000)
        #expect(priced.price(of: UUID(2)) == 270_000)
        #expect(priced.price(of: UUID(3)) == nil)
    }

    // MARK: Daily costs

    @Test func dailyCostsPriceEveryRegisterAndSpreadTheBaseFee() {
        // June has 30 days, so the fee of 30 is 1 a day.
        let tariffs = [tariff(1, from: nil, fee: 30_000_000, prices: [UUID(1): 340_000, UUID(2): 270_000])]
        let consumption = [
            UUID(1): [day(2025, 6, 1, 2_000), day(2025, 6, 2, 1_000)],
            UUID(2): [day(2025, 6, 1, 1_000)]
        ]

        expectNoDifference(
            Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian),
            [
                CostValue(start: .utc(2025, 6, 1), usage: 950_000, baseFee: 1_000_000),
                CostValue(start: .utc(2025, 6, 2), usage: 340_000, baseFee: 1_000_000)
            ]
        )
    }

    @Test func aRegisterWithoutAPriceCostsNothing() {
        let tariffs = [tariff(1, from: nil, fee: 30_000_000, prices: [UUID(1): 340_000])]
        let consumption = [
            UUID(1): [day(2025, 6, 1, 1_000)],
            UUID(2): [day(2025, 6, 1, 5_000)]
        ]

        expectNoDifference(
            Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian),
            [CostValue(start: .utc(2025, 6, 1), usage: 340_000, baseFee: 1_000_000)]
        )
    }

    @Test func aTariffChangeInTheMiddleOfAMonthSplitsTheCostsAtItsStart() {
        let tariffs = [
            tariff(1, from: nil, fee: 30_000_000, prices: [UUID(1): 300_000]),
            tariff(2, from: .utc(2025, 6, 2), fee: 60_000_000, prices: [UUID(1): 400_000])
        ]
        let consumption = [UUID(1): [day(2025, 6, 1, 1_000), day(2025, 6, 2, 1_000)]]

        expectNoDifference(
            Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian),
            [
                CostValue(start: .utc(2025, 6, 1), usage: 300_000, baseFee: 1_000_000),
                CostValue(start: .utc(2025, 6, 2), usage: 400_000, baseFee: 2_000_000)
            ]
        )
    }

    @Test func daysBeforeTheFirstTariffHaveNoCosts() {
        let tariffs = [tariff(1, from: .utc(2025, 6, 2), fee: 30_000_000, prices: [UUID(1): 300_000])]
        let consumption = [UUID(1): [day(2025, 6, 1, 1_000), day(2025, 6, 2, 1_000)]]

        expectNoDifference(
            Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian),
            [CostValue(start: .utc(2025, 6, 2), usage: 300_000, baseFee: 1_000_000)]
        )
        #expect(Costs.daily(consumption, tariffs: [], calendar: .utcGregorian).isEmpty)
    }

    @Test func theBaseFeeCountsOnlyOnDaysWithConsumption() {
        let tariffs = [tariff(1, from: nil, fee: 28_000_000, prices: [UUID(1): 300_000])]
        let consumption = [UUID(1): [day(2025, 2, 1, 1_000), day(2025, 2, 28, 1_000)]]

        let daily = Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian)

        // February 2025 has 28 days: 1 a day.
        #expect(daily.map(\.baseFee) == [1_000_000, 1_000_000])
    }

    @Test func daysNoDeviceCoversCarryNoBaseFee() {
        // The old device's last reading is on 3 February, the new one's first on 6 February.
        let readings = [
            Reading(id: UUID(1), registerID: UUID(1), deviceID: UUID(1), value: 0, readAt: .utc(2025, 2, 1), source: .manual),
            Reading(id: UUID(2), registerID: UUID(1), deviceID: UUID(1), value: 2_000, readAt: .utc(2025, 2, 3), source: .manual),
            Reading(id: UUID(3), registerID: UUID(1), deviceID: UUID(2), value: 0, readAt: .utc(2025, 2, 6), source: .manual),
            Reading(id: UUID(4), registerID: UUID(1), deviceID: UUID(2), value: 1_000, readAt: .utc(2025, 2, 7), source: .manual)
        ]
        let tariffs = [tariff(1, from: nil, fee: 28_000_000, prices: [UUID(1): 300_000])]

        let daily = Costs.daily([UUID(1): Consumption.daily(readings, calendar: .utcGregorian)], tariffs: tariffs, calendar: .utcGregorian)

        expectNoDifference(
            daily,
            [
                CostValue(start: .utc(2025, 2, 1), usage: 300_000, baseFee: 1_000_000),
                CostValue(start: .utc(2025, 2, 2), usage: 300_000, baseFee: 1_000_000),
                CostValue(start: .utc(2025, 2, 6), usage: 300_000, baseFee: 1_000_000)
            ]
        )
    }

    // MARK: Feed-in credit

    @Test func dailyCostsPutANegativePriceIntoFeedIn() {
        let tariffs = [tariff(1, from: nil, fee: 30_000_000, prices: [UUID(1): 342_000, UUID(2): -82_000])]
        let consumption = [
            UUID(1): [day(2025, 6, 1, 1_000)],
            UUID(2): [day(2025, 6, 1, 2_000)]
        ]

        let costs = Costs.daily(consumption, tariffs: tariffs, calendar: .utcGregorian)

        expectNoDifference(
            costs,
            [CostValue(start: .utc(2025, 6, 1), usage: 342_000, baseFee: 1_000_000, feedIn: -164_000)]
        )
        #expect(costs.first?.total == 1_178_000)
    }

    @Test func aFeedInCreditCanMakeADayNegative() {
        let tariffs = [tariff(1, from: nil, prices: [UUID(1): -82_000])]
        let costs = Costs.daily([UUID(1): [day(2025, 6, 1, 10_000)]], tariffs: tariffs, calendar: .utcGregorian)

        #expect(costs.map(\.total) == [-820_000])
    }

    @Test func monthlyCostsSumTheFeedIn() {
        let daily = [
            CostValue(start: .utc(2025, 1, 1), usage: 200, baseFee: 20, feedIn: -50),
            CostValue(start: .utc(2025, 1, 2), usage: 300, baseFee: 30, feedIn: -70)
        ]

        expectNoDifference(
            Costs.monthly(daily, calendar: .utcGregorian),
            [CostValue(start: .utc(2025, 1, 1), usage: 500, baseFee: 50, feedIn: -120)]
        )
    }

    @Test func usageOfANegativePriceRoundsHalfAwayFromZero() {
        #expect(Costs.usage(1_500, pricePerUnit: -1) == -2)
        #expect(Costs.usage(1_499, pricePerUnit: -1) == -1)
    }

    // MARK: Months, years and comparisons

    @Test func monthlyAndYearlyCostsSumTheDays() {
        let daily = [
            CostValue(start: .utc(2024, 12, 31), usage: 100, baseFee: 10),
            CostValue(start: .utc(2025, 1, 1), usage: 200, baseFee: 20),
            CostValue(start: .utc(2025, 1, 2), usage: 300, baseFee: 30)
        ]

        expectNoDifference(
            Costs.monthly(daily, calendar: .utcGregorian),
            [
                CostValue(start: .utc(2024, 12, 1), usage: 100, baseFee: 10),
                CostValue(start: .utc(2025, 1, 1), usage: 500, baseFee: 50)
            ]
        )
        expectNoDifference(
            Costs.yearly(daily, calendar: .utcGregorian),
            [
                CostValue(start: .utc(2024, 1, 1), usage: 100, baseFee: 10),
                CostValue(start: .utc(2025, 1, 1), usage: 500, baseFee: 50)
            ]
        )
        #expect(Costs.monthly(daily, calendar: .utcGregorian).map(\.total) == [110, 550])
    }

    @Test func aYearIsComparedOnlyOverTheDaysBothYearsHaveCostsFor() {
        let daily = [
            CostValue(start: .utc(2024, 3, 1), usage: 100, baseFee: 0),
            CostValue(start: .utc(2024, 3, 2), usage: 60, baseFee: 40),
            CostValue(start: .utc(2024, 3, 3), usage: 100, baseFee: 0),
            CostValue(start: .utc(2024, 4, 1), usage: 1_000, baseFee: 0),
            CostValue(start: .utc(2025, 3, 2), usage: 150, baseFee: 0),
            CostValue(start: .utc(2025, 3, 3), usage: 100, baseFee: 50),
            CostValue(start: .utc(2025, 5, 1), usage: 5_000, baseFee: 0)
        ]

        let comparison = Costs.comparison(of: daily, year: 2025, calendar: .utcGregorian)

        expectNoDifference(comparison, CostComparison(current: 300, previous: 200))
        #expect(comparison?.change == 0.5)
    }

    @Test func aGapBetweenTwoDevicesLeavesItsDaysOutOfBothYearsOfTheComparison() {
        // 1 kWh a day in both years, but no device covers March 2025.
        let readings = [
            Reading(id: UUID(1), registerID: UUID(1), deviceID: UUID(1), value: 0, readAt: .utc(2024, 1, 1), source: .manual),
            Reading(id: UUID(2), registerID: UUID(1), deviceID: UUID(1), value: 425_000, readAt: .utc(2025, 3, 1), source: .manual),
            Reading(id: UUID(3), registerID: UUID(1), deviceID: UUID(2), value: 0, readAt: .utc(2025, 4, 1), source: .manual),
            Reading(id: UUID(4), registerID: UUID(1), deviceID: UUID(2), value: 275_000, readAt: .utc(2026, 1, 1), source: .manual)
        ]
        let tariffs = [tariff(1, from: nil, prices: [UUID(1): 1_000_000])]
        let daily = Costs.daily([UUID(1): Consumption.daily(readings, calendar: .utcGregorian)], tariffs: tariffs, calendar: .utcGregorian)

        let comparison = Costs.comparison(of: daily, year: 2025, calendar: .utcGregorian)

        // 2025 has costs on 334 days; 2024's 29 February and March stay out with them.
        expectNoDifference(comparison, CostComparison(current: 334_000_000, previous: 334_000_000))
    }

    @Test func noComparisonExistsWithoutASharedDay() {
        let daily = [
            CostValue(start: .utc(2024, 3, 1), usage: 100, baseFee: 0),
            CostValue(start: .utc(2025, 4, 1), usage: 100, baseFee: 0)
        ]

        #expect(Costs.comparison(of: daily, year: 2025, calendar: .utcGregorian) == nil)
        #expect(Costs.comparison(of: daily, year: 2024, calendar: .utcGregorian) == nil)
        #expect(Costs.comparison(of: [], year: 2025, calendar: .utcGregorian) == nil)
    }

    @Test func comparisonsAddUpAndHaveNoChangeWhenThePreviousYearCostNothing() {
        let sum = CostComparison(current: 300, previous: 200) + CostComparison(current: 100, previous: 400)

        expectNoDifference(sum, CostComparison(current: 400, previous: 600))
        #expect(sum.change == -200 / 600.0)
        #expect(CostComparison(current: 5, previous: 0).change == nil)
    }

    @Test func theAverageMonthIsTheAverageDayTimesADozenthOfAYear() {
        let daily = [
            CostValue(start: .utc(2025, 1, 1), usage: 80, baseFee: 20),
            CostValue(start: .utc(2025, 1, 2), usage: 150, baseFee: 50),
            CostValue(start: .utc(2025, 1, 3), usage: 250, baseFee: 50)
        ]

        // 200 a day times 30.4375 days is 6,087.5.
        #expect(Costs.averagePerMonth(of: daily) == 6_088)
        #expect(Costs.averagePerMonth(of: []) == nil)
    }

    // MARK: Local calendar

    @Test(arguments: [3, 10])
    func theBaseFeeOfAMonthWithAClockChangeAddsUpInTheLocalCalendar(month: Int) {
        // Noon on the day before the month to noon on the second day after it, in Berlin, where
        // March has a day of 23 hours and October one of 25.
        let readings = [
            Reading(id: UUID(1), registerID: UUID(1), deviceID: UUID(1), value: 0, readAt: berlinDate(2025, month, 0, hour: 12), source: .manual),
            Reading(id: UUID(2), registerID: UUID(1), deviceID: UUID(1), value: 330_000, readAt: berlinDate(2025, month + 1, 2, hour: 12), source: .manual)
        ]
        let consumption = [UUID(1): Consumption.daily(readings, calendar: berlin)]

        let daily = Costs.daily(consumption, tariffs: [tariff(1, from: nil, fee: 12_345_678, prices: [UUID(1): 300_000])], calendar: berlin)
        let monthly = Costs.monthly(daily, calendar: berlin)

        let costs = monthly.first { $0.start == berlinDate(2025, month, 1) }
        #expect(costs?.baseFee == 12_345_678)
        #expect(daily.count { berlin.component(.month, from: $0.start) == month } == 31)
    }

    @Test func aTariffStartingOnTheDayTheClocksChangeAppliesFromThatLocalDay() {
        // 30 March 2025 begins at 23:00 UTC the day before and lasts 23 hours in Berlin.
        let change = berlinDate(2025, 3, 30)
        let tariffs = [
            tariff(1, from: nil, prices: [UUID(1): 100_000]),
            tariff(2, from: change, prices: [UUID(1): 200_000])
        ]
        let consumption = [UUID(1): [29, 30, 31].map { ConsumptionValue(start: berlinDate(2025, 3, $0), value: 1_000) }]

        let daily = Costs.daily(consumption, tariffs: tariffs, calendar: berlin)

        #expect(change == .utc(2025, 3, 29, hour: 23))
        #expect(daily.map(\.usage) == [100_000, 200_000, 200_000])
    }

    // MARK: Absurd values

    @Test func aSerialNumberTypedAsAReadingCostsWhatItSaysWithoutTrapping() {
        // 1,234,567,890,123 kWh a month after 12,345 kWh, at 0.30 per kWh: a day's consumption
        // times the price is beyond `Int` before the division.
        let readings = [
            Reading(id: UUID(1), registerID: UUID(1), deviceID: UUID(1), value: 12_345_000, readAt: .utc(2025, 1, 1, hour: 12), source: .manual),
            Reading(id: UUID(2), registerID: UUID(1), deviceID: UUID(1), value: 1_234_567_890_123_000, readAt: .utc(2025, 1, 31, hour: 12), source: .manual)
        ]
        let consumption = Consumption.daily(readings, calendar: .utcGregorian)
        let tariffs = [tariff(1, from: nil, fee: 10_000_000, prices: [UUID(1): 300_000])]

        let daily = Costs.daily([UUID(1): consumption], tariffs: tariffs, calendar: .utcGregorian)

        #expect(Costs.monthly(daily, calendar: .utcGregorian).map(\.usage) == [consumption.reduce(0) { $0 + $1.value } * 300])
    }

    @Test func costsBeyondIntHoldAtItsBoundsInsteadOfTrapping() {
        #expect(Costs.usage(.max, pricePerUnit: Money.maximum) == .max)
        #expect(Costs.usage(.min, pricePerUnit: Money.maximum) == .min)
        #expect(Costs.usage(.max, pricePerUnit: 1_000) == .max)
        #expect(Money.adding(.max, 1) == .max)
        #expect(Money.adding(.min, -1) == .min)
        #expect(Money.adding(.max, .min) == -1)

        let daily = [
            CostValue(start: .utc(2024, 1, 1), usage: .max, baseFee: 0),
            CostValue(start: .utc(2025, 1, 1), usage: .max, baseFee: 1),
            CostValue(start: .utc(2025, 1, 2), usage: .max, baseFee: 1)
        ]

        #expect(daily[1].total == .max)
        expectNoDifference(
            Costs.yearly(daily, calendar: .utcGregorian),
            [
                CostValue(start: .utc(2024, 1, 1), usage: .max, baseFee: 0),
                CostValue(start: .utc(2025, 1, 1), usage: .max, baseFee: 2)
            ]
        )
        #expect(Costs.averagePerMonth(of: daily) == .max)
        #expect(Costs.averagePerMonth(of: [CostValue(start: .utc(2025, 1, 1), usage: .min, baseFee: 0)]) == .min)
        let comparison = Costs.comparison(of: daily, year: 2025, calendar: .utcGregorian)
        expectNoDifference(comparison, CostComparison(current: .max, previous: .max))
        #expect(comparison?.change == 0)
        #expect((CostComparison(current: .max, previous: 1) + CostComparison(current: 1, previous: 1)).current == .max)
    }
}

/// Europe/Berlin, whose clocks change in March and October.
private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    guard let timeZone = TimeZone(identifier: "Europe/Berlin") else { preconditionFailure("No Europe/Berlin time zone") }
    calendar.timeZone = timeZone
    return calendar
}()

/// A local time in Berlin; day 0 is the last day of the month before.
private func berlinDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
    guard let date = berlin.date(from: DateComponents(year: year, month: month, day: day, hour: hour)) else {
        preconditionFailure("No date \(year)-\(month)-\(day)")
    }
    return date
}

private func tariff(_ id: Int, from validFrom: Date?, fee: Int = 0, prices: [Register.ID: Int] = [:]) -> PricedTariff {
    PricedTariff(
        tariff: Tariff(id: UUID(id), meterID: UUID(100), validFrom: validFrom, baseFeePerMonth: fee),
        prices: prices
            .sorted { $0.key.uuidString < $1.key.uuidString }
            .enumerated()
            .map { TariffPrice(id: UUID(id * 10 + $0.offset), tariffID: UUID(id), registerID: $0.element.key, pricePerUnit: $0.element.value) }
    )
}

private func day(_ year: Int, _ month: Int, _ day: Int, _ value: Int) -> ConsumptionValue {
    ConsumptionValue(start: .utc(year, month, day), value: value)
}
