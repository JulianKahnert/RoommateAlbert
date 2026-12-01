/// Thrown by an endpoint whose live implementation a later work package still has to write.
public struct NotImplemented: Error, Hashable, Sendable, CustomStringConvertible {
    /// The endpoint that was called, such as `PhotoLibraryClient.photoKit.assets`.
    public var endpoint: String

    public var description: String { "\(endpoint) is not implemented yet" }

    public init(_ endpoint: String) {
        self.endpoint = endpoint
    }
}
