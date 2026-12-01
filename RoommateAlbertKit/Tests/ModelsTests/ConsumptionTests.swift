import CustomDump
import Dependencies
import Foundation
import Models
import Testing
import TestSupport

@Suite struct ConsumptionTests {
    @Test func interpolatesTheValueAtMidnightBetweenTwoReadings() {
        let readings = [
            reading(device: -1, value: 1000, at: .utc(2025, 1, 1, hour: 12)),
            reading(device: -1, value: 1480, at: .utc(2025, 1, 3, hour: 12))
        ]

        #expect(Consumption.interpolatedValue(at: .utc(2025, 1, 2), deviceReadings: readings) == 1120)
        #expect(Consumption.interpolatedValue(at: .utc(2025, 1, 3), deviceReadings: readings) == 1360)
        #expect(Consumption.interpolatedValue(at: .utc(2025, 1, 1), deviceReadings: readings) == nil)
    }

    @Test func dailyValuesCoverOnlyDaysInsideTheReadings() {
        let readings = [
            reading(device: -1, value: 0, at: .utc(2025, 1, 1, hour: 12)),
            reading(device: -1, value: 480, at: .utc(2025, 1, 3, hour: 12))
        ]

        expectNoDifference(
            Consumption.daily(readings, calendar: .utcGregorian),
            [ConsumptionValue(start: .utc(2025, 1, 2), value: 240)]
        )
    }

    @Test func aDeviceSwapAddsBothPartialSpans() {
        // The old device leaves at 1150, the new one starts at 0 at the same instant.
        let readings = [
            reading(device: -1, value: 1000, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 1150, at: .utc(2025, 1, 2, hour: 12)),
            reading(device: -2, value: 0, at: .utc(2025, 1, 2, hour: 12)),
            reading(device: -2, value: 150, at: .utc(2025, 1, 4))
        ]

        expectNoDifference(
            Consumption.daily(readings, calendar: .utcGregorian),
            [
                ConsumptionValue(start: .utc(2025, 1, 1), value: 100),
                ConsumptionValue(start: .utc(2025, 1, 2), value: 100),
                ConsumptionValue(start: .utc(2025, 1, 3), value: 100)
            ]
        )
        #expect(Consumption.between(.utc(2025, 1, 1), and: .utc(2025, 1, 4), in: readings) == 300)
    }

    @Test func daysNoDeviceCoversAreLeftOutAndAPartlyCoveredDayKeepsItsPart() {
        // The old device's last reading is on 3 January, the new one's first at noon on 6 January.
        let readings = [
            reading(device: -1, value: 0, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 200, at: .utc(2025, 1, 3)),
            reading(device: -2, value: 0, at: .utc(2025, 1, 6, hour: 12)),
            reading(device: -2, value: 150, at: .utc(2025, 1, 8))
        ]

        expectNoDifference(
            Consumption.daily(readings, calendar: .utcGregorian),
            [
                ConsumptionValue(start: .utc(2025, 1, 1), value: 100),
                ConsumptionValue(start: .utc(2025, 1, 2), value: 100),
                ConsumptionValue(start: .utc(2025, 1, 6), value: 50),
                ConsumptionValue(start: .utc(2025, 1, 7), value: 100)
            ]
        )
        expectNoDifference(Consumption.gaps(readings), [DateInterval(start: .utc(2025, 1, 3), end: .utc(2025, 1, 6, hour: 12))])
    }

    @Test func aSwapWithBothReadingsAtOneInstantOrOverlappingDevicesLeaveNoGap() {
        let swap = [
            reading(device: -1, value: 1000, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 1150, at: .utc(2025, 1, 2, hour: 12)),
            reading(device: -2, value: 0, at: .utc(2025, 1, 2, hour: 12)),
            reading(device: -2, value: 150, at: .utc(2025, 1, 4))
        ]
        let overlapping = [
            reading(device: -1, value: 0, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 500, at: .utc(2025, 1, 10)),
            reading(device: -2, value: 0, at: .utc(2025, 1, 5)),
            reading(device: -2, value: 100, at: .utc(2025, 1, 8)),
            reading(device: -3, value: 0, at: .utc(2025, 1, 10)),
            reading(device: -3, value: 100, at: .utc(2025, 1, 12))
        ]

        #expect(Consumption.gaps(swap).isEmpty)
        #expect(Consumption.gaps(overlapping).isEmpty)
        #expect(Consumption.gaps([]).isEmpty)
    }

    @Test func aGapEndsAtTheOnlyReadingOfANewDevice() {
        // A swap recorded without the old device's final reading: the new one has only its first.
        let readings = [
            reading(device: -1, value: 0, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 300, at: .utc(2025, 1, 4)),
            reading(device: -2, value: 0, at: .utc(2025, 1, 10))
        ]

        expectNoDifference(Consumption.gaps(readings), [DateInterval(start: .utc(2025, 1, 4), end: .utc(2025, 1, 10))])
        #expect(Consumption.daily(readings, calendar: .utcGregorian).map(\.start) == [.utc(2025, 1, 1), .utc(2025, 1, 2), .utc(2025, 1, 3)])
    }

    @Test func monthlyAndYearlyValuesSumTheDays() {
        let readings = [
            reading(device: -1, value: 0, at: .utc(2024, 12, 1)),
            reading(device: -1, value: 9_200, at: .utc(2025, 3, 3))
        ]

        expectNoDifference(
            Consumption.monthly(readings, calendar: .utcGregorian),
            [
                ConsumptionValue(start: .utc(2024, 12, 1), value: 3_100),
                ConsumptionValue(start: .utc(2025, 1, 1), value: 3_100),
                ConsumptionValue(start: .utc(2025, 2, 1), value: 2_800),
                ConsumptionValue(start: .utc(2025, 3, 1), value: 200)
            ]
        )
        expectNoDifference(
            Consumption.yearly(readings, calendar: .utcGregorian),
            [
                ConsumptionValue(start: .utc(2024, 1, 1), value: 3_100),
                ConsumptionValue(start: .utc(2025, 1, 1), value: 6_100)
            ]
        )
    }

    @Test func roundedDailyValuesAddUpToTheMeasuredDifference() {
        let readings = [
            reading(device: -1, value: 0, at: .utc(2025, 1, 1)),
            reading(device: -1, value: 1_000, at: .utc(2025, 1, 4))
        ]

        let daily = Consumption.daily(readings, calendar: .utcGregorian)

        expectNoDifference(daily.map(\.value), [333, 334, 333])
        #expect(daily.map(\.value).reduce(0, +) == 1_000)
    }
}

private func reading(device: Int, value: Int, at readAt: Date) -> Reading {
    Reading(id: UUID(), registerID: UUID(-1), deviceID: UUID(device), value: value, readAt: readAt, source: .manual)
}
