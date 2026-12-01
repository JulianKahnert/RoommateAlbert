import CoreGraphics
import CustomDump
import Dependencies
import Foundation
@testable import Models
import SQLiteData
import Testing
import TestSupport

extension BaseSuite {
    /// "Return to Review": a confirmed photo goes back to the review, for another meter perhaps.
    @Suite struct ScanReturnToReviewTests {
        @Dependency(\.defaultDatabase) var database

        init() throws {
            @Dependency(\.defaultDatabase) var database
            try database.write { db in
                try db.seed {
                    Meter(id: UUID(-1), name: "Electricity", kind: .electricity)
                    MeterDevice(id: UUID(-1), meterID: UUID(-1), serialNumber: "E-1", integerDigits: 6, fractionDigits: 1, installedAt: .utc(2025, 1, 1))
                    Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)
                    Register(id: UUID(-2), meterID: UUID(-1), name: "NT", unit: .wattHour)
                    MeterReference(id: UUID(-1), deviceID: UUID(-1), image: Data(), featurePrint: Data(), visionRevision: 2, capturedAt: .utc(2025, 1, 1))
                    Reading(id: UUID(-1), registerID: UUID(-1), deviceID: UUID(-1), value: 1_000_000, readAt: .utc(2025, 1, 1), source: .manual)
                    // One photo, both registers.
                    Reading(id: UUID(-2), registerID: UUID(-1), deviceID: UUID(-1), value: 1_300_000, readAt: .utc(2025, 3, 1), source: .photo, photoCloudIdentifier: "cloud/IMG_1")
                    Reading(id: UUID(-3), registerID: UUID(-2), deviceID: UUID(-1), value: 620_000, readAt: .utc(2025, 3, 1), source: .photo, photoCloudIdentifier: "cloud/IMG_1")
                    ReadingPhoto(id: UUID(-1), readingID: UUID(-2), image: Data([1]), boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06))
                    ReadingPhoto(id: UUID(-2), readingID: UUID(-3), image: Data([1]))
                    // What its confirmation added.
                    MeterReference(id: UUID(-2), deviceID: UUID(-1), image: Data(), featurePrint: Data(), visionRevision: 2, capturedAt: .utc(2025, 3, 1))
                }
            }
        }

        @Test func aConfirmedPhotoComesBackOpenWithoutItsReadingsOrMarker() async throws {
            let marker = try #require(SearchedPhoto.id(for: "cloud/IMG_1"))
            try await database.write { db in
                try db.seed {
                    PhotoCandidate(id: UUID(-1), photoCloudIdentifier: "cloud/IMG_1", capturedAt: .utc(2025, 3, 1), deviceID: UUID(-1), distance: 0.2, readSerialNumber: "E-1", tier: .probable, state: .confirmed)
                    SearchedPhoto(id: marker, photoCloudIdentifier: "cloud/IMG_1")
                }
            }

            try await database.write { db in try PhotoCandidate.returnToReview("cloud/IMG_1", uuid: .incrementing, db) }

            let (readings, photos, markers, candidates) = try await database.read { db in
                try (Reading.select(\.id).fetchAll(db), ReadingPhoto.fetchCount(db), SearchedPhoto.fetchCount(db), PhotoCandidate.fetchAll(db))
            }
            #expect(readings == [UUID(-1)])
            #expect(photos == 0)
            #expect(markers == 0)
            expectNoDifference(candidates, [
                PhotoCandidate(
                    id: UUID(-1),
                    photoCloudIdentifier: "cloud/IMG_1",
                    capturedAt: .utc(2025, 3, 1),
                    deviceID: UUID(-1),
                    distance: 0.2,
                    readSerialNumber: "E-1",
                    readValues: [
                        PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_300_000, boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06)),
                        PhotoCandidate.ReadValue(registerID: UUID(-2), value: 620_000)
                    ],
                    tier: .certain,
                    state: .open
                )
            ])
        }

        @Test func thePhotoLeavesTheReferencesOfItsDeviceButTheOneItsConfirmationAdded() async throws {
            try await database.write { db in try PhotoCandidate.returnToReview("cloud/IMG_1", uuid: .incrementing, db) }

            #expect(try await database.read { db in try MeterReference.select(\.id).fetchAll(db) } == [UUID(-1)])
        }

        @Test func aPhotoAlsoPickedAsTheDevicesReferenceKeepsThatOne() async throws {
            // Both images show the same photo, so either can stay.
            try await database.write { db in
                try db.seed {
                    MeterReference(id: UUID(-3), deviceID: UUID(-1), image: Data(), featurePrint: Data(), visionRevision: 2, capturedAt: .utc(2025, 3, 1))
                }
            }

            try await database.write { db in try PhotoCandidate.returnToReview("cloud/IMG_1", uuid: .incrementing, db) }

            #expect(try await database.read { db in try MeterReference.where { $0.capturedAt.eq(Date.utc(2025, 3, 1)) }.fetchCount(db) } == 1)
        }

        @Test func aPhotoConfirmedOnAnotherDeviceComesBackAsASuggestionOfItsReadings() async throws {
            // Suggestions stay on the device that found them, so this one has none for the photo.
            try await database.write { db in try PhotoCandidate.returnToReview("cloud/IMG_1", uuid: .incrementing, db) }

            let candidates = try await database.read { db in try PhotoCandidate.fetchAll(db) }
            expectNoDifference(candidates, [
                PhotoCandidate(
                    id: UUID(0),
                    photoCloudIdentifier: "cloud/IMG_1",
                    capturedAt: .utc(2025, 3, 1),
                    deviceID: UUID(-1),
                    readValues: [
                        PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_300_000, boundingBox: CGRect(x: 0.3, y: 0.4, width: 0.25, height: 0.06)),
                        PhotoCandidate.ReadValue(registerID: UUID(-2), value: 620_000)
                    ],
                    tier: .certain,
                    state: .open
                )
            ])
        }
    }
}
