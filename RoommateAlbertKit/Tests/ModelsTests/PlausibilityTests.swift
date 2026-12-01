import Dependencies
import Foundation
import Models
import Testing
import TestSupport

@Suite struct PlausibilityTests {
    // 100 units per day on device -1, three intervals of history.
    let history = [
        reading(device: -1, value: 1_000, at: .utc(2025, 1, 1)),
        reading(device: -1, value: 1_100, at: .utc(2025, 1, 2)),
        reading(device: -1, value: 1_300, at: .utc(2025, 1, 4)),
        reading(device: -1, value: 1_400, at: .utc(2025, 1, 5))
    ]

    @Test func aReadingInLineWithTheHistoryIsPlausible() {
        #expect(Plausibility.check(value: 1_550, readAt: .utc(2025, 1, 6), deviceID: UUID(-1), history: history) == .plausible)
    }

    @Test func aReadingBelowThePreviousOneIsDecreasing() {
        #expect(Plausibility.check(value: 1_399, readAt: .utc(2025, 1, 6), deviceID: UUID(-1), history: history) == .decreasing)
    }

    @Test func aBackdatedReadingAboveTheNextOneIsDecreasing() {
        #expect(Plausibility.check(value: 1_350, readAt: .utc(2025, 1, 3), deviceID: UUID(-1), history: history) == .decreasing)
    }

    @Test func readingsOfAnotherDeviceAreNotCompared() {
        #expect(Plausibility.check(value: 5, readAt: .utc(2025, 1, 6), deviceID: UUID(-2), history: history) == .plausible)
    }

    @Test func consumptionFarAboveTheHistoryIsUnusual() {
        // A swapped digit: 2 400 units in one day against at most 100 so far.
        let result = Plausibility.check(value: 3_800, readAt: .utc(2025, 1, 6), deviceID: UUID(-1), history: history)

        #expect(result == .unusualConsumption(perDay: 2_400, limit: 200))
    }

    @Test func anMWhDevicesReadingIsJudgedInWattHoursAfterAKWhDevice() {
        // 30 kWh a day on the replaced kWh device -2; the MWh device -1 went in at 0.500 MWh.
        let swap = [
            reading(device: -2, value: 40_000_000, at: .utc(2025, 1, 1)),
            reading(device: -2, value: 40_150_000, at: .utc(2025, 1, 6)),
            reading(device: -2, value: 40_300_000, at: .utc(2025, 1, 11)),
            reading(device: -1, value: 500_000, at: .utc(2025, 2, 1))
        ]

        #expect(Plausibility.check(value: 800_000, readAt: .utc(2025, 2, 11), deviceID: UUID(-1), history: swap) == .plausible)
        #expect(Plausibility.check(value: 2_900_000, readAt: .utc(2025, 2, 11), deviceID: UUID(-1), history: swap) == .unusualConsumption(perDay: 240_000, limit: 60_000))
    }

    @Test func tooLittleHistoryToJudgeTheRateIsPlausible() {
        let short = Array(history.prefix(2))

        #expect(Plausibility.check(value: 9_000, readAt: .utc(2025, 1, 3), deviceID: UUID(-1), history: short) == .plausible)
    }
}

private func reading(device: Int, value: Int, at readAt: Date) -> Reading {
    Reading(id: UUID(), registerID: UUID(-1), deviceID: UUID(device), value: value, readAt: readAt, source: .manual)
}
