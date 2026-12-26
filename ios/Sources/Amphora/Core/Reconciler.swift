import Foundation
import os

/// The join between the two registries.
///
/// Our store says what *should* be happening. The background `URLSession` — whose tasks survive
/// app termination entirely — says what *is*. Reconciliation is the intersection, and it is the
/// whole answer to "the user closed the app, reopened it, and expects to find their upload".
///
/// Runs once per process start, before the host app is told the module is ready.
/// See docs/reference/persistence-and-recovery.md §5.
public actor Reconciler {

    private let log = Logger(subsystem: "dev.amphora", category: "reconciler")
    private let store: any UploadStore
    private let sessionManager: BackgroundSessionManager
    private let transport: any UploadTransport
    private let engine: any UploadEngine
    private let storage: StorageGovernor
    /// Whether the device has a network at all, which is what tells "offline" from "server down".
    private let isOnline: @Sendable () async -> Bool
    private let now: @Sendable () -> Date

    public init(
        store: any UploadStore,
        sessionManager: BackgroundSessionManager,
        transport: any UploadTransport,
        engine: any UploadEngine,
        storage: StorageGovernor,
        isOnline: @escaping @Sendable () async -> Bool,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.sessionManager = sessionManager
        self.transport = transport
        self.engine = engine
        self.storage = storage
        self.isOnline = isOnline
        self.now = now
    }

    /// Throws if the registry cannot be read: an empty one would leave every upload in it where it is.
    public func reconcile() async throws -> ReconcileReport {
        var adopted = 0, recovered = 0, expired = 0, failed = 0

        // 1–2. Working set, and leases held by a process that no longer exists.
        try? await store.breakStaleLeases(asOf: now())
        let unfinished = try await store.unfinished()

        // 3. What is genuinely still running? On iOS this is the strong case: tasks survive
        //    termination, so a job we left mid-transfer is very often still going.
        var liveByJob: [String: BackgroundSessionManager.LiveTask] = [:]
        for task in await sessionManager.liveTasks() where task.state == .running || task.state == .suspended {
            liveByJob[task.jobId] = task
        }
        // Its job ended, or was removed as well, and the process died before the task was stopped. Nothing else could.
        for id in liveByJob.keys where await isOver(id) { await sessionManager.cancel(jobId: id) }

        // Once for all of them, or a batch the user force-quit would hold up the launch job by job.
        let replayed = DispatchTime.now() + 2
        for job in unfinished {
            if job.state == .creating, job.taskIdentifier != nil, liveByJob[job.id] == nil { await hearOut(job, until: replayed) }
            // Read again: recovery is slow, and commands are open. A job this process has moved or
            // started since is not a leftover of the dead one, and recovering it would start a second
            // writer on its upload URL.
            guard let current = try? await store.get(id: job.id), current.state == job.state,
                  await !engine.isStarting(id: job.id)
            else { continue }

            if let task = liveByJob[job.id] {
                switch current.state {
                case .creating, .uploading, .finalizing, .retryWait:
                    // ADOPT. Do not restart: a live task plus a fresh one is two writers on one upload
                    // URL, which corrupts silently.
                    adopted += 1
                    try? await store.update(id: job.id) { $0.taskIdentifier = task.taskIdentifier }
                    log.debug("adopted live task for job \(job.id)")
                    // The backoff's timer died with the process, and RETRY_WAIT would ignore the task's
                    // completion. Its deadline puts the job where the task is; no second one starts.
                    if current.state == .retryWait {
                        await engine.dispatch(jobId: job.id, event: .deadlineReached)
                    }
                    continue
                default:
                    // The process died between recording a stop and stopping the task, or halfway
                    // through recovery. Nothing in these states hears a task finish.
                    await engine.stopTransfer(id: job.id, keepingPlace: true)
                    // A resume that landed since the read above found that task and started none.
                    if let now = (try? await store.get(id: job.id))?.state, now != current.state,
                       [.preparing, .creating, .uploading].contains(now), await !engine.isStarting(id: job.id),
                       await !sessionManager.isTransferring(jobId: job.id) {
                        await engine.dispatch(jobId: job.id, event: .transportError(.transient, detail: "its old task was stopped"))
                    }
                }
            } else if await sessionManager.isTransferring(jobId: job.id) {
                continue
            }

            // Nothing is sending, so a remainder here belonged to the dead process.
            if await !engine.isStarting(id: job.id) { await storage.releaseRemainder(jobId: job.id) }

            switch current.state {
            case .paused, .expired:
                continue                                   // both wait for the user: resume(), retry()
            case .blocked:
                await engine.reevaluateGates(current)
            default:
                switch await recover(current) {
                case .expired: expired += 1
                case .failed: failed += 1
                case .resumable: recovered += 1
                case .deferred: break
                }
            }
        }

        // 5. Crash-path cleanup (state machine I5).
        // Judged by name, `<jobId>.*`, and not by the path a row records: a copy still being made is
        // recorded only once it is whole.
        var orphans = 0
        for id in Set(((try? await storage.stagedFiles()) ?? []).map { $0.deletingPathExtension().lastPathComponent }) {
            orphans += await engine.releaseIfOver(id)
        }

        return ReconcileReport(
            adopted: adopted, recovered: recovered, expired: expired,
            failed: failed, orphanedFilesRemoved: orphans
        )
    }

    /// The system was creating this upload and has no task for it now, so the task ended while the app was
    /// away. How it ended is still being replayed, and is the only record of the upload's URL: recovering
    /// first would send the whole file again. Nothing comes if the user force-quit the app.
    private func hearOut(_ job: UploadJob, until deadline: DispatchTime) async {
        while DispatchTime.now() < deadline {
            guard (try? await store.get(id: job.id))?.state == .creating else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// False when the registry cannot be read: that is not to know, rather than to know of none.
    private func isOver(_ id: String) async -> Bool {
        do { return try await store.get(id: id)?.state.isTerminal ?? true } catch { return false }
    }

    private func recover(_ job: UploadJob) async -> Recovery {
        await engine.dispatch(jobId: job.id, event: .processStart)      // → .recovering
        // The host got in first, between the read above and this event. Its command stands.
        guard (try? await store.get(id: job.id))?.state == .recovering else { return .deferred }

        // a. Never created remotely — nothing to resume, start clean if the source is still there.
        guard let uploadUrl = job.uploadUrl else {
            guard await engine.sourceIsIntact(job) else { return await sourceMissing(job) }
            await engine.dispatch(jobId: job.id, event: .retry)
            return .resumable
        }
        // b. Server-side lifetime elapsed.
        if let expiresAt = job.uploadExpiresAt, expiresAt < now() {
            await engine.dispatch(jobId: job.id, event: .gone)
            return .expired
        }
        // c. Ask the only authority there is.
        do {
            let head = try await transport.head(uploadUrl: uploadUrl)
            if head.offset > job.sizeBytes { throw TransportError.unexpectedOffset(actual: head.offset) }
            if head.offset < job.serverOffset {              // I7: never resume downward
                await engine.dispatch(jobId: job.id, event: .offsetDiverged(serverOffset: head.offset))
                return .expired
            }
            // d. Asked only while bytes are owed: a source deleted after its last byte landed has done
            // its work, and failing the upload then would lose a complete file.
            if head.offset < job.sizeBytes, await !engine.sourceIsIntact(job) { return await sourceMissing(job) }
            await engine.dispatch(jobId: job.id, event: .offsetAdvanced(serverOffset: head.offset))
            // The offset is the acknowledgement. Nothing else would repeat it.
            if head.offset >= job.sizeBytes { await engine.dispatch(jobId: job.id, event: .serverAck) }
            return .resumable
        } catch TransportError.gone {
            await engine.dispatch(jobId: job.id, event: .gone)
            return .expired
        } catch {
            // An offline launch must still list and cancel jobs; only *resuming* needs network. But
            // with a network, blaming it would wait for a change that is not coming.
            if error is URLError, await !isOnline() {
                await engine.dispatch(jobId: job.id, event: .blocked(.networkUnavailable))
            } else {
                await engine.dispatch(jobId: job.id, event: .transportError(ErrorClass(of: error), detail: "\(error)"))
            }
            return .deferred
        }
    }

    private func sourceMissing(_ job: UploadJob) async -> Recovery {
        await engine.dispatch(jobId: job.id, event: .sourceMissing)
        return .failed
    }

    /// Remotes whose DELETE never landed, because the device was offline at the time. Not part of
    /// `reconcile`: no job waits for these, and a server that refuses them would hold up every launch.
    public func deleteRemotes() async {
        let pending = (try? await store.pendingTerminations()) ?? []
        for job in pending {
            guard let url = job.uploadUrl else { continue }
            if await transport.deleteUnlessNamed(in: store, url) {
                try? await store.update(id: job.id) { $0.remoteTerminated = true }
            }
        }
        for url in (try? await store.strayRemotes()) ?? [] {
            if await transport.deleteUnlessNamed(in: store, url) { try? await store.forgetStray(url) }
        }
    }

    private enum Recovery { case resumable, expired, failed, deferred }
}

public struct ReconcileReport: Sendable, Codable {
    public let adopted: Int
    public let recovered: Int
    public let expired: Int
    public let failed: Int
    public let orphanedFilesRemoved: Int
}
