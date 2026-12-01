import Logging
import OSLog

/// Sends swift-log events to the unified logging system, one `os.Logger` category per label.
///
/// Starts at `.debug`; whether a debug line is kept is the system's decision.
public struct OSLogHandler: LogHandler {
    public var logLevel: Logging.Logger.Level = .debug
    public var metadata: Logging.Logger.Metadata = [:]
    public var metadataProvider: Logging.Logger.MetadataProvider?

    private let write: @Sendable (OSLogType, String) -> Void

    public init(label: String) {
        let logger = os.Logger(subsystem: "de.juliankahnert.RoommateAlbert", category: label)
        // The line is rendered before it gets here, so OSLog would redact all of it as dynamic;
        // nothing this app logs is secret.
        self.init { type, line in logger.log(level: type, "\(line, privacy: .public)") }
    }

    /// Hands every rendered line to `write` instead of OSLog.
    public init(write: @escaping @Sendable (OSLogType, String) -> Void) {
        self.write = write
    }

    public subscript(metadataKey key: String) -> Logging.Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    public func log(event: LogEvent) {
        write(Self.logType(for: event.level), event.renderedLine(handlerMetadata: metadata, provider: metadataProvider))
    }

    private static func logType(for level: Logging.Logger.Level) -> OSLogType {
        switch level {
        case .trace, .debug:
            return .debug

        case .info:
            return .info

        case .notice, .warning:
            return .default

        case .error:
            return .error

        case .critical:
            return .fault
        }
    }
}
