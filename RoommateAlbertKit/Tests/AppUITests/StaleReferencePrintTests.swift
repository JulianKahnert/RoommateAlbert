@testable import AppUI
import CoreGraphics
import Dependencies
import Foundation
import ImageIO
import Models
import SQLiteData
import Testing

extension AppUISuite {
    @Suite struct StaleReferencePrintTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aStalePrintIsRecomputedFromTheStoredImageAtThePrintSize() async throws {
            let image = try ReferenceImageTests.jpeg(width: 1_024, height: 768)
            try await database.write { db in
                try db.seed {
                    MeterReference(id: UUID(-10), deviceID: UUID(-2), image: image, featurePrint: Data("old".utf8), visionRevision: MeterReference.staleRevision)
                    MeterReference(id: UUID(-11), deviceID: UUID(-2), image: image, featurePrint: Data("current".utf8), visionRevision: 2)
                }
            }
            let printedWidths = LockIsolated<[Int]>([])
            var recognizer = MeterRecognizer()
            recognizer.featurePrint = { image in
                let source = try #require(CGImageSourceCreateWithData(image as CFData, nil))
                let width = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)).width
                printedWidths.withValue { $0.append(width) }
                return FeaturePrint(data: Data("fresh".utf8), revision: 2)
            }

            let refreshed = await ReferenceImage.refreshStalePrints(in: database, recognizer: recognizer)

            #expect(refreshed == [UUID(-10)])
            #expect(printedWidths.value == [PhotoScan.Configuration.calibrated.featurePrintPixelSize])
            let references = try await database.read { db in
                try MeterReference.where { $0.id.in([UUID(-10), UUID(-11)]) }.order(by: \.featurePrint).fetchAll(db)
            }
            #expect(references.map(\.featurePrint) == [Data("current".utf8), Data("fresh".utf8)])
            #expect(references.map(\.visionRevision) == [2, 2])
        }

        @Test func aPrintThatFailsStaysStaleForTheNextLaunch() async throws {
            try await database.write { db in
                try db.seed {
                    MeterReference(id: UUID(-10), deviceID: UUID(-2), image: Data("no image".utf8), featurePrint: Data(), visionRevision: MeterReference.staleRevision)
                }
            }

            let refreshed = await ReferenceImage.refreshStalePrints(in: database, recognizer: MeterRecognizer())

            #expect(refreshed.isEmpty)
            let revision = try await database.read { db in try MeterReference.find(UUID(-10)).select(\.visionRevision).fetchOne(db) }
            #expect(revision == MeterReference.staleRevision)
        }
    }
}
