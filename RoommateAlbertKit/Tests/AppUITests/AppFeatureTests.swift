import AppUI
import ComposableArchitecture
import Foundation
import Models
import SQLiteData
import Testing
import TestSupport

extension AppUISuite {
    @MainActor
    @Suite struct AppFeatureTests {
        @Dependency(\.defaultDatabase) var database

        @Test func startsOnTheMetersTab() {
            #expect(AppFeature.State().selectedTab == .meters)
        }

        @Test func selectingATabShowsIt() async {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            }

            await store.send(.tabSelected(.inbox)) {
                $0.selectedTab = .inbox
            }
            await store.send(.tabSelected(.settings)) {
                $0.selectedTab = .settings
            }
        }

        @Test func deletingAllDataCancelsARunningSearch() async {
            var state = AppFeature.State()
            state.inbox.scan = .running(nil)
            let store = TestStore(initialState: state) {
                AppFeature()
            } withDependencies: {
                $0[CloudSyncClient.self].accountStatus = { .noAccount }
            }
            // The cancelled search's follow-ups, a re-read and moving suggestions, are the inbox's own tests.
            store.exhaustivity = .off

            await store.send(.settings(.deleteAllDataButtonTapped))
            await store.send(.settings(.destination(.presented(.confirmDeleteAllData(.delete)))))
            await store.receive(\.inbox.scanCancelButtonTapped) {
                $0.inbox.scan = .interrupted(nil)
            }
            await store.receive(\.settings.allDataDeleted)
        }

        @Test func photosFoundForAMeterAreAddedInTheReviewTabWithThatMeterAsFallback() async {
            var state = AppFeature.State()
            state.meters.destination = .detail(MeterDetailFeature.State(meterID: UUID(-2)))
            let store = TestStore(initialState: state) {
                AppFeature()
            } withDependencies: {
                $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
                $0[PhotoScanClient.self].scanPhotos = { _, fallbackMeterID in
                    #expect(fallbackMeterID == UUID(-2))
                    return AsyncThrowingStream { continuation in
                        continuation.yield(.finished(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1)))
                        continuation.finish()
                    }
                }
            }

            await store.send(\.meters.destination.detail.photosPicked, ["IMG_1"]) {
                $0.selectedTab = .inbox
            }
            await store.receive(\.inbox.photosPicked) {
                $0.inbox.pick = .running(nil)
            }
            await store.receive(\.inbox.pickAccessResolved) {
                $0.inbox.access = .status(.authorized)
            }
            await store.receive(\.inbox.pickedPhotosEvent) {
                $0.inbox.pick = .added(PhotoScanSummary(scannedPhotos: 1, newCandidates: 1))
            }
        }

        @Test func addingATariffFromTheStatisticsOpensTheTariffFormOfTheFirstMeterByName() async {
            var state = AppFeature.State()
            state.selectedTab = .statistics
            let store = TestStore(initialState: state) {
                AppFeature()
            }

            await expectTariffFormOpens(for: UUID(-1), kind: .electricity, in: store)
        }

        @Test func addingATariffFromTheStatisticsSkipsAnArchivedMeter() async throws {
            try await database.write { db in try Meter.find(UUID(-1)).update { $0.isArchived = true }.execute(db) }
            var state = AppFeature.State()
            state.selectedTab = .statistics
            let store = TestStore(initialState: state) {
                AppFeature()
            }

            await expectTariffFormOpens(for: UUID(-2), kind: .coldWater, in: store)
        }

        @Test func addingATariffFromTheStatisticsReplacesTheDetailsOpenInTheMetersTab() async {
            var state = AppFeature.State()
            state.selectedTab = .statistics
            state.meters.destination = .detail(MeterDetailFeature.State(meterID: UUID(-2)))
            let store = TestStore(initialState: state) {
                AppFeature()
            }

            await expectTariffFormOpens(for: UUID(-1), kind: .electricity, in: store)
        }

        @Test func addingATariffFromTheStatisticsWhileEveryMeterIsArchivedDoesNothing() async throws {
            try await database.write { db in try Meter.update { $0.isArchived = true }.execute(db) }
            var state = AppFeature.State()
            state.selectedTab = .statistics
            let store = TestStore(initialState: state) {
                AppFeature()
            }

            await store.send(.statistics(.addTariffButtonTapped))
        }

        private func expectTariffFormOpens(
            for meterID: Meter.ID,
            kind: Meter.Kind,
            in store: TestStoreOf<AppFeature>,
            fileID: StaticString = #fileID,
            filePath: StaticString = #filePath,
            line: UInt = #line,
            column: UInt = #column
        ) async {
            let detail = MeterDetailFeature.State(meterID: meterID)
            await store.send(
                .statistics(.addTariffButtonTapped),
                assert: {
                    $0.selectedTab = .meters
                    $0.meters.destination = .detail(detail)
                },
                fileID: fileID,
                file: filePath,
                line: line,
                column: column
            )
            var withForm = detail
            withForm.tariffForm = TariffFormFeature.State(
                adding: meterID,
                kind: kind,
                registers: detail.detail.registers,
                displayUnit: .kilowattHour,
                tariffs: [],
                now: .utc(2025, 7, 10, hour: 9)
            )
            await store.receive(
                \.meters.destination.detail.addTariffButtonTapped,
                assert: { $0.meters.destination = .detail(withForm) },
                fileID: fileID,
                file: filePath,
                line: line,
                column: column
            )
        }

        @Test func theReviewTabCountsTheOpenSuggestions() {
            #expect(AppFeature.State().inbox.inbox.cards.count == 3)
        }
    }
}
