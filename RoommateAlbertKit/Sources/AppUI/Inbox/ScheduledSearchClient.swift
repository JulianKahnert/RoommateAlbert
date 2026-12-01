import ConcurrencyExtras
import Dependencies
import DependenciesMacros

/// Asks the system to start a photo search on its own while the device charges, is online and idle.
///
/// The app registers the live value, built on `BGProcessingTask`, which AppUI never imports. The
/// system starts the search by sending `InboxFeature.Action.scheduledSearchStarted`.
@DependencyClient
public struct ScheduledSearchClient: Sendable {
    /// Replaces the pending request, if any; returns at once.
    public var schedule: @Sendable () -> Void
}

extension ScheduledSearchClient: TestDependencyKey {
    public static let testValue = ScheduledSearchClient()
    public static let previewValue = ScheduledSearchClient(schedule: {})
}

/// One search's link to the system: its expiry and its completion.
///
/// A search the user starts in the foreground has none (``foreground``); the system hands one over
/// for the search at night.
public struct ScheduledSearchJob: Sendable {
    /// Returns when the system ends the job before it finished; throws when cancelled.
    public var expired: @Sendable () async throws -> Void
    /// Tells the system the job is over. Only the first call counts.
    public var finish: @Sendable (_ success: Bool) async -> Void

    public init(
        expired: @escaping @Sendable () async throws -> Void,
        finish: @escaping @Sendable (_ success: Bool) async -> Void
    ) {
        self.expired = expired
        self.finish = finish
    }

    /// A search without a job of the system: it never expires.
    public static let foreground = Self(expired: { try await Task.never() }, finish: { _ in })
}
