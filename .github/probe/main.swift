import UIKit

// Temporary. What makes the simulator's nsurlsessiond drop a background upload?
final class Probe: NSObject, URLSessionDataDelegate {
    let name: String
    var session: URLSession!
    init(_ name: String, _ change: (URLSessionConfiguration) -> Void) {
        self.name = name
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "probe.\(name)")
        config.isDiscretionary = false
        change(config)
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    func start(_ file: URL, _ change: (URLSessionUploadTask) -> Void = { _ in }) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:18091/files/")!)
        request.httpMethod = "POST"
        request.setValue("?1", forHTTPHeaderField: "Upload-Complete")
        request.setValue("6", forHTTPHeaderField: "Upload-Draft-Interop-Version")
        let task = session.uploadTask(with: request, fromFile: file)
        change(task)
        task.resume()
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let e = error as NSError?
        NSLog("PROBE %@ status %d error %@ sent %lld", name, status, e.map { "\($0.domain) \($0.code)" } ?? "none", task.countOfBytesSent)
    }
}

final class Delegate: UIResponder, UIApplicationDelegate {
    var probes: [Probe] = []
    func application(_ a: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("p.bin")
        try! Data(count: 3_000_000).write(to: file)
        func later(_ s: Double, _ work: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: work) }
        NSLog("PROBE begins")
        later(1) { let p = Probe("plain") { _ in }; self.probes.append(p); p.start(file) }
        later(15) {
            let p = Probe("amphora") { $0.sessionSendsLaunchEvents = true; $0.timeoutIntervalForResource = 604_800
                $0.allowsConstrainedNetworkAccess = true; $0.allowsExpensiveNetworkAccess = true }
            self.probes.append(p)
            p.start(file) { $0.taskDescription = "x"; $0.countOfBytesClientExpectsToSend = 3_000_000 }
        }
        later(30) { NSLog("PROBE ends") }
        return true
    }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(Delegate.self))
