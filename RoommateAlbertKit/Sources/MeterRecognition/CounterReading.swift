import CoreGraphics
import CoreImage
import Foundation
import FoundationModels
import ImageIO
import Models

/// Reads a meter's counter with the on-device language model, which reads seven-segment LCDs and
/// half-turned drums that text recognition misses.
///
/// Measured on the example photos (2026-09-27, macOS 27): on the display's region, two thirds of
/// the readings are right; on the whole photo a fifth. The region comes from the scan.
enum CounterReading {
    static func read(image: Data, region: Quadrilateral?, layout: DisplayLayout, style: DisplayReadingStyle) async throws -> String? {
        // Image input came with the iOS 27 and macOS 27 SDK (Xcode 27, Swift 6.4); an older toolchain,
        // like CI's, compiles the reading out and answers nil, as a device without the model does.
        #if compiler(>=6.4)
        guard #available(iOS 27, macOS 27, *) else { return nil }
        let model = SystemLanguageModel.default
        guard model.availability == .available, model.capabilities.contains(.vision) else { return nil }
        let picture = try counterImage(image, region: region)
        let session = LanguageModelSession(model: model, instructions: instructions)
        // Greedy: the same photo gets the same answer, so a scan can be repeated and measured.
        let options = GenerationOptions(samplingMode: .greedy)
        switch style {
        case .wholeAndFraction:
            var properties = [
                DynamicGenerationSchema.Property(
                    name: "whole",
                    description: "The \(layout.integerDigits) digits before the decimal mark, on black or white drums",
                    schema: DynamicGenerationSchema(type: String.self)
                )
            ]
            if layout.fractionDigits > 0 {
                properties.append(DynamicGenerationSchema.Property(
                    name: "fraction",
                    description: "The \(layout.fractionDigits) digits after the decimal mark, usually on red drums",
                    schema: DynamicGenerationSchema(type: String.self)
                ))
            }
            let schema = try GenerationSchema(root: DynamicGenerationSchema(name: "Counter", properties: properties), dependencies: [])
            let request = layout.fractionDigits > 0
                ? "Read the counter: \(layout.integerDigits) digits before the decimal mark, then \(layout.fractionDigits) after it."
                : "Read the counter: \(layout.integerDigits) digits."
            let response = try await session.respond(schema: schema, options: options) {
                request
                Attachment(picture)
            }
            let whole = try response.content.value(String.self, forProperty: "whole")
            guard layout.fractionDigits > 0 else { return whole }
            return try whole + "." + response.content.value(String.self, forProperty: "fraction")

        case .digits:
            let schema = try GenerationSchema(
                root: DynamicGenerationSchema(name: "Counter", properties: [.init(name: "digits", schema: DynamicGenerationSchema(type: String.self))]),
                dependencies: []
            )
            let request = layout.fractionDigits > 0
                ? "Read the counter. It has \(layout.integerDigits) digits before the decimal mark and \(layout.fractionDigits) after it, often on red drums."
                : "Read the counter. It has \(layout.integerDigits) digits."
            let response = try await session.respond(schema: schema, options: options) {
                request
                Attachment(picture)
            }
            return try response.content.value(String.self, forProperty: "digits")
        }
        #else
        return nil
        #endif
    }

    /// The register code next to the counter, as the model answers it; the domain code checks it.
    static func readRegister(image: Data, region: Quadrilateral?) async throws -> String? {
        #if compiler(>=6.4)
        guard #available(iOS 27, macOS 27, *) else { return nil }
        let model = SystemLanguageModel.default
        guard model.availability == .available, model.capabilities.contains(.vision) else { return nil }
        let picture = try counterImage(image, region: region)
        // The counter's instructions tell the model to ignore every printed number but the counter's.
        let session = LanguageModelSession(model: model, instructions: registerInstructions)
        let options = GenerationOptions(samplingMode: .greedy)
        // A question of its own: another schema for the counter changes its greedy digits, which are measured.
        let schema = try GenerationSchema(
            root: DynamicGenerationSchema(name: "Register", properties: [
                DynamicGenerationSchema.Property(
                    name: "code",
                    description: "The register code shown left of the counter, such as 1.8.0 or 2.8.0; empty when the display shows no such code",
                    schema: DynamicGenerationSchema(type: String.self)
                )
            ]),
            dependencies: []
        )
        let response = try await session.respond(schema: schema, options: options) {
            "Which register code is shown next to the counter?"
            Attachment(picture)
        }
        return try response.content.value(String.self, forProperty: "code")
        #else
        return nil
        #endif
    }

    private static let instructions = """
        You read the consumption counter of utility meters (gas, water, electricity) from photos. \
        The counter is the row of number drums or the large digits of the display. \
        Ignore serial numbers, type labels, barcodes and every other printed number.
        """

    // A longer wording that also listed what to ignore tripped the guardrails, "May contain unsafe
    // content", in the live test (macOS 27, 2026-10-15); this one passed it three times out of three.
    private static let registerInstructions = """
        You read electricity meters from photos. \
        Beside the counter the display shows a register code such as 1.8.0 or 2.8.0 in small digits.
        """

    /// The region of the image turned upright, or all of it; the scan's images carry their
    /// orientation in the pixels.
    ///
    /// Turned by the quarter turn that puts the region's top edge closest to horizontal, then cut to
    /// its box inside the photo: on the example photos turned by 90° and 180°, 56 and 18 of 114
    /// readings were right before, 91 and 92 turned (2026-09-27).
    private static func counterImage(_ data: Data, region: Quadrilateral?) throws -> CGImage {
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw CocoaError(.fileReadCorruptFile) }
        guard let region else { return image }
        let size = CGSize(width: image.width, height: image.height)
        // Normalized with the origin bottom left, as Vision reports boxes and Core Image draws.
        let corners = [region.topLeft, region.topRight, region.bottomRight, region.bottomLeft].map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let turns = Int((atan2(corners[1].y - corners[0].y, corners[1].x - corners[0].x) / (.pi / 2)).rounded())
        guard (turns % 4 + 4) % 4 != 0 else {
            // Upright: the plain cut the model was measured on; the answers flip on a changed pixel.
            let box = region.boundingBox.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let pixels = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height, width: box.width * size.width, height: box.height * size.height).integral
            guard !box.isNull, let cropped = image.cropping(to: pixels) else { throw CocoaError(.fileReadCorruptFile) }
            return cropped
        }
        let upright = quarterTurns(backBy: turns)
        let picture = CIImage(cgImage: image).transformed(by: upright)
        let turned = corners.map { $0.applying(upright) }
        let box = CGRect(
            x: turned.map(\.x).min() ?? 0,
            y: turned.map(\.y).min() ?? 0,
            width: (turned.map(\.x).max() ?? 0) - (turned.map(\.x).min() ?? 0),
            height: (turned.map(\.y).max() ?? 0) - (turned.map(\.y).min() ?? 0)
        )
        .intersection(picture.extent)
        .integral
        guard
            !box.isNull,
            !box.isEmpty,
            let colorSpace = image.colorSpace,
            let cropped = context.createCGImage(picture, from: box, format: .RGBA8, colorSpace: colorSpace)
        else { throw CocoaError(.fileReadCorruptFile) }
        return cropped
    }

    // Exact matrices: a rotation angle of a quarter turn leaves 1e-16 residues, which grow the
    // integral crop by a transparent pixel.
    private static func quarterTurns(backBy turns: Int) -> CGAffineTransform {
        switch (turns % 4 + 4) % 4 {
        case 1: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 3: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        default: return .identity
        }
    }

    // No color management: the turned crop keeps the photo's pixels and color space, as a plain cut would.
    private static let context = CIContext(options: [.workingColorSpace: NSNull()])
}
