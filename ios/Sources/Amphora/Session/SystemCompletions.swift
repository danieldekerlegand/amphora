import Foundation

/// The handlers iOS gives an app it relaunched, each to be called once, on the main thread, when the session has
/// replayed its events. One that is never called makes iOS stop relaunching the app.
///
/// The handler comes from the app delegate and the end of the events from the session's queue, in either order,
/// and either can come before `configure` has finished. So this exists before there is a session.
public final class SystemCompletions: @unchecked Sendable {

    /// UIKit hands over a bare `() -> Void`. The box is handed on, never shared, and called by one owner once.
    private struct Handler: @unchecked Sendable {
        let call: () -> Void
    }

    private let lock = NSLock()
    private var waiting: [Handler] = []
    private var finishedUnheard: Date?
    /// The two are moments apart in one launch. A handler that comes later than this is for a later launch.
    private let late: TimeInterval

    public init(late: TimeInterval = 30) { self.late = late }

    public func add(_ handler: @escaping () -> Void) {
        let handler = Handler(call: handler)
        lock.lock()
        let isLate = finishedUnheard.map { abs($0.timeIntervalSinceNow) < late } ?? false
        finishedUnheard = nil
        if !isLate { waiting.append(handler) }
        lock.unlock()
        if isLate { DispatchQueue.main.async { handler.call() } }
    }

    /// A handler still to come belongs to these events and not to those that finished before.
    public func eventsArrived() {
        lock.lock()
        finishedUnheard = nil
        lock.unlock()
    }

    public func finished() {
        lock.lock()
        let handlers = waiting
        waiting = []
        finishedUnheard = handlers.isEmpty ? Date() : nil
        lock.unlock()
        for handler in handlers { DispatchQueue.main.async { handler.call() } }
    }
}
