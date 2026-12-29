---
page_id: chat-module-reference
title: Chat module
description: Use a model provider on the modern Mac from the PowerPC Workshop while preserving provider, model, access, and cancellation state.
doc_type: reference
audience: user
lifecycle: experimental
authority: [contract/asyncapi.yaml, docs/agent-integration.md]
module_ids: [chat]
source_dependencies: [contract/asyncapi.yaml, now-host/Sources/Host/ModuleRegistry.swift, now-host/Sources/Host/Chat/ChatSessionEvent.swift, now-host/Sources/Host/Chat/ChatStore.swift, now-host/Sources/Host/Chat/ChatWorkspaceLane.swift, now-guest-ppc/src/chat, docs/agent-integration.md]
media_ids: [chat-host, chat-ppc, chat-detail]
last_verified: 2026-12-25
---

<!-- now-doc-provenance: generated reviewed=false -->

# Chat module

## What it does

Chat lets the PowerPC guest ask a model harness on the modern Mac. Provider and
model references are host-minted and the conversation can include only the
machine context the current grant permits.

![The macOS Chat provider and model surface](../../../assets/screenshots/modules/chat/host.svg){ .now-placeholder }

## Availability

Chat is a host-served, PowerPC-asked family. NOW-68K does not expose it.

## What a model can reach

Not every provider can act. Four of them (Anthropic, OpenAI, and the local
Ollama, LM Studio and oMLX runtimes) are given New Old World's own tools and
can observe and drive the connected classic machine. Two of them — Claude
(Experimental) and Codex — are runtimes this app drives as a subprocess with
their tools disabled, and can only answer from knowledge.

Which one you have picked is shown in the provider's own description, in both
the macOS popup and the classic machine's page, and the model is told the same
thing — so a model without tools says it cannot look rather than promising to.

The classic machine's Chat page goes further: a provider's reach travels
with its catalog row, so picking a text-only one dims the mode popup
instead of offering you Build for a model that cannot build.

## The chat workspace (experimental)

Settings > Chat can point Claude (Experimental) at **one folder on the modern
Mac**. That turns it into a coding agent: it gets its own file and command
tools inside that folder, and — unless you turn it off — New Old World's
capabilities alongside them, so a single conversation can read source, build
it, run the tests, and drive the classic machine to try the result. It is how
New Old World's own guest software can be worked on from the classic Mac's own
Chat page.

Two things to know before turning it on:

- **The folder's tools are not this app's tools.** Everything else Chat does
  goes through capabilities New Old World owns, logs on the Logs page, and
  gates by the machine's consent setting. The workspace's file and command
  tools do not: they are governed by the mode you choose ("Edit files", or
  "Edit files and run commands") and by whatever policy that folder carries.
- **It applies to that one provider.** Models chosen from any other provider
  are unaffected.

## On the modern Mac

The host owns provider configuration, model catalog, authentication, request
execution, and typed errors. Provider credentials never cross the classic wire.

The macOS workbench keeps each chat's draft, one pending prompt, active turn,
and transcript independent. Switching chats does not cancel work: the sidebar
marks chats that are running, queued, failed, or have unseen output, and opening
one restores its draft and position. Return sends while idle and queues while a
turn is active; Shift-Return inserts a line break. Stop and Command-period
cancel the active turn. A queued prompt keeps the model, mode, project, and
loaded skills selected when it was queued.

The transcript is projected from a durable, replayable event log. User and
assistant messages remain stable rows while tool calls appear as compact typed
activity with pending, running, completed, failed, denied, or interrupted
state. Streaming text is a single live tail rather than a growing collection of
temporary rows. The view follows only while it is already at the end; scrolling
back leaves it alone and **Latest** reports the bounded unseen count.

A chat can be renamed, deleted, or filed under a project — a folder on disk
that may also be associated with a Projects-module project for its code. The
files stay on the modern Mac and are never uploaded anywhere; they can be read
from the classic machine's own Chat page, which is the deliberate 2026-08-18
change described below.

## Saved chats, on both machines

Chats are saved on the modern Mac and listed in a sidebar beside the
conversation — and since 2026-08-18 the classic machine can list and open
them too, its own and the ones typed at the modern Mac alike. Every row
says which machine it was typed at.

**This is a deliberate change to what the classic Mac may see.** Until
that date this page promised that saved chats were "never served to the
classic guest". They now are, on request, because a chat you cannot reach
from the machine you are sitting at is the reason people keep two windows
open. What that widens is real and worth knowing: a transcript typed at
the modern Mac can quote work done there and can hold captured
guest-screen images, and a classic Mac sitting on a desk is a different
exposure surface from a laptop that locks itself.

Nothing is sent before it is asked for. The classic machine receives a
page of TITLES — never transcript text — and opening a chat transfers
nothing by itself; the page then asks for what was said newest-first, a
bounded page at a time, so opening a long conversation on a 68030 costs
the lines you scroll to rather than the whole thing.

## Working in a project

A chat can be filed under a project, or under none. Creating one from the
classic Mac asks the question this product exists to ask: **does the
project live on this machine, or on the modern one?** The console spells
it `here|there`.

Answering "here" files the chat and records that the code belongs on the
classic Mac. The code half arrives by the existing staged-and-promoted
path rather than being created on the spot: a guest-home project is
authoritative on the classic machine and requires a verified digest, so
New Old World will not mint one behind your back and call it yours.

## Skills

New Old World ships the classic Mac development skill tree — eight
skills covering Carbon and Toolbox UI, the platform layers, INITs, the
emulator harness and render previews. They are instructions, not tools:
loading one puts its rules in front of the model for the rest of the
conversation.

Type them like any other message, at either screen:

| Command | What it does |
| --- | --- |
| `/skills` | list what is installed, with a sentence each |
| `/classic-mac-carbon-ui` | load that skill for this conversation |
| `/classic-mac-carbon-ui how do I draw a tab?` | load it and ask, in one go |

The model is always told which skills exist so it can suggest one, but it
cannot load a skill itself — that stays a decision you make. A loaded
skill governs craft; it cannot widen what the turn may touch, because the
machine and consent rules are stated after it and win.

Skills matter most in Build mode with project tools: without them a model
will write a UPP as a cast and skip pumping the wire inside a nested
Toolbox loop — mistakes that compile cleanly and misbehave only on the
real machine.

## Chat, Plan and Build

Every turn runs in one of three modes, and the mode decides which tools
the model is given rather than merely what it is told:

| Mode | What the model may do |
| --- | --- |
| Chat | look at anything — processes, screen, files — and change nothing |
| Plan | the same, and answer with a plan rather than an action |
| Build | everything, including writing files, applying project changes, building and running |

Chat and Plan reach exactly as far as each other; the difference you feel
is what the model is asked for. Build is the only mode whose turn is
handed a tool that can change the machine.

## On the classic Mac

The Workshop page selects a host-provided model reference, sends a prompt, and
renders deltas, typed activity, result, cancellation, and reset. It remains one
page in the one Workshop window.

Choose **NOW Chat** or **Codex** above the list. Claude is disabled.
**New Chat** starts a conversation in the selected harness. The arrow
beside it folds the list away. Narrow windows fold it automatically.

Use the project menu below your draft to start in a project or choose
**No project**. Changing the destination starts a new draft and keeps
the saved conversation in its original project. In NOW Chat, use
**More** to file the current conversation, change provider or pick skills.
Choose **Done** to return to the model and mode.

The page groups consecutive lines by speaker. A blue inset marks your
prompts. Replies use Geneva at 12 points, with bold Markdown headings and
Monaco for fenced code. Long lines wrap to the available width. Drag across
a reply and choose **Edit > Copy** to copy the original selected lines,
including their markup. The extra breaks used to fit the window stay on
screen.

The prompt grows from two to six lines. **Return** sends and **Shift-Return** adds
a line. **Stop** appears during a turn. In a Codex thread, history
controls appear beside its title.

Classic-origin rows start with **Mac**. With an empty prompt, Up and Down
select conversations. Control-0 refreshes the list. Control-1 through
Control-9 open the corresponding rows.

### Continue a Codex thread

Choose **NOW Chat** above the conversation list to use saved chats and
configured providers without granting Codex access. You can switch while
a Codex request is waiting for approval.

1. Choose **Connect to Codex** in Chat or in the host's Connections panel.
   Check the requesting Mac's machine ID on the host and choose **Allow
   and Remember**. If a different ID has access, **Replace and Remember**
   moves access to the new ID.
   A change of network address can give the same Mac a new ID. If another
   session is using the library, disconnect it first. Denying a request
   keeps the previous approval. Select **Check host approval** in Chat to
   refresh. Use **Revoke Codex Access** in Connections to remove approval.
   Use only on a trusted LAN. Traffic is plaintext and machine IDs are
   not credentials.
2. Choose **Codex**. Expand **Projects** to browse by folder, or
   choose a thread under **Pinned** or **Recent**. Option-click a
   project to start a draft. A new project thread needs one usable
   workspace root. Codex and NOW Chat keep separate project lists.
3. For a thread you control, choose a model, reasoning level and permission
   mode below the prompt. Reasoning choices come from the selected model.
   **Ask** shows Codex permission requests above the prompt, even while you
   scroll. Ordinary workspace operations can run without asking. When NOW
   runs the turn, it presents one request at a time. Reopening a pending
   request on the same Mac gives it fresh controls without granting access.
   Choose **Details** (Command-J) to inspect the complete action, then
   **Allow** (Control-Y) or **Deny** (Control-N). Return never grants access.
   For a question, select an option or type an answer and choose **Answer**.
   **Skip** declines the question. Your draft returns when the question closes.
   **Auto** uses the Codex reviewer. **Bypass** grants unrestricted host
   and network access after a second selection. Each connection starts in
   **Ask**. The machine's library permission survives reconnection.
   You can resume a thread that lists other folders. In Ask and Auto,
   listing a folder does not give the new turn permission to write there.
   Codex routes requests for extra access to the selected reviewer.
4. If Codex reports a failed turn, its message appears in red below the
   turn. Reopening the conversation restores the error from Codex history.
   You can also find it in Work history.
   Scroll toward either end to load more history automatically.
   The initial window covers up to 96 rows and expands through the latest
   prompt and answer, keeping up to 600 rows in memory. **Earlier** remains
   available. **Latest** returns to the tail if you are browsing older pages.
5. During a turn, leave the prompt empty for **Stop**. Type a follow-up
   to **Steer** a running local turn or **Queue** it for Desktop when
   available. Reopening a running turn from the same Mac restores
   recent activity. Older pages become available after completion.

**Desktop** marks a thread controlled by another Codex window. The
dimmed controls show the last reported model and reasoning level. NOW
refreshes these when you open the thread and after a successful reply.
Changes made in Desktop can stay private to that window until a turn
is saved. Make changes there while it owns the thread.

Once this Mac has Codex access, sending to a Desktop-owned thread
automatically queues the prompt on that thread. Desktop keeps its
model and permissions and handles tool approvals and questions. If Desktop
reports a pending request, Chat can show what it needs. Some Desktop
versions only expose saved history. The queue cannot answer a pending
request. Opening the thread
only reads its history. Activity and tool summaries can lag behind
Desktop. **Stop** requests
withdrawal while queued. Once the owner takes the turn, **Stop** only
ends monitoring. Check Desktop before resending after a disconnect.

When you're at the end of an open Codex conversation, Chat checks for
saved updates about every five seconds while idle. Scroll up to read
without moving the page. Return to the end to catch up. Work shows
recorded progress and tool summaries. Changes and Output show details
when the provider recorded them.

After reconnecting, Chat asks the host to reopen the last saved
conversation for this machine and harness. Codex access and the
workspace must still match. An unconfirmed turn may still be running
in Desktop. Inspect the thread before repeating a request.

The PowerPC keeps the six most recently edited unsent drafts for saved
conversations in **New Old World Drafts v1** in the Preferences folder.
This file is local and unencrypted. A new thread needs a saved identity
before it can recover a draft across launches. Chat never sends a
recovered prompt automatically.

Use **Edit → Search Chats** (Command-F) for titles and projects, or
**Find in Conversation** (Command-K) for text in the loaded conversation. Type in
the prompt area and press Return. Escape restores your draft. Command-B
toggles the conversation list when the window is wide enough. Command-L
returns to the prompt. The editor keeps up to twelve inactive drafts on
this connection. A prompt can contain up to 2,048 UTF-8 bytes and must
also fit the wire frame after escaping.

You can open another conversation while a Codex turn runs. Return to its
thread to resume live output. Once the turn finishes, the guest reloads
history to fill in what you missed. Choose **Show activity** to inspect
completed steps. Click an expanded step to fold them again. Errors stay
visible. The live activity list is temporary. Codex owns saved history,
which shows user text and final responses.

You can quit the PowerPC app while a Codex or saved NOW Chat turn runs.
Keep the modern Mac awake with NOW running. Reopen the thread from the
same classic Mac to rejoin it. Tools that need the classic Mac can fail
while it is offline. Pending questions and permission requests retain
their original five-minute deadline. Reconnecting never grants permission.
Choose **Stop** to cancel host-owned work. Revoking Codex access cancels
host-owned Codex turns, including those running in the background.

**New Chat** starts an ordinary NOW conversation.
The provider, project, queue
and skill controls apply to ordinary NOW chats.
Previously displayed text may remain visible on the guest.

In an ordinary NOW chat, **Send** becomes **Queue** during a turn.
**Stop** appears beside the conversation title. The host owns the one-item queue,
so it survives a guest disconnect. Replacing, cancelling, and running that item
are explicit operations shared with the Console. The prompt enters the live
transcript only after the host accepts it, and remains available after a busy
or silent response.

Typed activity is deliberately bounded on Platinum. Stable call identity lets
the page update one placard through pending, running, failed, denied, or
interrupted state; successful completion clears it instead of leaving a second
transcript. Scrolling away from the end enters browsing mode, where new output
increments **Latest** rather than moving the text underneath you.

![The PowerPC Chat page](../../../assets/screenshots/modules/chat/ppc.svg){ .now-placeholder }

## Common tasks

- Select a provider and model only after their catalogs arrive.
- Press Stop, or Command-period on the modern Mac, to cancel the active turn.
- Type the next prompt while work is active to keep one pending item; sending
  again replaces it after confirmation on the classic Mac.
- Press Latest to return to streaming after reading older output.

![A streaming reply with cancel visible](../../../assets/screenshots/modules/chat/detail.svg){ .now-placeholder }

## Safety, consent, and privacy

Prompts and supplied machine context may leave the modern Mac when a cloud
provider is selected. Saved transcripts are stored unencrypted under the app's
Application Support folder and may include captured guest-screen images. MCP access remains a separate machine consent ceiling;
Chat cannot silently expand it.

## Failure states

Provider unavailable, model stale, not granted, cancelled, reset, and provider
error retain separate status.

## Current limitations

Chat availability depends on a configured host harness. It is not an offline
guarantee and has no 68K UI.

The classic machine's Chat page draws the saved-chats list, the mode
popup and the project popup, and the same capabilities are reachable
from the Console (`chat --chats`, `--open`, `--history`, `--projects`,
`--project`, `--mode`, and the queue operations) — the parity
`CommandParityTests` enforces.

The Platinum transcript remains a bounded, prewrapped QuickDraw ring rather
than MLTE. The available Retro68 MLTE library introduces a strong fragment
dependency that does not cross the supported Mac OS 8.6 loader boundary. The
shipping PEF guard refuses both observed unsafe import shapes so the fallback
cannot accidentally become unreachable. This means the guest transcript does
not yet provide arbitrary-length selection and Copy; it prioritizes bounded
memory, streaming, and a load-safe minimum-system application.

Provider and model remain separate popups on Platinum. Catalog paging makes a
single combined picker misleading until the host can supply one stable joined
catalog.

The redesigned workbench has been used on a PowerBook G3. An emulator
session exercised guest tools and cross-compiled a classic application.
The full edit, deploy, launch and retest cycle from Chat still needs a
hardware run. Resuming an existing Codex thread does not add new tools.

## For developers

See [agent boundary](../../../developer-guide/architecture/agent-boundary.md)
and the [wire contract](../../../developer-guide/architecture/wire-contract.md).
