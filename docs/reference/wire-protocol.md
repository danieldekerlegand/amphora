# Wire protocol

> **Status:** Draft · **Updated:** 2026-09-03 · **Owner:** Daniel DeKerlegand

Two dialects, one transport interface. They are **not** cosmetic variants of each other — header
names, content types, and expiry semantics all differ — so the seam is explicit rather than a set
of conditionals sprinkled through the transport.

| | **tus 1.0** — Swift `Tus10Dialect`, Kotlin `WireDialect.Tus10` | **RUFH** (draft-11) — Swift `RufhDialect`, Kotlin `WireDialect.Rufh` |
|---|---|---|
| Version header | `Tus-Resumable: 1.0.0` on every request/response | `Upload-Draft-Interop-Version: <n>` |
| Create | `POST` + `Upload-Length`, `Upload-Metadata` | `POST` + `Upload-Complete: ?1`, `Upload-Length` |
| Create response | `201 Created` + `Location` | `104 Upload Resumption Supported` + `Location` |
| Offset query | `HEAD` → `200`/`204` + `Upload-Offset` | `HEAD` → `204` + `Upload-Offset`, `Upload-Complete` |
| Append | `PATCH` + `Upload-Offset` | `PATCH` + `Upload-Offset`, `Upload-Complete` |
| Append content type | `application/offset+octet-stream` | `application/partial-upload` |
| Append response | `204` + `Upload-Offset` | `204` + `Upload-Complete` |
| Offset mismatch | `409 Conflict` | `409 Conflict` |
| Expiry | `Upload-Expires` (RFC 9110 date) | `Upload-Limit: max-age=<seconds>` |
| Server limits | — | `Upload-Limit: max-size, min-size, max-append-size, min-append-size, max-age` |
| Terminate | `DELETE` + `Content-Length: 0` → `204` | `DELETE` → `204` |

Both: a terminated or expired upload URL answers `404` or `410` thereafter, which the state
machine reads as `.expired`.

## `Upload-Metadata` encoding (tus 1.0 only)

Comma-separated pairs; key and value separated by a **space**; the value base64-encoded:

```
Upload-Metadata: filename d29ybGRfZG9taW5hdGlvbl9wbGFuLnBkZg==, filetype dmlkZW8vbXA0
```

Keys must not contain spaces or commas. `filetype` is the job's `contentType`, under the name tusd looks for when it
serves the file; a host that puts its own `filetype` in the metadata overrides it. RUFH has no metadata header — carry it in ordinary
request headers (iOS 17+ sends `contentType` as `Content-Type` and `metadata["filename"]` as
`Content-Disposition`; tusd stores both, and **other metadata keys are not sent**) or in the creation URL, which is why `endpoint` is per-job rather than global.

## `Location` may be relative

tus explicitly permits it, and tusd behind a reverse proxy commonly returns one. Resolving it
against the creation endpoint is mandatory — storing a relative URL as `uploadUrl` produces a job
that can never be resumed *or* terminated after restart, since nothing else on the device records
the base. This is the single most common tus client bug.

## The iOS interop-version hazard

`URLSession`'s native resumable upload (iOS 17+) implements whichever draft revision Apple
shipped. tusd implements whichever revision it was built against. The draft carries an
`Upload-Draft-Interop-Version` precisely because these drift, and **when they do not match, the
upload does not fail — it silently proceeds as an ordinary non-resumable upload.**

That degradation is invisible unless you look for it: transfers work fine until the first
interruption, then restart from zero.

The sign of agreement is the `104` informational response. `BackgroundSessionManager` takes the upload's
URL from it, which is how a job reaches `UPLOADING` while its bytes are moving. Without a `104` the
upload still runs and the URL is read from the final answer, but an interruption starts it over: the job
stays in `CREATING` the whole time. **Verify the version pair against your deployed tusd before
shipping.** tusd speaks the draft only with `-enable-experimental-protocol`.

`URLSession` was measured to send revision `6` (ios-background-transfer.md §3). Our own requests about
such an upload, `HEAD`, `DELETE` and a streamed `PATCH`, state the same, in `TusProtocol.interopVersion`
(Swift). `TusTransport.INTEROP_VERSION` (Kotlin) still says `8`; Android speaks tus 1.0 by default, and
that dialect has not been put on a wire. A server that answers `412` ends the job in
`FAILED(PROTOCOL_VERSION)`, never a silent fallback. See [state-machine.md §3](state-machine.md).

---

## Corrections

**2026-12-25, `fix-content-type-not-sent`.** The `Upload-Metadata` example carried `contentType`. Neither port sent
that or anything like it below iOS 17: `contentType` was a required field that went nowhere. Both now send it as
`filetype`, which is where tusd 2.8.0 keeps the type of a draft upload too. Read: tusd's `unrouted_handler.go`, and
what each port's fake server received. **What this pass did not check:** any other row of this document.

**2026-09-03, tasklist `901-docs-tell-the-truth`.** The dialect table was checked header by header
against `ios/Sources/Amphora/Transport/WireDialect.swift` and
`android/src/main/kotlin/dev/amphora/transport/WireDialect.kt`, and it holds — including the two
details most likely to be wrong from memory, `application/partial-upload` as the RUFH append
content type and `Upload-Complete` (not `Upload-Incomplete`) as the RUFH completeness header. Two
other documents were carrying `Upload-Incomplete` and have been corrected against this one.

One correction here: **the table named the dialects `Tus10` and `Rufh`, which is the Kotlin
spelling only.** Swift's types are `Tus10Dialect` and `RufhDialect`. A reader grepping the Swift
sources for `Rufh` would have found the type, but one grepping for `` `Rufh` `` as written would
have concluded the ports disagreed. Both spellings are now given.

**2026-12-25, `fix-ios-native-wire`.** The interop section said the pin is `8` on both ports and that a job
without a `104` is marked `nativeResumeUnavailable`. tusd v2.4.0 and v2.10.4 refuse `8`, and nothing ever
set or read that mark. Read from tusd v2.10.4's answers and from `BackgroundSessionManager`. The dialect
table was not re-read, and Kotlin's `Rufh` was not exercised.
