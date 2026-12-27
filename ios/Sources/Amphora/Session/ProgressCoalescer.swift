import Foundation

/// Throttles byte progress to ≤1 Hz per job (state machine I9).
///
/// `didSendBodyData` fires continuously for a multi-GB upload. Forwarding each callback to the
/// host — and across the React Native bridge in particular — saturates it and stalls the UI
/// thread, which presents to the user as the app freezing *because* the upload is working.
public final class ProgressCoalescer: @unchecked Sendable {

    private let interval: TimeInterval
    private let emit: @Sendable (String, Int64, Int64) -> Void
    private let lock = NSLock()
    private var lastEmitted: [String: Date] = [:]
    private var pending: [String: (sent: Int64, total: Int64)] = [:]
    private var newest: [String: Int64] = [:]
    private var settled: [String: Int64] = [:]
    private var stopped: Set<String> = []

    public init(interval: TimeInterval = 1.0, emit: @escaping @Sendable (String, Int64, Int64) -> Void) {
        self.interval = interval
        self.emit = emit
    }

    public func record(jobId: String, bytesSent: Int64, total: Int64) {
        lock.lock()
        guard !stopped.contains(jobId) else { return lock.unlock() }
        pending[jobId] = (bytesSent, total)
        newest[jobId] = bytesSent
        let last = lastEmitted[jobId] ?? .distantPast
        let due = Date().timeIntervalSince(last) >= interval
        if due { lastEmitted[jobId] = Date() }
        lock.unlock()

        if due { emit(jobId, bytesSent, total) }
    }

    /// How far the job got since this was last asked, or with `keep` since it was last asked without.
    ///
    /// In one step with the stop, after which nothing is heard: a task sends on for a moment after its job was paused,
    /// and nobody should hear of more than the row says, nor of anything after the state that ended it.
    func settle(jobId: String, stopping: Bool, keep: Bool) -> Int64? {
        lock.withLock {
            let sent = newest[jobId]
            if stopping {
                stopped.insert(jobId)
                pending[jobId] = nil
            } else {
                stopped.remove(jobId)
            }
            settled[jobId] = sent
            if stopping || !keep { newest[jobId] = nil }
            return sent
        }
    }

    /// The row could not be written, so the job is as it was: not stopped, and as far as it had got.
    func unsettle(jobId: String) {
        lock.withLock {
            stopped.remove(jobId)
            newest[jobId] = newest[jobId] ?? settled[jobId]
        }
    }

    func peek(jobId: String) -> Int64? { lock.withLock { newest[jobId] } }

    /// Always emit the final value, regardless of the throttle — a progress bar stuck at 97%
    /// because the last tick was swallowed is a bug report every single time.
    public func flush(jobId: String) {
        lock.lock()
        let value = pending.removeValue(forKey: jobId)
        lastEmitted.removeValue(forKey: jobId)
        lock.unlock()

        if let value { emit(jobId, value.sent, value.total) }
    }
}
