import Foundation
import SQLiteData

/// One confirmed meter reading: a data point in a register's history.
///
/// It belongs to a register **and** a device, because a device swap produces two readings at the
/// same instant, the removal reading of the old device and the installation reading of the new one.
@Table
public struct Reading: Identifiable, Hashable, Sendable {
    /// How a reading entered the history.
    public enum Source: String, CaseIterable, QueryBindable, Sendable {
        case manual
        case photo
        case `import`
    }

    public let id: UUID
    public var registerID: Register.ID
    public var deviceID: MeterDevice.ID
    /// In the register's smallest unit (Wh or liters): an integer, so sums never drift.
    public var value: Int
    public var readAt: Date
    public var source: Source
    /// `PHCloudIdentifier` of the photo, the only photo ID another device can resolve.
    public var photoCloudIdentifier: String?
    /// The old app's data point UUID, so a second import skips it (ADR-006).
    public var legacyID: UUID?

    public init(
        id: UUID,
        registerID: Register.ID,
        deviceID: MeterDevice.ID,
        value: Int,
        readAt: Date,
        source: Source,
        photoCloudIdentifier: String? = nil,
        legacyID: UUID? = nil
    ) {
        self.id = id
        self.registerID = registerID
        self.deviceID = deviceID
        self.value = value
        self.readAt = readAt
        self.source = source
        self.photoCloudIdentifier = photoCloudIdentifier
        self.legacyID = legacyID
    }
}
