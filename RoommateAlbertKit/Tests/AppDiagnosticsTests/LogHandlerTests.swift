import AppDiagnostics
import Logging
import OSLog
import Synchronization
import Testing

@Suite struct LogHandlerTests {
    @Test func mapsEveryLevelToAnOSLogType() {
        let lines = Lines<OSLogType>()
        var logger = Logging.Logger(label: "Test") { _ in OSLogHandler { type, _ in lines.append(type) } }
        logger.logLevel = .trace

        for level in Logging.Logger.Level.allCases {
            logger.log(level: level, "Event")
        }

        #expect(lines.values == [.debug, .debug, .info, .default, .default, .error, .fault])
    }

    @Test func osLogHandlerStartsAtDebug() {
        #expect(OSLogHandler(label: "Test").logLevel == .debug)
    }

    @Test func rendersTheMessageWithSortedMetadata() {
        let lines = Lines<String>()
        var handler = OSLogHandler { _, message in lines.append(message) }
        handler[metadataKey: "photos"] = "3"
        let logger = Logging.Logger(label: "Test") { _ in handler }

        logger.info("Scan finished", metadata: ["failed": "1", "photos": "4"])
        logger.error("Scan failed", error: ScanError())

        #expect(lines.values == ["Scan finished failed=1 photos=4", "Scan failed error=ScanError() photos=3"])
    }

    @Test func diagnosticsLinesCarryLevelAndLabel() {
        let lines = Lines<String>()
        let logger = Logging.Logger(label: "Inbox") { label in
            DiagnosticsLogHandler(label: label, minimumLevel: DiagnosticsLogLevel(.info)) { line, _ in lines.append(line) }
        }

        logger.warning("Photo skipped", metadata: ["reason": "no date"])

        #expect(lines.values == ["[WARNING] [Inbox] Photo skipped reason=no date"])
    }

    @Test func diagnosticsHandlerFollowsItsSwitchableLevel() {
        let lines = Lines<String>()
        let minimumLevel = DiagnosticsLogLevel(.info)
        let logger = Logging.Logger(label: "Inbox") { label in
            DiagnosticsLogHandler(label: label, minimumLevel: minimumLevel) { line, _ in lines.append(line) }
        }

        logger.debug("Before")
        minimumLevel.value = .debug
        logger.debug("After")

        #expect(lines.values == ["[DEBUG] [Inbox] After"])
    }

    @Test func multiplexSendsDebugToDiagnosticsOnlyOnceSwitched() {
        let osLog = Lines<String>()
        let diagnostics = Lines<String>()
        let minimumLevel = DiagnosticsLogLevel(.info)
        let logger = Logging.Logger(label: "PhotoScan") { label in
            MultiplexLogHandler([
                OSLogHandler { _, message in osLog.append(message) },
                DiagnosticsLogHandler(label: label, minimumLevel: minimumLevel) { line, _ in diagnostics.append(line) }
            ])
        }

        logger.debug("First")
        logger.info("Second")
        minimumLevel.value = .debug
        logger.debug("Third")

        #expect(osLog.values == ["First", "Second", "Third"])
        #expect(diagnostics.values == ["[INFO] [PhotoScan] Second", "[DEBUG] [PhotoScan] Third"])
    }

    @Test func aLoggerLevelAboveTheSharedOneWins() {
        let lines = Lines<String>()
        var logger = Logging.Logger(label: "Inbox") { label in
            DiagnosticsLogHandler(label: label, minimumLevel: DiagnosticsLogLevel(.debug)) { line, _ in lines.append(line) }
        }
        logger.logLevel = .error

        logger.warning("Dropped")
        logger.error("Kept")

        #expect(lines.values == ["[ERROR] [Inbox] Kept"])
    }
}

private struct ScanError: Error {}

/// Collects what a handler's sink receives; handlers are `Sendable`, so the sink must be too.
private final class Lines<Value: Sendable>: Sendable {
    private let storage = Mutex<[Value]>([])

    var values: [Value] { storage.withLock { $0 } }

    func append(_ value: Value) {
        storage.withLock { $0.append(value) }
    }
}
