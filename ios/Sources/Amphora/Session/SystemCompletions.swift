import Foundation

/// The handlers iOS gives an app it relaunched, each to be called once, on the main thread, when the session has
/// replayed its events. One that is never called makes iOS stop relaunching the app.
///
/// The handler comes from the app delegate and the end of the events from the session's queue, in either order,
/// and either can come before `configure` has finished. So this exists before there is a session.
public final class SystemCompletions: @unchecked Sendable {

    /// One end of the events, and the handlers it answers. UIKit hands over a bare `() -> Void`; each is called once.
    private final class Round: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: [() -> Void] = []
        private var isOver = false
        /// The handler and the end are moments apart in one launch. One that comes later is for a later launch.
        var ended: Date?

        func add(_ handler: @escaping () -> Void) {
            lock.lock()
            waiting.append(handler)
            lock.unlock()
            callIfOver()
        }

        func answer() {
            lock.lock()
            isOver = true
            lock.unlock()
            callIfOver()
        }

        private func callIfOver() {
            DispatchQueue.main.async { [self] in
                lock.lock()
                let handlers = isOver ? waiting : []
                if isOver { waiting = [] }
                lock.unlock()
                handlers.forEach { $0() }
            }
        }
    }

    private let lock = NSLock()
    private var current = Round()
    /// The last end, while no handler has come for it.
    private var unheard: Round?
    private let late: TimeInterval

    public init(late: TimeInterval = 30) { self.late = late }

    public func add(_ handler: @escaping () -> Void) {
        lock.lock()
        let isLate = unheard?.ended.map { abs($0.timeIntervalSinceNow) < late } ?? false
        let round = isLate ? unheard! : current
        unheard = nil
        if !isLate { hasHandler = true }
        lock.unlock()
        round.add(handler)
    }

    private var hasHandler = false

    /// A handler still to come belongs to these events and not to those that finished before.
    public func eventsArrived() {
        lock.lock()
        unheard = nil
        lock.unlock()
    }

    /// The events so far are all there are. Returns what answers the handlers that wait for them, for when the app
    /// has dealt with them. A handler for later events is not among those.
    public func finished() -> @Sendable () -> Void {
        lock.lock()
        let round = current
        round.ended = Date()
        unheard = hasHandler ? nil : round
        current = Round()
        hasHandler = false
        lock.unlock()
        return { round.answer() }
    }
}
