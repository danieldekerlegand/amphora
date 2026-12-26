# Conformance vectors — what they prove, and what they do not

> **Status:** Draft · **Updated:** 2026-12-24 · **Owner:** Daniel DeKerlegand

`Tests/Conformance/vectors.json` is one file, read by both ports, and it exists for one reason: to
stop the Swift and Kotlin state machines drifting apart. This document records its **scope**, so
that scope is legible rather than assumed total. A suite whose coverage nobody has written down
gets read as covering everything, and the gaps then look like passing checks.

Where the vectors run, and the counterfactual that proves they bite, is in
[Continuous integration](continuous-integration.md#the-conformance-vectors-run-on-both-ports).

---

## 1. What is in the file

`schemaVersion` 3. Three sections, all required, all counted by both ports before any of them runs:

| Section | Rows | What a row is |
|---|---|---|
| `vectors` | 76 | `given` job state + `event` → `expect`. Fed to `UploadStateMachine.reduce`. |
| `transportInvariants.i6NoChunkTempFiles` | 3 | A file size and a resume offset → what the transport may do to disk. |
| `sourceStaging.rows` | 3 | Whether a source can be seeked, and whether the reservation is granted → whether a copy is made, and what reaches the wire. |

The counts (`76`, `1` non-reducing, `75` reduced, `3` I6, `3` staging) live in the two test files,
not in the fixture, so a fixture rewritten by a generator cannot rewrite its own expectations
alongside it. Adding a vector means touching both ports; that friction is the point.

---

## 2. What the vectors DO cover

**Every transition row asserts `state`.** All 76 rows carry an expected state, and both ports check
it. That is the bulk of the value: the §2 transition table, the §5 recovery algorithm, and the §6
cancel-an-orphan path are each exercised end to end through `reduce`.

**Every reduced row also states its complete effect list**, in order and with arguments, and both ports
compare it exactly. All ten effects either machine emits must appear in at least one row. Beyond those
two, a row states whichever job fields its transition is about, and a port fails on any key it does not
know: a fixture may not state something a port quietly ignores.

**I6 — no chunk temp file outlives a transport attempt.** The three transport rows are the only
part of the fixture that is not a state transition. Each one writes a source file of a stated size
into a scratch directory, installs that directory as the process temp directory, runs the port's
own transport at the stated resume offset, and requires that **no file was created** and that the
bytes came straight out of the source at that offset. The observation is necessarily port-specific:

- **Swift** — `NativeResumableTransport.startTransfer` must hand the background session the
  *original* file (same path, same length on disk), with `sizeBytes - resumeFrom` as the expected
  byte count and no `stagedRemainderPath`.
- **Kotlin** — `RangeRequestBody` must stream exactly `source[resumeFrom, sizeBytes)` to its sink,
  declare that window as `Content-Length`, and leave the source file untouched.

This one earns its keep because a port that stages "just the remainder" satisfies all 76 transition
rows while taking peak extra storage from about zero to the size of the file — and reintroduces the
class of bug (the OS reclaiming a cache file mid-transfer) that the whole design exists to retire.

**The staging decision — the step no transition row reaches.** `vectors` is a pure-function suite
over `reduce`, so *which sources cost a copy* was checked by nothing on either port. That is not a
theoretical gap: on Swift the answer had gone missing outright — `SourceResolver.stageIfRequired`
had **zero callers** while all 40 rows reported green, so every `ph://` job reached the transport as
a file URL whose path was the literal string `ph://…`. The three `sourceStaging` rows observe the
**engine's own preparation step**, never `stageIfRequired`: the defect was a missing *caller*, and a
row aimed at the callee would have passed against it.

| Row | The source | What it requires |
|---|---|---|
| `stage-01-unseekable-source` | cannot be seeked | copied under a reservation of `sizeBytes`, and the copy happens **before** `create` — a reservation refused afterwards has already orphaned a server resource |
| `stage-02-seekable-source-not-staged` | can be seeked | not copied, `SourceResolved.stagedPath` null, nothing in the staging directory. The negative row: a fix that staged *everything* passes `stage-01` and fails this |
| `stage-03-reservation-refused` | cannot be seeked, reservation refused | `SpaceDenied(needed = sizeBytes)`, `create` never called, staging directory left empty |

The source is port-specific by necessity, as with I6. iOS has exactly one source it cannot seek — a
`ph://` Photos asset, presented through `PhotosAssetSource` — where Android has a content provider
whose descriptor refuses `lseek`, presented through `ContentSource`. Kotlin drives
`SourcePreparation.prepare` and reads the dispatched events directly; Swift drives the whole engine
through `enqueue` and reads the row it wrote back. One consequence of that split is worth naming:
`neededEqualsSizeBytes` is checked by **Kotlin only**, because neither state machine retains
`needed` on the job, so Swift can only see the consequence — `BLOCKED(STORAGE_LOW)`.

---

## 3. What the vectors do NOT cover

### 3.1 Keys

Both ports read every `given`, `event` and `expect` key of the transition rows. Both reject a key
they do not know, there and in the I6 and staging rows. `row-01-enqueue` has no job to reduce, so each
port runs it through its engine: `InvariantsTest` in Kotlin, `LifecycleTests` in Swift.

### 3.2 Effects

`ReserveSpace` is the eleventh declared effect and **no transition in either port emits it**: the
preparation step reserves inline.

### 3.3 Where each invariant is defended

| Invariant | Kotlin | Swift |
|---|---|---|
| I1 — server offset is the only authority | `invariant-i1-resume-head` and every row that resumes | same |
| I2 — persist before you act | `InvariantsTest`: the row is read as each request reaches the server | `LifecycleTests`: the row is read inside `create`, `head` and `startTransfer` |
| I3 — no bytes in flight without a durable record | the same test | the same test |
| I4 — terminal states absorb | `noOp` rows | same |
| I5 — reservation held `PREPARING`→`FINALIZING` | `InvariantsTest`: held at every request, released on completion, failure and cancellation | `stage-01`, `stage-03`, and `LifecycleTests`: released on expiry, on a cancel mid-copy, and after a relaunch |
| I6 — no chunk temp file | §2 above | §2 above |
| I7 — offsets are monotonic | `invariant-i7-offset-monotonic` | same |
| I8 — one runner per job, durable lease | `InvariantsTest`: a second worker during a PATCH sends nothing and comes back later, and a running slice renews its lease | `LifecycleTests`: two runs of one job never overlap, and a live task is adopted, not doubled |
| I9 — progress coalesced at the boundary | `InvariantsTest`, over `CoalescingEmitter` and through the graph a worker runs in | `LifecycleTests`: one per interval per job, and a flush |

`InvariantsTest` runs on the JVM under Robolectric against an in-memory tus server. It shows ordering
and storage, not what a device does.

### 3.4 Whole layers that are out of scope

The vectors are a **pure-function** suite over `reduce`, plus three filesystem observations of the
transport and three of the engine's staging decision. Nothing here opens a socket or an OS service.
Not covered by this fixture,
by anything, or by another suite as noted:

- **Wire protocol** — header construction, dialect differences, relative `Location` resolution.
  Exercised against a real tusd by the integration targets (`AmphoraTusdIntegration`,
  `TusdIntegrationTest`), which are SKIPPED unless `TUSD_ENDPOINT` is set.
- **Persistence** — the SQLite/Room schema, migrations, the launch reconciler.
- **Concurrency** — the lease (I8), two runners racing, background-session task adoption after
  relaunch.
- **The React Native bridge** — event coalescing, the control surface.
- **Real devices and real interruptions** — see
  [environment-matrix.md](environment-matrix.md) and [environment-evidence.md](environment-evidence.md)
  for what is verified on hardware and what is still a gap.
- **What the OS does with the bytes.** The I6 rows prove *our* code creates no file during an
  attempt. They cannot prove `URLSession` or OkHttp never spools internally; that claim rests on
  the platform documentation quoted in [platform-constraints.md](platform-constraints.md).
- **What a real Photos asset or a real content provider does.** The `sourceStaging` rows prove
  *our* call order and bookkeeping — that the copy is made before `create`, under the reservation
  directory, with the source's bytes, and that a refusal blocks instead of creating. Every source
  and every allocator in them is a double. They do **not** prove `PHAssetResourceManager` export
  behaviour, an iCloud-offloaded original (`estimatedSize` is an estimate read from resource
  metadata, and a row cannot tell you what the export actually writes when the original is not on
  device), real `StorageManager.allocateBytes` under genuine storage pressure, or the descriptor a
  real content provider hands back. The device row **iOS / Photos asset** in
  [environment-matrix.md](environment-matrix.md) therefore stays `NOT YET VERIFIED — physical
  device`; these rows did not move it, and a simulator result would not either.

---

## 4. The negative control

Green vectors prove the two ports **agree**. They do not prove the suite would **notice** if they
stopped agreeing — and a drift detector nobody has watched detect drift is indistinguishable from
one that cannot. `Tests/Conformance/drift-control.sh` is that counterfactual, committed as a script
rather than performed once and described in prose.

```sh
Tests/Conformance/drift-control.sh                # both ports, whatever toolchains are present
Tests/Conformance/drift-control.sh --port kotlin  # one port
```

It introduces a divergence into **one port at a time**, runs that port's vectors, and requires them
to go red *for the expected reason* — a non-zero exit alone is not accepted, because a file that no
longer compiles also exits non-zero:

| Control | Divergence | Must be caught by |
|---|---|---|
| swift / state-machine | `SourceMissing` → `BLOCKED(STORAGE_LOW)` instead of `FAILED(SOURCE_GONE)` | `row-04-source-missing` |
| swift / I6 | `startTransfer` writes a `.chunk` file beside the source | `i6-01-fresh-transfer` |
| kotlin / state-machine | the same `SourceMissing` divergence, in `UploadStateMachine.kt` | `row-04-source-missing` |
| kotlin / I6 | `RangeRequestBody.writeTo` writes a temp file before streaming | `i6-01-fresh-transfer` |
| swift / staging | `DefaultUploadEngine.startTransfer` stops calling `sources.stageIfRequired` and tells the machine there is no staged path | `stage-01-unseekable-source` |
| kotlin / staging | `SourcePreparation.prepare` stops calling `sources.stageIfRequired` and announces the source with a null path | `stage-01-unseekable-source` |

The two staging controls are anchored at the **call**, in `DefaultUploadEngine.swift` and in
`SourcePreparation.kt` — never inside `SourceResolver`. That is not a stylistic preference: the
defect they guard was a missing *caller* (`stageIfRequired` itself was correct and had zero call
sites), so a mutation applied to the callee would have gone red against a tree that already had the
bug, and green against the bug itself. The Swift mutation is the bug exactly as it shipped: `staged
= nil`, no copy made, `SourceResolved` carrying no path, `URL(fileURLWithPath: "ph://…")` on the
wire.

Each mutation is applied to the working tree, run, and restored from a byte-for-byte backup on
every exit path including interrupt; the script's last act is to prove all six target files are
identical to the copies it took at startup. It never commits and never stashes. A mutation whose
anchor text has gone missing is a **failure**, not a warning: a control that silently mutates
nothing would report that the vectors caught a divergence that was never introduced.

Both ports run it in CI — `--port swift` in the `ios` job, `--port kotlin` in the `android` job —
and since tasklist `140` both halves actually execute there. The `ios` job used to die at its first
step on pre-existing Swift-concurrency errors, which meant the Swift half ran only on a developer's
machine; run `34677544162` (head `2f8119e`, `chief/150-photos-assets-staged-before-upload`) prints
`drift-control: 3 control(s) ran, 0 skipped, 0 failure(s)` in the `ios` job **and** in the `android`
job. The Swift half has four since 2026-12-25 (run `51701412650`): iOS 17+ sends a file in two ways, and each has
an I6 control. **Where the two toolchains still disagree is stated in exactly one
place** —
[Continuous integration § known divergence](continuous-integration.md#known-divergence-verifysh-is-not-identical-to-ci)
— because a second copy of that drifts.

---

## 5. Adding a vector

1. Add the row to `Tests/Conformance/vectors.json`. One file — never a per-platform copy;
   `Tests/Conformance/check-single-fixture.sh` fails the build on a second one.
2. Bump the expected count in **both** ports — `expectedVectorCount` / `expectedI6VectorCount` /
   `expectedStagingVectorCount` in `ios/Tests/AmphoraTests/ConformanceTests.swift`, and
   `EXPECTED_VECTOR_COUNT` / `EXPECTED_I6_VECTOR_COUNT` / `EXPECTED_STAGING_VECTOR_COUNT` in
   `android/src/test/kotlin/dev/amphora/ConformanceVectorsTest.kt`. The two spellings are each
   port's own convention; there is no shared constant.
3. If the row asserts a field neither port reads today, teach both ports to read it — and move it
   out of §3.1 above. A row whose expectations nobody checks is documentation wearing a test's
   clothes.
4. Changing the fixture's *shape* means bumping `schemaVersion` in the file and in both ports.

---

## Corrections

**2026-12-25, critic rounds 17 and 18.** `vectors` went from 74 rows to 76: a server that lost bytes, found
while uploading and at launch. **Not checked:** the rest of this document.

**2026-12-24, gauntlet loop.** `vectors` went from 40 rows to 74. The new ones cover transitions that had
been fixed on Kotlin and could not be shared until Swift had them: gates and pauses before the remote
exists, a resume with no remote, the retry budget, a late `RemoteCreated`, and recovery of an uncreated
job. Swift now asserts every key and the ordered effects, so the tables of what it ignored are gone. The
suite checks more than it did, but it is still a suite over `reduce`: it was green on both ports while the
iOS 17+ transport could not upload to any released tusd
([ios-background-transfer.md](ios-background-transfer.md#corrections)). **What this pass did not check:**
§3.4, §4 and §5.

**2026-09-03, tasklist `901-docs-tell-the-truth`.** Every count in §1, §2 and §3.1 was
re-derived from `Tests/Conformance/vectors.json` and from the two test files, and all of them held:
40 / 3 rows, and `serverOffset` 6, `attemptCount` 6, `bytesTransferred` 2, `terminateRemote` 2,
`blockReason` 5, `errorClass` 3, `pauseReason` 2, `remoteTerminated` 2, `uploadUrl` 2, `noOp` 2,
`persistBeforeTransfer` 1, `cleanupPending` 1, `fingerprint` 1, `sizeBytes` 1, `uploadExpiresAt` 1,
`requiredEffects` 1. Two things did not hold:

- **§4 said the `ios` job fails on "three" Swift-concurrency errors;
  [continuous-integration.md](continuous-integration.md#known-divergence-verifysh-is-not-identical-to-ci)
  said two.** Two documents, one fact, and they disagreed. The CI doc is right: CI run
  `33044503283` (2026-08-27, the most recent) reports exactly two distinct errors,
  `Governor/NetworkGovernor.swift:23:26` and `Transport/TUSKitTransport.swift:27:17`. The third was
  retired by the I6 seam, which the CI doc already explains. **This document no longer states the
  count at all** — it points at the one home, because a number that changes as the errors are fixed
  is the kind that drifts the moment it is copied.
- **§5 named `EXPECTED_VECTOR_COUNT` as if both ports spelled it that way.** That is the Kotlin
  constant; Swift's is `expectedVectorCount`. A reader following step 2 literally would have
  grepped the Swift file and found nothing.

**2026-09-12, tasklist `150-photos-assets-staged-before-upload`.** The fixture grew a third
section, `sourceStaging`, and `schemaVersion` went `2` → `3` with it. Four claims here changed
because the tree changed under them, not because they had drifted:

- **§1 said "two sections" and `schemaVersion` 2.** Three, and 3.
- **§3.4 said the vectors are "a pure-function suite over `reduce`, plus three filesystem
  observations of the transport".** There are now three more, of the engine's staging decision —
  and they open a database, which the same sentence used to deny. It no longer does.
- **§3.3 listed I5 as "no vector".** `stage-01` and `stage-03` now cover the near half of it: a
  reservation is taken during `PREPARING`, and a refused one leaves no file. That it is *held* to
  `FINALIZING` is still checked by nothing, which the row now says.
- **§5 step 2 named two constants per port.** Three.

**What this pass did not check:** every count in §2's field table and §3.1 was left as the
2026-09-03 pass recorded it — no transition row was added or removed here, and `vectors` is still
40. §4's control table is untouched and does not yet list the staging controls.

**2026-09-12, tasklist `150-photos-assets-staged-before-upload`, US-4.** The control table above is
no longer untouched, and one sentence beside it had gone stale.

- **§4 said the `ios` job "currently fails at its first step on pre-existing Swift-concurrency
  errors, so the Swift half does not yet execute on the runner".** It does execute, and has since
  tasklist `140`. What was read to tell them apart is the `ios`
  job's `Swift drift negative control` step in run `34677544162`, which printed
  `OK — red, and it named 'stage-01-unseekable-source'` and
  `drift-control: 3 control(s) ran, 0 skipped, 0 failure(s)` on the runner. The
  pointer to [continuous-integration.md](continuous-integration.md#known-divergence-verifysh-is-not-identical-to-ci)
  survives, because the two toolchains still differ; what does not survive is the claim that the
  Swift half is local-only evidence.
- **§4's table listed four controls.** Six — one staging control per port, anchored at the engine's
  call site. The paragraph beneath the table says why the anchor is the caller and not
  `SourceResolver`, which is the whole reason the original defect was invisible.
- **§3.4 listed six things the fixture does not cover.** Seven: what a real Photos asset or a real
  content provider does is now its own bullet, because the `sourceStaging` rows are the first rows
  here that could be mistaken for device evidence.

**What this pass did not check:** §§1, 2, 3.1, 3.2, 3.3 and 5 were not re-read against the tree —
no row and no constant changed in US-4, only the control script and this document. The Kotlin
drift control cannot be run on this machine (no JDK on `PATH`), so its half of §4's table rests on
the CI run id above and on nothing local.

**2026-12-24, gauntlet loop, items `vectors-expect-keys`, `vectors-effects-order` and
`vectors-invariants`, Kotlin half.** §3.1–§3.3 described gaps on both ports; they now describe Swift's.

- **§3.2 said both ports emit eleven effects, `reserveSpace` among them.** Neither emits it. Read from
  both `UploadStateMachine` files.
- **§3.3 listed I9 as merely untested.** On Android nothing coalesced progress at all, though a comment
  said something downstream did. `CoalescingEmitter` now does. What Swift does was not checked.
- Six mutations of the machine and fixture, and five of the invariants, were each driven red first.

**What this pass did not check:** §2's field table, §4, and anything about Swift beyond reading its
state machine and test file. The fixture's new keys are ones Swift ignores.
