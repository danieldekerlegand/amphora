import Foundation
import os

/// Applies `UploadStateMachine` transitions and performs the effects they declare.
///
/// The split is the point: the machine decides, the engine acts. Nothing here may contain policy —
/// if a decision appears in this file that is not in the machine, the two platforms have begun to
/// drift and the conformance vectors will not catch it.
///
/// Note how much smaller this is than its Kotlin sibling. That is not tidier code, it is iOS doing
/// the work: the system owns retry scheduling, connectivity waiting, and (on 17+) offset
/// management, so the engine mostly starts tasks and records what the delegate reports.
public actor DefaultUploadEngine: UploadEngine {

    private let log = Logger(subsystem: "dev.amphora", category: "engine")
    private let store: any UploadStore
    private let sessionManager: BackgroundSessionManager
    private let transport: any UploadTransport
    private let storage: StorageGovernor
    private let network: NetworkGovernor
    private let sources: SourceResolver
    private let emitter: any EventEmitter
    private let now: @Sendable () -> Date
    /// How often a shut gate is looked at. Only the network reports its own changes.
    private let gateRecheck: TimeInterval
    private var gateTimers: [String: Task<Void, Never>] = [:]

    private var readyContinuations: [CheckedContinuation<ReconcileReport, Never>] = []
    private var readyReport: ReconcileReport?
    /// The newest run of `startTransfer` for each job that has one in progress.
    private var starting: [String: (run: Int, task: Task<Void, Never>)] = [:]
    private var lastRun = 0
    /// Deletions of staged files under way. See `releaseIfOver`.
    private var releasing: [String: Task<Int, Never>] = [:]
    /// The job whose `startTransfer` is the current task, so an event it raises cannot wait for itself.
    @TaskLocal private static var startingJob: String?
    /// Tasks being stopped. A new one for the same job waits, for what the old one leaves to resume with.
    private var stopping: [String: Task<Void, Never>] = [:]
    /// Jobs in CREATING whose task makes a new upload, rather than carry on with one from resume data. A task
    /// of an earlier process is not among them: nothing says which kind it is.
    private var making: Set<String> = []
    /// What the session's delegate reported, per job, in the order it did.
    private let reports = InOrder()

    public init(
        store: any UploadStore,
        sessionManager: BackgroundSessionManager,
        transport: any UploadTransport,
        storage: StorageGovernor,
        network: NetworkGovernor,
        sources: SourceResolver,
        emitter: any EventEmitter,
        now: @escaping @Sendable () -> Date = { Date() },
        gateRecheck: TimeInterval = 60
    ) {
        self.store = store
        self.sessionManager = sessionManager
        self.transport = transport
        self.storage = storage
        self.network = network
        self.sources = sources
        self.emitter = emitter
        self.now = now
        self.gateRecheck = gateRecheck
    }

    // MARK: - Readiness

    public func awaitReady() async -> ReconcileReport {
        if let readyReport { return readyReport }
        return await withCheckedContinuation { readyContinuations.append($0) }
    }

    /// The launch reconciler is done with the registry, so the network may move jobs from here on.
    public func completeReady(_ report: ReconcileReport) async {
        readyReport = report
        readyContinuations.forEach { $0.resume(returning: report) }
        readyContinuations.removeAll()
        await watchNetwork()
    }

    // MARK: - Commands

    public func enqueue(_ request: UploadRequest) async throws -> String {
        let id = try await insert(request)
        await dispatch(jobId: id, event: .schedule)
        return id
    }

    public func insert(_ request: UploadRequest) async throws -> String {
        for key in request.metadata.keys where key.isEmpty || key.contains(" ") || key.contains(",") {
            throw InvalidMetadataKey(key: key)
        }
        let probe = try await sources.probe(request.sourceUri)
        var job = UploadJob(
            id: UUID().uuidString,
            groupId: request.groupId,
            sourceKind: probe.kind,
            sourceUri: request.sourceUri,
            stagedPath: nil,
            sizeBytes: probe.sizeBytes,
            contentType: request.contentType,
            fingerprint: request.fingerprint ?? probe.fingerprint,
            endpoint: request.endpoint,
            uploadUrl: nil,
            uploadExpiresAt: nil,
            metadata: request.metadata,
            state: .pending,
            pauseReason: nil, blockReason: nil, errorClass: nil, errorDetail: nil,
            bytesTransferred: 0, serverOffset: 0, serverOffsetAt: nil,
            attemptCount: 0, nextAttemptAt: nil, reservedBytes: 0,
            ownerToken: nil, leaseExpiresAt: nil,
            taskIdentifier: nil, sessionIdentifier: BackgroundSessionManager.sessionIdentifier,
            policy: request.policy,
            remoteTerminated: true,
            createdAt: now(), updatedAt: now(), completedAt: nil,
            schemaVersion: UploadJob.schemaVersion
        )
        job.fingerprintIsHostSupplied = request.fingerprint != nil
        job.home = NSHomeDirectory()
        // Durable before we return the id, so a crash on the very next line still leaves a job the
        // reconciler can find.
        try await store.insert(job)
        emitter.stateChanged(job)
        return job.id
    }

    public func pause(id: String) async throws { try await apply(.pause, to: id) }
    public func resume(id: String) async throws { try await apply(.resume, to: id) }
    public func cancel(id: String) async throws { try await apply(.cancel, to: id) }
    public func retry(id: String) async throws { try await apply(.retry, to: id) }

    public func allowMobileData(id: String) async throws {
        guard try await store.get(id: id) != nil else { return }
        try await store.update(id: id) { $0.policy.allowsExpensiveNetwork = true }
        await lookAgain(id)
        await replaceIfHeldToWiFi(id)
    }

    /// iOS holds a task to the networks its request allowed when it was made, and says nothing while it waits for one.
    private func replaceIfHeldToWiFi(_ id: String) async {
        guard let job = try? await store.get(id: id), Self.transferring.contains(job.state), job.policy.allowsExpensiveNetwork,
              await network.status() == .expensive, await sessionManager.isHeldToWiFi(jobId: id) else { return }
        await dispatch(jobId: id, event: .blocked(.networkDisallowed))
        await lookAgain(id)
    }

    public func remove(id: String) async throws {
        guard let job = try await store.remove(id: id) else { return }
        await releaseIfOver(id)
        if let url = job.remoteLeftBehind { await deleteStray(url) }
    }

    /// Listed first, so that a later launch asks again if this does not reach the server.
    private func deleteStray(_ uploadUrl: String) async {
        try? await store.addStray(uploadUrl)
        if await transport.deleteUnlessNamed(in: store, uploadUrl) { try? await store.forgetStray(uploadUrl) }
    }

    // MARK: - The reduce loop
    //
    // The store does the read, the reduction and the write in one step. This actor could not: it is
    // free to run another event at every `await`, so a read here and a write later would interleave.

    public func dispatch(jobId: String, event: UploadEvent) async {
        do {
            try await apply(event, to: jobId)
        } catch {
            log.error("\(jobId) + \(String(describing: event)) could not be stored: \(String(describing: error))")
        }
    }

    /// Throws when the store cannot take the event, and then nothing has happened. That is not the same as a job
    /// that is gone, whose remote is deleted below: this one is still wanted.
    private static let stopped: Set<UploadState> = [.paused, .blocked, .retryWait, .failed, .canceled, .expired]

    private func apply(_ event: UploadEvent, to jobId: String) async throws {
        let now = self.now(), log = self.log
        let progress = sessionManager.progress
        let change: @Sendable (UploadJob) -> Transition = { stored in
            var current = stored
            // Where the bytes got to, for the row to say when they stop. A hint, as the row's own number is (I1).
            // On iOS 17 they move before the URL is here, and are not forgotten when it comes.
            let early = current.state == .creating
            // Where a job goes does not hang on it.
            let stopping = Self.stopped.contains(UploadStateMachine.reduce(stored, event, now: now).job.state)
            if let sent = progress.settle(jobId: jobId, stopping: stopping, keep: early), early || current.state == .uploading {
                current.bytesTransferred = min(sent, current.sizeBytes)
            }
            let transition = UploadStateMachine.reduce(current, event, now: now)
            if transition.job == current, transition.effects.isEmpty {
                // Logged, never thrown. A machine that crashes on a surprising event is a machine that
                // loses uploads in the field.
                log.debug("no-op: \(current.state.rawValue) + \(String(describing: event))")
            }
            return transition
        }
        let transition: Transition?
        do {
            transition = try await store.transition(id: jobId, change)
        } catch {
            // The job is as it was. A registry that cannot be read either does not say that it had stopped.
            if let state = (try? await store.get(id: jobId))?.state, Self.stopped.contains(state) {
                _ = progress.settle(jobId: jobId, stopping: true, keep: false)
            } else {
                progress.unsettle(jobId: jobId)
            }
            throw error
        }
        if transition == nil, case let .remoteCreated(url, _) = event {
            // Canceled and removed while the server was making it: this is the only word of it.
            await deleteStray(url)
        }
        guard let transition, !transition.effects.isEmpty else { return }

        // A task of its own, because a transition and its effects are one act. A host whose task is
        // canceled during `enqueue` must not cancel the creation half way and orphan its remote.
        await Task {
            for effect in transition.effects { await run(effect, on: transition.job) }
        }.value
    }

    private func run(_ effect: Effect, on job: UploadJob) async {
        switch effect {
        case .acquireLease, .releaseLease:
            break   // iOS runs one task per job in a system-owned session; the lease guards the
                    // adopt path in the reconciler rather than concurrent runners here.

        case .startTransfer:
            await startTransfer(job.id)

        case .cancelTransfer:
            if job.state == .blocked { watchGate(job.id) }
            await stopTransfer(id: job.id, keepingPlace: job.state != .canceled)
            // Not while a run is making a task: the remainder is that run's, and it clears up itself.
            if starting[job.id] == nil, await !sessionManager.isTransferring(jobId: job.id) {
                await storage.releaseRemainder(jobId: job.id)
            }
            // A resume that landed before the line above took effect found the old task alive and
            // started none, or had its new one canceled. Asked again; it does nothing if one is running.
            if let now = (try? await store.get(id: job.id))?.state, Self.transferring.contains(now) {
                await startTransfer(job.id)
            }

        case let .scheduleRetry(at):
            // No WorkManager equivalent. Background sessions already retry at increasing
            // intervals; this timer only covers explicit backoff while the app is alive.
            // Already past, if the app was suspended since the deadline was set: then at once.
            let delay = max(0, at.timeIntervalSince(now()))
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                await self?.deadlineReached(jobId: job.id, at: at)
            }

        case .reserveSpace:
            break   // performed inline in startTransfer, where the size is actually known

        case .releaseReservation:
            await releaseIfOver(job.id)

        case let .deleteStagedFile(path):
            try? FileManager.default.removeItem(at: job.stagedURL(path))

        case let .terminateRemote(uploadUrl):
            // Offline, or refused, a later launch asks again: for the row's own remote because it keeps
            // remoteTerminated=false, for any other because the transition listed it as a stray.
            // Nothing follows an expired job's, so the launch does not wait for it either.
            if job.state == .expired, readyReport == nil { break }
            if await transport.deleteUnlessNamed(in: store, uploadUrl) {
                try? await store.forgetStray(uploadUrl)
                // The remote just deleted is not always the row's own; see `lateRemote`.
                try? await store.update(id: job.id) { if $0.uploadUrl == uploadUrl { $0.remoteTerminated = true } }
            }

        case .headBeforeResume:
            break   // startTransfer always HEADs first

        case .emit:
            if let fresh = try? await store.get(id: job.id) {
                emitter.stateChanged(fresh)
            }
        }
    }

    private static let transferring: Set<UploadState> = [.preparing, .creating, .uploading]

    public func stopTransfer(id: String, keepingPlace: Bool) async {
        let previous = stopping[id]
        let stop = Task { [sessionManager, store] in
            await previous?.value
            guard keepingPlace else { return await sessionManager.cancel(jobId: id) }
            if let data = await sessionManager.pause(jobId: id) { try? await store.storeResumeData(id: id, data: data) }
        }
        stopping[id] = stop
        await stop.value
        if stopping[id] == stop { stopping[id] = nil }
    }

    /// The timer of a backoff that a pause and resume ended may ring during a later, longer one.
    private func deadlineReached(jobId: String, at deadline: Date) async {
        guard let next = (try? await store.get(id: jobId))?.nextAttemptAt,
              abs(next.timeIntervalSince(deadline)) < 0.001 else { return }
        await dispatch(jobId: jobId, event: .deadlineReached)
    }

    // MARK: - Transfer

    /// One run at a time per job (I8). A pause and a resume in quick succession ask for a second run
    /// while the first is still waiting on the server, and two runs would be two writers on one URL.
    private func startTransfer(_ jobId: String) async {
        // A restarted job. PENDING ignores every event a run produces, so it is scheduled first; that
        // transition asks for this method again and finds the job in PREPARING.
        if let job = try? await store.get(id: jobId), job.state == .pending {
            await dispatch(jobId: jobId, event: .schedule)
            return
        }
        let previous = starting[jobId]?.task
        lastRun += 1
        let run = lastRun
        let task = Task {
            await previous?.value
            await Self.$startingJob.withValue(jobId) { await transfer(jobId) }
            if starting[jobId]?.run == run { starting[jobId] = nil }
        }
        starting[jobId] = (run, task)
        if Self.startingJob != jobId { await task.value }
    }

    /// A run that makes a copy while this is under way waits for it, before the copy or before recording it. One
    /// that starts later has moved the row on, and is seen here. All their copies have the same name.
    @discardableResult
    public func releaseIfOver(_ jobId: String) async -> Int {
        let previous = releasing[jobId]
        let task = Task {
            _ = await previous?.value
            do {
                if let state = try await store.get(id: jobId)?.state, !state.isTerminal, state != .expired { return 0 }
            } catch {
                return 0    // "no such job" and "cannot tell" must not look alike to something that deletes files
            }
            return await storage.release(jobId: jobId)
        }
        releasing[jobId] = task
        let removed = await task.value
        if releasing[jobId] == task { releasing[jobId] = nil }
        return removed
    }

    public func isStarting(id: String) -> Bool { starting[id] != nil }

    private func transfer(_ jobId: String) async {
        await stopping[jobId]?.value
        _ = await releasing[jobId]?.value
        // A job in PREPARING has no task yet, so one that is there is left from before a pause that did not get to
        // stop it. Nothing would hear it end.
        if (try? await store.get(id: jobId))?.state == .preparing, await sessionManager.isTransferring(jobId: jobId) {
            await stopTransfer(id: jobId, keepingPlace: true)
        }
        guard var job = try? await store.get(id: jobId) else { return }
        guard Self.transferring.contains(job.state),
              await !sessionManager.isTransferring(jobId: jobId) else { return }

        if let reason = await checkGates(job) {
            await dispatch(jobId: jobId, event: .blocked(reason))
            // It may have opened before the row said that anyone was waiting for it.
            await lookAgain(jobId)
            return
        }

        // Create on first run. I2: the URL is persisted by the transition before any byte moves.
        if job.uploadUrl == nil {
            guard await sourceIsIntact(job) else {
                await dispatch(jobId: jobId, event: .sourceMissing)
                return
            }
            do {
                guard try await prepare(job) else { return }
            } catch {
                await dispatch(jobId: jobId, event: .transportError(ErrorClass(of: error), detail: "\(error)"))
                return
            }
            // Paused, blocked or canceled while the server was answering.
            guard let created = try? await store.get(id: jobId), created.state == .uploading else { return }
            job = created
        }

        guard let uploadUrl = job.uploadUrl else { return }

        // I1: the server's offset, never our remembered one.
        let offset: Int64
        do {
            offset = try await transport.head(uploadUrl: uploadUrl).offset
        } catch TransportError.gone {
            await dispatch(jobId: jobId, event: .gone)
            return
        } catch {
            await dispatch(jobId: jobId, event: .transportError(ErrorClass(of: error), detail: "\(error)"))
            return
        }

        if offset < job.serverOffset {
            await dispatch(jobId: jobId, event: .offsetDiverged(serverOffset: offset))
            return
        }
        if offset > job.sizeBytes {
            await dispatch(jobId: jobId, event: .transportError(.protocolError, detail: "\(TransportError.unexpectedOffset(actual: offset))"))
            return
        }
        await dispatch(jobId: jobId, event: .offsetAdvanced(serverOffset: offset))
        if offset >= job.sizeBytes {
            await dispatch(jobId: jobId, event: .transportComplete)
            await dispatch(jobId: jobId, event: .serverAck)
            return
        }
        // Asked only while bytes are still owed. A source that vanished after its last byte landed has
        // done its work, and failing the upload then would lose a complete file.
        guard await sourceIsIntact(job) else {
            await dispatch(jobId: jobId, event: .sourceMissing)
            return
        }
        guard let ready = try? await store.get(id: jobId), ready.state == .uploading else { return }

        do {
            // Hands the file to the background session and returns. Completion arrives through the
            // delegate, possibly in a future process — which is the whole point.
            let resumeData = try? await store.takeResumeData(id: jobId)
            try? await store.update(id: jobId) { $0.taskIdentifier = nil }
            let handle = try await transport.startTransfer(job: ready, from: offset, resumeData: resumeData)
            // A remainder is not recorded as the job's staged copy. It is only the end of the source, and
            // the next resume would measure offsets in it as if it were the whole.
            await started(handle, for: jobId)
        } catch let TransportError.remainderStagingDenied(needed) {
            // Pre-iOS-17 only. Wait for space rather than corrupting.
            log.notice("job \(jobId) needs \(needed) bytes to stage a remainder; blocking")
            await dispatch(jobId: jobId, event: .blocked(.remainderStagingDenied))
        } catch {
            await dispatch(jobId: jobId, event: .transportError(ErrorClass(of: error), detail: "\(error)"))
        }
    }

    private func started(_ handle: TransferHandle, for jobId: String) async {
        try? await store.update(id: jobId) { $0.taskIdentifier = handle.taskIdentifier }
        // A pause that landed while the task was being made found nothing to cancel. Nor did a cancel, after which
        // the job may even have been removed.
        let state: UploadState
        do { state = try await store.get(id: jobId)?.state ?? .canceled } catch { return }
        if Self.transferring.contains(state) { return await replaceIfHeldToWiFi(jobId) }
        guard state != .finalizing else { return }
        await stopTransfer(id: jobId, keepingPlace: state != .canceled)
        await storage.releaseRemainder(jobId: jobId)
    }

    /// Stage if the source demands it, announce the source, then create the remote — the order of
    /// `SourcePreparation` in the Kotlin port. A `ph://` asset cannot be seeked, so it must become a
    /// real file first; doing it after `create` would orphan a server resource whenever the
    /// reservation is refused. The reducer, not this method, records the path and flips `sourceKind`.
    ///
    /// Returns false when there is nothing left to start: the job stopped here, or its bytes are on the way.
    private func prepare(_ job: UploadJob) async throws -> Bool {
        let staged: URL?
        let hadCopy = SourceResolver.stagedCopy(job) != nil
        do {
            staged = try await sources.stageIfRequired(job)
        } catch let TransportError.remainderStagingDenied(needed) {
            // Kotlin's `StorageReservationDenied -> SpaceDenied`, typed so the machine blocks instead
            // of creating remotely. Every other staging failure is a transport error to the caller.
            await dispatch(jobId: job.id, event: .spaceDenied(needed: needed))
            return false
        } catch StorageError.stagingDenied {
            await dispatch(jobId: job.id, event: .spaceDenied(needed: job.sizeBytes))
            return false
        }
        // The end of an attempt before this one may have been deleting its copy, which is this one by now.
        _ = await releasing[job.id]?.value
        if let staged, !FileManager.default.fileExists(atPath: staged.path) { throw StorageError.exportFailed }
        // Photos only estimates an asset's size, and says 0 when it has no idea. The copy is what will
        // be sent, so the copy is what gets measured.
        var size = job.sizeBytes
        if let staged {
            guard let measured = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                throw StorageError.exportFailed
            }
            size = Int64(measured)
        }
        await dispatch(jobId: job.id, event: .sourceResolved(
            sizeBytes: size, fingerprint: job.fingerprint, stagedPath: staged?.path
        ))
        // Paused or canceled during the copy, so the announcement was ignored, and a remote created now
        // would belong to a job that never recorded its copy.
        let row = try await store.get(id: job.id)
        guard row?.state == .creating else {
            if row.map({ $0.stagedPath == nil || $0.isTerminal }) ?? true { await storage.release(jobId: job.id) }
            return false
        }
        // An earlier task can have left the upload half sent without its URL ever reaching us: the system
        // had it from the server while the app was not running. What it left names one file, so a new copy
        // is a new upload.
        var resumeData = try? await store.takeResumeData(id: job.id)
        if staged != nil, !hadCopy { resumeData = nil }
        try? await store.update(id: job.id) { $0.taskIdentifier = nil }
        if resumeData == nil { making.insert(job.id) } else { making.remove(job.id) }
        switch try await transport.create(job: row!, resumeData: resumeData) {
        case let .created(remote):
            await dispatch(jobId: job.id, event: .remoteCreated(uploadUrl: remote.uploadUrl, expiresAt: remote.expiresAt))
            return true
        case let .uploading(handle):
            await started(handle, for: job.id)
            return false
        }
    }

    /// The session reports that its request was answered. The server's offset says whether that was the
    /// whole file, and asking is the only acknowledgement there is: nothing else ends FINALIZING.
    private func confirmCompletion(_ jobId: String) async {
        guard let job = try? await store.get(id: jobId), job.state == .finalizing,
              let uploadUrl = job.uploadUrl else { return }
        do {
            let offset = try await transport.head(uploadUrl: uploadUrl).offset
            if offset >= job.sizeBytes {
                await dispatch(jobId: jobId, event: .serverAck)
            } else {
                await dispatch(jobId: jobId, event: .transportError(
                    .transient, detail: "server holds \(offset) of \(job.sizeBytes) bytes"))
            }
        } catch TransportError.gone {
            await dispatch(jobId: jobId, event: .gone)
        } catch {
            await dispatch(jobId: jobId, event: .transportError(ErrorClass(of: error), detail: "\(error)"))
        }
    }

    // MARK: - Gates

    private func checkGates(_ job: UploadJob) async -> BlockReason? {
        // The system already waits for connectivity on background sessions, so this is only about
        // the decisions iOS will not make for us: cellular and Low Data Mode.
        if !(await network.permits(job.policy)) {
            return await network.status() == .unavailable ? .networkUnavailable : .networkDisallowed
        }
        // Not storage. A copy that is made needs no more room, and one that is not is refused when it asks.
        return nil
    }

    private func watchNetwork() async {
        await network.observe { [weak self] _ in
            guard let self else { return }
            Task { await self.networkChanged() }
        }
        await networkChanged()
    }

    private func networkChanged() async {
        for job in (try? await store.unfinished()) ?? [] {
            if job.state == .blocked, job.blockReason == .networkUnavailable || job.blockReason == .networkDisallowed {
                await reevaluateGates(job)
            }
            await replaceIfHeldToWiFi(job.id)
        }
    }

    /// While the app runs. After a relaunch the reconciler looks at every gate anyway.
    private func watchGate(_ jobId: String) {
        gateTimers[jobId]?.cancel()
        gateTimers[jobId] = Task { [weak self, gateRecheck] in
            guard (try? await Task.sleep(nanoseconds: UInt64(gateRecheck * 1_000_000_000))) != nil else { return }
            await self?.lookAtGate(jobId)
        }
    }

    private func lookAtGate(_ jobId: String) async {
        gateTimers[jobId] = nil
        await lookAgain(jobId)
    }

    private func lookAgain(_ jobId: String) async {
        guard let job = try? await store.get(id: jobId), job.state == .blocked else { return }
        await reevaluateGates(job)
    }

    public func reevaluateGates(_ job: UploadJob) async {
        if await checkGates(job) == nil {
            await dispatch(jobId: job.id, event: .gateCleared)
        } else {
            // A block from an earlier process has no timer in this one.
            watchGate(job.id)
        }
    }

    public func sourceIsIntact(_ job: UploadJob) async -> Bool {
        await sources.isIntact(job)
    }
}

// MARK: - Event sink

extension DefaultUploadEngine: UploadEventSink {

    public nonisolated func send(jobId: String, task: Int?, event: UploadEvent) {
        reports.run(jobId) { [self] in await heard(jobId, task, event) }
    }

    public nonisolated func storeResumeData(jobId: String, task: Int?, data: Data) {
        reports.run(jobId) { [self] in
            guard let job = try? await store.get(id: jobId), Self.isCurrent(task, job) else { return }
            try? await store.storeResumeData(id: jobId, data: data)
        }
    }

    public nonisolated func afterReports(_ then: @escaping @Sendable () -> Void) {
        let reports = reports.all()
        let once = Once(then)
        Task {
            for report in reports { await report.value }
            once.call()
        }
        // What a report leads to can wait for a server. iOS gives a relaunched app about 30 seconds.
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            once.call()
        }
    }

    /// The row names no task while one is being made, and its first report can beat the name.
    private static func isCurrent(_ task: Int?, _ job: UploadJob) -> Bool {
        task == nil || job.taskIdentifier == nil || job.taskIdentifier == task
    }

    private func heard(_ jobId: String, _ task: Int?, _ event: UploadEvent) async {
        let known: UploadJob?
        do { known = try await store.get(id: jobId) } catch {
            // Not the same as a job that is gone. Its remote stays.
            log.error("\(jobId) could not be read, so \(String(describing: event)) is lost: \(String(describing: error))")
            return
        }
        guard let job = known, Self.isCurrent(task, job) else {
            // Nobody else will ever know of it.
            if case let .remoteCreated(url, _) = event, url != known?.uploadUrl { await deleteStray(url) }
            return
        }
        switch event {
        case .remoteCreated where job.uploadUrl != nil:
            // Said again in the final answer. Possibly in another spelling, so not deleted if it differs:
            // that could delete the finished upload.
            return
        case .gone where job.state == .creating:
            // When a new one was asked for, it is the endpoint that does not exist. Otherwise it may be the half
            // sent upload that is gone: ask for a new one, which will tell.
            if making.remove(jobId) == nil {
                await dispatch(jobId: jobId, event: .transportError(.transient, detail: "the upload to resume is gone"))
                return
            }
            await dispatch(jobId: jobId, event: .transportError(.fatal, detail: "the endpoint answered 404 or 410"))
            return
        case .transportComplete where job.state == .creating:
            await dispatch(jobId: jobId, event: .transportError(.protocolError, detail: "\(TransportError.missingLocation)"))
            return
        case .transportError, .transportComplete:
            await storage.releaseRemainder(jobId: jobId)
        default:
            break
        }
        await dispatch(jobId: jobId, event: event)
        if event == .transportComplete { await confirmCompletion(jobId) }
    }
}

/// Runs each job's work one piece after another. Separate `Task`s may start in any order, and "created"
/// followed by "complete" must not be heard the other way round.
private final class InOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var last: [String: (Int, Task<Void, Never>)] = [:]
    private var count = 0

    func run(_ key: String, _ work: @escaping @Sendable () async -> Void) {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        let mine = count, previous = last[key]?.1
        last[key] = (mine, Task {
            await previous?.value
            await work()
            self.done(key, mine)
        })
    }

    func all() -> [Task<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        return last.values.map(\.1)
    }

    private func done(_ key: String, _ mine: Int) {
        lock.lock()
        defer { lock.unlock() }
        if last[key]?.0 == mine { last[key] = nil }
    }
}

/// The first call counts.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var work: (@Sendable () -> Void)?
    init(_ work: @escaping @Sendable () -> Void) { self.work = work }

    func call() {
        lock.lock()
        let work = self.work
        self.work = nil
        lock.unlock()
        work?()
    }
}

/// Where host-facing events go. Implemented by the RN bridge and by native iOS hosts.
public protocol EventEmitter: Sendable {
    func stateChanged(_ job: UploadJob)
    func progress(jobId: String, bytesTransferred: Int64, total: Int64)
}
