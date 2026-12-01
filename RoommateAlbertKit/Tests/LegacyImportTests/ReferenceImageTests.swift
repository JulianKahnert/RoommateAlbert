import CoreGraphics
import Foundation
import ImageIO
@testable import LegacyImport
import Testing
import UniformTypeIdentifiers

@Suite struct ReferenceImageTests {
    @Test func largePhotoShrinksToTheMaximumOnItsLongerSide() throws {
        let photo = try jpeg(width: 3_000, height: 2_000)

        let image = try ReferenceImage.prepare(photo, maxPixelSize: 1_024)

        #expect(try pixelSize(of: image) == [1_024, 683])
    }

    @Test func smallPhotoIsKeptByteForByte() throws {
        let photo = try jpeg(width: 800, height: 600)

        #expect(try ReferenceImage.prepare(photo, maxPixelSize: 1_024) == photo)
    }

    private func jpeg(width: Int, height: Int) throws -> Data {
        let output = NSMutableData()
        let context = try #require(
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        )
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func pixelSize(of data: Data) throws -> [Int] {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return [properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0]
    }
}
