import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns an old photo into the image a ``MeterReference`` stores: at most `maxPixelSize` on its
/// longer side, so the row stays small enough to become a CloudKit asset later.
enum ReferenceImage {
    struct Unreadable: Error {}

    static func prepare(_ data: Data, maxPixelSize: Int = 1_024) throws -> Data {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw Unreadable() }
        // Small photos are stored as they are; re-encoding would only lose quality.
        guard max(width, height) > maxPixelSize else { return data }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        let output = NSMutableData()
        guard
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Unreadable() }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Unreadable() }
        return output as Data
    }
}
