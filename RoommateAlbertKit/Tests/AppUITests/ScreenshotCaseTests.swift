import AppUI
import ComposableArchitecture
import Dependencies
import DependenciesTestSupport
import Foundation
import Models
import RecognitionDemo
import Testing
import TestSupport

// Positive `UUID(1)`/`UUID(2)`, the preview catalog's meters, not `AppUISuite`'s negative-UUID
// seed: every `ScreenshotCase` targets the catalog the app actually bootstraps for a capture.
@Suite(
    .dependencies {
        $0.calendar = .utcGregorian
        $0.locale = Locale(identifier: "en_US")
        try $0.bootstrapPreviewCatalog()
    }
)
@MainActor
struct ScreenshotCaseTests {
    @Test func inboxAndSuggestionOpenOnTheReviewTab() {
        #expect(ScreenshotCase.inbox.initialState.selectedTab == .inbox)
        #expect(ScreenshotCase.suggestion.initialState.selectedTab == .inbox)
    }

    @Test func meterOpensOnTheMetersTab() {
        #expect(ScreenshotCase.meter.initialState.selectedTab == .meters)
    }

    @Test func importAreaPushesTheLegacyImportRoute() {
        let state = ScreenshotCase.importArea.initialState
        #expect(state.selectedTab == .settings)
        #expect(state.settings.path == [.legacyImport])
    }

    @Test func statisticsSelectsTheElectricityMeterAndItsJanuaryReading() throws {
        let state = ScreenshotCase.statistics.initialState
        #expect(state.selectedTab == .statistics)
        #expect(state.statistics.selectedMeterID == UUID(1))
        let month = try #require(state.statistics.selectedMonth)
        #expect(Calendar.utcGregorian.component(.month, from: month) == 1)
    }

    @Test func suggestionActivateOpensTheEditSheetForTheCertainCandidate() async {
        let store = Store(initialState: ScreenshotCase.suggestion.initialState) {
            AppFeature()
        } withDependencies: {
            $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
        }
        // `activate` polls for the loaded photo; seeding it directly skips the wait.
        store.send(.inbox(.photoLoaded(UUID(1), Data())))
        await ScreenshotCase.suggestion.activate(store)
        #expect(store.inbox.destination?.edit?.candidate.id == UUID(1))
    }

    @Test func meterActivateOpensTheColdWaterDetail() async {
        let store = Store(initialState: ScreenshotCase.meter.initialState) {
            AppFeature()
        } withDependencies: {
            $0[PhotoLibraryClient.self].authorizationStatus = { .authorized }
        }
        await ScreenshotCase.meter.activate(store)
        #expect(store.meters.destination?.detail?.meterID == UUID(2))
    }
}
