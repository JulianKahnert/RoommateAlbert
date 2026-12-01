import Foundation
import ImageIO
import Models
import UniformTypeIdentifiers

/// Prepares a reference photo for `MeterReference`: small enough to become a CloudKit asset
/// later, while the original stays in the photo library.
enum ReferenceImage {
    struct Unreadable: Error {}

    /// The image a reference's feature print is taken from: the size the scan prints photos at.
    ///
    /// Prints of different sizes lie farther apart than the calibrated threshold, so a reference
    /// printed from its 1,024 px image never matched a photo.
    static func featurePrintImage(_ data: Data) throws -> Data {
        try downscaled(data, maxPixelSize: PhotoScan.Configuration.calibrated.featurePrintPixelSize)
    }

    /// A JPEG whose longer side is at most `maxPixelSize`, with the EXIF orientation applied.
    static func downscaled(_ data: Data, maxPixelSize: Int, quality: Double = 0.8) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Unreadable() }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw Unreadable()
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Unreadable()
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Unreadable() }
        return output as Data
    }

    /// When the photo was taken, from its EXIF `DateTimeOriginal`, as the photo libraries read it.
    static func captureDate(in data: Data) -> Date? {
        properties(of: data).flatMap(exifCaptureDate(in:))
    }

    /// Where the photo was taken, from its GPS metadata; the scan's prefilter compares against it.
    static func location(in data: Data) -> GeoCoordinate? {
        guard
            let properties = properties(of: data),
            let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
            let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
            let longitude = gps[kCGImagePropertyGPSLongitude] as? Double
        else { return nil }
        // EXIF stores magnitudes; the hemisphere lives in the reference letter.
        let isSouth = gps[kCGImagePropertyGPSLatitudeRef] as? String == "S"
        let isWest = gps[kCGImagePropertyGPSLongitudeRef] as? String == "W"
        return GeoCoordinate(latitude: isSouth ? -latitude : latitude, longitude: isWest ? -longitude : longitude)
    }

    private static func properties(of data: Data) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }
}
