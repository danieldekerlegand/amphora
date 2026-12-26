import Foundation

/// Public API. The React Native TurboModule and any native iOS host both bind to this.
///
/// The contract that matters: `ready()` resolves only after reconciliation has run, so a caller
/// that awaits it and then calls `jobs()` sees a registry already joined against the background
/// session — every surviving upload found, adopted or recovered, and every one cancelable.
public actor AmphoraUploader {

    public static let shared = AmphoraUploader()

    private var engine: (any UploadEngine)?
    private var store: (any UploadStore)?
    private var network: NetworkGovernor?
    private var storage: StorageGovernor?
    private var progress: ProgressCoalescer?
    private let completions: SystemCompletions
    private var reconcile: (@Sendable () async throws -> ReconcileReport)?
    private var launch: Task<ReconcileReport, any Error>?

    public init(completions: SystemCompletions = SystemCompletions()) { self.completions = completions }

    // MARK: - Lifecycle

    /// Call from `application(_:didFinishLaunchingWithOptions:)`, before anything else.
    ///
    /// This is not a convention, it is a requirement: iOS may relaunch the app specifically to
    /// deliver background-session events, and if the session and its delegate do not exist by the
    /// time those events are replayed, they are lost and the transfers stall silently.
    public func configure(
        store: any UploadStore,
        emitter: any EventEmitter = NoopEventEmitter(),
        tokenProvider: @escaping @Sendable () async -> String? = { nil }
    ) async {
        guard self.store == nil else { return }

        let storage = StorageGovernor()
        let network = NetworkGovernor()
        await network.start()
        let sources = SourceResolver(storage: storage)
        let sink = EventSinkProxy()
        let progress = ProgressCoalescer { [emitter] jobId, sent, total in
            emitter.progress(jobId: jobId, bytesTransferred: sent, total: total)
        }
        let session = BackgroundSessionManager(events: sink, progress: progress, completions: completions)
        let transport = TransportSelector.select(
            session: session, storage: storage, tokenProvider: tokenProvider
        )
        let engine = DefaultUploadEngine(
            store: store,
            sessionManager: session,
            transport: transport,
            storage: storage,
            network: network,
            sources: sources,
            emitter: emitter
        )
        sink.install(engine)
        let reconciler = Reconciler(
            store: store,
            sessionManager: session,
            transport: transport,
            engine: engine,
            storage: storage,
            isOnline: { await network.status() != .unavailable }
        )

        self.store = store
        self.network = network
        self.storage = storage
        self.progress = progress
        self.engine = engine
        reconcile = {
            let report = try await reconciler.reconcile()
            await engine.completeReady(report)
            Task { await reconciler.deleteRemotes() }
            return report
        }
        _ = try? launched()
    }

    private func launched() throws -> Task<ReconcileReport, any Error> {
        guard let reconcile else { throw AmphoraError.notConfigured }
        if let launch { return launch }
        let new = Task {
            do {
                return try await reconcile()
            } catch {
                launch = nil // whether or not anyone waits for it, or the next to ask would hear of an old failure
                throw error
            }
        }
        launch = new
        return new
    }

    /// Completes when the launch reconciler has finished. Idempotent; safe to await from
    /// several call sites. Throws if the registry could not be read, and the next call tries again.
    @discardableResult
    public func ready() async throws -> ReconcileReport {
        try await launched().value
    }

    /// Bridge for `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    ///
    /// Not optional. If the stored handler is never invoked, iOS first deprioritises and then
    /// stops relaunching the app for background events — the uploads do not fail loudly, they
    /// simply stop making progress, which is far harder to diagnose.
    /// It may be called before `configure` has finished, and at once: there is nothing to await.
    public nonisolated func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundSessionManager.sessionIdentifier else {
            completionHandler()
            return
        }
        completions.add(completionHandler)
    }

    // MARK: - Discovery

    /// The newest first.
    public func jobs() async throws -> [UploadJob] {
        try await store?.all().reversed().map(withProgress) ?? []
    }

    public func job(id: String) async throws -> UploadJob? {
        try await store?.get(id: id).map(withProgress)
    }

    /// The row learns of the bytes only when they stop.
    private func withProgress(_ job: UploadJob) -> UploadJob {
        guard job.state == .uploading, let sent = progress?.peek(jobId: job.id) else { return job }
        var job = job
        job.bytesTransferred = min(sent, job.sizeBytes)
        return job
    }

    /// What the network and the disk allow right now, to show and not to act on: the engine looks for itself.
    /// `freeBytes` is 0 when iOS cannot say. Throws `notConfigured` before `configure`.
    public func conditions() async throws -> Conditions {
        guard let network, let storage else { throw AmphoraError.notConfigured }
        return Conditions(network: await network.status(), freeBytes: await storage.availableForImportantUsage())
    }

    // MARK: - Commands

    private func started() throws -> any UploadEngine {
        guard let engine else { throw AmphoraError.notConfigured }
        return engine
    }

    /// Returns the client-generated job id immediately; the row is durable before this returns.
    /// iOS may not have the upload yet. If the app is suspended before it does, the upload starts when the app next
    /// runs, so a host that adds one in the background should hold on to its background time a little longer.
    public func enqueue(_ request: UploadRequest) async throws -> String {
        let engine = try started()
        let id = try await engine.insert(request)
        // Not waited for: the server can take as long as it likes to answer.
        Task { await engine.dispatch(jobId: id, event: .schedule) }
        return id
    }

    /// This and the commands below throw when the registry cannot be read or written, as on a full disk. The job is
    /// then as it was. So does a call before `configure`.
    public func pause(id: String) async throws { try await started().pause(id: id) }
    public func resume(id: String) async throws { try await started().resume(id: id) }

    /// Works on a job this process has never seen running — the upload URL was persisted before
    /// the first byte, so the remote resource is always reclaimable.
    public func cancel(id: String) async throws { try await started().cancel(id: id) }
    public func retry(id: String) async throws { try await started().retry(id: id) }

    /// From now on this upload may use mobile data too, though not in Low Data Mode. One that waits for Wi-Fi goes
    /// on at once. One that iOS was already sending is taken from it and started again when the network is mobile,
    /// which takes the app: if Wi-Fi goes while the app is suspended, that waits until the app is next opened. One that
    /// was started again goes on only while the app runs: leave the app, and it waits until the app is next opened.
    public func allowMobileData(id: String) async throws { try await started().allowMobileData(id: id) }

    /// Take an upload that is over off `jobs()`: completed, failed, expired or canceled. Any other stays. What a
    /// completed one left on the server stays too; what the others left is deleted. No event follows.
    public func remove(id: String) async throws { try await started().remove(id: id) }
}

public struct Conditions: Sendable {
    public let network: NetworkStatus
    /// What iOS would make room for if the user asked, not only what is empty now.
    public let freeBytes: Int64
}

public enum AmphoraError: Error {
    case notConfigured
}

/// Default sink for hosts that only need the durable command and query API.
public struct NoopEventEmitter: EventEmitter {
    public init() {}
    public func stateChanged(_ job: UploadJob) {}
    public func progress(jobId: String, bytesTransferred: Int64, total: Int64) {}
}

/// Breaks the session/engine construction cycle. The session must exist before the engine so it can
/// receive launch-time callbacks, while the session's delegate needs the engine as its event sink.
private final class EventSinkProxy: UploadEventSink, @unchecked Sendable {
    private let lock = NSLock()
    private var target: (any UploadEventSink)?
    /// A relaunched app is told at once what became of its tasks, possibly before there is an engine.
    private var waiting: [@Sendable (any UploadEventSink) -> Void] = []

    func install(_ target: any UploadEventSink) {
        lock.lock()
        defer { lock.unlock() }
        self.target = target
        waiting.forEach { $0(target) }
        waiting.removeAll()
    }

    func send(jobId: String, task: Int?, event: UploadEvent) {
        pass { $0.send(jobId: jobId, task: task, event: event) }
    }

    func storeResumeData(jobId: String, task: Int?, data: Data) {
        pass { $0.storeResumeData(jobId: jobId, task: task, data: data) }
    }

    func afterReports(_ then: @escaping @Sendable () -> Void) { pass { $0.afterReports(then) } }

    private func pass(_ report: @escaping @Sendable (any UploadEventSink) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if let target { report(target) } else { waiting.append(report) }
    }
}
