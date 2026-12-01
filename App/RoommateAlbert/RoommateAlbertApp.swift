import AppDiagnostics
import AppUI
import ComposableArchitecture
import Logging
import Models
import SwiftUI

#if DEBUG
    import PhotoLibrary
    import RecognitionDemo
#endif

@main
struct RoommateAlbertApp: App {
    @MainActor static let store = Store(initialState: initialState) {
        AppFeature()
    }

    init() {
        // First, so every logger created from here on writes to OSLog and the Diagnostics log.
        bootstrapLogging()
        // Before launch ends, as BGTaskScheduler demands. The store is made on first use, after the database.
        ScheduledSearchTask.register { job in
            Task { @MainActor in Self.store.send(.inbox(.scheduledSearchStarted(job))) }
        }
        #if DEBUG
            if let photos = ScreenshotCase.photoFolder, ScreenshotCase.requested != nil {
                prepareDependencies {
                    // A capture with no catalog shows nothing worth a screenshot; crash loudly instead.
                    // swiftlint:disable:next force_try
                    try! $0.bootstrapScreenshotCatalog(photos: photos, locale: .current, now: Date())
                    $0[PhotoLibraryClient.self] = .folder(photos)
                    // No engine here: the live client would build one on a throwaway database at launch.
                    $0[CloudSyncClient.self] = .unavailable
                }
                return
            }
        #endif
        prepareDependencies {
            // A database that cannot open leaves the app with nothing to show; crash loudly instead.
            // swiftlint:disable:next force_try
            try! $0.bootstrapDatabase(at: Self.databasePath, attachingSyncMetadata: true)
            // The engine exists in every launch, so Settings can start it; it runs while the switch
            // is on, which it is until the user or a sign-out clears it, and the rows stay (ADR-008).
            @Shared(.isCloudSyncEnabled) var isCloudSyncEnabled
            let syncSwitch = $isCloudSyncEnabled
            do {
                try $0.bootstrapCloudSync(startImmediately: isCloudSyncEnabled) { change in
                    guard change != .signedIn else { return }
                    syncSwitch.withLock { $0 = false }
                }
            } catch {
                // Sync is optional: a build without the container entitlement, or a schema the engine
                // refuses, runs on this device alone instead of crashing at launch.
                Logger(label: "CloudSync").error("Sync is unavailable in this launch", error: error)
                $0[CloudSyncClient.self] = .unavailable
            }
        }
        #if DEBUG
            DebugInspector.start(root: Self.store) // DEBUG INSPECTOR
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AppView(store: Self.store)
            #if DEBUG
                .task {
                    // A destination set before the first render is not pushed; wait for it.
                    guard let screenshotCase = ScreenshotCase.requested else { return }
                    try? await Task.sleep(for: .milliseconds(500))
                    await screenshotCase.activate(Self.store)
                }
            #endif
        }
    }

    // `ScreenshotCase` does not exist in Release, so this needs a branch of its own.
    private static var initialState: AppFeature.State {
        #if DEBUG
            ScreenshotCase.requested?.initialState ?? AppFeature.State()
        #else
            AppFeature.State()
        #endif
    }

    private static var databasePath: String {
        get throws {
            try FileManager.default
                .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: databaseFileName)
                .path(percentEncoded: false)
        }
    }

    // A Debug build syncs with CloudKit's Development environment, TestFlight and the App Store with
    // Production. SQLiteData keeps one sync metadatabase per database file, so a shared file merges
    // both environments' records on a phone that switches builds.
    private static var databaseFileName: String {
        #if DEBUG
            "RoommateAlbert-Debug.sqlite"
        #else
            "RoommateAlbert.sqlite"
        #endif
    }
}
