extension Clock where Duration == Swift.Duration {
    /// Runs `work` and returns its result with how long it took on this clock, for log lines.
    ///
    /// `measure(_:)` returns only the duration; this also hands back what `work` produced.
    public func timed<T>(_ work: () async throws -> T) async rethrows -> (result: T, duration: Duration) {
        let start = now
        let result = try await work()
        return (result, start.duration(to: now))
    }
}
