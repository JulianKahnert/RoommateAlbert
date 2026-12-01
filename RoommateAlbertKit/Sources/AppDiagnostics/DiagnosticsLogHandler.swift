import Diagnostics
import Logging
import Synchronization

/// Writes swift-log events into the Diagnostics log file, which the support report attaches.
///
/// Diagnostics reads neither OSLog nor swift-log, only its own `DiagnosticsLogger` and stdout, so
/// every line goes through `DiagnosticsLogger.log(message:)`.
public struct DiagnosticsLogHandler: LogHandler {
    public var metadata: Logger.Metadata = [:]
    public var metadataProvider: Logger.MetadataProvider?

    private let label: String
    private let minimumLevel: DiagnosticsLogLevel
    private var ownLevel = Logger.Level.trace
    private let write: @Sendable (String, LogEvent) -> Void

    /// `minimumLevel` is shared by every handler, so switching it reaches loggers created earlier.
    public init(
        label: String,
        minimumLevel: DiagnosticsLogLevel = .shared,
        write: @escaping @Sendable (String, LogEvent) -> Void = { line, event in
            DiagnosticsLogger.log(message: line, file: event.file, function: event.function, line: event.line)
        }
    ) {
        self.label = label
        self.minimumLevel = minimumLevel
        self.write = write
    }

    // Read on every event: `MultiplexLogHandler` routes by this getter, so a switched shared
    // level takes effect without a new logger.
    public var logLevel: Logger.Level {
        get { max(ownLevel, minimumLevel.value) }
        set { ownLevel = newValue }
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        guard event.level >= logLevel else { return }
        let line = event.renderedLine(handlerMetadata: metadata, provider: metadataProvider)
        write("[\(event.level.rawValue.uppercased())] [\(label)] \(line)", event)
    }
}

/// The lowest level the Diagnostics log keeps, switchable while the app runs.
///
/// A `Mutex`, not an actor: swift-log reads a handler's level synchronously on every log call.
public final class DiagnosticsLogLevel: Sendable {
    /// The level every `DiagnosticsLogHandler` of the app follows.
    public static let shared = DiagnosticsLogLevel(.info)

    private let level: Mutex<Logger.Level>

    public init(_ level: Logger.Level) {
        self.level = Mutex(level)
    }

    public var value: Logger.Level {
        get { level.withLock { $0 } }
        set { level.withLock { $0 = newValue } }
    }
}
