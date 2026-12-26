import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite implementation of the durable upload registry.
public actor SQLiteUploadStore: UploadStore {

    /// Owns the sqlite handle, and is the only thing that closes it.
    ///
    /// The handle used to be stored on the actor directly, with `deinit { sqlite3_close(database) }`
    /// alongside it. An actor's `deinit` is nonisolated, so reading a non-`Sendable`
    /// `OpaquePointer` from there is an error in the Swift 6 language mode (surfaced under
    /// `-strict-concurrency=complete`, tasklist `140`). Giving the lifetime to a plain class whose
    /// *own* deinit does the close answers the question rather than asserting past it: a class
    /// deinit is under no isolation, the actor's last reference is the only reference, and the
    /// handle is closed exactly once when the store goes away.
    private final class Connection: @unchecked Sendable {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_close(handle) }
    }

    private let connection: Connection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL, patience: TimeInterval = 5) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw StoreError.openFailed(String(cString: sqlite3_errmsg(handle)))
        }
        connection = Connection(handle)
        sqlite3_busy_timeout(connection.handle, Int32(patience * 1_000)) // for another connection to finish
        let schema = """
            PRAGMA foreign_keys = ON;
            CREATE TABLE IF NOT EXISTS upload_jobs (
                id TEXT PRIMARY KEY NOT NULL,
                payload BLOB NOT NULL,
                state TEXT NOT NULL,
                remote_terminated INTEGER NOT NULL,
                staged_path TEXT,
                owner_token TEXT,
                lease_expires_at REAL,
                completed_at REAL
            );
            CREATE TABLE IF NOT EXISTS resume_data (
                id TEXT PRIMARY KEY NOT NULL REFERENCES upload_jobs(id) ON DELETE CASCADE,
                data BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS stray_remotes (upload_url TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE IF NOT EXISTS kept_remotes (upload_url TEXT PRIMARY KEY NOT NULL);
            """
        guard sqlite3_exec(connection.handle, schema, nil, nil, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    public func get(id: String) async throws -> UploadJob? {
        try read(id)
    }

    public func all() async throws -> [UploadJob] {
        try load("SELECT payload FROM upload_jobs ORDER BY rowid")
    }

    public func unfinished() async throws -> [UploadJob] {
        try load("SELECT payload FROM upload_jobs WHERE state NOT IN ('completed', 'failed', 'canceled') ORDER BY rowid")
    }

    public func pendingTerminations() async throws -> [UploadJob] {
        try load("SELECT payload FROM upload_jobs WHERE state = 'canceled' AND remote_terminated = 0 ORDER BY rowid")
    }

    public func isNamed(_ uploadUrl: String) async throws -> Bool {
        let kept = try prepare("SELECT 1 FROM kept_remotes WHERE upload_url = ?")
        defer { sqlite3_finalize(kept) }
        try bind(uploadUrl, at: 1, in: kept)
        if try nextRow(kept) { return true }
        return try load("SELECT payload FROM upload_jobs WHERE state NOT IN ('canceled', 'failed')").contains { $0.uploadUrl == uploadUrl }
    }

    public func strayRemotes() async throws -> [String] {
        let statement = try prepare("SELECT upload_url FROM stray_remotes ORDER BY rowid")
        defer { sqlite3_finalize(statement) }
        var urls: [String] = []
        while try nextRow(statement) { urls.append(String(cString: sqlite3_column_text(statement, 0))) }
        return urls
    }

    public func addStray(_ uploadUrl: String) async throws { try insertStray(uploadUrl) }

    public func forgetStray(_ uploadUrl: String) async throws {
        try execute("DELETE FROM stray_remotes WHERE upload_url = ?", bindings: [uploadUrl])
    }

    private func insertStray(_ uploadUrl: String) throws {
        try execute("INSERT OR IGNORE INTO stray_remotes (upload_url) VALUES (?)", bindings: [uploadUrl])
    }

    public func insert(_ job: UploadJob) async throws {
        let payload = try encoder.encode(job)
        let statement = try prepare("INSERT INTO upload_jobs (id, payload, state, remote_terminated, staged_path, owner_token, lease_expires_at, completed_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
        defer { sqlite3_finalize(statement) }
        try bind(job.id, at: 1, in: statement)
        try bind(payload, at: 2, in: statement)
        try bind(job.state.rawValue, at: 3, in: statement)
        try bind(job.remoteTerminated ? 1 : 0, at: 4, in: statement)
        try bind(job.stagedPath, at: 5, in: statement)
        try bind(job.ownerToken, at: 6, in: statement)
        try bind(job.leaseExpiresAt?.timeIntervalSince1970, at: 7, in: statement)
        try bind(job.completedAt?.timeIntervalSince1970, at: 8, in: statement)
        try step(statement)
    }

    public func update(id: String, _ mutate: @Sendable (inout UploadJob) -> Void) async throws {
        guard var job = try read(id) else { throw StoreError.notFound(id) }
        mutate(&job)
        try write(job)
    }

    // No `await` in here or below it: suspending would let another event in between the two halves.
    public func transition(id: String, _ reduce: @Sendable (UploadJob) -> Transition) async throws -> Transition? {
        guard let job = try read(id) else { return nil }
        let transition = reduce(job)
        guard transition.job != job || !transition.effects.isEmpty else { return transition }
        try execute("BEGIN IMMEDIATE")
        do {
            try record(transition, from: job)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        return transition
    }

    public func remove(id: String) async throws -> UploadJob? {
        guard let job = try read(id), Self.finished.contains(job.state) else { return nil }
        try execute("BEGIN IMMEDIATE")
        do {
            try erase(job)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        return job
    }

    /// A completed upload is the host's to keep, and its row was what kept others from deleting it. A server that
    /// names an upload after its file can have given another job the same URL, before or since. So it stays listed.
    private func erase(_ job: UploadJob) throws {
        if let url = job.remoteLeftBehind { try insertStray(url) }
        if job.state == .completed, let url = job.uploadUrl {
            try execute("INSERT OR IGNORE INTO kept_remotes (upload_url) VALUES (?)", bindings: [url])
        }
        try execute("DELETE FROM resume_data WHERE id = ?", bindings: [job.id])
        try execute("DELETE FROM upload_jobs WHERE id = ?", bindings: [job.id])
    }

    /// The row and what goes with it, all or nothing.
    private func record(_ transition: Transition, from job: UploadJob) throws {
        for case let .terminateRemote(url) in transition.effects where url != transition.job.uploadUrl { try insertStray(url) }
        if transition.job != job { try write(transition.job) }
        // Named again, so no stray: a server that names an upload after its file gives a retry the URL of
        // the upload it replaced.
        if let url = transition.job.uploadUrl, url != job.uploadUrl {
            try execute("DELETE FROM stray_remotes WHERE upload_url = ?", bindings: [url])
        }
        // Not when recovery starts a job again (pending): what is left of its upload is how it carries on.
        if Self.finished.contains(transition.job.state), !Self.finished.contains(job.state) {
            try execute("DELETE FROM resume_data WHERE id = ?", bindings: [job.id])
        }
    }

    private func read(_ id: String) throws -> UploadJob? {
        try load("SELECT payload FROM upload_jobs WHERE id = ?", bindings: [id]).first
    }

    private func write(_ job: UploadJob) throws {
        let payload = try encoder.encode(job)
        let statement = try prepare("UPDATE upload_jobs SET payload = ?, state = ?, remote_terminated = ?, staged_path = ?, owner_token = ?, lease_expires_at = ?, completed_at = ? WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        try bind(payload, at: 1, in: statement)
        try bind(job.state.rawValue, at: 2, in: statement)
        try bind(job.remoteTerminated ? 1 : 0, at: 3, in: statement)
        try bind(job.stagedPath, at: 4, in: statement)
        try bind(job.ownerToken, at: 5, in: statement)
        try bind(job.leaseExpiresAt?.timeIntervalSince1970, at: 6, in: statement)
        try bind(job.completedAt?.timeIntervalSince1970, at: 7, in: statement)
        try bind(job.id, at: 8, in: statement)
        try step(statement)
    }

    public func tryAcquireLease(id: String, token: String, expiresAt: Date, now: Date) async throws -> Bool {
        let statement = try prepare("UPDATE upload_jobs SET owner_token = ?, lease_expires_at = ? WHERE id = ? AND (owner_token IS NULL OR lease_expires_at IS NULL OR lease_expires_at <= ?)")
        defer { sqlite3_finalize(statement) }
        try bind(token, at: 1, in: statement)
        try bind(expiresAt.timeIntervalSince1970, at: 2, in: statement)
        try bind(id, at: 3, in: statement)
        try bind(now.timeIntervalSince1970, at: 4, in: statement)
        try step(statement)
        return sqlite3_changes(connection.handle) == 1
    }

    public func releaseLease(id: String, token: String) async throws {
        try execute("UPDATE upload_jobs SET owner_token = NULL, lease_expires_at = NULL WHERE id = ? AND owner_token = ?", bindings: [id, token])
    }

    public func renewLease(id: String, token: String, expiresAt: Date) async throws {
        try execute("UPDATE upload_jobs SET lease_expires_at = ? WHERE id = ? AND owner_token = ?", bindings: [expiresAt.timeIntervalSince1970, id, token])
    }

    public func breakStaleLeases(asOf: Date) async throws {
        try execute("UPDATE upload_jobs SET owner_token = NULL, lease_expires_at = NULL WHERE lease_expires_at IS NOT NULL AND lease_expires_at <= ?", bindings: [asOf.timeIntervalSince1970])
    }

    public func storeResumeData(id: String, data: Data) async throws {
        guard let job = try read(id), job.state != .pending, !Self.finished.contains(job.state) else { return }
        try execute("INSERT INTO resume_data (id, data) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data", bindings: [id, data])
    }

    private static let finished: Set<UploadState> = [.completed, .failed, .canceled, .expired]

    public func takeResumeData(id: String) async throws -> Data? {
        let data = try resumeData(id)
        if data != nil { try execute("DELETE FROM resume_data WHERE id = ?", bindings: [id]) }
        return data
    }

    private func resumeData(_ id: String) throws -> Data? {
        let statement = try prepare("SELECT data FROM resume_data WHERE id = ?")
        defer { sqlite3_finalize(statement) }
        try bind(id, at: 1, in: statement)
        guard try nextRow(statement) else { return nil }
        let bytes = sqlite3_column_blob(statement, 0)
        return Data(bytes: bytes!, count: Int(sqlite3_column_bytes(statement, 0)))
    }

    public func pruneCompleted(before date: Date) async throws {
        for job in try load("SELECT payload FROM upload_jobs WHERE state = 'completed' AND completed_at IS NOT NULL AND completed_at < ?",
                            bindings: [date.timeIntervalSince1970]) {
            _ = try await remove(id: job.id)
        }
    }

    public enum StoreError: Error, LocalizedError {
        case openFailed(String)
        case sqlite(String)
        case notFound(String)

        public var errorDescription: String? {
            switch self {
            case .openFailed(let message), .sqlite(let message): return message
            case .notFound(let id): return "Upload job not found: \(id)"
            }
        }
    }

    private func load(_ sql: String, bindings: [Any] = []) throws -> [UploadJob] {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bindAll(bindings, to: statement)
        var jobs: [UploadJob] = []
        while try nextRow(statement) {
            let bytes = sqlite3_column_blob(statement, 0)
            jobs.append(try decoder.decode(UploadJob.self, from: Data(bytes: bytes!, count: Int(sqlite3_column_bytes(statement, 0)))))
        }
        return jobs
    }

    private func execute(_ sql: String, bindings: [Any] = []) throws {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bindAll(bindings, to: statement)
        try step(statement)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection.handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(connection.handle)))
        }
        return statement
    }

    /// False at the end. A registry that cannot be read is not an empty one: whoever is told "no such job" deletes its files.
    private func nextRow(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw StoreError.sqlite(String(cString: sqlite3_errmsg(connection.handle)))
        }
    }

    private func step(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(connection.handle))) }
    }

    private func bindAll(_ values: [Any], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() { try bind(value, at: index + 1, in: statement) }
    }

    private func bind(_ value: Any?, at index: Int, in statement: OpaquePointer) throws {
        let result: Int32
        switch value {
        case nil: result = sqlite3_bind_null(statement, Int32(index))
        case let value as String: result = sqlite3_bind_text(statement, Int32(index), value, -1, sqliteTransient)
        case let value as Data: result = value.withUnsafeBytes { sqlite3_bind_blob(statement, Int32(index), $0.baseAddress, Int32(value.count), sqliteTransient) }
        case let value as Double: result = sqlite3_bind_double(statement, Int32(index), value)
        case let value as Int: result = sqlite3_bind_int(statement, Int32(index), Int32(value))
        default: throw StoreError.sqlite("Unsupported SQLite binding")
        }
        guard result == SQLITE_OK else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(connection.handle))) }
    }
}
