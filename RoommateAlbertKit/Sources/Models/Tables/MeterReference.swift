import Foundation
import SQLiteData

/// A reference image of a device that photo matching compares against.
///
/// Grows with every confirmed photo. Feature prints are only comparable within one Vision
/// revision, so the revision is stored next to the print (ADR-004).
@Table
public struct MeterReference: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var deviceID: MeterDevice.ID
    /// A downscaled crop, small enough to become a CloudKit asset later; the original stays in
    /// the photo library.
    public var image: Data
    public var featurePrint: Data
    public var visionRevision: Int
    /// When the photo the image comes from was taken; a swap moves the references from its date on
    /// to the new device. `nil` for references stored before it was recorded.
    public var capturedAt: Date?

    /// The revision of a print waiting to be recomputed from ``image``; Vision never reports it.
    public static let staleRevision = 0

    public init(id: UUID, deviceID: MeterDevice.ID, image: Data, featurePrint: Data, visionRevision: Int, capturedAt: Date? = nil) {
        self.id = id
        self.deviceID = deviceID
        self.image = image
        self.featurePrint = featurePrint
        self.visionRevision = visionRevision
        self.capturedAt = capturedAt
    }
}
