import Foundation
import SQLite3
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
        ("launch: a finished copy is uploaded, not made again", finishedCopySurvivesRelaunch),
        ("a copy is on disk before the row names it", copyIsFlushedFirst),
        ("a refusal after the whole file was accepted is retried", refusalAfterAcceptanceIsRetried),
        ("launch: a photo's estimate may change", photoEstimateMayChange),
        ("a job blocked for the network resumes when it returns", networkReturnResumes),
        ("a job blocked for storage is tried again", storageBlockIsTriedAgain),
        ("a shut gate is looked at again and again", shutGateIsWatched),
        ("launch: a storage block found offline is tried again", oldStorageBlockIsTriedAgain),
        ("a finished copy needs no more room", finishedCopyNeedsNoRoom),
        ("launch: a damaged copy is made again, or not used", damagedCopyIsNotSent),
        ("launch: a dead process's remainder is deleted", leftoverRemainderIsDeleted),
        ("iOS 16: a refused confirmation keeps no remainder", refusedConfirmationKeepsNoRemainder),
        ("launch: killed before the remote existed", recoverUncreated),
        ("launch: the last byte had landed", recoverComplete),
        ("launch: bytes still owed", recoverPartial),
        ("launch: source deleted", recoverSourceDeleted),
        ("launch: remote forgotten, server error, unreachable, offline", recoverFailures),
        ("launch: an expired job waits for the user", recoverExpired),
        ("launch: a job started meanwhile is left alone", recoverLeavesNewWorkAlone),
        ("launch: cleanup spares a copy being made", cleanupSparesCopies),
        ("launch: a live task is adopted, or stopped if its job was", recoverLiveTasks),
        ("launch: a pause that beats recovery stands", pauseBeatsRecovery),
        ("launch: the system is answered in whichever order it speaks", systemIsAnsweredInEitherOrder),
        ("a copy deleted under a run is not recorded", deletedCopyIsNotRecorded),
        ("a task held to Wi-Fi is replaced once mobile data is allowed", taskHeldToWiFiIsReplaced),
        ("so is one that was being made just then", mobileDataAllowedAsTheTaskIsMade),
        ("a remote taken over while its DELETE waits for a token is left", remoteTakenOverIsLeft),
        ("a registry that cannot be read or written deletes no remote", failedWriteDeletesNothing),
        ("a command that cannot be stored throws", commandThatCannotBeStoredThrows),
        ("a command before configure is refused", commandsNeedConfigure),
        ("a launch that failed unheard is tried again", failedLaunchIsTriedAgain),
        ("files are found after an app update moved them", filesMoveWithTheApp),
        ("a registry that cannot be read is not an empty one", lockedRegistryIsNotEmpty),
        ("a job that stops says how far it got", stoppedJobSaysHowFarItGot),
        ("a pause that cannot be stored silences nothing", failedPauseSilencesNothing),
        ("a completed upload outlives its row", completedUploadOutlivesItsRow),
        ("no task runs on without its job", noTaskRunsOnWithoutItsJob),
        ("a gate that opens as the job is blocked is noticed", gateThatOpensAtOnceIsNoticed),
        ("a metadata key that cannot be sent is refused at once", badMetadataKeyIsRefused),
        ("iOS 17 is told the kind of file, and the host has the last word", kindOfFileOnIOS17),
        ("iOS is answered once its reports are stored", systemIsAnsweredOnceReportsAreStored),
        ("a waiting upload may be allowed mobile data", mobileDataIsAllowedLater),
        ("a removed job leaves only a completed upload behind", removedJobLeavesOnlyACompletedUpload),
        ("a retry keeps its copy whatever is being cleaned up", retryKeepsItsCopy),
        ("launch: cleanup spares the files of jobs that are not over", cleanupSparesWhatIsStillWanted),
        ("launch: an expired job gives up the copy an earlier process made", expiryReleasesOldCopies),
        ("a photo with a host fingerprint restarts", hostFingerprintedPhotoRestarts),
        ("a cancel before the export writes leaves no copy", cancelBeforeExportWrites),
        ("a pause during HEAD sends no bytes", pauseDuringHead),
        ("a paused transfer's end does not count against the resumed one", pauseIsNotAFailure),
        ("the row is durable before each request", rowsAreDurableFirst),
        ("an enqueued job starts as row-01 says", row01EnqueueInsertsAPendingJob),
        ("progress is held to one per interval, and flushed", progressIsCoalesced),
        ("iOS 16: an upload interrupted twice completes", interruptedTwiceBelowIOS17),
        ("iOS 16: a remainder ends with its request, and never blocks the next", remaindersDoNotOutliveTheirRequest),
        ("launch: a half-made copy does not count against its own restart", halfMadeCopyIsReplaced),
        ("launch: a resume that beats the old task's end is not stranded", resumeBeatsStoppingTheOldTask),
        ("launch: a job already starting is not recovered too", recoveryLeavesAStartingJobAlone),
        ("launch: a job started and gone quiet is not recovered too", recoveryLeavesANewTransferAlone),
        ("a pause while the task is being made stops it", pauseWhileTheTaskIsMade),
        ("iOS 16: a stop while the task is being made leaves no remainder", stopWhileTheRemainderIsMade),
        ("a resume that beats the pause's cancel is not stranded", resumeBeatsThePause),
        ("an old backoff's timer does not end a new one", oldTimerIsIgnored),
        ("a retry whose deadline passed in suspension still runs", overdueRetryRuns),
        ("a task's reports are heard in order", reportsAreHeardInOrder),
        ("a report from a replaced task is not the job's", replacedTasksAreIgnored),
        ("a creation answered without a URL is retried, and a missing endpoint is not", creationWithoutURL),
        ("resume data does not outlive its upload", resumeDataGoesWithTheUpload),
        ("launch: how a creation ended is heard before it is recovered", creationIsHeardOut),
        ("without resume data the rest is streamed from the file", restIsStreamedWithoutResumeData),
        ("a task's report that beats its record is the job's", quickReportIsNotMistaken),
        ("an interrupted upload resumes with the remainder", interruptedUploadSendsTheRemainder),
        ("a paused upload resumes where it stopped", pausedUploadKeepsItsPlace),
        ("a resume right behind the pause does too", resumeRightBehindThePauseKeepsThePlace),
        ("an upload whose URL never arrived is carried on with", uploadWithoutItsURLIsContinued),
        ("a creation redirected to a page is made again", redirectedCreationIsRetried),
        ("launch: creations are heard out together", creationsAreHeardOutTogether),
        ("launch: a remote whose DELETE was refused is asked about again", refusedDeleteIsAskedAgain),
        ("a URL the server uses again is not deleted", reusedURLIsNotDeleted),
        ("a canceled upload's URL that another one has is not deleted", canceledUploadsURLUsedAgainIsNotDeleted),
        ("a transition the disk refuses leaves nothing behind", transitionIsAllOrNothing),
        ("launch: an upload the server lost bytes of is deleted", uploadTheServerLostBytesOfIsDeleted),
        ("launch: what is left of an upload is carried on with", relaunchKeepsWhatIsLeftOfAnUpload),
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
        onlyOneCreation(wire)
        precondition(job.attemptCount == 0, "the system resumes by itself, without a retry of ours")
    }

    private static func pausedUploadKeepsItsPlace() async throws {
        let wire = try Wire()
        wire.server.stallNextBody(after: 100_000)
        let id = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        #if canImport(Darwin)
        for _ in 0..<200 where wire.progress.seen.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        #endif
        try! await wire.engine.pause(id: id)
        #if canImport(Darwin)
        let paused = try await wire.store.get(id: id)!
        precondition(paused.bytesTransferred > 0, "paused, and says that nothing was sent")
        let kept = try await wire.store.takeResumeData(id: id)
        precondition(kept != nil, "the pause left nothing to resume with")
        try await wire.store.storeResumeData(id: id, data: kept!)
        #endif
        try! await wire.engine.resume(id: id)
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
        onlyOneCreation(wire)
        #if canImport(Darwin)
        // Streaming the rest would also have completed, but not with the app suspended.
        precondition(job.taskIdentifier! > 0, "the resume data was not used")
        precondition(wire.progress.seen.last == 300_000, "progress ended elsewhere: \(wire.progress.seen)")
        #endif
    }

    /// The new task has to wait for what the old one leaves.
    private static func resumeRightBehindThePauseKeepsThePlace() async throws {
        let wire = try Wire()
        wire.server.stallNextBody(after: 100_000)
        let id = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        async let pause: Void = wire.engine.pause(id: id)
        while try await wire.store.get(id: id)?.state != .paused { await Task.yield() }
        try! await wire.engine.resume(id: id)
        try await pause
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
        onlyOneCreation(wire)
        #if canImport(Darwin)
        precondition(job.taskIdentifier! > 0, "the resume data was not used")
        #endif
    }

    /// The system can have begun the upload while the app was not running, and then the row has no URL.
    private static func uploadWithoutItsURLIsContinued() async throws {
        #if canImport(Darwin)
        // The second time the server has it all, and only the answer was lost.
        for sent in [100_000, 300_000] {
            let wire = try Wire()
            wire.server.stallNextBody(after: sent)
            let id = try await wire.engine.enqueue(wire.request)
            try await wire.untilHeld(1)
            try! await wire.engine.pause(id: id)
            try await wire.store.update(id: id) { $0.uploadUrl = nil }
            try! await wire.engine.resume(id: id)
            let done = try await wire.wait(for: id) { $0.isTerminal || $0.state == .retryWait }
            precondition(done.state == .completed && wire.server.bytes == wire.content, "\(done.state) \(done.errorDetail ?? "") \(wire.server.requests)")
            precondition(done.uploadUrl == wire.server.endpoint + "one", "\(done.uploadUrl ?? "no URL")")
            onlyOneCreation(wire)
        }
        #endif

        let f = try Fixture()
        let job = try await f.insert(.paused, uploadUrl: nil)
        try await f.store.storeResumeData(id: job, data: Data("blob".utf8))
        try! await f.engine.resume(id: job)
        try await f.expect(job, .creating, calls: ["continue:blob"])
        // And if that upload is gone after all, the next attempt makes another.
        f.engine.send(jobId: job, task: 1, event: .gone)
        try await f.wait(for: job, .retryWait)
        await f.engine.dispatch(jobId: job, event: .deadlineReached)
        try await f.expect(job, .uploading, calls: ["continue:blob", "create", "head", "append:0"])

        // It continues one file. A copy made since is another.
        let p = try Fixture()
        await p.photos.before.set { try! await p.engine.pause(id: try! await p.store.all()[0].id) }
        let photo = try await p.engine.enqueue(p.request("ph://asset"))
        await p.photos.before.set {}
        try await p.store.storeResumeData(id: photo, data: Data("blob".utf8))
        try! await p.engine.resume(id: photo)
        try await p.expect(photo, .uploading, calls: ["export", "export", "create", "head", "append:0"])
        await p.storage.release(jobId: photo)
    }

    /// An expired session behind a proxy, say. The page must not be taken for the upload.
    private static func redirectedCreationIsRetried() async throws {
        let wire = try Wire()
        wire.server.redirectNextCreation()
        let id = try await wire.engine.enqueue(wire.request)
        let waiting = try await wire.wait(for: id) { $0.state == .retryWait || $0.isTerminal || $0.uploadUrl != nil }
        precondition(waiting.state == .retryWait && waiting.uploadUrl == nil, "\(waiting.state) \(waiting.uploadUrl ?? "")")
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
    }

    private static func creationsAreHeardOutTogether() async throws {
        let f = try Fixture()
        await f.transport.setOffset(.success(10))
        for task in 1...6 {
            let id = try await f.insert(.creating, uploadUrl: nil)
            try await f.store.update(id: id) { $0.taskIdentifier = task }
        }
        let start = Date()
        _ = await f.reconcile()
        let took = Date().timeIntervalSince(start)
        precondition(took < 5, "the launch waited \(took) s")
    }

    /// Nothing the server held was sent again. Only Apple's `URLSession` speaks the draft; elsewhere there
    /// is no 104, and starting over is right.
    private static func onlyOneCreation(_ wire: Wire) {
        #if canImport(Darwin)
        let creations = wire.server.requests.filter { $0.hasPrefix("POST") }.count
        precondition(creations == 1, "started over: \(wire.server.requests)")
        #endif
    }

    /// Force-quitting the app cancels the system's task, and not every end leaves resume data.
    private static func restIsStreamedWithoutResumeData() async throws {
        let wire = try Wire()
        wire.server.preload(wire.content.prefix(100_000), of: wire.content.count)
        let id = try await wire.insert(.paused)
        try! await wire.engine.resume(id: id)
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed, "\(job.state) \(job.errorDetail ?? "") \(wire.server.requests)")
        precondition(wire.server.bytes == wire.content, "the server holds other bytes: \(wire.server.requests)")
        precondition(!wire.server.requests.contains { $0.hasPrefix("POST") }, "\(wire.server.requests)")
        let sent = wire.progress.seen
        precondition(job.taskIdentifier! < 0, "a background session refuses a streamed body")
        precondition(sent.allSatisfy { $0 > 100_000 } && sent.last == 300_000, "progress went back: \(sent)")
    }

    /// The first report can beat the row's record of which task it came from.
    private static func quickReportIsNotMistaken() async throws {
        for created in [false, true] {
            let hook = Hook()
            let wire = try Wire(afterTransfer: hook)
            await hook.set {
                for _ in 0..<500 where wire.server.bytes != wire.content { try? await Task.sleep(nanoseconds: 10_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)     // for the answer to arrive
            }
            if created { wire.server.preload(wire.content.prefix(100_000), of: wire.content.count) }
            let id = try await wire.insert(.paused, uploadUrl: created ? "one" : nil)
            try await wire.store.update(id: id) { $0.taskIdentifier = 999 }
            try! await wire.engine.resume(id: id)
            let job = try await wire.wait(for: id) { $0.isTerminal }
            precondition(job.state == .completed && job.attemptCount == 0, "\(job.state) \(wire.server.requests)")
        }
    }

    private static func reportsAreHeardInOrder() async throws {
        for _ in 0..<20 {
            let f = try Fixture()
            await f.transport.setOffset(.success(10))
            let id = try await f.insert(.creating, uploadUrl: nil)
            f.engine.send(jobId: id, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
            f.engine.send(jobId: id, event: .transportComplete)
            try await f.wait(for: id, .completed)
        }
    }

    /// The row names the next upload by then, so nothing else would remember the old one.
    private static func refusedDeleteIsAskedAgain() async throws {
        let f = try Fixture()
        await f.transport.refuseDeletes(true)
        let id = try await f.insert(.failed, uploadUrl: "https://example.test/uploads/0")
        try! await f.engine.retry(id: id)
        try await f.wait(for: id, .uploading)
        try await f.store.update(id: id) { $0.taskIdentifier = 2 }
        f.engine.send(jobId: id, task: 1, event: .remoteCreated(uploadUrl: "https://example.test/uploads/old", expiresAt: nil))
        let both = ["https://example.test/uploads/0", "https://example.test/uploads/old"]
        for _ in 0..<500 where try await f.store.strayRemotes() != both { try await Task.sleep(nanoseconds: 10_000_000) }
        let strays = try await f.store.strayRemotes()
        precondition(strays == both, "\(strays)")
        // Listed first, asked after: both have to have been refused.
        for _ in 0..<500 where await f.transport.log.calls.filter({ $0 == "terminate" }).count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }

        await f.transport.refuseDeletes(false)
        try! await f.engine.pause(id: id)
        _ = await f.reconcile()
        _ = await f.reconcile()
        let left = try await f.store.strayRemotes(), deletes = await f.transport.log.calls.filter { $0 == "terminate" }.count
        precondition(left.isEmpty && deletes == 4, "\(left), \(deletes) deletes")
    }

    /// A server that names an upload after its file gives the retry the old URL.
    private static func reusedURLIsNotDeleted() async throws {
        let f = try Fixture()
        await f.transport.refuseDeletes(true)
        let id = try await f.insert(.failed)
        try! await f.engine.retry(id: id)
        try await f.wait(for: id, .uploading)
        await f.transport.refuseDeletes(false)
        try! await f.engine.pause(id: id)
        _ = await f.reconcile()
        let url = try await f.job(id).uploadUrl, calls = await f.transport.log.calls
        precondition(url == "https://example.test/uploads/1" && calls.filter { $0 == "terminate" }.count == 1, "\(calls)")
    }

    /// Canceled with no network, then the same file picked again.
    private static func canceledUploadsURLUsedAgainIsNotDeleted() async throws {
        let f = try Fixture()
        let old = try await f.insert(.canceled), new = try await f.insert(.completed)
        _ = await f.reconcile()
        try await f.expect(new, .completed, calls: [])
        let isDone = try await f.job(old).remoteTerminated
        precondition(isDone, "it is asked about for ever")

        // A failed one will never use its remote again, so it does not keep it alive.
        let g = try Fixture()
        _ = try await g.insert(.failed)
        let paused = try await g.insert(.paused)
        try! await g.engine.cancel(id: paused)
        try await g.expect(paused, .canceled, calls: ["terminate"])
    }

    /// A listed remote whose row still names it would be deleted under a job that is using it.
    private static func transitionIsAllOrNothing() async throws {
        let f = try Fixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        let store = try SQLiteUploadStore(url: file)
        let id = try await f.insert(.failed)
        try await store.insert(try await f.job(id))
        var db: OpaquePointer?
        sqlite3_open(file.path, &db)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
        sqlite3_exec(db, "CREATE TRIGGER full BEFORE UPDATE ON upload_jobs BEGIN SELECT RAISE(ABORT, 'full'); END", nil, nil, nil)

        let refused = try? await store.transition(id: id) { UploadStateMachine.reduce($0, .retry, now: Date()) }
        let strays = try await store.strayRemotes()
        precondition(refused == nil && strays.isEmpty, "half of it was written: \(strays)")

        sqlite3_exec(db, "DROP TRIGGER full", nil, nil, nil)
        _ = try await store.transition(id: id) { UploadStateMachine.reduce($0, .retry, now: Date()) }
        let after = try await store.strayRemotes()
        precondition(after == ["https://example.test/uploads/1"], "\(after)")
    }

    /// It answered the HEAD, so it exists, and the row is about to forget it.
    private static func uploadTheServerLostBytesOfIsDeleted() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        try await f.store.update(id: id) { $0.serverOffset = 5 }
        let report = await f.reconcile()
        precondition(report.expired == 1)
        try await f.expect(id, .expired, calls: ["head", "terminate"])

        // The launch lists it and does not wait for the server.
        let other = try await f.insert(.uploading, uploadUrl: "https://example.test/uploads/2")
        await f.engine.dispatch(jobId: other, event: .offsetDiverged(serverOffset: 1))
        try await f.expect(other, .expired, calls: ["head", "terminate"])
        let strays = try await f.store.strayRemotes()
        precondition(strays == ["https://example.test/uploads/2"], "\(strays)")
    }

    /// The app was killed between hearing that the task ended and starting the next.
    private static func relaunchKeepsWhatIsLeftOfAnUpload() async throws {
        for state in [UploadState.preparing, .creating, .retryWait] {
            let f = try Fixture()
            let id = try await f.insert(state, uploadUrl: nil)
            try await f.store.storeResumeData(id: id, data: Data("blob".utf8))
            _ = await f.reconcile()
            try await f.expect(id, .creating, calls: ["continue:blob"])
            f.engine.send(jobId: id, event: .gone)
            try await f.wait(for: id, .retryWait)
        }
    }

    private static func replacedTasksAreIgnored() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        try await f.store.update(id: id) { $0.taskIdentifier = 2 }
        f.engine.send(jobId: id, task: 1, event: .remoteCreated(uploadUrl: "https://example.test/uploads/old", expiresAt: nil))
        f.engine.send(jobId: id, task: 1, event: .transportError(.fatal, detail: nil))
        f.engine.storeResumeData(jobId: id, task: 1, data: Data("old".utf8))
        // The one that counts, and the same URL said again in its final answer.
        f.engine.send(jobId: id, task: 2, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1b", expiresAt: nil))
        f.engine.send(jobId: id, task: 2, event: .transportError(.transient, detail: nil))
        try await f.wait(for: id, .retryWait)
        try await f.expect(id, .retryWait, calls: ["terminate"])
        let data = try await f.store.takeResumeData(id: id), url = try await f.job(id).uploadUrl
        precondition(data == nil && url == "https://example.test/uploads/1", "\(String(describing: url))")
    }

    private static func creationWithoutURL() async throws {
        let f = try Fixture()
        let id = try await f.insert(.creating, uploadUrl: nil), other = try await f.insert(.creating, uploadUrl: nil)
        f.engine.send(jobId: id, event: .transportComplete)
        try await f.wait(for: id, .retryWait)
        // Its task is of an earlier process. That may have been carrying on with an upload that is gone now.
        f.engine.send(jobId: other, event: .gone)
        try await f.wait(for: other, .retryWait)
        await f.transport.leaveCreationsOpen()
        await f.engine.dispatch(jobId: other, event: .deadlineReached)
        try await f.wait(for: other, .creating)
        // This one was asked to make an upload, so what does not exist is the endpoint.
        f.engine.send(jobId: other, event: .gone)
        try await f.wait(for: other, .failed)
    }

    private static func resumeDataGoesWithTheUpload() async throws {
        let f = try Fixture()
        let id = try await f.insert(.paused), blob = Data("blob".utf8)
        try await f.store.storeResumeData(id: id, data: blob)
        let first = try await f.store.takeResumeData(id: id), second = try await f.store.takeResumeData(id: id)
        precondition(first == blob && second == nil, "used once")
        try await f.store.storeResumeData(id: id, data: blob)
        try! await f.engine.cancel(id: id)
        let afterwards = try await f.store.takeResumeData(id: id)
        // The stopped task may report only now.
        try await f.store.storeResumeData(id: id, data: blob)
        let late = try await f.store.takeResumeData(id: id)
        precondition(afterwards == nil && late == nil)
    }

    private static func creationIsHeardOut() async throws {
        let f = try Fixture()
        await f.transport.setOffset(.success(10))
        let id = try await f.insert(.creating, uploadUrl: nil)
        try await f.store.update(id: id) { $0.taskIdentifier = 7 }
        async let report = f.reconcile()
        try await Task.sleep(nanoseconds: 300_000_000)
        f.engine.send(jobId: id, task: 7, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
        f.engine.send(jobId: id, task: 7, event: .transportComplete)
        _ = await report
        try await f.wait(for: id, .completed)
        let calls = await f.transport.log.calls
        precondition(!calls.contains("create"), "sent again: \(calls)")
    }

    /// Below iOS 17 a resume sends a file that starts at the offset. That file is not the source, and
    /// the second resume has to be cut from the source again.
    private static func interruptedTwiceBelowIOS17() async throws {
        let wire = try Wire(belowIOS17: true)
        wire.server.cutNextPatch(after: 100_000)
        wire.server.cutNextPatch(after: 50_000)
        let id = try await wire.engine.enqueue(wire.request)
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed, "\(job.state) \(job.errorDetail ?? "") \(wire.server.requests)")
        precondition(wire.server.bytes == wire.content, "the server holds other bytes: \(wire.server.requests)")
        precondition(wire.server.metadata == ["filetype YS9i"], "the kind of file, a/b: \(wire.server.metadata)")
        // The row says COMPLETED just before its files go.
        var files: [URL] = []
        for _ in 0..<200 {
            files = try await wire.storage.stagedFiles().filter { $0.lastPathComponent.hasPrefix(id) }
            if files.isEmpty { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(files.isEmpty, "left behind: \(files)")
    }

    /// The device has room for the second remainder only once the first is gone.
    private static func remaindersDoNotOutliveTheirRequest() async throws {
        let wire = try Wire(belowIOS17: true, spare: 250_000)
        wire.server.cutNextPatch(after: 100_000)
        wire.server.cutNextPatch(after: 50_000)
        let id = try await wire.engine.enqueue(wire.request)
        _ = try await wire.wait(for: id) { $0.state == .retryWait && $0.attemptCount > 0 && $0.serverOffset >= 100_000 }
        let waiting = try await wire.storage.stagedFiles().filter { $0.lastPathComponent.hasPrefix(id) }
        precondition(waiting.isEmpty, "kept through the backoff: \(waiting)")

        let job = try await wire.wait(for: id) { $0.isTerminal || $0.state == .blocked }
        precondition(job.state == .completed, "\(job.state) \(wire.server.requests)")
        precondition(wire.server.bytes == wire.content, "the server holds other bytes: \(wire.server.requests)")

        let paused = try Wire(belowIOS17: true)
        paused.server.cutNextPatch(after: 100_000)
        let other = try await paused.engine.enqueue(paused.request)
        _ = try await paused.wait(for: other) { $0.state == .retryWait }
        paused.server.holdsPatches = true
        try await paused.untilHeld(1)
        try! await paused.engine.pause(id: other)
        // The server can have the request before the run that sent it has returned, and then that run cleans up.
        for _ in 0..<500 where await paused.engine.isStarting(id: other) { try await Task.sleep(nanoseconds: 10_000_000) }
        let left = try await paused.storage.stagedFiles().filter { $0.lastPathComponent.hasPrefix(other) }
        precondition(left.isEmpty, "kept by a paused job: \(left)")
        paused.server.holdsPatches = false
    }

    private static func pauseWhileTheTaskIsMade() async throws {
        let hook = Hook()
        let wire = try Wire(beforeTransfer: hook)
        wire.server.holdsPatches = true
        await hook.set { try! await wire.engine.pause(id: try! await wire.store.all()[0].id) }
        let id = try await wire.engine.enqueue(wire.request)
        let live = await wire.session.isTransferring(jobId: id)
        wire.server.holdsPatches = false
        let job = try await wire.store.get(id: id)
        precondition(job?.state == .paused && !live, "\(String(describing: job?.state)), transferring: \(live)")
    }

    private static func stopWhileTheRemainderIsMade() async throws {
        for cancels in [false, true] {
            let hook = Hook()
            let wire = try Wire(belowIOS17: true, beforeTransfer: hook)
            wire.server.cutNextPatch(after: 100_000)
            let id = try await wire.engine.enqueue(wire.request)
            _ = try await wire.wait(for: id) { $0.state == .retryWait }
            wire.server.holdsPatches = true
            let remainder = try await wire.storage.stagingDirectory().appendingPathComponent("\(id).remainder")
            await hook.set {
                try! Data("cut by this run".utf8).write(to: remainder)
                if cancels { return try! await wire.engine.cancel(id: id) }
                try! await wire.engine.pause(id: id)
                precondition(FileManager.default.fileExists(atPath: remainder.path), "deleted under the run that made it")
            }
            _ = try await wire.wait(for: id) { $0.state == (cancels ? .canceled : .paused) }
            for _ in 0..<500 where await wire.engine.isStarting(id: id) { try await Task.sleep(nanoseconds: 10_000_000) }
            let left = try await wire.storage.stagedFiles().filter { $0.lastPathComponent.hasPrefix(id) }
            precondition(left.isEmpty, "canceled \(cancels), left behind: \(left)")
            wire.server.holdsPatches = false
        }
    }

    private static func resumeBeatsThePause() async throws {
        let wire = try Wire()
        wire.server.holdsPatches = true
        let id = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        // The row says PAUSED and the old task is still alive when the resume comes.
        wire.watched.afterTransition = { wire.watched.afterTransition = nil; try! await wire.engine.resume(id: id) }
        try! await wire.engine.pause(id: id)
        wire.server.holdsPatches = false
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
    }

    private static func oldTimerIsIgnored() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        await f.engine.dispatch(jobId: id, event: .transportError(.transient, detail: nil))
        let first = try await f.job(id).nextAttemptAt!
        try! await f.engine.pause(id: id)
        try! await f.engine.resume(id: id)
        await f.engine.dispatch(jobId: id, event: .transportError(.transient, detail: nil))
        let second = try await f.job(id).nextAttemptAt!
        precondition(second.timeIntervalSince(first) > 1, "the backoffs must differ: \(first), \(second)")
        try await Task.sleep(nanoseconds: UInt64((first.timeIntervalSinceNow + 0.5) * 1_000_000_000))
        let state = try await f.job(id).state
        precondition(state == .retryWait, "\(state) before its own deadline")
        for _ in 0..<500 {
            if try await f.job(id).state == .uploading { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        preconditionFailure("its own deadline did nothing")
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
        try! await f.engine.pause(id: id)
        try! await f.engine.resume(id: id)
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
        await f.transport.onCreate { try! await f.engine.cancel(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request())
        try await f.expect(id, .canceled, calls: ["create", "terminate"])
        let job = try await f.job(id)
        precondition(job.remoteTerminated, "the deletion was not recorded")
    }

    private static func pauseDuringCreate() async throws {
        let f = try Fixture()
        await f.transport.onCreate { try! await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request())
        try await f.expect(id, .paused, calls: ["create"])
        try! await f.engine.resume(id: id)
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
    }

    private static func pauseDuringCopy() async throws {
        let f = try Fixture()
        await f.photos.hook.set { try! await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        try await f.expect(id, .paused, calls: ["export"])
        let part = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        precondition(!FileManager.default.fileExists(atPath: part.path), "a copy nobody recorded was left behind")

        await f.photos.hook.set {}
        try! await f.engine.resume(id: id)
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
            try! await f.engine.cancel(id: id)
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
            try! await f.engine.pause(id: id)
            // Not awaited here: it waits for the run this hook is holding up.
            Task { try! await f.engine.resume(id: id) }
            while (try? await f.job(id).state) != .uploading { await Task.yield() }
            // Long enough for a second run that does not wait its turn to reach the server.
            try? await Task.sleep(nanoseconds: 100_000_000)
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
        try! await f.engine.retry(id: id)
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

    private static func hostFingerprintedPhotoRestarts() async throws {
        let f = try Fixture(photoEstimate: 5)
        var request = f.request("ph://asset")
        request.fingerprint = "etag-from-the-host"
        let id = try await f.engine.enqueue(request)
        await f.engine.dispatch(jobId: id, event: .transportError(.fatal, detail: nil))
        try! await f.engine.retry(id: id)
        let job = try await f.job(id)
        precondition(job.state == .uploading, "\(job.state) \(job.errorDetail ?? "")")
        await f.storage.release(jobId: id)
    }

    private static func cancelBeforeExportWrites() async throws {
        let f = try Fixture()
        await f.photos.before.set { try! await f.engine.cancel(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        try await f.expect(id, .canceled, calls: ["export"])
        let left = try await f.staged(id)
        precondition(left.isEmpty, "left behind: \(left)")
    }

    private static func pauseDuringHead() async throws {
        let f = try Fixture()
        await f.transport.onHead { try! await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request())
        try await f.expect(id, .paused, calls: ["create", "head"])
    }

    private static func pauseIsNotAFailure() async throws {
        let wire = try Wire()
        wire.server.holdsPatches = true
        let id = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        try! await wire.engine.pause(id: id)
        try! await wire.engine.resume(id: id)
        try await wire.untilHeld(2)
        // The stopped task may report back only now, when the row says UPLOADING again.
        let stopped = URLSession.shared.dataTask(with: URL(string: wire.server.endpoint)!)
        stopped.taskDescription = id
        wire.session.urlSession(.shared, task: stopped, didCompleteWithError: URLError(.cancelled))
        try await Task.sleep(nanoseconds: 100_000_000)
        let job = try await wire.store.get(id: id)!
        precondition([.creating, .uploading].contains(job.state) && job.attemptCount == 0, "\(job.state) after \(job.attemptCount) failures")
        wire.server.holdsPatches = false
        let done = try await wire.wait(for: id) { $0.isTerminal }
        precondition(done.state == .completed && wire.server.bytes == wire.content, "\(done.state) \(wire.server.requests)")
    }

    /// I2 and I3: what a crash during each request would find.
    private static func rowsAreDurableFirst() async throws {
        let f = try Fixture()
        let seen = Rows()
        let look: @Sendable () async -> Void = { await seen.add(try! await f.store.all()[0]) }
        await f.transport.onCreate(look)
        await f.transport.onHead(look)
        await f.transport.onAppend(look)
        _ = try await f.engine.enqueue(f.request("ph://asset"))
        let rows = await seen.rows
        precondition(rows.map(\.state) == [.creating, .uploading, .uploading], "\(rows.map(\.state))")
        precondition(rows.allSatisfy { $0.stagedPath != nil }, "the copy was not recorded before the remote existed")
        precondition(rows[0].uploadUrl == nil && rows[1].uploadUrl != nil && rows[2].uploadUrl != nil)
        precondition(!rows[1].remoteTerminated, "a stored remote must be marked for cleanup")
        await f.storage.release(jobId: rows[0].id)
    }

    /// The one row `reduce` cannot run, because the job does not exist yet.
    private static func row01EnqueueInsertsAPendingJob() async throws {
        let row = try ConformanceVectors.load().vectors.first { $0["id"] as? String == "row-01-enqueue" }!
        let expect = row["expect"] as! [String: Any]
        requireOnly("row-01-enqueue", expect, ["state"])
        let f = try Fixture()
        _ = try await f.engine.enqueue(f.request())
        let first = f.emitted.states.first
        precondition(first?.rawValue.uppercased() == expect["state"] as? String, "the first state was \(String(describing: first))")
    }

    private static func progressIsCoalesced() async throws {
        let seen = Emitted()
        let throttled = ProgressCoalescer(interval: 3600) { id, sent, _ in seen.add("\(id) \(sent)") }
        for sent in 1...50 { throttled.record(jobId: "a", bytesSent: Int64(sent), total: 50) }
        throttled.record(jobId: "b", bytesSent: 7, total: 50)
        precondition(seen.progress == ["a 1", "b 7"], "\(seen.progress)")
        throttled.flush(jobId: "a")
        throttled.flush(jobId: "a")
        precondition(seen.progress == ["a 1", "b 7", "a 50"], "the last value is delivered once: \(seen.progress)")

        let open = ProgressCoalescer(interval: 0.02) { id, sent, _ in seen.add("\(id) \(sent)") }
        open.record(jobId: "c", bytesSent: 1, total: 50)
        try await Task.sleep(nanoseconds: 40_000_000)
        open.record(jobId: "c", bytesSent: 2, total: 50)
        precondition(seen.progress.suffix(2) == ["c 1", "c 2"], "the interval never reopened: \(seen.progress)")
    }

    private static func overdueRetryRuns() async throws {
        let clock = JumpingClock()
        let f = try Fixture(now: { clock.now() })
        let id = try await f.insert(.uploading)
        await f.engine.dispatch(jobId: id, event: .transportError(.transient, detail: nil))
        for _ in 0..<200 {
            if await f.transport.log.calls.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await f.expect(id, .uploading, calls: ["head", "append:0"])
    }

    // MARK: - launch

    private static func finishedCopySurvivesRelaunch() async throws {
        let f = try Fixture()
        let id = try await f.insert(.retryWait, uploadUrl: nil)
        let copy = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        try f.content.write(to: copy)
        try await f.store.update(id: id) {
            ($0.sourceKind, $0.sourceUri, $0.stagedPath) = (.stagedCopy, "ph://deleted", copy.path)
        }
        _ = await f.reconcile()
        try await f.expect(id, .uploading, calls: ["create", "head", "append:0"])
        let kept = try await f.staged(id)
        let kind = try await f.job(id).sourceKind
        precondition(kept == ["\(id).part"] && kind == .stagedCopy, "\(kept) \(kind)")
        await f.storage.release(jobId: id)
    }

    private static func copyIsFlushedFirst() async throws {
        let f = try Fixture(logsFlush: true)
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        try await f.expect(id, .uploading, calls: ["export", "flush 10", "create", "head", "append:0"])
        await f.storage.release(jobId: id)
    }

    private static func refusalAfterAcceptanceIsRetried() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        await f.engine.dispatch(jobId: id, event: .transportError(.auth, detail: nil))
        await f.engine.dispatch(jobId: id, event: .deadlineReached)
        await f.transport.setOffset(.failure(TransportError.http(401)))
        f.engine.send(jobId: id, event: .transportComplete)
        for _ in 0..<500 where try await f.job(id).attemptCount < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        let job = try await f.job(id)
        precondition(job.state == .retryWait && job.errorClass == .auth, "\(job.state) \(job.attemptCount)")
    }

    private static func photoEstimateMayChange() async throws {
        let f = try Fixture(photoEstimate: 0)
        await f.photos.hook.set { try! await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        try await f.store.update(id: id) { $0.state = .preparing }
        await f.photos.hook.set {}
        f.photos.estimate.value = 12
        _ = await f.reconcile()
        let state = try await f.job(id).state
        precondition(state == .uploading, "\(state)")
        await f.storage.release(jobId: id)
    }

    private static func networkReturnResumes() async throws {
        let network = NetworkGovernor(initialStatus: .unavailable)
        let f = try Fixture(network: network)
        let early = try await f.insert(.blocked), id = try await f.engine.enqueue(f.request())
        try await f.store.update(id: early) { $0.blockReason = .networkUnavailable }
        let blocked = try await f.job(id)
        precondition(blocked.state == .blocked && blocked.blockReason == .networkUnavailable, "\(blocked.state)")
        await f.engine.completeReady(await f.reconcile(online: false))
        let still = try await f.job(early).state
        precondition(still == .blocked, "\(still) with no network")
        await network.changed(to: .unrestricted)
        for job in [early, id] { try await f.wait(for: job, .uploading) }
    }

    private static func mobileDataIsAllowedLater() async throws {
        let f = try Fixture(network: NetworkGovernor(initialStatus: .expensive))
        var request = f.request()
        request.policy.allowsExpensiveNetwork = false
        let id = try await f.engine.enqueue(request)
        let blocked = try await f.job(id)
        precondition(blocked.blockReason == .networkDisallowed, "\(blocked.state)")
        try! await f.engine.allowMobileData(id: id)
        let job = try await f.job(id)
        precondition(job.state == .uploading, "\(job.state)")
    }

    /// iOS waits for Wi-Fi in silence, so the upload goes on being called UPLOADING, or CREATING.
    private static func taskHeldToWiFiIsReplaced() async throws {
        for allowedFirst in [false, true] {
            let network = NetworkGovernor(initialStatus: .unrestricted)
            let wire = try Wire(network: network)
            await wire.engine.completeReady(try! await wire.reconciler.reconcile())
            wire.server.holdsPatches = true
            var request = wire.request
            request.policy.allowsExpensiveNetwork = false
            let id = try await wire.engine.enqueue(request)
            try await wire.untilHeld(1)
            if allowedFirst {
                try! await wire.engine.allowMobileData(id: id)
                try await Task.sleep(nanoseconds: 100_000_000)
                precondition(wire.server.heldPatches == 1, "disturbed while there was Wi-Fi")
                await network.changed(to: .expensive)
            } else {
                await network.changed(to: .expensive)
                // Or that change would be what replaces it.
                try await Task.sleep(nanoseconds: 300_000_000)
                try! await wire.engine.allowMobileData(id: id)
            }
            try await wire.untilHeld(2)
            let held = await wire.session.isHeldToWiFi(jobId: id)
            precondition(!held, "the new task is held to Wi-Fi too")
            wire.server.holdsPatches = false
            let done = try await wire.wait(for: id) { $0.isTerminal }
            precondition(done.state == .completed && wire.server.bytes == wire.content, "\(done.state) \(wire.server.requests)")
        }
    }

    /// The task's request was written before the change, and nobody could replace a task that was not there yet.
    private static func mobileDataAllowedAsTheTaskIsMade() async throws {
        let network = NetworkGovernor(initialStatus: .unrestricted), making = Hook()
        let wire = try Wire(network: network, beforeTransfer: making)
        let id = try await wire.insert(.paused)
        try await wire.store.update(id: id) { $0.policy.allowsExpensiveNetwork = false }
        await making.set {
            await making.set {}
            await network.changed(to: .expensive)
            try? await Task.sleep(nanoseconds: 300_000_000)
            try! await wire.engine.allowMobileData(id: id)
        }
        wire.server.holdsPatches = true
        try! await wire.engine.resume(id: id)
        for _ in 0..<200 where await !wire.session.isTransferring(jobId: id) { try await Task.sleep(nanoseconds: 5_000_000) }
        let runs = await wire.session.isTransferring(jobId: id), held = await wire.session.isHeldToWiFi(jobId: id)
        wire.server.holdsPatches = false
        precondition(runs && !held, "running \(runs), held to Wi-Fi \(held)")
    }

    /// Another upload was given the same URL while the host was still fetching the token for this one's DELETE.
    private static func remoteTakenOverIsLeft() async throws {
        let fetching = Hook()
        let wire = try Wire(beforeToken: fetching)
        let id = try await wire.insert(.paused)
        await fetching.set { await fetching.set {}; _ = try! await wire.insert(.completed) }
        try! await wire.engine.cancel(id: id)
        let rows = try await wire.store.all(), job = try await wire.store.get(id: id)
        precondition(rows.count == 2, "nobody asked for a token")
        precondition(!wire.server.requests.contains { $0.hasPrefix("DELETE") }, "\(wire.server.requests)")
        precondition(job?.remoteTerminated == true)
    }

    private static func commandsNeedConfigure() async throws {
        let uploader = AmphoraUploader()
        let commands: [(String, () async throws -> Void)] = [
            ("pause", { try await uploader.pause(id: "a") }), ("resume", { try await uploader.resume(id: "a") }),
            ("cancel", { try await uploader.cancel(id: "a") }), ("retry", { try await uploader.retry(id: "a") }),
            ("allowMobileData", { try await uploader.allowMobileData(id: "a") }), ("remove", { try await uploader.remove(id: "a") }),
            ("ready", { try await uploader.ready() }),
        ]
        for (name, command) in commands {
            var refused = false
            do { try await command() } catch AmphoraError.notConfigured { refused = true }
            precondition(refused, "\(name) did nothing, and said that it had")
        }
    }

    private static func filesMoveWithTheApp() async throws {
        let root = "/var/mobile/Containers/Data/Application/", home = root + "NEW"
        let moved = { UploadJob.inThisHome(URL(fileURLWithPath: $0), home: home).path }
        precondition(moved("/private" + root + "OLD/Documents/a b.mov") == home + "/Documents/a b.mov")
        precondition(moved(home + "/Documents/a.mov") == home + "/Documents/a.mov")
        for elsewhere in ["/var/mobile/Containers/Shared/AppGroup/X/a.mov", "/tmp/a.mov"] { precondition(moved(elsewhere) == elsewhere) }

        // The same for a whole job, whose file is in our folder now and was in another when the job was made.
        let f = try Fixture(), name = ".amphora-test-\(UUID().uuidString)"
        let ours = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(name)
        defer { try? FileManager.default.removeItem(at: ours) }
        try f.content.write(to: ours)
        let sources = SourceResolver(storage: f.storage, photos: f.photos)
        var job = try await f.job(try await f.insert(.uploading))
        job.home = "/var/gone"
        job.sourceUri = "file:///private/var/gone/\(name)"
        job.fingerprintIsHostSupplied = true
        let found = await sources.isIntact(job)
        precondition(found, "the source was not found where it is now")
        (job.sourceUri, job.stagedPath) = ("ph://asset", "/var/gone/\(name)")
        let copy = await sources.isIntact(job)
        precondition(copy, "nor the copy")

        // Another app's file, which a document picker can lend: never one of ours that happens to have its name.
        (job.sourceUri, job.stagedPath) = ("file:///var/another/\(name)", nil)
        let mistaken = await sources.isIntact(job)
        precondition(!mistaken, "took a file of ours for another app's")
        let path = "/var/mobile/Containers/Data/Application/ANOTHER/Documents/\(name)"
        var asked = ""
        do { _ = try await sources.probe(path) } catch { asked = "\(error) \((error as NSError).userInfo)" }
        precondition(asked.contains("ANOTHER"), "looked elsewhere: \(asked)")
    }

    /// `configure` launches by itself. Whoever asks later must not be told of that failure, but have it tried again.
    private static func failedLaunchIsTriedAgain() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        let store = try SQLiteUploadStore(url: file, patience: 0.01)
        var db: OpaquePointer?
        sqlite3_open(file.path, &db)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
        sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil)
        let uploader = AmphoraUploader()
        await uploader.configure(store: store)
        let early = try? await uploader.ready()
        precondition(early == nil, "ready, with a registry nobody could read")
        _ = try? await uploader.jobs()
        try await Task.sleep(nanoseconds: 300_000_000)
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        try await uploader.ready()

        sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil)
        let unheard = AmphoraUploader()
        await unheard.configure(store: store)
        try await Task.sleep(nanoseconds: 500_000_000)
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        try await unheard.ready()
    }

    /// Whoever is told that there is no such job deletes its files, or says "paused" of one that runs on.
    private static func lockedRegistryIsNotEmpty() async throws {
        let f = try Fixture()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        let store = try SQLiteUploadStore(url: file, patience: 0.05)
        let engine = UploadPathTests.makeEngine(store: store, transport: f.transport, storage: f.storage, photos: f.photos)
        let id = try await f.insert(.uploading)
        try await store.insert(try await f.job(id))
        let copy = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        try f.content.write(to: copy)
        var db: OpaquePointer?
        sqlite3_open(file.path, &db)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
        sqlite3_exec(db, "BEGIN EXCLUSIVE", nil, nil, nil)

        let reads: [(String, () async throws -> Void)] = [
            ("get", { _ = try await store.get(id: id) }), ("all", { _ = try await store.all() }),
            ("strayRemotes", { _ = try await store.strayRemotes() }), ("takeResumeData", { _ = try await store.takeResumeData(id: id) }),
            ("pause", { try await engine.pause(id: id) }), ("remove", { try await engine.remove(id: id) }),
        ]
        for (name, read) in reads {
            var refused = false
            do { try await read() } catch { refused = true }
            precondition(refused, "\(name) took a locked registry for an empty one")
        }
        let launch = Reconciler(
            store: store, sessionManager: BackgroundSessionManager(
                events: SilentSink(), progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral), transport: f.transport, engine: engine, storage: f.storage,
            isOnline: { true })
        let report = try? await launch.reconcile()
        precondition(report == nil, "a launch that saw nothing said that it was done")
        await engine.releaseIfOver(id)
        precondition(FileManager.default.fileExists(atPath: copy.path), "the copy of a live job was deleted")

        sqlite3_exec(db, "COMMIT", nil, nil, nil)
        let state = try await store.get(id: id)?.state
        precondition(state == .uploading, "\(String(describing: state))")
    }

    private static func failedPauseSilencesNothing() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        let store = try SQLiteUploadStore(url: file, patience: 0.01)
        var db: OpaquePointer?
        sqlite3_open(file.path, &db)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: file) }
        let heard = LockedList(), f = try Fixture(), progress = ProgressCoalescer(interval: 0) { _, sent, _ in heard.append(sent) }
        let engine = UploadPathTests.makeEngine(
            store: store, transport: f.transport, storage: f.storage, photos: f.photos, progress: progress)
        let id = try await f.insert(.uploading)
        try await store.insert(try await f.job(id))
        progress.record(jobId: id, bytesSent: 4, total: 10)

        sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) // can be read, not written
        for again in [false, true] {
            do { try await engine.pause(id: id); preconditionFailure("paused, with a registry nobody could write") } catch {}
            if !again { progress.record(jobId: id, bytesSent: 6, total: 10) }
        }
        precondition(heard.all == [4, 6], "an upload that goes on is not heard: \(heard.all)")
        sqlite3_exec(db, "COMMIT", nil, nil, nil)

        try await engine.pause(id: id)
        let paused = try await store.get(id: id)
        progress.flush(jobId: id) // as the end of its task does
        precondition(paused?.bytesTransferred == 6 && heard.all == [4, 6], "heard \(heard.all) after the pause")
    }

    private static func stoppedJobSaysHowFarItGot() async throws {
        let heard = LockedList(), f = try Fixture(), progress = ProgressCoalescer(interval: 0) { _, sent, _ in heard.append(sent) }
        let engine = UploadPathTests.makeEngine(
            store: f.store, transport: f.transport, storage: f.storage, photos: f.photos, progress: progress)
        let id = try await f.insert(.creating, uploadUrl: nil)
        // On iOS 17 bytes can move before the URL is here.
        progress.record(jobId: id, bytesSent: 4, total: 10)
        await engine.dispatch(jobId: id, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
        try await engine.pause(id: id)
        let paused = try await f.job(id)
        precondition(paused.state == .paused && paused.bytesTransferred == 4 && paused.serverOffset == 0, "\(paused.bytesTransferred)")

        progress.record(jobId: id, bytesSent: 7, total: 10) // the task is told to stop after the row is
        precondition(heard.all == [4], "heard of \(heard.all), and the row says 4")
        try await engine.resume(id: id)
        progress.record(jobId: id, bytesSent: 5, total: 10)
        precondition(heard.all == [4, 5], "a resumed upload is not heard: \(heard.all)")

        // So early that the server has not said where the upload is.
        let early = try await f.insert(.creating, uploadUrl: nil)
        progress.record(jobId: early, bytesSent: 6, total: 10)
        try await engine.pause(id: early)
        let stopped = try await f.job(early)
        precondition(stopped.state == .paused && stopped.bytesTransferred == 6, "\(stopped.state) at \(stopped.bytesTransferred)")

        // Heard too late to count: the server lost the upload meanwhile, and the next one starts from nothing.
        progress.record(jobId: id, bytesSent: 9, total: 10)
        try await f.store.update(id: id) { ($0.state, $0.bytesTransferred) = (.expired, 0) }
        try await engine.retry(id: id)
        try await engine.pause(id: id)
        let again = try await f.job(id)
        precondition(again.bytesTransferred == 0, "\(again.state) at \(again.bytesTransferred)")
    }

    /// A host that was told "paused" would let the upload use its user's data plan.
    private static func commandThatCannotBeStoredThrows() async throws {
        let f = try Fixture()
        let store = WatchedStore(f.store)
        let engine = UploadPathTests.makeEngine(
            store: store, transport: f.transport, storage: f.storage, photos: f.photos, network: NetworkGovernor(initialStatus: .unrestricted))
        let id = try await f.insert(.canceled)
        let commands: [(String, () async throws -> Void)] = [
            ("pause", { try await engine.pause(id: id) }), ("resume", { try await engine.resume(id: id) }),
            ("cancel", { try await engine.cancel(id: id) }), ("retry", { try await engine.retry(id: id) }),
            ("allowMobileData", { try await engine.allowMobileData(id: id) }), ("remove", { try await engine.remove(id: id) }),
        ]
        for (name, command) in commands {
            store.refusesTransitions = true
            var refused = false
            do { try await command() } catch { refused = true }
            precondition(refused, "\(name) said nothing of a full disk")
            store.refusesTransitions = false
            try await command()
        }
        // A job that is not there is nothing to do, as on Android.
        try await engine.allowMobileData(id: id)
        try await engine.pause(id: id)
    }

    /// As when the disk is full. The job is still there, and so must its remote be.
    private static func failedWriteDeletesNothing() async throws {
        let f = try Fixture()
        let store = WatchedStore(f.store)
        let engine = UploadPathTests.makeEngine(
            store: store, transport: f.transport, storage: f.storage, photos: f.photos, network: NetworkGovernor(initialStatus: .unrestricted))
        let id = try await f.insert(.creating)
        store.refusesTransitions = true
        await engine.dispatch(jobId: id, event: .remoteCreated(uploadUrl: "https://example.test/uploads/new", expiresAt: nil))
        store.refusesTransitions = false
        store.refusesReads = true
        engine.send(jobId: id, task: 1, event: .remoteCreated(uploadUrl: "https://example.test/uploads/new", expiresAt: nil))
        let heard = Emitted()
        engine.afterReports { heard.add("all") }
        for _ in 0..<200 where heard.progress.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        let calls = await f.transport.log.calls
        precondition(!calls.contains("terminate"), "\(calls)")
    }

    /// The row was what said that the file is wanted. Another job with its URL can end at any time after that.
    private static func completedUploadOutlivesItsRow() async throws {
        for pruned in [false, true] {
            let f = try Fixture()
            let paused = try await f.insert(.paused), completed = try await f.insert(.completed)
            try await f.store.update(id: completed) { $0.completedAt = Date(timeIntervalSince1970: 1) }
            if pruned { try await f.store.pruneCompleted(before: Date()) } else { try! await f.engine.remove(id: completed) }
            try! await f.engine.cancel(id: paused)
            try! await f.engine.remove(id: paused)
            f.engine.send(jobId: completed, task: 7, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
            let heard = Emitted()
            f.engine.afterReports { heard.add("all") }
            for _ in 0..<200 where heard.progress.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
            let calls = await f.transport.log.calls, left = try await f.store.all()
            precondition(left.isEmpty && !calls.contains("terminate"), "pruned \(pruned): \(calls), \(left.count) rows")
        }
    }

    private static func noTaskRunsOnWithoutItsJob() async throws {
        // Canceled and removed while its task is being made.
        let gone = Hook()
        let wire = try Wire(beforeTransfer: gone)
        let id = try await wire.insert(.paused)
        await gone.set { try! await wire.engine.cancel(id: id); try! await wire.engine.remove(id: id) }
        wire.server.holdsPatches = true
        try! await wire.engine.resume(id: id)
        let runsOn = await wire.session.isTransferring(jobId: id)
        precondition(!runsOn, "it sends a file nobody can stop")

        // The process died between recording the cancel and stopping the task, removed since or not.
        for removed in [false, true] {
            let old = try await wire.engine.enqueue(wire.request)
            for _ in 0..<200 where await !wire.session.isTransferring(jobId: old) { try await Task.sleep(nanoseconds: 5_000_000) }
            try await wire.store.update(id: old) { $0.state = .canceled }
            if removed { _ = try await wire.store.remove(id: old) }
            _ = try! await wire.reconciler.reconcile()
            let survives = await wire.session.isTransferring(jobId: old)
            precondition(!survives, "a launch left it running, removed: \(removed)")
        }
        wire.server.holdsPatches = false
    }

    /// Whoever watches the network has nobody to wake before the row says BLOCKED.
    private static func gateThatOpensAtOnceIsNoticed() async throws {
        let network = NetworkGovernor(initialStatus: .unavailable)
        let f = try Fixture(network: network)
        let store = WatchedStore(f.store)
        let engine = UploadPathTests.makeEngine(
            store: store, transport: f.transport, storage: f.storage, photos: f.photos, network: network)
        store.afterTransition = {
            guard try! await f.store.all()[0].state == .blocked else { return }
            store.afterTransition = nil
            await network.changed(to: .unrestricted)
        }
        let id = try await engine.enqueue(f.request())
        try await f.wait(for: id, .uploading)
    }

    private static func badMetadataKeyIsRefused() async throws {
        let f = try Fixture()
        for key in ["file name", "a,b", ""] {
            var request = f.request()
            request.metadata[key] = "x"
            do {
                _ = try await f.engine.enqueue(request)
                preconditionFailure("\(key) was taken")
            } catch is InvalidMetadataKey {}
        }
        let rows = try await f.store.all()
        precondition(rows.isEmpty)
    }

    private static func kindOfFileOnIOS17() async throws {
        for (said, sent) in [(nil, "a/b"), ("c/d", "c/d")] as [(String?, String)] {
            let wire = try Wire()
            var request = wire.request
            request.metadata["filetype"] = said
            let id = try await wire.engine.enqueue(request)
            _ = try await wire.wait(for: id) { $0.isTerminal }
            precondition(wire.server.contentTypes.first == sent, "\(wire.server.contentTypes)")
        }
    }

    private static func removedJobLeavesOnlyACompletedUpload() async throws {
        let f = try Fixture()
        // Some servers name an upload after its file, so an earlier job can have had the URL of a later one.
        let canceled = try await f.insert(.canceled), completed = try await f.insert(.completed)
        let moving = try await f.insert(.uploading), failed = try await f.insert(.failed, uploadUrl: "https://example.test/uploads/2")
        try! await f.engine.remove(id: moving)
        await f.engine.dispatch(jobId: moving, event: .cancel)
        try await f.store.update(id: moving) { $0.uploadUrl = nil }
        try! await f.engine.remove(id: completed)
        try! await f.engine.remove(id: canceled)
        var deletes = await f.transport.log.calls.filter { $0 == "terminate" }.count
        precondition(deletes == 0, "the completed upload was deleted")

        await f.transport.refuseDeletes(true)
        try! await f.engine.remove(id: failed)
        let left = try await f.store.all().map(\.id), strays = try await f.store.strayRemotes()
        precondition(left == [moving], "\(left.count) left, and only one was not over")
        precondition(strays == ["https://example.test/uploads/2"], "\(strays)")

        let expired = try await f.insert(.expired)
        try await f.engine.remove(id: expired)
        let gone = try await f.store.get(id: expired) == nil
        precondition(gone, "an expired job stayed")

        // Said by a server that was still making it when its job was canceled and removed, on either path.
        await f.transport.refuseDeletes(false)
        await f.engine.dispatch(jobId: failed, event: .remoteCreated(uploadUrl: "https://example.test/uploads/3", expiresAt: nil))
        f.engine.send(jobId: failed, task: nil, event: .remoteCreated(uploadUrl: "https://example.test/uploads/4", expiresAt: nil))
        for _ in 0..<200 where deletes < 3 {
            deletes = await f.transport.log.calls.filter { $0 == "terminate" }.count
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(deletes == 3, "\(deletes) deletes, for the one refused and two that came late")
    }

    /// Nothing reports space being freed, so the engine asks for it again.
    private static func storageBlockIsTriedAgain() async throws {
        let f = try Fixture(gateRecheck: 0.05)
        let id = try await f.insert(.uploading)
        await f.engine.dispatch(jobId: id, event: .blocked(.remainderStagingDenied))
        try await f.wait(for: id, .uploading)
    }

    private static func shutGateIsWatched() async throws {
        let network = NetworkGovernor(initialStatus: .unavailable)
        let f = try Fixture(gateRecheck: 0.05, network: network)
        let id = try await f.engine.enqueue(f.request())
        try await Task.sleep(nanoseconds: 300_000_000)
        // Nobody observes this governor, so only a later look can notice.
        await network.changed(to: .unrestricted)
        try await f.wait(for: id, .uploading)
    }

    private static func oldStorageBlockIsTriedAgain() async throws {
        let network = NetworkGovernor(initialStatus: .unavailable)
        let f = try Fixture(gateRecheck: 0.05, network: network)
        let id = try await f.insert(.blocked)
        try await f.store.update(id: id) { $0.blockReason = .storageLow }
        await f.engine.completeReady(await f.reconcile(online: false))
        await network.changed(to: .unrestricted)
        try await f.wait(for: id, .uploading)
    }

    private static func finishedCopyNeedsNoRoom() async throws {
        let f = try Fixture(spare: 10)
        await f.transport.setOffset(.failure(TransportError.http(503)))
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        let waiting = try await f.job(id)
        precondition(waiting.state == .retryWait && waiting.stagedPath != nil, "\(waiting.state)")
        await f.transport.setOffset(.success(0))
        let filler = try await f.storage.stagingDirectory().appendingPathComponent("another.part")
        try Data(count: 1_000).write(to: filler)
        defer { try? FileManager.default.removeItem(at: filler) }
        await f.engine.dispatch(jobId: id, event: .deadlineReached)
        let state = try await f.job(id).state
        precondition(state == .uploading, "\(state)")
        await f.storage.release(jobId: id)
    }

    private static func damagedCopyIsNotSent() async throws {
        for (left, created) in [("012", false), ("012", true), (nil, false), (nil, true)] {
            let f = try Fixture()
            let id = try await f.engine.enqueue(f.request("ph://asset"))
            let copy = URL(fileURLWithPath: try await f.job(id).stagedPath!)
            if let left { try Data(left.utf8).write(to: copy) } else { try FileManager.default.removeItem(at: copy) }
            if !created {
                try await f.store.update(id: id) { ($0.state, $0.uploadUrl, $0.remoteTerminated) = (.creating, nil, true) }
                try await f.store.storeResumeData(id: id, data: Data("of the damaged copy".utf8))
            }
            _ = await f.reconcile()
            let job = try await f.job(id), calls = await f.transport.log.calls
            precondition(!calls.contains { $0.hasPrefix("continue") }, "the old upload was continued with another file: \(calls)")
            if created {
                precondition(job.state == .failed && job.errorClass == .sourceGone, "\(job.state)")
            } else {
                let whole = try job.stagedPath.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
                precondition(job.state == .uploading && whole == f.content, "\(job.state) \(String(describing: whole))")
            }
            await f.storage.release(jobId: id)
        }
    }

    private static func leftoverRemainderIsDeleted() async throws {
        for state in [UploadState.paused, .uploading] { try await leftoverRemainderIsDeleted(state) }
    }

    private static func leftoverRemainderIsDeleted(_ state: UploadState) async throws {
        let f = try Fixture()
        let id = try await f.insert(state)
        let left = try await f.storage.stagingDirectory().appendingPathComponent("\(id).remainder")
        try f.content.write(to: left)
        _ = await f.reconcile()
        let files = try await f.staged(id)
        precondition(files.isEmpty, "\(files)")
    }

    private static func refusedConfirmationKeepsNoRemainder() async throws {
        let wire = try Wire(belowIOS17: true)
        wire.server.cutNextPatch(after: 100_000)
        wire.server.refuseNextFinalHead()
        let id = try await wire.engine.enqueue(wire.request)
        _ = try await wire.wait(for: id) { _ in wire.server.requests.contains("HEAD 503") }
        _ = try await wire.wait(for: id) { $0.state == .retryWait }
        let files = try await wire.storage.stagedFiles().filter { $0.lastPathComponent.hasPrefix(id) }
        precondition(files.isEmpty, "kept through the backoff: \(files)")
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
    }

    private static func halfMadeCopyIsReplaced() async throws {
        // Room for the copy and one byte: not for the copy beside half of itself.
        let f = try Fixture(spare: 11)
        await f.photos.hook.set { try! await f.engine.pause(id: await f.onlyJob()) }
        let id = try await f.engine.enqueue(f.request("ph://asset"))
        let half = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        try Data("01234".utf8).write(to: half)
        try await f.store.update(id: id) { $0.state = .preparing }
        await f.photos.hook.set {}
        _ = await f.reconcile()
        let job = try await f.job(id)
        precondition(job.state == .uploading, "\(job.state) \(String(describing: job.blockReason))")
        await f.storage.release(jobId: id)
    }

    private static func resumeBeatsStoppingTheOldTask() async throws {
        let wire = try Wire()
        wire.server.holdsPatches = true
        let id = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        try await wire.store.update(id: id) { $0.state = .paused }
        let store = WatchedStore(wire.store)
        store.afterGet = { _ in store.afterGet = nil; try! await wire.engine.resume(id: id) }
        _ = try! await wire.reconciler(over: store).reconcile()
        wire.server.holdsPatches = false
        let job = try await wire.wait(for: id) { $0.isTerminal }
        precondition(job.state == .completed && wire.server.bytes == wire.content, "\(job.state) \(wire.server.requests)")
    }

    private static func recoveryLeavesAStartingJobAlone() async throws {
        let f = try Fixture()
        let id = try await f.insert(.paused)
        await f.transport.onHead {
            await f.transport.onHead {}
            _ = await f.reconcile()
        }
        try! await f.engine.resume(id: id)
        try await f.expect(id, .uploading, calls: ["head", "append:0"])
    }

    private static func recoveryLeavesANewTransferAlone() async throws {
        let wire = try Wire()
        wire.server.holdsPatches = true
        let first = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(1)
        let second = try await wire.engine.enqueue(wire.request)
        try await wire.untilHeld(2)
        // Both rows say UPLOADING and nothing is running, as after a crash.
        for id in [first, second] {
            await wire.session.cancel(jobId: id)
            try await wire.store.update(id: id) { $0.state = .uploading; $0.uploadUrl = wire.server.endpoint + "one" }
        }
        let store = WatchedStore(wire.store)
        let restarted = Emitted()
        store.afterGet = { id in
            store.afterGet = nil
            // While the first job is looked at, the user pauses and resumes the other.
            let other = id == first ? second : first
            try! await wire.engine.pause(id: other)
            try! await wire.engine.resume(id: other)
            restarted.add(other)
        }
        let before = wire.server.requests.filter { $0.hasPrefix("HEAD") }.count
        _ = try! await wire.reconciler(over: store).reconcile()
        let heads = wire.server.requests.filter { $0.hasPrefix("HEAD") }.count - before
        for id in [first, second] { try! await wire.engine.cancel(id: id) }
        wire.server.holdsPatches = false
        precondition(restarted.progress.count == 1)
        precondition(heads == 3, "one for the resumed job, two for the recovered one, not \(heads)")
    }

    private static func recoverLiveTasks() async throws {
        for state in [UploadState.creating, .uploading, .retryWait, .paused] {
            let wire = try Wire()
            wire.server.holdsPatches = true
            let id = try await wire.engine.enqueue(wire.request)
            try await wire.untilHeld(1)
            // What a process that died at the wrong moment leaves: a row, and a task that carries on.
            try await wire.store.update(id: id) {
                $0.state = state
                if state != .creating { $0.uploadUrl = wire.server.endpoint + "one" }
                $0.nextAttemptAt = state == .retryWait ? Date().addingTimeInterval(3600) : nil
            }
            let report = try! await wire.reconciler.reconcile()
            let live = await wire.session.isTransferring(jobId: id)
            wire.server.holdsPatches = false
            if state == .paused {
                precondition(report.adopted == 0 && !live, "a paused job kept its transfer")
                let row = try await wire.store.get(id: id)
                precondition(row?.state == .paused)
            } else {
                precondition(report.adopted == 1 && live, "\(state): the transfer was not adopted")
                let done = try await wire.wait(for: id) { $0.isTerminal }
                precondition(done.state == .completed, "\(state): \(done.state) \(wire.server.requests)")
                let sent = wire.server.requests.filter { $0.hasPrefix("PATCH") || $0.hasPrefix("POST") }
                precondition(sent == ["POST 201"], "\(wire.server.requests)")
            }
        }
    }

    private static func pauseBeatsRecovery() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        let store = WatchedStore(f.store)
        // Recovery's only read of a single job is its re-read; the pause follows on its heels.
        store.afterGet = { _ in store.afterGet = nil; try! await f.engine.pause(id: id) }
        _ = await f.reconcile(store: store)
        try await f.expect(id, .paused, calls: [])
    }

    private static func cleanupSparesWhatIsStillWanted() async throws {
        let f = try Fixture()
        let wanted = try await f.insert(.paused), failed = try await f.insert(.failed), nobody = UUID().uuidString
        for id in [wanted, failed, nobody] {
            try f.content.write(to: try await f.storage.stagingDirectory().appendingPathComponent("\(id).part"))
        }
        _ = await f.reconcile()
        let kept = try await f.staged(wanted), left = try await f.staged(failed) + f.staged(nobody)
        precondition(kept == ["\(wanted).part"] && left.isEmpty, "kept \(kept), left \(left)")
        await f.storage.release(jobId: wanted)
    }

    private static func systemIsAnsweredInEitherOrder() async throws {
        let completions = SystemCompletions(), log = CallLog()
        func add(_ name: String) { completions.add { Task { await log.record(name) } } }
        func expect(_ wanted: [String], _ what: String) async throws {
            try await Task.sleep(nanoseconds: 50_000_000)
            let calls = await log.calls
            precondition(calls.sorted() == wanted, "\(what): \(calls)")
        }
        add("1"); add("2")      // no session yet
        try await expect([], "nothing has finished")
        let session = BackgroundSessionManager(
            events: SilentSink(), progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral, completions: completions
        )
        func finish() { session.urlSessionDidFinishEvents(forBackgroundURLSession: .shared) }
        finish()
        try await expect(["1", "2"], "handlers first")
        finish(); add("3")
        try await expect(["1", "2", "3"], "events first")
        finish()
        let task = URLSession.shared.dataTask(with: URL(string: "https://example.test")!)
        session.urlSession(.shared, task: task, didCompleteWithError: nil)     // of a later wake
        add("4")
        try await expect(["1", "2", "3"], "these events have not finished")
        finish()
        try await expect(["1", "2", "3", "4"], "now they have")

        let uploader = AmphoraUploader(completions: completions)
        uploader.handleBackgroundEvents(identifier: "another library's") { Task { await log.record("5") } }
        uploader.handleBackgroundEvents(identifier: BackgroundSessionManager.sessionIdentifier) { Task { await log.record("6") } }
        try await expect(["1", "2", "3", "4", "5"], "the host's call")
        let answer = completions.finished()
        completions.add { Task { await log.record("8") } }       // of the next wake, while this one is dealt with
        answer()
        try await expect(["1", "2", "3", "4", "5", "6"], "and its end")
        completions.finished()()
        try await expect(["1", "2", "3", "4", "5", "6", "8"], "and the next one's")

        let forgetful = SystemCompletions(late: 0.01)
        forgetful.finished()()
        try await Task.sleep(nanoseconds: 50_000_000)
        forgetful.add { Task { await log.record("7") } }
        try await expect(["1", "2", "3", "4", "5", "6", "8"], "an end nobody heard is not that of a later launch")
    }

    /// Once iOS is answered it may end the app, so what it reported has to be stored by then.
    private static func systemIsAnsweredOnceReportsAreStored() async throws {
        let f = try Fixture()
        let store = WatchedStore(f.store)
        let engine = UploadPathTests.makeEngine(store: store, transport: f.transport, storage: f.storage, photos: f.photos)
        let completions = SystemCompletions(), log = f.transport.log
        let session = BackgroundSessionManager(
            events: engine, progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral, completions: completions
        )
        let id = try await f.insert(.creating, uploadUrl: nil)
        completions.add { Task { await log.record("answered") } }
        store.afterGet = { _ in
            store.afterGet = nil
            try? await Task.sleep(nanoseconds: 200_000_000)
            await log.record("read")
        }
        store.afterTransition = { store.afterTransition = nil; await log.record("stored") }
        engine.send(jobId: id, task: nil, event: .remoteCreated(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
        session.urlSessionDidFinishEvents(forBackgroundURLSession: .shared)
        for _ in 0..<200 where await !log.calls.contains("answered") { try await Task.sleep(nanoseconds: 10_000_000) }
        let calls = await log.calls.filter { ["read", "stored", "answered"].contains($0) }
        precondition(calls == ["read", "stored", "answered"], "\(calls)")
    }

    /// Photos, because only such a job has a copy to lose.
    private static func retryKeepsItsCopy() async throws {
        for cleanupReadsFirst in [true, false] {
            let f = try Fixture()
            let store = WatchedStore(f.store)
            let engine = UploadPathTests.makeEngine(store: store, transport: f.transport, storage: f.storage, photos: f.photos)
            let id = try await f.insert(cleanupReadsFirst ? .failed : .creating, uploadUrl: nil)
            let probe = try await SourceResolver(storage: f.storage, photos: f.photos).probe("ph://asset")
            try await f.store.update(id: id) {
                $0.sourceUri = "ph://asset"; $0.sourceKind = probe.kind; $0.fingerprint = probe.fingerprint
            }
            if cleanupReadsFirst {
                // It has read that the job failed. The retry has all the time it needs before the deletion.
                store.afterGet = { _ in
                    store.afterGet = nil
                    Task { try! await engine.retry(id: id) }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                await engine.releaseIfOver(id)
            } else {
                // The failure is recorded, and its effects come after a whole retry.
                store.afterTransition = { store.afterTransition = nil; try! await engine.retry(id: id) }
                await engine.dispatch(jobId: id, event: .sourceMissing)
            }
            try await f.wait(for: id, .uploading)
            let copies = try await f.staged(id)
            precondition(copies == ["\(id).part"], "cleanup reads first: \(cleanupReadsFirst): \(copies)")
            let attempts = try await f.job(id).attemptCount, exports = await f.transport.log.calls.filter { $0 == "export" }.count
            precondition(attempts == 0 && exports == 1, "\(attempts) failed attempts, \(exports) copies")
            await f.storage.release(jobId: id)
        }
    }

    /// The copy is under way when the job fails, and done by the time the failure's cleanup deletes.
    private static func deletedCopyIsNotRecorded() async throws {
        let f = try Fixture()
        let store = WatchedStore(f.store)
        let engine = UploadPathTests.makeEngine(store: store, transport: f.transport, storage: f.storage, photos: f.photos)
        await f.photos.hook.set {
            await f.photos.hook.set {}
            let id = await f.onlyJob()
            store.afterTransition = {
                store.afterTransition = nil
                store.afterGet = { _ in
                    store.afterGet = nil
                    Task { try! await engine.retry(id: id) }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            Task { await engine.dispatch(jobId: id, event: .sourceMissing) }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        let id = try await engine.enqueue(f.request("ph://asset"))
        try await Task.sleep(nanoseconds: 700_000_000)
        let job = try await f.job(id), copies = try await f.staged(id)
        precondition(job.stagedPath == nil || !copies.isEmpty, "\(job.state) without its copy")
        await f.storage.release(jobId: id)
    }

    private static func expiryReleasesOldCopies() async throws {
        let f = try Fixture()
        let id = try await f.insert(.uploading)
        let copy = try await f.storage.stagingDirectory().appendingPathComponent("\(id).part")
        try f.content.write(to: copy)       // by a process whose reservations are gone
        try await f.store.update(id: id) { $0.stagedPath = copy.path }
        await f.transport.setOffset(.failure(TransportError.gone))
        _ = await f.reconcile()
        try await f.expect(id, .expired, calls: ["head"])
        let left = try await f.staged(id)
        precondition(left.isEmpty, "left behind: \(left)")
    }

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
            try! await f.engine.resume(id: paused)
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
    let progress = Seen()
    let store: SQLiteUploadStore
    /// What the engine reads and writes through.
    let watched: WatchedStore
    let engine: DefaultUploadEngine
    let session: BackgroundSessionManager
    let storage: StorageGovernor
    let transport: any UploadTransport
    var reconciler: Reconciler { reconciler(over: store) }
    let content = Data((0..<300_000).map { UInt8($0 % 251) })
    let request: UploadRequest

    init(
        belowIOS17: Bool = false, spare: Int64? = nil, network: NetworkGovernor = NetworkGovernor(initialStatus: .unrestricted),
        beforeTransfer: Hook? = nil, afterTransfer: Hook? = nil, beforeToken: Hook? = nil
    ) throws {
        server = try FakeTusServer()
        store = try UploadPathTests.temporaryStore()
        watched = WatchedStore(store)
        let source = try UploadPathTests.temporaryFile(contents: content)
        var request = UploadRequest(sourceUri: source.path, endpoint: server.endpoint, contentType: "a/b")
        request.policy.allowsConstrainedNetwork = true
        self.request = request

        let sink = LateSink()
        session = BackgroundSessionManager(
            events: sink, progress: ProgressCoalescer { [progress] _, sent, _ in progress.add(sent) }, configuration: .ephemeral
        )
        storage = UploadPathTests.governor(spare: spare)
        let dialect: any WireDialect = belowIOS17 ? Tus10Dialect() : RufhDialect()
        let control = ControlPlaneClient(
            session: URLSession(configuration: .ephemeral), dialect: dialect, tokenProvider: { await beforeToken?.run(); return "host-token" })
        let real: any UploadTransport = belowIOS17
            ? TUSKitTransport(session: session, storage: storage, dialect: dialect, control: control)
            : NativeResumableTransport(session: session, dialect: dialect, control: control)
        let transport: any UploadTransport = HookedTransport(real: real, before: beforeTransfer, after: afterTransfer)
        self.transport = transport
        engine = DefaultUploadEngine(
            store: watched, sessionManager: session,
            transport: transport,
            storage: storage, network: network,
            sources: SourceResolver(storage: storage), emitter: NoopEventEmitter()
        )
        sink.target = engine
    }

    func insert(_ state: UploadState, uploadUrl: String? = "one") async throws -> String {
        let id = UUID().uuidString
        let probe = try await SourceResolver(storage: storage).probe(request.sourceUri)
        try await store.insert(Fixture.row(
            id, state, probe, request.sourceUri, endpoint: server.endpoint, uploadUrl: uploadUrl.map { server.endpoint + $0 }))
        return id
    }

    func reconciler(over store: any UploadStore) -> Reconciler {
        Reconciler(
            store: store, sessionManager: session, transport: transport, engine: engine, storage: storage,
            isOnline: { true }
        )
    }

    /// Until the server has received this many PATCH requests in full and is sitting on them.
    func untilHeld(_ count: Int) async throws {
        for _ in 0..<1000 where server.heldPatches < count { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(server.heldPatches >= count, "\(server.heldPatches) of \(count) PATCHes arrived: \(server.requests)")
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

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    var seen: [Int64] { lock.withLock { values } }
    func add(_ value: Int64) { lock.withLock { values.append(value) } }
}

private final class LateSink: UploadEventSink, @unchecked Sendable {
    var target: DefaultUploadEngine!
    func afterReports(_ then: @escaping @Sendable () -> Void) { target.afterReports(then) }
    func send(jobId: String, task: Int?, event: UploadEvent) { target.send(jobId: jobId, task: task, event: event) }
    func storeResumeData(jobId: String, task: Int?, data: Data) { target.storeResumeData(jobId: jobId, task: task, data: data) }
}

private final class LockedList: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    var all: [Int64] { lock.withLock { values } }
    func append(_ value: Int64) { lock.withLock { values.append(value) } }
}

private struct Fixture: Sendable {
    let store: SQLiteUploadStore
    let transport = ScriptedTransport()
    let photos: ScriptedPhotos
    let storage: StorageGovernor
    let engine: DefaultUploadEngine
    let source: URL
    let emitted = Emitted()
    let content = Data("0123456789".utf8)

    init(
        photoEstimate: Int64 = 10, spare: Int64? = nil, logsFlush: Bool = false, gateRecheck: TimeInterval = 60,
        network: NetworkGovernor = NetworkGovernor(initialStatus: .unrestricted),
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws {
        store = try UploadPathTests.temporaryStore()
        source = try UploadPathTests.temporaryFile(contents: content)
        photos = ScriptedPhotos(estimate: Estimate(photoEstimate), bytes: content, log: transport.log)
        storage = UploadPathTests.governor(spare: spare, photos: photos)
        let log = transport.log
        let logged: @Sendable (URL) async throws -> Void = { copy in
            await log.record("flush \(try Data(contentsOf: copy).count)")
        }
        engine = UploadPathTests.makeEngine(store: store, transport: transport, storage: storage, photos: photos, emitter: emitted, now: now,
            flush: logsFlush ? logged : nil, network: network, gateRecheck: gateRecheck)
    }

    func request(_ uri: String? = nil) -> UploadRequest {
        var request = UploadRequest(sourceUri: uri ?? source.path, endpoint: "https://example.test/uploads", contentType: "a/b")
        request.policy.allowsConstrainedNetwork = true
        return request
    }

    static func row(
        _ id: String, _ state: UploadState, _ probe: SourceResolver.Probe, _ path: String,
        endpoint: String = "https://example.test/uploads", uploadUrl: String?
    ) -> UploadJob {
        UploadJob(
            id: id, groupId: nil, sourceKind: .file, sourceUri: path, stagedPath: nil,
            sizeBytes: probe.sizeBytes, contentType: "a/b", fingerprint: probe.fingerprint,
            endpoint: endpoint, uploadUrl: uploadUrl, uploadExpiresAt: nil, metadata: [:],
            state: state, pauseReason: nil, blockReason: nil, errorClass: nil, errorDetail: nil,
            bytesTransferred: 0, serverOffset: 0, serverOffsetAt: nil, attemptCount: 0, nextAttemptAt: nil,
            reservedBytes: 0, ownerToken: nil, leaseExpiresAt: nil, taskIdentifier: nil, sessionIdentifier: nil,
            policy: UploadPolicy(allowsConstrainedNetwork: true), remoteTerminated: uploadUrl == nil,
            createdAt: Date(), updatedAt: Date(), completedAt: nil, schemaVersion: UploadJob.schemaVersion
        )
    }

    func insert(_ state: UploadState, uploadUrl: String? = "https://example.test/uploads/1") async throws -> String {
        let id = UUID().uuidString
        let probe = try await SourceResolver(storage: storage, photos: photos).probe(source.path)
        try await store.insert(Self.row(id, state, probe, source.path, uploadUrl: uploadUrl))
        return id
    }

    func wait(for id: String, _ state: UploadState) async throws {
        for _ in 0..<500 {
            if try await job(id).state == state { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let last = try await job(id).state
        preconditionFailure("still \(last), not \(state)")
    }

    /// The names of the job's files in the staging directory.
    func staged(_ id: String) async throws -> [String] {
        try await storage.stagedFiles().map(\.lastPathComponent).filter { $0.hasPrefix(id) }
    }

    func reconcile(online: Bool = true, store: (any UploadStore)? = nil) async -> ReconcileReport {
        let reconciler = Reconciler(
            store: store ?? self.store,
            sessionManager: BackgroundSessionManager(
                events: SilentSink(), progress: ProgressCoalescer { _, _, _ in }, configuration: .ephemeral
            ),
            transport: transport, engine: engine, storage: storage, isOnline: { online }
        )
        let report = try! await reconciler.reconcile()
        await reconciler.deleteRemotes()
        return report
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

private actor Hook {
    private var body: @Sendable () async -> Void
    init(_ body: @escaping @Sendable () async -> Void = {}) { self.body = body }
    func set(_ body: @escaping @Sendable () async -> Void) { self.body = body }
    func run() async { await body() }
}

/// The real transport, with something happening just before it makes a task.
private struct HookedTransport: UploadTransport {
    let real: any UploadTransport
    let before: Hook?
    let after: Hook?
    func create(job: UploadJob, resumeData: Data?) async throws -> Creation {
        await before?.run()
        let creation = try await real.create(job: job, resumeData: resumeData)
        await after?.run()
        return creation
    }
    func head(uploadUrl: String) async throws -> HeadResult { try await real.head(uploadUrl: uploadUrl) }
    func startTransfer(job: UploadJob, from offset: Int64, resumeData: Data?) async throws -> TransferHandle {
        await before?.run()
        let handle = try await real.startTransfer(job: job, from: offset, resumeData: resumeData)
        await after?.run()
        return handle
    }
    func terminate(uploadUrl: String, unless: @Sendable () async throws -> Bool) async throws {
        try await real.terminate(uploadUrl: uploadUrl, unless: unless)
    }
}

/// Every look at it finds a minute gone, which is longer than a first backoff.
private final class JumpingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date()
    func now() -> Date { lock.withLock { time += 60; return time } }
}

extension UploadPathTests {
    /// A device with `spare` bytes to give beyond the governor's headroom, less whatever is staged since.
    static func governor(spare: Int64?, photos: any PhotosAssetSource = SystemPhotosAssetSource()) -> StorageGovernor {
        guard let spare else { return StorageGovernor(capacityProvider: { .max }, photos: photos) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        @Sendable func staged() -> Int64 {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: support.appendingPathComponent("Amphora/Staging"), includingPropertiesForKeys: [.fileSizeKey])) ?? []
            // A fresh URL each time: resource values are cached on the instance.
            return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        let before = staged()
        return StorageGovernor(capacityProvider: { 512 * 1024 * 1024 + spare - (staged() - before) }, photos: photos)
    }
}

private actor Rows {
    private(set) var rows: [UploadJob] = []
    func add(_ job: UploadJob) { rows.append(job) }
}

private final class Emitted: EventEmitter, @unchecked Sendable {
    private let lock = NSLock()
    private var states_: [UploadState] = [], progress_: [String] = []
    var states: [UploadState] { lock.withLock { states_ } }
    var progress: [String] { lock.withLock { progress_ } }
    func add(_ line: String) { lock.withLock { progress_.append(line) } }
    func stateChanged(_ job: UploadJob) { lock.withLock { states_.append(job.state) } }
    func progress(jobId: String, bytesTransferred: Int64, total: Int64) { add("\(jobId) \(bytesTransferred)") }
}

/// The registry, with something happening just after a read. Used by one reconciler at a time.
private final class WatchedStore: UploadStore, @unchecked Sendable {
    private let real: SQLiteUploadStore
    var afterGet: (@Sendable (String) async -> Void)?
    var afterTransition: (@Sendable () async -> Void)?
    var refusesTransitions = false, refusesReads = false

    init(_ real: SQLiteUploadStore) { self.real = real }

    func get(id: String) async throws -> UploadJob? {
        if refusesReads { throw CocoaError(.fileReadUnknown) }
        let job = try await real.get(id: id)
        await afterGet?(id)
        return job
    }
    func unfinished() async throws -> [UploadJob] {
        try await real.unfinished()
    }
    func all() async throws -> [UploadJob] { try await real.all() }
    func pendingTerminations() async throws -> [UploadJob] { try await real.pendingTerminations() }
    func isNamed(_ uploadUrl: String) async throws -> Bool { try await real.isNamed(uploadUrl) }
    func strayRemotes() async throws -> [String] { try await real.strayRemotes() }
    func addStray(_ uploadUrl: String) async throws { try await real.addStray(uploadUrl) }
    func forgetStray(_ uploadUrl: String) async throws { try await real.forgetStray(uploadUrl) }
    func insert(_ job: UploadJob) async throws { try await real.insert(job) }
    func update(id: String, _ mutate: @Sendable (inout UploadJob) -> Void) async throws {
        if refusesTransitions { throw CocoaError(.fileWriteOutOfSpace) }
        try await real.update(id: id, mutate)
    }
    func transition(id: String, _ reduce: @Sendable (UploadJob) -> Transition) async throws -> Transition? {
        if refusesTransitions { throw CocoaError(.fileWriteOutOfSpace) }
        let transition = try await real.transition(id: id, reduce)
        await afterTransition?()
        return transition
    }
    func remove(id: String) async throws -> UploadJob? {
        if refusesTransitions { throw CocoaError(.fileWriteOutOfSpace) }
        return try await real.remove(id: id)
    }
    func tryAcquireLease(id: String, token: String, expiresAt: Date, now: Date) async throws -> Bool {
        try await real.tryAcquireLease(id: id, token: token, expiresAt: expiresAt, now: now)
    }
    func releaseLease(id: String, token: String) async throws { try await real.releaseLease(id: id, token: token) }
    func renewLease(id: String, token: String, expiresAt: Date) async throws {
        try await real.renewLease(id: id, token: token, expiresAt: expiresAt)
    }
    func breakStaleLeases(asOf: Date) async throws { try await real.breakStaleLeases(asOf: asOf) }
    func storeResumeData(id: String, data: Data) async throws { try await real.storeResumeData(id: id, data: data) }
    func takeResumeData(id: String) async throws -> Data? { try await real.takeResumeData(id: id) }
    func pruneCompleted(before: Date) async throws { try await real.pruneCompleted(before: before) }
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
    private var appendHook: @Sendable () async -> Void = {}

    func onCreate(_ hook: @escaping @Sendable () async -> Void) { createHook = hook }
    func onHead(_ hook: @escaping @Sendable () async -> Void) { headHook = hook }
    func onAppend(_ hook: @escaping @Sendable () async -> Void) { appendHook = hook }
    private var refusesDeletes = false
    func refuseDeletes(_ refuses: Bool) { refusesDeletes = refuses }
    /// As from iOS 17, where the URL comes later, in a report of the task.
    private var leavesCreationsOpen = false
    func leaveCreationsOpen() { leavesCreationsOpen = true }
    func setOffset(_ result: Result<Int64, any Error>) { offset = result }

    private func call(_ name: String, _ hook: @Sendable () async -> Void = {}) async {
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        await log.record(name)
        await hook()
        running -= 1
    }

    func create(job: UploadJob, resumeData: Data?) async throws -> Creation {
        if let resumeData {
            await call("continue:\(String(decoding: resumeData, as: UTF8.self))")
            return .uploading(TransferHandle(taskIdentifier: 1, stagedRemainderPath: nil))
        }
        await call("create", createHook)
        if leavesCreationsOpen { return .uploading(TransferHandle(taskIdentifier: 1, stagedRemainderPath: nil)) }
        return .created(CreateResult(uploadUrl: "https://example.test/uploads/1", expiresAt: nil))
    }

    func head(uploadUrl: String) async throws -> HeadResult {
        await call("head", headHook)
        return HeadResult(offset: try offset.get(), expiresAt: nil)
    }

    func startTransfer(job: UploadJob, from offset: Int64, resumeData: Data?) async throws -> TransferHandle {
        await call("append:\(offset)", appendHook)
        appended.append(job.id)
        return TransferHandle(taskIdentifier: 1, stagedRemainderPath: nil)
    }

    func terminate(uploadUrl: String, unless: @Sendable () async throws -> Bool) async throws {
        if try await unless() { return }
        await call("terminate")
        try Task.checkCancellation()
        if refusesDeletes { throw TransportError.http(503) }
    }
}

/// What Photos says an asset's size is, which a test may change between launches.
private final class Estimate: @unchecked Sendable {
    var value: Int64
    init(_ value: Int64) { self.value = value }
}

private struct ScriptedPhotos: PhotosAssetSource {
    let estimate: Estimate
    let bytes: Data
    let log: CallLog
    let before = Hook()
    let hook = Hook()

    func metadata(forLocalIdentifier localIdentifier: String) throws -> PhotosAssetMetadata {
        PhotosAssetMetadata(estimatedSizeBytes: estimate.value, modificationDate: Date(timeIntervalSince1970: 1_700_000_000))
    }

    func export(localIdentifier: String, to destination: URL) async throws {
        await log.record("export")
        await before.run()
        try bytes.write(to: destination)
        await hook.run()
    }

}
