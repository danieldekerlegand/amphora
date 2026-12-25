# Platform constraints

> **Status:** Draft · **Updated:** 2026-09-03 · **Owner:** Daniel DeKerlegand

Hard limits discovered during the build-vs-adopt research. Each one shapes the design; none of
them is negotiable, and several are the reason an off-the-shelf client cannot be used as-is.

---

## 1. iOS

**Background transfers are OS-driven, not app-driven.** A background `URLSession` upload task
continues while the app is suspended or terminated, and the system relaunches the app to
deliver completion. The app does not get to run a transfer loop.

**Therefore: one task per file, not one task per chunk.** TUSKit's own documentation calls
chunking "strongly discouraged" with background sessions, because each chunk needs a fresh
request that the app must be alive to issue. Combined with state-machine I6 (no chunk temp
files), this settles the iOS transport: a single whole-file upload task, resumed by byte offset.

**iOS 17+ gives resumption natively.** `cancelByProducingResumeData()` /
`uploadTask(withResumeData:)` implement the IETF resumable-upload draft, discover server support
via the `Upload-Complete` header and the `104` handshake, and — on background sessions — resume
automatically across interruptions with no app code. Below iOS 17, the system retries **from the
beginning**, so `TUSKitTransport` is the fallback transport there — this repository's own
manual-offset transport, not the TUSKit library, which is not a dependency here (see
[licensing.md](licensing.md)).

**Configuration that matters:**
- `isDiscretionary = true` lets the system pick a good moment — but uploads may be deferred for
  hours. Ship it `true`; force `false` in debug builds or nothing is testable.
- `waitsForConnectivity` is ignored on background sessions (they always wait).
- `allowsConstrainedNetworkAccess` is `true` on both sessions, and each request states what its job
  allows. A session that refuses Low Data Mode overrules a request that permits it.
- `countOfBytesClientExpectsToSend` improves scheduling for large uploads.

**Storage:** stage into **Application Support**, never `Caches` or `tmp`. Apple's "the Caches
directory is never purged while your app is running" guarantee does not help a background
upload — the app is *suspended*, which is precisely when purging happens. Check headroom with
`volumeAvailableCapacityForImportantUsage`.

**No parallel parts.** Neither iOS transport implements the tus concatenation extension, and the
native iOS 17 path is single-stream by construction. This caps throughput on fast networks.
Accepted: storage safety was the requirement that failed in production, throughput was not.

---

## 2. Android

**There is no OS-managed background upload.** Everything runs in our process, which makes
Android the platform with the most code — and the reason the existing `tus-android-client`
(Java, v0.1.12, a `SharedPreferences` wrapper over `tus-java-client`) does not get us far.

**Android 15 caps `dataSync` foreground services at 6 hours per 24.** On exhaustion the system
calls `Service.onTimeout()`, gives a few seconds to `stopSelf()`, and then throws
`RemoteServiceException`. Starting another `dataSync` FGS raises
`ForegroundServiceStartNotAllowedException` until the user brings the app to the foreground,
which resets the budget.

This is the single most design-forcing constraint on the platform, and it rules out "hold a
foreground service until the 40 GB upload finishes." The response:

- Each `UploadWorker` execution is **bounded** — it uploads until a byte ceiling or a time
  ceiling, persists the acked offset, and re-enqueues its successor.
- **A refused foreground service does not stop an upload.** The slice (8 minutes at most) runs as an ordinary
  worker, which may run for about 10. The same covers Android 12 and later, where an app in the background
  may not start one at all. What is lost is the notification and some priority: the system may defer or
  stop ordinary work, and the next worker carries on from the server's offset. Not verified on a device.
- **A copy of a source that cannot be seeked is not bounded by the slice**, so without a foreground service a long one is
  stopped. What it has is flushed and kept as `<job id>.half`, also when the provider breaks off, and the next worker compares that much of the source
  with it and copies the rest, from the first difference on if there is one. That helps when the provider is quick the second time, as one is that has downloaded the file.
- WorkManager answers `onTimeout()` by stopping the worker, which releases its lease on the way out.

Bounded workers happen to solve WorkManager's own ~10-minute execution expectation too, so the
same mechanism covers both limits.

**Streaming, not chunk files.** A bounded worker still streams a byte *range* out of the source
via a custom `RequestBody` — bounded execution and zero temp files are compatible, and both are
required.

**Storage reservation is real on Android.** `StorageManager.getAllocatableBytes(uuid)` reports
what the system would free for you; `allocateBytes(FileDescriptor, long)` **reserves** it
against cache eviction. Documented constraint: for progressively growing allocations, call no
more than once per 60 seconds.

**Network transitions.** A Wi-Fi→cellular switch kills the socket. That is a `TRANSIENT`
transport error followed by `HEAD` and resume — **never** a job failure. `NetworkCallback`
supplies `NET_CAPABILITY_NOT_METERED` and `TEMPORARILY_NOT_METERED` for policy decisions.

---

## 3. React Native

**No transfer logic in JavaScript.** JS does not run while the app is suspended, so any
JS-driven loop fails the backgrounding requirement by construction. This is why every existing
RN option falls short, not an incidental quality problem with them.

The RN layer is a **control surface only**: commands in, coalesced events out, over a
TurboModule. The state machine lives in Swift and Kotlin.

**Progress must be coalesced natively** (state-machine I9). Emitting an event per flush for a
4 GB upload saturates the bridge and stalls the UI thread.

---

## 4. Server (tusd)

- tusd v2 speaks tus 1.0 and the IETF draft, with an S3 backend. The version this repository
  actually runs against is pinned by **digest** in `integration/tusd/docker-compose.yml` —
  **v2.10.4** as of 2026-12-25, with `-enable-experimental-protocol`, without which it does not speak
  the draft and iOS 17+ cannot resume. The Compose file is the authority; anything that names the version
  is quoting it.
- **No Expiration extension** — abandoned uploads need `tusd-cleaner` on a schedule or an S3
  `AbortIncompleteMultipartUpload` lifecycle rule.
- **No enumeration endpoint** — see `persistence-and-recovery.md` §4 for the control-plane
  mitigation.
- **S3 minimum part size is 5 MB.** tusd's `S3Store` buffers incoming `PATCH` bodies on server
  disk to satisfy it and to compute checksums. Size instance storage accordingly; this is a
  capacity-planning item, not a client concern.

---

## 5. Protocol

`draft-ietf-httpbis-resumable-upload` is at **-11 (2 March 2026)**, Standards Track, **not yet
an RFC**. It carries an explicit **interop version** that increments on breaking changes, and
client and server negotiate on it.

Pin the interop version in the transport layer and surface a mismatch as
`FAILED(PROTOCOL_VERSION)` with a distinct code, so a server upgrade that outruns a deployed
app population is diagnosable from crash telemetry rather than presenting as generic upload
failure.

---

## Corrections

**2026-12-25, `fix-ios-native-wire`.** §1 said the session refuses constrained networks. That overruled hosts
that allow Low Data Mode, so the choice moved to each request. **Not checked:** the other settings.

**2026-12-25, `fix-gate-before-foreground`.** §2 said a spent budget moves the job to
`BLOCKED(FGS_QUOTA_EXHAUSTED)`, that seconds are tracked, and that opening the app resumes it. No seconds were
ever tracked and opening the app resumed nothing. Refused jobs now run without the service, so nothing writes
that reason any more; a row from an earlier version is resumed at its next look. Read from `UploadWorker`; the
rest of §2, including Android's own limits, was not re-checked.

**2026-09-03, tasklist `901-docs-tell-the-truth`.** §1's iOS configuration list, §2's Android 15
`dataSync` budget and the bounded-worker response, §3, and §5's interop-version pin were read
against the tree and hold. Three claims did not.

- **`Upload-Incomplete` is not the header.** It is `Upload-Complete`, in both dialects and in
  `wire-protocol.md`. Same correction as
  [ios-background-transfer.md](ios-background-transfer.md#corrections); these were the last two
  places carrying the early-draft spelling.
- **"TUSKit is the fallback transport there" named a library this repository does not depend on.**
  The fallback is `TUSKitTransport`, a file in this tree that does not import TUSKit;
  `ios/Package.swift` declares zero external packages, as [licensing.md](licensing.md) records. The
  adjacent "TUSKit does not implement the concatenation extension" had the same problem — the
  statement that matters is that *neither of this repository's iOS transports* implements it — and
  is restated that way.
- **§4 said tusd "v2.10.0"; the harness pins v2.4.0**, by digest, and
  [licensing.md](licensing.md) and [the tusd guide](../guides/tusd-integration.md) both say v2.4.0.
  Three documents, one version, and this was the odd one out. It now names the Compose pin as the
  authority instead of carrying a version of its own; the other two already cite that file, and
  their copies were correct.

**What this pass did not do.** It did not re-verify the platform behaviours themselves — the
Android 15 FGS budget, the `Caches` purge semantics, the 5 MB S3 part minimum. Those are claims
about other people's systems, sourced from their documentation, and nothing in this repository can
check them. See [environment-evidence.md](environment-evidence.md) for which of them have ever been
observed here.
