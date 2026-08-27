---
title: Make Chat a native agent workbench on both Macs
type: feat
date: 2026-08-26
artifact_contract: agent-workbench-design/v1
artifact_readiness: design-grounded
execution: code
---

## Implementation status

- [x] Replayable host event core and deterministic scenario fixtures
- [x] Host transcript, activity, scroll, and composer
- [x] Durable cross-machine queue and typed activity contract
- [x] Platinum guest shell and bounded queue projection
- [x] MLTE experiment and fallback adjudication (QuickDraw ring retained)
- [x] Evaluation corpus, documentation, and integrated verification
- [x] Full-corpus code review, eight follow-up fixes, and exact mutation checks

The implementation is complete on `docs/chat-workbench-design`. Automated
evidence establishes **Tested**, not emulator- or metal-verified: all native
and guest-build stages passed; 3,041 host tests passed with assets; the
no-assets pass had one transient listener-port collision whose exact retry
passed; and the app built unsigned in Debug and Release with no project-owned
Swift warnings. Emulator, PowerBook, and human interaction passes remain the
explicit landing evidence described below.

<!-- now-doc-provenance: generated reviewed=false -->

# Make Chat a native agent workbench on both Macs

## Verdict

New Old World's Chat is already a real agent harness, not a chatbot mockup.
Its provider boundary, tool loop, saved sessions, projects, skills, guest
projection, and mode enforcement are the expensive foundations. The next arc
should not restyle it. It should make the lifecycle below the UI explicit,
then let macOS and Platinum express the same workbench semantics differently.

The host is visually ahead of its state model. It has readable prose, native
input, saved sessions, and quiet tool capsules, but streaming is still a
sequence of view mutations with ephemeral UUIDs. Scroll follow is a Boolean
driven by position and animated `scrollTo` calls. The composer accepts typing
while busy but cannot queue it. Tool rows merge by tool name and do not retain
failed, denied, interrupted, and completed as separate lifecycle states.

The guest is architecturally better than a direct port would be: the modern
Mac already owns durable sessions and the classic page is a bounded projection.
Keep that. Its weakness is presentation density and vocabulary: two catalog
pop-ups, three work pop-ups, a hand-drawn chat list, a hand-drawn status line,
and a transcript whose only durable machinery state is prose. A Platinum
workbench should use fewer, stronger native controls and spend the slow wire on
intent and failures rather than a miniature copy of the host event log.

## Product invariant

Both faces must answer the same four questions:

1. What did I ask?
2. What is happening now?
3. What happened?
4. What can I do next?

That is semantic parity, not visual parity. The host may expose full activity,
queued work, rich markdown, and drill-down. The guest may expose a concise
status placard, failure markers, a bounded transcript, and one pending prompt.
The durable record and queue still have one owner: the host.

## What the standalone skill gets right here

- Transcript prose must outrank machinery.
- Current activity and historical record are different surfaces.
- Scroll follow is a state machine, not an effect attached to every delta.
- The composer stays available while work runs; interrupt is explicit.
- Stable event and call identity is required for replay and correct merging.
- Provider dialects stop at adapters. The UI renders NOW's vocabulary.
- Performance, focus, restart reconstruction, and failures are product
  behavior, not finishing work.

## Where the skill needs a narrower scope

The suite currently treats every workbench surface as if it were the
authoritative desktop client. NOW has an authoritative host and a low-memory,
slow-wire secondary client. The standalone skill should add a host profile:

| Profile | Owns durable state | Expected projection |
| --- | --- | --- |
| Full desktop | Local service/store below UI | Replayable transcript, full activity, queue, review |
| Constrained remote | Remote authoritative host | Bounded transcript, current status, failures, queue summary |
| Terminal | Local or remote state layer | Text hierarchy and terminal-native focus/clipboard behavior |

Three doctrine adjustments follow:

- Replace DOM-specific wording with **render tree**. A classic QuickDraw page
  is no more the archive than a DOM is.
- Make the fixed timing budgets defaults for contemporary hosts, not universal
  laws. On the PowerBook the binding budget is bounded cooperative work,
  smallest honest damage, and no manager-control mutation per wire page.
- Permit a constrained projection to summarize routine calls rather than draw
  one row per call, provided failures remain visible and full fidelity exists
  at the authoritative host.

The queue law still applies to the guest, but ownership does not move there.
The host persists it; the guest only submits, edits, cancels, and observes it.

## Host design

### 1. Establish a replayable workbench core

Introduce a provider-neutral `ChatSessionEvent` with stable session, turn,
event, and call ids plus a monotonic sequence. At minimum it represents user
submission, queued/edit/cancelled submission, assistant delta and final text,
tool start and finish, skill load, interruption, and turn finish.

A pure `ChatSessionProjection` reduces ordered events into:

- settled transcript rows;
- one live tail;
- current session state;
- queued prompts;
- the provider turn history needed for the next request.

Persist the events atomically in `ChatStore`. Keep a schema reader for current
`StoredChatTranscript` files and migrate them on write; do not rewrite a
person's whole chat library eagerly. A final assistant event replaces the
delta accumulation. Duplicate sequence delivery is harmless. On restart, an
unsettled call or turn becomes interrupted rather than spinning forever.

This removes the current two-truth problem (`rows` plus `turns`) and makes
restart, host UI, wire service, MCP chat access, and later review surfaces
project the same record.

### 2. Give lifecycle state one owner

Replace `isStreaming` plus transcript-tail inference with a closed session
state below the view: idle, queued, starting, streaming, running tool,
stopping, failed, and interrupted. Connection state remains a separate axis.

The selected session is not the running-session identity. The present
`"host-pane"` singleton prevents switching while a turn runs and makes future
multi-session status impossible. Key harness work by persisted `ChatID`, then
let the sidebar show the state of every session without opening its transcript.

### 3. Fix the transcript mechanics before changing its look

- Replace per-delta `@Published` mutation with a roughly 33 ms accumulator,
  flushed synchronously before non-delta events.
- Key every row by its stable event or call id. A tool result mutates the call
  projection, not whichever row last used the same tool name.
- Implement `hydrating -> following <-> browsing`. Upward gesture disengages;
  bottom position, send, or the Latest button re-engages. Programmatic follow
  is instant, never animated while streaming.
- The Latest button carries a quiet count of appended events.
- Replace the blinking text caret with one synthetic status tail naming the
  current activity and elapsed time after a delay. Settled prose does not
  animate.
- Keep markdown full width. Cap large code and tool output; the event store is
  the archive.

### 4. Make activity quiet and trustworthy

Replace the capsule's `name + Bool?` with a typed activity row:

`pending -> running -> completed | failed | denied | interrupted`.

Use a UI-side verb table with a bounded fallback. Read-only runs may group;
edits and commands remain individual; failures never enter a group. Routine
success settles to one quiet line. Failed attempts remain present when a retry
succeeds. The raw request and result remain one disclosure away.

Workspace-provider activity currently arrives as an unkeyed sentence with no
result. Keep it explicitly **reported by provider** until the provider adapter
can supply call identity and outcome; do not render it as verified success.

### 5. Make the composer a control surface

- Persist a draft per `ChatID` below the view.
- Add the mandatory AppKit marked-text guard before Return submits.
- Enter submits when idle and queues when busy. A queue row is visible,
  editable, and cancellable. Arrow-up from an empty composer retrieves the
  newest queued item.
- Keep Stop as a separate stable control. Esc peels transient UI before it
  interrupts; Command-period always interrupts at the base level.
- Put mode, project, and model in the composer footer and stamp them onto the
  sent prompt. Configuration does not move when streaming starts.
- Restore composer focus after send, session switch, and sheet dismissal;
  streaming never changes focus.

Slash skills remain explicit user commands. Operational host commands must
become typed commands, not model text, before a palette is introduced.

### 6. Let the sidebar become the inbox later

The first arc does not need parallel turns, archive, search, or a fleet view.
Once sessions are keyed independently, add the closed status vocabulary
working / needs-you / done / error to metadata. Needs-you sorts above ordinary
recency. This is the point at which system notifications become meaningful;
not before.

## Platinum guest design

### Target contract

- PowerPC CFM, Mac OS 8.6-9.2.2, CarbonLib 1.6.
- Minimum 640 by 480; small system font metrics; low color and low memory.
- `WaitNextEvent` remains the event loop. TextEdit remains the prompt owner.
- The host owns durable events, drafts, queues, and session lifecycle.
- No 68K Chat surface is added by this arc.

### Window and module hierarchy

Keep the one Workshop window and one Chat page. Inside it:

1. **Session list** at left, collapsible.
2. **Conversation well** at right.
3. **Work strip** above the conversation: model, mode, project, skill.
4. **Status placard** attached below the conversation.
5. **Prompt** and fixed Send/Queue plus Stop controls at the bottom.

At 640 by 480, collapse the session list before compressing controls or text.
The work strip may wrap to two 20-pixel rows, but the conversation and prompt
remain the primary geometry.

### Native-control map

| Need | Blessed Platinum primitive | Fallback / evidence |
| --- | --- | --- |
| Saved chats | Flat Data Browser list | Flat list is metal-proven; no hierarchical containers and no type-select claim |
| Model choice | One pop-up menu grouped by disabled provider headings | Current two-pop-up path remains until the contract can page a combined catalog |
| Mode, project, skill | Native pop-up buttons | Existing controls; reduce labels and preserve full menu text |
| Current activity | Placard control with concise text | Current italic QuickDraw status until placard runtime pass |
| Prompt | TextEdit | Required by Workshop focus architecture |
| Send / Queue / Stop | Native push buttons | Never overload Queue and Stop onto one button |
| Transcript | MLTE experiment, then capability gate | Current bounded QuickDraw ring is the honest fallback |
| Latest affordance | Small labeled push or bevel button beside placard | Only visible while browsing; no floating badge |

MLTE is the only speculative native primitive in this design. It promises
manager-owned selection, wrapping, scrolling, input services, and more than
32 KB, but it is not yet proven in this application's `WaitNextEvent` shell or
on the PowerBook. Spike it with runtime gating and memory measurements. If it
cannot meet the idle, streaming, and low-memory contract, retain the current
ring and improve its semantics; do not ship an MLTE-shaped imitation.

**Adjudicated 2026-08-26:** retain the bounded QuickDraw ring. The selected
Universal Interfaces 3.4 headers declare the required MLTE calls, but the local
Retro68 `libTextension.a` strongly imports standalone `Textension`. That exact
shape has already failed before `main` on the supported Mac OS 8.6 plus
CarbonLib 1.6 oracle. Rebinding the same 32 calls to CarbonLib's embedded
`Textension_CL` fragment also failed before launch, with the embedded fragment's
CFM dependency closure still unresolved. The stopped SheepShaver 8.6 oracle is
configured and available, but its control plane cannot turn a standalone
loader probe into the Workshop-shell interaction evidence this gate requires.
The final-PEF guard now refuses either MLTE import shape in the shipping guest.
Adoption remains possible only after a load-safe optional boundary is proven
and the full long-text, selection/copy, coalesced streaming, resize, input
method, reconnect, idle-cost, low-memory, and fallback matrix is observed.

### Guest activity projection

Do not send the host's full activity log over the classic wire. Extend
`chat.status` additively with a stable call ref, lifecycle phase, bounded verb
phrase, and optional outcome. The existing text remains the compatibility
fallback.

- Running activity appears only in the placard: `Reading prefs.c...`.
- Routine completion clears from the placard and leaves no guest row.
- Failure or interruption appends one marker to the guest transcript and
  remains visible.
- Full call arguments and output remain available on the host.

This is deliberate projection, not hidden machinery: the classic page answers
what is happening and what failed without turning a 300-line ring into a wire
debug log.

### Guest composer and queue

The prompt remains editable during a turn. Return or Send becomes Queue while
busy; Stop remains a separate control. The queue is host-owned and survives a
guest disconnect. The guest needs bounded verbs to list, replace, and cancel
its pending item; start with one visible pending prompt rather than designing
an on-machine queue manager.

Shift-Return should insert a newline and Return should submit. Classic input
method behavior through the current manual TextEdit event path is unresolved
and must be tested rather than inferred from the modern AppKit rule.

### Scroll and history

Rename `g_pinned` conceptually to the explicit following/browsing state. A
person's scroll action enters browsing; reaching the last line, sending, or
pressing Latest returns to following. While browsing, deltas never move the
view. The Latest control shows a bounded new-line count. Opening a saved chat
is hydration: fill the newest page, settle layout, then enter following.

The Data Browser owns session-list scrolling. The transcript owner—MLTE or the
existing ring—owns conversation scrolling. Do not add a second custom scroll
model around a manager-owned view.

### Redraw, events, and liveness

- Mutations update state and invalidate; only update events draw.
- Accumulate roster pages, then update the Data Browser once per settled list.
- Status changes mutate the placard only when the text or phase changes.
- Every owned tracking loop pumps `now_wire_pump`; popup and scrollbar-thumb
  exceptions remain exactly those documented in `guest-ui-start-here.md`.
- Manager-owned transcript or list controls get bounded, settled updates—not
  one mutation per wire delta or page.

### Resource plan

- Add distinct MENU resources only if the combined model menu cannot reuse the
  current provider/model pair during migration.
- Prefer Control Manager constructors for Data Browser, placard, and buttons.
- Add no decorative icons. A Latest icon requires an adjacent label or help
  path and must use an owned resource, not a colliding system ID.
- Drawable strings remain ASCII or MacRoman and retain scene descriptions.

## Contract and ownership changes

The host-only projection substrate can land without changing AsyncAPI. Guest
queueing and richer activity cannot. When those slices begin, change the
contract first:

- stable lifecycle identity on `chat.status`;
- one host-owned pending prompt per chat, with list/replace/cancel operations;
- explicit delivery outcome for a send made while busy;
- compatibility behavior for an older peer: busy remains a refusal and the
  guest keeps the unsent prompt visible.

Do not put host event-log internals on the wire. The contract carries the
bounded semantics the guest can display.

## Execution slices

1. **Scenario and projection foundation** — fixture corpus, stable event ids,
   pure reducer, legacy transcript reader, restart/interruption tests.
2. **Host transcript mechanics** — batched deltas, call-id merging, scroll
   state machine, named status tail, failure-first activity.
3. **Host composer** — per-session drafts, IME guard, durable one-item queue,
   fixed Stop, keyboard/focus grammar, mode/project/model footer.
4. **Guest native shell** — flat Data Browser session list, placard status,
   combined model menu, fixed Queue/Stop geometry; no wire behavior change yet.
5. **Cross-machine queue contract** — contract first, host service, guest face,
   console parity, persistence and disconnect drills.
6. **Bounded activity contract** — typed status phases and failure markers,
   host and guest projection tests.
7. **MLTE experiment gate** — emulator first, then PowerBook memory, selection,
   streaming, input, resize, reconnect, and long-session evidence. Adopt or
   record the wall; do not make it a landing dependency for the other slices.
8. **Evaluation and docs** — host scenario screenshots and live interaction,
   PPC emulator sweep, metal QA, module reference, contract coverage, and open
   issues updated at the integrated revision.

Each slice is independently reviewable. Slices 1-3 are host-only. Slices 4 and
7 touch product code and require current-head emulator and metal QA before
landing under repository policy. Slices 5 and 6 are symmetric contract work
and update both UI and console faces in the same change.

## Verification matrix

| Surface | Automated | Interactive | Metal |
| --- | --- | --- | --- |
| Event reducer and restart | Duplicate sequence, partial delta, interrupted call, legacy migration | Kill/reopen during each lifecycle phase | Not required |
| Host transcript | 5k events, 120 tools, giant output, failure/retry | Scroll against live streaming; select/copy; session switch | Not required |
| Host composer | IME marked text, queue/edit/cancel, draft restore, Esc stack | Keyboard-only create/send/queue/stop/switch | Not required |
| Guest layout | Pure 640x480 and resized geometry tests | PPC emulator click, key, scroll, reconnect sweep | Required for product claim |
| Guest Data Browser | Settled-page mutation test | selection, scroll, empty/error/loading, alternate font | Required |
| Guest queue | Wire fixtures and console parity | queue, disconnect, reconnect, edit, cancel | Required |
| Guest MLTE | Capability gate and fallback tests | long transcript, selection, input method, streaming | Required before adoption |

New tests must be mutation-checked against the exact failure they claim to
catch. Builds, tested, and metal-verified remain distinct statuses.

## Stop conditions

- Stop if the host event substrate would require provider-specific state in a
  view component.
- Stop if a queue cannot survive a view reload or guest disconnect.
- Stop if guest behavior needs undeclared fields; update the contract first.
- Stop if Data Browser or MLTE requires a competing Carbon event loop.
- Stop if a native manager-owned control cannot meet cooperative liveness or
  low-memory bounds; record the wall and keep the honest fallback.
- Stop before claiming the Platinum surface works until it is metal-verified.
