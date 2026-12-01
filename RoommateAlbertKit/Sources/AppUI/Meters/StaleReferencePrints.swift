import Foundation
import Logging
import Models
import SQLiteData

private let logger = Logger(label: "ReferencePrints")

extension ReferenceImage {
    /// Recomputes the prints marked ``MeterReference/staleRevision`` from their stored images.
    ///
    /// Returns the references it updated. One that fails stays stale, and the next launch tries again.
    static func refreshStalePrints(in database: any DatabaseWriter, recognizer: MeterRecognizer) async -> Set<MeterReference.ID> {
        let stale: [(MeterReference.ID, Data)]
        do {
            stale = try await database.read { db in
                try MeterReference
                    .where { $0.visionRevision.eq(MeterReference.staleRevision) }
                    .select { ($0.id, $0.image) }
                    .fetchAll(db)
            }
        } catch {
            logger.error("Reading stale reference prints failed", error: error)
            return []
        }
        var refreshed: Set<MeterReference.ID> = []
        for (id, image) in stale {
            do {
                let featurePrint = try await recognizer.featurePrint(featurePrintImage(image))
                try await database.write { db in
                    try MeterReference.find(id).update {
                        $0.featurePrint = featurePrint.data
                        $0.visionRevision = featurePrint.revision
                    }
                    .execute(db)
                }
                refreshed.insert(id)
            } catch {
                logger.error("Recomputing a reference print failed", error: error)
            }
        }
        return refreshed
    }
}
