import Amphora
import Foundation

/// The host's two call sites, and what `AmphoraModule.mm` answers JavaScript with.
@objc(AmphoraReactNative)
public final class AmphoraReactNative: NSObject {

    public typealias Resolve = (Any?) -> Void
    public typealias Reject = (String?, String?, Error?) -> Void

    private static let relay = EventRelay()
    private static let launch = Launch()

    // MARK: - The host's app delegate

    /// Call first thing in `application(_:didFinishLaunchingWithOptions:)`. iOS may have started the app only
    /// to say what became of its uploads, and React Native may not run at all then.
    @objc public static func start() { start(tokenProvider: { nil }) }

    /// `tokenProvider` gives the whole `Authorization` header, or nil for none. It is native because uploads
    /// go on while JavaScript does not. Only the first call counts.
    public static func start(tokenProvider: @escaping @Sendable () async -> String?) {
        launch.begin {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            // It does not exist on a new install.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = try SQLiteUploadStore(url: directory.appendingPathComponent("amphora.sqlite"))
            await AmphoraUploader.shared.configure(store: store, emitter: relay, tokenProvider: tokenProvider)
        }
    }

    /// Call from `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    @objc public static func handleBackgroundEvents(identifier: String, completionHandler: @escaping () -> Void) {
        let handler = Once(completionHandler)
        // At once, and not after `start` has done its work: that can take longer than the events do.
        AmphoraUploader.shared.handleBackgroundEvents(identifier: identifier) { handler.call() }
        Task {
            // Nobody else would call it if `start` failed.
            if (try? await uploader()) == nil { await MainActor.run { handler.call() } }
        }
    }

    // MARK: - For AmphoraModule.mm, and public only so that it can see them

    @objc public static func subscribe(_ listener: @escaping ([String: Any]) -> Void) -> Any { relay.add(listener) }
    @objc public static func unsubscribe(_ subscription: Any?) { relay.remove(subscription) }

    @objc public static func ready(resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { js(try await $0.ready()) }
    }

    @objc public static func enqueue(_ request: [String: Any], resolve: @escaping Resolve, reject: @escaping Reject) {
        let request = Result { try uploadRequest(request) }
        answer(resolve, reject) { try await $0.enqueue(request.get()) }
    }

    @objc public static func pause(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.pause(id: id); return nil }
    }

    @objc public static func resume(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.resume(id: id); return nil }
    }

    @objc public static func cancel(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.cancel(id: id); return nil }
    }

    @objc public static func retry(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.retry(id: id); return nil }
    }

    @objc public static func allowMobileData(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.allowMobileData(id: id); return nil }
    }

    @objc public static func remove(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.remove(id: id); return nil }
    }

    @objc public static func job(_ id: String, resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) {
            guard let job = try await $0.job(id: id) else { return NSNull() } // nil would be `undefined` in JavaScript
            return js(job)
        }
    }

    @objc public static func jobs(resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { try await $0.jobs().map(js) }
    }

    @objc public static func conditions(resolve: @escaping Resolve, reject: @escaping Reject) {
        answer(resolve, reject) { js(try await $0.conditions()) }
    }

    /// Starts Amphora if the host forgot to. Uploads then work while the app runs; what iOS reports to an app
    /// it relaunched is lost, because nobody was there to hear it.
    private static func uploader() async throws -> AmphoraUploader {
        if !launch.hasBegun {
            NSLog("Amphora: call AmphoraReactNative.start() in didFinishLaunching, or background uploads stall")
            start()
        }
        try await launch.finished()
        return .shared
    }

    private static func answer(
        _ resolve: @escaping Resolve, _ reject: @escaping Reject,
        _ run: @escaping @Sendable (AmphoraUploader) async throws -> Any?
    ) {
        let resolve = Unchecked(resolve), reject = Unchecked(reject)
        Task {
            do {
                resolve.value(try await run(uploader()))
            } catch {
                let code = error is InvalidRequest || error is InvalidMetadataKey ? "E_REQUEST" : "E_AMPHORA"
                reject.value(code, (error as? LocalizedError)?.errorDescription ?? "\(error)", error)
            }
        }
    }
}

/// React Native's blocks may be called from any thread, and say so nowhere the compiler can see.
private struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// A completion handler that two may call. Only the first counts.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (() -> Void)?
    init(_ handler: @escaping () -> Void) { self.handler = handler }

    func call() {
        lock.lock()
        let handler = self.handler
        self.handler = nil
        lock.unlock()
        handler?()
    }
}

/// The one start of Amphora in this process, and everyone waiting for it.
private final class Launch: @unchecked Sendable {
    private let lock = NSLock()
    private var work: (@Sendable () async throws -> Void)?
    private var task: Task<Void, Error>?

    var hasBegun: Bool { lock.withLock { work != nil } }

    func begin(_ work: @escaping @Sendable () async throws -> Void) {
        lock.withLock {
            guard self.work == nil else { return }
            self.work = work
            task = Task(operation: work)
        }
    }

    /// Whoever asks after a failure has it tried again: a disk may have been full.
    func finished() async throws {
        let current: Task<Void, Error>? = lock.withLock {
            if task == nil, let work { task = Task(operation: work) }
            return task
        }
        do {
            try await current?.value
        } catch {
            lock.withLock { if task == current { task = nil } }
            throw error
        }
    }
}

/// Amphora is configured before React Native exists, and outlives it.
private final class EventRelay: EventEmitter, @unchecked Sendable {
    private final class Subscription { }

    private let lock = NSLock()
    private var listeners: [ObjectIdentifier: (Subscription, ([String: Any]) -> Void)] = [:]

    func add(_ listener: @escaping ([String: Any]) -> Void) -> Any {
        let subscription = Subscription()
        lock.withLock { listeners[ObjectIdentifier(subscription)] = (subscription, listener) }
        return subscription
    }

    func remove(_ subscription: Any?) {
        guard let subscription = subscription as? Subscription else { return }
        lock.withLock { listeners[ObjectIdentifier(subscription)] = nil }
    }

    func send(_ event: [String: Any]) {
        lock.withLock { Array(listeners.values) }.forEach { $0.1(event) }
    }

    func stateChanged(_ job: UploadJob) {
        send(["type": "stateChanged", "job": js(job)])
        if job.state == .completed { send(["type": "completed", "job": js(job)]) }
        if job.state == .failed { send(["type": "failed", "job": js(job)]) }
    }

    func progress(jobId: String, bytesTransferred: Int64, total: Int64) {
        send(["type": "progress", "id": jobId, "bytesTransferred": bytesTransferred, "sizeBytes": total])
    }
}

// MARK: - The shapes in src/types.ts

private struct InvalidRequest: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// `retryWait` here is `RETRY_WAIT` in JavaScript, as it is in Kotlin. `npm run check:types` knows this rule.
private func wireName(_ name: String) -> String {
    if name == ErrorClass.protocolError.rawValue { return "PROTOCOL" }
    return name.reduce(into: "") { $0 += $1.isUppercase ? "_\($1)" : $1.uppercased() }
}

private func milliseconds(_ date: Date?) -> Any {
    date.map { ($0.timeIntervalSince1970 * 1000).rounded() } ?? NSNull()
}

private func js(_ job: UploadJob) -> [String: Any] {
    [
        "id": job.id,
        "groupId": job.groupId ?? NSNull(),
        "sourceUri": job.sourceUri,
        "sourceKind": wireName(job.sourceKind.rawValue),
        "sizeBytes": job.sizeBytes,
        "contentType": job.contentType,
        "endpoint": job.endpoint,
        "metadata": job.metadata,
        "state": wireName(job.state.rawValue),
        "blockReason": job.blockReason.map { wireName($0.rawValue) } ?? NSNull(),
        "errorClass": job.errorClass.map { wireName($0.rawValue) } ?? NSNull(),
        "errorDetail": job.errorDetail ?? NSNull(),
        "bytesTransferred": job.bytesTransferred,
        "serverOffset": job.serverOffset,
        "attemptCount": job.attemptCount,
        "nextAttemptAt": milliseconds(job.nextAttemptAt),
        "createdAt": milliseconds(job.createdAt),
        "updatedAt": milliseconds(job.updatedAt),
        "completedAt": milliseconds(job.completedAt),
    ]
}

private func js(_ conditions: Conditions) -> [String: Any] {
    let network = switch conditions.network {
    case .unavailable: "UNAVAILABLE"
    case .constrained: "LOW_DATA"
    case .expensive: "METERED"
    case .unrestricted: "UNMETERED"
    }
    return ["network": network, "freeBytes": conditions.freeBytes]
}

private func js(_ report: ReconcileReport) -> [String: Any] {
    [
        "adopted": report.adopted, "recovered": report.recovered, "expired": report.expired,
        "failed": report.failed, "orphanedFilesRemoved": report.orphanedFilesRemoved,
    ]
}

/// TypeScript checks these for a host that uses it. For one that does not, this is the first to look.
private func uploadRequest(_ from: [String: Any]) throws -> UploadRequest {
    func required(_ key: String) throws -> String {
        guard let value = from[key] as? String else { throw InvalidRequest(message: "\(key) must be a string") }
        return value
    }
    var request = UploadRequest(
        sourceUri: try required("sourceUri"), endpoint: try required("endpoint"), contentType: try required("contentType")
    )
    for (key, value) in from["metadata"] as? [String: Any] ?? [:] {
        guard let value = value as? String else { throw InvalidRequest(message: "metadata.\(key) must be a string") }
        request.metadata[key] = value
    }
    request.groupId = from["groupId"] as? String
    request.fingerprint = from["fingerprint"] as? String
    switch from["networkPolicy"] as? String {
    case nil, "ANY": break
    case "UNMETERED_ONLY": request.policy.allowsExpensiveNetwork = false
    default: throw InvalidRequest(message: "networkPolicy must be one of ANY, UNMETERED_ONLY")
    }
    if let attempts = from["maxAttempts"] as? NSNumber { request.policy.maxAttempts = attempts.intValue }
    return request
}
