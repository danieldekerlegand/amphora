# iOS background transfer

> **Status:** Draft · **Updated:** 2026-09-03 · **Owner:** Daniel DeKerlegand

iOS is the platform where the OS does the most for us and permits the least improvisation.
Everything below follows from one fact: **the transfer is run by a system daemon, not by our
process.** We schedule work and receive callbacks; we do not drive a loop.

---

## 1. One session, stable identifier, created at launch

`BackgroundSessionManager` owns exactly one `URLSession` built with
`URLSessionConfiguration.background(withIdentifier:)`, and creates it eagerly in `init` rather
than on first use. Three consequences:

- Two live sessions sharing an identifier is a runtime error.
- A changing identifier orphans every in-flight task — permanently, since the tasks belong to the
  old identifier and nothing can enumerate them again.
- The session must exist **before** events arrive. iOS may relaunch the app specifically to
  deliver background events, and anything replayed before the delegate exists is lost.

Background sessions also constrain the API surface: **`uploadTask(with:fromFile:)` only.** Data
bodies and streamed requests are unsupported, and completion handlers are unavailable because the
app can be terminated between starting a task and its completion — a closure has nowhere to live.
Delegate callbacks are the only channel.

`urlSessionDidFinishEvents(forBackgroundURLSession:)` must invoke the handler the app delegate
stored. Skipping it does not raise an error; iOS simply deprioritises and then stops relaunching
the app, and uploads quietly stop progressing. See
[`guides/ios-host-integration.md`](../guides/ios-host-integration.md).

---

## 2. Identifying a task after relaunch

Task *objects* do not survive relaunch — the session recreates them, so object identity and any
associated state are gone. What survives:

- `taskIdentifier` — same value as before
- `originalRequest.url` — same URL
- `taskDescription` — an arbitrary string we control

So `startUpload` stamps `taskDescription = job.id` and persists `taskIdentifier` on the row. The
reconciler matches on either. This pair is the entire basis of the adopt path; without it, a
relaunched app can see that *some* upload is running but not *which*.

A task with no `taskDescription` is cancelled on sight. An unattributable task is worse than
useless — it keeps writing to an upload URL we no longer track, and it will race whatever we
start to replace it.

---

## 3. Two transports, chosen by OS version

| | iOS 17+ (`NativeResumableTransport`) | Pre-17 (`TUSKitTransport`) |
|---|---|---|
| Resumption | OS-native, implements the IETF draft | manual, via `Upload-Offset` |
| Background resume | automatic, no app code | requires a remainder file on disk |
| Peak extra storage | **0** | up to 1× remaining bytes |
| Interrupt behaviour | resumes at offset | pre-17 OS retries **from the beginning** |

On iOS 17+ the **system creates the upload**: we hand it a plain `POST` of the original file, and it adds
the draft's headers, takes the `104 Upload Resumption Supported`, and after an interruption asks for the
offset and sends the rest. `cancelByProducingResumeData()` gives a resume blob for a pause, and a failed
upload can carry one in `URLError.uploadTaskResumeData`. The blob is stored, given to the next task,
used once, and dropped with its upload. The system repeats the headers the upload was created with, so a
token that has expired since is refused; the engine then asks the host for a new one and streams the rest,
which needs the app running. Prefer tokens that outlast an upload.

A resumed task does not say which upload it resumed. Its requests and its response all give the endpoint as
their URL, and only the `PATCH` in its `URLSessionTaskMetrics` names the upload (printed by a probe on macOS 15,
run `51708016934`, 2026-12-25; not checked on iOS or in a background session). That is where the engine reads
it when the row has none.

Some ends leave no blob: a force-quit, for one, may not. The rest is then **streamed** from the original
file at the server's offset, by an ordinary session. That loses nothing and stages nothing, but a
background session refuses such a body, so it runs only while the app does.

We hand the system the original file and it manages the offset internally. No chunk files, no
remainder files, no staging — the configuration that structurally cannot reproduce the original
corruption bug, because there is nothing on disk for the OS to reclaim.

### What `URLSession` was observed to do

Measured on macOS 15 (Xcode 16.4, Swift 6.1.2) in CI runs `51666438410` and `51666453271` (Intel and
arm64) and `51667323592` (Intel), with foreground sessions. **Not** measured on iOS, in a background
session, or on a device. The probe is in commit `122b071`.

| The task | Cut off by the server | Canceled with resume data |
|---|---|---|
| Our `PATCH` to a URL we created, which is what this library used to send | Fails. No retry, no resume data, whether or not the server answers `104` | not tried |
| A plain `POST` of the file, where the system creates the upload | Resumes by itself: `HEAD`, then a `PATCH` holding only the remainder. Three cuts in a row, one task, `201` | 2.9 KB of resume data; a new session carries on from the server's offset |

- The system resumes only an upload **it** created.
- For its own uploads it sends draft revision **6**, and adds the headers itself. The new URL reaches the
  delegate in the `104`'s `Location`; no body bytes had been counted as sent by then.
- If the server cannot be reached to resume, the task fails and its error carries the resume data.
- tusd **v2.10.4** with `-enable-experimental-protocol` completed a 400 MB upload this way, and one
  canceled after 58 MB and resumed. Both files compared identical. tusd **v2.4.0**, once pinned in
  `integration/tusd`, refuses revision 6 (`412`).
- A `PATCH` from an offset with a *streamed* body works, with nothing written to disk. Background
  sessions do not accept streamed bodies (§1), so it serves only while the app is running.

---

## 4. The pre-iOS-17 compromise, stated plainly

Below iOS 17 the system has no concept of an upload offset. A background task sends a whole file.
Therefore resuming at byte *N* in the background requires a file that *begins* at byte *N* — a
materialised remainder.

That contradicts state-machine **I6** ("no chunk temp file outlives a transport attempt"), and I6
exists precisely because staged files under storage pressure are what corrupted uploads before.
`TUSKitTransport` does not get to ignore it, so it is constrained:

- Remainders are staged **only** when background transfer is genuinely required. Foreground
  transfers stream ranges from the original file and stage nothing.
- Staging goes through `StorageGovernor` and holds a reservation for its lifetime. A refused
  reservation moves the job to `.blocked(.remainderStagingDenied)` — it waits for space rather
  than corrupting.
- A remainder is always cut from the source, and is a different file from a Photos copy
  (`<jobId>.remainder`, `<jobId>.part`). It is never recorded as the job's staged copy.
- Staging lands in **Application Support**, never `Caches`/`tmp`.
- Offset zero is special-cased: the original file *is* the body, so a first attempt costs nothing.

**The decision this hands you.** Setting the deployment target to **iOS 17** deletes
`TUSKitTransport`, the remainder-staging path, and `BlockReason.remainderStagingDenied` outright —
and with them the only iOS code path that can still be defeated by low storage. It deletes no
*dependency*: despite the name, `TUSKitTransport` does not import TUSKit and `ios/Package.swift`
declares no external packages at all. The name records the role the file plays, and the ~40 lines
of `Tus10Dialect` are what replaced the library. iOS 17 shipped in September 2023. Unless the host
app must support iOS 16, taking that target is the single highest-leverage simplification available
in this repository — and it has an ADR slot reserved, `0002-ios-deployment-target.md`.

---

## 5. Storage: placement is the mitigation

iOS has no `allocateBytes` equivalent — space cannot be reserved, only measured. So the defence is
placement plus vigilance:

- **Application Support, never `Caches` or `tmp`.** Apple's guarantee that `Caches` survives
  "while your app is running" does not cover a *suspended* app, which is exactly the state a
  background upload runs in. This one placement decision is the direct fix for the original bug.
- `volumeAvailableCapacityForImportantUsage` for headroom checks — the value intended for content
  the user asked for, not the opportunistic-prefetch figure.
- Mark staged files `isExcludedFromBackup`; they are reproducible from the source and should not
  consume the user's iCloud quota.
- Re-sample during long writes. `PHAsset` export of a large 4K video takes minutes, and free space
  can collapse underneath it.

`PHAsset` is the one source kind that *always* costs a full copy — Photos assets are not seekable
file URLs. It is also the case most likely to hit an iCloud-offloaded original, so export needs
`isNetworkAccessAllowed = true` and must be cancelable.

---

## 6. Division of labour with the system

Worth being explicit, because it is easy to duplicate work the OS already does:

| Concern | Owner |
|---|---|
| Waiting for connectivity | **iOS.** Background sessions always wait; `waitsForConnectivity` is ignored |
| Retrying after interruption | **iOS**, at increasing intervals |
| Resuming at an offset (17+) | **iOS**, if it has resume data; else us, while the app runs |
| Whether cellular / Low Data Mode is acceptable | **us** — `NetworkGovernor` + `UploadPolicy` |
| Whether there is disk space | **us** — `StorageGovernor` |
| Pause / cancel / retry semantics | **us** — `UploadStateMachine` |
| Which job a resurrected task belongs to | **us** — `taskDescription` + `taskIdentifier` |

`isDiscretionary = true` in release lets the system pick a good moment for large transfers; it is
forced `false` under `#if DEBUG`, because otherwise the system may defer uploads for hours and
nothing is testable.

**No `UIBackgroundModes` entry is required.** Background `URLSession` transfers are run by a
system daemon, not by app background execution. Adding `fetch` or `processing` and concluding they
are what makes uploads work is a common and misleading misconfiguration.

---

## Corrections

**2026-12-25, `fix-ios-native-wire` and `fix-resume-data`.** The first two claims below are now fixed: the
operator chose to let the system create the upload. `integration/tusd/native-wire.sh` interrupts one twice
against tusd v2.10.4 in the `ios` CI job. **What this does not show:** anything on iOS, in a background
session, or on a device; whether a background session delivers the `104` to an app that is suspended; and
what a force-quit leaves.

**2026-12-24, gauntlet loop.** Three claims here do not hold, and the first is not fixed.

- **§3 and §6 say iOS 17+ resumes at an offset by itself.** The transport hands `URLSession` the whole
  file with a mid-file `Upload-Offset`, and an HTTP server that checks lengths answers `413`. That was
  confirmed on macOS; §3 now records what was observed. Also, neither tusd v2.4.0 nor v2.10.4 accepts the pinned draft revision (`8`): `412`. Tracked
  as `fix-ios-native-wire`.
- **§3 says the resume data is used.** It is stored and nothing reads it. Tracked as `fix-resume-data`.
- **§4's fallback failed on a second interruption.** It recorded the remainder as the job's staged copy
  and cut the next one from that, sending wrong bytes before failing. Fixed, and tested on Linux.

**What this pass did not check:** §§1, 2 and 5, and anything on a device.

**2026-09-03, tasklist `901-docs-tell-the-truth`.** Read against
`ios/Sources/Amphora/Session/BackgroundSessionManager.swift`,
`ios/Sources/Amphora/Transport/WireDialect.swift`, `TUSKitTransport.swift` and `Package.swift`.
§1, §2, §5 and §6 all held — including the two that are easy to get backwards: the session really
is forced into existence in `init` (`_ = session`, not left lazy), and `isDiscretionary` really is
`false` under `#if DEBUG` and `true` otherwise.

Two did not:

- **§3 said iOS 17 negotiates support via `Upload-Incomplete`. The header is `Upload-Complete`.**
  `Upload-Incomplete` is the spelling from an early revision of the draft; interop version 8, which
  this repository pins, uses `Upload-Complete: ?1` / `?0`. Both dialects send it
  (`WireDialect.swift:81`, `WireDialect.kt:71,77`), `wire-protocol.md` documents it correctly, and
  `NativeResumableTransport.swift:42` says `Upload-Complete` in its own doc comment. This file and
  [platform-constraints.md §1](platform-constraints.md) were the last two places carrying the old
  name; both are fixed.
- **§4 said moving to iOS 17 would delete "the TUSKit dependency".** There is no TUSKit dependency
  and there never was one in this tree — [licensing.md](licensing.md) states it explicitly under
  *Adopted, not vendored*, and `Package.swift` declares zero external packages. Two documents, one
  fact, disagreeing; the licensing audit is the one that was read off the manifest, so it wins.
