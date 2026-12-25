import Foundation

/// Applies `UploadStateMachine` transitions and performs the effects they declare.
///
/// The split is the point: the machine decides, the engine acts. Everything here is IO and
/// therefore untestable-by-inspection, which is exactly why none of it may contain policy.
public protocol UploadEngine: Actor {
    func awaitReady() async -> ReconcileReport

    func enqueue(_ request: UploadRequest) async throws -> String
    func pause(id: String) async
    func resume(id: String) async
    func cancel(id: String) async
    func retry(id: String) async
    func allowMobileData(id: String) async
    func remove(id: String) async

    /// Feed an event through the machine, persist the new row, run the effects, emit to hosts.
    func dispatch(jobId: String, event: UploadEvent) async

    /// Re-check network/storage/power for a blocked job and unblock if the gate has cleared.
    func reevaluateGates(_ job: UploadJob) async

    /// Stop the job's task and wait until it has. `keepingPlace` saves what the system needs to go on.
    func stopTransfer(id: String, keepingPlace: Bool) async

    /// Whether this process is already preparing or starting the job. Such a job is not a leftover.
    func isStarting(id: String) async -> Bool

    /// Deletes what is staged for the job, unless it still has a use for it. Says how many files that was.
    @discardableResult func releaseIfOver(_ jobId: String) async -> Int

    /// Cheap existence + fingerprint check. Deliberately not a content hash.
    func sourceIsIntact(_ job: UploadJob) async -> Bool
}

/// Where session-delegate callbacks land. Kept as a protocol so `BackgroundSessionManager` does
/// not depend on the engine's concrete type — the delegate must be constructible at launch,
/// before the rest of the graph exists.
///
/// Every report names the task it came from, because a job outlives its tasks: a report from one that
/// has since been replaced says nothing about the upload now running.
public protocol UploadEventSink: Sendable {
    func send(jobId: String, task: Int?, event: UploadEvent)
    func storeResumeData(jobId: String, task: Int?, data: Data)
    /// Calls back once everything reported before is dealt with, or after some seconds if that takes long.
    func afterReports(_ then: @escaping @Sendable () -> Void)
}

public extension UploadEventSink {
    func send(jobId: String, event: UploadEvent) { send(jobId: jobId, task: nil, event: event) }
}

public struct UploadRequest: Sendable {
    public var sourceUri: String
    public var endpoint: String
    public var contentType: String
    public var metadata: [String: String] = [:]
    public var groupId: String?
    public var policy: UploadPolicy = .init()
    /// Override when the host app can do better than (uri, size, mtime) — e.g. an editable source.
    public var fingerprint: String?

    public init(sourceUri: String, endpoint: String, contentType: String) {
        self.sourceUri = sourceUri
        self.endpoint = endpoint
        self.contentType = contentType
    }
}

/// tus separates keys with commas and ends them with a space. Refused at `enqueue`, not at every attempt after it.
public struct InvalidMetadataKey: Error, LocalizedError {
    public let key: String
    public var errorDescription: String? { "a metadata key cannot be sent: \"\(key)\"" }
}
