import Foundation
import SQLiteData

/// The physical meter installed at a ``Meter`` for a span of time.
///
/// The serial number is the identity key for photos: a matching number makes a candidate certain
/// (ADR-004). At most one device per meter lacks `removedAt`; code checks that before inserting,
/// because a unique index would block the later iCloud sync.
@Table
public struct MeterDevice: Identifiable, Hashable, Sendable {
    /// The unit the display shows energy in; a display showing m³ ignores it. Stored as its raw text.
    public enum DisplayUnit: String, CaseIterable, QueryBindable, Sendable {
        case kilowattHour
        case megawattHour
    }

    public let id: UUID
    public var meterID: Meter.ID
    /// Confirmed by the user, never raw OCR. `nil` for imported devices until it is entered.
    public var serialNumber: String?
    public var barcode: String?
    /// Digits before and after the decimal mark on the device's display; a swap can bring another one.
    public var integerDigits: Int
    public var fractionDigits: Int
    public var installedAt: Date
    public var removedAt: Date?
    /// The digits of `fractionDigits` count in this unit; readings stay stored in Wh (ADR-002).
    public var displayUnit: DisplayUnit = .kilowattHour

    public init(
        id: UUID,
        meterID: Meter.ID,
        serialNumber: String? = nil,
        barcode: String? = nil,
        integerDigits: Int,
        fractionDigits: Int,
        installedAt: Date,
        removedAt: Date? = nil,
        displayUnit: DisplayUnit = .kilowattHour
    ) {
        self.id = id
        self.meterID = meterID
        self.serialNumber = serialNumber
        self.barcode = barcode
        self.integerDigits = integerDigits
        self.fractionDigits = fractionDigits
        self.installedAt = installedAt
        self.removedAt = removedAt
        self.displayUnit = displayUnit
    }

    /// The numbers a photo can show of this device: its serial number and its barcode.
    public var numbers: [String] {
        [serialNumber, barcode].compactMap(\.self)
    }
}
