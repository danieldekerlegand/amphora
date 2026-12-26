# iOS host integration

> **Status:** Draft · **Updated:** 2026-12-25 · **Owner:** Daniel DeKerlegand

Two call sites, both mandatory.

```swift
// AppDelegate.swift

func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
) -> Bool {
    // Before anything else. iOS may have relaunched this process *specifically* to deliver
    // background-session events; if the session and delegate do not exist when those events are
    // replayed, they are lost and in-flight uploads stall with no error.
    Task {
        // A real host handles these errors: the registry cannot be read before the first unlock after a restart.
        // Asking `ready()` again tries the launch again.
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // It does not exist on a new install.
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let store = try! SQLiteUploadStore(
            url: appSupport.appendingPathComponent("amphora.sqlite")
        )
        await AmphoraUploader.shared.configure(store: store)
        let report = try await AmphoraUploader.shared.ready()
        // report.adopted   — still transferring; re-attached without restarting
        // report.recovered — orphaned but resumed from the server's offset
    }
    return true
}

func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
) {
    // Not optional. Fail to invoke this handler and iOS first deprioritises, then stops,
    // relaunching the app for background events — uploads quietly stop progressing.
    // It may run before the task above has finished. The handler is kept until it can be used.
    AmphoraUploader.shared.handleBackgroundEvents(identifier: identifier, completionHandler: completionHandler)
}
```

Info.plist needs no `UIBackgroundModes` entry for this. Background `URLSession` transfers are
managed by the system daemon, not by app background execution — a common misconfiguration is
adding `fetch`/`processing` modes and concluding they are what makes uploads work.

On a simulator, a build without code signing (`CODE_SIGNING_ALLOWED=NO`, common in CI) has no
`application-identifier`, and the system refuses all its background uploads: every one fails with
`NSURLErrorDomain -1` before a request is sent. Sign it ad hoc with that entitlement, as
[the example does](../../packages/react-native/example/e2e/simulator.entitlements). Seen in CI, Xcode 16.4.

## What your server needs

On iOS 17+ uploads speak the IETF draft. tusd does so only when started with
`-enable-experimental-protocol`, and v2.4.0 is too old; v2.10.4 is the version tested. Behind a proxy, the
`104` interim response must get through, or uploads run but start over when interrupted. The server is
told the content type and `metadata["filename"]`, and no other metadata. iOS 15 and 16 speak tus 1.0.

The `Authorization` header an upload starts with is also the one the system resumes it with. If the token
expires in between, the rest is sent with a new one, but only while the app is running.

## Corrections

**2026-12-25, `fix-ios-guide-launch-race`.** The sample started two tasks whose order nothing fixed, and the handler
was dropped when its task ran first. The library now keeps it. The sample also wrote to a folder that does not
exist on a new install. Read from `AmphoraUploader.swift` and `SystemCompletions.swift`.

**What this pass did not check:** the sample was not compiled, and no device has run it.
