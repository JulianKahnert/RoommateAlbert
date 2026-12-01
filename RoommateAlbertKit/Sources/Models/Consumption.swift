import Foundation

/// Consumption over one period, in the register's smallest unit.
public struct ConsumptionValue: Hashable, Sendable {
    /// Start of the day, month or year the value covers.
    public var start: Date
    public var value: Int

    public init(start: Date, value: Int) {
        self.start = start
        self.value = value
    }
}

/// Derives consumption from the readings of one register; it is computed, never stored (ADR-002).
///
/// Values are only ever subtracted within one device. A device swap leaves two readings at the
/// same instant, so a period spanning the swap is the sum of the old device's span and the new one's.
public enum Consumption {
    /// The linearly interpolated meter value at `date`, rounded to the smallest unit.
    ///
    /// `deviceReadings` must all belong to one device; `nil` outside their first and last reading.
    public static func interpolatedValue(at date: Date, deviceReadings: [Reading]) -> Int? {
        value(at: date, in: deviceReadings.sorted { $0.readAt < $1.readAt })
    }

    /// Consumption between two instants, over the parts of that span the readings cover.
    public static func between(_ start: Date, and end: Date, in readings: [Reading]) -> Int {
        between(start, and: end, devices: devices(readings)) ?? 0
    }

    /// One value per calendar day that lies entirely between the first and the last reading and
    /// that a device covers at least in part, with the consumption of the covered part.
    ///
    /// A day in one of the ``gaps(_:)`` is left out: nobody knows what was consumed then.
    public static func daily(_ readings: [Reading], calendar: Calendar) -> [ConsumptionValue] {
        let devices = devices(readings)
        guard let first = readings.map(\.readAt).min(), let last = readings.map(\.readAt).max() else { return [] }
        var day = calendar.startOfDay(for: first)
        if day < first, let nextDay = calendar.date(byAdding: .day, value: 1, to: day) {
            day = nextDay
        }

        var values: [ConsumptionValue] = []
        while let nextDay = calendar.date(byAdding: .day, value: 1, to: day), nextDay <= last {
            if let value = between(day, and: nextDay, devices: devices) {
                values.append(ConsumptionValue(start: day, value: value))
            }
            day = nextDay
        }
        return values
    }

    /// The spans no device covers: from one device's last reading to the next device's first.
    ///
    /// A swap recorded without the old device's final reading leaves one; its consumption is
    /// unknown, so ``daily(_:calendar:)`` leaves its days out instead of counting them as 0.
    public static func gaps(_ readings: [Reading]) -> [DateInterval] {
        let spans = devices(readings)
            .compactMap { readings in readings.first.flatMap { first in readings.last.map { (start: first.readAt, end: $0.readAt) } } }
            .sorted { $0.start < $1.start }
        var gaps: [DateInterval] = []
        var coveredUntil: Date?
        for span in spans {
            if let coveredUntil, coveredUntil < span.start {
                gaps.append(DateInterval(start: coveredUntil, end: span.start))
            }
            coveredUntil = max(coveredUntil ?? span.end, span.end)
        }
        return gaps
    }

    /// The sum of the ``daily(_:calendar:)`` values per calendar month.
    public static func monthly(_ readings: [Reading], calendar: Calendar) -> [ConsumptionValue] {
        sum(daily(readings, calendar: calendar), per: .month, calendar: calendar)
    }

    /// The sum of the ``daily(_:calendar:)`` values per calendar year.
    public static func yearly(_ readings: [Reading], calendar: Calendar) -> [ConsumptionValue] {
        sum(daily(readings, calendar: calendar), per: .year, calendar: calendar)
    }

    /// The readings grouped by device, each group sorted by time.
    private static func devices(_ readings: [Reading]) -> [[Reading]] {
        Dictionary(grouping: readings, by: \.deviceID).values.map { $0.sorted { $0.readAt < $1.readAt } }
    }

    /// Over the parts of the span the devices cover; `nil` when none covers any of it.
    private static func between(_ start: Date, and end: Date, devices: [[Reading]]) -> Int? {
        devices.reduce(nil) { total, readings in
            guard let first = readings.first?.readAt, let last = readings.last?.readAt else { return total }
            let lower = max(start, first)
            let upper = min(end, last)
            guard
                lower < upper,
                let lowerValue = value(at: lower, in: readings),
                let upperValue = value(at: upper, in: readings)
            else { return total }
            return (total ?? 0) + upperValue - lowerValue
        }
    }

    // Rounding the meter value rather than each difference makes consecutive periods telescope:
    // daily values always add up to the measured difference.
    private static func value(at date: Date, in sorted: [Reading]) -> Int? {
        guard
            let first = sorted.first, let last = sorted.last,
            first.readAt <= date, date <= last.readAt,
            let upperIndex = sorted.firstIndex(where: { $0.readAt >= date })
        else { return nil }
        let upper = sorted[upperIndex]
        guard upper.readAt > date, upperIndex > 0 else { return upper.value }
        let lower = sorted[upperIndex - 1]
        let fraction = date.timeIntervalSince(lower.readAt) / upper.readAt.timeIntervalSince(lower.readAt)
        return lower.value + Int((Double(upper.value - lower.value) * fraction).rounded())
    }

    private static func sum(
        _ daily: [ConsumptionValue],
        per component: Calendar.Component,
        calendar: Calendar
    ) -> [ConsumptionValue] {
        let grouped = Dictionary(grouping: daily) { calendar.dateInterval(of: component, for: $0.start)?.start ?? $0.start }
        return grouped
            .map { ConsumptionValue(start: $0.key, value: $0.value.reduce(0) { $0 + $1.value }) }
            .sorted { $0.start < $1.start }
    }
}
