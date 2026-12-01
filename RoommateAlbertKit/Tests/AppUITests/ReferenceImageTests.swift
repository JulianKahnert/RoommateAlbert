@testable import AppUI
import CoreGraphics
import Foundation
import ImageIO
import Models
import Testing
import UniformTypeIdentifiers

struct ReferenceImageTests {
    @Test func downscalesTheLongerSide() throws {
        let photo = try Self.jpeg(width: 400, height: 200)

        let downscaled = try ReferenceImage.downscaled(photo, maxPixelSize: 100)

        let source = try #require(CGImageSourceCreateWithData(downscaled as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 100)
        #expect(image.height == 50)
    }

    @Test func aReferencePrintComesFromTheScansPrintSize() throws {
        let stored = try Self.jpeg(width: 1_024, height: 768)

        let printed = try ReferenceImage.featurePrintImage(stored)

        let source = try #require(CGImageSourceCreateWithData(printed as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == PhotoScan.Configuration.calibrated.featurePrintPixelSize)
        #expect(image.height == 192)
    }

    @Test func rejectsDataThatIsNoImage() {
        #expect(throws: ReferenceImage.Unreadable.self) {
            try ReferenceImage.downscaled(Data("no image".utf8), maxPixelSize: 100)
        }
    }

    @Test func readsTheLocationFromTheGPSMetadata() throws {
        let photo = try Self.jpeg(
            width: 10,
            height: 10,
            gps: [
                kCGImagePropertyGPSLatitude: 52.52,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 13.405,
                kCGImagePropertyGPSLongitudeRef: "W"
            ]
        )

        #expect(ReferenceImage.location(in: photo) == GeoCoordinate(latitude: 52.52, longitude: -13.405))
    }

    @Test func hasNoLocationWithoutGPSMetadata() throws {
        #expect(ReferenceImage.location(in: try Self.jpeg(width: 10, height: 10)) == nil)
    }

    @Test func readsTheCaptureDateFromTheEXIFMetadata() throws {
        let photo = try Self.jpeg(
            width: 10,
            height: 10,
            exif: [kCGImagePropertyExifDateTimeOriginal: "2025:03:02 10:15:00", kCGImagePropertyExifOffsetTimeOriginal: "+01:00"]
        )

        #expect(ReferenceImage.captureDate(in: photo) == .utc(2025, 3, 2, hour: 9, minute: 15))
    }

    @Test func hasNoCaptureDateWithoutEXIFMetadata() throws {
        #expect(ReferenceImage.captureDate(in: try Self.jpeg(width: 10, height: 10)) == nil)
    }

    static func jpeg(width: Int, height: Int, gps: [CFString: Any]? = nil, exif: [CFString: Any]? = nil) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let gps {
            properties[kCGImagePropertyGPSDictionary] = gps
        }
        if let exif {
            properties[kCGImagePropertyExifDictionary] = exif
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

struct ZoomableImageTests {
    @Test func theFirstViewIsTheReadingWithRoomAroundItInTopLeftCoordinates() {
        // Vision's box: origin bottom left, so a reading in the lower half is drawn below the middle.
        let reading = CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.1)

        let rect = ZoomableImage.zoomRect(focus: reading, imageSize: CGSize(width: 1_000, height: 800), padding: 0.5)

        #expect(rect == CGRect(x: 210, y: 520, width: 580, height: 160))
    }

    @Test func theCardShowsTheReadingInTheCardsShapeInsteadOfTheMiddle() {
        // A portrait photo whose display sits low, below the serial number in the middle.
        let reading = CGRect(x: 0.3, y: 0.1, width: 0.4, height: 0.05)

        let crop = ZoomableImage.cropRect(focus: reading, imageSize: CGSize(width: 900, height: 1_200), frameAspect: 2)

        #expect(abs(crop.width / crop.height - 2) < 1e-9)
        #expect(crop.contains(ZoomableImage.zoomRect(focus: reading, imageSize: CGSize(width: 900, height: 1_200))))
        #expect(crop.minY > 600)
        #expect(CGRect(x: 0, y: 0, width: 900, height: 1_200).contains(crop))
    }

    @Test func aReadingWiderThanTheImageAllowsShowsTheWholeWidth() {
        let reading = CGRect(x: 0, y: 0.45, width: 1, height: 0.1)

        let crop = ZoomableImage.cropRect(focus: reading, imageSize: CGSize(width: 900, height: 1_200), frameAspect: 2)

        #expect(crop == CGRect(x: 0, y: 375, width: 900, height: 450))
    }

    @Test func theRoomAroundAReadingAtTheEdgeStaysInsideTheImage() {
        let reading = CGRect(x: 0, y: 0.9, width: 0.3, height: 0.1)

        let rect = ZoomableImage.zoomRect(focus: reading, imageSize: CGSize(width: 1_000, height: 1_000), padding: 1)

        #expect(rect == CGRect(x: 0, y: 0, width: 400, height: 200))
    }
}
