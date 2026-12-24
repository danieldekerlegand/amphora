import Foundation
#if canImport(Darwin)
/// TEMPORARY. Logs what Apple's URLSession sends when an upload is cut off, with and without a server
/// that offers resumption (104). Removed once docs/reference/ios-background-transfer.md records the answer.
final class ResumeProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var done: CheckedContinuation<(Error?, Int), Never>?
    static let size = 3_000_000, cut = 1_000_000

    static func run() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("probe.bin")
        try Data((0..<size).map { UInt8($0 % 251) }).write(to: file)
        for (name, method, offers) in [("POST with 104", "POST", true), ("PATCH with 104", "PATCH", true), ("PATCH without 104", "PATCH", false)] {
            print("== probe: \(name)")
            let port = try serve(offers: offers)
            let probe = ResumeProbe()
            let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/files/")!)
            request.httpMethod = method
            if method == "PATCH" {
                request.setValue("application/partial-upload", forHTTPHeaderField: "Content-Type")
                request.setValue("8", forHTTPHeaderField: "Upload-Draft-Interop-Version")
                request.setValue("0", forHTTPHeaderField: "Upload-Offset")
                request.setValue("?1", forHTTPHeaderField: "Upload-Complete")
            }
            let first = await probe.finish(session.uploadTask(with: request, fromFile: file))
            let blob = (first.0 as? URLError)?.uploadTaskResumeData
            print("   first: \(first.1) \(first.0.map { "\($0)".prefix(120) } ?? "ok"), resume data: \(blob?.count ?? 0) bytes")
            if let blob {
                let second = await probe.finish(session.uploadTask(withResumeData: blob))
                print("   resumed: \(second.1) \(second.0.map { "\($0)".prefix(120) } ?? "ok")")
            }
        }
    }

    private func finish(_ task: URLSessionUploadTask) async -> (Error?, Int) {
        await withCheckedContinuation { done = $0; task.resume() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        done?.resume(returning: (error, (task.response as? HTTPURLResponse)?.statusCode ?? 0)); done = nil
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didReceiveInformationalResponse r: HTTPURLResponse) {
        print("   delegate saw \(r.statusCode)")
    }

    private static func serve(offers: Bool) throws -> UInt16 {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            _ = bind(listener, $0, n); _ = listen(listener, 8); _ = getsockname(listener, $0, &n) } }
        let port = UInt16(bigEndian: a.sin_port)
        Thread.detachNewThread {
            var bodies = 0
            while true {
                let c = accept(listener, nil, nil); if c < 0 { return }
                var data = Data(), chunk = [UInt8](repeating: 0, count: 65536)
                func more() -> Bool { let k = recv(c, &chunk, chunk.count, 0); if k > 0 { data.append(contentsOf: chunk[0..<k]) }; return k > 0 }
                func reply(_ s: String) { _ = Array(s.utf8).withUnsafeBytes { send(c, $0.baseAddress, $0.count, 0) } }
                let blank = Data("\r\n\r\n".utf8)
                while data.range(of: blank) == nil { if !more() { break } }
                guard let end = data.range(of: blank) else { close(c); continue }
                let head = String(decoding: data[..<end.lowerBound], as: UTF8.self); data = Data(data[end.upperBound...])
                let lines = head.components(separatedBy: "\r\n")
                print("   > " + ([lines[0]] + lines.dropFirst().filter { $0.lowercased().hasPrefix("upload") || $0.lowercased().hasPrefix("content") }).joined(separator: " | "))
                let version = lines.first { $0.lowercased().hasPrefix("upload-draft-interop-version") }.map { "\($0)\r\n" } ?? ""
                if head.hasPrefix("HEAD") {
                    reply("HTTP/1.1 204 No Content\r\n\(version)Upload-Offset: \(cut)\r\nUpload-Complete: ?0\r\nUpload-Incomplete: ?1\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n")
                } else {
                    bodies += 1
                    if bodies == 1 {
                        if offers { reply("HTTP/1.1 104 Upload Resumption Supported\r\n\(version)Location: http://127.0.0.1:\(port)/files/one\r\n\r\n") }
                        while data.count < cut { if !more() { break } }
                        usleep(300_000)
                    } else {
                        let length = lines.first { $0.lowercased().hasPrefix("content-length") }.flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                        while data.count < length { if !more() { break } }
                        print("     body \(data.count) bytes, first byte is source[\(data.first.map { String($0) } ?? "-") mod 251]; source[cut] is \(cut % 251)")
                        reply("HTTP/1.1 201 Created\r\n\(version)Upload-Offset: \(size)\r\nUpload-Complete: ?1\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                    }
                }
                close(c); fflush(stdout)
            }
        }
        return port
    }
}
#endif
