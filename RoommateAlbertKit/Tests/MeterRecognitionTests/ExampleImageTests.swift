import Dependencies
import Foundation
import MeterRecognition
import Models
import SQLiteData
import Testing

/// Checks on the real example photos that need no labels: they run whenever the folder is set.
@Suite(.enabled(if: ExampleImages.isAvailable, "Set ROOMMATE_EXAMPLE_IMAGES to the folder of example meter photos"))
struct ExampleImageTests {
    @Test func labelsCSVParses() throws {
        _ = try ExampleImages.labels.get()
    }

    @Test func theSamePhotoPrintedTwiceHasDistanceZero() async throws {
        try await ExampleImages.withLivePorts {
            @Dependency(PhotoLibraryClient.self) var photoLibrary
            @Dependency(MeterRecognizer.self) var recognizer
            let size = PhotoScan.Configuration.calibrated.featurePrintPixelSize
            for asset in try await photoLibrary.assets(since: nil).prefix(3) {
                let first = try await recognizer.featurePrint(image: photoLibrary.image(localIdentifier: asset.localIdentifier, maxPixelSize: size))
                let second = try await recognizer.featurePrint(image: photoLibrary.image(localIdentifier: asset.localIdentifier, maxPixelSize: size))

                #expect(try await recognizer.distance(lhs: first, rhs: second) == 0, "\(asset.localIdentifier)")
            }
        }
    }

    @Test func printsOfDifferentRevisionsAreNeverCompared() async throws {
        try await ExampleImages.withLivePorts {
            @Dependency(PhotoLibraryClient.self) var photoLibrary
            @Dependency(MeterRecognizer.self) var recognizer
            let asset = try #require(try await photoLibrary.assets(since: nil).first)
            let image = try await photoLibrary.image(localIdentifier: asset.localIdentifier, maxPixelSize: PhotoScan.Configuration.calibrated.featurePrintPixelSize)
            let current = try await recognizer.featurePrint(image: image)

            await #expect(throws: FeaturePrintRevisionMismatch.self) {
                try await recognizer.distance(lhs: current, rhs: FeaturePrint(data: current.data, revision: current.revision - 1))
            }
        }
    }
}

/// The whole pipeline over the example folder: `.folder`, `.vision` and a fresh database, one
/// reference per labeled serial. Needs rows with a serial in labels.csv.
@Suite(.enabled(if: ExampleImages.hasMeterLabels, "Needs rows with a serial in labels.csv of ROOMMATE_EXAMPLE_IMAGES"))
struct ExamplePipelineTests {
    @Test func noPhotoIsProposedForAnotherMetersDevice() async throws {
        let scan = try await ExampleScan.enrolledAsLabeled.value
        let serials = Dictionary(uniqueKeysWithValues: scan.devices.map { ($0.id, SerialNumber.normalized($0.serialNumber ?? "")) })
        let expected = Dictionary(
            ExampleImages.meterLabels.compactMap { label in label.serial.map { ("folder:" + label.file, SerialNumber.normalized($0)) } },
            uniquingKeysWith: { first, _ in first }
        )
        // Only photos with a labeled serial can be judged.
        let wrong = scan.candidates.filter { candidate in
            guard candidate.tier == .certain, let expectedSerial = expected[candidate.photoCloudIdentifier] else { return false }
            return candidate.deviceID.flatMap { serials[$0] } != expectedSerial
        }

        #expect(!scan.references.isEmpty)
        #expect(scan.finished)
        // ADR-004: a wrong certain candidate is the one error the design cannot absorb.
        #expect(wrong.map(\.photoCloudIdentifier).isEmpty)
    }

    @Test func noPhotoAsksAboutANewMeterWhileEveryMeterIsEnrolled() async throws {
        let scan = try await ExampleScan.enrolledAsLabeled.value

        #expect(!scan.candidates.isEmpty)
        // ADR-004: the question stays the exception, or it trains the user to tap it away.
        #expect(scan.candidates.filter { $0.tier == .newDevice }.map(\.photoCloudIdentifier).isEmpty)
    }

    @Test(.enabled(if: !ExampleScan.inventedSerials.isEmpty, "Set ROOMMATE_SWAPPED_SERIALS to the real gas and electricity serials, comma-separated"))
    func aMeterEnrolledWithAnotherNumberAsksAboutTheOneItsPhotosShow() async throws {
        let scan = try await ExampleScan.swapped.value
        let realSerials = Dictionary(
            ExampleImages.meterLabels.compactMap { label in label.serial.map { ("folder:" + label.file, SerialNumber.normalized($0)) } },
            uniquingKeysWith: { first, _ in first }
        )

        for (real, invented) in ExampleScan.inventedSerials {
            let device = try #require(scan.devices.first { $0.serialNumber == invented })
            let candidates = scan.candidates.filter { realSerials[$0.photoCloudIdentifier] == real }
            let notAsked = candidates.filter { candidate in
                candidate.tier != .newDevice || candidate.deviceID != device.id || candidate.readSerialNumber != real
            }

            #expect(!candidates.isEmpty, "\(real)")
            // Every photo of these meters shows its number, by barcode or in print.
            #expect(notAsked.map(\.photoCloudIdentifier).isEmpty, "\(real)")
        }
        let swappedSerials = Set(ExampleScan.inventedSerials.keys)
        let others = scan.candidates.filter { candidate in
            guard let real = realSerials[candidate.photoCloudIdentifier] else { return true }
            return !swappedSerials.contains(real)
        }
        #expect(!others.isEmpty)
        #expect(others.filter { $0.tier == .newDevice }.map(\.photoCloudIdentifier).isEmpty)
    }
}

/// What one pass of the pipeline over the example folder left, scanned once per test run.
struct ExampleScan: Sendable {
    var candidates: [PhotoCandidate]
    var devices: [MeterDevice]
    var references: [String]
    var finished: Bool

    /// Every labeled meter enrolled with its labeled serial.
    static let enrolledAsLabeled = Task { try await scan(enrolling: ExampleImages.meterLabels) }

    /// A swap nobody recorded, simulated: two meters enrolled with an invented serial of their
    /// serial's shape, the gas meter's identified by barcode, the electricity meter's in print.
    static let swapped = Task {
        try await scan(enrolling: ExampleImages.meterLabels.map { label in
            var label = label
            label.serial = label.serial.map { inventedSerials[SerialNumber.normalized($0)] ?? $0 }
            return label
        })
    }

    /// Real serial to invented one, each far beyond the OCR tolerance of the other. The real serials
    /// are private and not in this repo: `ROOMMATE_SWAPPED_SERIALS` names them as `gas,electricity`
    /// (the 8-digit gas serial, the electricity serial printed on the meter); without it the swap test is skipped.
    static var inventedSerials: [String: String] {
        let real = (ProcessInfo.processInfo.environment["ROOMMATE_SWAPPED_SERIALS"] ?? "")
            .split(separator: ",").map { SerialNumber.normalized(String($0)) }
        guard real.count == 2 else { return [:] }
        return [real[0]: "98765432", real[1]: "5XYZ1234567890"]
    }

    private static func scan(enrolling labels: [GroundTruthLabel]) async throws -> Self {
        try await ExampleImages.withLivePorts {
            @Dependency(\.defaultDatabase) var database
            let references = try await PhotoMatchingMeasurement().enroll(labels)
            var finished = false
            for try await event in PhotoScan().run() {
                if case .finished = event {
                    finished = true
                }
            }
            // As the app does after every search: a candidate the numbers settle moves to its device.
            _ = try await database.write { db in try DeviceSwap.reconcile(db) }
            let (candidates, devices) = try await database.read { db in
                (try PhotoCandidate.all.fetchAll(db), try MeterDevice.all.fetchAll(db))
            }
            return Self(candidates: candidates, devices: devices, references: references, finished: finished)
        }
    }
}
