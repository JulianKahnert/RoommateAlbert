import CoreGraphics
import Dependencies
import DependenciesMacros
import Foundation

/// The seam in front of Vision and the on-device language model (ADR-003). It returns raw
/// observations and answers and knows no meters.
///
/// Deciding which text is a serial number, an OBIS code or a reading is domain code in `Models`,
/// testable with recorded observations. Live value: `.vision` in `MeterRecognition`.
@DependencyClient
public struct MeterRecognizer: Sendable {
    public var featurePrint: @Sendable (_ image: Data) async throws -> FeaturePrint
    /// Distance between two prints of the same revision; smaller is more similar.
    public var distance: @Sendable (_ lhs: FeaturePrint, _ rhs: FeaturePrint) async throws -> Double
    public var text: @Sendable (_ image: Data) async throws -> [RecognizedText]
    public var barcodes: @Sendable (_ image: Data) async throws -> [RecognizedBarcode]
    /// The rectangles Vision detects in the image, normalized like every box here, in the order
    /// Vision reports them; a display's window is one of them.
    ///
    /// A rectangle has no reading direction: its corners are as the image stands.
    public var rectangles: @Sendable (_ image: Data) async throws -> [Quadrilateral]
    /// The digits the on-device language model reads on the counter inside `region`, or in the whole
    /// image without one; `nil` where no such model runs.
    ///
    /// `region` is normalized like every box here, its corners in reading direction: the recognizer
    /// turns it upright before asking, since the model misreads digits on their side or head.
    /// `layout` tells the model how many digits to expect, `style` how to ask for them. The answer is
    /// raw: domain code decides what it means.
    public var readDisplay: @Sendable (_ image: Data, _ region: Quadrilateral?, _ layout: DisplayLayout, _ style: DisplayReadingStyle) async throws -> String?
    /// The register code the on-device language model reads next to the counter inside `region`,
    /// such as `1.8.0`; `nil` where no such model runs or the display shows none.
    ///
    /// `region` is turned upright as for ``readDisplay``. The answer is raw: domain code checks it.
    public var readRegister: @Sendable (_ image: Data, _ region: Quadrilateral?) async throws -> String?
}

/// How the language model is asked for a counter's digits; the two styles fail on different photos.
public enum DisplayReadingStyle: Hashable, Sendable {
    /// The digits before and after the decimal mark as two answers, returned as `whole.fraction`.
    case wholeAndFraction
    /// Every digit as one run, returned without a decimal mark.
    case digits
}

extension MeterRecognizer: TestDependencyKey {
    public static let testValue = Self()
}

/// A Vision image feature print. Prints of different revisions are not comparable.
public struct FeaturePrint: Hashable, Sendable {
    public var data: Data
    public var revision: Int

    public init(data: Data, revision: Int) {
        self.data = data
        self.revision = revision
    }
}

/// A line of recognized text and where it sits in the image.
public struct RecognizedText: Hashable, Sendable {
    public var string: String
    public var confidence: Double
    /// Normalized to 0...1, origin bottom left, as Vision reports it.
    public var boundingBox: CGRect
    /// The line's corners in the same coordinates; unlike the box they keep a tilted line's rotation.
    public var quadrilateral: Quadrilateral

    /// A line whose corners are those of its box, as an upright line has them.
    public init(string: String, confidence: Double, boundingBox: CGRect) {
        self.init(string: string, confidence: confidence, boundingBox: boundingBox, quadrilateral: Quadrilateral(boundingBox))
    }

    public init(string: String, confidence: Double, boundingBox: CGRect, quadrilateral: Quadrilateral) {
        self.string = string
        self.confidence = confidence
        self.boundingBox = boundingBox
        self.quadrilateral = quadrilateral
    }
}

/// Four corners of a region in an image, normalized to 0...1 with the origin bottom left.
///
/// The top edge runs from `topLeft` to `topRight` in reading direction, whatever the rotation.
public struct Quadrilateral: Codable, Hashable, Sendable {
    public var topLeft: CGPoint
    public var topRight: CGPoint
    public var bottomRight: CGPoint
    public var bottomLeft: CGPoint

    public init(topLeft: CGPoint, topRight: CGPoint, bottomRight: CGPoint, bottomLeft: CGPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// The corners of an upright rectangle.
    public init(_ rect: CGRect) {
        self.init(
            topLeft: CGPoint(x: rect.minX, y: rect.maxY),
            topRight: CGPoint(x: rect.maxX, y: rect.maxY),
            bottomRight: CGPoint(x: rect.maxX, y: rect.minY),
            bottomLeft: CGPoint(x: rect.minX, y: rect.minY)
        )
    }

    /// The smallest upright rectangle around the corners.
    public var boundingBox: CGRect {
        let points = [topLeft, topRight, bottomRight, bottomLeft]
        let horizontal = points.map(\.x)
        let vertical = points.map(\.y)
        let minX = horizontal.min() ?? 0
        let minY = vertical.min() ?? 0
        return CGRect(x: minX, y: minY, width: (horizontal.max() ?? 0) - minX, height: (vertical.max() ?? 0) - minY)
    }
}

/// A decoded barcode and where it sits in the image.
public struct RecognizedBarcode: Hashable, Sendable {
    public var payload: String
    public var symbology: String
    /// Normalized to 0...1, origin bottom left, as Vision reports it.
    public var boundingBox: CGRect

    public init(payload: String, symbology: String, boundingBox: CGRect) {
        self.payload = payload
        self.symbology = symbology
        self.boundingBox = boundingBox
    }
}
