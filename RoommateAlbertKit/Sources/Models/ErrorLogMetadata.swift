import Foundation
import Logging

extension Logger.Metadata {
    /// The metadata of a failure's log line: what `error:` alone leaves out.
    ///
    /// swift-log renders `error:` with `"\(error)"`, and StoreKit's `StoreKitError.unknown` prints
    /// as `unknown`, without its type, domain or underlying error.
    public static func details(of error: any Error) -> Logger.Metadata {
        let bridged = error as NSError
        var metadata: Logger.Metadata = [
            "errorType": "\(String(reflecting: type(of: error)))",
            "description": "\(String(describing: error))",
            "localizedDescription": "\(error.localizedDescription)",
            "errorDomain": "\(bridged.domain)",
            "errorCode": "\(bridged.code)"
        ]
        if let underlying = bridged.userInfo[NSUnderlyingErrorKey] as? NSError {
            metadata["underlyingDomain"] = "\(underlying.domain)"
            metadata["underlyingCode"] = "\(underlying.code)"
            metadata["underlyingDescription"] = "\(underlying.localizedDescription)"
        }
        return metadata
    }
}
