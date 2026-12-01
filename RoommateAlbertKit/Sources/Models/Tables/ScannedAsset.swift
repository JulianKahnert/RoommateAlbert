import Foundation
import SQLiteData

/// The scan's per-device cache of photos it has already looked at.
///
/// Stores the device-local `localIdentifier` on purpose and stays on this device. What it shares
/// with other devices is the ``SearchedPhoto`` marker it links to: one this device wrote, or one
/// another device wrote, which makes a row without print that only skips the photo.
@Table
public struct ScannedAsset: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var localIdentifier: String
    /// The photo's modification date when it was scanned; a newer one means scan it again.
    public var assetModifiedAt: Date?
    public var featurePrint: Data?
    public var visionRevision: Int?
    /// The marker of this photo, written here or taken over from another device.
    public var searchedPhotoID: SearchedPhoto.ID?
    /// Whether the scan has offered this row a marker, with or without one coming of it.
    public var markerChecked = false

    public init(
        id: UUID,
        localIdentifier: String,
        assetModifiedAt: Date? = nil,
        featurePrint: Data? = nil,
        visionRevision: Int? = nil,
        searchedPhotoID: SearchedPhoto.ID? = nil,
        markerChecked: Bool = false
    ) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.assetModifiedAt = assetModifiedAt
        self.featurePrint = featurePrint
        self.visionRevision = visionRevision
        self.searchedPhotoID = searchedPhotoID
        self.markerChecked = markerChecked
    }
}
