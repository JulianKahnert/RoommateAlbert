import Dependencies
import Foundation
import Logging
import Models
import SQLiteData

private let logger = Logger(label: "Inbox")

/// A candidate the user confirmed: the readings it becomes, the photo each of them keeps, and
/// one more reference image of its device, so matching grows robust to light and angle (ADR-004).
public struct CandidateConfirmation: Equatable, Sendable {
    /// As the scan proposed it: its values' boxes go with the reading photos unless the user
    /// corrected them, and its device's geometry only with readings the user left on that device.
    public var candidate: PhotoCandidate
    /// The device the user confirmed, which gets the photo as a reference.
    public var deviceID: MeterDevice.ID
    public var readings: [Reading]
    public var referenceID: MeterReference.ID

    /// Writes the readings and marks the candidate confirmed, in one transaction.
    func save() async throws {
        @Dependency(\.defaultDatabase) var database
        try await database.write { [candidate, readings] db in
            if !readings.isEmpty {
                try Reading.insert { readings }.execute(db)
            }
            try PhotoCandidate.confirm(candidate.id, db)
        }
    }

    /// Stores the photo, scaled down to ``ReadingPhoto/maxPixelSize``, once with every reading, and
    /// moves each value the user corrected to the line that shows it (``CorrectedValues``).
    ///
    /// Separate from ``save()``: the readings count even when the photo cannot be loaded.
    func addReadingPhotos() async throws {
        @Dependency(\.defaultDatabase) var database
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        @Dependency(MeterRecognizer.self) var recognizer
        @Dependency(\.uuid) var uuid
        guard !readings.isEmpty, let localIdentifier = try await photoLibrary.localIdentifier(candidate.photoCloudIdentifier) else { return }
        let image = try await photoLibrary.image(localIdentifier, ReadingPhoto.maxPixelSize)
        let scales = try await database.read { db in try DisplayScales.fetch(db) }
        let readValues = candidate.readValues
        var values = readValues
        do {
            values = try await CorrectedValues.relocate(readValues, for: readings, scales: scales, image: image, database: database, recognizer: recognizer)
        } catch {
            // The photo still counts: a corrected value without its line keeps the whole photo in view.
            logger.error("Locating a corrected value in its photo failed", error: error)
        }
        let photos = readings.map { reading in
            ReadingPhoto(
                id: uuid(),
                readingID: reading.id,
                image: image,
                boundingBox: values.boundingBox(for: reading, scales: scales),
                geometry: values.geometry(for: reading, candidateDevice: candidate.deviceID, scales: scales)
            )
        }
        try await database.write { [candidate, values, readValues] db in
            if values != readValues {
                try PhotoCandidate.find(candidate.id).update { $0.readValues = #bind(values) }.execute(db)
            }
            try ReadingPhoto.insert { photos }.execute(db)
        }
    }

    /// Stores the photo, scaled down, with its feature print as a reference of the device.
    ///
    /// Separate from ``save()``: the readings count even when the photo cannot be loaded.
    func addReference() async throws {
        @Dependency(\.defaultDatabase) var database
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        @Dependency(MeterRecognizer.self) var recognizer
        guard let localIdentifier = try await photoLibrary.localIdentifier(candidate.photoCloudIdentifier) else { return }
        let image = try await photoLibrary.image(localIdentifier, 1_024)
        // Printed like the scan prints photos: from the library's image at the scan's print size.
        let featurePrint = try await recognizer.featurePrint(
            photoLibrary.image(localIdentifier, PhotoScan.Configuration.calibrated.featurePrintPixelSize)
        )
        let reference = MeterReference(
            id: referenceID,
            deviceID: deviceID,
            image: image,
            featurePrint: featurePrint.data,
            visionRevision: featurePrint.revision,
            // A swap moves a reference by this date to the right device.
            capturedAt: candidate.capturedAt
        )
        try await database.write { db in
            try MeterReference.insert { reference }.execute(db)
        }
    }
}
