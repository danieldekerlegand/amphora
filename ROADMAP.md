# Amphora roadmap

> **Status:** Live · **Updated:** 2026-09-12 · **Owner:** Daniel DeKerlegand

This document states **where this repository actually is**, then what remains, in the register
[`docs/reference/environment-matrix.md`](docs/reference/environment-matrix.md) already uses: a cell
is a verdict plus the evidence it was read from, and a cell with no honest evidence stays
`NOT YET VERIFIED` rather than being upgraded to make the table look finished. A simulator result
is never substituted for a hardware one, here or anywhere else in this tree.

Nothing below carries a date. Dates would be intentions; this repository has already paid once for
recording an intention as a result (see [The verification record](docs/reference/verification-record.md)).
Phases are ordered by dependency, and each states the observation that would close it.

---

## 1. Where this actually is — 2026-08-27

The same three labels the matrix uses: **AUTOMATED** (reproduced by a checked-in command, named in
the cell) · **MANUAL-ON-DEVICE** (reproduced on physical hardware, recording named) ·
**NOT YET VERIFIED** (no honest evidence exists).

| Claim | Verdict | Evidence, or the reason there is none |
|---|---|---|
| The Swift port moves bytes across a real wire, across a real interruption | **AUTOMATED — in CI** | Run [`52023290628`](https://github.com/danieldekerlegand/amphora/actions/runs/52023290628) on `main` (`94fb489`), job `ios`, by `integration/tusd/native-wire.sh` against tusd with its file store. A process was killed by `SIGKILL` and a new one completed the same upload: from byte `108795352` by the system's own resumable upload (iOS 17+), and from `318272672` by tus 1.0 (below 17). The bytes at rest were identical to the source each time. It ran on macOS, not on an iPhone. |
| The Kotlin port moves bytes across a real wire, across a real interruption | **AUTOMATED — in CI** | Run `33044191974`, job `android`: `TusdIntegrationTest > completesAcrossAnAbortedRequestAndStagesNothingOnDisk PASSED`. 8 MiB across an aborted `PATCH` on the production `SliceDeadlineReached` path with `Content-Length` outstanding; a brand-new client re-established offset `6553600` by `HEAD`; checksum verified. |
| **I6 — no chunk temp files** holds in practice, not just in the source | **AUTOMATED (measured)** | Peak extra disk during an 8 MiB transfer: **4 KiB** Swift (sampled `du -sk` every 50 ms with `TMPDIR` redirected into the sampled tree; baseline 8192 KiB, peak 8196 KiB) and **0 KiB** Kotlin (per-run `java.io.tmpdir`, 25 ms sampling). A remainder-staging transport would have needed ≈2816 KiB. |
| The two state machines do not drift | **AUTOMATED — partial** | One fixture, `Tests/Conformance/vectors.json`, `schemaVersion 2`, 40 transition rows + 3 transport rows, read by both ports in CI, with `check-single-fixture.sh` gating the one-file invariant. Drift is *proven caught*, not assumed: `Tests/Conformance/drift-control.sh` drove both ports red naming the vector (Kotlin in CI run `33042568129`; Swift locally). **Partial** because of what the vectors do not assert — phase 2. |
| Kotlin compiles | **AUTOMATED** | First compiled 2026-08-26, run `33039508625`: `:android:assemble` BUILD SUCCESSFUL, 54 tasks. Before that it had never been handed to a compiler at all. |
| The CI gate is total | **GREEN ON `main` — both attempts** | Run `34678943053` (head `9afc2c3`, branch `main`), **attempts 1 and 2 on the identical sha**: `ios`, `android`, `conformance-fixture`, `verify-policy`, `react-native` all `success` in each. The `ios` job is observed *reaching and passing* its later steps, not merely compiling — `Amphora path tests: 50 passed (5 upload-path cases, 39 state-machine vectors, 3 I6 transport vectors, 3 source-staging vectors)` from the `Run Swift path tests` step and `drift-control: 3 control(s) ran, 0 skipped, 0 failure(s)` from `Swift drift negative control`. Before `main` ever ran green: run `34675666580` proved it twice on `chief/140-ci-green-at-the-root` (46 passed, 2 controls — the counts `150` has since grown), and earlier runs `33044503283` and `34556064209` had `ios` FAILURE. **Phase 1 is closed.** |
| A skipped check can never read as a passing one | **AUTOMATED** | `.chief/verify.sh` reports three outcomes, and `.chief/tests/verify-skip-policy.sh` asserts both policies against the real script with an emptied `PATH`; the `verify-policy` job runs it on every push. |
| Background transfer while suspended (iOS + Android) | **NOT YET VERIFIED — physical device** | No device recording is checked in. Neither the host-side Swift tests nor the Android unit tests can produce one. |
| Process death → OS relaunch → resume → cancel | **NOT YET VERIFIED — physical device** | The *protocol and state* behaviour is automated (above, and `swift-wire.sh`'s SIGKILL is a genuine process death, not an OS-initiated one). An OS-initiated relaunch of a suspended app is not. |
| Real storage reclamation mid-transfer | **NOT YET VERIFIED — physical device** | Only the typed-failure path is automated (`StorageError.pressureRose`, partial remainder removed). Phase 5. |
| Android 15 `dataSync` six-hour budget exhaustion | **NOT YET VERIFIED — physical device** | The bounded-slice design is automated; a real OS timeout and successor worker are not. |
| Wi-Fi→cellular radio handoff | **NOT YET VERIFIED — physical device** | No checked-in test can cause one. |
| The React Native package binds to either native port | **AUTOMATED — emulator and simulator** | Run [`51763372201`](https://github.com/danieldekerlegand/amphora/actions/runs/51763372201), jobs `react-native-android` and `react-native-ios`: the example app uploads 60 MiB from JavaScript to a real tusd and the stored bytes equal the source. Nothing was backgrounded, and nothing ran on a device. Phase 6. |
| Anyone has adopted this | **NO** | No host application, no published artifact, no tagged release. Phase 7. |
| Device evidence, overall | **0 of 40 cells** | Every one of the 10 × 4 cells in the environment matrix reads `NOT YET VERIFIED — physical device`. Phase 4. |

**The honest one-line summary:** the protocol layer, the state machines and the no-chunk-temp-files
commitment are now measured on both ports against a real server; **everything environmental — the
part this library exists for — is unverified**; and the gate that keeps the measured half from
regressing is **green twice on `main`** (run `34678943053`, head `9afc2c3`, attempts 1 and 2).

---

## 2. Phases

### Phase 1 — Make the gate total

CI had been red on every run in its short life: a gate whose steady state was failure — one step
better than a gate that cannot start, and one step short of useful. Tasklist `140` took all three
causes. What follows is what each of them was, and what is now observed in their place.

| Where | What | Then | Now |
|---|---|---|---|
| `ios/Sources/Amphora/Governor/NetworkGovernor.swift:23` | `reference to captured var 'self' in concurrently-executing code` | Run `33044503283`, still present on `34556064209`. Only the CI Swift surfaced it. | Gone. `start()` binds `guard let self` before the `Task`, so the `Task` captures a `let`; the `pathUpdateHandler` capture stays **weak** because the actor owns the monitor and `stop()` does not clear the handler. |
| `ios/Sources/Amphora/Transport/TUSKitTransport.swift:27` | stored property `session` of `Sendable`-conforming struct has non-`Sendable` type `BackgroundSessionManager` | Same runs. The `BackgroundUploadStarter` wrapper had narrowed the equivalent complaint against `NativeResumableTransport` to one call — an assertion, not a design. | Gone, at the root: `BackgroundSessionManager` has a concurrency model (one `NSLock` over both mutable fields, eager session, `@unchecked Sendable` justified per property). The wrapper is deleted; `BackgroundUploadStarting` refines `Sendable` instead. |
| `:android:kaptReleaseKotlin` | `AnnotationProcessingError: java.lang.IllegalStateException: Empty schema file` | **Nondeterministic**: SUCCESS at `89583f9`, FAILURE at `f769a6f`, and the diff between them is one JSON tasklist file. | Fixed at the configuration. The mechanism was established from the Room 2.6.1 sources first — both variant kapt tasks resolved schema *in* and *out* to one directory and `exportSchema` truncates on write, so a concurrent reader sees zero bytes. `id("androidx.room")` + `room { schemaDirectory(…) }` gives each task its own output; the exported schema is committed and a CI step fails on drift. |

A fourth cause surfaced only once the `android` job got far enough to reach it: `compose up` failed
with `pull access denied for minio/minio`. Docker Hub had stopped answering anonymous pulls for that
repository entirely — `401` for the pinned digest *and* for `latest` — so MinIO is now pulled from
`quay.io` **by the same digest**, which is the property a digest pin exists for. (2026-12-24: quay.io
has since stopped too, and the harness now uses versitygw.)

Because the `ios` job used to die at its first step, everything after it — `swift run AmphoraPathTests`,
the Swift drift control — had **never executed in CI**. Run `34675666580` is the first time they did:
`Amphora path tests: 46 passed (4 upload-path cases, 39 state-machine vectors, 3 I6 transport vectors)`
and `drift-control: 2 control(s) ran, 0 skipped, 0 failure(s)`.

**Observed on the branch:** run `34675666580` (head `3b6f934`, branch `chief/140-ci-green-at-the-root`),
attempt 1 and attempt 2 on the identical sha, all five jobs `success` in each. Two attempts, not one,
because this gate has flipped its verdict on unchanged input before.

**Observed on `main` — and this is what closes the phase.** Run `34678943053` (head `9afc2c3`),
**attempts 1 and 2 on the identical sha**, all five jobs `success` in each. The `ios` job reached and
passed its later steps in both: `Amphora path tests: 50 passed (5 upload-path cases, 39 state-machine
vectors, 3 I6 transport vectors, 3 source-staging vectors)` and `drift-control: 3 control(s) ran,
0 skipped, 0 failure(s)`. The counts are higher than the branch run's `46`/`2` because `150` added the
source-staging vectors and a third control; each run's numbers are quoted from its own log.

**Closed 2026-09-12.** The four operator steps this section used to list were performed in order:
`git push origin main` (`2e13294..9afc2c3`), the `main` run read job-by-job *and* log-by-log, a
`gh run rerun` on the identical sha, and only then this row and the §1 verdict marked closed —
citing both attempts, as the exit condition requires.

**Next:** [`150-photos-assets-staged-before-upload`](tasks/chief/150-photos-assets-staged-before-upload.json)
(phase 4, row 3) follows [`140-ci-green-at-the-root`](tasks/chief/140-ci-green-at-the-root.json).

**Closes when:** one run id shows every job green, the `ios` job is observed reaching and passing
its `swift run` and drift-control steps, and the Room kapt failure is either fixed at the root
(schema export configuration) or reproduced on demand — a green run after a red one on unchanged
input closes nothing.

### Phase 2 — Make the vectors binding

The fixture proves the two ports agree about *state*. It is documented, in
[Conformance vectors §3](docs/reference/conformance-vectors.md#3-what-the-vectors-do-not-cover), that
it proves considerably less than a reader would assume:

- **Ten `expect` keys are stated by the fixture and read by neither port** — `blockReason`,
  `errorClass`, `pauseReason`, `remoteTerminated`, `uploadUrl`, `noOp`, `persistBeforeTransfer`,
  `cleanupPending`, `fingerprint`/`sizeBytes`, `uploadExpiresAt`. A port that got every one of them
  wrong would still be green. `errorClass` drives retry policy; `remoteTerminated` is the flag that
  must survive a restart.
- **Two effects of eleven are asserted** (`terminateRemote`, `headBeforeResume`). Effect *ordering*
  is never checked at all.
- **Five of the nine invariants have no vector**: I2 (persist before you act — documented *by* a
  vector rather than verified by one), I3, I5, I8 (the durable lease), I9.

**2026-12-24: the Kotlin half of all three is done.** The list above is now true of Swift only; §3 of
that document says which key, effect and invariant each port defends. The phase stays open.

This is the phase where "the vectors exist" becomes "the vectors bind". Note the direction of the
one-way door: the counts (40 / 39 / 1 / 3) live in both ports' test code, not in the fixture, so
adding a vector deliberately requires touching both ports.

**Closes when:** every `expect` key the fixture states is read by both ports or deleted from it
(stating an unverified expectation is worse than stating nothing), effects and their ordering are
asserted, and each of I2, I3, I5, I8, I9 either has a vector or an entry in §3.3 saying which suite
owns it instead.

### Phase 3 — Repair and then *gate* the real-wire environment

The harness was repaired by `120` and it currently runs: `integration/tusd/run.sh` exits `0`
against a live daemon, with a three-valued exit contract observed on all four paths (live → `0`;
`DOCKER_HOST` pointed at a nonexistent socket → `77` SKIP; docker off `PATH` → `77`;
`AMPHORA_REQUIRE_DOCKER=1` with no daemon → `1`).

What remains is that it is only half a gate:

- **The Swift real-wire run was local-only** (since 2026-12-25 `native-wire.sh` runs it in the `ios` job too). CI's real wire lives in the `android` job; the `ios`
  job never reaches one because it fails at compile. So the strongest evidence this repository has
  for the Swift port — a genuine `SIGKILL` mid-transfer with a second process resuming — exists as
  one developer's terminal output, and nothing would notice if it stopped being true. This blocks
  on phase 1.
- **The pins can still rot, and there are two ways.** The withdrawn `RELEASE.2024-06-13T19-44-55Z`
  MinIO tags were the first: a pin that guarantees reproducibility only until the registry withdraws
  it guarantees nothing. Both images are digest-pinned with the release in a comment, and the separate
  `minio/mc` pin was deleted outright (mc ships inside the minio image) — one fewer tag that can be
  withdrawn. The second way was observed on 2026-09-12: Docker Hub stopped serving `minio/minio` to
  anonymous pulls at all (`401` for the pinned digest *and* for `latest`, while `tusproject/tusd`
  still answered `200`), which a digest pin cannot protect against because it is access, not content.
  MinIO then came from `quay.io` **at the identical digest**, until quay.io began answering `401` too
  (run `51554040103`, 2026-12-24); the harness now uses versitygw from Docker Hub. Nothing currently *detects* either kind
  of withdrawal except a red run. (Since 2026-12-26 on `main`, `.github/workflows/pins.yml` asks every week.)
- **The integration targets are opt-in.** `AmphoraTusdIntegration` and `TusdIntegrationTest` SKIP
  unless `TUSD_ENDPOINT` is set. Under the repository's own policy a skip is not a pass; in CI it
  is a failure. The android job sets it. Nothing else does.

**Closes when:** a single run id shows both ports crossing a real wire in CI, with the Swift
process-death run among them, and a scheduled or pre-flight check that fails loudly when a pinned
digest stops resolving.

**Closed 2026-12-26.** Run [`52023290628`](https://github.com/danieldekerlegand/amphora/actions/runs/52023290628) on
`main` (`94fb489`): job `android` ran `TusdIntegrationTest` against tusd and S3, and job `ios` killed and relaunched
both Swift paths. `pins.yml` looks up every pin weekly, and its own run proves that a missing digest fails it. The
bullets above are left as they were written.

### Phase 4 — Close the 40 device cells

Forty cells, ten rows × four interruption columns, every one of them
`NOT YET VERIFIED — physical device`. This is the largest single gap in the repository and it is
the one that cannot be closed by writing code.

The evidence contract already exists and does not need reinventing — per cell: device model, OS
build, app version, source kind, selected transport, start/end timestamps, interruption action,
stable job ID, server final offset, final state, plus the retained log or recording. Only that
cell's verdict changes, to `MANUAL-ON-DEVICE — <evidence name>`.

The rows are not equally valuable. In rough order of what they would retire:

1. **Android 15 / `dataSync` / local file** — the 6h/24h foreground-service budget is the constraint
   the whole bounded-worker design exists for, and it exists on no other platform.
2. **iOS 17+ / NativeResumableTransport / local file** — the native path most hosts would take.
3. **iOS / Photos asset** — the one source that genuinely cannot be seeked, and therefore the only
   place a staging copy and a storage reservation come into play at all. **Not runnable yet:** the
   Swift engine never calls `SourceResolver.stageIfRequired`, so a `ph://` job reaches the transport
   unstaged ([dead-code inventory §2.3](docs/reference/dead-code-inventory.md)). A device run of this
   row today would exercise that bug; tasklist `150` fixes it first.
4. **Android / non-seekable `content://`** — the same argument, other platform.
5. The remaining rows, which mostly re-verify a transport already covered by rows 1–4.

**Closes when:** all 40 read `MANUAL-ON-DEVICE`. Realistically it closes *usefully* at rows 1–4,
and the roadmap should say so rather than pretending a 40/40 sweep is imminent.

### Phase 5 — The storage governor under genuine pressure

This is the phase the repository exists for, and it is the least verified.

The origin story is a specific defect: uploads corrupted under AWS `TransferUtility` when iOS
reclaimed the app's cache directory mid-transfer. The claimed fix is structural rather than
defensive — stream byte ranges out of the source, write no chunk temp files, stage into Application
Support rather than the purgeable `Caches`, and reserve space via `StorageManager.allocateBytes` on
Android.

What is measured today: the typed-failure path (`StorageError.pressureRose`, partial remainder
removed) and the I6 disk-footprint numbers above. What is not measured: **the OS actually
reclaiming storage during a live transfer.** Every part of the claim that involves the operating
system's own behaviour is currently an argument from design.

The order matters and it is not negotiable: **reproduce the original bug first.** A run that shows
the new implementation surviving storage pressure proves nothing on its own unless the same
pressure, applied to a chunk-staging implementation, is shown to break it. Otherwise the conclusion
is "the device had enough space", not "the design retired the bug".

**Closes when:** one device recording shows a `Caches`-staging transfer corrupted or failed by real
OS reclamation, and a second, under the same applied pressure, shows the Amphora path completing
with the reservation and the Application Support staging observed. Both attached to the matrix's
`Storage reclaimed mid-transfer` column.

### Phase 6 — Host adoption via the React Native TurboModule

`packages/react-native` implements `AmphoraSpec` on both platforms, with a podspec and a Gradle module, and
`packages/react-native/example` is the host application. Run [`51763372201`](https://github.com/danieldekerlegand/amphora/actions/runs/51763372201) built it for
both and uploaded 60 MiB from JavaScript to a real tusd on an emulator and a simulator. What is left is the background.

The design constraint that shapes this phase: the TurboModule is a **control surface only**. No
transfer logic in JS, because JS does not run while the app is suspended — which is the entire
scenario this library is for. Every method is enqueue / pause / resume / cancel / query; progress
arrives coalesced at the native boundary (I9).

**Closes when:** a sample host application enqueues an upload from JS, is backgrounded, and is
observed completing the transfer — with the JS thread demonstrably not running for part of it. That
observation is a phase 4 device run wearing a different hat, so the two should be scheduled
together.

### Phase 7 — Publication

Deliberately last, and gated on the phases above rather than on effort. Publishing turns every
claim in the README into a claim someone else may rely on.

Preconditions, in order: phase 1 (a total gate), a resolved name (see open decisions — the current
one is explicitly a placeholder), the two outstanding ADRs recorded, [`CHANGELOG.md`](CHANGELOG.md)
carrying a real release entry rather than only its `[Unreleased]` section (the file itself now
exists), and at least rows 1–4 of phase 4 closed, because publishing a *background* uploader
whose background behaviour has never run on hardware would repeat tasklist `80`'s mistake at
registry scale.

Then: SemVer from `0.x` with the API surface explicitly unstable, `@amphora/react-native` to npm,
the Android library to Maven Central, the Swift package by git tag (SwiftPM needs no registry), and
a tagged release whose notes name the run id that was green.

**Closes when:** a consumer outside this repository can install a version, and the tag that
produced it is reachable from a green run.

---

## 3. Non-goals

These are not "not yet". They are commitments, and the first two are the reason this repository is
small enough to finish.

**No web transfer code.** Web is genuinely solved by `tus-js-client` and Uppy. Anything written here
for the browser would be a worse copy of a mature library, and it would double the surface that
every conformance vector, every device cell and every release has to cover. The web path uses
`tus-js-client` unmodified; it is not a dependency of this repository, it is a recommendation.

**No re-specification of the protocol.** The wire is
`draft-ietf-httpbis-resumable-upload`, spoken to tusd v2, with the interop version pinned. This
repository adopts that draft and builds clients for it. It does not fork it, extend it with private
headers, or vendor someone else's implementation of it. That decision is also why the licence
analysis concluded MIT's lack of a patent grant costs nothing here — there is no protocol invention
to grant rights over ([Licensing](docs/reference/licensing.md)).

**No chunk temp files. Ever.**

This is the one a future contributor is most likely to "optimise" away, so it is written down as a
commitment rather than left as an implementation detail. Writing each chunk to a temp file before
sending it is the obvious, comfortable, textbook implementation. It is also *exactly* the bug this
library was written to retire: it takes peak extra storage from ~0 to ~2× the file size, and on iOS
that staging traditionally lands in the purgeable `Caches` directory, which the OS may reclaim
mid-transfer — the `TransferUtility` corruption in phase 5.

So: byte ranges stream out of the source file. A copy is staged **only** when the source genuinely
cannot be seeked — `PHAsset`, some Android content providers — and only then does a storage
reservation come into play.

The commitment is enforced, not merely asserted. Invariant **I6** has three transport vectors in the
shared fixture that observe the filesystem during an attempt and fail if any file materialises; a
deliberate violation (`RangeRequestBody.writeTo` writing a temp file before streaming) was driven
red in `drift-control.sh` on both ports, naming `i6-01-fresh-transfer`. If you are here to make
chunked uploads faster by buffering to disk: the vectors will stop you, and this paragraph is why
they exist.

---

## 4. Open decisions

Listed because an undecided question that nobody has written down is indistinguishable from a
decided one.

**The name is a placeholder.** *Amphora* — the standardized vessel Mediterranean cargo shipped in —
was chosen as a working title and nothing depends on it. It is embedded in `@amphora/react-native`,
the Kotlin package `dev.amphora`, the Swift module `Amphora`, and `AmphoraSpec` in the codegen
config. Renaming is cheap **now** and expensive after phase 7 publishes any of those identifiers.
Whether the npm scope and the Maven group are actually available has not been checked. Deciding
before publication is close to free; deciding after is a deprecation cycle.

**Can device evidence ever be automated?** This is the load-bearing open question, because the
answer determines whether phase 4 is a one-off human effort repeated on every OS release, or
infrastructure. Real background suspension, OS-initiated process death, genuine storage reclamation
and radio handoff are precisely the behaviours a simulator does not reproduce — which is why the
matrix refuses simulator substitutes. Options not yet evaluated: a hosted device farm (Firebase
Test Lab, AWS Device Farm) and whether either can actually apply storage pressure or force a
`dataSync` budget exhaustion; a self-hosted runner with a tethered device; or accepting that these
cells are re-verified by hand each OS major and stating that openly in the matrix. **Until this is
answered, phase 4 has no schedule and the roadmap should not imply one.**

**One ADR listed in [`docs/README.md`](docs/README.md) is still unwritten** —
`0002-ios-deployment-target.md` (iOS 17 minimum versus carrying the pre-17 TUSKit remainder-staging
path). [ADR-0001](docs/decisions/0001-adopt-rufh-build-clients.md) was written on 2026-12-25. This one is
not academic: dropping pre-17 would delete `TUSKitTransport`, which is where
one of the two `ios` compile errors in phase 1 lives, and would halve the iOS rows in the matrix.

**~~Who owns `BackgroundSessionManager`'s concurrency model?~~ Answered, 2026-09-12 — the type
itself does.** This was recorded as owned by nobody, with the I6 seam's `@unchecked Sendable` wrapper
standing in as a narrow assertion about one call rather than a design. Phase 1 forced the answer and
tasklist `140` wrote it: `ios/Sources/Amphora/Session/BackgroundSessionManager.swift` carries a
`# Concurrency model` doc section naming, per stored property, whether it is mutable, which threads
or queues touch it (the private serial delegate queue, `DispatchQueue.main` in
`urlSessionDidFinishEvents`, the app-delegate launch path, arbitrary async callers) and what protects
it. Both mutable fields are behind one `NSLock` — `NSLock` and not `OSAllocatedUnfairLock`, because
the package minimum is still iOS 15 — the session is created eagerly in `init`, and the `@unchecked`
in `@unchecked Sendable` is justified per property by that table rather than asserted. The wrapper,
`BackgroundUploadStarter`, is deleted: `BackgroundUploadStarting` refines `Sendable` and both
conformers meet it. The **Kotlin** port's answer is in the KDoc of `AmphoraGraph`,
written on 2026-12-25.

**Repository visibility is load-bearing on billing.** The repository is public deliberately, because
this account's private-repository Actions are blocked outright by a payment failure. Making it
private would produce a workflow that cannot start — and a run that never starts reports no
failure. If that changes, say so out loud rather than letting the workflow file imply coverage.

---

## 5. What `100`–`120` actually measured — and what they did not

This roadmap was written after those three tasklists ran, deliberately, so it describes a measured
position rather than an intended one. What they established, at the granularity worth carrying
forward:

- **`100` (Android into CI)** established a remote and the first Kotlin compilation in this
  repository's history, and the compiler immediately found five real defects — a missing
  `room-ktx`, a `Call.await()` called at four sites and never written, a missing import, and a
  `ParcelFileDescriptor.seekTo()` that does not exist. It also made a skipped check unable to read
  as a passing one, with a counterfactual that runs in CI. **What it did not establish:** that the
  gate is green. It never has been.
- **`110` (Vectors on both ports)** made the fixture loadable from any working directory on both
  ports, ran the Kotlin half in CI for the first time, and — the part that matters — proved by
  committed negative control that the suite *notices* divergence rather than merely reporting
  agreement. **What it did not establish:** that the vectors assert enough to be binding; §3 of the
  conformance doc enumerates precisely what they let through, and phase 2 exists for it.
- **`120` (Real wire re-verified)** moved the first bytes this repository has ever moved, on both
  ports, across real interruptions, and measured the I6 footprint instead of reading it off the
  source. It also corrected tasklist `80`'s record, where two stories were marked passing while
  their own notes said the run never happened. **What it did not establish:** anything
  environmental. A `SIGKILL` is a real process death but it is not the OS suspending an app; a
  Docker container on a developer machine is not a phone on a cellular network.

**Two things are reported here as unverified rather than rounded up.** First, the **Swift real-wire
run is local-only** — it is genuine, and it is not gated, and if it regresses nothing will say so.
Second, on the machine these stories are written on, `.chief/verify.sh` reports **Gradle SKIPPED**
(no JDK on `PATH`), so every Android claim in this repository — including the Kotlin real-wire run —
is verified *only* by CI. When CI is red or flaky, as it is today, that is the whole of the Android
evidence chain.

---

## Corrections

**2026-12-26, lane `amphora-main`.** §1 said that the Swift real-wire run was local only, and phase 3 was open. Both were
overtaken on 2026-12-25. What was read to tell them apart: the `ios` log of run `52023290628` on `main`, which prints
`killed and relaunched: the bytes at rest are identical to the source` for each path, and its `android` log, which prints
`TusdIntegrationTest > completesAcrossAnAbortedRequestAndStagesNothingOnDisk PASSED`. **What this pass did not check:**
the other rows of §1, whose run ids are older. The weekly run of `pins.yml` has not come round yet; its runs so far were
for pull requests.

**2026-12-25, lane `amphora-main`.** §1 and phase 6 said that nothing implements `AmphoraSpec` on either side. Both sides
do. What was read to tell them apart: the logs of run `51763372201` at `ab66d82`, where both jobs print
`AMPHORA-E2E PASS 62914560 bytes` and compare the stored bytes with the source. **What this pass did not check:** any
other row of §1, or any other phase.

**2026-09-12, tasklist `140-ci-green-at-the-root`.** Three claims in this document were true when
written and are not now.

- **§1 "The CI gate is total" said `NO — red, and partly nondeterministic`.** The tree says the two
  `ios` Swift errors and the Room `Empty schema file` race are fixed at their roots. Read to tell
  them apart: run `34675666580` (head `3b6f934`), attempts 1 and 2, five jobs `success` each, with
  the `ios` job's `46 passed` and `2 control(s) ran, 0 skipped, 0 failure(s)` lines in the log. The
  row now reads **GREEN ON A BRANCH — not yet on `main`**, which is the strongest honest verdict: the
  phase's exit condition names a run, and chief merges locally without pushing.
- **Phase 1's three-row table listed all three causes as open.** It now carries a `Then`/`Now` column
  pair, and the operator steps that would close the phase.
- **§4 asked "Who owns `BackgroundSessionManager`'s concurrency model?" and answered "nobody".** The
  type does, as of `ios/Sources/Amphora/Session/BackgroundSessionManager.swift`'s `# Concurrency model`
  section. The question is struck through rather than deleted, so the answer stays attached to the
  question that produced it.

**What this pass did not check.** Nothing about the environmental rows — all 40 device-matrix cells
still read `NOT YET VERIFIED — physical device` and were not re-read. The Swift real-wire run is
still local-only (phase 3); this tasklist did not put it in CI. And the green quoted above is a
**branch** run: no `main` run has ever been green, and this document does not claim one.

**2026-09-12, Phase 1 closed on `main`.** The entry above is `140`'s and stands exactly as written —
it describes what was true when the branch went green. A `main` run has since overtaken two of its
claims.

- **§1's row read "GREEN ON A BRANCH — not yet on `main`".** It now reads **GREEN ON `main` — both
  attempts**, citing run `34678943053` (head `9afc2c3`), attempts 1 and 2 on the identical sha, five
  jobs `success` in each. What was read to tell them apart is that run's job conclusions **and** its
  `ios` log: `Amphora path tests: 50 passed` under the `Run Swift path tests` step and
  `drift-control: 3 control(s) ran, 0 skipped, 0 failure(s)` under `Swift drift negative control`.
  The conclusions alone could not settle it — a job that merely compiles also reports `success`, and
  the exit condition turns on the job *reaching* those steps.
- **The entry above ends "no `main` run has ever been green, and this document does not claim one".**
  One has. That sentence is left standing rather than edited, because it was true on the date it
  carries; this entry is what supersedes it.

**What this pass did not check.** Nothing environmental: all 40 device-matrix cells still read
`NOT YET VERIFIED — physical device` and were not re-read, and phases 2–7 were not revisited. The
Swift real-wire run is still local-only. `Gradle build` still reports `SKIPPED` locally for want of a
JDK, so the `android` evidence here rests on CI run ids rather than on a local run. The counts moved
— `50`/`3` against the branch run's `46`/`2` — because `150` added the source-staging vectors and a
third drift control; each run's numbers are quoted from its own log rather than carried across.

## Related

- [Documentation index](docs/README.md) — every document in this repository.
- [Working in this repository](CLAUDE.md) — what a session here needs and cannot derive from the
  tree: the boundary, the no-chunk-temp-files commitment, and the two ways verification can be
  misread.
- [Changelog](CHANGELOG.md) — what changed and when, and why every entry is still `[Unreleased]`.
- [Environment verification matrix](docs/reference/environment-matrix.md) — the 40 device cells.
- [Environmental claim evidence](docs/reference/environment-evidence.md) — what automated evidence
  exists per environmental claim, and what it explicitly does not cover.
- [Conformance vectors](docs/reference/conformance-vectors.md) — what the fixture proves and what it
  lets through.
- [Continuous integration](docs/reference/continuous-integration.md) — the gate, and its known
  divergence from `verify.sh`.
- [The verification record](docs/reference/verification-record.md) — why nothing here is marked
  passing on work that did not run.
- [Licensing](docs/reference/licensing.md) — MIT, and the audit behind it.
