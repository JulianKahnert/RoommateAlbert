/// How the app counts money: integers in millionths of the currency unit, so sums never drift and
/// old prices like 0.3215 per kWh stay exact.
///
/// The currency itself is not stored. The app shows amounts in the currency of the device's region,
/// as the previous version did.
public enum Money {
    /// The number of money units in one currency unit.
    public static let scale = 1_000_000

    /// The largest price or fee the app takes, in money units: far beyond any household's.
    ///
    /// It bounds what is typed or imported, not the costs: a mistyped reading can make a day's
    /// consumption, and so its costs, as large as `Int` holds (``adding(_:_:)``).
    public static let maximum = 100_000 * scale

    /// `lhs + rhs`, held at `Int.min` or `Int.max` instead of trapping, so a sum of absurd costs
    /// cannot crash the statistics.
    public static func adding(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        guard overflow else { return sum }
        return rhs > 0 ? .max : .min
    }
}
