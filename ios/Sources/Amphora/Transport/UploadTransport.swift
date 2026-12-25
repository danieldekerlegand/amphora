import Foundation

/// What a transfer strategy must provide. Two implementations exist because iOS 17 changed the
/// economics completely — see `NativeResumableTransport` and `TUSKitTransport`.
public protocol UploadTransport: Sendable {
    /// Creates the remote upload resource, either on its own or with the bytes following in the same
    /// request. The URL is persisted as soon as it is known (state machine I2).
    /// `resumeData` is what the system left of an upload it had begun for this job, if it left any.
    func create(job: UploadJob, resumeData: Data?) async throws -> Creation

    /// The authoritative offset. Called before every entry into `.uploading` (I1).
    func head(uploadUrl: String) async throws -> HeadResult

    /// Begin or continue the transfer. Returns once the transfer is *scheduled*, not finished;
    /// completion arrives through the session delegate. `resumeData` is what the system left when an
    /// earlier task for this upload stopped, if it left any.
    func startTransfer(job: UploadJob, from offset: Int64, resumeData: Data?) async throws -> TransferHandle

    /// tus Termination extension. Always issuable, because the URL was persisted before the first
    /// byte — that is what makes an orphaned job cancelable. `unless` is asked last, right before the
    /// request goes out.
    func terminate(uploadUrl: String, unless: @Sendable () async throws -> Bool) async throws
}

public enum Creation: Sendable {
    /// The remote exists and holds nothing yet.
    case created(CreateResult)
    /// The system is creating the remote and sending the file in one task. The URL is reported by the
    /// session delegate as `remoteCreated`, once the server has given it.
    case uploading(TransferHandle)
}

public struct CreateResult: Sendable {
    public let uploadUrl: String
    public let expiresAt: Date?

    public init(uploadUrl: String, expiresAt: Date?) {
        self.uploadUrl = uploadUrl
        self.expiresAt = expiresAt
    }
}

public struct HeadResult: Sendable {
    public let offset: Int64
    public let expiresAt: Date?

    public init(offset: Int64, expiresAt: Date?) {
        self.offset = offset
        self.expiresAt = expiresAt
    }
}

public struct TransferHandle: Sendable {
    public let taskIdentifier: Int?
    /// Set when the strategy had to materialise a remainder file. Tracked so the storage
    /// reservation can be released on every exit path (I5).
    public let stagedRemainderPath: String?

    public init(taskIdentifier: Int?, stagedRemainderPath: String?) {
        self.taskIdentifier = taskIdentifier
        self.stagedRemainderPath = stagedRemainderPath
    }
}

extension UploadTransport {
    public func terminate(uploadUrl: String) async throws {
        try await terminate(uploadUrl: uploadUrl, unless: { false })
    }

    /// True once the remote is no longer this job's to delete. False is the server refusing or out of reach,
    /// and then the remote is still there to be asked about next time.
    ///
    /// A server that names an upload after its file gives a second upload of that file the first one's URL.
    /// The remote is the second one's from then on, finished or not. Asked once the request is ready to go,
    /// because the host may take its time over a token.
    func deleteUnlessNamed(in store: any UploadStore, _ uploadUrl: String) async -> Bool {
        (try? await terminate(uploadUrl: uploadUrl, unless: { try await store.isNamed(uploadUrl) })) != nil
    }
}

/// Chooses a strategy per device. Deliberately explicit rather than a silent fallback: the two
/// paths have materially different storage behaviour, and callers deserve to be able to log
/// which one they got when diagnosing a field report.
public enum TransportSelector {
    public static func select(
        session: BackgroundSessionManager,
        storage: StorageGovernor,
        tokenProvider: @escaping @Sendable () async -> String? = { nil }
    ) -> any UploadTransport {
        if #available(iOS 17.0, *) {
            let dialect = RufhDialect()
            return NativeResumableTransport(
                session: session, dialect: dialect,
                control: ControlPlaneClient(dialect: dialect, tokenProvider: tokenProvider)
            )
        }
        let dialect = Tus10Dialect()
        return TUSKitTransport(
            session: session, storage: storage, dialect: dialect,
            control: ControlPlaneClient(dialect: dialect, tokenProvider: tokenProvider)
        )
    }
}

public enum TusProtocol {
    /// Pin it. A server that outruns the deployed app population must fail loudly and
    /// distinguishably, not as a generic upload error. See platform-constraints.md §5.
    ///
    /// 6 is what `URLSession` was measured to send (docs/reference/ios-background-transfer.md §3) and what
    /// tusd v2.10.4 answers. It covers *our* requests about an upload the system created; the system
    /// states its own revision on its own — see wire-protocol.md §"The iOS interop-version hazard".
    public static let interopVersion = "6"
}
