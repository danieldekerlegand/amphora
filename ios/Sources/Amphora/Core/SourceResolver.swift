import Foundation
import CryptoKit

/// Turns a caller-supplied URI into something the background session can send, copying only when
/// it must.
///
/// The decision ladder is the whole point (persistence-and-recovery.md §3): a real file URL costs
/// **zero** extra storage, because the background session uploads straight from it. Only a
/// `PHAsset` forces a copy — and that is the single iOS path where low storage can block an upload.
public actor SourceResolver {

    private let storage: StorageGovernor
    private let photos: any PhotosAssetSource

    private let flush: @Sendable (URL) async throws -> Void

    public init(storage: StorageGovernor, photos: any PhotosAssetSource = SystemPhotosAssetSource()) {
        self.init(storage: storage, photos: photos) { copy in
            let handle = try FileHandle(forUpdating: copy)
            defer { try? handle.close() }
            try handle.synchronize()
        }
    }

    /// `flush` puts a finished copy on disk.
    public init(
        storage: StorageGovernor, photos: any PhotosAssetSource,
        flush: @escaping @Sendable (URL) async throws -> Void
    ) {
        self.storage = storage
        self.flush = flush
        self.photos = photos
    }

    /// Throws when the source is missing or its size cannot be read: a guess of 0 "uploads" nothing.
    public func probe(_ uri: String) throws -> Probe { try probe(uri, at: UploadJob.fileURL(uri)) }

    private func probe(_ uri: String, at url: URL) throws -> Probe {
        if uri.hasPrefix("ph://") {
            let localId = String(uri.dropFirst("ph://".count))
            let asset = try photos.metadata(forLocalIdentifier: localId)
            let size = asset.estimatedSizeBytes
            return Probe(
                kind: .photosAsset,
                sizeBytes: size,
                // Without the size, which Photos only estimates and may estimate differently next time.
                fingerprint: Self.fingerprint(uri, 0, asset.modificationDate ?? .distantPast)
            )
        }

        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let size = Int64(fileSize)
        return Probe(
            kind: .file,
            sizeBytes: size,
            fingerprint: Self.fingerprint(uri, size, values.contentModificationDate ?? .distantPast)
        )
    }

    /// Cheap: (uri, size, mtime). Hashing 4 GB every launch costs minutes and battery for a check
    /// this already answers. See persistence-and-recovery.md §6.
    private static func fingerprint(_ uri: String, _ size: Int64, _ mtime: Date) -> String {
        let input = "\(uri)|\(size)|\(mtime.timeIntervalSince1970)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.compactMap { String(format: "%02x", $0) }.joined().prefix(32).description
    }

    public func isIntact(_ job: UploadJob) async -> Bool {
        // A staged copy that still exists is authoritative — the original may legitimately be gone
        // (a Photos asset deleted after we exported it) and the upload should still finish.
        if Self.stagedCopy(job) != nil { return true }
        // A damaged or lost copy can be made again, but not once the server holds bytes from it.
        if job.stagedPath != nil, job.uploadUrl != nil { return false }
        guard let probe = try? probe(job.sourceUri, at: job.sourceURL) else { return false }
        // A host that supplied its own fingerprint answers for edits; ours still catches a new size. Not
        // for Photos, whose size is an estimate: the job may already hold the measured one.
        if job.fingerprintIsHostSupplied == true {
            return probe.kind == .photosAsset || probe.sizeBytes == job.sizeBytes
        }
        return probe.fingerprint == job.fingerprint
    }

    /// The recorded copy, if it is all there.
    static func stagedCopy(_ job: UploadJob) -> URL? {
        guard let copy = job.stagedURL,
              let size = (try? FileManager.default.attributesOfItem(atPath: copy.path))?[.size] as? NSNumber,
              size.int64Value == job.sizeBytes else { return nil }
        return copy
    }

    /// Returns a staged file only when the source genuinely cannot be handed to the session
    /// directly. For `.file` this is always nil, which is the common and cheap path.
    public func stageIfRequired(_ job: UploadJob) async throws -> URL? {
        if let staged = Self.stagedCopy(job) { return staged }
        guard job.sourceKind == .photosAsset || job.sourceKind == .stagedCopy else { return nil }

        guard try await storage.reserveRemainder(jobId: job.id, bytes: job.sizeBytes, as: .copy) != nil else {
            throw TransportError.remainderStagingDenied(needed: job.sizeBytes)
        }
        let localId = String(job.sourceUri.dropFirst("ph://".count))
        let copy = try await storage.exportPhotosAsset(localId, jobId: job.id)
        // Before the row names it, or a power cut could leave a row that trusts a copy never written.
        try await flush(copy)
        return copy
    }

    public struct Probe: Sendable {
        public let kind: SourceKind
        public let sizeBytes: Int64
        public let fingerprint: String
    }
}
