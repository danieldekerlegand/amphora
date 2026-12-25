# Real tusd integration

> **Status:** Live · **Updated:** 2026-12-24 · **Owner:** Daniel DeKerlegand

The wire layers are exercised against the pinned server and an S3-compatible backend by
[`integration/tusd/run.sh`](../../integration/tusd/run.sh). The environment uses tusd v2.10.4 with `-enable-experimental-protocol`,
versitygw v1.12.0 as the S3 backend, and fixed credentials that are local to the disposable Compose stack.
No production credentials are needed.

## What the exit code means

The harness is three-valued, and the distinction is the point:

| Exit | Meaning |
| --- | --- |
| `0` | The run happened against a live daemon and it passed. |
| `1` | The run happened and it failed. |
| `77` | The run did **not** happen — no Docker here. Nothing was proven either way. |

A two-valued harness cannot tell "could not run" from "ran and passed", and tasklist `80` recorded
a live-run story as passing on a machine whose Docker daemon was never reachable. Never convert a
`77` into a pass. Where a skip must be red instead — CI, or any run whose purpose is to produce
evidence — set `AMPHORA_REQUIRE_DOCKER=1` and the same condition exits `1`.

## Image pins

Every image in [`docker-compose.yml`](../../integration/tusd/docker-compose.yml) is pinned by
**digest**, with the human-readable release in a comment beside it. The previous `RELEASE.*` tag
pins for MinIO were withdrawn from Docker Hub and the harness failed at `compose up` everywhere —
a tag is mutable inventory that a publisher can prune, while a digest is content-addressed and
cannot be repointed. To bump: pull the tag, read `docker image inspect --format '{{index .RepoDigests 0}}'`, and
update both the digest and the release comment together.

**The S3 server is versitygw, not MinIO — changed 2026-12-24.** MinIO's images can no longer be pulled
anonymously from either registry that carried them: quay.io answers `401` for `minio/minio` at the
digest that resolved in September (run `51554040103`, step `Start tusd + MinIO`), exactly as Docker
Hub began to on 2026-09-12. Moving to a third mirror would have bought another few months.
`versity/versitygw` is Apache-2.0, pulls anonymously from Docker Hub beside `tusproject/tusd`, and
stores an object as an ordinary file under a directory named for the bucket. That last property is
worth having on its own: "bytes at rest" is now `cat` on the file the server wrote, instead of a read
through the same server's own client.

**What happened to MinIO first, kept because it is a failure mode a pin cannot prevent.** On
2026-09-12 MinIO moved from Docker Hub to `quay.io`. Docker Hub had stopped serving
`minio/minio` to anonymous pulls: `registry-1.docker.io/v2/minio/minio/manifests/<ref>` answers
`401` for the pinned digest *and* for `latest`, so the repository is gated rather than the digest
having rotted (`tusproject/tusd` on the same registry still answers `200`). The `android` job failed
at `compose up` with `pull access denied for minio/minio, repository does not exist or may require
'docker login'` on run `34675398053`. quay.io serves the identical manifest list — its
`docker-content-digest` for `RELEASE.2025-09-07T16-13-09Z` is the same `sha256:14cea493…8936e` — so
only the host changed and the bytes are provably the ones that were there before. That is the second
distinct way a pin can stop resolving, after a withdrawn tag: the registry can withdraw *access*.
Nothing here detects either in advance; [`ROADMAP.md` phase 3](../../ROADMAP.md#phase-3--repair-and-then-gate-the-real-wire-environment)
carries that gap.

## Run it

Requirements: Docker with Compose v2, `curl`, Python 3, and `shasum`.

```sh
integration/tusd/run.sh
```

The script creates a deterministic 3 MiB source, then performs `POST` (create), `HEAD`, `PATCH`
(append), and `DELETE` (terminate). It checks the acknowledged `Upload-Offset`, rejects a request
with an unpinned `Tus-Resumable` value, and performs a second `HEAD` to prove termination returned
404 or 410. The Compose teardown removes the disposable S3 volume on exit.

## Verify process-death resume and bytes at rest

```sh
integration/tusd/resume.sh
```

This opt-in check kills a deliberately throttled PATCH process after tusd has acknowledged a
non-zero partial offset. A fresh process performs `HEAD`, resumes from that server offset, and then
reads the object file out of the S3 server's store to compare SHA-256 with the deterministic source. (tusd's S3
upload id is `<object-key>+<s3-multipart-upload-id>`; only the part before the `+` names the object.) The per-port equivalents are below. The script requires the same Docker/Compose, `curl`, Python 3, and `shasum` prerequisites, and
follows the same exit-code contract.

## Put the ports on the wire

`run.sh` and `resume.sh` drive the **server** with curl. They say nothing about whether the Swift
and Kotlin ports work, which is a different claim and the one that matters. Each port has its own
harness.

### Swift — `integration/tusd/swift-wire.sh`

```sh
integration/tusd/swift-wire.sh
```

It uploads 8 MiB in two halves across a **real process death**. The first process sends a 5.25 MiB
prefix — deliberately over the 5 MiB S3 multipart minimum, so tusd has flushed a genuine part to
S3 — and then calls `kill(getpid(), SIGKILL)` on itself. The driver asserts on **exit status
137**, because a signal death and an `exit(1)` must not be confusable. A second process, handed
nothing but the upload URL on its command line, recovers the offset with `HEAD` and finishes. The
object is then read back out of the S3 store and its SHA-256 compared with the source.

This replaced a harness that "simulated process death" by allocating a second `ControlPlaneClient`
in the same process. That demonstrates an object with no cached offset; it does not demonstrate
that the *process* can die, which is the product thesis.

Observed on 2026-08-27 against Docker server 29.3.1, when the S3 backend was still MinIO (the script
now prints `S3` there, and has **not** been re-run against versitygw — that needs a Mac with Docker):

```
sent 5505024 bytes, tusd acked offset 5505024; now killing pid 6691 with SIGKILL
sender died: exit status 137 (SIGKILL)
resumed from server offset 5505024 and completed at 8388608 of 8388608
bytes at rest in MinIO match the source: sha256 bdf23837181f5808331800c1ae2b4f7d7a839536b10d58491471c50dde23833a
unpinned Tus-Resumable rejected with HTTP 412
terminated; HEAD now returns HTTP 404
peak extra disk during transfer: 4 KiB (baseline 8192 KiB, peak 8196 KiB) for a 8192 KiB upload
```

The individual phases can also be driven by hand against a stack you already have up:

```sh
url=$(swift run --package-path ios AmphoraTusdIntegration create http://127.0.0.1:8080/files/ 8388608)
swift run --package-path ios AmphoraTusdIntegration resume "$url" /path/to/source.bin
```

Running the binary with no arguments and `TUSD_ENDPOINT` set performs the old single-process
smoke test. That is a smoke test, not evidence of resume across process death — only the driver
above is that.

### Kotlin — `dev.amphora.TusdIntegrationTest`

```sh
TUSD_ENDPOINT=http://127.0.0.1:8080/files/ \
AMPHORA_REQUIRE_DOCKER=1 \
  ./gradlew :android:testDebugUnitTest --tests 'dev.amphora.TusdIntegrationTest'
```

The interruption here is an aborted request rather than a killed process: the second `PATCH` is cut
off from inside `RangeRequestBody` via the production `SliceDeadlineReached` path — the one
Android 15's foreground-service budget actually triggers — which kills the connection mid-body with
a full `Content-Length` still outstanding. A brand-new `OkHttpClient` then re-establishes the offset
with `HEAD` and completes the upload, and the stored object is downloaded back from tusd and
checksummed.

Without `TUSD_ENDPOINT` the test skips and says so. With `AMPHORA_REQUIRE_DOCKER=1` a skip becomes
a failure — same contract as the shell harnesses, for the same reason.

## Where each of these runs

| Harness | Runs in CI? | Why |
| --- | --- | --- |
| `run.sh`, `resume.sh` | No | GitHub's `macos-*` runners have no Docker daemon, and the Swift toolchain is only on the macOS runner. Run them locally. |
| `native-wire.sh` | Yes — the `ios` job | The iOS 17+ path: the production engine and transport, paused and resumed, then killed and relaunched, against a pinned tusd release binary; then the path below iOS 17, killed and relaunched the same way. Only macOS has the `URLSession` it needs; elsewhere it exits `77`. An ordinary session, not a background one. |
| `swift-wire.sh` | Yes — the `ios` job, called by `native-wire.sh` | Against that same tusd, so with a disk and not S3 behind it. With S3 it needs Docker, and runs locally. It exercises the protocol client one request at a time; the engine is the previous row's. |
| `TusdIntegrationTest` | Yes — the `android` job | `ubuntu-latest` has Docker, and no JDK exists on the machines these stories are written on, so CI is the only place the Kotlin port can be put on a socket at all. |

The `android` job stands the Compose stack up, runs the test with `AMPHORA_REQUIRE_DOCKER=1`, and
prints `android/build/reports/tusd-real-wire.txt` — the line the test writes recording how many
bytes moved, from which resumed offset, and how much disk it cost.

## The storage claim is measured, not asserted

Invariant I6 says the transports never stage a chunk file: the remainder is streamed from the
original source, so peak extra storage is about zero. Both harnesses **sample** that rather than
reasoning about it. `swift-wire.sh` redirects `TMPDIR` into a scratch tree and polls `du -sk` every
50 ms for the length of the transfer; the Kotlin test gets a per-run `java.io.tmpdir` (set in
`android/build.gradle.kts`) and samples it every 25 ms. Both take a baseline with the source
already in place and fail if the peak exceeds it by more than 256 KiB.

For scale: a transport that staged only the remainder would need about 2.75 MiB of the 8 MiB
transfer; one that staged the whole file, 8 MiB. The Swift run above measured **4 KiB**.

Both clients use the tus 1.0 dialect expected by tusd v2 and the shared pinned version `1.0.0`. The
RUFH interop pin used by the native iOS path remains separately pinned to `8` in
`TusProtocol`/`TusTransport`; a server returning an unsupported version is a protocol error, never
an implicit fallback.

## Corrections

**2026-12-25, lane `amphora-main`.** § Where each of these runs said that `swift-wire.sh` does not run in CI. Since then
`native-wire.sh` calls it, with a disk behind tusd. What was read to tell them apart: the two scripts. **What this pass did not
check:** the other rows, and the rest of this document.

**2026-12-24, `fix-wire-harness-image`.** § Image pins said MinIO is pulled from `quay.io` at a digest
that resolves. The tree now pins `versity/versitygw`. What was read to tell them apart: run
`51554040103`'s `android` log, `unexpected status from HEAD request to https://quay.io/v2/minio/minio/manifests/sha256:14cea493…8936e: 401 Unauthorized`.
Observed on the replacement, on Docker 29.10.2: `run.sh` exit 0; `resume.sh` exit 0, killed at offset
131072 and completed at 3145728 with the checksum matching; `TusdIntegrationTest` 8 MiB resumed from
6553600 with 0 KiB extra disk. **What this pass did not check:** `swift-wire.sh`, which was edited to
match and has not been run since. It needs a Mac.

**2026-09-12, tasklist `140-ci-green-at-the-root`.** § Image pins said the MinIO images are pinned
by digest and implied that a digest pin resolves; it did not, and the harness could not start in CI.
What the document said: the withdrawn `RELEASE.*` tags were the failure mode a digest pin removes.
What the tree says: `integration/tusd/docker-compose.yml` now pins `quay.io/minio/minio@sha256:14cea493…8936e`.
What was read to tell them apart: the Docker Hub registry API answered `401` for that digest and for
`latest` on `minio/minio` while answering `200` for `tusproject/tusd`, and quay.io returned the same
`docker-content-digest` for the same release tag — so the gate is on the repository, not the digest.
**What this pass did not check:** whether any *other* pinned digest in this tree still resolves, and
nothing in the repository detects the next withdrawal ahead of a red run — [`ROADMAP.md` phase 3](../../ROADMAP.md#phase-3--repair-and-then-gate-the-real-wire-environment)
still carries that as open.
