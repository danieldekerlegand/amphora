import Foundation

/// The durable job registry. See docs/reference/persistence-and-recovery.md §2.
///
/// Backed by SQLite rather than Core Data, for one reason that outweighs the convenience: the
/// lease (state-machine I8) needs a genuine compare-and-set, and `tryAcquireLease` below is a
/// single conditional UPDATE. Expressing that through Core Data's object graph invites exactly
/// the read-modify-write race the lease exists to prevent.
public protocol UploadStore: Sendable {

    func get(id: String) async throws -> UploadJob?
    func all() async throws -> [UploadJob]

    /// The reconciler's working set: everything not durably finished.
    func unfinished() async throws -> [UploadJob]

    /// Cancelations whose DELETE never reached the server. Retried opportunistically.
    func pendingTerminations() async throws -> [UploadJob]

    /// Whether a job that still has a use for this remote names it. A failed one has none: its retry starts over
    /// with another.
    func isNamed(_ uploadUrl: String) async throws -> Bool

    /// Remotes no row points at any more and whose DELETE has not landed. Nothing else on the device
    /// knows their URLs. `transition` lists the ones it takes off a row.
    func strayRemotes() async throws -> [String]
    func addStray(_ uploadUrl: String) async throws
    func forgetStray(_ uploadUrl: String) async throws

    func insert(_ job: UploadJob) async throws
    func update(id: String, _ mutate: @Sendable (inout UploadJob) -> Void) async throws

    /// Read a row, reduce it and write the result, with nothing able to run in between. Two events for
    /// one job that each read before either wrote would lose the first one's transition. Returns nil
    /// when there is no such row.
    func transition(id: String, _ reduce: @Sendable (UploadJob) -> Transition) async throws -> Transition?

    /// Take away the row of a job that is over, and remember the remote it leaves behind, both or neither: a completed
    /// upload counts as named from then on, and any other is a stray. Returns
    /// nil, having done nothing, for any other job.
    func remove(id: String) async throws -> UploadJob?

    /// Compare-and-set. Returns false when another runner holds the lease.
    func tryAcquireLease(id: String, token: String, expiresAt: Date, now: Date) async throws -> Bool
    func releaseLease(id: String, token: String) async throws
    func renewLease(id: String, token: String, expiresAt: Date) async throws
    func breakStaleLeases(asOf: Date) async throws

    /// iOS 17 resume-data blobs, kept out of the row itself — they can reach hundreds of KB and
    /// would bloat every query that reads the registry. A blob belongs to one upload resource, so a job
    /// that has none, or is finished with it, keeps none: `transition` drops it and this ignores it.
    func storeResumeData(id: String, data: Data) async throws
    /// Used once. Whatever stops the task it starts leaves a new one.
    func takeResumeData(id: String) async throws -> Data?

    /// Completed rows are retained, not deleted — "did it upload last Tuesday?" is a real question.
    func pruneCompleted(before: Date) async throws
}
