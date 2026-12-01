import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Synthetic photos for tests: pixels drawn in code, so no image ever enters the public repo.
enum TestImage {
    /// A white canvas with each line of `text` drawn in black, large enough for Vision to read.
    static func text(_ lines: [String], width: Int = 1_200, height: Int = 800, fontSize: CGFloat = 72) throws -> CGImage {
        let context = try canvas(width: width, height: height, fill: CGColor(gray: 1, alpha: 1))
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        for (index, line) in lines.enumerated() {
            let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
            guard let attributed = CFAttributedStringCreate(nil, line as CFString, attributes) else {
                throw TestImageError.encodingFailed
            }
            // Core Graphics counts y from the bottom; the first line goes on top.
            context.textPosition = CGPoint(x: 60, y: height - 140 - index * 140)
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
        }
        return try image(from: context)
    }

    /// Vertical stripes whose count sets the pattern, so two counts give two visibly different photos.
    static func stripes(_ count: Int, width: Int = 640, height: Int = 480) throws -> CGImage {
        let context = try canvas(width: width, height: height, fill: CGColor(gray: 1, alpha: 1))
        context.setFillColor(CGColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1))
        let stripeWidth = width / (count * 2)
        for index in 0..<count {
            context.fill(CGRect(x: index * stripeWidth * 2, y: 0, width: stripeWidth, height: height))
        }
        return try image(from: context)
    }

    /// A white canvas with one dark rectangle at `frame`, in pixels from the bottom left.
    static func box(_ frame: CGRect, width: Int = 1_200, height: Int = 800) throws -> CGImage {
        let context = try canvas(width: width, height: height, fill: CGColor(gray: 1, alpha: 1))
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        context.fill(frame)
        return try image(from: context)
    }

    /// Encodes `image` as JPEG with the given EXIF, GPS and orientation metadata.
    static func jpeg(
        _ image: CGImage,
        capturedAt: String? = nil,
        offset: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        orientation: Int? = nil
    ) throws -> Data {
        var exif: [CFString: Any] = [:]
        exif[kCGImagePropertyExifDateTimeOriginal] = capturedAt
        exif[kCGImagePropertyExifOffsetTimeOriginal] = offset
        var properties: [CFString: Any] = [kCGImagePropertyExifDictionary: exif]
        if let latitude, let longitude {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(latitude),
                kCGImagePropertyGPSLatitudeRef: latitude < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(longitude),
                kCGImagePropertyGPSLongitudeRef: longitude < 0 ? "W" : "E"
            ]
        }
        properties[kCGImagePropertyOrientation] = orientation
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw TestImageError.encodingFailed
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw TestImageError.encodingFailed }
        return data as Data
    }

    /// Pixel width and height of encoded image data as stored, ignoring any EXIF orientation.
    static func size(of data: Data) throws -> (width: Int, height: Int) {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw TestImageError.decodingFailed }
        return (image.width, image.height)
    }

    /// A fresh empty directory under the temporary folder; the caller removes it.
    static func temporaryDirectory() throws -> URL {
        let url = URL.temporaryDirectory.appending(path: "RoommateAlbertTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func canvas(width: Int, height: Int, fill: CGColor) throws -> CGContext {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw TestImageError.encodingFailed }
        context.setFillColor(fill)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func image(from context: CGContext) throws -> CGImage {
        guard let image = context.makeImage() else { throw TestImageError.encodingFailed }
        return image
    }
}

enum TestImageError: Error {
    case encodingFailed
    case decodingFailed
}
