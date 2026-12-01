import CoreGraphics
import Foundation
import SQLiteData

/// The photo a reading was taken from, kept so the reading can be checked and corrected later,
/// even when the library photo is gone or offline.
///
/// A table of its own, so queries over readings never load images. A photo showing two registers
/// is stored once per reading, and goes with its reading (`ON DELETE CASCADE`).
@Table
public struct ReadingPhoto: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var readingID: Reading.ID
    /// A JPEG whose longer side is at most ``maxPixelSize``.
    public var image: Data
    /// Where the value stands in the photo, normalized with the origin bottom left, like
    /// ``PhotoCandidate/ReadValue/boundingBox``. `nil` when the scan did not locate it.
    @Column(as: CGRect.JSONRepresentation?.self)
    public var boundingBox: CGRect?
    /// Where the serial number and the value stand, as ``PhotoCandidate/ReadValue/geometry`` measured
    /// them for this reading's device; syncs with the photo, so every device learns the display's spot.
    /// `nil` when the scan located neither, or once the reading was edited to another value.
    @Column(as: PhotoCandidate.ReadingGeometry.JSONRepresentation?.self)
    public var geometry: PhotoCandidate.ReadingGeometry?

    /// The longer side of a stored image, large enough to read the digits when zoomed in.
    public static let maxPixelSize = 2_048

    public init(id: UUID, readingID: Reading.ID, image: Data, boundingBox: CGRect? = nil, geometry: PhotoCandidate.ReadingGeometry? = nil) {
        self.id = id
        self.readingID = readingID
        self.image = image
        self.boundingBox = boundingBox
        self.geometry = geometry
    }
}

extension ReadingPhoto {
    /// Each reading's display geometry, for ``DisplayLocation/learned(from:readings:photoGeometries:scales:)``,
    /// read from the covering index `index_readingPhotos_on_geometry`, so no image page is touched.
    public static func learnedGeometries(_ db: Database) throws -> [Reading.ID: PhotoCandidate.ReadingGeometry] {
        let rows = try ReadingPhoto
            .where { $0.geometry.isNot(nil) }
            .select { ($0.readingID, $0.geometry) }
            .fetchAll(db)
        // A reading can hold two photos: its own and one another device stored before this one arrived.
        return Dictionary(rows.compactMap { readingID, geometry in geometry.map { (readingID, $0) } }) { first, _ in first }
    }
}
