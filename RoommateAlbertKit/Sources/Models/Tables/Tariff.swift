import Foundation
import SQLiteData

/// What a meter's consumption costs from ``validFrom`` on: a base fee and, per register, a price
/// for each unit (see ``TariffPrice``).
///
/// A tariff applies until the next tariff of the same meter starts; it has no end date. Amounts are
/// integers in millionths of the currency unit (``Money/scale``).
@Table
public struct Tariff: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var meterID: Meter.ID
    /// The start of the first day the tariff applies, in the user's calendar. `nil`: it applies to
    /// every day before the next tariff starts, "from the beginning".
    public var validFrom: Date?
    /// Per calendar month, in millionths of the currency unit.
    public var baseFeePerMonth: Int

    public init(id: UUID, meterID: Meter.ID, validFrom: Date? = nil, baseFeePerMonth: Int) {
        self.id = id
        self.meterID = meterID
        self.validFrom = validFrom
        self.baseFeePerMonth = baseFeePerMonth
    }
}
