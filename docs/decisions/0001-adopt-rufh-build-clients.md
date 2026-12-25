# ADR-0001: Adopt the resumable-upload protocol, build the clients

> **Status:** Accepted · **Updated:** 2026-12-25 · **Owner:** Daniel DeKerlegand

The decision was made on or before the first commit (`bb9f613`, 2026-08-20), whose README already states it.
This record was written afterwards, from that README, [`ROADMAP.md` §3](../../ROADMAP.md#3-non-goals), the
reference documents linked below and the code.

## Context

Uploads of very large files corrupted under AWS `TransferUtility`: it copied each chunk to a temporary file,
and iOS reclaimed the app's cache in the middle of a transfer. Replacing it meant choosing what to take off
the shelf. The first README gives what existed, and [Wire protocol](../reference/wire-protocol.md) of the same
day adds tus 1.0:

| Layer | What existed | Verdict |
| --- | --- | --- |
| Protocol and server | the IETF resumable-upload draft, tus 1.0, tusd v2 on S3 | adopted |
| Web | `tus-js-client`, Uppy | solved |
| iOS | `URLSession` resumable uploads on iOS 17+, TUSKit below | mostly solved |
| Android | a Java client, v0.1.12, with no background layer | weak |
| React Native | one tus binding, no commits since 2023, about 78 npm downloads a month | empty |
| Awareness of free storage | nothing, in any client library | missing |

## Decision

Adopt the protocol and the server as they are, and build only the clients: one state machine ported to Swift
and Kotlin, a durable registry with a launch reconciler, a storage governor, an Android background layer, and a
React Native module that only controls them.

This repository does not fork or extend the protocol, does not vendor a client, and ships no web transfer code.

## Alternatives

No record shows these being weighed at the time. The facts are from the sources above; setting them against the
decision was done for this document. Only writing a protocol is ruled out by the roadmap's non-goals, and only
transfer in JavaScript by the first README.

- **Keep an S3 SDK and work around it.** The staging that caused the corruption is part of how it worked, and
  it knows nothing of free storage.
- **Write a protocol.** It would need a server as well as clients, and every existing one would be of no use.
- **Wrap the existing clients.** Workable on the web and on iOS. On Android it leaves the background layer to
  be written anyway, and nothing holds the platforms to one behaviour.
- **Put the transfer in JavaScript.** It does not run while the app is suspended, which is when these uploads
  must go on.

## Consequences

- Two wire dialects, not one: tus 1.0, which released tusd versions speak by default, and the IETF draft,
  which `URLSession` speaks. See [Wire protocol](../reference/wire-protocol.md).
- The draft moves. Where the client's and the server's revisions differ, an upload may proceed without being
  resumable and say nothing. This repository pins the tusd it tests with, but iOS decides which revision
  `URLSession` speaks, so an iOS update can break resumption. CI would notice only for the version its runner has.
  Each host has to check its own pair.
- Two ports can drift, which the shared [conformance vectors](../reference/conformance-vectors.md) exist to
  catch.
- "TUSKit below iOS 17" became this repository's own `TUSKitTransport`, which does not depend on TUSKit.
  Whether to keep supporting those versions is ADR-0002, still open.
- With no protocol of its own there is nothing to grant a patent over, which is part of why the licence is
  [MIT](../reference/licensing.md).

**Not checked for this record:** the state of the other libraries today. The versions and download figures are
the first README's.
