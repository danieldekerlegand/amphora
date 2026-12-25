import Foundation

/// One upload, in memory, on a real socket. What `URLSession` puts on the wire cannot be learned from
/// the request it was handed, so the tests that care about bytes have to receive them.
///
/// Whether the wire format is right is `integration/tusd`'s question, asked of a real server.
final class FakeTusServer: @unchecked Sendable {
    private let lock = NSLock()
    private let listener: Int32
    private var stored = Data()
    private var length = 0
    private var log: [String] = []
    private var cuts: [Int] = []
    private var kinds: [String] = []
    private var types: [String] = []
    var contentTypes: [String] { lock.withLock { types } }
    private var holding = false
    private var held = 0

    let endpoint: String

    /// What the server holds, and the requests that put it there, as "METHOD status".
    var bytes: Data { lock.withLock { stored } }
    var requests: [String] { lock.withLock { log } }
    /// `Upload-Metadata` of each request that has it.
    var metadata: [String] { lock.withLock { kinds } }

    /// Drop the connection of the next request with a body once this many bytes of it have been stored.
    func cutNextPatch(after count: Int) { lock.withLock { cuts.append(count) } }
    /// Store this many bytes of the next body, then read no more until the client goes away.
    func stallNextBody(after count: Int) { lock.withLock { stall = count } }
    private var stall: Int?
    /// An upload that already holds these.
    func preload(_ bytes: Data, of total: Int) { lock.withLock { stored = bytes; length = total } }

    /// While true, a request with a body is received and not answered. Turned off, those whose client is still there are.
    /// Answer the HEAD that confirms a complete upload with 503, once.
    private var redirects = false
    func refuseNextFinalHead() { lock.withLock { refusesNextFinalHead = true } }
    private var refusesNextFinalHead = false

    var holdsPatches: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
    /// Requests that have been held so far.
    var heldPatches: Int { lock.withLock { held } }

    init() throws {
        signal(SIGPIPE, SIG_IGN)
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listener = self.listener
        let port: UInt16? = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard bind(listener, $0, size) == 0, listen(listener, 16) == 0,
                      getsockname(listener, $0, &size) == 0 else { return nil }
                return $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
            }
        }
        guard let port else { throw POSIXError(.EADDRNOTAVAIL) }
        endpoint = "http://127.0.0.1:\(port)/files/"
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(listener, nil, nil)
                if client < 0 { return }
                Thread.detachNewThread { [self] in serve(client); close(client) }
            }
        }
    }

    private func serve(_ client: Int32) {
        var buffer = Data()
        func receive() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = recv(client, &chunk, chunk.count, 0)
            if count > 0 { buffer.append(contentsOf: chunk[0..<count]) }
            return count > 0
        }
        let blank = Data("\r\n\r\n".utf8)
        while buffer.range(of: blank) == nil { if !receive() { return } }
        let end = buffer.range(of: blank)!
        let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        buffer = Data(buffer[end.upperBound...])
        let method = String(lines[0].split(separator: " ")[0])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            headers[parts[0].lowercased()] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        let contentLength = Int(headers["content-length"] ?? "0")!

        // `URLSession` states a draft revision for an upload it may resume, and needs the 104 to do it.
        let draft = headers["upload-draft-interop-version"].map { "Upload-Draft-Interop-Version: \($0)\r\n" } ?? ""
        let hasBody = contentLength > 0
        func reply(_ text: String) { _ = Array(text.utf8).withUnsafeBytes { send(client, $0.baseAddress, $0.count, 0) } }
        if method == "POST", hasBody {
            let isRedirected = lock.withLock { stored = Data(); length = contentLength; return redirects }
            if !draft.isEmpty, !isRedirected { reply("HTTP/1.1 104 Upload Resumption Supported\r\n\(draft)Location: \(endpoint)one\r\n\r\n") }
        }
        if hasBody, let cut = lock.withLock({ cuts.isEmpty ? nil : cuts.removeFirst() }) {
            while buffer.count < cut { if !receive() { return } }
            lock.withLock { stored.append(buffer.prefix(cut)); log.append("\(method) cut") }
            // The client must have read the 104 before the connection goes.
            if !draft.isEmpty { usleep(200_000) }
            return
        }
        if hasBody, let count = lock.withLock({ defer { stall = nil }; return stall }) {
            while buffer.count < count { if !receive() { return } }
            lock.withLock { stored.append(buffer.prefix(count)); held += 1; log.append("\(method) stalled") }
            while receive() { buffer.removeAll() }
            return
        }
        if headers["transfer-encoding"] == "chunked" {
            // How a streamed body may arrive. The last chunk is empty.
            while buffer.suffix(5) != Data("0\r\n\r\n".utf8) { if !receive() { return } }
            buffer = Self.unchunked(buffer)
        }
        while buffer.count < contentLength { if !receive() { return } }
        if hasBody, holdsPatches {
            lock.withLock { held += 1 }
            while holdsPatches { usleep(2_000) }
            var next: UInt8 = 0
            if recv(client, &next, 1, Int32(MSG_PEEK) | Int32(MSG_DONTWAIT)) == 0 { return }
        }

        let (status, extra) = lock.withLock { answer(method, headers, buffer) }
        let response = "HTTP/1.1 \(status) Status\r\nContent-Length: 0\r\nConnection: close\r\n\(draft)\(extra)\r\n"
        reply(response)
        shutdown(client, Int32(SHUT_WR))
    }

    private static func unchunked(_ body: Data) -> Data {
        var rest = body[...], whole = Data()
        while let end = rest.range(of: Data("\r\n".utf8)),
              let size = Int(String(decoding: rest[..<end.lowerBound], as: UTF8.self), radix: 16), size > 0 {
            whole.append(rest[end.upperBound..<(end.upperBound + size)])
            rest = rest[(end.upperBound + size + 2)...]
        }
        return whole
    }

    /// Answer the next creation with a redirect to an ordinary page, as a proxy does once a session expires.
    func redirectNextCreation() { lock.withLock { redirects = true } }

    private func answer(_ method: String, _ headers: [String: String], _ body: Data) -> (Int, String) {
        var status = 204, extra = ""
        if let kind = headers["upload-metadata"] { kinds.append(kind) }
        if let type = headers["content-type"] { types.append(type) }
        switch method {
        // Every request must carry the host's token, the ones the system makes for itself included.
        case _ where headers["authorization"] != "host-token": status = 401
        case "POST" where redirects:
            redirects = false
            (status, extra) = (302, "Location: /login\r\n")
        case "GET": status = 200
        case "POST":
            stored = body
            if body.isEmpty { length = Int(headers["upload-length"] ?? "0")! }
            (status, extra) = (201, "Location: /files/one\r\nUpload-Offset: \(stored.count)\r\n")
        case "HEAD" where refusesNextFinalHead && stored.count == length:
            refusesNextFinalHead = false
            status = 503
        case "HEAD":
            (status, extra) = (200, "Upload-Offset: \(stored.count)\r\nUpload-Complete: ?\(stored.count == length ? 1 : 0)\r\nCache-Control: no-store\r\n")
        case "PATCH" where headers["upload-offset"] != "\(stored.count)": status = 409
        case "PATCH" where stored.count + body.count > length: status = 413
        case "PATCH":
            stored.append(body)
            extra = "Upload-Offset: \(stored.count)\r\n"
        default: break
        }
        log.append("\(method) \(status)")
        return (status, extra)
    }
}
