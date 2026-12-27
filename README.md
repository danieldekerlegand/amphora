# Amphora

> **Status:** Draft · **Updated:** 2026-12-24 · **Owner:** Daniel DeKerlegand

<!-- roadmap:start -->
<!-- Rendered from .github/roadmap/roadmap.json by scripts/roadmap-tracker.mjs; do not edit by hand. -->
## Amphora — roadmap and loop tracker

A resumable, backgroundable, storage-aware uploader for very large files. Phase 1 is closed (bytes cross a real wire on both ports; one shared set of conformance vectors run on Swift and Kotlin). Left: a small fix wave, the vectors that still assert nothing, device evidence (needs hardware), the React Native bindings with a sample host app, and a first release.

**69 of 93 items done** — 2 in-progress · 7 review · 5 decision owed · 8 blocked · 2 parked · 69 done. *Updated 2026-12-27 00:49.*

<img src=".github/roadmap/overall-ffc8e6f9.svg" width="640" alt="69 of 93 items done">

*One segment per item: green done · striped blue in progress · purple in review · amber decision owed · red blocked · light grey parked · grey not started.*

### Where things stand

| Loop lane | Status | Working on | Round | Harness · machine | Updated | Latest |
|---|---|---|---|---|---|---|
| Android CI + adopt tag + resume_data, then wave 3 vectors | ⏸ paused | `rn-sample-host-app` | 5 | claude-code · Linux cloud container (no Swift, no Mac) | 2026-12-27 00:49 | Paused by the operator. Next: read the logs of react-native-ios in runs 52030326939 and 52031627251 for AMPHORA-E2E PASS, then the last critic round of rn-native-bindings and rn-sample-host-app, then offer a second pull request |

**Waiting on the operator:** `decide-name` Pick the real name; check the npm scope and Maven group · `decide-ios-min-target` iOS 17 minimum (deletes TUSKitTransport) or keep the pre-17 path; write ADR-0002 · `decide-device-automation` Device evidence: device farm, tethered runner, or by hand per OS major · `decide-ci-billing` Keep the repo public so Actions run, or fix billing · `decide-short-copy` Android: a pipe that ends early without an error is uploaded short as complete; trust the copy or the stated size?

**Recently done:** `swift-wire-in-ci` (2026-12-26) · `digest-pin-watch` (2026-12-25) · `storage-low-fastpath` (2026-12-25) · `fix-cached-network-status` (2026-12-25) · `fix-round-14-polish` (2026-12-25)

| Wave | Theme | Focus | Progress |
|---|---|---|---|
| 0 | Shipped | Phase 1, closed 2026-09-12 | <img src=".github/roadmap/wave-0-87dac6c2.svg" width="220" alt="5 of 5"> 5 / 5 |
| 1 | Decisions owed | Name, iOS floor, device evidence, CI billing | <img src=".github/roadmap/wave-1-2e9c9b3f.svg" width="220" alt="1 of 5"> 1 / 5 |
| 2 | Truth and green | Android CI drift and the bugs the dead-code pass found | <img src=".github/roadmap/wave-2-b53a4337.svg" width="220" alt="44 of 46"> 44 / 46 |
| 3 | Vectors assert everything | Phase 2: no fixture key goes unread | <img src=".github/roadmap/wave-3-5c4f3998.svg" width="220" alt="15 of 20"> 15 / 20 |
| 4 | CI depth | Phase 3: the real-wire test in CI, digest watch | <img src=".github/roadmap/wave-4-e1ce8dea.svg" width="220" alt="4 of 5"> 4 / 5 |
| 5 | Device evidence | Phases 4–5: real devices, real storage pressure | <img src=".github/roadmap/wave-5-35f6d605.svg" width="220" alt="0 of 7"> 0 / 7 |
| 6 | React Native and the host app | Phase 6, with a UI gauntlet on the sample app | <img src=".github/roadmap/wave-6-4490a231.svg" width="220" alt="0 of 3"> 0 / 3 |
| 7 | Release | Phase 7: 0.x on npm, Maven Central and SwiftPM | <img src=".github/roadmap/wave-7-70c4921f.svg" width="220" alt="0 of 2"> 0 / 2 |

### Before / after

**`host-app-wow`** — Judge 5: names can be read, and what only you can solve is under Needs you

| Before | After |
|---|---|
| <img src=".github/roadmap/shots/host-app-wow/ios-long-light-3.jpg" width="400" alt="before"> | <img src=".github/roadmap/shots/host-app-wow/ios-long-light-4.jpg" width="400" alt="after"> |

**`host-app-wow`** — Judge 3: a waiting upload now offers mobile data, and says what that costs

| Before | After |
|---|---|
| <img src=".github/roadmap/shots/host-app-wow/android-waiting-light-2.jpg" width="400" alt="before"> | <img src=".github/roadmap/shots/host-app-wow/android-waiting-light-3.jpg" width="400" alt="after"> |

**`host-app-wow`** — Android queue, judge 1 to judge 2

| Before | After |
|---|---|
| <img src=".github/roadmap/shots/host-app-wow/android-queue-light-1.jpg" width="400" alt="before"> | <img src=".github/roadmap/shots/host-app-wow/android-queue-light-2.jpg" width="400" alt="after"> |

<details><summary><b>Every item, by wave</b></summary>

| Wave | Item | What | Status | Category | Comes from |
|---|---|---|---|---|---|
| 0 | `ci-green-at-root` | CI green at the root: Swift concurrency errors, Room kapt race, MinIO on quay.io | done | fix | completed/140 |
| 0 | `photos-staged` | Photos assets staged before upload; Kotlin content:// fix; sourceStaging vectors | done | fix | completed/150 |
| 0 | `real-wire` | Real bytes over the wire on both ports; I6 disk footprint measured | done | feature | completed/120 |
| 0 | `vectors-both-ports` | One fixture, read by both ports; Kotlin compiled in CI | done | unblock | completed/100, 110 |
| 0 | `roadmap-and-licence` | ROADMAP, CLAUDE.md, CHANGELOG and the MIT licence | done | fix | completed/130 |
| 1 | `decide-name` | Pick the real name; check the npm scope and Maven group | decision | unblock | ROADMAP §4 |
| 1 | `decide-ios-min-target` | iOS 17 minimum (deletes TUSKitTransport) or keep the pre-17 path; write ADR-0002 | decision | unblock | ROADMAP §4 |
| 1 | `decide-device-automation` | Device evidence: device farm, tethered runner, or by hand per OS major | decision | unblock | ROADMAP §4 |
| 1 | `decide-ci-billing` | Keep the repo public so Actions run, or fix billing<br>*One account-level call covers every private repo: GitHub refuses to start Actions jobs (billing / spending limit).* | decision | unblock | ROADMAP §4 |
| 1 | `decide-ios-upload-path` | iOS 17+: let URLSession create the upload, or resume only while the app is open<br>*The operator chose A on 2026-12-25: URLSession creates the upload.* | done | unblock | Measured on macOS CI, run 51667323592 |
| 2 | `fix-android-ci-setup` | android CI job: setup-android@v3 sdkmanager 'tools' failure (runner drift)<br>*Done when: the android job reaches and passes every step after SDK setup (assemble, Room schema, vectors, real wire, Kotlin drift control) in a named CI run; the package list has one home; docs state the cause.* · rounds 8 → 9 → 9 | done | fix | run 35023420846 |
| 2 | `fix-android-adopt-tag` | The Android reconciler queries a WorkManager tag nothing writes; adopt never fires<br>*Done when: a JVM test enqueues through UploadWorker's own write paths and the reconciler adopts those jobs, recovers the ones with no live work, and goes red against the old query; docs record it.* · rounds 5 → 5 → 9 → 9 | done | fix | dead-code-undecidable §1.5 |
| 2 | `fix-resume-data` | resume_data is written but never read or pruned: read it or stop writing<br>*Done: the blob a stopped task leaves is what the next one resumes with, used once, gone with its upload; a macOS path test and a real tusd cover a pause and a kill. Two consecutive clean rounds (18, 19); CI green on run 51744089348 (2f621cd). Devices stay unverified.* · rounds 7 → 8 → 7 → 9 → 9 | done | fix | dead-code-removal §2.1 |
| 2 | `fix-ledger-stale` | Regenerate the tasklist ledger (missing 140 and 150)<br>*Done when: roadmap-ledger.sh exits 0 and names all 17 records.* · rounds 9 → 10 | done | fix | docs/reference/tasklist-ledger.md |
| 2 | `fix-readme-status` | README Status still says the CI gate is red (2026-08-27)<br>*Done when: every claim in README § Status matches the tree and a named run, and no sentence there states the current CI colour.* · rounds 7 → 9 → 9 | done | fix | README.md |
| 2 | `write-adr-0001` | ADR-0001: adopt the resumable-upload protocol, build the clients<br>*Done: ADR-0001 states context, decision, alternatives and consequences from the written record, and is indexed. Two consecutive clean rounds (22, 23); documentation only.* · rounds 6 → 8 → 9 → 9 | done | fix | docs/README.md |
| 2 | `kotlin-concurrency-model` | Write down the Kotlin port's concurrency model<br>*Five rounds this session, the cap. Written and corrected after each; round 24's three findings are fixed and not yet judged. Needs two clean rounds in another session.* · rounds 6 → 7 → 8 → 7 → 7 | review | fix | ROADMAP §4 |
| 2 | `register-row` | A rosetta COMPETITORS row and watch queries (tus clients, Uppy)<br>*The row and the queries live in the rosetta repository, which this lane cannot reach: its GitHub access covers amphora only.* | blocked | fix | rosetta watchlist.json |
| 2 | `fix-ios-ci-runner` | ios CI job never starts: GitHub no longer offers the macos-14 runner<br>*Done when: the ios job starts on a supported runner and passes build, 50 path tests and the drift control in a named CI run.* · rounds 8 → 9 → 9 | done | fix | found by amphora-main; run 51552963176 |
| 2 | `fix-android-schedule-starts-nothing` | Kotlin PENDING+Schedule emits no EnqueueWorker, so a new Android upload never starts (Swift emits startTransfer)<br>*Done when: UploadLifecycleTest is red without the fix and green with it, on the real engine, Room, WorkManager and graph.* · rounds 4 → 9 → 9 | done | fix | found by amphora-main; UploadStateMachine.kt PENDING+Schedule |
| 2 | `fix-android-slice-successor` | An Android slice that ends early returns success and enqueues no successor, so the upload stops<br>*Done when: UploadLifecycleTest is red without the fix and green with it, on the real engine, Room, WorkManager and graph.* · rounds 6 → 8 → 5 → 9 → 9 | done | fix | found by amphora-main; DefaultUploadEngine.kt SliceDeadlineReached |
| 2 | `fix-android-retry-deadline` | Nothing on Android dispatches DeadlineReached: a retry worker runs in RETRY_WAIT, where every result is a no-op<br>*Done when: UploadLifecycleTest is red without the fix and green with it, on the real engine, Room, WorkManager and graph.* · rounds 3 → 5 → 6 → 9 → 9 | done | fix | found by amphora-main; DefaultUploadEngine.kt runSlice |
| 2 | `fix-recover-uncreated` | RECOVERING ignores Retry on both ports, so a job killed before RemoteCreated is stuck<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 7 → 7 → 9 → 7 → 8 → 7 → 7 → 9 → 9 | done | fix | found by amphora-main; Reconciler step 4b, both ports |
| 2 | `fix-android-graph-singleton` | AmphoraGraph.of builds a new graph, database and reconciler per worker run<br>*Done when: UploadLifecycleTest is red without the fix and green with it, on the real engine, Room, WorkManager and graph.* · rounds 6 → 9 → 9 | done | fix | found by amphora-main; AmphoraGraph.of |
| 2 | `fix-wire-harness-image` | The tusd wire harness cannot start: quay.io now answers 401 for minio/minio too<br>*Done when: run.sh, resume.sh and the Kotlin wire test pass on a pinned image that pulls anonymously, and the android job's wire steps pass in a named CI run.* · rounds 7 → 9 → 9 | done | fix | found by amphora-main; run 51554040103 |
| 2 | `fix-android-lint` | ./gradlew build has never passed: lint reports 4 errors, and CI never runs it<br>*Done when: ./gradlew build passes, the android CI job runs lint, and the merged manifest carries the permissions and dataSync type the code needs. No lint baseline or suppression.* · rounds 8 → 9 → 9 | done | fix | found by amphora-main; first ./gradlew build |
| 2 | `fix-swift-retry-pending` | Swift retry() runs startTransfer in .pending, where sourceResolved and remoteCreated are no-ops (Kotlin half fixed)<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 8 → 9 → 9 | done | fix | found by amphora-main; Swift startTransfer |
| 2 | `fix-gates-never-clear` | Only a relaunch re-evaluates gates on either port, so a BLOCKED upload does not resume when the network returns<br>*Rounds 14 and 15 clean. All five CI jobs green on run 51703912875 (2a7cca6).* · rounds 7 → 9 → 9 | done | fix | found by amphora-main; reevaluateGates |
| 2 | `fix-android-lease-renewal` | The 120 s lease is never renewed during an 8-minute slice, so I8 lapses mid-transfer<br>*Done when: a test through the real engine and Room is red without the fix and green with it; a running slice extends its lease before it lapses.* · rounds 9 → 9 → 6 → 9 → 9 | done | fix | found by amphora-main; UploadWorker LEASE_MS |
| 2 | `fix-preparing-blocked` | PREPARING ignores Blocked and Pause on both ports, so a gate refused before creation strands the job<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 7 → 9 → 9 | done | fix | found by amphora-main; PREPARING + Blocked, both ports |
| 2 | `fix-swift-retry-parity` | Swift: a retry with no remote goes back to PREPARING, and an unmoved offset does not reset the budget<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 5 → 8 → 8 → 9 → 9 | done | fix | found by amphora-main, critic round 1 |
| 2 | `fix-android-stale-snapshot` | Android: a pause issued during launch recovery can be overridden, and full-row writes can race lease updates<br>*Recovery re-reads each row, and a full-row write keeps the lease columns. Both tested; rounds 9 and 10 clean.* · rounds 9 → 9 | done | fix | found by amphora-main |
| 2 | `fix-retry-orphans-remote` | Retry from FAILED drops uploadUrl without terminating the remote (both ports)<br>*Done: a retry deletes the remote it gives up before asking for the next, shared row on both ports. Two consecutive clean rounds; CI green on run 51743023835 (b29b277).* · rounds 7 → 9 → 9 | done | fix | critic round 2, amphora-main |
| 2 | `fix-recovered-finalizing` | A job recovered with every byte uploaded stays in FINALIZING: nothing sends ServerAck (both ports)<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 8 → 9 → 9 | done | fix | critic round 2, amphora-main |
| 2 | `fix-expired-recovered` | EXPIRED jobs re-enter RECOVERING at each launch, where Retry is ignored<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 6 → 9 → 9 | done | fix | critic round 2, amphora-main |
| 2 | `fix-reconcile-throws` | An exception inside reconcile() means ready() never completes (Android)<br>*Done when: one job's error does not stop the others, and a failed reconcile makes ready() throw instead of hang.* · rounds 7 → 9 → 9 | done | fix | critic round 2, amphora-main |
| 2 | `fix-swift-orphan-cleanup` | Swift: check that launch cleanup cannot delete a staged copy still being made<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 7 → 9 → 9 | done | fix | critic round 2; Android had it |
| 2 | `fix-missing-source-completes` | Android: enqueuing a missing file, or a provider that reports no size, uploads 0 bytes and reports COMPLETED<br>*Done when: a test through the real engine and Room is red without the fix and green with it; an unmeasurable source is refused at enqueue.* · rounds 7 → 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-host-fingerprint` | Android: a fingerprint supplied by the host always ends in FAILED(SOURCE_GONE)<br>*Done when: a test through the real engine and Room is red without the fix and green with it; an upload with a host fingerprint completes.* · rounds 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-android-caller-cancel` | Android: cancelling the caller between the row write and the worker enqueue strands the job<br>*Done when: a test through the real engine and Room is red without the fix and green with it; a caller cancelled mid-enqueue leaves a job with a worker.* · rounds 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-android-staging-stop` | Android: a worker stopped while staging keeps the lease, and its re-run gives up<br>*Done when: a test through the real engine and Room is red without the fix and green with it; a stopped copy ends at once, frees its lease, and a worker that loses the lease comes back.* · rounds 9 → 6 → 8 → 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-cancel-during-create` | Android: cancelling during the creation POST orphans the remote<br>*Done when: a test through the real engine and Room is red without the fix and green with it on Android; the remote is deleted after a cancel and kept after a pause. Swift is fix-swift-retry-parity (6).* · rounds 6 → 8 → 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-recovery-gone` | Android: a 404 at recovery is recorded as BLOCKED(NETWORK_UNAVAILABLE), not EXPIRED<br>*Done when: a test through the real engine and Room is red without the fix and green with it; 404 becomes EXPIRED, a server error RETRY_WAIT, only no network BLOCKED.* · rounds 6 → 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-423-fatal` | HTTP 423 is classified FATAL, though tusd answers it while an aborted PATCH holds its lock<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 8 → 9 → 9 | done | fix | critic round 3, amphora-main |
| 2 | `fix-block-never-emitted` | Android: a block raised inside a worker cancels the worker before the host hears about it<br>*Done when: a test through the real engine and Room is red without the fix and green with it; a listener hears BLOCKED from a worker that blocks itself.* · rounds 9 → 9 | done | fix | critic round 4, amphora-main |
| 2 | `fix-refused-delete` | Android: a DELETE the server refuses at launch is recorded as done<br>*Done when: a test through the real engine and Room is red without the fix and green with it; a refused DELETE is asked again next launch.* · rounds 9 → 9 | done | fix | critic round 4, amphora-main |
| 2 | `fix-auth-after-transient` | A 401 after any transient failure fails at once, though the spec promises one refresh<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 6 → 9 → 7 → 9 → 9 | done | fix | critic round 4, amphora-main |
| 2 | `fix-max-attempts-ignored` | UploadRequest.maxAttempts has no effect<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 9 | done | fix | critic round 4, amphora-main |
| 2 | `fix-ios-native-wire` | iOS 17+ cannot upload to any released tusd: pin 8 is refused, its create is malformed, and a resume sends the whole file<br>*Done: an interrupted upload completes byte for byte through the production iOS 17+ transport against a real tusd, in CI, with no staged file. Two consecutive clean rounds; CI green on run 51743023835 (b29b277). Background sessions and devices stay unverified.* · rounds 7 → 8 → 9 → 9 | done | fix | Measured 2026-12-24 with curl against tusd v2.4.0 (pinned here) and v2.10.4, and by LifecycleTests |
| 2 | `fix-android-early-retry` | Android: a worker that comes back after losing the lease can cut a backoff short<br>*Done when: a worker that reaches a job in RETRY_WAIT before nextAttemptAt sends nothing and comes back when it is due. Built after round 6.* · rounds 8 → 9 → 9 | done | fix | Critic round 5 |
| 2 | `fix-ios16-second-resume` | iOS 15/16: an upload interrupted twice sends wrong bytes and fails<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 6 → 8 → 8 → 8 → 9 → 9 | done | fix | Critic round 6 (M8) |
| 2 | `fix-android-token-provider` | Android hosts cannot supply a token provider, so no request carries credentials<br>*Done: a host supplies the Authorization header, every request carries it and a refusal asks again, through the real graph. Two consecutive clean rounds (18, 19); CI green on run 51744089348 (2f621cd).* · rounds 6 → 8 → 9 → 9 | done | fix | Found while fixing fix-auth-after-transient: AmphoraGraph builds TusTransport with the default |
| 2 | `fix-android-resume-races-pause` | Android: a pause's cancel can remove the worker a racing resume just queued<br>*Done when: a resume that commits between a pause's row write and its work cancellation still ends with a worker queued, by a deterministic test.* · rounds 9 → 9 | done | fix | Critic round 9, M2 |
| 2 | `fix-finished-copy-blocked-by-storage` | A finished staged copy is blocked on low storage, though it needs no more space (both ports)<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 9 | done | fix | Found while fixing critic round 9, M1: checkGates blocks any job with a stagedPath |
| 2 | `fix-finalizing-ignores-gates` | Android: a FINALIZING job whose gate is shut ends with no worker queued<br>*Done: a FINALIZING job whose gate is shut has a worker queued and completes once the network returns, shared row on both ports. Two consecutive clean rounds; CI green on run 51738765960 (2dc0fd4).* · rounds 9 → 9 | done | fix | Critic round 14, finding 2, reproduced on the JVM |
| 2 | `fix-gate-before-foreground` | Android: a blocked job's worker asks for its foreground service before looking at the gate, and a refusal hides the real reason; opening the app does not resume a refused job, though the docs say so<br>*Done: a refused foreground service does not stop a slice, and a shut gate never asks for one. Two consecutive clean rounds; CI green on run 51743023835 (b29b277). A real refusal on a device stays unverified.* · rounds 8 → 9 → 9 | done | fix | Critic round 14, findings 3 and 4, and its unscored risk |
| 3 | `vectors-expect-keys` | Ten fixture expect keys read by neither port: assert or delete each<br>*Its one clean round since the last major needs a second, in a later session (five-round cap). The ios job is green.* · rounds 9 → 9 → 9 → 5 → 9 | review | unblock | conformance-vectors §3.1 |
| 3 | `vectors-effects-order` | Assert all eleven effects and their order, not two<br>*Two consecutive clean rounds, and all five CI jobs green on run 51701412650 (86c033f).* · rounds 9 → 9 → 9 → 9 → 9 | done | unblock | conformance-vectors §3.2 |
| 3 | `vectors-invariants` | Give I2, I3, I5, I8, I9 a vector or a named owning suite<br>*Needs two clean rounds, in a later session (five-round cap). The ios job is green.* · rounds 7 → 8 → 9 → 4 → 8 | review | unblock | conformance-vectors §3.3 |
| 3 | `fix-stray-remote-delete` | A stray remote is deleted once; if that DELETE fails no row records its URL<br>*Done: on both ports a remote no row names stays listed until its DELETE lands, through the real store and reconciler, and rows from the previous Android schema survive. Two consecutive clean rounds (20, 21); CI green on run 51748425670's five jobs (33ccb11).* · rounds 6 → 7 → 7 → 9 → 9 | done | fix | Critic round 5 |
| 3 | `fix-android-staged-size` | Android trusts a provider's stated size even after copying a different number of bytes<br>*Done when: when a copied source holds a different number of bytes than its provider stated, the remote is created with the copy's size and the upload completes; a retry of such a job is not mistaken for an edited source, with or without a host fingerprint.* · rounds 8 → 8 → 9 → 9 | done | fix | Critic round 6 |
| 3 | `fix-android-understated-seekable` | Android: a seekable provider that understates its size is uploaded short and reported complete<br>*Done when: a seekable source holding more than its provider stated is uploaded whole, with a test that fails without it; one that states more fails and is not reported complete.* · rounds 8 → 9 → 9 | done | fix | Critic round 11 |
| 3 | `decide-short-copy` | Android: a pipe that ends early without an error is uploaded short as complete; trust the copy or the stated size?<br>*Today the copy wins, as fix-android-staged-size asks, because providers misstate sizes. The cost: a writer that dies halfway looks the same as a provider that overstated. Failing whenever the copy is shorter would be safe but would reject honest overstaters.* | decision | unblock | Critic round 11 |
| 3 | `fix-swift-drift-anchor` | The Swift staging drift control looks for a line that is gone, so it cannot run<br>*Done: all four Swift drift controls go red for the named reason in macOS CI (run 51709136843); two consecutive clean rounds.* · rounds 9 → 9 | done | fix | Found while reading drift-control.sh; the control has never run in CI |
| 3 | `fix-cached-network-status` | A gate is judged by the last network callback, not the network in use, on both ports<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 6 → 8 → 8 → 9 → 10 | done | fix | Critic round 14, finding 1, reproduced on the JVM |
| 3 | `fix-round-14-polish` | Two Android guards have no test, and state-machine.md says a disk filling mid-write blocks at once<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 8 → 6 → 7 → 9 → 10 | done | fix | Critic round 14, findings 5 and 6 |
| 3 | `fix-continued-gone-after-relaunch` | iOS 17+: a continued upload that proves gone after a relaunch fails instead of being made again<br>*Two clean rounds (29, 30). Gate green, and CI's ios and android jobs at 666e129.* · rounds 9 → 9 | done | fix | Critic round 16, finding 7, by reading |
| 3 | `fix-long-copy-without-service` | Android: a copy that takes over ten minutes without a foreground service starts over each time<br>*Done when: a worker stopped in the middle of a copy leaves what it has for the next, which copies only the rest; a copy cut short by a power loss is never taken for a whole one; tested. Five rounds this session: 4, 7, 8, 9, 8. Every finding is fixed; what is missing is two clean rounds in a row. A power cut and a real allocateBytes were never tried.* · rounds 4 → 7 → 8 → 9 → 8 | review | fix | Critic round 16, finding 10, by reading |
| 3 | `fix-diverged-at-launch` | Both ports: a job whose server lost bytes stays in RECOVERING after a launch, because RECOVERING ignores OffsetDiverged<br>*Done: on both ports a job whose server lost bytes expires at launch and its remote is deleted, with shared rows. Two consecutive clean rounds (21, 22); CI green on both ports in run 51748712016 (7904f18).* · rounds 8 → 8 → 8 → 9 → 9 | done | fix | Critic round 17, finding 7, reproduced on Kotlin |
| 3 | `fix-events-out-of-order` | Android: two events of one job can reach the host's listener in the wrong order<br>*One clean round, 25, and it was the fifth, the cap. Needs a second in another session. Done when: the last state a listener hears of a job is the one it is in, with a test that fails without it.* · rounds 7 → 7 → 7 → 8 → 9 | review | fix | Written while documenting the concurrency model: Emit reads the row and delivers it outside the engine's mutex, by reading |
| 3 | `fix-ios-guide-launch-race` | iOS guide: the two app-delegate calls race, so a completion handler can be dropped, and the database folder may not exist<br>*Two clean rounds (29, 30). Gate green, and CI's ios and android jobs at 666e129.* · rounds 6 → 6 → 8 → 8 → 9 → 9 | done | fix | Found writing the React Native binding, by reading |
| 3 | `fix-unused-priority` | UploadRequest.priority is stored and read by nothing, on both ports<br>*Two clean rounds (29, 30). Gate green, and CI's ios and android jobs at 666e129.* · rounds 6 → 8 → 9 → 9 | done | fix | Found writing the React Native binding, by grep |
| 3 | `fix-swift-release-after-retry` | Swift: a finished job's release may delete the copy a quick retry just made<br>*Done when: neither a finished job's release nor launch cleanup can delete a copy made by a run begun since; read and delete are one step to such a run.* · rounds 7 → 8 → 9 → 9 | done | fix | Critic round 23; Kotlin half done, Swift by reading |
| 3 | `fix-content-type-not-sent` | contentType is required and never sent, on Android and on iOS 15 and 16<br>*Two clean rounds (29, 30). Gate green, and CI's ios and android jobs at 666e129.* · rounds 8 → 9 → 9 | done | fix | Critic round 27 (6144097), item 5 |
| 3 | `fix-android-tests-hang` | The Android unit tests can hang: CI's step sat for over half an hour<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 8 → 9 → 9 | done | fix | CI run 51757995424 |
| 3 | `fix-resume-during-launch` | iOS: a job resumed during the launch after a crash in mid-pause is stranded<br>*Two clean rounds (29, 30). Gate green, and CI's ios and android jobs at 666e129.* · rounds 9 → 9 | done | fix | Found by noTaskRunsOnWithoutItsJob's timing, round 28 fixes |
| 4 | `swift-wire-in-ci` | Run the Swift real-wire SIGKILL-resume test in CI<br>*Done when: both Swift paths, the system's from iOS 17 and tus 1.0 below it, are killed by SIGKILL in CI's ios job, resumed by a new process, and the bytes at rest compared.* · rounds 7 → 8 → 9 → 9 | done | unblock | ROADMAP Phase 3 |
| 4 | `digest-pin-watch` | A scheduled check that fails loudly when a pinned image digest stops resolving<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 9 → 9 | done | unblock | ROADMAP Phase 3 |
| 4 | `storage-low-fastpath` | Android storage-low/ok broadcast fast path beside the poll<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 9 → 9 | done | feature | StorageGovernor.kt:97 |
| 4 | `change-policy-in-flight` | Let a host change an upload's network policy after it was added, so a person can say: use mobile data for this one<br>*Two clean rounds (30, 31). CI's ios and android jobs green at 083bee3.* · rounds 5 → 6 → 9 → 9 | done | feature | Design judge 1 of the example app |
| 4 | `remove-finished-job` | A host cannot take a finished, failed or canceled upload off the list<br>*Done when: a host can remove a job that is over; one that is not stays; a completed file on the server is never deleted by it, and anything else left there is, now or at a later launch. Seven rounds this session, the last 7. Every finding is fixed, and the last found nothing in the remove path itself; what is missing is two clean rounds in a row.* · rounds 3 → 4 → 7 → 9 → 6 → 8 → 7 | review | feature | Design judge 2, major 3 |
| 5 | `device-android15-datasync` | Device: Android 15 dataSync 6 h budget, local file<br>*Needs hardware* | blocked | feature | ROADMAP Phase 4 |
| 5 | `device-ios-native` | Device: iOS 17+ native resumable transport<br>*Needs hardware* | blocked | feature | ROADMAP Phase 4 |
| 5 | `device-ios-photos` | Device: iOS Photos asset<br>*Needs hardware* | blocked | feature | ROADMAP Phase 4 |
| 5 | `device-android-nonseek` | Device: Android non-seekable content://<br>*Needs hardware* | blocked | feature | ROADMAP Phase 4 |
| 5 | `device-remaining-cells` | The other 36 environment-matrix cells | parked | feature | ROADMAP Phase 4 |
| 5 | `storage-pressure-repro` | Reproduce the Caches-reclamation corruption, then show amphora survives it<br>*Needs hardware* | blocked | feature | ROADMAP Phase 5 |
| 5 | `verify-android-background-successor` | Android 12+: does a successor slice started in the background get its foreground service?<br>*Needs a physical device. A refused service runs the slice as ordinary work in code; unverified on hardware.* | blocked | unblock | found by amphora-main, critic round 1 |
| 6 | `rn-native-bindings` | Implement AmphoraSpec natively: iOS module + podspec, Android module + Gradle<br>*On Android every method and event passes in the example. On a simulator the upload, pause, resume and cancel do; getJob of nothing was undefined, fixed in ab66d82. Needs a green iPhone job and a critic.* · rounds 6 → 7 → 6 → 5 | in-progress | feature | ROADMAP Phase 6 |
| 6 | `rn-sample-host-app` | Sample RN host app: queue, per-job state, storage and network governors, controls<br>*Done when: on both platforms the example adds a file, shows every job's state, progress and reason for waiting, network and free space, and pause, resume, cancel and retry; a job's evidence for the device matrix can be shared; no transfer logic in JS; screenshots from an emulator and a simulator, light and dark.* · rounds 7 → 6 → 5 → 7 (target 9) | in-progress | feature | ROADMAP Phase 6 |
| 6 | `host-app-wow` | Host app UI gauntlet until the judge is wowed<br>*Done when: every screen scores 9 or more from a blind judge, with no blockers or majors, two rounds in a row. Five rounds, the last 6 (lowest screen 6.5, most 8.5-9). Its four majors are changed since and not judged. The operator chose on 2026-12-27 to leave it in review.* · rounds 6 → 6 → 7 → 6 → 6 (target 9) | review | feature | owner request 2026-12-23 |
| 7 | `publish-0x` | Publish 0.x: npm, Maven Central, a SwiftPM tag, a real CHANGELOG entry<br>*Waits on decide-name* | blocked | feature | ROADMAP Phase 7 |
| 7 | `swift-transport-dedup` | Deduplicate the two Swift transports' control plane | parked | replace | dead-code-removal §2.4 |

</details>

*Loops: update `.github/roadmap/roadmap.json` with `node scripts/roadmap-tracker.mjs set|round|loop …`, re-render, and commit the state, the SVGs and this README together. `--check` fails when this section is stale.*
<!-- roadmap:end -->


A resumable, backgroundable, storage-aware and network-aware uploader for very large files,
across **React Native · iOS/Swift · Android/Kotlin · web**.

> The name is a placeholder — the standardized vessel Mediterranean cargo shipped in. Rename
> freely; nothing depends on it yet.

## Why this exists

Off-the-shelf coverage is real but uneven, and it stops short in exactly the places that matter:

- **Web is solved** — `tus-js-client` and Uppy. This repository ships no web transfer code.
- **iOS is mostly solved** — native `URLSession` resumable uploads on iOS 17+, TUSKit below that.
- **Android is weak** — the official client is Java, v0.1.12, and brings no background layer.
- **React Native is empty** — the only tus binding has had no commits since 2023 and gets ~78
  npm downloads a month.
- **Storage awareness does not exist anywhere.** No client library — not tus, not the AWS SDKs,
  not the commercial vendors — reasons about device free space. That gap is what corrupted
  uploads under `TransferUtility` when iOS reclaimed the app's cache mid-transfer.

So: **adopt the protocol, build the clients.**

## Adopted, not built

| Layer | What we use |
|---|---|
| Wire protocol | `draft-ietf-httpbis-resumable-upload` (tus 2.x lineage), interop version pinned |
| Server | tusd v2 with the S3 backend |
| Web client | `tus-js-client` / Uppy, unmodified |
| iOS transport | native `URLSession` resumable upload (iOS 17+); TUSKit as the pre-17 fallback |
| Storage backend | S3 multipart, as tusd's implementation detail rather than our concern |

## Built here

- **One state machine**, specified in [`docs/reference/state-machine.md`](docs/reference/state-machine.md)
  and ported to Kotlin and Swift, running shared conformance vectors so the platforms cannot drift.
- **A durable job registry plus a launch reconciler** — the answer to "close the app, reopen it,
  find the upload still there and still cancelable."
- **A storage governor** — the piece nothing off-the-shelf has. On Android it genuinely
  *reserves* space via `StorageManager.allocateBytes`; on iOS it checks
  `volumeAvailableCapacityForImportantUsage` and stages into Application Support rather than the
  purgeable `Caches`.
- **An Android background layer** — bounded WorkManager slices over a durable offset, designed
  around Android 15's 6h/24h `dataSync` foreground-service budget.
- **A React Native TurboModule** that is a *control surface only*. No transfer logic in JS,
  because JS does not run while the app is suspended. The package declares React Native `>=0.76.0 <0.80.0`
  as a peer dependency: 0.76 is the first with the TurboModule codegen surface used here, and from 0.80 on the
  template's Kotlin is newer than Room 2.6.1 can read.

## The design commitment that retires the original bug

**No chunk temp files.** Byte ranges stream out of the source file. Peak extra storage goes from
~2× file size to ~0, which removes the failure mode rather than working around it. A copy is
staged only when the source genuinely cannot be seeked (`PHAsset`, some Android content
providers), and only then does a storage reservation come into play.

## Layout

```
docs/reference/          the specification — behaviour lives here, not in platform code
docs/guides/             host-app integration
android/                 Kotlin: state machine, Room registry, governors, WorkManager slices
ios/Sources/Amphora/     Swift: state machine port, background session, two transports, governors
packages/react-native/   TurboModule spec and JS control surface
Tests/Conformance/       vectors.json — ONE file, read by both ports — plus the drift control
integration/tusd/        the real-wire harness: tusd v2 + S3 via Docker Compose
```

Working in this repository: [`CLAUDE.md`](CLAUDE.md) covers what a session needs and cannot derive
from the tree — the no-chunk-temp-files commitment, why a `SKIPPED` check is not a passing one, why
`swift test` reports "no tests found" while the suite is fine, and the adopt-the-protocol boundary.
What has changed and when is in [`CHANGELOG.md`](CHANGELOG.md); nothing is released yet.

## Status

Specification, both platform ports, and the RN control surface — and, as of
**2026-08-27, bytes move.**

Both ports have completed a real upload against a real tusd v2 + S3 server, each across a real
interruption rather than a simulated one:

- **Swift**, locally against the Compose stack as it was on 2026-08-27, with MinIO (`integration/tusd/swift-wire.sh`,
  exit 0; the script has since been edited for versitygw and not re-run): 8 MiB
  split across a genuine process death — `kill(getpid(), SIGKILL)`, observed exit status 137 — with
  a second OS process handed nothing but the upload URL resuming from server offset 5505024 and
  completing at 8388608. The object read back out of the S3 store matched the source by SHA-256.
- **Kotlin**, in CI (run `33044191974`, job `android`): 8 MiB across an aborted `PATCH` — the
  production `SliceDeadlineReached` path, with `Content-Length` outstanding — resumed by a brand-new
  client from server offset 6553600, checksum verified.
- **The no-chunk-temp-files claim is now measured, not read off the source.** Peak extra disk during
  an 8 MiB transfer: **4 KiB** (Swift) and **0 KiB** (Kotlin). A remainder-staging transport would
  have needed roughly 2816 KiB. The sampling method behind those numbers, and the run that printed
  them, are in
  [the tusd guide](docs/guides/tusd-integration.md#the-storage-claim-is-measured-not-asserted).

Before that date this repository had never moved a byte, and for a week it said otherwise: tasklist
`80` recorded a live-run story as passing while its own notes said the Docker daemon was
unavailable. That record has been corrected, and the rule it broke is written down in
[The verification record](docs/reference/verification-record.md).

**iOS builds clean as of 2026-08-20** — `swift build` from `ios/`, zero errors and zero warnings.
It previously could not be built at all: there was no `Package.swift`, so "it does not compile"
was not a statement about the code, it was the absence of a project to compile. Adding the
manifest surfaced five real defects, since fixed — three redundant optional re-bindings where
`try?` had already flattened `store.get`'s `UploadJob?`, and two actor-isolated `StorageGovernor`
calls made without `await`. All five would have failed on iOS too.

**Android has a Gradle library manifest** with the Room, WorkManager, coroutines, OkHttp, and
AndroidX dependencies used by the Kotlin sources. The graph, Room enum converters, delayed retry
work, and `dataSync` foreground notification are also implemented. The target is configured for
JDK 17, Android SDK Platform 35, and Android Gradle Plugin 8.6.1. `./gradlew build` passes, lint
included, as of 2026-12-24; on a machine with no JDK that check reports `SKIPPED` and rests on CI.

**The whole Android path runs, on the JVM.** Until 2026-12-24 a real upload through the Android API
never started: the transport was tested against a real server, the state machine against the shared
vectors, and nothing drove one through the other. `UploadLifecycleTest` now runs `enqueue` to
`COMPLETED` through the public API with WorkManager executing the workers, including a slice cut short,
a retry, and a restart after failure. That is a JVM result, not a device one.

Implemented: both state-machine ports, both engines, both reconcilers, the wire layer in both
dialects (create / head / append / terminate), the governors' policy logic, the iOS
background-session delegate and task re-identification, and the RN control surface.

The code has no stubs left. Three earlier ones — `UploadStore`'s SQLite backing and
`PHAsset` export plus remainder writing on iOS, seekable `content://` opening plus provider staging
on Android — were closed by tasklists `60` and `72` and are real code:
[`Store/SQLiteUploadStore.swift`](ios/Sources/Amphora/Store/SQLiteUploadStore.swift),
[`Governor/StorageGovernor.swift`](ios/Sources/Amphora/Governor/StorageGovernor.swift) (`writeRemainder`,
`exportPhotosAsset`), and both ports' `SourceResolver` with the Android
[`store/`](android/src/main/kotlin/dev/amphora/store) package behind it.

**React Native.** `packages/react-native` is a module for both platforms, and its
[`example/`](packages/react-native/example) an app that uses it. In CI run
[`51763372201`](https://github.com/danieldekerlegand/amphora/actions/runs/51763372201) that app uploaded 60 MiB from JavaScript to a real
tusd, on an Android emulator and on an iPhone simulator, and each time the stored bytes were the source's. Neither is a
device, and no run has yet put the app in the background.

**The conformance vectors exist and both ports run them.** `Tests/Conformance/vectors.json` is one
file — 76 transition rows, 3 transport rows and 3 source-staging rows — read by Swift and Kotlin alike, and both suites
run in CI. `Tests/Conformance/drift-control.sh` is the negative control that proves the suite would
catch a divergence rather than merely report agreement. Scope, including what the vectors do *not*
cover, is in [Conformance vectors](docs/reference/conformance-vectors.md).

The real-wire tusd v2 + S3 environment and opt-in Swift/Kotlin integration checks live in
[`docs/guides/tusd-integration.md`](docs/guides/tusd-integration.md).

**What is still unverified is the larger half.** All 40 cells of the device matrix read
`NOT YET VERIFIED — physical device`. For whether the CI gate is green today, read `gh run list`, not this file: `main` was
green on 2026-09-12 and went red with no commit, when three outside dependencies were withdrawn
([Continuous integration](docs/reference/continuous-integration.md#corrections)). [`ROADMAP.md`](ROADMAP.md) states the measured
position cell by cell, names the phases that remain, and records the non-goals — including the
no-chunk-temp-files commitment — and the open decisions.

## Licence

**MIT** — see [`LICENSE`](LICENSE).

Chosen because this is a library meant to be embedded in other people's applications, including
closed-source ones, so any reciprocal term would be a barrier to the adoption that is the whole
point. Nothing in the dependency graph pulls a copyleft obligation inward: the iOS target has no
external dependencies at all, the Android dependencies are Apache-2.0, and the protocol is
implemented from the IETF draft rather than vendored from anyone. The reasoning, the audit it rests
on, and the file-level convention (root `LICENSE` plus SPDX in each distributable manifest, no
per-file headers) are in [Licensing](docs/reference/licensing.md).
