import AppUI
import ComposableArchitecture
import Foundation
import LegacyImport
import Models
import Testing

extension AppUISuite {
    @MainActor
    @Suite struct IntroFeatureTests {
        @Test func theFirstLaunchOpensTheIntro() {
            #expect(AppFeature.State().intro == IntroFeature.State())
        }

        @Test func aLaunchAfterTheIntroOpensNone() {
            @Shared(.appStorage("showIntroV2")) var showIntro = true
            $showIntro.withLock { $0 = false }

            #expect(AppFeature.State().intro == nil)
        }

        @Test func doneClosesTheIntroForGood() async {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            }

            await store.send(\.intro.continueButtonTapped) {
                $0.intro?.page = .setup
            }
            await store.send(\.intro.doneButtonTapped)
            await store.receive(\.intro.dismiss) {
                $0.intro = nil
                $0.$showIntro.withLock { $0 = false }
            }
            #expect(AppFeature.State().intro == nil)
        }

        @Test func swipingTheIntroAwayClosesItForGood() async {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            }

            await store.send(.intro(.dismiss)) {
                $0.intro = nil
                $0.$showIntro.withLock { $0 = false }
            }
        }

        @Test func addMeterOpensTheMeterFormOverTheIntro() async {
            let store = TestStore(initialState: IntroFeature.State()) {
                IntroFeature()
            }

            await store.send(.addMeterButtonTapped) {
                $0.addMeter = MeterFormFeature.State(firstRegisterID: UUID(0))
            }
            await store.send(\.addMeter.cancelButtonTapped)
            await store.receive(\.addMeter.dismiss) {
                $0.addMeter = nil
            }
        }

        @Test func theImportIsOfferedWhereThePreviousVersionLeftData() async {
            let store = TestStore(initialState: IntroFeature.State()) {
                IntroFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = {
                    PreviousVersionData(automaticBackups: [
                        PreviousVersionData.AutomaticBackup(url: URL(filePath: "/RoommateAlbertBackups/backup.json"), createdAt: Date(timeIntervalSince1970: 0))
                    ])
                }
            }

            await store.send(.task)
            await store.receive(\.previousVersionChecked) {
                $0.previousVersionFound = true
            }
        }

        @Test func noImportIsOfferedWithoutThePreviousVersionsData() async {
            let store = TestStore(initialState: IntroFeature.State()) {
                IntroFeature()
            } withDependencies: {
                $0[LegacyImporter.self].previousVersionData = { PreviousVersionData() }
            }

            await store.send(.task)
            await store.receive(\.previousVersionChecked)
        }

        @Test func theSetupPageNamesTheStoredMeters() {
            #expect(IntroFeature.State().meterNames == ["Electricity", "Water"])
        }

        @Test func theImportAreaButtonClosesTheIntroIntoTheImportArea() async {
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            }

            // The delegate effect runs inside `send`, so the flag already changes in this step.
            await store.send(\.intro.importAreaButtonTapped) {
                $0.$showIntro.withLock { $0 = false }
            }
            await store.receive(\.intro.delegate.importAreaRequested) {
                $0.intro = nil
                $0.selectedTab = .settings
                $0.settings.path = [.legacyImport]
            }
        }

        @Test func settingsOpensTheIntroAgain() async {
            @Shared(.appStorage("showIntroV2")) var showIntro = true
            $showIntro.withLock { $0 = false }
            let store = TestStore(initialState: AppFeature.State()) {
                AppFeature()
            }

            await store.send(\.settings.introButtonTapped) {
                $0.intro = IntroFeature.State()
            }
            await store.send(.intro(.dismiss)) {
                $0.intro = nil
            }
        }
    }
}
