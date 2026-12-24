import Foundation
#if canImport(Darwin)
/// TEMPORARY. Logs what Apple's URLSession does with an upload it created itself, to choose the fix for
/// `fix-ios-native-wire`. Removed once docs/reference/ios-background-transfer.md records the answer.
final class ResumeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var done: CheckedContinuation<(Error?, Int), Never>?
    private var on104: (() -> Void)?
    static let size = 3_000_000

    static func run() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("probe.bin")
        try Data((0..<size).map { UInt8($0 % 251) }).write(to: file)

        print("== probe: POST, cut three times")
        try await attempt(file, try Server(cuts: 3), resume: false)
        print("== probe: POST, then the server goes away for good")
        try await attempt(file, try Server(cuts: 1, dies: true), resume: true)
        print("== probe: POST, canceled with resume data, resumed in a new session")
        try await attempt(file, try Server(cuts: 0, stalls: true), resume: true, cancel: true)
        print("== probe: PATCH from 1000000 with a streamed body")
        let server = try Server(cuts: 0)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/files/one")!)
        request.httpMethod = "PATCH"
        request.setValue("1000000", forHTTPHeaderField: "Upload-Offset")
        request.setValue("2000000", forHTTPHeaderField: "Content-Length")
        let handle = try Data(contentsOf: file).dropFirst(1_000_000)
        request.httpBodyStream = InputStream(data: Data(handle))
        let probe = ResumeProbe(), session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        report("streamed", await probe.finish(session.uploadTask(withStreamedRequest: request)))
        try await realTusd()
    }

    private static func attempt(_ file: URL, _ server: Server, resume: Bool, cancel: Bool = false) async throws {
        try await upload(file, "http://127.0.0.1:\(server.port)/files/", resume: resume, cancel: cancel) { server.stalls = false }
    }

    private static func upload(_ file: URL, _ url: String, resume: Bool, cancel: Bool, before: () -> Void = {}) async throws {
        let probe = ResumeProbe()
        let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        let task = session.uploadTask(with: request, fromFile: file)
        let box = Box()
        if cancel {
            probe.on104 = { DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                task.cancel(byProducingResumeData: { box.data = $0; print("   cancel gave \($0?.count ?? 0) bytes of resume data") }) } }
        }
        let started = Date()
        let first = await probe.finish(task)
        report("first (\(Int(Date().timeIntervalSince(started))) s)", first)
        try await Task.sleep(nanoseconds: 200_000_000)
        let blob = box.data ?? (first.0 as? URLError)?.uploadTaskResumeData
        print("   resume data: \(blob?.count ?? 0) bytes")
        guard resume, let blob else { return }
        before()
        let second = ResumeProbe()
        let fresh = URLSession(configuration: .ephemeral, delegate: second, delegateQueue: nil)
        report("resumed", await second.finish(fresh.uploadTask(withResumeData: blob)))
    }

    private static func realTusd() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tusd-probe", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #if arch(x86_64)
        let name = "tusd_darwin_amd64"
        #else
        let name = "tusd_darwin_arm64"
        #endif
        let shell = """
        cd '\(dir.path)' && curl -fsSL -o t.zip https://github.com/tus/tusd/releases/download/v2.10.4/\(name).zip && unzip -qo t.zip \
        && (nohup \(name)/tusd -host 127.0.0.1 -port 18090 -enable-experimental-protocol -upload-dir data >tusd.log 2>&1 &) ; sleep 2
        """
        sh(shell)
        let big = dir.appendingPathComponent("big.bin")
        sh("dd if=/dev/urandom of='\(big.path)' bs=1048576 count=400 2>/dev/null")
        for cancel in [false, true] {
            print("== probe: tusd v2.10.4, \(cancel ? "canceled and resumed" : "straight through")")
            sh("rm -rf '\(dir.path)/data'; mkdir '\(dir.path)/data'")
            try await upload(big, "http://127.0.0.1:18090/files/", resume: cancel, cancel: cancel)
            sh("cd '\(dir.path)'; for f in data/*; do case $f in *.info) cat $f; echo;; *) ls -l $f; cmp $f big.bin && echo '   identical';; esac; done")
        }
        sh("tail -12 '\(dir.path)/tusd.log'; pkill -f 'tusd -host 127.0.0.1 -port 18090'")
    }

    private static func sh(_ script: String) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", script]
        fflush(stdout); try? p.run(); p.waitUntilExit()
    }

    private static func report(_ name: String, _ r: (Error?, Int)) {
        print("   \(name): \(r.1) \(r.0.map { "\(($0 as NSError).code) \($0.localizedDescription)" } ?? "ok")")
    }

    private final class Box: @unchecked Sendable { var data: Data? }

    private func finish(_ task: URLSessionUploadTask) async -> (Error?, Int) {
        await withCheckedContinuation { done = $0; task.resume() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        done?.resume(returning: (error, (task.response as? HTTPURLResponse)?.statusCode ?? 0)); done = nil
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didReceiveInformationalResponse r: HTTPURLResponse) {
        print("   delegate saw \(r.statusCode), Location \(r.value(forHTTPHeaderField: "Location") ?? "none"), \(task.countOfBytesSent) bytes sent")
        on104?(); on104 = nil
    }

    /// Holds one upload. Cuts each of the first `cuts` bodies short by a third of the file.
    final class Server: @unchecked Sendable {
        let port: UInt16
        var stalls: Bool
        private var cuts: Int, stored = 0
        private let dies: Bool
        private let listener: Int32

        init(cuts: Int, dies: Bool = false, stalls: Bool = false) throws {
            self.cuts = cuts; self.dies = dies; self.stalls = stalls
            let listener = socket(AF_INET, SOCK_STREAM, 0); self.listener = listener
            var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
            var n = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(listener, $0, n); _ = listen(listener, 8); _ = getsockname(listener, $0, &n) } }
            port = UInt16(bigEndian: a.sin_port)
            Thread.detachNewThread { [self] in
                while true {
                    let c = accept(listener, nil, nil); if c < 0 { return }
                    Thread.detachNewThread { [self] in serve(c); close(c); fflush(stdout) }
                }
            }
        }

        private func serve(_ c: Int32) {
            var data = Data(), chunk = [UInt8](repeating: 0, count: 65536)
            func more() -> Bool { let k = recv(c, &chunk, chunk.count, 0); if k > 0 { data.append(contentsOf: chunk[0..<k]) }; return k > 0 }
            func reply(_ s: String) { _ = Array(s.utf8).withUnsafeBytes { send(c, $0.baseAddress, $0.count, 0) } }
            let blank = Data("\r\n\r\n".utf8)
            while data.range(of: blank) == nil { if !more() { return } }
            let end = data.range(of: blank)!
            let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            data = Data(data[end.upperBound...])
            func header(_ n: String) -> String? { lines.first { $0.lowercased().hasPrefix(n + ":") }.map { String($0.split(separator: ":", maxSplits: 1)[1]).trimmingCharacters(in: .whitespaces) } }
            print("   > " + ([lines[0]] + lines.dropFirst().filter { $0.lowercased().hasPrefix("upload") || $0.lowercased().hasPrefix("content") || $0.lowercased().hasPrefix("transfer") }).joined(separator: " | "))
            let version = header("upload-draft-interop-version").map { "Upload-Draft-Interop-Version: \($0)\r\n" } ?? ""
            if lines[0].hasPrefix("HEAD") {
                reply("HTTP/1.1 204 No Content\r\n\(version)Upload-Offset: \(stored)\r\nUpload-Complete: ?0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
                return
            }
            if lines[0].hasPrefix("POST") { reply("HTTP/1.1 104 Upload Resumption Supported\r\n\(version)Location: http://127.0.0.1:\(port)/files/one\r\n\r\n") }
            let length = Int(header("content-length") ?? "") ?? 0
            if stalls {
                while data.count < 500_000 { if !more() { break } }
                stored += data.count
                while stalls { usleep(10_000) }
                return
            }
            if cuts > 0 {
                cuts -= 1
                while data.count < 600_000 { if !more() { break } }
                stored += data.count
                usleep(200_000)
                if dies { close(listener) }
                return
            }
            while data.count < length { if !more() { break } }
            print("     body \(data.count) of \(length)")
            stored += data.count
            reply("HTTP/1.1 201 Created\r\n\(version)Upload-Offset: \(stored)\r\nUpload-Complete: ?1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        }
    }
}
#endif
