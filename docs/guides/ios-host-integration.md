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
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let store = try! SQLiteUploadStore(
            url: appSupport.appendingPathComponent("amphora.sqlite")
        )
        await AmphoraUploader.shared.configure(store: store)
        let report = await AmphoraUploader.shared.ready()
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
    Task {
        await AmphoraUploader.shared.handleBackgroundEvents(
            identifier: identifier, completionHandler: completionHandler
        )
    }
}
```

Info.plist needs no `UIBackgroundModes` entry for this. Background `URLSession` transfers are
managed by the system daemon, not by app background execution — a common misconfiguration is
adding `fetch`/`processing` modes and concluding they are what makes uploads work.

## What your server needs

On iOS 17+ uploads speak the IETF draft. tusd does so only when started with
`-enable-experimental-protocol`, and v2.4.0 is too old; v2.10.4 is the version tested. Behind a proxy, the
`104` interim response must get through, or uploads run but start over when interrupted. The server is
told the content type and `metadata["filename"]`, and no other metadata. iOS 15 and 16 speak tus 1.0.

The `Authorization` header an upload starts with is also the one the system resumes it with. If the token
expires in between, the rest is sent with a new one, but only while the app is running.
