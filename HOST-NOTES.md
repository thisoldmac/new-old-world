<!-- now-doc-provenance: generated reviewed=false -->

# Agent workbench host notes

This is the project binding for the `agent-workbench-design` skill. It is a
lookup table, not product authority. The contract, live source, and current
project documentation still win.

## Architecture

- The macOS Chat module is SwiftUI with AppKit at the text-input seam:
  `ChatModuleView` and its subviews project `ChatModuleModel`.
- `ChatModuleModel` is the main-actor presentation and session coordinator.
  `ChatHarness` is the provider-neutral actor that runs turns and NOW tools.
  Provider adapters translate their own dialects at the boundary.
- `ChatStore` owns saved chats, projects, transcripts, and provider turns on
  the modern Mac. `ChatWireService` serves the same harness and store over the
  `chat.*` AsyncAPI family.
- The PowerPC Workshop Chat page is a constrained remote projection. It owns
  controls, a 300-line display ring, and connection-local catalog refs; it
  does not own durable chat state. The host owns that state.
- The UI contract is provider-neutral in `ChatHarnessEvent`, `ChatTurn`, and
  `ChatDisplayRow`. The cross-machine contract is
  `contract/asyncapi.yaml`; changing guest-visible behavior starts there.

## Session state

- Saved host and guest chats survive relaunch in `ChatStore`. Provider turns
  and display rows are both persisted today.
- Live running state is split between `ChatHarness.running` and
  `ChatModuleModel.isStreaming`. It is not reconstructed after a view or
  process restart.
- Host draft, follow state, row expansion/edit state, and sidebar visibility
  are view-owned. Only sidebar visibility is persisted. There is no durable
  queue and no per-session draft.
- Guest draft and scroll state live for the Workshop window's run. Durable
  session identity and history remain host-owned, which is the correct owner
  for this thin client.
- Host risk: the persisted rows and provider turns are two representations,
  while neither is a replayable lifecycle event log. A crash can leave no
  durable partial answer or lifecycle resolution.

## Event and state model

- `ChatHarnessEvent` currently carries delta, provider activity text, tool
  start/finish, skill load, and turn finish.
- Events have no stable event id or sequence. Tool lifecycle uses a name, not
  a call id. `ChatDisplayRow` mints a UUID in memory; reload mints another.
- The host mutates the last model row for each delta and directly publishes
  every mutation. A final assistant event does not replace the accumulation.
- The guest receives bounded `chat.delta`, `chat.status`, and `chat.result`
  messages. Its request refs are connection-local by design.
- There is one running host-pane turn at a time. Sending while busy does not
  queue. Consent is a standing NOW capability ceiling, not a per-call inline
  approval protocol.

## Styling systems

- Host baseline: native SwiftUI/AppKit controls, semantic system colors and
  text styles. The low-chrome test uses the ordinary system appearance with
  glass/material decoration removed; layout, type, and spacing must still
  carry the hierarchy.
- Guest baseline: Mac OS 8.6-9.2.2, PowerPC CFM, CarbonLib 1.6, Appearance
  Manager and Toolbox controls at 640 by 480. TextEdit owns the prompt.
  QuickDraw owns the bounded transcript today.
- Never make the two machines look alike. Preserve the same workbench
  semantics through each platform's native vocabulary.

## Evidence and testing

- Whole repository gate: `scripts/test-all`.
- Host suites and Debug/Release app builds: `scripts/test-host`.
- Guest native chat tests: `scripts/test-native chat`.
- Both guest cross-builds: `scripts/build-guests`.
- PPC emulator with this checkout staged: `NOW_SPIN_DISPLAY=1 scripts/spin-up-ppc`.
- Physical evidence must use the metal guards and the repository's
  builds/tested/metal-verified vocabulary.
- Evidence gap: there is no replayable host workbench scenario runner, no
  deterministic host screenshot corpus, and no interaction test for scroll,
  focus, queueing, or restart reconstruction. Build this before broad polish.

## Conventions and ledger

- Swift 6 language mode; macOS 13 deployment target. The inspected toolchain
  on 2026-08-26 was Xcode 27.0 beta (`27A5209h`), Swift 6.4, macOS 27 SDK.
- Guest UI follows `docs/guest-ui-start-here.md`, including the
  `WaitNextEvent` loop, real UPPs, free idle work, MacRoman drawing, and wire
  pumping in every owned nested loop.
- Product decisions and phased execution belong in `docs/plans/`; current
  uncertainty belongs in `docs/open-issues.md` when implementation begins.
- The current workbench application design is
  `docs/plans/2026-08-26-041-feat-chat-workbench-design.md`.
