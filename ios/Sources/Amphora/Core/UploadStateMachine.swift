import Foundation

/// The transition function. Pure: no IO, no clock reads beyond the injected `now`, no async.
///
/// A line-by-line mirror of `dev.amphora.core.UploadStateMachine`. Both run the same conformance
/// vectors (`Tests/Conformance/vectors.json`), which is the only thing that keeps two hand-written
/// ports from quietly disagreeing about, say, whether a 409 is fatal.
///
/// See docs/reference/state-machine.md §2.
public enum UploadStateMachine {

    private static let leaseDuration: TimeInterval = 120

    public static func reduce(_ job: UploadJob, _ event: UploadEvent, now: Date) -> Transition {

        // Cancel and processStart are legal from every non-terminal state, so handle them up front
        // rather than repeating them in each branch.
        switch event {
        case .cancel where !job.isTerminal:
            return cancel(job, now)
        // A new process changes nothing for the rest: they wait for the user or a gate, or are being
        // recovered already.
        case .processStart where !job.isTerminal && ![.paused, .blocked, .expired, .recovering].contains(job.state):
            var j = job
            j.state = .recovering
            j.ownerToken = nil
            j.updatedAt = now
            return t(j)
        case let .remoteCreated(url, expiresAt) where job.state != .creating:
            return lateRemote(job, url, expiresAt, now)
        default:
            break
        }

        switch job.state {

        case .pending:
            switch event {
            case .schedule:
                var j = job
                j.state = .preparing
                j.updatedAt = now
                j.leaseExpiresAt = now.addingTimeInterval(leaseDuration)
                return t(j, .acquireLease, .startTransfer(jobId: job.id),
                         .emit(jobId: job.id, state: .preparing))
            // A restarted job waits here for its runner, which may be a long time without a network.
            case let .blocked(reason): return block(job, reason, now)
            case .pause: return pause(job, now)
            default: return noop(job)
            }

        case .preparing:
            switch event {
            case let .sourceResolved(size, fingerprint, stagedPath):
                return t(resolved(job, size, fingerprint, stagedPath, now), .emit(jobId: job.id, state: .creating))
            case .sourceMissing:
                return fail(job, .sourceGone, "source no longer readable", now)
            case .spaceDenied:
                return block(job, .storageLow, now)
            case let .transportError(cls, detail):
                return classify(job, cls, detail, now)
            case let .blocked(reason):
                return block(job, reason, now)
            case .pause:
                return pause(job, now)
            default:
                return noop(job)
            }

        // I2: uploadUrl is persisted here, before a single byte is sent. Violating this orphans a
        // server resource that can never be resumed *or* deleted.
        case .creating:
            switch event {
            // Prepared again after a process death. The copy may have been remade, at another size.
            case let .sourceResolved(size, fingerprint, stagedPath):
                return t(resolved(job, size, fingerprint, stagedPath, now))
            case .spaceDenied:
                return block(job, .storageLow, now)
            case let .remoteCreated(url, expiresAt):
                var j = job
                j.state = .uploading
                j.uploadUrl = url
                j.uploadExpiresAt = expiresAt
                j.remoteTerminated = false
                j.attemptCount = 0
                j.updatedAt = now
                return t(j, .emit(jobId: job.id, state: .uploading))
            case .sourceMissing: return fail(job, .sourceGone, "source no longer readable", now)
            case let .transportError(cls, detail): return classify(job, cls, detail, now)
            case let .blocked(reason): return block(job, reason, now)
            case .pause: return pause(job, now)
            default: return noop(job)
            }

        case .uploading:
            switch event {
            // Only ever written from an acked response. I7: never accept a lower offset.
            case let .offsetAdvanced(offset):
                guard offset >= job.serverOffset else { return diverged(job, now) }
                var j = job
                j.serverOffset = offset
                j.bytesTransferred = offset
                j.serverOffsetAt = now
                j.attemptCount = attemptsAfter(job, offset)
                j.updatedAt = now
                return t(j)
            case .transportComplete:
                var j = job
                j.state = .finalizing
                // The server took the request, so an earlier refusal no longer stands.
                j.errorClass = nil
                j.errorDetail = nil
                j.updatedAt = now
                return t(j, .emit(jobId: job.id, state: .finalizing))
            case .offsetDiverged: return diverged(job, now)
            case .gone: return expire(job, now)
            case .sourceMissing: return fail(job, .sourceGone, "source no longer readable", now)
            case let .transportError(cls, detail): return classify(job, cls, detail, now)
            case let .blocked(reason): return block(job, reason, now)
            case .pause: return pause(job, now)
            default: return noop(job)
            }

        case .finalizing:
            switch event {
            case .serverAck:
                var j = job
                j.state = .completed
                j.bytesTransferred = job.sizeBytes
                j.serverOffset = job.sizeBytes
                j.completedAt = now
                j.updatedAt = now
                j.ownerToken = nil
                j.remoteTerminated = true
                var effects: [Effect] = [.releaseReservation, .releaseLease]
                if let staged = job.stagedPath { effects.append(.deleteStagedFile(path: staged)) }
                effects.append(.emit(jobId: job.id, state: .completed))
                return Transition(job: j, effects: effects)
            case let .transportError(cls, detail): return classify(job, cls, detail, now)
            case .gone: return expire(job, now)
            // Only the question whether everything arrived is left, and it cannot be asked now.
            case let .blocked(reason): return block(job, reason, now)
            default: return noop(job)
            }

        // All three resume through HEAD, never from a cached local offset (I1).
        case .paused:
            guard case .resume = event else { return noop(job) }
            return resume(job, now)

        case .blocked:
            switch event {
            case .gateCleared, .resume: return resume(job, now)
            case .pause: return pause(job, now)
            case let .blocked(reason):
                var j = job; j.blockReason = reason; j.updatedAt = now
                return t(j)
            default: return noop(job)
            }

        case .retryWait:
            switch event {
            case .attemptsExhausted: return fail(job, .transient, nil, now)
            case .deadlineReached: return resume(job, now)
            case .pause: return pause(job, now)
            case let .blocked(reason): return block(job, reason, now)
            default: return noop(job)
            }

        // The reconciler drives this one; it feeds results back as ordinary events.
        case .recovering:
            switch event {
            // Killed before its remote existed, so there is nothing to HEAD and nothing to lose.
            case .retry where job.uploadUrl == nil:
                return restart(job, now, copy: job.stagedPath)
            case .sourceMissing:
                return fail(job, .sourceGone, "source no longer readable", now)
            case let .offsetAdvanced(offset):
                guard offset >= job.serverOffset else { return diverged(job, now) }
                var j = job
                j.serverOffset = offset
                j.bytesTransferred = offset
                j.serverOffsetAt = now
                j.attemptCount = attemptsAfter(job, offset)
                j.updatedAt = now
                if offset >= job.sizeBytes {
                    j.state = .finalizing
                    return t(j, .emit(jobId: job.id, state: .finalizing))
                }
                j.state = .uploading
                return t(j, .startTransfer(jobId: job.id), .emit(jobId: job.id, state: .uploading))
            case .offsetDiverged: return diverged(job, now)
            case .gone: return expire(job, now)
            case let .blocked(reason): return block(job, reason, now)
            case .pause: return pause(job, now)
            case let .transportError(cls, detail): return classify(job, cls, detail, now)
            default: return noop(job)
            }

        case .expired, .failed:
            guard case .retry = event else { return noop(job) }
            return restart(job, now)

        case .completed, .canceled:
            return noop(job)   // I4: absorbing
        }
    }

    // MARK: - helpers

    /// The budget counts consecutive failures without progress: any byte the server newly holds
    /// clears it. Without this rule a large upload on flaky Wi-Fi exhausts its attempts while making
    /// steady forward progress — the most common way a technically-correct uploader fails a real user.
    ///
    /// Judged by the offset itself, never by when it was last read: every attempt starts by re-reading
    /// an offset that has not moved, so a timestamp cannot tell headway from a server accepting nothing.
    private static func attemptsAfter(_ job: UploadJob, _ serverOffset: Int64) -> Int {
        serverOffset > job.serverOffset ? 0 : job.attemptCount
    }

    private static func resolved(
        _ job: UploadJob, _ size: Int64, _ fingerprint: String, _ stagedPath: String?, _ now: Date
    ) -> UploadJob {
        var j = job
        j.state = .creating
        j.sizeBytes = size
        j.fingerprint = fingerprint
        j.stagedPath = stagedPath
        if stagedPath != nil { j.sourceKind = .stagedCopy }
        j.updatedAt = now
        return j
    }

    private static func classify(
        _ job: UploadJob, _ cls: ErrorClass, _ detail: String?, _ now: Date
    ) -> Transition {
        switch cls {
        case .fatal, .protocolVersion:
            return fail(job, cls, detail, now)
        case .auth:
            // Once more, in case the host has refreshed its credentials meanwhile. A transient failure
            // before this one says nothing about them, so it does not use that chance up.
            return job.attemptCount == 0 || job.errorClass != .auth
                ? retryWait(job, now, cls, detail)
                : fail(job, .auth, detail, now)
        case .local:
            return block(job, .storageLow, now)
        default:
            return retryWait(job, now, cls, detail)
        }
    }

    private static func retryWait(
        _ job: UploadJob, _ now: Date, _ cls: ErrorClass, _ detail: String?
    ) -> Transition {
        let attempts = job.attemptCount + 1
        guard attempts < job.policy.maxAttempts else { return fail(job, cls, detail, now) }

        let backoff = min(pow(2.0, Double(min(attempts, 8))), 300)
        let at = now.addingTimeInterval(backoff)
        var j = job
        j.state = .retryWait
        j.attemptCount = attempts
        j.nextAttemptAt = at
        // A refusal stands until something moves. Overwritten by a 503 in between, a second refusal would
        // look like a first one every time.
        if job.attemptCount == 0 || job.errorClass != .auth { j.errorClass = cls }
        j.errorDetail = detail
        j.updatedAt = now
        return t(j, .scheduleRetry(at: at), .emit(jobId: job.id, state: .retryWait))
    }

    /// `copy`: the staged copy, if there still is one. Entering failed or expired released it, so those go
    /// back to the original source. A killed process left it, and only a whole copy is ever recorded; the
    /// original may be gone by now.
    private static func restart(_ job: UploadJob, _ now: Date, copy: String? = nil) -> Transition {
        var j = job
        j.state = .pending
        j.uploadUrl = nil
        j.uploadExpiresAt = nil
        j.stagedPath = copy
        if copy == nil, job.sourceKind == .stagedCopy { j.sourceKind = .photosAsset }
        j.serverOffset = 0
        j.bytesTransferred = 0
        j.attemptCount = 0
        j.errorClass = nil
        j.errorDetail = nil
        j.blockReason = nil
        j.taskIdentifier = nil
        j.updatedAt = now
        // The old remote is given up, and this is the last anyone sees of its URL. Deleted before the next
        // is asked for, in case the server names an upload after its file.
        if let old = job.uploadUrl {
            return t(j, .emit(jobId: job.id, state: .pending), .terminateRemote(uploadUrl: old), .startTransfer(jobId: job.id))
        }
        return t(j, .startTransfer(jobId: job.id), .emit(jobId: job.id, state: .pending))
    }

    /// The server answered a creation after the job had moved on. The remote exists either way, and
    /// this event is the only record of its URL, so it is kept where it can still be used and deleted
    /// where it cannot (I2, §6).
    private static func lateRemote(
        _ job: UploadJob, _ url: String, _ expiresAt: Date?, _ now: Date
    ) -> Transition {
        if url == job.uploadUrl { return noop(job) }
        guard job.uploadUrl == nil, [.paused, .blocked, .canceled].contains(job.state) else {
            return t(job, .terminateRemote(uploadUrl: url))
        }
        var j = job
        j.uploadUrl = url
        j.uploadExpiresAt = expiresAt
        j.remoteTerminated = false
        j.updatedAt = now
        return job.state == .canceled ? t(j, .terminateRemote(uploadUrl: url)) : t(j)
    }

    private static func resume(_ job: UploadJob, _ now: Date) -> Transition {
        var j = job
        j.pauseReason = nil
        j.blockReason = nil
        j.nextAttemptAt = nil
        j.updatedAt = now
        // Stopped before the remote existed. There is no offset to HEAD, and `uploading` would ignore
        // the `remoteCreated` that is still to come, orphaning the resource it names (I2).
        if job.uploadUrl == nil {
            j.state = .preparing
            return t(j, .startTransfer(jobId: job.id), .emit(jobId: job.id, state: .preparing))
        }
        j.state = .uploading
        return t(j, .headBeforeResume, .startTransfer(jobId: job.id),
                 .emit(jobId: job.id, state: .uploading))
    }

    private static func pause(_ job: UploadJob, _ now: Date) -> Transition {
        var j = job
        j.state = .paused
        j.pauseReason = .user
        j.blockReason = nil
        j.ownerToken = nil
        j.updatedAt = now
        return t(j, .cancelTransfer(jobId: job.id), .releaseLease,
                 .emit(jobId: job.id, state: .paused))
    }

    private static func block(_ job: UploadJob, _ reason: BlockReason, _ now: Date) -> Transition {
        var j = job
        j.state = .blocked
        j.blockReason = reason
        j.ownerToken = nil
        j.updatedAt = now
        return t(j, .cancelTransfer(jobId: job.id), .releaseLease,
                 .emit(jobId: job.id, state: .blocked))
    }

    /// The server has just said how much it holds, so unlike one that is gone this remote is still there.
    private static func diverged(_ job: UploadJob, _ now: Date) -> Transition {
        let expired = expire(job, now)
        guard let url = job.uploadUrl else { return expired }
        return Transition(job: expired.job, effects: expired.effects + [.terminateRemote(uploadUrl: url)])
    }

    private static func expire(_ job: UploadJob, _ now: Date) -> Transition {
        var j = job
        j.state = .expired
        j.uploadUrl = nil
        j.serverOffset = 0
        j.bytesTransferred = 0
        j.remoteTerminated = true
        j.ownerToken = nil
        j.taskIdentifier = nil
        j.updatedAt = now
        return t(j, .releaseReservation, .releaseLease, .emit(jobId: job.id, state: .expired))
    }

    private static func fail(
        _ job: UploadJob, _ cls: ErrorClass, _ detail: String?, _ now: Date
    ) -> Transition {
        var j = job
        j.state = .failed
        j.errorClass = cls
        j.errorDetail = detail
        j.ownerToken = nil
        j.updatedAt = now
        return t(j, .releaseReservation, .releaseLease, .emit(jobId: job.id, state: .failed))
    }

    private static func cancel(_ job: UploadJob, _ now: Date) -> Transition {
        // I2 pays off here: the URL was persisted before the first byte, so an orphaned job the
        // app has never seen running is still cancelable. Offline, this is retried on next launch.
        var j = job
        j.state = .canceled
        j.ownerToken = nil
        j.updatedAt = now
        j.remoteTerminated = (job.uploadUrl == nil)

        var effects: [Effect] = [.cancelTransfer(jobId: job.id), .releaseReservation, .releaseLease]
        if let staged = job.stagedPath { effects.append(.deleteStagedFile(path: staged)) }
        effects.append(.emit(jobId: job.id, state: .canceled))
        // Last: it takes as long as the network does, and the host should not wait to hear of the rest.
        if let url = job.uploadUrl { effects.append(.terminateRemote(uploadUrl: url)) }
        return Transition(job: j, effects: effects)
    }

    private static func t(_ job: UploadJob, _ effects: Effect...) -> Transition {
        Transition(job: job, effects: effects)
    }

    /// Unexpected pairs are logged by the caller, never thrown. A machine that crashes on a
    /// surprising event is a machine that loses uploads in the field.
    private static func noop(_ job: UploadJob) -> Transition {
        Transition(job: job, effects: [])
    }
}
