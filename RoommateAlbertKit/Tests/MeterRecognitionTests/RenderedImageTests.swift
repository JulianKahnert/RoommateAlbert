import CoreGraphics
import Foundation
import ImageIO
import MeterRecognition
import Models
@testable import PhotoLibrary
import Testing
#if canImport(UIKit)
    import UIKit
#endif

/// The encoding behind `.photoKit`, which receives the rendered image of PhotoKit as pixels plus an
/// orientation.
@Suite struct RenderedImageTests {
    @Test func aSidewaysImageComesOutUpright() throws {
        let image = try TestImage.stripes(3, width: 400, height: 300)

        let size = try TestImage.size(of: downscaledJPEG(from: image, orientation: .right, maxPixelSize: 256))

        #expect(size.width == 192)
        #expect(size.height == 256)
    }

    @Test func anUprightImageKeepsItsShape() throws {
        let image = try TestImage.stripes(3, width: 400, height: 300)

        let size = try TestImage.size(of: downscaledJPEG(from: image, orientation: .up, maxPixelSize: 256))

        #expect(size.width == 256)
        #expect(size.height == 192)
    }

    @Test(.disabled(if: runsInSimulator, "Vision's feature print fails in the simulator: Failed to create espresso context"))
    func theRenderedPathPrintsLikeTheFilePath() async throws {
        let image = try TestImage.text(["14305921"])
        let rendered = try downscaledJPEG(from: image, orientation: .up, maxPixelSize: 256)
        let fromFile = try TestImage.jpeg(image)
        let source = try #require(CGImageSourceCreateWithData(fromFile as CFData, nil))
        let filed = try downscaledJPEG(from: source, maxPixelSize: 256)
        let recognizer = MeterRecognizer.vision

        let distance = try await recognizer.distance(
            lhs: recognizer.featurePrint(image: rendered),
            rhs: recognizer.featurePrint(image: filed)
        )

        #expect(distance < 0.05)
    }

    #if canImport(UIKit)
        @Test func everyUIKitOrientationMapsToItsNamesake() {
            let pairs: [(UIImage.Orientation, CGImagePropertyOrientation)] = [
                (.up, .up), (.upMirrored, .upMirrored), (.down, .down), (.downMirrored, .downMirrored),
                (.left, .left), (.leftMirrored, .leftMirrored), (.right, .right), (.rightMirrored, .rightMirrored)
            ]

            for (uiKit, imageIO) in pairs {
                #expect(CGImagePropertyOrientation(uiKit) == imageIO)
            }
        }
    #endif
}

/// What `renderedImage` relies on when PhotoKit skips the handler of a cancelled request.
@Suite struct ResumeOnceTests {
    private func run(_ body: @escaping @Sendable (ResumeOnce<Int>) -> Void) async throws -> Int {
        let once = ResumeOnce<Int>()
        return try await withCheckedThrowingContinuation { continuation in
            once.install(continuation)
            body(once)
        }
    }

    @Test func aResultResumesOnceAndLaterCallsChangeNothing() async throws {
        let value = try await run { once in
            once.resume(with: .success(1))
            once.resume(with: .success(2))
            once.cancel()
        }

        #expect(value == 1)
    }

    @Test func cancellingWithoutAResultResumesWithCancellation() async {
        await #expect(throws: CancellationError.self) {
            try await run { $0.cancel() }
        }
    }

    @Test func aResultAfterCancellationIsIgnored() async {
        await #expect(throws: CancellationError.self) {
            try await run { once in
                once.cancel()
                once.resume(with: .success(1))
            }
        }
    }

    @Test func cancellingBeforeTheContinuationArrivesResumesItAtOnce() async {
        let once = ResumeOnce<Int>()
        once.cancel()

        await #expect(throws: CancellationError.self) {
            try await withCheckedThrowingContinuation { once.install($0) }
        }
    }
}
