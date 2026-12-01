import Dependencies
import Foundation
import Logging
import SQLiteData

extension PhotoScan {
    /// Reads the value again on the open suggestions of `deviceIDs`, now that their devices know more.
    ///
    /// A pass reads a photo once, with the display spot and history of that moment; the first
    /// search for a new meter knows neither. Each open `certain` or `probable` candidate of these
    /// devices, except `excludedIDs`, runs through the pass's value reading again with today's
    /// ``Catalog``. Device, tier, distance and serial stay; `readValues` is written only when it
    /// differs and the candidate's row is still the one that was read. A read that finds no value,
    /// or whose language model failed on the counter, keeps stored values, since they may be the
    /// model's; a candidate without values takes what it finds. A photo that cannot be found or
    /// read is counted in ``PhotoRereadSummary/failed`` and keeps its values. A `newDevice`
    /// candidate stays out: its device's history and display spot are the old device's, which the
    /// scan kept away from it; once the swap is recorded it is `certain` on the new device and read
    /// again then.
    public func reread(devices deviceIDs: Set<MeterDevice.ID>, excluding excludedIDs: Set<PhotoCandidate.ID>) async throws -> PhotoRereadSummary {
        @Dependency(\.defaultDatabase) var database
        let logger = PhotoScanLog.logger

        let (catalog, candidates) = try await database.read { db in
            let candidates = try PhotoCandidate.where { $0.state.eq(PhotoCandidate.State.open) }.fetchAll(db).filter { candidate in
                [.certain, .probable].contains(candidate.tier) && candidate.deviceID.map(deviceIDs.contains) == true && !excludedIDs.contains(candidate.id)
            }
            return (try Catalog(db), candidates)
        }
        logger.info("Re-reading open suggestions", metadata: ["devices": "\(deviceIDs.count)", "suggestions": "\(candidates.count)"])

        var summary = PhotoRereadSummary(examined: candidates.count, changed: 0, failed: 0)
        try await withThrowingTaskGroup(of: (PhotoCandidate, (readValues: [PhotoCandidate.ReadValue], modelFailed: Bool)?).self) { group in
            var pending = candidates.makeIterator()
            func addNext() {
                guard let candidate = pending.next() else { return }
                group.addTask { (candidate, try await attemptReread(candidate, in: catalog)) }
            }
            for _ in 0..<max(1, configuration.maximumConcurrentPhotos) {
                addNext()
            }
            while let (candidate, reading) = try await group.next() {
                if let reading {
                    let keepsStored = !candidate.readValues.isEmpty && (reading.modelFailed || reading.readValues.isEmpty)
                    if !keepsStored, reading.readValues != candidate.readValues, try await write(reading.readValues, over: candidate) {
                        summary.changed += 1
                    }
                } else {
                    summary.failed += 1
                }
                addNext()
            }
        }
        logger.info("Re-read open suggestions", metadata: ["examined": "\(summary.examined)", "changed": "\(summary.changed)", "failed": "\(summary.failed)"])
        return summary
    }

    /// A suggestion whose photo the library no longer resolves, or whose device is gone.
    private struct SuggestionPhotoNotFound: Error {}

    /// The candidate's values as a pass would read them now; `nil` when its photo failed.
    private func attemptReread(_ candidate: PhotoCandidate, in catalog: Catalog) async throws -> (readValues: [PhotoCandidate.ReadValue], modelFailed: Bool)? {
        @Dependency(PhotoLibraryClient.self) var photoLibrary
        @Dependency(MeterRecognizer.self) var recognizer

        do {
            guard
                let device = catalog.devices.first(where: { $0.id == candidate.deviceID }),
                let localIdentifier = try await photoLibrary.localIdentifier(cloudIdentifier: candidate.photoCloudIdentifier)
            else { throw SuggestionPhotoNotFound() }
            let image = try await photoLibrary.image(localIdentifier: localIdentifier, maxPixelSize: configuration.recognitionPixelSize)
            let texts = try await recognizer.text(image: image)
            let knownNumbers = catalog.devices(installedAt: candidate.capturedAt).flatMap(\.numbers)
            return try await readValues(on: image, texts: texts, of: device, at: candidate.capturedAt, knownNumbers: knownNumbers, catalog: catalog)
        } catch {
            try Task.checkCancellation()
            PhotoScanLog.logger.error("Skipped re-reading a suggestion", error: error)
            return nil
        }
    }

    // Only over the row as read: while its photo was read, the user may have confirmed or dismissed
    // it, or picked the photo again for another device.
    private func write(_ readValues: [PhotoCandidate.ReadValue], over snapshot: PhotoCandidate) async throws -> Bool {
        @Dependency(\.defaultDatabase) var database

        return try await database.write { db in
            guard try PhotoCandidate.find(snapshot.id).fetchOne(db) == snapshot else { return false }
            try PhotoCandidate.find(snapshot.id).update { $0.readValues = #bind(readValues) }.execute(db)
            return true
        }
    }
}
