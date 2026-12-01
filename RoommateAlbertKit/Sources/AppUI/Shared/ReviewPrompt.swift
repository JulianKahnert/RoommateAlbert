import ComposableArchitecture
import Dependencies
import DependenciesMacros
import Foundation

/// Asks the App Store for a rating. The app registers the live value, since AppUI never imports StoreKit.
@DependencyClient
public struct AppReviewClient: Sendable {
    /// `CFBundleShortVersionString`, such as "2.0.1".
    public var appVersion: @Sendable () -> String = { "" }
    /// `AppStore.requestReview(in:)` on the foreground-active scene; `false` when there is none.
    /// `true` means StoreKit was asked, not that the prompt showed.
    public var requestReview: @MainActor @Sendable () async -> Bool = { false }
}

extension AppReviewClient: TestDependencyKey {
    public static let testValue = AppReviewClient()
    public static let previewValue = AppReviewClient(appVersion: { "2.0.0" }, requestReview: { false })
}

extension SharedKey where Self == AppStorageKey<Int>.Default {
    /// Readings the user saved on this device, one per save, counted since the review request shipped.
    public static var enteredReadings: Self { Self[.appStorage("enteredReadings"), default: 0] }
}

extension SharedKey where Self == AppStorageKey<String?> {
    /// The major.minor version that last asked for a review, such as "2.0".
    public static var reviewRequestedVersion: Self { appStorage("reviewRequestedVersion") }
}

enum ReviewPrompt {
    static let entriesBeforeAsking = 5

    /// "2.0.1" → "2.0", "3" → "3.0"; a patch release shares its version's request.
    static func majorMinor(of version: String) -> String {
        guard !version.isEmpty else { return "" }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return "\(parts[0]).\(parts.count > 1 ? String(parts[1]) : "0")"
    }

    /// Counts one entry and, from the fifth on, asks once per major.minor version.
    static func readingsEntered() async {
        @Shared(.enteredReadings) var entered
        @Shared(.reviewRequestedVersion) var requestedVersion
        @Dependency(AppReviewClient.self) var client
        let count = $entered.withLock { value -> Int in
            value += 1
            return value
        }
        guard count >= entriesBeforeAsking else { return }
        let version = majorMinor(of: client.appVersion())
        // One lock for check and mark, so two saves at the same moment ask once.
        let previous = $requestedVersion.withLock { requested -> String?? in
            guard requested != version else { return nil }
            defer { requested = version }
            return .some(requested)
        }
        guard let previous else { return }
        if await !client.requestReview() {
            $requestedVersion.withLock { $0 = previous }
        }
    }
}
