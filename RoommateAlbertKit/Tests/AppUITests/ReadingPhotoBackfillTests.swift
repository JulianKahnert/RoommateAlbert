@testable import AppUI
import ComposableArchitecture
import CoreGraphics
import Dependencies
import Foundation
import InMemoryLogging
import Logging
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    @Suite struct ReadingPhotoBackfillTests {
        @Dependency(\.defaultDatabase) var database
        @Dependency(\.uuid) var uuid

        static let high = CGRect(x: 0.1, y: 0.6, width: 0.3, height: 0.05)
        static let low = CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.05)

        @Test func readingsWithoutPhotoGetItFromTheLibraryOncePerPhoto() async throws {
            try await seedPhotoReadings()
            let loaded = LockIsolated<[String]>([])
            var photoLibrary = Self.library
            photoLibrary.image = { localIdentifier, maxPixelSize in
                #expect(maxPixelSize == ReadingPhoto.maxPixelSize)
                loaded.withValue { $0.append(localIdentifier) }
                return Data(localIdentifier.utf8)
            }

            let stored = await ReadingPhotoBackfill.run(in: database, photoLibrary: photoLibrary, recognizer: MeterRecognizer(), uuid: uuid)

            #expect(stored == [UUID(-20), UUID(-21), UUID(-22)])
            #expect(loaded.value.sorted() == ["local/cloud-a", "local/cloud-b"])
            let photos = try await database.read { db in try ReadingPhoto.fetchAll(db) }
            let byReading = Dictionary(uniqueKeysWithValues: photos.map { ($0.readingID, $0) })
            #expect(byReading.count == 4)
            #expect(byReading[UUID(-20)]?.boundingBox == Self.high)
            #expect(byReading[UUID(-21)]?.boundingBox == Self.low)
            #expect(byReading[UUID(-20)]?.image == Data("local/cloud-a".utf8))
            // No confirmed candidate tells where the value stands.
            #expect(byReading[UUID(-22)]?.boundingBox == nil)
            #expect(byReading[UUID(-22)]?.image == Data("local/cloud-b".utf8))
            #expect(byReading[UUID(-24)]?.image == Data([1]))
        }

        @Test func withoutAccessNothingIsLoadedAndNobodyIsAsked() async throws {
            try await seedPhotoReadings()
            var photoLibrary = PhotoLibraryClient()
            photoLibrary.authorizationStatus = { .notDetermined }

            let stored = await ReadingPhotoBackfill.run(in: database, photoLibrary: photoLibrary, recognizer: MeterRecognizer(), uuid: uuid)

            #expect(stored.isEmpty)
            #expect(try await database.read { db in try ReadingPhoto.fetchCount(db) } == 1)
        }

        @Test func aPhotoThatFailsIsTriedAgainOnTheNextLaunch() async throws {
            try await seedPhotoReadings()
            var failing = Self.library
            failing.image = { localIdentifier, _ in
                guard localIdentifier == "local/cloud-a" else { return Data(localIdentifier.utf8) }
                throw CocoaError(.fileReadNoSuchFile)
            }

            let first = await ReadingPhotoBackfill.run(in: database, photoLibrary: failing, recognizer: MeterRecognizer(), uuid: uuid)
            let second = await ReadingPhotoBackfill.run(in: database, photoLibrary: Self.library, recognizer: MeterRecognizer(), uuid: uuid)

            #expect(first == [UUID(-22)])
            #expect(second == [UUID(-20), UUID(-21)])
        }

        @Test func onePhotoNotInTheLibraryIsNamedAndCountedOnce() async throws {
            try await seedPhotoReadings()

            let entries = await capturingBackfillLog {
                _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: Self.library, recognizer: MeterRecognizer(), uuid: uuid)
            }

            let gone = try #require(entries.first { $0.message == "A reading's photo is not in this library" })
            #expect(gone.level == .debug)
            #expect(gone.metadata["cloudIdentifier"] == "cloud-gone")
            #expect(gone.metadata["readings"] == "1")
            let summary = try #require(entries.first { $0.level == .info })
            #expect(summary.message == "Stored the photos of readings from the library")
            #expect(summary.metadata["stored"] == "2")
            #expect(summary.metadata["notInLibrary"] == "1")
            #expect(summary.metadata["failed"] == "0")
            #expect(entries.filter { $0.level >= .info }.count == 1)
        }

        @Test func aPhotoThatFailsIsLoggedWithItsIdentifier() async throws {
            try await seedPhotoReadings()
            var failing = Self.library
            failing.image = { _, _ in throw CocoaError(.fileReadNoSuchFile) }

            let entries = await capturingBackfillLog {
                _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: failing, recognizer: MeterRecognizer(), uuid: uuid)
            }

            let failures = entries.filter { $0.level == .error }
            #expect(failures.map(\.message) == Array(repeating: "Storing a reading's photo from the library failed", count: 2))
            #expect(failures.map { $0.metadata["cloudIdentifier"] } == ["cloud-a", "cloud-b"])
        }

        @Test func aLaunchWithEveryPhotoStoredLogsNothing() async throws {
            try await seedPhotoReadings()
            var everyPhoto = Self.library
            everyPhoto.localIdentifier = { "local/\($0)" }
            _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: everyPhoto, recognizer: MeterRecognizer(), uuid: uuid)

            let entries = await capturingBackfillLog {
                _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: everyPhoto, recognizer: MeterRecognizer(), uuid: uuid)
            }

            #expect(entries.isEmpty)
        }

        @Test func theLaunchMovesACorrectedValueToItsLineAndLeavesAConfirmedOneAlone() async throws {
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-40), registerID: UUID(-1), deviceID: UUID(-1), value: 1_296_000, readAt: .utc(2025, 3, 2), source: .photo, photoCloudIdentifier: "cloud-c")
                    ReadingPhoto(id: UUID(-40), readingID: UUID(-40), image: Data([1]), boundingBox: CorrectedPhoto.proposalBox)
                    PhotoCandidate(id: UUID(-40), photoCloudIdentifier: "cloud-c", capturedAt: .utc(2025, 3, 2), deviceID: UUID(-1), readValues: CorrectedPhoto.readValues, tier: .certain, state: .confirmed)
                    Reading(id: UUID(-41), registerID: UUID(-1), deviceID: UUID(-1), value: 1_400_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-d")
                    ReadingPhoto(id: UUID(-41), readingID: UUID(-41), image: Data([1]), boundingBox: Self.high)
                    PhotoCandidate(
                        id: UUID(-41),
                        photoCloudIdentifier: "cloud-d",
                        capturedAt: .utc(2025, 4, 1),
                        deviceID: UUID(-1),
                        readValues: [PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_400_000, boundingBox: Self.high)],
                        tier: .certain,
                        state: .confirmed
                    )
                }
            }
            var photoLibrary = Self.library
            photoLibrary.image = { _, _ in try ReferenceImageTests.jpeg(width: 300, height: 400) }
            let read = LockIsolated(0)
            var recognizer = MeterRecognizer()
            recognizer.text = { _ in
                read.withValue { $0 += 1 }
                return [CorrectedPhoto.serial, CorrectedPhoto.proposal, CorrectedPhoto.display]
            }

            _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: photoLibrary, recognizer: recognizer, uuid: uuid)
            _ = await ReadingPhotoBackfill.run(in: database, photoLibrary: photoLibrary, recognizer: recognizer, uuid: uuid)

            let (photos, candidates) = try await database.read { db in
                (try ReadingPhoto.fetchAll(db), try PhotoCandidate.fetchAll(db))
            }
            let boxes = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.boundingBox) })
            let values = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0.readValues) })
            #expect(boxes[UUID(-40)] == CorrectedPhoto.display.boundingBox)
            #expect(photos.first { $0.id == UUID(-40) }?.geometry?.value == CorrectedPhoto.display.quadrilateral)
            #expect(values[UUID(-40)]?.map(\.value) == [1_296_000])
            #expect(values[UUID(-40)]?.first?.geometry?.value == CorrectedPhoto.display.quadrilateral)
            #expect(boxes[UUID(-41)] == Self.high)
            #expect(values[UUID(-41)]?.map(\.boundingBox) == [Self.high])
            // Once relocated, a value matches its reading: the next launch reads nothing.
            #expect(read.value == 1)
        }

        @Test func photosStoredBeforeTheGeometryGetTheirCandidatesGeometryOnce() async throws {
            let geometry = PhotoCandidate.ReadingGeometry(serial: Quadrilateral(Self.low), value: Quadrilateral(Self.high), aspectRatio: 0.75)
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-30), registerID: UUID(-1), deviceID: UUID(-1), value: 1_400_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-g")
                    // Moved to the water meter on confirmation: the geometry measured the electricity meter.
                    Reading(id: UUID(-31), registerID: UUID(-3), deviceID: UUID(-2), value: 110_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-g")
                    ReadingPhoto(id: UUID(-30), readingID: UUID(-30), image: Data([1]))
                    ReadingPhoto(id: UUID(-31), readingID: UUID(-31), image: Data([1]))
                    PhotoCandidate(
                        id: UUID(-30),
                        photoCloudIdentifier: "cloud-g",
                        capturedAt: .utc(2025, 4, 1),
                        deviceID: UUID(-1),
                        readValues: [
                            PhotoCandidate.ReadValue(registerID: UUID(-1), obisCode: nil, value: 1_400_000, boundingBox: nil, geometry: geometry),
                            PhotoCandidate.ReadValue(registerID: UUID(-3), obisCode: nil, value: 110_000, boundingBox: nil, geometry: geometry)
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                }
            }

            #expect(ReadingPhotoBackfill.copyCandidateGeometries(in: database) == 1)
            #expect(ReadingPhotoBackfill.copyCandidateGeometries(in: database) == 0)

            let geometries = try await database.read { db in
                try ReadingPhoto.where { $0.id.in([UUID(-30), UUID(-31)]) }.order(by: \.id).select(\.geometry).fetchAll(db)
            }
            #expect(geometries == [geometry, nil])
        }

        @MainActor
        @Test(.timeLimit(.minutes(1)))
        func theLaunchStoresTheMissingPhotos() async throws {
            try await seedPhotoReadings()
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self] = Self.library
            }

            let task = await store.send(.task)
            // The seeded photo plus the three the backfill stores.
            let photos = FetchAll(ReadingPhoto.select(\.id))
            for await ids in photos.publisher.values where ids.count == 4 {
                break
            }
            await task.cancel()
        }

        /// Full access; `cloud-gone` is no longer in the library.
        static var library: PhotoLibraryClient {
            var library = PhotoLibraryClient()
            library.authorizationStatus = { .limited }
            library.localIdentifier = { $0 == "cloud-gone" ? nil : "local/\($0)" }
            library.image = { localIdentifier, _ in Data(localIdentifier.utf8) }
            return library
        }

        /// HT and NT from one photo `cloud-a`, whose confirmed candidate located both values; water
        /// from `cloud-b` without a candidate; one photo gone and one reading with its photo already.
        private func seedPhotoReadings() async throws {
            try await database.write { db in
                try db.seed {
                    Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_400_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-a")
                    Reading(id: UUID(-21), registerID: UUID(-2), deviceID: UUID(-1), value: 650_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-a")
                    Reading(id: UUID(-22), registerID: UUID(-3), deviceID: UUID(-2), value: 110_000, readAt: .utc(2025, 4, 1), source: .photo, photoCloudIdentifier: "cloud-b")
                    Reading(id: UUID(-23), registerID: UUID(-3), deviceID: UUID(-2), value: 111_000, readAt: .utc(2025, 4, 2), source: .photo, photoCloudIdentifier: "cloud-gone")
                    Reading(id: UUID(-24), registerID: UUID(-3), deviceID: UUID(-2), value: 112_000, readAt: .utc(2025, 4, 3), source: .photo, photoCloudIdentifier: "cloud-done")
                    ReadingPhoto(id: UUID(-24), readingID: UUID(-24), image: Data([1]))
                    PhotoCandidate(
                        id: UUID(-20),
                        photoCloudIdentifier: "cloud-a",
                        capturedAt: .utc(2025, 4, 1),
                        deviceID: UUID(-1),
                        readValues: [
                            PhotoCandidate.ReadValue(registerID: UUID(-1), value: 1_400_000, boundingBox: Self.high),
                            PhotoCandidate.ReadValue(registerID: UUID(-2), value: 650_000, boundingBox: Self.low)
                        ],
                        tier: .certain,
                        state: .confirmed
                    )
                    // Dismissed: its box says nothing about the reading.
                    PhotoCandidate(
                        id: UUID(-21),
                        photoCloudIdentifier: "cloud-b",
                        capturedAt: .utc(2025, 4, 1),
                        deviceID: UUID(-2),
                        readValues: [PhotoCandidate.ReadValue(value: 110_000, boundingBox: Self.high)],
                        tier: .probable,
                        state: .dismissed
                    )
                }
            }
        }
    }
}

/// Runs `operation` with ``ReadingPhotoBackfill`` logging into memory, and returns what it logged.
private func capturingBackfillLog(_ operation: () async -> Void) async -> [InMemoryLogHandler.Entry] {
    let handler = InMemoryLogHandler()
    var logger = Logger(label: "ReadingPhotos") { _ in handler }
    logger.logLevel = .debug
    await ReadingPhotoBackfillLog.$logger.withValue(logger) {
        await operation()
    }
    return handler.entries
}
