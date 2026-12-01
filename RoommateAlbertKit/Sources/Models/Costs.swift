import Foundation

/// Costs over one period, in millionths of the currency unit (``Money/scale``).
public struct CostValue: Hashable, Sendable {
    /// Start of the day, month or year the value covers.
    public var start: Date
    /// What the consumption costs at the tariff's prices.
    public var usage: Int
    /// The share of the tariff's base fee.
    public var baseFee: Int
    /// What the registers with a negative price earn, ≤ 0.
    public var feedIn: Int
    public var total: Int { Money.adding(Money.adding(usage, feedIn), baseFee) }

    public init(start: Date, usage: Int, baseFee: Int, feedIn: Int = 0) {
        self.start = start
        self.usage = usage
        self.baseFee = baseFee
        self.feedIn = feedIn
    }
}

/// A ``Tariff`` with its ``TariffPrice`` rows.
public struct PricedTariff: Hashable, Identifiable, Sendable {
    public var tariff: Tariff
    public var prices: [TariffPrice]
    public var id: Tariff.ID { tariff.id }

    public init(tariff: Tariff, prices: [TariffPrice]) {
        self.tariff = tariff
        self.prices = prices
    }

    /// The price per kWh or m³ of a register, `nil` when the tariff has none for it.
    public func price(of registerID: Register.ID) -> Int? {
        prices.first { $0.registerID == registerID }?.pricePerUnit
    }
}

/// What a year cost against the year before, over the days both have costs for.
///
/// Adds up across meters, so a total over several meters compares the sums.
public struct CostComparison: Hashable, Sendable {
    public var current: Int
    public var previous: Int

    /// The change relative to the previous year; `nil` when the previous year cost nothing.
    public var change: Double? {
        previous > 0 ? (Double(current) - Double(previous)) / Double(previous) : nil
    }

    public init(current: Int, previous: Int) {
        self.current = current
        self.previous = previous
    }

    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(current: Money.adding(lhs.current, rhs.current), previous: Money.adding(lhs.previous, rhs.previous))
    }
}

/// Derives costs from consumption and the tariffs of one meter; they are computed, never stored,
/// like ``Consumption``.
///
/// All amounts are integers in millionths of the currency unit, so sums never drift. A value beyond
/// `Int` holds at its bounds instead of trapping (``Money/adding(_:_:)``).
public enum Costs {
    /// The tariffs in the order they apply: `validFrom` ascending with `nil` first, ties by ID.
    public static func sorted(_ tariffs: [PricedTariff]) -> [PricedTariff] {
        tariffs.sorted { lhs, rhs in
            guard lhs.tariff.validFrom != rhs.tariff.validFrom else { return lhs.id.uuidString < rhs.id.uuidString }
            guard let left = lhs.tariff.validFrom else { return true }
            guard let right = rhs.tariff.validFrom else { return false }
            return left < right
        }
    }

    /// The tariff for the day starting at `day`: the last of `sorted` that starts then or earlier, or
    /// has no start. `nil` before the first tariff when none applies from the beginning.
    ///
    /// Compares instants, as 1.4.4 did: after the device changes time zone, a start stored as
    /// midnight of the old zone can take effect a day early or late.
    public static func tariff(on day: Date, in sorted: [PricedTariff]) -> PricedTariff? {
        sorted.last { $0.tariff.validFrom.map { $0 <= day } ?? true }
    }

    /// What `consumption` (Wh or liters) costs at `pricePerUnit` per kWh or m³, rounded half away
    /// from zero, and held at the bounds of `Int`.
    public static func usage(_ consumption: Int, pricePerUnit: Int) -> Int {
        // `Int128`: a mistyped reading, such as a serial number in the value field, times a price
        // exceeds `Int`, and the statistics compute this on every fetch.
        let product = Int128(consumption) * Int128(pricePerUnit)
        let (quotient, remainder) = product.quotientAndRemainder(dividingBy: 1_000)
        guard abs(remainder) * 2 >= 1_000 else { return Int(clamping: quotient) }
        return Int(clamping: product < 0 ? quotient - 1 : quotient + 1)
    }

    /// The share of a monthly `fee` that falls on day `day` (1-based) of a month with `days` days.
    ///
    /// The difference of two cumulative shares, so the days of a whole month add up to `fee` exactly.
    public static func baseFeeShare(_ fee: Int, day: Int, of days: Int) -> Int {
        let fee = Int128(fee)
        return Int(clamping: fee * Int128(day) / Int128(days) - fee * Int128(day - 1) / Int128(days))
    }

    /// One value per day that has consumption in at least one register and a tariff; days before
    /// the first tariff have none. A register the tariff has no price for costs nothing.
    ///
    /// A register with a negative price is a feed-in credit and lands in ``CostValue/feedIn``.
    /// The base fee counts only on days that have a value.
    public static func daily(
        _ consumption: [Register.ID: [ConsumptionValue]],
        tariffs: [PricedTariff],
        calendar: Calendar
    ) -> [CostValue] {
        let ordered = sorted(tariffs)
        let valuesByRegister = consumption.mapValues { values in
            Dictionary(values.map { ($0.start, $0.value) }, uniquingKeysWith: +)
        }
        let consumptionDays = Set(consumption.values.flatMap { $0.map(\.start) })
        return consumptionDays.sorted().compactMap { day in
            guard let priced = tariff(on: day, in: ordered) else { return nil }
            var usage = 0
            var feedIn = 0
            for (registerID, values) in valuesByRegister {
                guard let value = values[day] else { continue }
                let price = priced.price(of: registerID) ?? 0
                let cost = Self.usage(value, pricePerUnit: price)
                if price < 0 {
                    feedIn = Money.adding(feedIn, cost)
                } else {
                    usage = Money.adding(usage, cost)
                }
            }
            let daysInMonth = calendar.range(of: .day, in: .month, for: day)?.count ?? 30
            let dayOfMonth = calendar.component(.day, from: day)
            let fee = baseFeeShare(priced.tariff.baseFeePerMonth, day: dayOfMonth, of: daysInMonth)
            return CostValue(start: day, usage: usage, baseFee: fee, feedIn: feedIn)
        }
    }

    /// The sums of the ``daily(_:tariffs:calendar:)`` values per calendar month.
    public static func monthly(_ daily: [CostValue], calendar: Calendar) -> [CostValue] {
        sum(daily, per: .month, calendar: calendar)
    }

    /// The sums of the ``daily(_:tariffs:calendar:)`` values per calendar year.
    public static func yearly(_ daily: [CostValue], calendar: Calendar) -> [CostValue] {
        sum(daily, per: .year, calendar: calendar)
    }

    /// Year `year` against the year before, over the calendar days (month and day) both have a
    /// cost for, so a half-read month or a meter added later does not skew the change.
    ///
    /// `nil` when the two years share no day.
    public static func comparison(of daily: [CostValue], year: Int, calendar: Calendar) -> CostComparison? {
        var current: [Int: Int] = [:]
        var previous: [Int: Int] = [:]
        for value in daily {
            let components = calendar.dateComponents([.year, .month, .day], from: value.start)
            guard let valueYear = components.year, let month = components.month, let day = components.day else { continue }
            if valueYear == year {
                current[month * 100 + day] = Money.adding(current[month * 100 + day] ?? 0, value.total)
            } else if valueYear == year - 1 {
                previous[month * 100 + day] = Money.adding(previous[month * 100 + day] ?? 0, value.total)
            }
        }
        let shared = Set(current.keys).intersection(previous.keys)
        guard !shared.isEmpty else { return nil }
        return CostComparison(
            current: shared.reduce(0) { Money.adding($0, current[$1] ?? 0) },
            previous: shared.reduce(0) { Money.adding($0, previous[$1] ?? 0) }
        )
    }

    /// The average cost of a day in `daily` times 365.25 / 12, rounded; `nil` for no values.
    public static func averagePerMonth(of daily: [CostValue]) -> Int? {
        guard !daily.isEmpty else { return nil }
        let total = daily.reduce(0) { Money.adding($0, $1.total) }
        let average = (Double(total) / Double(daily.count) * 365.25 / 12).rounded()
        // `Int(_:)` traps beyond `Int`, where a day near its bounds times 30 lands.
        guard average < Double(Int.max) else { return .max }
        guard average > Double(Int.min) else { return .min }
        return Int(average)
    }

    private static func sum(
        _ daily: [CostValue],
        per component: Calendar.Component,
        calendar: Calendar
    ) -> [CostValue] {
        let grouped = Dictionary(grouping: daily) { calendar.dateInterval(of: component, for: $0.start)?.start ?? $0.start }
        return grouped
            .map { period, values in
                CostValue(
                    start: period,
                    usage: values.reduce(0) { Money.adding($0, $1.usage) },
                    baseFee: values.reduce(0) { Money.adding($0, $1.baseFee) },
                    feedIn: values.reduce(0) { Money.adding($0, $1.feedIn) }
                )
            }
            .sorted { $0.start < $1.start }
    }
}
