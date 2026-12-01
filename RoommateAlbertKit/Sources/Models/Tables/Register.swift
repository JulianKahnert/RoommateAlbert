import Foundation
import SQLiteData

/// One series of a meter, such as HT, NT, consumption or feed-in.
///
/// Attached to the ``Meter`` rather than the device, so "HT" stays the same series across a
/// device swap (ADR-002).
@Table
public struct Register: Identifiable, Hashable, Sendable {
    /// The smallest unit a ``Reading/value`` of this register counts in.
    public enum Unit: String, CaseIterable, QueryBindable, Sendable {
        case wattHour
        case liter
    }

    public let id: UUID
    public var meterID: Meter.ID
    public var name: String
    public var unit: Unit

    public init(
        id: UUID,
        meterID: Meter.ID,
        name: String,
        unit: Unit
    ) {
        self.id = id
        self.meterID = meterID
        self.name = name
        self.unit = unit
    }
}
