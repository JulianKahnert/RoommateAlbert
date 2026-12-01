#if DEBUG
    import CoreGraphics
    import Foundation
    import Models

    /// The photos every demo port agrees on; their JPEGs are embedded in `DemoPhotoJPEGs.swift`.
    enum DemoPhoto: String, CaseIterable {
        case electricity = "meter-electricity"
        case water = "meter-water"
        /// A second shot of the electricity meter; the catalog reads its NT value too low.
        case electricityNight = "meter-electricity-night"

        var localIdentifier: String { "demo/\(rawValue)" }
        var cloudIdentifier: String { "demo-cloud/\(rawValue)" }

        private var base64JPEG: String {
            switch self {
            case .electricity, .electricityNight: return DemoPhoto.electricityJPEG
            case .water: return DemoPhoto.waterJPEG
            }
        }

        var imageData: Data {
            get throws {
                guard let data = Data(base64Encoded: base64JPEG) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return data
            }
        }
    }

    extension PhotoLibraryClient {
        /// Two photos with fixed metadata, full access granted.
        public static let demo = Self(
            authorizationStatus: { .authorized },
            requestAuthorization: { .authorized },
            assets: { since in
                let assets = [
                    PhotoAsset(
                        localIdentifier: DemoPhoto.water.localIdentifier,
                        capturedAt: Date(timeIntervalSince1970: 1_751_443_200)
                    ),
                    PhotoAsset(
                        localIdentifier: DemoPhoto.electricity.localIdentifier,
                        capturedAt: Date(timeIntervalSince1970: 1_751_356_800),
                        location: GeoCoordinate(latitude: 52.5200, longitude: 13.4050)
                    )
                ]
                guard let since else { return assets }
                return assets.filter { ($0.capturedAt ?? .distantPast) > since }
            },
            image: { localIdentifier, _ in
                guard let photo = DemoPhoto.allCases.first(where: { $0.localIdentifier == localIdentifier }) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                return try photo.imageData
            },
            cloudIdentifier: { localIdentifier in
                DemoPhoto.allCases.first { $0.localIdentifier == localIdentifier }?.cloudIdentifier
            },
            localIdentifier: { cloudIdentifier in
                DemoPhoto.allCases.first { $0.cloudIdentifier == cloudIdentifier }?.localIdentifier
            },
            captureDate: { localIdentifier in
                DemoPhoto.allCases.contains { $0.localIdentifier == localIdentifier } ? Date(timeIntervalSince1970: 1_751_356_800) : nil
            },
            cloudIdentifiers: { localIdentifiers in
                Dictionary(uniqueKeysWithValues: DemoPhoto.allCases.filter { localIdentifiers.contains($0.localIdentifier) }.map { ($0.localIdentifier, $0.cloudIdentifier) })
            },
            syncedLocalIdentifiers: { cloudIdentifiers in
                Dictionary(uniqueKeysWithValues: DemoPhoto.allCases.filter { cloudIdentifiers.contains($0.cloudIdentifier) }.map { ($0.cloudIdentifier, $0.localIdentifier) })
            }
        )
    }

    extension MeterRecognizer {
        /// Fixed observations: the electricity meter's serial number and a reading, no barcode, and no
        /// language model, as on a device without Apple Intelligence.
        public static let demo = Self(
            featurePrint: { _ in FeaturePrint(data: Data(repeating: 0, count: 768), revision: 2) },
            distance: { _, _ in 0.25 },
            text: { _ in
                [
                    RecognizedText(string: "1ESY1160123456", confidence: 0.98, boundingBox: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.05)),
                    RecognizedText(string: "1.8.1", confidence: 0.95, boundingBox: CGRect(x: 0.1, y: 0.55, width: 0.15, height: 0.05)),
                    RecognizedText(string: "012345.6", confidence: 0.91, boundingBox: CGRect(x: 0.3, y: 0.55, width: 0.4, height: 0.08))
                ]
            },
            barcodes: { _ in [] },
            rectangles: { _ in [] },
            readDisplay: { _, _, _, _ in nil },
            readRegister: { _, _ in nil }
        )
    }

    extension PhotoScanClient {
        /// Walks the two demo photos and reports two new candidates; a re-match finds nothing, a
        /// re-read changes nothing, and every picked photo becomes one.
        public static let demo = Self(
            scan: {
                AsyncThrowingStream { continuation in
                    continuation.yield(.progress(PhotoScanProgress(processed: 1, total: 2)))
                    continuation.yield(.progress(PhotoScanProgress(processed: 2, total: 2)))
                    continuation.yield(.finished(PhotoScanSummary(scannedPhotos: 2, newCandidates: 2)))
                    continuation.finish()
                }
            },
            // The demo photos are never cached, so nothing waits for a new reference photo.
            rematch: { _ in PhotoScanSummary(scannedPhotos: 0, newCandidates: 0) },
            scanPhotos: { localIdentifiers, _ in
                AsyncThrowingStream { continuation in
                    continuation.yield(.progress(PhotoScanProgress(processed: localIdentifiers.count, total: localIdentifiers.count)))
                    let summary = PhotoScanSummary(scannedPhotos: localIdentifiers.count, newCandidates: localIdentifiers.count)
                    continuation.yield(.finished(summary))
                    continuation.finish()
                }
            },
            // The demo recognizer reads the same text every time, so a value never changes.
            reread: { _, _ in PhotoRereadSummary(examined: 0, changed: 0, failed: 0) }
        )
    }
#endif
