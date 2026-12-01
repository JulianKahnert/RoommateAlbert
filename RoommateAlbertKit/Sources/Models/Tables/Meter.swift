import Foundation
import SQLiteData

/// A metering point: the permanent identity that survives every device swap.
///
/// History and charts hang off the meter, never off a ``MeterDevice``, so replacing the hardware
/// does not break a series (ADR-002).
@Table
public struct Meter: Identifiable, Hashable, Sendable {
    /// What a meter measures. Stored as its raw text.
    public enum Kind: String, CaseIterable, QueryBindable, Sendable {
        case electricity
        case gas
        case coldWater
        case hotWater
        case heat
    }

    public let id: UUID
    public var name: String
    public var kind: Kind
    /// Where the meter hangs; the scan's prefilter compares photo locations against it.
    public var latitude: Double?
    public var longitude: Double?
    /// The old app's meter UUID, or one derived from its `consumptionType` where an export names
    /// no meter, so a second import skips it (ADR-006).
    public var legacyID: UUID?
    /// A meter no longer read: the list shows it apart, everything else treats it as any other.
    public var isArchived = false

    public init(
        id: UUID,
        name: String,
        kind: Kind,
        latitude: Double? = nil,
        longitude: Double? = nil,
        legacyID: UUID? = nil,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.latitude = latitude
        self.longitude = longitude
        self.legacyID = legacyID
        self.isArchived = isArchived
    }
}
