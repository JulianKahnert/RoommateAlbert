@testable import AppUI
import ComposableArchitecture
import Foundation
import Models
import SQLiteData
import Testing

extension AppUISuite {
    /// A reference photo added while the app runs matches the photos earlier searches cached.
    @MainActor
    @Suite struct RematchTests {
        @Dependency(\.defaultDatabase) var database

        @Test func aNewReferencePhotoStartsOneRematchButThoseMatchedBeforeDoNot() async throws {
            try await addReference(UUID(-1), matched: true)
            let rematched = LockIsolated<[Set<MeterReference.ID>]>([])
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                // The launch's reading-photo backfill asks first and loads nothing without access.
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0[PhotoScanClient.self].rematch = { referenceIDs in
                    rematched.withValue { $0.append(referenceIDs) }
                    return PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)
                }
            }

            let task = await store.send(.task)
            try await addReference(UUID(-2))

            await store.receive(\.inbox.referencesAdded, [UUID(-2)]) {
                $0.inbox.isRematching = true
            }
            await store.receive(\.inbox.rematchFinished) {
                $0.inbox.isRematching = false
            }
            #expect(rematched.value == [[UUID(-2)]])
            await task.cancel()
        }

        @Test func aReferenceThatArrivedWhileTheAppWasClosedIsMatchedAtLaunch() async throws {
            // Synced from another device before this launch: no observation saw it arrive.
            try await addReference(UUID(-1), matched: true)
            try await addReference(UUID(-2))
            let rematched = LockIsolated<[Set<MeterReference.ID>]>([])
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0[PhotoScanClient.self].rematch = { referenceIDs in
                    rematched.withValue { $0.append(referenceIDs) }
                    return PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
                }
            }

            let task = await store.send(.task)

            await store.receive(\.inbox.referencesAdded, [UUID(-2)]) {
                $0.inbox.isRematching = true
            }
            await store.receive(\.inbox.rematchFinished) {
                $0.inbox.isRematching = false
            }
            #expect(rematched.value == [[UUID(-2)]])
            await task.cancel()
        }

        @Test func aReferenceAddedWhileARematchRunsGetsItsOwnRematchAfterwards() async {
            let rematched = LockIsolated<[Set<MeterReference.ID>]>([])
            let firstRematch = AsyncStream<Void>.makeStream()
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].rematch = { referenceIDs in
                    rematched.withValue { $0.append(referenceIDs) }
                    if referenceIDs == [UUID(-1)] {
                        for await _ in firstRematch.stream {}
                    }
                    return PhotoScanSummary(scannedPhotos: 0, newCandidates: 0)
                }
            }

            await store.send(.referencesAdded([UUID(-1)])) {
                $0.isRematching = true
            }
            await store.send(.referencesAdded([UUID(-2)])) {
                $0.pendingRematch = [UUID(-2)]
            }
            await store.send(.referencesAdded([UUID(-3)])) {
                $0.pendingRematch = [UUID(-2), UUID(-3)]
            }
            firstRematch.continuation.finish()

            await store.receive(\.rematchFinished) {
                $0.pendingRematch = []
            }
            await store.receive(\.rematchFinished) {
                $0.isRematching = false
            }
            #expect(rematched.value == [[UUID(-1)], [UUID(-2), UUID(-3)]])
        }

        @Test func aManualRematchComparesWithEveryReferencePhoto() async throws {
            try await addReference(UUID(-1))
            try await addReference(UUID(-2))
            let store = TestStore(initialState: InboxFeature.State()) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].rematch = { _ in PhotoScanSummary(scannedPhotos: 0, newCandidates: 0) }
            }

            await store.send(.rematchRequested)
            await store.receive(\.referencesLoaded, [UUID(-2), UUID(-1)]) {
                $0.isRematching = true
            }
            await store.receive(\.rematchFinished) {
                $0.isRematching = false
            }
        }

        private func addReference(_ id: MeterReference.ID, matched: Bool = false) async throws {
            try await database.write { db in
                try db.seed {
                    MeterReference(id: id, deviceID: UUID(-1), image: Data(), featurePrint: Data(), visionRevision: 2)
                }
                if matched {
                    try MatchedReference.insert { MatchedReference(id: id) }.execute(db)
                }
            }
        }
    }
}
