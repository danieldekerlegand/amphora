import Foundation

/// The component no existing upload library has.
///
/// iOS gives less than Android here: there is no `allocateBytes` equivalent, so space cannot be
/// *reserved* — only measured and re-measured. The mitigations are therefore placement and
/// vigilance: stage where the OS will not reclaim, and keep sampling because free space on a
/// phone moves fast (a video recording, a system update download, another app's cache).
public actor StorageGovernor {

    /// Never drive the device to zero; leave the user room to breathe.
    private let headroom: Int64 = 512 * 1024 * 1024

    private let capacityProvider: @Sendable () -> Int64
    private let photos: any PhotosAssetSource
    private var reservations: [String: Reservation] = [:]
    private var lastSample: StoragePressure = .ok

    public init(
        capacityProvider: @escaping @Sendable () -> Int64 = {
            let url = URL(fileURLWithPath: NSHomeDirectory())
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return Int64(values?.volumeAvailableCapacityForImportantUsage ?? 0)
        },
        photos: any PhotosAssetSource = SystemPhotosAssetSource()
    ) {
        self.capacityProvider = capacityProvider
        self.photos = photos
    }

    /// The number Apple tells you to use for content the user asked for and expects to keep —
    /// as opposed to `volumeAvailableCapacityForOpportunisticUsage`, which is for prefetching.
    public func availableForImportantUsage() -> Int64 {
        capacityProvider()
    }

    public func sample() -> StoragePressure {
        let available = availableForImportantUsage()
        let pressure: StoragePressure
        switch available {
        case ..<headroom: pressure = .critical
        case ..<(headroom * 3): pressure = .low
        default: pressure = .ok
        }
        lastSample = pressure
        return pressure
    }

    /// Space for a staged copy or a pre-iOS-17 remainder. Returns nil when the device genuinely
    /// cannot host it, which the state machine turns into `.blocked` rather than a failure —
    /// free space is a moving target and this job may well run in ten minutes.
    public func reserveRemainder(jobId: String, bytes: Int64, as kind: StagedFile = .remainder) throws -> Reservation? {
        // What an earlier attempt left is about to be replaced. Counted as used space, it could refuse
        // the job its own room, and nobody else would ever clear it.
        let url = try stagedURL(jobId, kind)
        try? FileManager.default.removeItem(at: url)
        guard bytes + headroom <= availableForImportantUsage() else { return nil }

        let reservation = Reservation(jobId: jobId, url: url, bytes: bytes, acquiredAt: Date())
        reservations[jobId] = reservation
        return reservation
    }

    /// Deletes by name, not by what this process remembers reserving: the copy may have been made by an
    /// earlier one, or written after its reservation was given up.
    public func release(jobId: String) {
        reservations[jobId] = nil
        for kind in StagedFile.allCases {
            if let url = try? stagedURL(jobId, kind) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// The request that needed it is over (I6). The next one starts at another offset and cuts its own.
    public func releaseRemainder(jobId: String) {
        if let url = try? stagedURL(jobId, .remainder) { try? FileManager.default.removeItem(at: url) }
    }

    /// A job can hold both: a Photos copy, and below iOS 17 the unsent end of that copy. Under one name
    /// the second would be written over the first while reading it.
    public enum StagedFile: String, CaseIterable, Sendable {
        case copy = "part", remainder
    }

    private func stagedURL(_ jobId: String, _ kind: StagedFile) throws -> URL {
        try stagingDirectory().appendingPathComponent("\(jobId).\(kind.rawValue)")
    }

    /// Copies `[offset, end)` out of the source. Chunked so a low-storage signal mid-write aborts
    /// promptly instead of after gigabytes.
    public func writeRemainder(from source: URL, offset: Int64, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        var output: FileHandle?
        var completed = false
        defer {
            try? input.close()
            try? output?.close()
            if !completed { try? FileManager.default.removeItem(at: destination) }
        }

        let end = input.seekToEndOfFile()
        guard offset >= 0, UInt64(offset) <= end else { throw StorageError.invalidSourceRange }
        try input.seek(toOffset: UInt64(offset))

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw StorageError.exportFailed
        }
        output = try FileHandle(forWritingTo: destination)
        try output?.truncate(atOffset: 0)

        let chunkSize: Int64 = 1024 * 1024
        var remaining = Int64(end) - offset
        while remaining > 0 {
            guard sample() != .critical,
                  availableForImportantUsage() >= remaining + headroom else {
                throw StorageError.pressureRose
            }

            let chunk = try input.read(upToCount: Int(min(chunkSize, remaining))) ?? Data()
            guard !chunk.isEmpty else { throw StorageError.exportFailed }
            try output?.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
        completed = true
    }

    /// **Application Support, never `Caches` or `tmp`.**
    ///
    /// Apple's guarantee that `Caches` is not purged "while your app is running" does not help a
    /// background upload — the app is *suspended*, which is exactly when purging happens. This
    /// single placement decision is the direct fix for the original corruption bug.
    public func stagingDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        var dir = base.appendingPathComponent("Amphora/Staging", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Staged uploads are reproducible from the source; keeping them out of iCloud backup
        // avoids charging the user's backup quota for our scratch space.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Export a Photos asset to a real file. Unavoidable — Photos assets are not seekable file
    /// URLs, and this is the one source kind that always costs a full copy.
    ///
    /// The destination is *this* actor's reservation URL, handed to the seam. See
    /// `PhotosAssetSource` for why that direction is load-bearing.
    public func exportPhotosAsset(_ localIdentifier: String, jobId: String) async throws -> URL {
        let bytes = try photos.metadata(forLocalIdentifier: localIdentifier).estimatedSizeBytes
        guard let reservation = try reserveRemainder(jobId: jobId, bytes: bytes, as: .copy) else {
            throw StorageError.stagingDenied
        }

        try? FileManager.default.removeItem(at: reservation.url)
        do {
            try await photos.export(localIdentifier: localIdentifier, to: reservation.url)
            return reservation.url
        } catch {
            release(jobId: jobId)
            throw StorageError.exportFailed
        }
    }

    /// Everything in the staging directory. Listed before the registry is read; see `collectOrphans`.
    public func stagedFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: stagingDirectory(), includingPropertiesForKeys: nil)
    }

    /// Reclaim staged files with no unfinished job. Crash-path cleanup for state-machine I5; called by
    /// the reconciler, which is the only component that knows which jobs are unfinished.
    ///
    /// Judged by name, `<jobId>.*`, and not by the path a row records: a copy still being made is
    /// recorded only once it is whole. For the same reason `files` must be listed *before* the jobs
    /// are read. A row always exists before its file does, so a listed file with no job in the later
    /// read really has no owner.
    public func collectOrphans(_ files: [URL], unfinishedJobIds: Set<String>) -> Int {
        var removed = 0
        for url in files where !unfinishedJobIds.contains(url.deletingPathExtension().lastPathComponent) {
            if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    public struct Reservation: Sendable {
        public let jobId: String
        public let url: URL
        public let bytes: Int64
        public let acquiredAt: Date
    }
}

public enum StoragePressure: Sendable { case ok, low, critical }
public enum StorageError: Error { case pressureRose, exportFailed, stagingDenied, invalidSourceRange }
