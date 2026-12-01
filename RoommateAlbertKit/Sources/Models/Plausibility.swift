import Foundation

/// Whether a new reading fits the history of its register (ADR-004).
///
/// A violation is a value, not an error: the candidate is still proposed, but it loses the
/// one-tap confirmation and shows the value for correction.
public enum Plausibility: Hashable, Sendable {
    case plausible
    /// Below an earlier reading or above a later one of the same device; a meter never runs back.
    case decreasing
    /// Consumption per day since the previous reading exceeds what the history allows.
    case unusualConsumption(perDay: Double, limit: Double)

    /// Checks `value` at `readAt` on `deviceID` against `history`, the readings of its register.
    ///
    /// Readings of other devices are ignored for the ordering and only used as rate history.
    public static func check(value: Int, readAt: Date, deviceID: MeterDevice.ID, history: [Reading]) -> Self {
        let devices = Dictionary(grouping: history, by: \.deviceID).mapValues { $0.sorted { $0.readAt < $1.readAt } }
        let device = devices[deviceID] ?? []
        let previous = device.last { $0.readAt <= readAt }
        if let previous, value < previous.value {
            return .decreasing
        }
        if let next = device.first(where: { $0.readAt > readAt }), value > next.value {
            return .decreasing
        }

        let historicRates = devices.values.flatMap { readings in
            zip(readings, readings.dropFirst()).compactMap { dailyRate(from: $0, to: $1.value, at: $1.readAt) }
        }
        guard
            let previous,
            let rate = dailyRate(from: previous, to: value, at: readAt),
            historicRates.count >= 2,
            let highest = historicRates.max()
        else { return .plausible }
        // Twice the highest rate seen so far, until the photo calibration gives a better bound.
        let limit = highest * 2
        return rate > limit ? .unusualConsumption(perDay: rate, limit: limit) : .plausible
    }

    // Spans under an hour say nothing about a daily rate; a quick second photo would read as a spike.
    private static func dailyRate(from previous: Reading, to value: Int, at readAt: Date) -> Double? {
        let interval = readAt.timeIntervalSince(previous.readAt)
        guard interval >= 3_600 else { return nil }
        return Double(value - previous.value) / (interval / 86_400)
    }
}
