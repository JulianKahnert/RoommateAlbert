import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import FoundationModels
import MeterRecognition
import Models
import Testing

@Suite struct VisionRecognizerTests {
    let recognizer = MeterRecognizer.vision

    @Test(.disabled(if: runsInSimulator, "Vision's feature print and barcode detector fail in the simulator: Failed to create espresso context"))
    func theSamePhotoPrintedTwiceHasDistanceZero() async throws {
        let photo = try TestImage.jpeg(TestImage.stripes(3))

        let first = try await recognizer.featurePrint(image: photo)
        let second = try await recognizer.featurePrint(image: photo)

        #expect(first.revision == 2)
        #expect(try await recognizer.distance(lhs: first, rhs: second) == 0)
    }

    @Test(.disabled(if: runsInSimulator, "Vision's feature print and barcode detector fail in the simulator: Failed to create espresso context"))
    func differentPhotosHaveAPositiveDistance() async throws {
        let stripes = try await recognizer.featurePrint(image: TestImage.jpeg(TestImage.stripes(3)))
        let text = try await recognizer.featurePrint(image: TestImage.jpeg(TestImage.text(["14305921"])))

        #expect(try await recognizer.distance(lhs: stripes, rhs: text) > 0)
    }

    @Test(.disabled(if: runsInSimulator, "Vision's feature print and barcode detector fail in the simulator: Failed to create espresso context"))
    func printsOfDifferentRevisionsAreNeverCompared() async throws {
        let current = try await recognizer.featurePrint(image: TestImage.jpeg(TestImage.stripes(3)))
        let older = FeaturePrint(data: current.data, revision: 1)

        await #expect(throws: FeaturePrintRevisionMismatch(lhs: 2, rhs: 1)) {
            try await recognizer.distance(lhs: current, rhs: older)
        }
    }

    @Test(.disabled("Vision cannot compile its text model on this machine (e5rt compiler failed)", TextModel.isUnavailable))
    func readsSerialNumberOBISCodeAndDigitsWithoutLanguageCorrection() async throws {
        let photo = try TestImage.jpeg(TestImage.text(["1ESY1160123456", "1.8.0", "012345.6"]))

        let texts = try await recognizer.text(image: photo)

        #expect(texts.map(\.string) == ["1ESY1160123456", "1.8.0", "012345.6"])
        #expect(texts.allSatisfy { CGRect(x: 0, y: 0, width: 1, height: 1).contains($0.boundingBox) && $0.confidence > 0 })
        // Origin bottom left: the first line drawn on top has the largest y.
        #expect(texts[0].boundingBox.minY > texts[2].boundingBox.minY)
    }

    @Test(.disabled("Vision cannot compile its text model on this machine (e5rt compiler failed)", TextModel.isUnavailable))
    func readsASerialNumberPrintedSmallerThanAThirtySecondOfTheImage() async throws {
        // At 26 pt on 2,400 px Vision's default pass finds no line at all (macOS 27).
        let photo = try TestImage.jpeg(TestImage.text(["1ESY1160123456"], height: 2_400, fontSize: 26))

        let texts = try await recognizer.text(image: photo)

        #expect(texts.map(\.string) == ["1ESY1160123456"])
    }

    @Test(.disabled("Vision cannot compile its text model on this machine (e5rt compiler failed)", TextModel.isUnavailable))
    func everyLineKeepsItsCornersInReadingDirection() async throws {
        let photo = try TestImage.jpeg(TestImage.text(["1ESY1160123456", "012345.6"]))

        let texts = try await recognizer.text(image: photo)

        #expect(texts.count == 2)
        for text in texts {
            let corners = text.quadrilateral
            // Upright lines: the corners span the box, the top edge above the bottom one, left before right.
            #expect(abs(corners.boundingBox.minX - text.boundingBox.minX) < 0.01 && abs(corners.boundingBox.maxY - text.boundingBox.maxY) < 0.01)
            #expect(corners.topLeft.y > corners.bottomLeft.y && corners.topRight.x > corners.topLeft.x)
        }
    }

    @Test(.enabled(if: languageModelReadsImages, "Needs the on-device language model with image input (Apple Intelligence, iOS or macOS 27)"))
    func theLanguageModelReadsTheCounterInsideTheRegion() async throws {
        let photo = try TestImage.jpeg(TestImage.text(["14305921", "43371.610"]))
        // The second line stands between 0.65 and 0.74 of the height, the first above 0.82.
        let region = Quadrilateral(CGRect(x: 0, y: 0.58, width: 1, height: 0.2))

        let whole = try await recognizer.readDisplay(image: photo, region: region, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), style: .wholeAndFraction)
        let digits = try await recognizer.readDisplay(image: photo, region: region, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), style: .digits)

        #expect(whole == "43371.610")
        // Asked for one run, the model stops at a printed decimal mark; drums have none.
        #expect(digits?.hasPrefix("43371") == true)
    }

    @Test(.enabled(if: languageModelReadsImages, "Needs the on-device language model with image input (Apple Intelligence, iOS or macOS 27)"))
    func theLanguageModelReadsTheRegisterCodeBesideTheCounter() async throws {
        let photo = try TestImage.jpeg(TestImage.text(["1ESY1160123456", "1.8.0  012345"]))
        let region = Quadrilateral(CGRect(x: 0, y: 0.58, width: 1, height: 0.2))

        let answer = try await recognizer.readRegister(image: photo, region: region)

        #expect(answer.flatMap(ObisCode.code(in:)) == "1.8.0")
    }

    @Test(.enabled(if: languageModelReadsImages, "Needs the on-device language model with image input (Apple Intelligence, iOS or macOS 27)"))
    func theLanguageModelReadsACounterOnItsSideOnceTurnedUpright() async throws {
        // The same lines turned a quarter clockwise: they read from top to bottom now.
        let photo = try TestImage.jpeg(turnedClockwise(TestImage.text(["14305921", "43371.610"])))
        let region = Quadrilateral(topLeft: CGPoint(x: 0.78, y: 1), topRight: CGPoint(x: 0.78, y: 0), bottomRight: CGPoint(x: 0.58, y: 0), bottomLeft: CGPoint(x: 0.58, y: 1))

        let whole = try await recognizer.readDisplay(image: photo, region: region, layout: DisplayLayout(integerDigits: 5, fractionDigits: 3, scale: .cubicMeters), style: .wholeAndFraction)

        #expect(whole == "43371.610")
    }

    @Test(.disabled(if: runsInSimulator, "Rectangle detection is not measured in the simulator, where other Vision requests fail"))
    func findsADisplaysWindowDrawnAsAWideDarkRectangle() async throws {
        // On 1,200 × 800 px, 600 × 200 px from (300, 300): normalized, from (0.25, 0.375).
        let photo = try TestImage.jpeg(TestImage.box(CGRect(x: 300, y: 300, width: 600, height: 200)))
        let drawn = CGRect(x: 0.25, y: 0.375, width: 0.5, height: 0.25)

        let rectangles = try await recognizer.rectangles(image: photo)

        // Within a hundredth of the image on every side.
        #expect(rectangles.contains { $0.boundingBox.insetBy(dx: -0.01, dy: -0.01).contains(drawn) && drawn.insetBy(dx: -0.01, dy: -0.01).contains($0.boundingBox) })
    }

    @Test(.disabled(if: runsInSimulator, "Vision's feature print and barcode detector fail in the simulator: Failed to create espresso context"))
    func decodesABarcode() async throws {
        let photo = try TestImage.jpeg(qrCode("14305921"))

        let barcodes = try await recognizer.barcodes(image: photo)

        #expect(barcodes.map(\.payload) == ["14305921"])
        #expect(barcodes.first?.symbology.localizedCaseInsensitiveContains("qr") == true)
    }
}

/// Whether Vision can compile its text recognition model here. GitHub's macOS runners have failed every
/// text request with `e5rtError("e5rt_e5_compiler_compile call failed", 11)` since 2026-10-15, while a Mac
/// and the simulator read text; one probe answers for every test, and any other error still fails them.
private enum TextModel {
    private static let probe = Task<Bool, Never> {
        do {
            _ = try await MeterRecognizer.vision.text(image: TestImage.jpeg(TestImage.text(["14305921"])))
            return false
        } catch {
            return String(describing: error).contains("e5rt")
        }
    }

    @Sendable static func isUnavailable() async -> Bool { await probe.value }
}

let runsInSimulator: Bool = {
    #if targetEnvironment(simulator)
        return true
    #else
        return false
    #endif
}()

/// Whether this machine runs the on-device language model with image input, as `readDisplay` needs.
/// Without the iOS 27 SDK (Swift 6.4) the reading is compiled out, so the model's test is skipped too.
private let languageModelReadsImages: Bool = {
    #if compiler(>=6.4)
        // Xcode Cloud's simulator reports the model available, then fails each request (ModelManagerError 1026).
        guard #available(macOS 27, iOS 27, *), !runsInSimulator else { return false }
        return SystemLanguageModel.default.availability == .available && SystemLanguageModel.default.capabilities.contains(.vision)
    #else
        return false
    #endif
}()

/// `image` turned a quarter clockwise.
private func turnedClockwise(_ image: CGImage) throws -> CGImage {
    guard let context = CGContext(
        data: nil,
        width: image.height,
        height: image.width,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { throw TestImageError.encodingFailed }
    // Core Graphics counts angles counterclockwise with y up, so clockwise is negative.
    context.translateBy(x: CGFloat(image.height) / 2, y: CGFloat(image.width) / 2)
    context.rotate(by: -.pi / 2)
    context.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2, width: CGFloat(image.width), height: CGFloat(image.height)))
    guard let turned = context.makeImage() else { throw TestImageError.encodingFailed }
    return turned
}

private func qrCode(_ payload: String) throws -> CGImage {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(payload.utf8)
    guard
        let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
        let image = CIContext().createCGImage(output.padded(by: 48), from: output.padded(by: 48).extent)
    else { throw TestImageError.encodingFailed }
    return image
}

private extension CIImage {
    // A quiet zone of white around the code, as every printed barcode has.
    func padded(by margin: CGFloat) -> CIImage {
        composited(over: CIImage(color: .white).cropped(to: extent.insetBy(dx: -margin, dy: -margin)))
    }
}
