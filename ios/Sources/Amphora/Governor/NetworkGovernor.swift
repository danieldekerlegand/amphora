import Foundation
import Network

/// Network state as a policy input, not an error source.
///
/// Note the division of labour with the background session: the *system* already waits for
/// connectivity and retries background tasks on its own. This governor exists for the decisions
/// iOS will not make for us — whether an expensive (cellular) or constrained (Low Data Mode)
/// path is acceptable for this particular job's policy.
public actor NetworkGovernor {

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.amphora.network")
    private var current: NetworkStatus
    /// False between `start()` and the monitor's first report, when nothing is known yet. Answering
    /// "unavailable" then would block every job of a launch that is perfectly online.
    private var isSettled = true
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var observers: [@Sendable (NetworkStatus) -> Void] = []

    public init(initialStatus: NetworkStatus = .unavailable) {
        current = initialStatus
    }

    /// The capture stays **weak**, and that is the whole point of the two lines rather than one.
    ///
    /// The actor owns the monitor, so a strong `self` in `pathUpdateHandler` is a retain cycle —
    /// and not one `stop()` breaks, since `cancel()` does not clear the handler. `guard let self`
    /// then binds an immutable `self` for the `Task` to capture: the older compiler CI builds with
    /// rejects `Task { await self?.update(...) }` outright ("reference to captured var 'self' in
    /// concurrently-executing code") because the optional produced by a weak capture is a *var*.
    /// Promoting it to a `let` first is the fix; dropping `weak` would also compile, and leak.
    ///
    /// The `Task` holding `self` strongly for the duration of one update is correct and is not the
    /// cycle: it keeps the actor alive long enough to finish applying a path change it was handed.
    public func start() {
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self else { return }
            Task { await self.pathChanged() }
        }
        isSettled = false
        monitor.start(queue: queue)
    }

    public func stop() { monitor.cancel() }

    public func status() async -> NetworkStatus {
        if !isSettled { await withCheckedContinuation { waiters.append($0) } }
        return current
    }

    public func observe(_ handler: @escaping @Sendable (NetworkStatus) -> Void) {
        observers.append(handler)
    }

    /// Reads the path anew. The tasks that lead here need not run in the order they were made, and with the
    /// path each was told of, an old one could stand until the next change.
    private func pathChanged() {
        let path = monitor.currentPath
        let next: NetworkStatus
        switch path.status {
        case .satisfied:
            // `isExpensive` covers cellular and personal hotspot; `isConstrained` is Low Data Mode.
            // A Wi-Fi → cellular handover flips these without the path ever becoming unsatisfied,
            // so policy must be re-evaluated here and not only on connect/disconnect.
            next = path.isConstrained ? .constrained : (path.isExpensive ? .expensive : .unrestricted)
        default:
            next = .unavailable
        }
        changed(to: next)
    }

    /// What the monitor reports; a host with a better source of truth may say so itself.
    public func changed(to next: NetworkStatus) {
        isSettled = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
        guard next != current else { return }
        current = next
        observers.forEach { $0(next) }
    }

    public func permits(_ policy: UploadPolicy) async -> Bool {
        switch await status() {
        case .unavailable: return false
        case .constrained: return policy.allowsConstrainedNetwork
        case .expensive: return policy.allowsExpensiveNetwork
        case .unrestricted: return true
        }
    }
}

public enum NetworkStatus: Sendable { case unavailable, constrained, expensive, unrestricted }
