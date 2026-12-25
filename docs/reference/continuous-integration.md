# Continuous integration

> **Status:** Live · **Updated:** 2026-12-24 · **Owner:** Amphora

Until 2026-08-26 this repository had **no git remote**. `.github/workflows/ci.yml` had existed
for weeks and had never executed on any machine, which made every Android claim in this
repository *unfalsifiable* rather than false: the Kotlin port had never been compiled by
anything, and the Kotlin half of the conformance vectors had never been run. This document
records the decisions that ended that, so they are not quietly undone.

## Remote

`origin` → <https://github.com/danieldekerlegand/amphora>

## Visibility: public, deliberately

GitHub Actions minutes are **free for public repositories and billed for private ones**. This
account's private-repository Actions are currently blocked outright:

> The job was not started because recent account payments have failed or your spending limit
> needs to be increased.

A private `amphora` would therefore have produced a workflow that *cannot start* — the same
un-runnable gate this work exists to remove, with a green-looking configuration in front of it.
The repository is public so that CI can actually run.

What was checked before publishing: the tree carries no credentials. The only secret-shaped
strings are the placeholder S3/tusd credentials in `integration/tusd/docker-compose.yml`,
which exist solely to bring up a throwaway local container.

**If this repository is ever made private, CI stops being a gate** until billing is confirmed
working — a private run that never starts reports no failure, and "no failure" is not a pass.
Say so out loud at that point rather than leaving the workflow file to imply coverage.

## Trigger: `push` on `main` and `chief/**`

Work is not delivered here by pull request. Chief merges a finished tasklist branch into `main`
locally with `--no-ff` and pushes `main`; no PR is ever opened. A `pull_request`-only trigger
would consequently never fire — the failure mode observed in the sibling repository `vita`,
whose workflow went its whole life without a single run.

So the trigger is:

| Event | Why |
|---|---|
| `push` to `main` | The path every merged tasklist actually takes. |
| `push` to `chief/**` | Builds a tasklist branch *before* it is merged, not only after. |
| `pull_request` | Retained for humans who do open one. Not the primary path. |
| `workflow_dispatch` | Forces a run without inventing a commit. |

The reasoning is repeated as a comment at the top of `.github/workflows/ci.yml`, because that is
where a future reader will meet it and be tempted to "tidy" it back.

## Reading a run

```sh
gh run list --limit 5
gh run view <run-id>
```

A run's **conclusion** is the claim. "CI is wired" is not evidence; a run id and its conclusion
are. Related: [Environmental claim evidence](environment-evidence.md).

## The conformance vectors run on both ports

`Tests/Conformance/vectors.json` (76 transition, 3 transport and 3 staging vectors, `schemaVersion` 3)
exists for exactly one reason: to
stop the Swift and Kotlin state machines drifting apart. A vector suite that runs on one platform
cannot do that — it provides assurance without verification, which is worse than an acknowledged
gap. Both ports therefore run in CI, against that one file:

| Job | Step | What runs the vectors |
|---|---|---|
| `ios` | `swift run --package-path ios AmphoraPathTests` | `UploadPathTests.conformanceVectors()` + `i6NoChunkTempFileVectors()` |
| `ios` | `Tests/Conformance/drift-control.sh --port swift` | The negative control — a divergence that must go red |
| `android` | `./gradlew --no-daemon :android:testDebugUnitTest` | `ConformanceVectorsTest.sharedVectorsMatchAndroidPort` + `sharedI6VectorsHoldForTheAndroidTransport` |
| `android` | `Tests/Conformance/drift-control.sh --port kotlin` | The same negative control, Kotlin side |
| `conformance-fixture` | `Tests/Conformance/check-single-fixture.sh` | Nothing — it gates the *one file* invariant |

What the vectors do and do **not** prove is written down in
[Conformance vectors](conformance-vectors.md) — the fields the fixture states but neither port
reads, the invariants with no vector at all, and the layers out of scope entirely.

Neither port reaches the fixture by a working-directory-relative path. Swift walks up from
`#filePath`; Kotlin uses the `amphora.repoRoot` system property `android/build.gradle.kts` injects,
falling back to walking up from `user.dir`. A fixture the runner cannot find used to crash with
`NSCocoaErrorDomain 260`, which reads as a broken machine rather than as a red test; both ports now
fail with the list of paths they searched.

### Ran-zero-vectors is a failure

`BUILD SUCCESSFUL` on a task that executed nothing looks exactly like one that executed forty, so
neither port is allowed to discover its own scope. Each asserts, independently of the fixture:

- `schemaVersion == 2`;
- exactly **76** vectors, checked *before* the first reduction, so a truncated file fails as
  "expected 76 vectors, got 18" rather than as whichever unrelated assertion those 18 trip over;
- exactly **1** non-reducing vector (`row-01-enqueue` — `Enqueue` creates a job rather than
  reducing one) and therefore exactly **75** rows actually put through `reduce`. Without this last
  pair a fixture whose rows had all degenerated to `Enqueue` would skip all forty, exercise
  nothing, and still report green.

- exactly **3** `transportInvariants.i6NoChunkTempFiles` rows, and 3 of them actually executed.

Those numbers live in the tests, not in the fixture, so a fixture rewritten by a generator
cannot rewrite its own expectations alongside it. Adding a vector means touching both ports; that
friction is the point.

### One file, no per-platform copy

The whole mechanism depends on both ports reading the same bytes. A second copy — a snapshot under
`android/src/test/resources/`, a renamed `conformance-snapshot.json` beside the Swift target —
keeps both suites green while they describe two different state machines, which is precisely the
drift the fixture was written to catch, made invisible.

`Tests/Conformance/check-single-fixture.sh` is that invariant as a gate rather than a comment. It
reads the git index (no toolchain, no build) and fails on three things: a second tracked file named
`vectors.json`; any other tracked `*.json` containing the vector id `row-01-enqueue`, which catches
a copy that was renamed on the way in; and either port no longer naming
`Tests/Conformance/vectors.json`, which catches a port quietly repointed at its own fixture without
deleting anything.

### Drift is proven to be caught, not assumed to be

Both suites green proves the two ports **agree**. It does not prove the suite would **notice** if
they stopped, and a drift detector nobody has watched detect drift is indistinguishable from one
that cannot — this repository shipped exactly that for months, forty vectors that ran on Swift
only.

`Tests/Conformance/drift-control.sh` is the counterfactual, committed as a script rather than
performed once and written up in prose. It puts a deliberate divergence into ONE port, runs that
port's vectors, and requires them to go red naming the vector that caught it — twice per port, once
for the transition table and once for I6, the no-chunk-temp-files commitment that no transition
vector would notice being violated. Mutations are restored byte for byte on every exit path, and a
mutation whose anchor has gone missing fails the run instead of passing vacuously. Full table of
controls: [Conformance vectors §4](conformance-vectors.md#4-the-negative-control).

The Kotlin half only ever runs here. No JDK exists on the machines these stories are written on, so
CI is the only place the Kotlin vectors have been driven red.

## A skipped check is not a passing check

The same rule applied to the story record — and what it cost when it was broken — is
[The verification record](verification-record.md).

`.chief/verify.sh` reports **three** outcomes, not two:

| Outcome | Meaning |
|---|---|
| `PASS` | The check ran and succeeded. |
| `FAIL` | The check ran and did not. |
| `SKIPPED` | The check **never ran**. The target is *unverified* — this is not a pass. |

Every skipped check is also **named** in the run summary, under
`verify: SKIPPED checks — these did NOT run and are UNVERIFIED:`, and a run with any skip in it
ends with `nothing failed, but N check(s) never ran. This is NOT a full pass.` rather than the
`every check ran and passed` line, which only a fully-executed run can print. A count on its own
is not enough: "3 skipped" does not tell you that the *Android* build is the one nobody compiled.

### The two environments disagree, deliberately

This is the one place local and CI must not share a policy.

- **Local (default).** A developer machine legitimately lacks toolchains — Swift needs macOS, the
  Android build needs a JDK *and* the Android SDK, and neither is worth installing to change a
  README. A missing toolchain is a fact about the machine, not a defect in the branch: report
  `SKIPPED`, name it, exit `0`.
- **CI (strict).** The workflow installs every toolchain before any gate runs. A check that skips
  *there* means an install step silently broke, and a gate that cannot run is worth less than no
  gate at all, because it reports success. So in strict mode **a skip is a failure** and the run
  goes red.

Strict mode is selected automatically by `CI=true`, which GitHub Actions sets. `AMPHORA_VERIFY_STRICT=1`
or `=0` overrides it in either direction.

```sh
.chief/verify.sh                       # local: skips are reported and tolerated
CI=true .chief/verify.sh               # strict: skips are failures
AMPHORA_VERIFY_STRICT=1 .chief/verify.sh
```

### The counterfactual is a test, not a claim

`.chief/tests/verify-skip-policy.sh` runs the real `verify.sh` with an **emptied `PATH`**, so every
toolchain it probes for is genuinely absent — the "Android toolchain removed" condition, plus the
other two for free, at no build cost because nothing can run. It then asserts that:

1. locally the Gradle check reports `SKIPPED Gradle build: no JDK on PATH`, never `PASS`, the run
   exits `0`, and the summary names all four skipped checks;
2. under `CI=true` the same condition produces `FAIL Gradle build: SKIPPED (no JDK on PATH)` and a
   non-zero exit, with no bare `SKIPPED` line anywhere;
3. `AMPHORA_VERIFY_STRICT` overrides the environment in both directions.

The `verify-policy` job in `.github/workflows/ci.yml` runs it on every push, so the distinction
cannot be re-flattened without turning CI red.

### Known divergence: `verify.sh` is not identical to CI

The flag gap is closed — `verify.sh` and CI now build Swift with the same `-Xswiftc -warnings-as-errors`.
Two gaps remain, and both are recorded rather than papered over: the two environments run different
Swift compilers, and they run different Gradle tasks.

- **The Swift error count is zero, first observed 2026-09-12 on run `34675666580`, attempts 1 and 2.**
  **This table is the single home for that count** — anywhere else that needs it links here, because
  it changes as errors appear and are fixed.

  | Where | Error |
  |---|---|
  | — | none |

  Two errors used to live here and had been red on every run in this job's life: `NetworkGovernor.swift:23`
  (reference to captured `var 'self'` in concurrently-executing code) and `TUSKitTransport.swift:27`
  (stored property `session` of a `Sendable`-conforming struct has non-`Sendable` type
  `BackgroundSessionManager`). Both had one root — `BackgroundSessionManager` had mutable state and no
  concurrency model — and both went away when tasklist `140` gave it one: the two mutable fields are
  guarded by a single `NSLock`, the session is built eagerly in `init`, and the class is
  `@unchecked Sendable` with a per-property table as the justification. The third complaint, against
  `NativeResumableTransport`, had been retired earlier by the I6 seam's `BackgroundUploadStarter`
  wrapper; that wrapper is now **deleted**, because `BackgroundUploadStarting` refines `Sendable` and
  both conformers meet it without an escape hatch.

  **The flag gap is closed; the toolchain gap is not, and cannot be.** `verify.sh` now builds with
  `-Xswiftc -warnings-as-errors` too, so the two commands match. The compilers still do not:
  run `34675666580`'s `ios` job printed `Apple Swift version 5.10 (swiftlang-5.10.0.13 clang-1500.3.9.4)`
  and `Xcode 15.4`, while the machine this work was authored on runs Swift 6.3.3 and Xcode 26.6. Those
  two disagree about concurrency diagnostics in **both** directions — the newer one was silent on the
  errors above, and a local `-Xswiftc -strict-concurrency=complete` build surfaced a mutability error
  on `BackgroundSessionManager.swift:29` that CI never mentioned. A green local build is evidence, not
  the gate. (`-strict-concurrency=complete` is deliberately **not** in CI: it is clean on one toolchain
  only, and adding an unverifiable flag to a job that just went green is how it goes red again.)

  Because the job now compiles, it reaches its later steps for the first time: attempt 1 printed
  `Amphora path tests: 46 passed (4 upload-path cases, 39 state-machine vectors, 3 I6 transport vectors)`
  and `drift-control: 2 control(s) ran, 0 skipped, 0 failure(s)`.
- `verify.sh` runs `./gradlew build`; CI runs `:android:assemble`, `:android:lintDebug` and
  `:android:testDebugUnitTest`. The lint step is new on 2026-12-24. Until then the two differed by
  exactly the check that was red: `./gradlew build` had never been run anywhere, and its lint half
  reported four errors that compile, pass every JVM test and crash on a device.

A green `verify.sh` therefore does not predict a green run. Check `gh run list` before believing a
branch is clean.

## The React Native module runs on both platforms

| Job | What it does |
|---|---|
| `react-native-android` | Builds `packages/react-native/example` against `:amphora` from source, runs the module's tests, then has the app upload 60 MiB from JavaScript to a pinned tusd on an emulator |
| `react-native-ios` | The same on a simulator. The build alone takes about half an hour |

Both compare the bytes tusd stored with the source, and both then photograph each screen in light and dark. The pictures
are artifacts. Dispatched with `shots-in-log`, a run also prints them in its log in base64, for a reader whose network
does not reach the artifact host; `macos-runner` picks another Mac when the default one is not to be had.

The Android test steps end after twelve minutes, and after eight print the stack of every thread, because a test JVM that
hung once held the job for forty minutes and said nothing.

`pins.yml` is a workflow of its own: every Monday, and on a pull request that touches `integration/tusd`, it asks the registry
for each pinned image, then checks that it would notice one that is gone. Scheduled runs only happen on the default branch.

---

## Corrections

**2026-12-25, lane `amphora-main`.** The two React Native device jobs, the watchdog and `pins.yml` were not described here.
Read to write it: `ci.yml`, `pins.yml` and the logs of run `51763372201`. **What this pass did not check:** the rest of this
document.

**2026-12-24, lane `amphora-main`.** `main` was red again and nothing in the tree had changed: three
things this workflow borrows from other people were withdrawn.

| What | Said by | Fix |
|---|---|---|
| Google stopped serving the SDK package `tools`, which `setup-android@v3` installs by default | run `51552963176`, `android`: `Failed to find package 'tools'` | `setup-android@v4`, with the package list owned by one step |
| GitHub withdrew the `macos-14` runner | same run, `ios` annotation: `The configuration 'macos-14-arm64-us-default' is not supported`. The job was cancelled before its first step | `macos-15` |
| quay.io stopped serving `minio/minio` anonymously | run `51554040103`, `android` | versitygw; see [the tusd guide](../guides/tusd-integration.md#image-pins) |

The `ios` job's compiler changed with its runner: run `51554040103` printed `Apple Swift version
6.1.2` and `Xcode 16.4`, where the text above quotes 5.10 and 15.4 from run `34675666580`. Those
quotes are of that run's log and stand. **What this pass did not check:** whether the newer CI compiler
still disagrees with a local 6.3 toolchain in both directions; no Swift toolchain was available.

**2026-09-12, tasklist `140-ci-green-at-the-root`.** § Known divergence was wrong in the only way
that mattered: it listed two Swift-concurrency errors as current and said the `ios` job never reaches
`swift run` or the Swift drift control.

- **What the document said:** two errors remain, at `NetworkGovernor.swift:23` and
  `TUSKitTransport.swift:27`, and "nothing in this repository owns either"; `NativeResumableTransport`
  stores a `BackgroundUploadStarter` wrapper.
- **What the tree says:** `BackgroundSessionManager` carries a written concurrency model with one
  `NSLock` over its two mutable fields; `BackgroundUploadStarter` no longer exists (`BackgroundUploadStarting`
  refines `Sendable`); `.chief/verify.sh` passes `-Xswiftc -warnings-as-errors`.
- **What was read to tell them apart:** run `34675666580` on `chief/140-ci-green-at-the-root`, attempts
  1 and 2, both with all five jobs `success`; the `ios` job log's `46 passed` and
  `2 control(s) ran, 0 skipped, 0 failure(s)` lines, neither of which had ever appeared in CI before.

**What this pass did not check:** that the same is true on `main`. Both attempts are on a tasklist
branch, and [`ROADMAP.md` phase 1](../../ROADMAP.md#phase-1--make-the-gate-total) does not close until a
`main` run says it. It also did not re-audit the second divergence bullet (`./gradlew build` versus
`:android:assemble` + `:android:testDebugUnitTest`), which is unchanged and still real.

**2026-09-03, tasklist `901-docs-tell-the-truth`.** Nothing in this document was found wrong. It
was read against `.github/workflows/ci.yml` and `.chief/verify.sh` — the five job names, the four
triggers, the five rows of the vectors table, the three assertions of `verify-skip-policy.sh`, and
both halves of the known-divergence list all hold.

Two notes rather than corrections:

- **The two Swift-concurrency errors were re-observed**, not merely carried forward.
  `gh run view 33044503283 --log-failed` on 2026-09-03 prints exactly the two rows above, at
  `NetworkGovernor.swift:23:26` and `TUSKitTransport.swift:27:17`. The run is from 2026-08-27; no
  branch has been pushed since, so it remains the newest evidence there is.
- **[conformance-vectors.md](conformance-vectors.md) used to restate the count as "three" and was
  wrong.** It now links here instead of carrying its own copy. If these errors are fixed, this
  table is the only place that needs editing.
