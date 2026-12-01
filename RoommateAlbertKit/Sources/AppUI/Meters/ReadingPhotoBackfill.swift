import Dependencies
import Foundation
import Logging
import Models
import SQLiteData

/// Where ``ReadingPhotoBackfill`` logs; a test binds a logger that records.
enum ReadingPhotoBackfillLog {
    @TaskLocal static var logger = Logger(label: "ReadingPhotos")
}

/// Gives readings confirmed before photos were stored with them their photo from the library.
enum ReadingPhotoBackfill {
    /// Gives each reading photo without geometry its confirmed candidate's, under the rule of
    /// `geometry(for:candidateDevice:)`, and returns how many it wrote.
    ///
    /// For photos stored before they kept a geometry: written once, they sync and teach the display's
    /// spot to every device. Reads no photo, so it runs without library access, and synchronously,
    /// so `AppFeature` takes its baseline of the learned spots after it.
    static func copyCandidateGeometries(in database: any DatabaseWriter) -> Int {
        do {
            // Read first: on most launches there is nothing to copy, and no write needs to wait.
            let copies = try database.read { db in
                let photos = try ReadingPhoto
                    .where { $0.geometry.is(nil) }
                    .join(Reading.where { $0.photoCloudIdentifier.isNot(nil) }) { $0.readingID.eq($1.id) }
                    .select { ($0.id, $1) }
                    .fetchAll(db)
                guard !photos.isEmpty else { return [(ReadingPhoto.ID, PhotoCandidate.ReadingGeometry)]() }
                let scales = try DisplayScales.fetch(db)
                let candidates = Dictionary(
                    try PhotoCandidate
                        .where { $0.state.eq(PhotoCandidate.State.confirmed) && $0.photoCloudIdentifier.in(photos.compactMap(\.1.photoCloudIdentifier)) }
                        .fetchAll(db)
                        .map { ($0.photoCloudIdentifier, $0) }
                ) { first, _ in first }
                return photos.compactMap { photoID, reading in
                    reading.photoCloudIdentifier
                        .flatMap { candidates[$0] }
                        .flatMap { $0.readValues.geometry(for: reading, candidateDevice: $0.deviceID, scales: scales) }
                        .map { (photoID, $0) }
                }
            }
            guard !copies.isEmpty else { return 0 }
            try database.write { db in
                for (photoID, geometry) in copies {
                    // Only where still none: a confirmation may have stored its own geometry meanwhile.
                    try ReadingPhoto.find(photoID).where { $0.geometry.is(nil) }.update { $0.geometry = #bind(geometry) }.execute(db)
                }
            }
            return copies.count
        } catch {
            ReadingPhotoBackfillLog.logger.error("Copying the display geometry into reading photos failed", error: error)
            return 0
        }
    }

    /// Stores the photo of every reading that has a `photoCloudIdentifier` but no ``ReadingPhoto``,
    /// loading each photo once for all its readings, and returns the readings it stored one for.
    ///
    /// Runs only with access already granted, so a launch never shows the permission prompt. A photo
    /// that fails is logged and tried again on the next launch. Values the user corrected before
    /// they were located are moved to their line first (``CorrectedValues/repair(in:photoLibrary:recognizer:)``).
    static func run(in database: any DatabaseWriter, photoLibrary: PhotoLibraryClient, recognizer: MeterRecognizer, uuid: UUIDGenerator) async -> Set<Reading.ID> {
        let logger = ReadingPhotoBackfillLog.logger
        do {
            let authorization = try await photoLibrary.authorizationStatus()
            guard authorization == .authorized || authorization == .limited else { return [] }
        } catch {
            logger.error("Reading the photo library authorization failed", error: error)
            return []
        }
        // First, so the photos stored below get the boxes of corrected values.
        _ = await CorrectedValues.repair(in: database, photoLibrary: photoLibrary, recognizer: recognizer)
        let missing: [String: [Reading]]
        let candidates: [String: PhotoCandidate]
        let scales: DisplayScales
        do {
            (missing, candidates, scales) = try await database.read { db in
                let readings = try Reading
                    .where { $0.photoCloudIdentifier.isNot(nil) && !$0.id.in(ReadingPhoto.select(\.readingID)) }
                    .order(by: \.id)
                    .fetchAll(db)
                let missing = Dictionary(grouping: readings) { $0.photoCloudIdentifier ?? "" }
                let candidates = try PhotoCandidate
                    .where { $0.state.eq(PhotoCandidate.State.confirmed) && $0.photoCloudIdentifier.in(missing.keys) }
                    .fetchAll(db)
                return (missing, Dictionary(candidates.map { ($0.photoCloudIdentifier, $0) }) { first, _ in first }, try DisplayScales.fetch(db))
            }
        } catch {
            logger.error("Finding readings without their photo failed", error: error)
            return []
        }

        guard !missing.isEmpty else { return [] }
        var stored: Set<Reading.ID> = []
        var storedPhotos = 0
        var notInLibrary = 0
        var failed = 0
        // Sorted, so the photos are stored in the same order on every run.
        for (cloudIdentifier, readings) in missing.sorted(by: { $0.key < $1.key }) {
            do {
                guard let localIdentifier = try await photoLibrary.localIdentifier(cloudIdentifier) else {
                    // Debug: these photos come back on every launch, and info reaches the Diagnostics file.
                    logger.debug(
                        "A reading's photo is not in this library",
                        metadata: ["cloudIdentifier": "\(cloudIdentifier)", "readings": "\(readings.count)"]
                    )
                    notInLibrary += 1
                    continue
                }
                let image = try await photoLibrary.image(localIdentifier, ReadingPhoto.maxPixelSize)
                let candidate = candidates[cloudIdentifier]
                let values = candidate?.readValues ?? []
                let photos = readings.map { reading in
                    ReadingPhoto(
                        id: uuid(),
                        readingID: reading.id,
                        image: image,
                        boundingBox: values.boundingBox(for: reading, scales: scales),
                        geometry: values.geometry(for: reading, candidateDevice: candidate?.deviceID, scales: scales)
                    )
                }
                try await database.write { db in
                    try ReadingPhoto.insert { photos }.execute(db)
                }
                stored.formUnion(readings.map(\.id))
                storedPhotos += 1
            } catch {
                logger.error("Storing a reading's photo from the library failed", error: error, metadata: ["cloudIdentifier": "\(cloudIdentifier)"])
                failed += 1
            }
        }
        logger.info(
            "Stored the photos of readings from the library",
            metadata: ["stored": "\(storedPhotos)", "notInLibrary": "\(notInLibrary)", "failed": "\(failed)"]
        )
        return stored
    }
}
