import Synchronization

/// A continuation that is resumed exactly once, by whichever of the result or the cancellation comes first.
///
/// `PHImageManager.requestImage` may never call its handler once the request is cancelled, so
/// cancellation resumes the continuation itself; a handler that fires afterwards finds it taken.
final class ResumeOnce<Value>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var isCancelled = false
    }

    private let state = Mutex(State())

    /// Hands over the continuation; resumes it at once with `CancellationError` when cancellation came first.
    func install(_ continuation: CheckedContinuation<Value, any Error>) {
        let cancelled = state.withLock { state -> Bool in
            if state.isCancelled { return true }
            state.continuation = continuation
            return false
        }
        if cancelled { continuation.resume(throwing: CancellationError()) }
    }

    func resume(with result: sending Result<Value, any Error>) {
        take()?.resume(with: result)
    }

    func cancel() {
        let continuation = state.withLock { state in
            state.isCancelled = true
            return state.continuation.take()
        }
        continuation?.resume(throwing: CancellationError())
    }

    private func take() -> CheckedContinuation<Value, any Error>? {
        state.withLock { $0.continuation.take() }
    }
}
