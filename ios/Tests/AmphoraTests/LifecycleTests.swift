import Foundation
import Amphora

/// Whole jobs through the real engine, store and state machine: what stops them, what a launch finds
/// afterwards, and, for the first two, what actually goes over the wire.
extension UploadPathTests {

    static let lifecycleCases: [(String, () async throws -> Void)] = [
        ("an upload completes over a real connection", uploadCompletesOverTheWire),
        ("a missing source is refused at enqueue", missingSourceIsRefused),
        ("a file: URL with an encoded name is accepted", encodedFileURLIsAccepted),
        ("a host fingerprint is accepted, and a new size still noticed", hostFingerprint),
        ("a photo is as large as its copy, not its estimate", photoSizeIsMeasured),
        ("a remote created while the user cancels is deleted", cancelDuringCreate),
        ("a remote created while the user pauses is kept", pauseDuringCreate),
        ("a pause during the copy creates no remote", pauseDuringCopy),
        ("an enqueue whose caller goes away still starts", callerGoesAway),
        ("pause and resume in quick succession start one transfer", oneTransferAtATime),
        ("retry runs a failed job again", retryRuns),
        ("completion waits for the server's own count", completionIsConfirmed),
        ("launch: killed before the remote existed", recoverUncreated),
        ("launch: the last byte had landed", recoverComplete),
        ("launch: bytes still owed", recoverPartial),
        ("launch: source deleted", recoverSourceDeleted),
        ("launch: remote forgotten, server error, unreachable, offline", recoverFailures),
        ("launch: an expired job waits for the user", recoverExpired),
        ("launch: a job started meanwhile is left alone", recoverLeavesNewWorkAlone),
        ("launch: cleanup spares a copy being made", cleanupSparesCopies),
        ("an interrupted upload resumes with the remainder", interruptedUploadSendsTheRemainder),
    ]

    // MARK: - on the wire

    private static func uploadCompletesOverTheWire() async throws {
        let wire = try Wire()
        let id = try await wire.engine.enqueue(wire.request)
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed, "\(job.state) \(job.errorDetail ?? "") \(wire.server.requests)")
        precondition(wire.server.bytes == wire.content, "the server holds other bytes: \(wire.server.requests)")
    }

    private static func interruptedUploadSendsTheRemainder() async throws {
        let wire = try Wire()
        wire.server.cutNextPatch(after: 100_000)
        let id = try await wire.engine.enqueue(wire.request)
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed, "\(job.state) \(job.errorDetail ?? "") \(wire.server.requests)")
        precondition(wire.server.bytes == wire.content, "the server holds other bytes: \(wire.server.requests)")
    }

    // MARK: - commands

    private static func missingSourceIsRefused() async throws {
        let f = try Fixture()
        for uri in ["/nope/missing.bin", "file:///nope/missing.bin", FileManager.default.temporaryDirectory.path] {
            do {
                _ = try await f.engine.enqueue(f.request(uri))
                preconditionFailure("\(uri) was accepted")
            } catch {}
        }
        let jobs = try await f.store.all()
        precondition(jobs.isEmpty, "a refused source left a job behind")
    }

    private static func encodedFileURLIsAccepted() async throws {
        let f = try Fixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("a b \(UUID().uuidString).bin")
        try f.content.write(to: file)
        let id = try await f.engine.enqueue(f.request(file.absoluteString))
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
    }

    private static func hostFingerprint() async throws {
        let f = try Fixture()
        var request = f.request()
        request.fingerprint = "etag-from-the-host"
        let id = try await f.engine.enqueue(request)
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])

        try Data(count: f.content.count + 1).write(to: f.source)
        await f.engine.pause(id: id)
        await f.engine.resume(id: id)
        let job = try await f.job(id)
        precondition(job.state == .failed && job.errorClass == .sourceGone, "\(job.state)")
    }

    private static func photoSizeIsMeasured() async throws {
        let f = try Fixture(photoEstimate: 0)
        let id = try await f.engine.enqueue(f.request("ph://unknown-size"))
        let job = try await f.job(id)
        precondition(job.sizeBytes == Int64(f.content.count), "size was \(job.sizeBytes)")
        await f.storage.release(jobId: id)
    }

    private static func cancelDuringCreate() async throws {
        let f = try Fixture()
        await f.transport.onCreate { await f.engine.cancel(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request())
        try await f.expect(id, .canceled, calls: ["create", "terminate"])
        let job = try await f.job(id)
        precondition(job.remoteTerminated, "the deletion was not recorded")
    }

    private static func pauseDuringCreate() async throws {
        let f = try Fixture()
        await f.transport.onCreate { await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request())
        try await f.expect(id, .paused, calls: ["create"])
        await f.engine.resume(id: id)
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
    }

    private static func pauseDuringCopy() async throws {
        let f = try Fixture()
        await f.photos.hook.set { await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        try await f.expect(id, .paused, calls: ["export"])
        let part = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        precondition(!FileManager.default.fileExists(atPath: part.path), "a copy nobody recorded was left behind")

        await f.photos.hook.set {}
        await f.engine.resume(id: id)
        try await f.expect(id, .uploading, calls: ["export", "export", "create", "head", "append:0"])
        await f.storage.release(jobId: id)
    }

    private static func callerGoesAway() async throws {
        let f = try Fixture()
        await f.transport.onCreate {
            while !(await f.transport.log.calls.contains("gone")) { await Task.yield() }
            await f.noteCancellation()
        }
        let caller = Task { try await f.engine.enqueue(f.request()) }
        while !(await f.transport.log.calls.contains("create")) { await Task.yield() }
        caller.cancel()
        await f.transport.log.record("gone")
        let id = try await caller.value
        try await f.expect(id, .uploading, calls: ["create", "gone", "head", "append:0"])

        // The same for a cancel: a canceled DELETE would leave the remote behind.
        let canceler = Task {
            while !Task.isCancelled { await Task.yield() }
            await f.engine.cancel(id: id)
        }
        canceler.cancel()
        await canceler.value
        try await f.expect(id, .canceled, calls: ["create", "gone", "head", "append:0", "terminate"])
        let deleted = try await f.job(id).remoteTerminated
        precondition(deleted, "the remote was left behind")
    }

    private static func oneTransferAtATime() async throws {
        let f = try Fixture()
        await f.transport.onHead {
            await f.transport.onHead {}
            let id = await f.onlyJob()
            await f.engine.pause(id: id)
            // Not awaited here: it waits for the run this hook is holding up.
            Task { await f.engine.resume(id: id) }
            while (try? await f.job(id).state) != .uploading { await Task.yield() }
        }
        _ = try await f.engine.enqueue(f.request())
        let id = await f.onlyJob()
        while await f.engine.isStarting(id: id) { await Task.yield() }
        let most = await f.transport.mostAtOnce
        precondition(most == 1, "\(most) runs were talking to the server at once")
    }

    private static func retryRuns() async throws {
        let f = try Fixture()
        let id = try await f.insert(.failed, uploadUrl: nil)
        await f.engine.retry(id: id)
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
    }

    private static func completionIsConfirmed() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        await f.transport.setOffset(.success(4))
        f.engine.send(jobId: id, event: .transportComplete)
        while try await f.job(id).state != .retryWait { await Task.yield() }

        let whole = try await f.insert(.uploading)
        await f.transport.setOffset(.success(Int64(f.content.count)))
        f.engine.send(jobId: whole, event: .transportComplete)
        while try await f.job(whole).state != .completed { await Task.yield() }
    }

    // MARK: - launch

    private static func recoverUncreated() async throws {
        let f = try Fixture()
        let id = try await f.insert(.creating, uploadUrl: nil)
        let report = await f.reconcile()
        precondition(report.recovered == 1)
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
    }

    private static func recoverComplete() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        try FileManager.default.removeItem(at: f.source)      // its work is done
        await f.transport.setOffset(.success(Int64(f.content.count)))
        _ = await f.reconcile()
        try await f.expect(id, .completed, calls: ["head"])
    }

    private static func recoverPartial() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        await f.transport.setOffset(.success(4))
        _ = await f.reconcile()
        try await f.expect(id, .uploading, calls: ["head", "head", "append:4"])
    }

    private static func recoverSourceDeleted() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        try FileManager.default.removeItem(at: f.source)
        let report = await f.reconcile()
        precondition(report.failed == 1)
        try await f.expect(id, .failed, calls: ["head"])
    }

    private static func recoverFailures() async throws {
        let unreachable = URLError(.cannotConnectToHost)
        let cases: [(any Error, Bool, UploadState)] = [
            (TransportError.gone, true, .expired),
            (TransportError.http(503), true, .retryWait),
            (TransportError.http(423), true, .retryWait),
            (TransportError.http(400), true, .failed),
            (unreachable, true, .retryWait),
            (unreachable, false, .blocked),
        ]
        for (error, online, expected) in cases {
            let f = try Fixture()
            let id = try await f.insert(.uploading)
            await f.transport.setOffset(.failure(error))
            _ = await f.reconcile(online: online)
            try await f.expect(id, expected, calls: ["head"])
        }
    }

    private static func recoverExpired() async throws {
        let f = try Fixture()
        let id = try await f.insert(.expired, uploadUrl: nil)
        _ = await f.reconcile()
        try await f.expect(id, .expired, calls: [])
    }

    private static func recoverLeavesNewWorkAlone() async throws {
        let f = try Fixture()
        _ = try await f.insert(.uploading)
        let paused = try await f.insert(.paused)
        // The user resumes the second job while the first is being asked about.
        await f.transport.onHead {
            await f.transport.onHead {}
            await f.engine.resume(id: paused)
        }
        _ = await f.reconcile()
        let appended = await f.transport.appended
        precondition(appended.filter { $0 == paused }.count == 1, "the resumed job was started \(appended)")
    }

    private static func cleanupSparesCopies() async throws {
        let f = try Fixture()
        // Paused, so that recovery leaves it be; its copy exists and no row names it yet.
        let id = try await f.insert(.paused, uploadUrl: nil)
        let directory = try await f.storage.stagingDirectory()
        let copying = directory.appendingPathComponent("\(id).part")
        let stray = directory.appendingPathComponent("\(UUID().uuidString).part")
        for file in [copying, stray] { try Data("x".utf8).write(to: file) }
        defer { try? FileManager.default.removeItem(at: copying) }
        _ = await f.reconcile()
        precondition(FileManager.default.fileExists(atPath: copying.path), "a copy still being made was deleted")
        precondition(!FileManager.default.fileExists(atPath: stray.path), "a file with no job was kept")
    }
}

// MARK: - fixtures

/// The production transport and session over a real socket. Only the session's configuration differs: a
/// command-line process cannot own a background one.
private struct Wire {
    let server: FakeTusServer
    let store: SQLiteUploadStore
    let engine: DefaultUploadEngine
    let content = Data((0..<300_000).map { UInt8($0 % 251) })
    let request: UploadRequest

    init() throws {
        server = try FakeTusServer()
        store = try UploadPathTests.temporaryStore()
        let source = try UploadPathTests.temporaryFile(contents: content)
        var request = UploadRequest(sourceUri: source.path, endpoint: server.endpoint, contentType: "a/b")
        request.policy.allowsConstrainedNetwork = true
        self.request = request

        let sink = LateSink()
        let session = BackgroundSessionManager(
            events: sink, progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral
        )
        let storage = StorageGovernor(capacityProvider: { .max })
        let dialect = RufhDialect()
        engine = DefaultUploadEngine(
            store: store, sessionManager: session,
            transport: NativeResumableTransport(
                session: session, dialect: dialect,
                control: ControlPlaneClient(session: URLSession(configuration: .ephemeral), dialect: dialect)
            ),
            storage: storage, network: NetworkGovernor(initialStatus: .unrestricted),
            sources: SourceResolver(storage: storage), emitter: NoopEventEmitter()
        )
        sink.target = engine
    }

    func wait(for id: String, _ done: (UploadJob) -> Bool) async throws -> UploadJob {
        for _ in 0..<600 {
            if let job = try await store.get(id: id), done(job) { return job }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let state = try await store.get(id: id)?.state
        preconditionFailure("still \(String(describing: state)) after 30 s: \(server.requests)")
    }
}

private final class LateSink: UploadEventSink, @unchecked Sendable {
    var target: DefaultUploadEngine!
    func send(jobId: String, event: UploadEvent) { target.send(jobId: jobId, event: event) }
    func storeResumeData(jobId: String, data: Data) { target.storeResumeData(jobId: jobId, data: data) }
    func noteNativeResumeSupported(jobId: String) { target.noteNativeResumeSupported(jobId: jobId) }
}

private struct Fixture: Sendable {
    let store: SQLiteUploadStore
    let transport = ScriptedTransport()
    let photos: ScriptedPhotos
    let storage: StorageGovernor
    let engine: DefaultUploadEngine
    let source: URL
    let content = Data("0123456789".utf8)

    init(photoEstimate: Int64 = 10) throws {
        store = try UploadPathTests.temporaryStore()
        source = try UploadPathTests.temporaryFile(contents: content)
        photos = ScriptedPhotos(estimate: photoEstimate, bytes: content, log: transport.log)
        storage = StorageGovernor(capacityProvider: { .max }, photos: photos)
        engine = UploadPathTests.makeEngine(store: store, transport: transport, storage: storage, photos: photos)
    }

    func request(_ uri: String? = nil) -> UploadRequest {
        var request = UploadRequest(sourceUri: uri ?? source.path, endpoint: "https://example.test/uploads", contentType: "a/b")
        request.policy.allowsConstrainedNetwork = true
        return request
    }

    func insert(_ state: UploadState, uploadUrl: String? = "https://example.test/uploads/1") async throws -> String {
        let id = UUID().uuidString
        let probe = try await SourceResolver(storage: storage, photos: photos).probe(source.path)
        try await store.insert(UploadJob(
            id: id, groupId: nil, sourceKind: .file, sourceUri: source.path, stagedPath: nil,
            sizeBytes: probe.sizeBytes, contentType: "a/b", fingerprint: probe.fingerprint,
            endpoint: "https://example.test/uploads", uploadUrl: uploadUrl, uploadExpiresAt: nil, metadata: [:],
            state: state, pauseReason: nil, blockReason: nil, errorClass: nil, errorDetail: nil,
            bytesTransferred: 0, serverOffset: 0, serverOffsetAt: nil, attemptCount: 0, nextAttemptAt: nil,
            reservedBytes: 0, ownerToken: nil, leaseExpiresAt: nil, taskIdentifier: nil, sessionIdentifier: nil,
            policy: UploadPolicy(allowsConstrainedNetwork: true), remoteTerminated: uploadUrl == nil,
            createdAt: Date(), updatedAt: Date(), completedAt: nil, schemaVersion: UploadJob.schemaVersion
        ))
        return id
    }

    func reconcile(online: Bool = true) async -> ReconcileReport {
        await Reconciler(
            store: store,
            sessionManager: BackgroundSessionManager(
                events: SilentSink(), progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral
            ),
            transport: transport, engine: engine, storage: storage, isOnline: { online }
        ).reconcile()
    }

    func job(_ id: String) async throws -> UploadJob { try await store.get(id: id)! }

    /// For hooks, which run before `enqueue` has returned the id.
    func onlyJob() async -> String { try! await store.all()[0].id }

    func noteCancellation() async { if Task.isCancelled { await transport.log.record("canceled") } }

    func expect(_ id: String, _ state: UploadState, calls: [String]) async throws {
        let job = try await job(id), seen = await transport.log.calls
        precondition(job.state == state, "state was \(job.state) (\(job.errorDetail ?? "")), expected \(state); calls \(seen)")
        precondition(seen == calls, "calls were \(seen), expected \(calls)")
    }
}

/// Records every call, and runs a hook while the "server" is still answering.
private actor ScriptedTransport: UploadTransport {
    nonisolated let log = CallLog()
    private(set) var appended: [String] = []
    private(set) var mostAtOnce = 0
    private var running = 0
    private var offset: Result<Int64, any Error> = .success(0)
    private var createHook: @Sendable () async -> Void = {}
    private var headHook: @Sendable () async -> Void = {}

    func onCreate(_ hook: @escaping @Sendable () async -> Void) { createHook = hook }
    func onHead(_ hook: @escaping @Sendable () async -> Void) { headHook = hook }
    func setOffset(_ result: Result<Int64, any Error>) { offset = result }

    private func call(_ name: String, _ hook: @Sendable () async -> Void = {}) async {
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        await log.record(name)
        await hook()
        running -= 1
    }

    func create(endpoint: String, sizeBytes: Int64, metadata: [String: String]) async throws -> CreateResult {
        await call("create", createHook)
        return CreateResult(uploadUrl: "https://example.test/uploads/1", expiresAt: nil)
    }

    func head(uploadUrl: String) async throws -> HeadResult {
        await call("head", headHook)
        return HeadResult(offset: try offset.get(), expiresAt: nil)
    }

    func startTransfer(job: UploadJob, from offset: Int64) async throws -> TransferHandle {
        await call("append:\(offset)")
        appended.append(job.id)
        return TransferHandle(taskIdentifier: 1, stagedRemainderPath: nil)
    }

    func terminate(uploadUrl: String) async throws {
        await call("terminate")
        try Task.checkCancellation()
    }
}

private struct ScriptedPhotos: PhotosAssetSource {
    let estimate: Int64
    let bytes: Data
    let log: CallLog
    let hook = Hook()

    func metadata(forLocalIdentifier localIdentifier: String) throws -> PhotosAssetMetadata {
        PhotosAssetMetadata(estimatedSizeBytes: estimate, modificationDate: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func export(localIdentifier: String, to destination: URL) async throws {
        await log.record("export")
        try bytes.write(to: destination)
        await hook.run()
    }

    actor Hook {
        private var body: @Sendable () async -> Void = {}
        func set(_ body: @escaping @Sendable () async -> Void) { self.body = body }
        func run() async { await body() }
    }
}
