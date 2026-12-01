import ArgumentParser
import Dependencies
import Foundation
import Models
import SQLiteData

/// Runs the photo pipeline over a folder, as the app does over the photo library, and lists the
/// candidates in the database afterwards. Output goes to standard output: it is the result.
struct ScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scan",
        abstract: "Scan a folder of photos and write photo candidates to the database."
    )

    @OptionGroup var options: DatabaseOptions

    @Option(help: "Folder with the photos to scan.", transform: { URL(filePath: $0) })
    var images: URL

    @Option(help: "labels.csv: before scanning, set up one meter per labeled serial the database lacks, its earliest photo as reference.", transform: { URL(filePath: $0) })
    var enroll: URL?

    @Option(help: "Candidate threshold instead of the pipeline's calibrated value.")
    var threshold: Double?

    func run() async throws {
        try prepareLiveDependencies(database: options.database, photos: images)
        @Dependency(\.defaultDatabase) var database
        @Dependency(PhotoLibraryClient.self) var photoLibrary

        if let enroll {
            let labels = try GroundTruthLabel.parse(Data(contentsOf: enroll))
            let references = try await PhotoMatchingMeasurement().enroll(labels)
            print("Enrolled \(references.count) meters, references: \(references.isEmpty ? "none" : references.joined(separator: ", "))")
        }

        var configuration = PhotoScan.Configuration.calibrated
        if let threshold {
            configuration.candidateThreshold = threshold
        }
        for try await event in PhotoScan(configuration: configuration).run() {
            switch event {
            case let .progress(progress) where progress.processed % 25 == 0 || progress.processed == progress.total:
                print("Examined \(progress.processed) of \(progress.total) photos")

            case .progress:
                break

            case let .finished(summary):
                print("Scanned \(summary.scannedPhotos) photos, \(summary.newCandidates) new candidates for the review queue, \(summary.photosWithoutCaptureDate) without EXIF capture date, \(summary.failedPhotos) failed and left for the next scan")
            }
        }

        let (candidates, devices) = try await database.read { db in
            (try PhotoCandidate.order(by: \.capturedAt).fetchAll(db), try MeterDevice.all.fetchAll(db))
        }
        let serials = Dictionary(devices.map { ($0.id, $0.serialNumber ?? "no serial") }, uniquingKeysWith: { first, _ in first })
        print("")
        print("tier      photo                  captured    device          distance  read serial     values")
        for candidate in candidates {
            let photo = try await photoLibrary.localIdentifier(cloudIdentifier: candidate.photoCloudIdentifier) ?? candidate.photoCloudIdentifier
            let values = candidate.readValues.map { "\($0.value)\($0.obisCode.map { " (\($0))" } ?? "")" }.joined(separator: ", ")
            print([
                candidate.tier.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0),
                photo.padding(toLength: 22, withPad: " ", startingAt: 0),
                candidate.capturedAt.formatted(.iso8601.year().month().day()).padding(toLength: 11, withPad: " ", startingAt: 0),
                (candidate.deviceID.flatMap { serials[$0] } ?? "-").padding(toLength: 15, withPad: " ", startingAt: 0),
                (candidate.distance.map { $0.formatted(.number.precision(.fractionLength(3)).locale(Locale(identifier: "en_US_POSIX"))) } ?? "-").padding(toLength: 9, withPad: " ", startingAt: 0),
                (candidate.readSerialNumber ?? "-").padding(toLength: 15, withPad: " ", startingAt: 0),
                values.isEmpty ? "-" : values
            ].joined(separator: " "))
        }
    }
}
