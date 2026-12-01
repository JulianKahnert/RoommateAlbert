@testable import AppUI
import ComposableArchitecture
import CoreGraphics
import DependenciesTestSupport
import Foundation
import ImageIO
import Models
import Testing
import TestSupport
import UniformTypeIdentifiers

extension AppUISuite {
    @MainActor
    @Suite struct RecognitionFeedbackTests {
        // MARK: - Visibility

        /// The seeded NT suggestion: meter Electricity, suggestion `600`.
        private static func state(
            photo: Data? = Data("photo".utf8),
            edit: (inout CandidateEditFeature.State) -> Void = { _ in },
            card change: (inout InboxRequest.CandidateCard) -> Void = { _ in }
        ) throws -> CandidateEditFeature.State {
            var card = try #require(InboxFeature.State().inbox.cards.first { $0.id == UUID(-2) })
            change(&card)
            var state = CandidateEditFeature.State(card: card, photo: photo)
            edit(&state)
            return state
        }

        @Test func isShownWhileTheReadingIsEmpty() throws {
            #expect(try Self.state().showsRecognitionFeedback)
        }

        @Test func isShownWhenTheSuggestionIsTaken() throws {
            #expect(try Self.state { $0.values[id: 0]?.text = "600" }.showsRecognitionFeedback)
        }

        @Test func isHiddenWithoutAPhoto() throws {
            #expect(try Self.state(photo: nil) { $0.values[id: 0]?.text = "700" }.showsRecognitionFeedback == false)
        }

        // MARK: - Pure parts

        @Test func theCaptureDateTravelsInTheFileName() {
            #expect(
                RecognitionFeedback.photoFileName(capturedAt: .utc(2026, 9, 30, hour: 8, minute: 15))
                    == "Meter-Photo-2026-09-30T08-15-00Z.jpg"
            )
        }

        @Test func theStrippedPhotoCarriesNoMetadata() throws {
            let stripped = try RecognitionFeedback.strippedPhoto(try Self.jpegWithMetadata())

            let source = try #require(CGImageSourceCreateWithData(stripped as CFData, nil))
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyGPSDictionary] == nil)
            #expect(properties[kCGImagePropertyTIFFDictionary] == nil)
            #expect(properties[kCGImagePropertyOrientation] == nil)
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            #expect(Set(exif.keys).isSubset(of: [kCGImagePropertyExifColorSpace, kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension]))
            // Orientation 6 is baked into the pixels.
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == 300)
            #expect(properties[kCGImagePropertyPixelHeight] as? Int == 400)
        }

        @Test func theLoggedFactsNameTheCase() throws {
            let state = try Self.state { $0.values[id: 0]?.text = "700" }

            let metadata = RecognitionFeedback.metadata(for: state)

            var expected: [String: String] = [
                "candidateID": "\(UUID(-2))",
                "photoFile": "Meter-Photo-2025-03-03T00-00-00Z.jpg",
                "capturedAt": "2025-03-03T00:00:00Z",
                "tier": "certain",
                "distance": "none",
                "readSerialNumber": "E-1",
                "proposedMeter": "Electricity",
                "proposedMeterKind": "electricity",
                "proposedSerialNumber": "E-1",
                "proposedBarcode": "none",
                "chosenMeter": "Electricity",
                "values": "register=NT suggested=600 entered=700"
            ]
            let readValues = try #require(metadata["readValues"]).description
            #expect(readValues.contains("1.8.2") && readValues.contains("600000"))
            expected["readValues"] = readValues
            #expect(metadata.mapValues(\.description) == expected)
        }

        // MARK: - Delivery

        private static let report = SupportReport(data: Data("<html/>".utf8), mimeType: "text/html", fileName: "Diagnostics-Report.html")

        private static func store(
            canSendMail: Bool,
            report: @escaping @Sendable () async throws -> SupportReport = { RecognitionFeedbackTests.report }
        ) throws -> TestStoreOf<CandidateEditFeature> {
            let photo = try jpegWithMetadata()
            let initial = try state { $0.values[id: 0]?.text = "700" }
            return TestStore(initialState: initial) {
                CandidateEditFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].localIdentifier = { _ in "local-nt" }
                $0[PhotoLibraryClient.self].image = { _, _ in photo }
                $0[SupportClient.self].canSendMail = { canSendMail }
                $0[SupportClient.self].report = report
            }
        }

        @Test func theMailCarriesTheReportAndThePhoto() async throws {
            let store = try Self.store(canSendMail: true)
            let photo = try RecognitionFeedback.strippedPhoto(try Self.jpegWithMetadata())

            await store.send(.reportRecognitionErrorButtonTapped) {
                $0.isPreparingFeedback = true
            }
            await store.receive(\.feedbackMailReady) {
                $0.isPreparingFeedback = false
                $0.destination = .mail(
                    SupportMail(attachments: [Self.report, SupportReport(data: photo, mimeType: "image/jpeg", fileName: "Meter-Photo-2025-03-03T00-00-00Z.jpg")])
                )
            }
            await store.send(.mailComposerFinished(failure: nil)) {
                $0.destination = nil
            }
        }

        @Test func withoutAMailAccountBothFilesAreShared() async throws {
            let store = try Self.store(canSendMail: false)
            let urls = ["Diagnostics-Report.html", "Meter-Photo-2025-03-03T00-00-00Z.jpg"].map { URL.temporaryDirectory.appending(path: $0) }

            await store.send(.reportRecognitionErrorButtonTapped) {
                $0.isPreparingFeedback = true
            }
            await store.receive(\.feedbackFilesSaved) {
                $0.isPreparingFeedback = false
                $0.destination = .share(SharedFiles(urls: urls))
            }
            #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
            await store.send(.shareSheetDismissed) {
                $0.destination = nil
            }
        }

        @Test func aFailingReportShowsAnAlert() async throws {
            let store = try Self.store(canSendMail: true) { throw CocoaError(.fileNoSuchFile) }

            await store.send(.reportRecognitionErrorButtonTapped) {
                $0.isPreparingFeedback = true
            }
            await store.receive(\.feedbackFailed) {
                $0.isPreparingFeedback = false
                $0.destination = .alert(.supportReportFailed(CocoaError(.fileNoSuchFile)))
            }
        }

        @Test func aPhotoMissingFromTheLibraryShowsAnAlert() async throws {
            var state = try Self.state { $0.values[id: 0]?.text = "700" }
            state.isPreparingFeedback = false
            let store = TestStore(initialState: state) {
                CandidateEditFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].localIdentifier = { _ in nil }
            }

            await store.send(.reportRecognitionErrorButtonTapped) {
                $0.isPreparingFeedback = true
            }
            await store.receive(\.feedbackFailed) {
                $0.isPreparingFeedback = false
                $0.destination = .alert(.supportReportFailed(CocoaError(.fileNoSuchFile)))
            }
        }

        @Test func aSecondTapWhileTheReportIsBuiltSendsNothing() async throws {
            var state = try Self.state { $0.values[id: 0]?.text = "700" }
            state.isPreparingFeedback = true
            let store = TestStore(initialState: state) {
                CandidateEditFeature()
            }

            await store.send(.reportRecognitionErrorButtonTapped)
        }

        @Test func aTapWhileTheButtonIsHiddenSendsNothing() async throws {
            let initial = try Self.state(photo: nil)
            let store = TestStore(initialState: initial) {
                CandidateEditFeature()
            }

            await store.send(.reportRecognitionErrorButtonTapped)
        }

        /// A 400 x 300 JPEG that carries what a camera writes, turned by orientation 6.
        private static func jpegWithMetadata() throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil,
                    width: 400,
                    height: 300,
                    bitsPerComponent: 8,
                    bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            )
            context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
            let properties: [CFString: Any] = [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.52, kCGImagePropertyGPSLongitude: 13.405],
                kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17", kCGImagePropertyTIFFOrientation: 6],
                kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:09:30 08:15:00"]
            ]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
    }
}
