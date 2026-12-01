@testable import AppUI
import ComposableArchitecture
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    /// After a swap, a photo or reading belongs to the device the meter had when it was taken.
    @MainActor
    @Suite struct DeviceByDateTests {
        @Dependency(\.defaultDatabase) var database
        let clock = TestClock()

        @Test func aSwapSyncedFromAnotherPhoneMovesTheSuggestionsItCovers() async throws {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            let task = await store.send(.task)
            try await recordSwap(on: .utc(2025, 3, 1))

            await store.receive(\.inbox.readingsChanged, [UUID(-1), UUID(-9)])
            #expect(try await suggestionDevices() == [UUID(-9), UUID(-9)])
            await task.cancel()
        }

        @Test func aSwapThatArrivedWhileTheAppWasClosedMovesTheSuggestionsAtLaunch() async throws {
            try await recordSwap(on: .utc(2025, 3, 3))
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .denied }
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)

            let task = await store.send(.task)

            await store.receive(\.inbox.readingsChanged, [UUID(-1), UUID(-9)])
            // The photo of 2 March was taken before the swap.
            #expect(try await suggestionDevices() == [UUID(-1), UUID(-9)])
            await task.cancel()
        }

        @Test func editingASuggestionFromBeforeASwapOffersTheOldDevice() async throws {
            try await recordSwap(on: .utc(2025, 3, 1))

            let before = try await database.read { db in try MeterChoicesRequest(capturedAt: .utc(2025, 2, 20)).fetch(db) }
            let after = try await database.read { db in try MeterChoicesRequest(capturedAt: .utc(2025, 3, 2)).fetch(db) }

            #expect(before.first { $0.id == UUID(-1) }?.device?.id == UUID(-1))
            #expect(after.first { $0.id == UUID(-1) }?.device?.id == UUID(-9))
        }

        @Test func aReadingDatedBeforeTheSwapGoesToTheOldDevice() async throws {
            try await recordSwap(on: .utc(2025, 3, 1))
            let devices = try await database.read { db in try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.fetchAll(db) }
            var state = ManualReadingFeature.State(
                deviceID: UUID(-9),
                devices: devices,
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                history: [],
                readAt: .utc(2025, 7, 10)
            )
            #expect(state.device == UUID(-9))

            state.readAt = .utc(2025, 2, 20)

            #expect(state.device == UUID(-1))
        }

        @Test func aStoredReadingKeepsItsDeviceUntilItsDateChanges() async throws {
            // The removal reading shares the swap's instant, which belongs to the new device.
            try await recordSwap(on: .utc(2025, 3, 1))
            let devices = try await database.read { db in try MeterDevice.where { $0.meterID.eq(UUID(-1)) }.fetchAll(db) }
            let removal = Reading(id: UUID(-20), registerID: UUID(-1), deviceID: UUID(-1), value: 1_300_000, readAt: .utc(2025, 3, 1), source: .manual)

            let state = ManualReadingFeature.State(
                editing: removal,
                devices: devices,
                registers: [Register(id: UUID(-1), meterID: UUID(-1), name: "HT", unit: .wattHour)],
                history: [removal]
            )

            #expect(state.device == UUID(-1))
        }

        @Test func aFinishedSearchMovesTheSuggestionsItWroteWithTheDevicesOfItsStart() async throws {
            var state = InboxFeature.State()
            state.scan = .running(PhotoScanProgress(processed: 3, total: 100))
            let store = TestStore(initialState: state) {
                InboxFeature()
            } withDependencies: {
                $0[PhotoScanClient.self].reread = { _, _ in PhotoRereadSummary(examined: 0, changed: 0, failed: 0) }
                $0.continuousClock = clock
            }
            store.exhaustivity = .off(showSkippedAssertions: false)
            // Recorded while the search ran: its suggestions still name the old device.
            try await recordSwap(on: .utc(2025, 3, 1))

            await store.send(.scanEvent(.finished(PhotoScanSummary(scannedPhotos: 0, newCandidates: 0))))

            await store.receive(\.readingsChanged, [UUID(-1), UUID(-9)])
            #expect(try await suggestionDevices() == [UUID(-9), UUID(-9)])
        }

        /// Writes the rows a swap on another phone leaves: the old device ends, `UUID(-9)` starts.
        private func recordSwap(on date: Date) async throws {
            try await database.write { db in
                try MeterDevice.find(UUID(-1)).update { $0.removedAt = #bind(date) }.execute(db)
                try MeterDevice.insert {
                    MeterDevice(id: UUID(-9), meterID: UUID(-1), serialNumber: "E-2", integerDigits: 6, fractionDigits: 0, installedAt: date)
                }
                .execute(db)
            }
        }

        private func suggestionDevices() async throws -> [MeterDevice.ID?] {
            try await database.read { db in
                try PhotoCandidate.where { $0.id.in([UUID(-1), UUID(-2)]) }.order(by: \.capturedAt).select(\.deviceID).fetchAll(db)
            }
        }
    }
}
