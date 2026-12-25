import Foundation

/// The one call this transport makes into the session layer.
///
/// A protocol rather than the concrete `BackgroundSessionManager` so the I6 conformance vectors
/// (`Tests/Conformance/vectors.json` → `transportInvariants.i6NoChunkTempFiles`) can observe what
/// the transport hands over — which file, and how many bytes it expects to send — without standing
/// up a real background `URLSession` and putting a task on the wire. `BackgroundSessionManager` is
/// the only production conformer; the seam exists because "we hand over the original file, never a
/// slice of it" is a claim worth checking rather than asserting in a comment.
///
/// **`Sendable` is part of the contract, not a detail of one conformer.** `UploadTransport` is
/// `Sendable`, so anything a transport stores has to be. Requiring it here is what lets both
/// transports hold their session reference directly; before tasklist `140` the requirement lived
/// in a `BackgroundUploadStarter` wrapper struct instead, because `BackgroundSessionManager` had
/// no concurrency model to point at and `TUSKitTransport` — which holds the object directly — was
/// a standing `ios` CI error for it. It has one now (see that type's "Concurrency model"), so the
/// requirement is stated where it belongs and the wrapper is gone.
public protocol BackgroundUploadStarting: AnyObject, Sendable {
    func startUpload(jobId: String, request: URLRequest, fileURL: URL, expectedBytes: Int64) -> Int
    /// Lets the system carry on with an upload it created, from the server's offset. Nil, having started nothing,
    /// if that would hold it to fewer networks than `policy` allows by now.
    @available(iOS 17.0, *)
    func continueUpload(jobId: String, resumeData: Data, policy: UploadPolicy) -> Int?
    /// Reads the body from the file at `offset`. Background sessions refuse such a body, so this one
    /// ends when the app is suspended.
    func streamUpload(jobId: String, request: URLRequest, fileURL: URL, offset: Int64, expectedBytes: Int64) -> Int
}

extension BackgroundSessionManager: BackgroundUploadStarting {}

/// iOS 17+ path. The good one.
///
/// `URLSession` implements `draft-ietf-httpbis-resumable-upload`, but resumes only an upload **it**
/// created (measured: docs/reference/ios-background-transfer.md §3). So there is no request of our own
/// first. The system POSTs the original file, adds the draft's headers itself, and learns the upload's
/// URL from the `104`; cut off, it asks for the offset and sends the rest with no app code running.
///
/// The consequence that matters: **no chunk files, no remainder files, no staging.** Peak extra
/// storage is zero. This is the configuration that structurally cannot reproduce the
/// `TransferUtility` corruption bug, because there is nothing on disk for the OS to reclaim.
@available(iOS 17.0, *)
public struct NativeResumableTransport: UploadTransport {

    private let session: any BackgroundUploadStarting
    private let dialect: any WireDialect
    private let control: ControlPlaneClient

    public init(
        session: any BackgroundUploadStarting,
        dialect: any WireDialect = RufhDialect(),
        control: ControlPlaneClient
    ) {
        self.session = session
        self.dialect = dialect
        self.control = control
    }

    /// With resume data the upload exists already; only its URL never got here. The system knows it.
    public func create(job: UploadJob, resumeData: Data?) async throws -> Creation {
        if let resumeData, let taskId = session.continueUpload(jobId: job.id, resumeData: resumeData, policy: job.policy) {
            return .uploading(TransferHandle(taskIdentifier: taskId, stagedRemainderPath: nil))
        }
        guard let url = URL(string: job.endpoint) else { throw TransportError.missingUploadURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // The draft has no `Upload-Metadata`. HTTP has a place for these two entries, and for no other.
        request.setValue(job.metadata["filetype"] ?? job.contentType, forHTTPHeaderField: "Content-Type")
        if let name = job.metadata["filename"], let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            request.setValue("attachment; filename*=UTF-8''\(encoded)", forHTTPHeaderField: "Content-Disposition")
        }
        await control.authorize(&request)
        request.permitNetworks(of: job.policy)
        let taskId = session.startUpload(
            jobId: job.id, request: request, fileURL: job.fileURL, expectedBytes: job.sizeBytes
        )
        return .uploading(TransferHandle(taskIdentifier: taskId, stagedRemainderPath: nil))
    }

    public func head(uploadUrl: String) async throws -> HeadResult {
        try await control.head(uploadUrl: uploadUrl)
    }

    /// With resume data the system carries on by itself. Without it (the app was force-quit, or the
    /// system had none to give) the rest is streamed from the original file, which keeps the bytes the
    /// server already holds and writes nothing to disk, but only runs while the app does.
    public func startTransfer(job: UploadJob, from offset: Int64, resumeData: Data?) async throws -> TransferHandle {
        guard let url = job.uploadUrl.flatMap(URL.init(string:)) else {
            throw TransportError.missingUploadURL
        }
        if let resumeData, let taskId = session.continueUpload(jobId: job.id, resumeData: resumeData, policy: job.policy) {
            return TransferHandle(taskIdentifier: taskId, stagedRemainderPath: nil)
        }
        let fileURL = job.fileURL
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue(dialect.appendContentType, forHTTPHeaderField: "Content-Type")
        request.setValue(String(job.sizeBytes - offset), forHTTPHeaderField: "Content-Length")
        dialect.decorate(&request)
        // The whole remainder goes in one task, so this slice is always the final one.
        for (k, v) in dialect.appendHeaders(offset: offset, isFinalSlice: true) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        await control.authorize(&request)
        request.permitNetworks(of: job.policy)

        let taskId = session.streamUpload(
            jobId: job.id, request: request, fileURL: fileURL, offset: offset,
            expectedBytes: job.sizeBytes - offset
        )
        return TransferHandle(taskIdentifier: taskId, stagedRemainderPath: nil)
    }

    public func terminate(uploadUrl: String, unless: @Sendable () async throws -> Bool) async throws {
        try await control.terminate(uploadUrl: uploadUrl, unless: unless)
    }
}

extension URLRequest {
    /// The session allows every network, because the choice is the job's. A background session waits for one
    /// that is allowed; the streaming one fails, and the next attempt meets the engine's own gate.
    mutating func permitNetworks(of policy: UploadPolicy) {
        allowsConstrainedNetworkAccess = policy.allowsConstrainedNetwork
        allowsExpensiveNetworkAccess = policy.allowsExpensiveNetwork
    }
}

public enum TransportError: Error, Equatable {
    case missingUploadURL
    case missingLocation
    case missingOffset
    case unexpectedOffset(actual: Int64)
    case badResponse
    case gone
    case http(Int)
    case remainderStagingDenied(needed: Int64)
}
