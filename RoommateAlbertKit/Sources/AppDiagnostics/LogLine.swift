import Logging

extension LogEvent {
    /// The message followed by every metadata pair, sorted by key, so a line reads the same way
    /// in Console and in the Diagnostics report.
    ///
    /// Later sources win: the handler's metadata, then its provider's, then the call site's, and
    /// `error` last.
    func renderedLine(handlerMetadata: Logger.Metadata, provider: Logger.MetadataProvider?) -> String {
        var merged = handlerMetadata
        if let provider {
            merged.merge(provider.get()) { $1 }
        }
        if let metadata {
            merged.merge(metadata) { $1 }
        }
        if let error {
            merged["error"] = "\(error)"
        }
        let pairs = merged.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return ([message.description] + pairs).joined(separator: " ")
    }
}
