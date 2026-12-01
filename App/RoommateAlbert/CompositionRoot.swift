import AppDiagnostics
import AppUI
import BackgroundTasks
import CloudKit
import Dependencies
import Logging
import MessageUI
import MeterRecognition
import Models
import PhotoLibrary
import StoreKit
import UIKit

// The one place the app sees the live ports; everywhere else only `Models` and its interfaces
// are known (ADR-003). `@retroactive` because neither the ports nor `DependencyKey` live here.

extension PhotoLibraryClient: @retroactive DependencyKey {
    public static let liveValue = PhotoLibraryClient.photoKit
}

extension MeterRecognizer: @retroactive DependencyKey {
    public static let liveValue = MeterRecognizer.vision
}

extension PhotoScanClient: @retroactive DependencyKey {
    public static let liveValue = PhotoScanClient.pipeline
}

extension AppReviewClient: @retroactive DependencyKey {
    public static let liveValue = AppReviewClient(
        appVersion: { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" },
        requestReview: {
            let scene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
            guard let scene else { return false }
            AppStore.requestReview(in: scene)
            return true
        }
    )
}

extension SupportClient: @retroactive DependencyKey {
    public static let liveValue = SupportClient(
        canSendMail: { MFMailComposeViewController.canSendMail() },
        report: {
            let file = await SupportReportFile.create()
            return SupportReport(data: file.data, mimeType: file.mimeType, fileName: file.fileName)
        }
    )
}

extension CloudSyncClient: @retroactive DependencyKey {
    // The engine is read inside each closure: `bootstrapCloudSync` installs it after this value
    // exists, and the screenshot build never installs one.
    public static let liveValue = CloudSyncClient(
        accountStatus: {
            CloudAccountStatus(try await CKContainer.default().accountStatus())
        },
        accountChanges: {
            // `Notification` is not `Sendable` on iOS, so the sequence is built from an observer.
            AsyncStream { continuation in
                nonisolated(unsafe) let observer = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { _ in
                    continuation.yield()
                }
                continuation.onTermination = { _ in NotificationCenter.default.removeObserver(observer) }
            }
        },
        start: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            try await syncEngine.start()
        },
        stop: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            syncEngine.stop()
        },
        isSynchronizing: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            return AsyncStream(Observations { syncEngine.isSynchronizing })
        },
        syncNow: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            try await syncEngine.syncChanges()
        },
        localRecords: {
            // A read: the writer is shared with the scan and the import.
            @Dependency(\.defaultDatabase) var database
            return try await database.read { try $0.localSyncRecords() }
        },
        cloudRecords: {
            try await fetchCloudSyncRecords(in: CKContainer.default().privateCloudDatabase)
        },
        deleteCloudData: {
            @Dependency(\.defaultSyncEngine) var syncEngine
            try await syncEngine.deleteCloudData {
                try await deleteCloudSyncZones(in: CKContainer.default().privateCloudDatabase)
            }
        }
    )
}

extension CloudAccountStatus {
    init(_ status: CKAccountStatus) {
        switch status {
        case .available: self = .available
        case .noAccount: self = .noAccount
        case .restricted: self = .restricted
        case .temporarilyUnavailable: self = .temporarilyUnavailable
        case .couldNotDetermine: self = .couldNotDetermine
        @unknown default: self = .couldNotDetermine
        }
    }
}

private let logger = Logger(label: "ScheduledSearch")

/// The handler for `BGTask.expirationHandler`, which the scheduler may call on any queue. Built here,
/// outside the main actor, so Swift does not check for it; it only touches `Sendable` values.
private func expirationHandler(_ expiry: ExpirySignal, message: Logger.Message) -> @Sendable () -> Void {
    {
        logger.info(message)
        expiry.expire()
    }
}

private func submitToScheduler(_ request: BGTaskRequest, failure: Logger.Message) async {
    do {
        // From iOS 27 on only the asynchronous submission reports a refused immediate run.
        if #available(iOS 27, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
            try BGTaskScheduler.shared.submit(request)
        }
    } catch {
        logger.warning(failure, error: error)
    }
}

/// When the system ends one background job: the scheduler's handler calls `expire()`, the search awaits `wait()`.
private struct ExpirySignal: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func expire() {
        continuation.yield()
        continuation.finish()
    }

    /// Returns once the job expired, also when that happened before the call; throws when cancelled.
    func wait() async throws {
        for await _ in stream { return }
        throw CancellationError()
    }
}

extension ScheduledSearchClient: @retroactive DependencyKey {
    public static let liveValue = ScheduledSearchClient { ScheduledSearchTask.submit() }
}

/// The photo search the system starts on its own while the device charges, is online and idle.
enum ScheduledSearchTask {
    static let identifier = "de.juliankahnert.RoommateAlbert.scheduledSearch"

    /// Call once, before the app finishes launching: a later or second registration kills the app.
    @MainActor
    static func register(onStart: @escaping @Sendable (ScheduledSearchJob) -> Void) {
        let isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                onStart(ProcessingTaskBridge.job(for: task))
            }
        }
        if !isRegistered {
            logger.warning("Scheduled photo searches are off", metadata: ["reason": "identifier not permitted"])
        }
    }

    static func submit() {
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        // Off the main thread, as `BGTaskScheduler.h` asks.
        Task { await submitToScheduler(request, failure: "Scheduling the photo search failed") }
    }
}

/// One scheduled search's `BGProcessingTask`, from its launch to its completion.
///
/// On the main actor: the scheduler hands the task over non-`Sendable`, and registering with the main
/// queue makes its handler run there.
@MainActor
private final class ProcessingTaskBridge {
    private var task: BGProcessingTask?
    private let expiry = ExpirySignal()

    private init(task: BGProcessingTask) {
        self.task = task
    }

    static func job(for task: BGProcessingTask) -> ScheduledSearchJob {
        let bridge = ProcessingTaskBridge(task: task)
        task.expirationHandler = expirationHandler(bridge.expiry, message: "The system ended the scheduled photo search early")
        let expiry = bridge.expiry
        // No kept-on screen: nobody looks at the device while it charges.
        return ScheduledSearchJob(
            expired: { try await expiry.wait() },
            finish: { await bridge.finish(success: $0) }
        )
    }

    private func finish(success: Bool) {
        // Taken out, so a second call does nothing and the handler the scheduler keeps drops the task.
        task.take()?.setTaskCompleted(success: success)
    }
}
