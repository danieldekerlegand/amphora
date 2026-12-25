import Foundation
import Amphora

/// Why the vectors are not loaded by a relative path.
///
/// `Tests/Conformance/vectors.json` is the ONE file both ports read, and its whole job is to
/// stop the Swift and Kotlin state machines drifting apart. Reaching it as a repo-root-relative
/// path made the caller's working directory a hidden precondition of the suite: `swift run
/// AmphoraPathTests` from `ios/` died with NSCocoaErrorDomain 260, which reads as a broken
/// machine rather than as a red test. `#filePath` is baked in at compile time and is the one
/// anchor that does not move when the caller does, so the search walks up from this source file
/// until it finds the fixture. `ConformanceVectorsTest.kt` anchors the same way (via the
/// `amphora.repoRoot` system property Gradle injects), against the same single file.
enum ConformanceVectorsError: Error, LocalizedError, CustomStringConvertible {
    case notFound(searched: [String])
    case unreadable(path: String, underlying: Error)
    case malformed(path: String, detail: String)

    var description: String {
        switch self {
        case .notFound(let searched):
            return """
            conformance vectors not found. Looked for \(ConformanceVectors.relativePath) at each \
            ancestor of \(#filePath):
            \(searched.map { "  - \($0)" }.joined(separator: "\n"))
            """
        case .unreadable(let path, let underlying):
            return "conformance vectors at \(path) could not be read: \(underlying)"
        case .malformed(let path, let detail):
            return "conformance vectors at \(path) are malformed: \(detail)"
        }
    }

    var errorDescription: String? { description }
}

enum ConformanceVectors {
    static let relativePath = "Tests/Conformance/vectors.json"

    /// Locate the fixture by walking up from this source file. Independent of the process's
    /// working directory by construction.
    static func fileURL() throws -> URL {
        var searched: [String] = []
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while true {
            let candidate = directory.appendingPathComponent(relativePath)
            searched.append(candidate.path)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        throw ConformanceVectorsError.notFound(searched: searched)
    }

    /// Load and shape-check the fixture. Every failure here is a thrown, legible error rather
    /// than a trap: a missing or half-written fixture must fail the suite, and it must never be
    /// mistaken for "the vectors ran and agreed".
    static func load() throws -> (url: URL, schemaVersion: Int, vectors: [[String: Any]], root: [String: Any]) {
        let url = try fileURL()
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ConformanceVectorsError.unreadable(path: url.path, underlying: error)
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ConformanceVectorsError.malformed(path: url.path, detail: "\(error)")
        }
        guard let root = parsed as? [String: Any] else {
            throw ConformanceVectorsError.malformed(path: url.path, detail: "top level is not an object")
        }
        guard let schemaVersion = root["schemaVersion"] as? Int else {
            throw ConformanceVectorsError.malformed(path: url.path, detail: "missing integer `schemaVersion`")
        }
        guard let vectors = root["vectors"] as? [[String: Any]] else {
            throw ConformanceVectorsError.malformed(path: url.path, detail: "missing array `vectors`")
        }
        guard !vectors.isEmpty else {
            throw ConformanceVectorsError.malformed(path: url.path, detail: "`vectors` is empty — zero vectors is a failure, not a pass")
        }
        return (url, schemaVersion, vectors, root)
    }
}

extension UploadPathTests {
    /// The fixture's shape is asserted, never discovered.
    ///
    /// A test runner that discovers zero tests is a failure, not a pass, and the same holds for a
    /// vector suite: a truncated or half-written `vectors.json` must go red rather than quietly
    /// report a full run over a fraction of the rows. These numbers live in the test rather than
    /// in the fixture, so a fixture rewritten by a generator cannot rewrite its own expectations
    /// along with it. `ConformanceVectorsTest.kt` carries the identical three.
    static let expectedSchemaVersion = 3
    static let expectedVectorCount = 76

    /// `Enqueue` is the one event that creates a job rather than reducing one, so it has no
    /// `reduce` call to exercise and is counted instead of run. Asserting how many were skipped
    /// closes the hole a bare `continue` leaves: without it, a fixture whose rows had all
    /// degenerated to `Enqueue` would skip all forty, reduce nothing, and still pass.
    static let expectedUnreducedCount = 1

    /// Returns the number of vectors actually put through `reduce`, so the suite's summary line
    /// is a count of work done rather than a literal.
    @discardableResult
    static func conformanceVectors() throws -> Int {
        let (url, schemaVersion, vectors, _) = try ConformanceVectors.load()
        precondition(schemaVersion == expectedSchemaVersion, "expected vectors schemaVersion \(expectedSchemaVersion), got \(schemaVersion)")
        // Assert the count BEFORE reducing anything. A fixture truncated to eighteen rows should
        // fail as "expected 40 vectors, got 18", not as whichever unrelated assertion those
        // eighteen happen to trip over first.
        precondition(vectors.count == expectedVectorCount, "expected \(expectedVectorCount) vectors in \(url.path), got \(vectors.count)")

        var reduced = 0
        var unreduced = 0
        var seen: Set<String> = []
        for vector in vectors {
            let id = vector["id"] as! String
            let given = vector["given"] as! [String: Any]
            let event = vector["event"] as! [String: Any]
            let expect = vector["expect"] as! [String: Any]
            // Run through the engine instead, by `row01EnqueueInsertsAPendingJob`.
            if event["type"] as! String == "Enqueue" { unreduced += 1; continue }
            reduced += 1
            let before = makeJob(given)
            let transition = UploadStateMachine.reduce(before, makeEvent(event), now: vectorNow)
            precondition(expect["state"] != nil && expect["effects"] != nil, "\(id) must state both `state` and `effects`")
            for key in expect.keys.sorted() { assertExpectation(id, key, expect[key]!, before, transition) }
            for effect in expect["effects"] as! [String] { seen.insert(String(effect.split(separator: ":")[0])) }
        }

        precondition(unreduced == expectedUnreducedCount, "expected \(expectedUnreducedCount) non-reducing (Enqueue) vector, got \(unreduced) — a growing count means rows stopped being exercised")
        precondition(reduced == expectedVectorCount - expectedUnreducedCount, "expected \(expectedVectorCount - expectedUnreducedCount) vectors put through UploadStateMachine.reduce, got \(reduced) — 'ran 0 vectors' is a failure, not a pass")
        precondition(seen == emittedEffects, "effects covered by at least one row: \(seen.sorted()), expected \(emittedEffects.sorted())")
        return reduced
    }

    private static let vectorNow = Date(timeIntervalSince1970: 0.010)

    /// Every effect the machine can emit. `reserveSpace` is declared but no transition produces it.
    private static let emittedEffects: Set<String> = [
        "ACQUIRE_LEASE", "RELEASE_LEASE", "RELEASE_RESERVATION", "DELETE_STAGED_FILE", "HEAD_BEFORE_RESUME",
        "TERMINATE_REMOTE", "START_TRANSFER", "CANCEL_TRANSFER", "SCHEDULE_RETRY", "EMIT",
    ]

    /// A key this port does not know fails: a fixture may not state something a port quietly ignores.
    static func requireOnly(_ id: String, _ expect: [String: Any], _ known: Set<String>) {
        let unknown = Set(expect.keys).subtracting(known)
        precondition(unknown.isEmpty, "\(id): expect keys not asserted by this port: \(unknown.sorted())")
    }

    private static func assertExpectation(
        _ id: String, _ key: String, _ value: Any, _ before: UploadJob, _ transition: Transition
    ) {
        let job = transition.job
        func equal<T: Equatable>(_ actual: T, _ expected: T) {
            precondition(actual == expected, "\(id): \(key) was \(actual), expected \(expected)")
        }
        let string = value as? String           // JSON null arrives as NSNull, which is nil here
        switch key {
        case "state": equal(job.state, UploadState(rawValue: string!.camelcased())!)
        case "effects": equal(transition.effects.map { describe($0, job) }, value as! [String])
        case "serverOffset": equal(job.serverOffset, Int64(value as! Int))
        case "bytesTransferred": equal(job.bytesTransferred, Int64(value as! Int))
        case "attemptCount": equal(job.attemptCount, value as! Int)
        case "sizeBytes": equal(job.sizeBytes, Int64(value as! Int))
        case "fingerprint": equal(job.fingerprint, string!)
        case "uploadUrl": equal(job.uploadUrl, string)
        case "stagedPath": equal(job.stagedPath, string)
        case "uploadExpiresAt": equal(job.uploadExpiresAt, date(value as? Int))
        case "blockReason": equal(job.blockReason, string.map { BlockReason(rawValue: $0.camelcased())! })
        case "pauseReason": equal(job.pauseReason, string.map { PauseReason(rawValue: $0.camelcased())! })
        case "errorClass": equal(job.errorClass, string.map(errorClass))
        case "remoteTerminated": equal(job.remoteTerminated, value as! Bool)
        case "noOp": equal(job == before && transition.effects.isEmpty, value as! Bool)
        case "terminateRemote":
            equal(transition.effects.contains { if case .terminateRemote = $0 { return true }; return false }, value as! Bool)
        case "requiredEffects":
            let effects = transition.effects.map { describe($0, job) }
            for required in value as! [String] { precondition(effects.contains(required), "\(id): \(key) \(required)") }
        default: preconditionFailure("\(id): expect key `\(key)` is not asserted by this port")
        }
    }

    /// The fixture's name for an effect. A job id that is not the vector's own is part of the name, so it fails.
    private static func describe(_ effect: Effect, _ job: UploadJob) -> String {
        func foreign(_ jobId: String) -> String { jobId == job.id ? "" : "@\(jobId)" }
        switch effect {
        case .acquireLease: return "ACQUIRE_LEASE"
        case .releaseLease: return "RELEASE_LEASE"
        case let .reserveSpace(bytes): return "RESERVE_SPACE:\(bytes)"
        case .releaseReservation: return "RELEASE_RESERVATION"
        case let .deleteStagedFile(path): return "DELETE_STAGED_FILE:\(path)"
        case .headBeforeResume: return "HEAD_BEFORE_RESUME"
        case let .terminateRemote(url): return "TERMINATE_REMOTE:\(url)"
        case let .startTransfer(jobId): return "START_TRANSFER" + foreign(jobId)
        case let .cancelTransfer(jobId): return "CANCEL_TRANSFER" + foreign(jobId)
        case let .scheduleRetry(at):
            precondition(at == job.nextAttemptAt, "the scheduled retry and the stored deadline differ")
            return "SCHEDULE_RETRY:+\(Int((at.timeIntervalSince(vectorNow) * 1000).rounded()))"
        case let .emit(jobId, state): return "EMIT:\(state.rawValue.screamingSnake())" + foreign(jobId)
        }
    }

    private static func date(_ milliseconds: Int?) -> Date? {
        milliseconds.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    /// The fixture says PROTOCOL where this port says `protocolError`, `protocol` being a keyword.
    private static func errorClass(_ name: String) -> ErrorClass {
        name == "PROTOCOL" ? .protocolError : ErrorClass(rawValue: name.camelcased())!
    }

    private static let givenKeys: Set<String> = [
        "state", "sizeBytes", "uploadUrl", "stagedPath", "blockReason", "pauseReason", "serverOffset",
        "attemptCount", "maxAttempts", "nextAttemptAt", "remoteTerminated", "errorClass",
    ]

    private static let eventKeys: [String: Set<String>] = [
        "SourceResolved": ["sizeBytes", "fingerprint", "stagedPath"],
        "SpaceDenied": ["needed"],
        "RemoteCreated": ["uploadUrl", "expiresAt"],
        "OffsetAdvanced": ["serverOffset"],
        "OffsetDiverged": ["serverOffset"],
        "TransportError": ["errorClass", "detail"],
        "Blocked": ["blockReason"],
        "Gone": ["status"],
    ]

    private static func makeJob(_ given: [String: Any]) -> UploadJob {
        let unknown = Set(given.keys).subtracting(givenKeys)
        precondition(unknown.isEmpty, "given keys not read by this port: \(unknown.sorted())")
        let now = Date(timeIntervalSince1970: 0)
        let state = UploadState(rawValue: (given["state"] as? String ?? "PENDING").camelcased())!
        return UploadJob(id: "vector", groupId: nil, sourceKind: .file, sourceUri: "vector", stagedPath: given["stagedPath"] as? String,
            sizeBytes: Int64(given["sizeBytes"] as? Int ?? 1000), contentType: "application/octet-stream", fingerprint: "vector", endpoint: "https://example.test",
            uploadUrl: given["uploadUrl"] as? String, uploadExpiresAt: nil, metadata: [:], state: state,
            pauseReason: (given["pauseReason"] as? String).flatMap { PauseReason(rawValue: $0.camelcased()) },
            blockReason: (given["blockReason"] as? String).flatMap { BlockReason(rawValue: $0.camelcased()) }, errorClass: (given["errorClass"] as? String).map(errorClass), errorDetail: nil,
            bytesTransferred: 0, serverOffset: Int64(given["serverOffset"] as? Int ?? 0), serverOffsetAt: nil,
            attemptCount: given["attemptCount"] as? Int ?? 0, nextAttemptAt: date(given["nextAttemptAt"] as? Int), reservedBytes: 0, ownerToken: nil, leaseExpiresAt: nil,
            taskIdentifier: nil, sessionIdentifier: nil, policy: UploadPolicy(maxAttempts: given["maxAttempts"] as? Int ?? 12), remoteTerminated: given["remoteTerminated"] as? Bool ?? true,
            createdAt: now, updatedAt: now, completedAt: nil, schemaVersion: UploadJob.schemaVersion)
    }

    private static func makeEvent(_ value: [String: Any]) -> UploadEvent {
        let type = value["type"] as! String
        let unknown = Set(value.keys).subtracting(eventKeys[type] ?? []).subtracting(["type"])
        precondition(unknown.isEmpty, "\(type): event keys not read by this port: \(unknown.sorted())")
        switch type {
        case "Schedule": return .schedule
        case "SourceResolved": return .sourceResolved(sizeBytes: Int64(value["sizeBytes"] as! Int), fingerprint: value["fingerprint"] as! String, stagedPath: value["stagedPath"] as? String)
        case "SourceMissing": return .sourceMissing
        case "SpaceDenied": return .spaceDenied(needed: Int64(value["needed"] as! Int))
        case "RemoteCreated": return .remoteCreated(uploadUrl: value["uploadUrl"] as! String, expiresAt: date(value["expiresAt"] as? Int))
        case "OffsetAdvanced": return .offsetAdvanced(serverOffset: Int64(value["serverOffset"] as! Int))
        case "TransportComplete": return .transportComplete
        case "ServerAck": return .serverAck
        case "TransportError": return .transportError(errorClass(value["errorClass"] as! String), detail: value["detail"] as? String)
        case "Blocked": return .blocked(BlockReason(rawValue: (value["blockReason"] as! String).camelcased())!)
        case "Pause": return .pause
        case "Gone": return .gone
        case "OffsetDiverged": return .offsetDiverged(serverOffset: Int64(value["serverOffset"] as! Int))
        case "DeadlineReached": return .deadlineReached
        case "GateCleared": return .gateCleared
        case "Resume": return .resume
        case "Retry": return .retry
        case "Cancel": return .cancel
        case "ProcessStart": return .processStart
        case "AttemptsExhausted": return .attemptsExhausted
        default: fatalError("unknown vector event")
        }
    }
}

private extension String {
    func camelcased() -> String { split(separator: "_").enumerated().map { $0.offset == 0 ? $0.element.lowercased() : $0.element.capitalized }.joined() }

    func screamingSnake() -> String { reduce(into: "") { $0 += $1.isUppercase ? "_\($1)" : $1.uppercased() } }
}

// MARK: - I6, the commitment that is not a state transition

extension UploadPathTests {
    /// I6 — "no chunk temp file outlives a transport attempt" — is the design claim with the
    /// largest consequence and the least protection. It is stated in `README.md`, in
    /// `state-machine.md` §4, and in both transports' doc comments; until these vectors it was
    /// checked nowhere. A port that stages "just the remainder" satisfies every transition vector
    /// in the fixture while taking peak extra storage from about zero to the size of the file, and
    /// reintroduces the class of bug — the OS reclaiming a cache file mid-transfer — that this
    /// design exists to retire.
    ///
    /// The rows are shared with Kotlin; the observation is necessarily port-specific. Here it is
    /// what `NativeResumableTransport` hands the background session: the original file, never a
    /// slice of it, with the remaining byte count as the expectation. `ConformanceVectorsTest.kt`
    /// makes the equivalent observation of `RangeRequestBody` streaming to its sink.
    static let expectedI6VectorCount = 3

    @discardableResult
    static func i6NoChunkTempFileVectors() async throws -> Int {
        let (url, _, _, root) = try ConformanceVectors.load()
        guard let section = root["transportInvariants"] as? [String: Any],
              let rows = section["i6NoChunkTempFiles"] as? [[String: Any]] else {
            throw ConformanceVectorsError.malformed(
                path: url.path,
                detail: "missing `transportInvariants.i6NoChunkTempFiles` — dropping that section would silently drop the only check on the no-chunk-temp-files commitment"
            )
        }
        // Asserted before any row runs, for the same reason the transition count is: a section
        // trimmed to one row must fail as "expected 3, got 1", not pass as a full I6 run.
        precondition(rows.count == expectedI6VectorCount, "expected \(expectedI6VectorCount) I6 vectors in \(url.path), got \(rows.count)")

        var checked = 0
        for row in rows {
            try await runI6Vector(
                id: row["id"] as! String,
                sizeBytes: Int64(row["sizeBytes"] as! Int),
                resumeFrom: Int64(row["resumeFrom"] as! Int),
                expect: row["expect"] as! [String: Any]
            )
            checked += 1
        }
        precondition(checked == expectedI6VectorCount, "ran \(checked) I6 vectors, expected \(expectedI6VectorCount) — 'ran 0 vectors' is a failure, not a pass")
            return checked
    }

    private static func runI6Vector(id: String, sizeBytes: Int64, resumeFrom: Int64, expect: [String: Any]) async throws {
        requireOnly(id, expect, ["filesCreatedInWorkDir", "bytesFromSource", "stagesRemainder"])
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("amphora-i6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let source = scratch.appendingPathComponent("source.bin")
        var bytes = Data(count: Int(sizeBytes))
        for index in 0..<Int(sizeBytes) { bytes[index] = UInt8(index % 251) }
        try bytes.write(to: source)

        // Point the process's temporary directory at the scratch directory for the duration of the
        // attempt. A remainder file is written either beside the source or "somewhere temporary";
        // this makes both land where the inventory below is looking.
        let previousTmp = ProcessInfo.processInfo.environment["TMPDIR"]
        setenv("TMPDIR", scratch.path, 1)
        defer {
            if let previousTmp { setenv("TMPDIR", previousTmp, 1) } else { unsetenv("TMPDIR") }
        }

        let before = try inventory(of: scratch)

        var job = makeJob([
            "state": "UPLOADING",
            "sizeBytes": Int(sizeBytes),
            "uploadUrl": "https://example.test/uploads/\(id)",
        ])
        job.sourceUri = source.path
        job.policy.allowsConstrainedNetwork = true
        job.policy.allowsExpensiveNetwork = false

        let recorder = RecordingBackgroundSession()
        let dialect = RufhDialect()
        let transport = NativeResumableTransport(
            session: recorder, dialect: dialect, control: ControlPlaneClient(dialect: dialect)
        )
        // A fresh transfer is normally the creation itself. From 0 it can also be a stream.
        if resumeFrom == 0 { _ = try await transport.create(job: job, resumeData: nil) }
        let handle = try await transport.startTransfer(job: job, from: resumeFrom, resumeData: nil)

        let created = try inventory(of: scratch).subtracting(before)
        let allowedFiles = expect["filesCreatedInWorkDir"] as! Int
        precondition(
            created.count == allowedFiles,
            "\(id): I6 violated — \(created.count) file(s) materialised during the attempt (\(created.sorted().joined(separator: ", "))), expected \(allowedFiles). Byte ranges stream from the source; nothing is written to disk."
        )

        if expect["stagesRemainder"] as? Bool == false {
            precondition(
                handle.stagedRemainderPath == nil,
                "\(id): I6 violated — the transport reported a staged remainder at \(handle.stagedRemainderPath ?? "")"
            )
        }

        let starts = recorder.started
        let calls = resumeFrom == 0 ? 2 : 1
        precondition(starts.count == calls, "\(id): expected exactly one upload task per call (\(calls)), got \(starts.count)")
        for start in starts {
            #if canImport(Darwin)
            precondition(start.request.allowsConstrainedNetworkAccess && !start.request.allowsExpensiveNetworkAccess,
                         "\(id): the request does not state which networks the job allows")
            #endif
            precondition(
                start.fileURL.path == source.path,
                "\(id): the session was handed \(start.fileURL.path), not the original source \(source.path) — a slice of the file is a chunk temp file under another name"
            )
            let handedSize = (try FileManager.default.attributesOfItem(atPath: start.fileURL.path)[.size] as! NSNumber).int64Value
            precondition(
                handedSize == sizeBytes,
                "\(id): the file handed to the session is \(handedSize) bytes, the source is \(sizeBytes) — the transport must not rewrite or truncate it"
            )
            let expectedBytes = Int64(expect["bytesFromSource"] as! Int)
            precondition(
                start.expectedBytes == expectedBytes,
                "\(id): resuming from \(resumeFrom) should send \(expectedBytes) bytes, the session was told \(start.expectedBytes)"
            )
        }
    }

    /// Every path under `directory`, relative to it. A set so the diff across an attempt names
    /// what appeared rather than merely counting it.
    private static func inventory(of directory: URL) throws -> Set<String> {
        guard let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return []
        }
        // Resolve symlinks on the base: on macOS the temporary directory is /var/… while the
        // enumerator reports /private/var/…, and a prefix that never matches turns every relative
        // path in the failure message into nonsense.
        let base = directory.resolvingSymlinksInPath().path + "/"
        var paths: Set<String> = []
        for case let url as URL in walker {
            let resolved = url.resolvingSymlinksInPath().path
            paths.insert(resolved.hasPrefix(base) ? String(resolved.dropFirst(base.count)) : resolved)
        }
        return paths
    }
}

/// Stands in for `BackgroundSessionManager` so the I6 vectors can see what the transport hands
/// over without a real background `URLSession` — and without putting a task on the wire.
private final class RecordingBackgroundSession: BackgroundUploadStarting, @unchecked Sendable {
    struct Start {
        let jobId: String
        let request: URLRequest
        let fileURL: URL
        let expectedBytes: Int64
    }

    private(set) var started: [Start] = []

    func startUpload(jobId: String, request: URLRequest, fileURL: URL, expectedBytes: Int64) -> Int {
        started.append(Start(jobId: jobId, request: request, fileURL: fileURL, expectedBytes: expectedBytes))
        return started.count
    }

    func streamUpload(jobId: String, request: URLRequest, fileURL: URL, offset: Int64, expectedBytes: Int64) -> Int {
        precondition(request.value(forHTTPHeaderField: "Upload-Offset") == String(offset))
        return startUpload(jobId: jobId, request: request, fileURL: fileURL, expectedBytes: expectedBytes)
    }

    func continueUpload(jobId: String, resumeData: Data, policy: UploadPolicy) -> Int? { preconditionFailure("there is no resume data") }
}

// MARK: - Source staging, the step no transition vector reaches

extension UploadPathTests {
    /// The decision ladder (`persistence-and-recovery.md` §3): which sources cost a copy, and what
    /// happens when the copy is refused.
    ///
    /// `vectors` is a pure-function suite over `reduce`, so this step had no check of any kind on
    /// either port — and on this one the answer had gone missing outright:
    /// `SourceResolver.stageIfRequired` had ZERO callers while all forty vectors reported green,
    /// so every `ph://` job reached the transport as a file URL whose path was the literal string
    /// `ph://…`. The rows therefore drive the **engine**, not `stageIfRequired`: the defect was a
    /// missing caller, and a row aimed at the callee would have passed against it.
    ///
    /// The rows are shared with Kotlin; the source is not, and cannot be. iOS has exactly one
    /// source it cannot seek — a `ph://` Photos asset — where Android has a content provider whose
    /// descriptor refuses `lseek`. `ConformanceVectorsTest.kt` presents its own pair to the same
    /// three rows.
    static let expectedStagingVectorCount = 3

    @discardableResult
    static func sourceStagingVectors() async throws -> Int {
        let (url, _, _, root) = try ConformanceVectors.load()
        guard let section = root["sourceStaging"] as? [String: Any],
              let rows = section["rows"] as? [[String: Any]] else {
            throw ConformanceVectorsError.malformed(
                path: url.path,
                detail: "missing `sourceStaging.rows` — dropping that section would silently drop the only check on the staging decision"
            )
        }
        // Asserted before any row runs, as everywhere else here: a section trimmed to one row must
        // fail as "expected 3, got 1", not pass as a full staging run.
        precondition(rows.count == expectedStagingVectorCount, "expected \(expectedStagingVectorCount) staging vectors in \(url.path), got \(rows.count)")

        var checked = 0
        for row in rows {
            try await runStagingVector(
                id: row["id"] as! String,
                sizeBytes: Int64(row["sizeBytes"] as! Int),
                sourceSeekable: row["sourceSeekable"] as! Bool,
                reservationGranted: (row["reservation"] as! String) == "granted",
                expect: row["expect"] as! [String: Any]
            )
            checked += 1
        }
        precondition(checked == expectedStagingVectorCount, "ran \(checked) staging vectors, expected \(expectedStagingVectorCount) — 'ran 0 vectors' is a failure, not a pass")
        return checked
    }

    private static func runStagingVector(
        id: String, sizeBytes: Int64, sourceSeekable: Bool, reservationGranted: Bool, expect: [String: Any]
    ) async throws {
        requireOnly(id, expect, [
            "remoteCreated", "event", "neededEqualsSizeBytes", "staged", "stagedBytesEqualSource",
            "stagedInReservationDirectory", "stagedBeforeRemoteCreated", "filesCreatedInStagingDirectory",
        ])
        var sourceBytes = Data(count: Int(sizeBytes))
        for index in 0..<Int(sizeBytes) { sourceBytes[index] = UInt8(index % 251) }

        // One log for the Photos double and the transport both: "the copy happened BEFORE the
        // remote was created" is not assertable from two separate lists.
        let log = CallLog()
        let photos = FakePhotosAssetSource(log: log, bytes: sourceBytes)
        // A refusal is modelled where iOS actually has one: no room for the reservation. There is
        // no `allocateBytes` here — the governor compares against available capacity. One byte decides
        // it, which is how this port shows `neededEqualsSizeBytes`: neither machine keeps `needed`.
        let justEnough = 512 * 1024 * 1024 + sizeBytes
        let storage = StorageGovernor(capacityProvider: { reservationGranted ? justEnough : justEnough - 1 }, photos: photos)
        let store = try temporaryStore()
        let transport = RecordingTransport(log: log)
        let engine = makeEngine(store: store, transport: transport, storage: storage, photos: photos)

        // iOS's unseekable source is the one the platform has: a Photos asset. Its seekable
        // counterpart is a plain file, which the background session uploads straight from at zero
        // extra storage — the row that a fix staging *everything* would fail.
        let sourceUri = sourceSeekable ? try temporaryFile(contents: sourceBytes).path : "ph://\(id)"

        let stagingDirectory = try await storage.stagingDirectory()
        let before = try inventory(of: stagingDirectory)

        var request = UploadRequest(sourceUri: sourceUri, endpoint: "https://example.test/uploads", contentType: "application/octet-stream")
        request.policy.allowsConstrainedNetwork = true
        let jobId = try await engine.enqueue(request)

        let calls = await log.calls
        let job = try await store.get(id: jobId)

        precondition(
            calls.contains("create") == expect["remoteCreated"] as! Bool,
            "\(id): expected remoteCreated=\(expect["remoteCreated"] as! Bool), calls were \(calls)"
        )

        switch expect["event"] as! String {
        case "SourceResolved":
            precondition(job?.state != .blocked, "\(id): the source was announced but the job is \(String(describing: job?.state))")
        case "SpaceDenied":
            // Swift reads the consequence rather than the event: `spaceDenied`'s `needed` payload
            // is not retained on the row either port reads back. Kotlin observes the payload.
            precondition(job?.state == .blocked, "\(id): state was \(String(describing: job?.state)), expected BLOCKED")
            precondition(job?.blockReason == .storageLow, "\(id): blockReason was \(String(describing: job?.blockReason))")
        case let other:
            preconditionFailure("\(id): unknown expected event \(other)")
        }

        if expect["staged"] as! Bool {
            guard let staged = job?.stagedPath else { preconditionFailure("\(id): the source was not staged") }
            if expect["stagedInReservationDirectory"] as? Bool == true {
                precondition(staged.hasPrefix(stagingDirectory.path + "/"), "\(id): staged outside the reservation directory: \(staged)")
            }
            if expect["stagedBytesEqualSource"] as? Bool == true {
                let stagedBytes = try Data(contentsOf: URL(fileURLWithPath: staged))
                precondition(stagedBytes == sourceBytes, "\(id): the staged bytes are not the source's")
            }
            if expect["stagedBeforeRemoteCreated"] as? Bool == true {
                guard let exported = calls.firstIndex(of: "export"), let created = calls.firstIndex(of: "create") else {
                    preconditionFailure("\(id): expected both an export and a create, calls were \(calls)")
                }
                precondition(
                    exported < created,
                    "\(id): the copy must precede `create` — a reservation refused afterwards has already orphaned a server resource. Calls were \(calls)"
                )
            }
        } else {
            precondition(job?.stagedPath == nil, "\(id): a seekable source was copied to \(job?.stagedPath ?? "")")
        }

        // The staging directory is the app's real one, shared with every other run on this
        // machine, so what this row created is the difference — not the absolute contents.
        let created = try inventory(of: stagingDirectory).subtracting(before)
        precondition(
            created.count == expect["filesCreatedInStagingDirectory"] as! Int,
            "\(id): \(created.count) file(s) appeared in the staging directory (\(created.sorted().joined(separator: ", "))), expected \(expect["filesCreatedInStagingDirectory"] as! Int)"
        )

        // Leave nothing behind: the reservation is real and lands in Application Support.
        await storage.release(jobId: jobId)
    }
}
