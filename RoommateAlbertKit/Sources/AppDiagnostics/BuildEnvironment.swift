import Logging
import StoreKit

/// Where the running build came from, as the support report names it.
public enum BuildEnvironment: String, Sendable {
    case debug = "Debug"
    /// A Release build Xcode installed.
    case xcode = "Xcode"
    case testFlight = "TestFlight"
    case appStore = "App Store"
    /// StoreKit had no answer, for example without a network or a signed receipt.
    case unknown = "Unknown"

    public init(_ environment: AppStore.Environment) {
        switch environment {
        case .production:
            self = .appStore

        case .sandbox:
            self = .testFlight

        case .xcode:
            self = .xcode

        default:
            self = .unknown
        }
    }

    /// Only App Store users' reports leave debug lines out. `.unknown` keeps them, because
    /// `AppTransaction.shared` can keep failing in a TestFlight build.
    public var diagnosticsLevel: Logger.Level {
        switch self {
        case .debug, .xcode, .testFlight, .unknown:
            return .debug

        case .appStore:
            return .info
        }
    }

    /// `.debug` in a DEBUG build; otherwise what the app transaction says.
    ///
    /// Throws what `AppTransaction.shared` throws.
    public static func detect() async throws -> BuildEnvironment {
        #if DEBUG
            return .debug
        #else
            // Only the environment is read, and a forged one changes no more than the log level.
            return try await BuildEnvironment(AppTransaction.shared.unsafePayloadValue.environment)
        #endif
    }
}
