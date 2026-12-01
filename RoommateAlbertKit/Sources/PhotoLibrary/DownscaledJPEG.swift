import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The source's first image as JPEG, its longer side at most `maxPixelSize` and its orientation
/// applied to the pixels.
///
/// `.folder` and `.photoKit` both go through here, so the recognizer sees the same encoding from
/// either library.
func downscaledJPEG(from source: CGImageSource, maxPixelSize: Int) throws -> Data {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        // Bakes the EXIF orientation into the pixels; the encoded copy carries no orientation tag.
        kCGImageSourceCreateThumbnailWithTransform: true
    ]
    let data = NSMutableData()
    guard
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileReadCorruptFile) }
    CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return data as Data
}

/// `image` as JPEG like the source variant, with `orientation` applied to the pixels.
///
/// The orientation travels in a lossless TIFF, so the pixels are encoded lossy only once, as on the
/// `.folder` path.
func downscaledJPEG(from image: CGImage, orientation: CGImagePropertyOrientation, maxPixelSize: Int) throws -> Data {
    let tiff = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(tiff, UTType.tiff.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    guard let source = CGImageSourceCreateWithData(tiff, nil) else { throw CocoaError(.fileReadCorruptFile) }
    return try downscaledJPEG(from: source, maxPixelSize: maxPixelSize)
}
