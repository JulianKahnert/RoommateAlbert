import Dependencies
import Foundation
import SQLiteData

extension PhotoScan {
    /// Examines again the photos an earlier pass cached without a candidate, now that `referenceIDs` exist.
    ///
    /// Compares the cached feature prints with the new references' prints without loading a photo.
    /// Only a photo within ``Configuration/candidateThreshold`` of one of them runs through the
    /// examination of ``run()``, so its candidate looks exactly like one from a pass. A photo that
    /// already has a candidate, in any state, or a reading stays untouched: a dismissed photo stays
    /// dismissed. Cached prints of another Vision revision are skipped.
    public func rematch(against referenceIDs: Set<MeterReference.ID>) async throws -> PhotoScanSummary {
        @Dependency(\.defaultDatabase) var database
        @Dependency(MeterRecognizer.self) var recognizer
        @Dependency(PhotoLibraryClient.self) var photoLibrary

        let input = try await database.read { db in try RematchInput(db, referenceIDs: referenceIDs) }

        var nearby: [String] = []
        for (localIdentifier, print) in input.cachedPrints {
            for reference in input.newPrints where reference.revision == print.revision {
                if try await recognizer.distance(lhs: print, rhs: reference) <= configuration.candidateThreshold {
                    nearby.append(localIdentifier)
                    break
                }
            }
        }
        // Candidates and readings know a photo by its cloud identifier, the cache by its local one.
        var unused: Set<String> = []
        for localIdentifier in nearby {
            guard
                let cloudIdentifier = try await photoLibrary.cloudIdentifier(localIdentifier: localIdentifier),
                !input.photosInUse.contains(cloudIdentifier)
            else { continue }
            unused.insert(localIdentifier)
        }
        var summary = PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
        guard !unused.isEmpty else {
            try await remember(referenceIDs, in: database)
            return summary
        }

        // The cache keeps no capture date; the library's metadata has it, without loading an image.
        for photo in try await photoLibrary.assets(since: nil) where unused.contains(photo.localIdentifier) {
            switch try await attempt(photo, in: input.catalog) {
            case let .examined(examination):
                summary.scannedPhotos += 1
                if try await record(examination) {
                    summary.newCandidates += 1
                }

            case let .withoutCaptureDate(examination):
                summary.scannedPhotos += 1
                summary.photosWithoutCaptureDate += 1
                _ = try await record(examination)

            case .waiting:
                break

            case .failed:
                summary.failedPhotos += 1
            }
        }
        try await remember(referenceIDs, in: database)
        return summary
    }

    // Only after the whole run: a re-match that throws is started again at the next launch.
    private func remember(_ referenceIDs: Set<MeterReference.ID>, in database: any DatabaseWriter) async throws {
        try await database.write { db in
            // A reference deleted meanwhile has no row left to point to.
            let existing = try MeterReference.where { $0.id.in(referenceIDs) }.select(\.id).fetchAll(db)
            // An empty update is `ON CONFLICT DO NOTHING`: a reference matched before stays as it is.
            try MatchedReference.insert { existing.map(MatchedReference.init) } onConflictDoUpdate: { _, _ in }.execute(db)
        }
    }
}

/// What a re-match reads up front: the pass's catalog, the prints to compare, the photos in use.
private struct RematchInput: Sendable {
    var catalog: Catalog
    var newPrints: [FeaturePrint]
    var cachedPrints: [(localIdentifier: String, print: FeaturePrint)]
    /// Cloud identifiers of the photos that already have a candidate or a reading.
    var photosInUse: Set<String>

    init(_ db: Database, referenceIDs: Set<MeterReference.ID>) throws {
        catalog = try Catalog(db)
        newPrints = try MeterReference
            .where { $0.id.in(referenceIDs) }
            .select { ($0.featurePrint, $0.visionRevision) }
            .fetchAll(db)
            .map { FeaturePrint(data: $0, revision: $1) }
        let cached = try ScannedAsset
            .select { ($0.localIdentifier, $0.featurePrint, $0.visionRevision) }
            .fetchAll(db)
        cachedPrints = cached.compactMap { localIdentifier, data, revision in
            guard let data, let revision else { return nil }
            return (localIdentifier, FeaturePrint(data: data, revision: revision))
        }
        let candidatePhotos = try PhotoCandidate.select(\.photoCloudIdentifier).fetchAll(db)
        let readingPhotos = try Reading.select(\.photoCloudIdentifier).fetchAll(db)
        photosInUse = Set(candidatePhotos + readingPhotos.compactMap(\.self))
    }
}
