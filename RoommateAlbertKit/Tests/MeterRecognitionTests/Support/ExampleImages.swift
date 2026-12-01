import Dependencies
import Foundation
import MeterRecognition
import Models
import PhotoLibrary

/// The folder of real meter photos in `ROOMMATE_EXAMPLE_IMAGES` and its `labels.csv`.
///
/// The photos never enter the repo, so without the variable every test that needs them is skipped
/// and CI stays green.
enum ExampleImages {
    static let folder: URL? = {
        guard
            let path = ProcessInfo.processInfo.environment["ROOMMATE_EXAMPLE_IMAGES"], !path.isEmpty,
            FileManager.default.fileExists(atPath: path)
        else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }()

    static var isAvailable: Bool { folder != nil }

    /// The rows of `labels.csv`: empty without the folder or the file, a failure if it does not parse.
    static let labels: Result<[GroundTruthLabel], any Error> = Result {
        guard let file = folder?.appending(path: "labels.csv"), let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
            return []
        }
        return try GroundTruthLabel.parse(data)
    }

    /// Rows with a serial; the label-dependent metrics count only these.
    static var meterLabels: [GroundTruthLabel] {
        guard case let .success(labels) = labels else { return [] }
        return labels.filter { $0.serial != nil }
    }

    static var hasMeterLabels: Bool { !meterLabels.isEmpty }

    /// Runs `operation` with the folder as photo library and live Vision, as the CLI does.
    static func withLivePorts<T>(_ operation: () async throws -> T) async throws -> T {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        return try await withDependencies {
            $0[PhotoLibraryClient.self] = .folder(folder)
            $0[MeterRecognizer.self] = .vision
            $0.continuousClock = ContinuousClock()
            $0.uuid = .incrementing
            try $0.bootstrapDatabase(at: ":memory:")
        } operation: {
            try await operation()
        }
    }
}

/// Every stage's outcome per labeled photo, measured once per test run and shared by the samples.
actor ExampleOutcomes {
    static let shared = ExampleOutcomes()

    private var measurement: Task<[String: PhotoOutcome], any Error>?

    func outcome(for file: String) async throws -> PhotoOutcome? {
        // Installed before the first suspension, so concurrent samples share one measurement.
        let task = measurement ?? Task { try await Self.measure() }
        measurement = task
        return try await task.value[file]
    }

    private static func measure() async throws -> [String: PhotoOutcome] {
        try await ExampleImages.withLivePorts {
            let measurement = PhotoMatchingMeasurement()
            let photos = try await measurement.observe(ExampleImages.meterLabels)
            let pairs = try await measurement.pairs(photos)
            let labels = try ExampleImages.labels.get()
            let outcomes = try await measurement.outcomes(photos, pairs: pairs, labels: labels)
            return Dictionary(outcomes.map { ($0.file, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
}
