import Diagnostics
import Logging
import Models

private let logger = Logger(label: "Diagnostics")

/// Installs the app's log handlers: every label writes to OSLog and to the Diagnostics log file.
///
/// Call it once, first thing at launch; swift-log accepts one bootstrap per process. The
/// Diagnostics file keeps `.info` and up until `BuildEnvironment.detect()` answers or fails, then
/// every build but an App Store one switches it to `.debug`.
public func bootstrapLogging() {
    var setupError: (any Error)?
    do {
        try DiagnosticsLogger.setup()
    } catch {
        setupError = error
    }
    // Without a set-up log file `DiagnosticsLogger.log` trips an assertion, so it gets no lines.
    let writesDiagnostics = setupError == nil
    LoggingSystem.bootstrap { label in
        guard writesDiagnostics else { return OSLogHandler(label: label) }
        return MultiplexLogHandler([OSLogHandler(label: label), DiagnosticsLogHandler(label: label)])
    }
    if let setupError {
        logger.error("Setting up the Diagnostics log failed", error: setupError)
    }
    Task {
        let environment: BuildEnvironment
        do {
            environment = try await BuildEnvironment.detect()
        } catch {
            logger.warning("Detecting the build environment failed", error: error, metadata: .details(of: error))
            environment = .unknown
        }
        DiagnosticsLogLevel.shared.value = environment.diagnosticsLevel
        logger.info("Detected the build environment", metadata: ["environment": "\(environment.rawValue)"])
    }
}
