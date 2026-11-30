import Foundation

/// Waits for work that cannot stop itself mid-way (Vision's synchronous text
/// recognition, image decoding) and returns as soon as the caller is cancelled
/// instead of when the work happens to finish. Before 1.5.0 stopping the
/// action button's shortcut during recognition waited for the whole pass,
/// which on a slow device can take minutes. The work is cancelled too and
/// its result, when it arrives, is discarded.
enum PromptCancellation {
    static func value<T: Sendable>(of work: Task<T, Error>) async throws -> T {
        try await wait(cancel: { work.cancel() }, result: { await work.result })
    }

    static func value<T: Sendable>(of work: Task<T, Never>) async throws -> T {
        try await wait(cancel: { work.cancel() }, result: { .success(await work.value) })
    }

    private static func wait<T: Sendable>(cancel: @escaping @Sendable () -> Void,
                                          result: @escaping @Sendable () async -> Result<T, Error>) async throws -> T {
        let gate = Gate<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                Task { gate.finish(await result()) }
            }
        } onCancel: {
            cancel()
            gate.finish(.failure(CancellationError()))
        }
    }

    /// Resumes the continuation exactly once, whichever of the work and the
    /// cancellation comes first, even if cancellation came before it was installed.
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Error>?
        private var outcome: Result<T, Error>?
        private var resumed = false

        func install(_ continuation: CheckedContinuation<T, Error>) {
            lock.lock()
            if let outcome, !resumed {
                resumed = true; lock.unlock()
                continuation.resume(with: outcome)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func finish(_ result: Result<T, Error>) {
            lock.lock()
            guard !resumed, outcome == nil || continuation != nil else { lock.unlock(); return }
            if let continuation {
                resumed = true; self.continuation = nil; lock.unlock()
                continuation.resume(with: result)
            } else {
                outcome = result; lock.unlock()
            }
        }
    }
}
