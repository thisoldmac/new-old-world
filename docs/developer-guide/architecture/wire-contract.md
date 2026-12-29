---
page_id: dev-arch-wire-contract
title: Wire contract
description: Framing, connection lifecycle, operations, and change discipline for the shared protocol.
doc_type: reference
audience: developer
lifecycle: current
authority: [contract/asyncapi.yaml]
source_dependencies: [contract/asyncapi.yaml, now-host/Sources/Host/FrameCodec.swift, now-host/Sources/Host/ContractMessages.swift, now-guest-ppc/src/core/wire.c, now-guest-68k/src/core/wire68.c]
media_ids: []
last_verified: 2026-08-09
---

<!-- now-doc-provenance: generated reviewed=false -->

# Wire contract

`contract/asyncapi.yaml` is the normative source for messages, required fields, connection rules, and the command registry. [The generated page](../../generated/asyncapi.md) is a projection for reading; edit the YAML, not the projection.

## Connection sequence

```mermaid
sequenceDiagram
  participant G as Classic Mac guest
  participant H as macOS host
  G->>H: TCP connect
  G->>H: hello (identity, revision, capabilities)
  alt compatible revision
    H-->>G: hello.accept
    loop while connected
      G->>H: ping
      H-->>G: pong
      H->>G: request
      G-->>H: result or refusal
    end
    G-->>H: bye
  else incompatible revision
    H-->>G: hello.refuse
    H--xG: close
  end
```

Text equivalent: the guest dials, identifies itself and its contract revision, and waits for acceptance. Only then may either side exchange application messages. Heartbeats keep the session observable. A graceful side sends `bye`; incompatible revisions are refused before normal traffic.

## Frame and lane rules

An eight-byte header identifies channel, flags, transfer, and payload length. JSON control frames and raw bulk frames are multiplexed. Control words queue and retry; bulk data is recoverable and may be abandoned only at a frame boundary. One transfer owns the bulk lane at a time.

## File transfer

```mermaid
sequenceDiagram
  participant S as Sender
  participant R as Receiver
  S->>R: file.offer or file.request
  R-->>S: accept or refuse
  loop framed bulk data
    S->>R: bulk frame
    R-->>S: file.progress (advisory)
  end
  S->>R: file.end
  R-->>S: receiver result
```

Text equivalent: the initiator proposes one transfer, the receiver accepts or refuses, bulk frames follow, and only receiver-originated progress proves bytes arrived. Completion is receiver-owned; a sender's socket acceptance is not delivery evidence.

## Compatibility rule

Fields are additive unless a revision explicitly changes meaning. Unknown enum values are not consent. Every local `$ref` must resolve, every behavior change begins in the contract, and both receiving directions must retain the same meaning.

## Mirror invalidation

`mirror.invalidate` is an optional symmetric notification, not a command and
not authoritative state. It identifies one session and the newest known
overall and per-domain generations, with quality and loss information. The
receiver coalesces refresh work, repairs `gap` or `unknown` quality, and keeps
cadence polling as the fallback. A hint can make a read happen sooner; only a
coherent reread can publish the new state.

```mermaid
sequenceDiagram
  participant G as Guest state owner
  participant H as Host projection
  G->>H: mirror.invalidate (session, generations, quality)
  H->>H: coalesce and admit refresh
  H->>G: bounded scene and domain reads
  G-->>H: authoritative generation-tagged state
  H->>H: publish only a coherent current set
```

Text equivalent: the guest hints that one or more generations changed; the
host coalesces and schedules bounded reads, receives authoritative tagged
state, and publishes only when the generation set is coherent and current.

<!-- derived-doc v1
sources: contract/asyncapi.yaml now-host/Sources/Host/FrameCodec.swift now-host/Sources/Host/ContractMessages.swift now-guest-ppc/src/core/wire.c now-guest-68k/src/core/wire68.c scripts/docs-source-group tools/docs-gate
sources-sha1: f288d8555d464de5cc4a17f82c01de1438814985
derive contract-summary sha256=d225a7fbd24cc7c2ce4e50d2761375354ff2fd80f8c2c847966d53cdae998760 lines=6
    scripts/docs-source-group contract
rederived: pending
rederived: 2026-08-09T16:22:14-0400 9034e3eb sources, contract-summary 6->6
rederived: 2026-08-09T16:29:42-0400 9034e3eb sources
rederived: 2026-08-09T17:05:28-0400 446cf620 sources
rederived: 2026-08-09T17:08:04-0400 446cf620 sources
rederived: 2026-08-09T17:53:28-0400 ed9436c0 sources
rederived: 2026-08-09T18:53:51-0400 181db7a5 sources
rederived: 2026-08-09T18:56:22-0400 181db7a5 unchanged
rederived: 2026-08-09T19:21:55-0400 dc5bfcd2 sources
rederived: 2026-08-09T19:33:55-0400 c854246d sources
rederived: 2026-08-09T20:56:35-0400 9864da82 sources, contract-summary 6->6
rederived: 2026-08-09T21:05:27-0400 9864da82 sources
rederived: 2026-08-09T21:43:46-0400 2b3c2c0e sources
rederived: 2026-08-09T22:09:30-0400 d54812c2 sources
rederived: 2026-08-09T22:18:48-0400 e637efd3 sources
rederived: 2026-08-10T03:07:04-0400 9cbb4c28 sources, contract-summary 6->6
rederived: 2026-08-10T03:08:46-0400 9cbb4c28 unchanged
rederived: 2026-08-10T03:11:42-0400 9cbb4c28 sources
rederived: 2026-08-10T03:46:36-0400 68d74d72 sources
rederived: 2026-08-10T02:53:59-0400 62603174 sources, contract-summary 6->6
rederived: 2026-08-10T04:18:14-0400 423ef214 sources, contract-summary 6->6
rederived: 2026-08-10T04:49:22-0400 cd585106 sources
rederived: 2026-08-10T04:27:16-0400 886ee556 sources, contract-summary 6->6
rederived: 2026-08-10T04:38:54-0400 886ee556 unchanged
rederived: 2026-08-10T05:38:07-0400 a0ede9ec unchanged
rederived: 2026-08-10T13:37:38-0400 2f62ec11 sources, contract-summary 6->6
rederived: 2026-08-10T13:51:46-0400 f4a92045 sources
rederived: 2026-08-10T14:07:44-0400 b22898ee sources
rederived: 2026-08-10T13:10:56-0400 47bf54fb sources
rederived: 2026-08-10T13:36:45-0400 b15b4827 unchanged
rederived: 2026-08-10T14:49:44-0400 4ea2d97d unchanged
rederived: 2026-08-10T14:20:13-0400 9e432b8b sources
rederived: 2026-08-10T15:11:51-0400 eb9d991c unchanged
rederived: 2026-08-10T15:34:28-0400 72868e9e unchanged
rederived: 2026-08-10T15:52:47-0400 77329146 unchanged
rederived: 2026-08-10T16:52:02-0400 d77cc444 unchanged
rederived: 2026-08-10T20:03:21-0400 d3e26c39 sources
rederived: 2026-08-10T20:22:52-0400 818c1577 unchanged
rederived: 2026-08-10T21:35:35-0400 a79833e9 unchanged
rederived: 2026-08-10T22:32:23-0400 e9bf9632 unchanged
rederived: 2026-08-10T22:33:05-0400 e9bf9632 sources
rederived: 2026-08-10T22:47:48-0400 431e7308 unchanged
rederived: 2026-08-11T00:25:05-0400 bbab04b9 unchanged
rederived: 2026-08-11T00:33:21-0400 4b24cc1f unchanged
rederived: 2026-08-11T19:45:15-0400 065da692 sources
rederived: 2026-08-11T20:08:53-0400 852b41ae sources
rederived: 2026-08-11T20:43:59-0400 5c07bcd6 sources
rederived: 2026-08-11T20:54:11-0400 f9ceab81 sources
rederived: 2026-08-11T21:13:10-0400 098805ff sources
rederived: 2026-08-11T21:20:50-0400 15514cc9 unchanged
rederived: 2026-08-11T21:26:22-0400 7bfb617b unchanged
rederived: 2026-08-11T21:32:38-0400 57a081ab unchanged
rederived: 2026-08-11T21:39:37-0400 5a82bf82 unchanged
rederived: 2026-08-11T21:49:34-0400 7dc5b09d unchanged
rederived: 2026-08-11T21:54:55-0400 8c482312 unchanged
rederived: 2026-08-11T21:59:53-0400 562b4b50 unchanged
rederived: 2026-08-11T22:06:34-0400 65f52bf3 unchanged
rederived: 2026-08-11T22:10:48-0400 3df65dde unchanged
rederived: 2026-08-11T22:15:20-0400 68853632 unchanged
rederived: 2026-08-11T22:31:03-0400 a16b6a61 unchanged
rederived: 2026-08-11T22:41:39-0400 e1fc84c4 unchanged
rederived: 2026-08-11T22:47:33-0400 9776cf7a unchanged
rederived: 2026-08-11T23:12:01-0400 ddf740ce sources
rederived: 2026-08-11T23:31:21-0400 ad4d680 sources
rederived: 2026-08-11T23:37:11-0400 ad4d680 unchanged
rederived: 2026-08-12T13:02:41-0400 7cea759e sources, contract-summary 6->6
rederived: 2026-08-12T13:11:34-0400 7cea759e unchanged
rederived: 2026-08-12T13:12:13-0400 7cea759e unchanged
rederived: 2026-08-12T15:54:08-0400 939e43b7 sources
rederived: 2026-08-12T17:19:19-0400 338eca21 sources
rederived: 2026-08-12T18:34:28-0400 3688b9f6 unchanged
rederived: 2026-08-12T18:58:27-0400 3771e144 sources
rederived: 2026-08-12T19:15:23-0400 3771e144 unchanged
rederived: 2026-08-12T19:31:57-0400 3771e144 unchanged
rederived: 2026-08-12T20:08:32-0400 5a601a18 sources
rederived: 2026-08-12T20:15:21-0400 9e828cdc unchanged
rederived: 2026-08-12T20:34:41-0400 4d9ba67d sources
rederived: 2026-08-12T20:37:07-0400 633da491 sources, contract-summary 6->6
rederived: 2026-08-12T20:45:45-0400 a0878023 sources
rederived: 2026-08-12T22:18:36-0400 18d0d3c4 sources
rederived: 2026-08-12T23:59:06-0400 e5b16a71 sources
rederived: 2026-08-13T00:21:45-0400 e5b16a71 sources
rederived: 2026-08-13T00:58:12-0400 9f5139cf sources
rederived: 2026-08-13T01:23:45-0400 9f5139cf sources
rederived: 2026-08-13T01:47:12-0400 59852197 unchanged
rederived: 2026-08-13T02:45:48-0400 e504061c unchanged
rederived: 2026-08-13T04:30:00-0400 47f632b3 sources
rederived: 2026-08-13T13:50:55-0400 a9e64fa4 sources
rederived: 2026-08-13T14:32:32-0400 4da9c4a3 unchanged
rederived: 2026-08-13T15:15:22-0400 2ccde05b unchanged
rederived: 2026-08-13T17:36:05-0400 043777df sources
rederived: 2026-08-13T17:37:43-0400 043777df unchanged
rederived: 2026-08-13T18:23:46-0400 e6d7996d sources
rederived: 2026-08-13T19:30:44-0400 1d154b67 sources
rederived: 2026-08-13T21:59:04-0400 8433efda sources
rederived: 2026-08-13T23:16:01-0400 fc235d4e sources
rederived: 2026-08-14T00:51:50-0400 94f1c614 sources
rederived: 2026-08-14T00:55:47-0400 3bd83df2 sources
rederived: 2026-08-14T02:20:51-0400 81247e50 sources
rederived: 2026-08-14T03:25:52-0400 ee8ef8a4 sources
rederived: 2026-08-14T03:54:48-0400 d016e771 sources
rederived: 2026-08-14T03:57:09-0400 e122c6c3 unchanged
rederived: 2026-08-14T04:03:19-0400 908215de unchanged
rederived: 2026-08-14T04:36:35-0400 e66db808 unchanged
rederived: 2026-08-14T12:32:38-0400 7742eab5 sources
rederived: 2026-08-14T12:35:44-0400 49e6dd98 unchanged
rederived: 2026-08-14T12:44:43-0400 4d52ba1a sources
rederived: 2026-08-14T12:47:23-0400 804be291 sources
rederived: 2026-08-14T12:49:05-0400 655b2bf1 unchanged
rederived: 2026-08-14T13:16:43-0400 90cfd8fa sources
rederived: 2026-08-14T14:27:57-0400 6d037a57 sources
rederived: 2026-08-14T15:56:43-0400 835e6acf sources
rederived: 2026-08-14T16:58:27-0400 cf962dbb sources, contract-summary 6->6
rederived: 2026-08-14T17:12:28-0400 32ac9165 unchanged
rederived: 2026-08-14T17:36:04-0400 02e9de5e unchanged
rederived: 2026-08-14T18:14:39-0400 db6a7c6a unchanged
rederived: 2026-08-14T18:17:41-0400 d9ed70d2 unchanged
rederived: 2026-08-14T18:19:50-0400 60bb3427 sources, contract-summary 6->0, sources, contract-summary 6->0
rederived: 2026-08-14T18:20:41-0400 23dc0759 sources, sources, sources
rederived: 2026-08-14T18:22:07-0400 23dc0759 unchanged
rederived: 2026-08-14T18:23:11-0400 e2c66126 sources, sources, sources, sources
rederived: 2026-08-14T18:30:52-0400 b248c9a1 unchanged
rederived: 2026-08-14T18:31:12-0400 b248c9a1 unchanged
rederived: 2026-08-14T18:31:25-0400 b248c9a1 contract-summary 0->6
rederived: 2026-08-14T19:50:32-0400 d20eee81 sources
rederived: 2026-08-14T19:50:53-0400 d20eee81 unchanged
rederived: 2026-08-14T20:02:53-0400 068ca7fd sources
rederived: 2026-08-14T21:00:58-0400 ab304cb2 sources
rederived: 2026-08-14T21:15:09-0400 5316a23e unchanged
rederived: 2026-08-14T23:07:32-0400 9d85a31d unchanged
rederived: 2026-08-15T00:30:15-0400 f4dab407 unchanged
rederived: 2026-08-15T01:11:36-0400 c9a1a8a4 unchanged
rederived: 2026-08-15T03:16:30-0400 2c7ff2a1 sources, contract-summary 6->6
rederived: 2026-08-15T03:17:33-0400 2c7ff2a1 unchanged
rederived: 2026-08-15T03:18:50-0400 2c7ff2a1 unchanged
rederived: 2026-08-15T04:01:11-0400 b18a891c sources
rederived: 2026-08-15T12:33:03-0400 eadb1784 sources
rederived: 2026-08-15T13:22:25-0400 4e897bc6 unchanged
rederived: 2026-08-15T14:24:08-0400 599da71e sources, contract-summary 6->6
rederived: 2026-08-15T14:56:49-0400 4caf46ef sources
rederived: 2026-08-15T15:01:59-0400 a06d9396 unchanged
rederived: 2026-08-15T15:16:38-0400 cc0d429b sources
rederived: 2026-08-15T15:19:23-0400 658719b4 sources
rederived: 2026-08-15T15:25:07-0400 7949e13a sources
rederived: 2026-08-15T16:00:09-0400 69217d7a sources
rederived: 2026-08-15T16:06:09-0400 69217d7a unchanged
rederived: 2026-08-15T16:43:47-0400 919bcc60 sources
rederived: 2026-08-15T18:06:55-0400 feaa6945 sources
rederived: 2026-08-15T19:13:28-0400 ce43eb74 unchanged
rederived: 2026-08-15T22:25:51-0400 f627b5b4 unchanged
rederived: 2026-08-16T13:07:44-0400 3fff0d5e sources
rederived: 2026-08-16T13:48:35-0400 abfb91b7 unchanged
rederived: 2026-08-16T14:23:13-0400 8e68ec3a sources
rederived: 2026-08-16T14:56:45-0400 3eac8061 sources
rederived: 2026-08-16T15:14:02-0400 3eac8061 unchanged
rederived: 2026-08-16T15:40:24-0400 484f1ecd unchanged
rederived: 2026-08-16T15:51:38-0400 3c9b1213 unchanged
rederived: 2026-08-16T16:01:12-0400 5e83598e unchanged
rederived: 2026-08-16T16:12:59-0400 d9f3bb77 unchanged
rederived: 2026-08-16T16:57:25-0400 49fcbc64 sources
rederived: 2026-08-16T18:23:17-0400 1162e33a unchanged
rederived: 2026-08-16T18:52:31-0400 51558682 sources
rederived: 2026-08-16T19:17:53-0400 0c75216b unchanged
rederived: 2026-08-16T21:38:02-0400 9e1756d6 sources, contract-summary 6->6
rederived: 2026-08-16T22:00:22-0400 c578fc99 sources
rederived: 2026-08-16T23:39:05-0400 eecd0c30 sources
rederived: 2026-08-17T02:09:48-0400 f94e2762 unchanged
rederived: 2026-08-17T03:31:09-0400 8cf43bb9 sources
rederived: 2026-08-17T14:41:18-0400 e7b68a20 sources, contract-summary 6->6
rederived: 2026-08-17T15:49:23-0400 6c899380 sources
rederived: 2026-08-17T15:52:53-0400 6c899380 sources
rederived: 2026-08-17T16:04:35-0400 ef984b29 sources
rederived: 2026-08-17T16:17:03-0400 f60e2999 sources
rederived: 2026-08-17T18:04:08-0400 30e23df6 unchanged
rederived: 2026-08-17T18:09:09-0400 4fb9b6b0 sources
rederived: 2026-08-17T18:50:31-0400 e18796a5 unchanged
rederived: 2026-08-17T23:36:26-0400 5aa1092c sources
rederived: 2026-08-17T23:52:45-0400 91fe237e unchanged
rederived: 2026-08-18T15:09:50-0400 c33eb6ee unchanged
rederived: 2026-08-18T17:19:00-0400 ffc561f4 sources
rederived: 2026-08-18T21:43:38-0400 eae627f6 sources
rederived: 2026-08-18T23:04:14-0400 fc295bcc unchanged
rederived: 2026-08-18T23:13:33-0400 ce4dc746 sources, contract-summary 6->6
rederived: 2026-08-18T23:19:31-0400 3341acb1 sources
rederived: 2026-08-18T23:25:22-0400 353a37be unchanged
rederived: 2026-08-18T23:33:03-0400 2c64a5c4 sources
rederived: 2026-08-18T23:44:44-0400 6692e45b unchanged
rederived: 2026-08-18T23:57:03-0400 d10402f4 unchanged
rederived: 2026-08-19T00:06:05-0400 b3b2ee57 unchanged
rederived: 2026-08-19T01:21:58-0400 0e46a4ac sources
rederived: 2026-08-19T01:34:46-0400 7ec2d6d1 unchanged
rederived: 2026-08-19T01:41:12-0400 399d4c78 unchanged
rederived: 2026-08-19T01:53:16-0400 db827bac unchanged
rederived: 2026-08-19T02:32:03-0400 a9efa24f sources
rederived: 2026-08-19T03:00:29-0400 26f5c9fc unchanged
rederived: 2026-08-19T03:14:01-0400 afcf45e6 sources
rederived: 2026-08-19T03:33:52-0400 648ab89c unchanged
rederived: 2026-08-19T03:53:10-0400 f9d1bd67 unchanged
rederived: 2026-08-19T03:59:55-0400 14486719 unchanged
rederived: 2026-08-19T04:47:57-0400 ba4e78ae sources
rederived: 2026-08-19T05:41:21-0400 a8ee7d50 unchanged
rederived: 2026-08-19T14:24:10-0400 d6583bbd sources
rederived: 2026-08-19T14:49:25-0400 75da2302 sources, contract-summary 6->6
rederived: 2026-08-19T15:06:38-0400 c9462eb5 unchanged
rederived: 2026-08-19T18:20:13-0400 4b072fe0 unchanged
rederived: 2026-08-19T18:25:38-0400 4b072fe0 unchanged
rederived: 2026-08-19T21:35:42-0400 485e4ee1 unchanged
rederived: 2026-08-19T21:40:49-0400 ae09a391 unchanged
rederived: 2026-08-19T22:18:12-0400 110215ff unchanged
rederived: 2026-08-20T11:43:42-0400 ae5aa666 unchanged
rederived: 2026-08-20T12:58:08-0400 d656ad93 unchanged
rederived: 2026-08-20T12:58:32-0400 d656ad93 unchanged
rederived: 2026-08-20T13:32:55-0400 30931464 sources
rederived: 2026-08-20T15:12:29-0400 918f1e03 unchanged
rederived: 2026-08-20T15:19:46-0400 918f1e03 sources
rederived: 2026-08-20T15:33:40-0400 bff285cd unchanged
rederived: 2026-08-20T15:45:15-0400 fab7b9aa unchanged
rederived: 2026-08-20T16:23:41-0400 9dc8e356 sources
rederived: 2026-08-20T16:56:13-0400 a86a7a18 unchanged
rederived: 2026-08-26T20:43:01-0400 3b8ec9c2 sources, contract-summary 6->6
rederived: 2026-08-26T21:14:19-0400 16ee3c9f sources
rederived: 2026-08-26T21:24:29-0400 a7cb4b94 unchanged
rederived: 2026-08-26T21:28:21-0400 fbe35083 unchanged
rederived: 2026-08-26T21:41:47-0400 2202e09b unchanged
rederived: 2026-08-26T21:52:09-0400 5830e8fb unchanged
rederived: 2026-08-26T22:36:55-0400 246c28c5 sources
rederived: 2026-08-26T22:55:27-0400 8b5799b1 unchanged
rederived: 2026-08-26T23:01:33-0400 66f63c20 unchanged
rederived: 2026-12-24T15:34:28-0500 007f797f sources
rederived: 2026-12-24T16:07:16-0500 1d468d4b sources
rederived: 2026-12-24T16:29:24-0500 65493f08 sources
rederived: 2026-12-24T16:30:36-0500 65493f08 unchanged
rederived: 2026-12-24T16:38:57-0500 cc9c0c59 unchanged
rederived: 2026-12-24T16:41:23-0500 cc9c0c59 unchanged
rederived: 2026-12-24T17:20:58-0500 f9e9663e unchanged
rederived: 2026-12-24T17:25:18-0500 6e941c1d unchanged
rederived: 2026-12-24T17:27:37-0500 6e941c1d unchanged
rederived: 2026-12-24T17:28:33-0500 6e941c1d unchanged

rederived: 2026-12-24T17:29:58-0500 502bcfec sources
rederived: 2026-12-24T17:45:30-0500 45008b9b unchanged
rederived: 2026-12-24T17:53:39-0500 efcf8e27 sources
rederived: 2026-12-24T18:07:16-0500 9839155e sources
rederived: 2026-12-24T18:45:39-0500 a0091a3a unchanged
rederived: 2026-12-24T19:03:36-0500 494a843f sources
rederived: 2026-12-24T19:03:49-0500 494a843f unchanged
rederived: 2026-12-24T19:24:48-0500 d3cd2fbf sources
rederived: 2026-12-24T19:39:52-0500 b4fa3574 sources
rederived: 2026-12-24T20:35:12-0500 42321189 sources
rederived: 2026-12-24T21:08:51-0500 1f5e158d sources
rederived: 2026-12-24T21:20:56-0500 833884a3 sources
rederived: 2026-12-24T21:56:13-0500 68b3ba11 sources
rederived: 2026-12-24T21:57:26-0500 68b3ba11 unchanged
rederived: 2026-12-24T22:17:57-0500 fe29362e sources
rederived: 2026-12-24T22:48:23-0500 36646dae sources
rederived: 2026-12-24T23:04:11-0500 20a39362 sources
rederived: 2026-12-25T15:42:21-0500 3b5640d4 sources
rederived: 2026-12-25T15:51:08-0500 13a7315f sources
rederived: 2026-12-25T15:57:02-0500 2b6c3172 sources
rederived: 2026-12-25T16:57:03-0500 7c1c10e3 sources
rederived: 2026-12-25T17:12:25-0500 fa3e6e59 sources
rederived: 2026-12-25T19:21:55-0500 03463e67 sources
rederived: 2026-12-25T19:32:49-0500 a5063968 sources
rederived: 2026-12-25T20:01:43-0500 bd9b2008 sources
rederived: 2026-12-25T22:06:22-0500 e5cf1f26 sources
rederived: 2026-12-25T22:35:19-0500 7072d929 sources
rederived: 2026-12-26T14:34:49-0500 3d2a46a8 sources
rederived: 2026-12-26T14:41:32-0500 53c14663 sources
rederived: 2026-12-26T15:01:08-0500 e4af2f0c sources
rederived: 2026-12-26T15:49:19-0500 81ad2f33 sources
rederived: 2026-12-27T14:29:38-0500 fce58ee1 sources
rederived: 2026-12-27T15:50:42-0500 c6996e4b sources
rederived: 2026-12-27T16:55:28-0500 ebf4562a sources
rederived: 2026-12-27T20:40:40-0500 7aa3e148 sources
rederived: 2026-12-27T23:36:26-0500 8c908407 sources, contract-summary 6->6
rederived: 2026-12-27T23:40:43-0500 92ff529c sources
rederived: 2026-12-28T00:33:37-0500 ac902b65 sources, contract-summary 6->6
rederived: 2026-12-29T13:49:16-0500 e4209898 sources
rederived: 2026-12-29T15:43:45-0500 9a8a95eb sources
rederived: 2026-12-29T15:54:43-0500 8a8f3459 sources
-->
