import Foundation
import Models
import Vision

extension MeterRecognizer {
    /// Feature prints, text, barcodes and rectangles through Vision's Swift API, and the counter's
    /// digits through the on-device language model; raw observations, no meters.
    ///
    /// Prints are pinned to revision 2 and stored as the observation's binary property list, so
    /// every distance is Vision's own. In revision 2 that is the squared Euclidean distance between
    /// two unit vectors, so it runs from 0 to 4.
    public static let vision = Self(
        featurePrint: { image in
            // Pinned, so an OS update that brings a new default revision cannot mix prints silently.
            let observation = try await ImageRequestHandler(image).perform(GenerateImageFeaturePrintRequest(.revision2))
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            return FeaturePrint(data: try encoder.encode(observation), revision: 2)
        },
        distance: { lhs, rhs in
            guard lhs.revision == rhs.revision else { throw FeaturePrintRevisionMismatch(lhs: lhs.revision, rhs: rhs.revision) }
            let decoder = PropertyListDecoder()
            let observation = try decoder.decode(FeaturePrintObservation.self, from: lhs.data)
            return try observation.distance(to: decoder.decode(FeaturePrintObservation.self, from: rhs.data))
        },
        text: { image in
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            // Language correction turns a `0` into an `O` and a serial number into a word.
            request.usesLanguageCorrection = false
            // Vision skips lines under 1/32 of the image height, like a serial plate seen from afar; the
            // second pass adds them only where the first found nothing, as it reads other lines differently.
            var smallPrint = request
            smallPrint.minimumTextHeightFraction = 0
            let handler = ImageRequestHandler(image)
            let lines = try await handler.perform(request)
            let added = try await handler.perform(smallPrint).filter { small in
                !lines.contains { $0.boundingBox.cgRect.intersects(small.boundingBox.cgRect) }
            }
            return (lines + added).compactMap { observation in
                guard let candidate = observation.topCandidates(1).first else { return nil }
                return RecognizedText(
                    string: candidate.string,
                    confidence: Double(candidate.confidence),
                    boundingBox: observation.boundingBox.cgRect,
                    quadrilateral: Quadrilateral(
                        topLeft: observation.topLeft.cgPoint,
                        topRight: observation.topRight.cgPoint,
                        bottomRight: observation.bottomRight.cgPoint,
                        bottomLeft: observation.bottomLeft.cgPoint
                    )
                )
            }
        },
        barcodes: { image in
            try await ImageRequestHandler(image).perform(DetectBarcodesRequest()).compactMap { observation in
                guard let payload = observation.payloadString else { return nil }
                return RecognizedBarcode(
                    payload: payload,
                    symbology: String(describing: observation.symbology),
                    boundingBox: observation.boundingBox.cgRect
                )
            }
        },
        rectangles: { image in
            // Vision's defaults return one rectangle, no flatter than 2:1 and a fifth of the image at least.
            // With these the LCD's window of IMG_1629, IMG_2183 and IMG_5788 came back at confidence 1.0.
            var request = DetectRectanglesRequest()
            request.minimumAspectRatio = 0.1
            request.maximumAspectRatio = 1
            request.minimumSize = 0.05
            request.maximumObservations = 12
            request.minimumConfidence = 0.3
            request.quadratureToleranceDegrees = 20
            return try await ImageRequestHandler(image).perform(request).map { observation in
                Quadrilateral(
                    topLeft: observation.topLeft.cgPoint,
                    topRight: observation.topRight.cgPoint,
                    bottomRight: observation.bottomRight.cgPoint,
                    bottomLeft: observation.bottomLeft.cgPoint
                )
            }
        },
        readDisplay: { image, region, layout, style in
            try await CounterReading.read(image: image, region: region, layout: layout, style: style)
        },
        readRegister: { image, region in
            try await CounterReading.readRegister(image: image, region: region)
        }
    )
}

/// Two feature prints of different Vision revisions; their distance would mean nothing.
public struct FeaturePrintRevisionMismatch: Error, Hashable, Sendable {
    public var lhs: Int
    public var rhs: Int

    public init(lhs: Int, rhs: Int) {
        self.lhs = lhs
        self.rhs = rhs
    }
}
