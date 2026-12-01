#if DEBUG
    import ComposableArchitecture
    import Dependencies
    import Foundation
    import Models
    import RecognitionDemo
    import SQLiteData
    import SwiftUI

    /// One App Store screenshot. The raw value is both `-screenshotCase`'s argument and the file
    /// name `scripts/screenshots.sh` writes, in the order the shot list sells the app.
    public enum ScreenshotCase: String, CaseIterable, Sendable {
        case inbox = "01-inbox"
        case suggestion = "02-suggestion"
        case statistics = "03-statistics"
        case meter = "04-meter"
        case importArea = "05-import"

        /// `-screenshotCase <name>` on the launch arguments; `nil` outside a capture.
        public static var requested: Self? {
            argument(after: "-screenshotCase").flatMap(Self.init(rawValue:))
        }

        /// `-screenshotPhotos <path>`: where the two real meter photos live.
        public static var photoFolder: URL? {
            argument(after: "-screenshotPhotos").map { URL(filePath: $0) }
        }

        /// What the app shows the moment it launches into this case. `settings.path` is a plain
        /// `NavigationStack` binding and renders pushed from here; a `@Presents` sheet or push set
        /// this early does not, so `activate(_:)` reaches those instead.
        public var initialState: AppFeature.State {
            var state = AppFeature.State()
            // A fresh simulator has never seen the introduction; it would cover every shot.
            state.intro = nil
            switch self {
            case .inbox, .suggestion:
                state.selectedTab = .inbox

            case .statistics:
                state.selectedTab = .statistics
                state.statistics.selectedMeterID = UUID(1)
                @Dependency(\.defaultDatabase) var database
                // A capture with no January reading shows nothing worth a screenshot; crash loudly instead.
                // swiftlint:disable:next force_try
                state.statistics.selectedMonth = try! database.read { db in try ScreenshotCatalog.statisticsMonth(in: db) }

            case .meter:
                state.selectedTab = .meters

            case .importArea:
                state.selectedTab = .settings
                state.settings.path = [.legacyImport]
            }
            return state
        }

        /// Reaches the navigation `initialState` cannot render pushed on the first frame.
        @MainActor
        public func activate(_ store: StoreOf<AppFeature>) async {
            switch self {
            case .suggestion:
                // `.editButtonTapped` copies the loaded photo into the sheet; sent too early it opens empty.
                var waited = Duration.zero
                while store.inbox.photos[UUID(1)] == nil, waited < .seconds(5) {
                    try? await Task.sleep(for: .milliseconds(100))
                    waited += .milliseconds(100)
                }
                store.send(.inbox(.editButtonTapped(UUID(1))))

            case .meter:
                store.send(.meters(.meterTapped(UUID(2))))

            case .inbox, .statistics, .importArea:
                break
            }
        }

        private static func argument(after flag: String) -> String? {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            let valueIndex = arguments.index(after: index)
            guard valueIndex < arguments.endIndex else { return nil }
            return arguments[valueIndex]
        }
    }

    #Preview("01-inbox", traits: .previewCatalog) {
        AppView(store: Store(initialState: ScreenshotCase.inbox.initialState) { AppFeature() })
    }

    #Preview("02-suggestion", traits: .previewCatalog) {
        AppView(store: Store(initialState: ScreenshotCase.suggestion.initialState) { AppFeature() })
    }

    #Preview("03-statistics", traits: .previewCatalog) {
        AppView(store: Store(initialState: ScreenshotCase.statistics.initialState) { AppFeature() })
    }

    #Preview("04-meter", traits: .previewCatalog) {
        AppView(store: Store(initialState: ScreenshotCase.meter.initialState) { AppFeature() })
    }

    #Preview("05-import", traits: .previewCatalog) {
        AppView(store: Store(initialState: ScreenshotCase.importArea.initialState) { AppFeature() })
    }
#endif
