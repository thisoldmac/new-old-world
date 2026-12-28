#ifndef NOW_WIRE_H
#define NOW_WIRE_H

#include <Carbon.h>

#include "agent_access.h"
#include "fileshare.h"
#include "update_model.h"

/* The persistent connection to the host. The guest holds one TCP connection
   open for its whole run: dial the saved host, hello, then keep it alive with
   a guest-driven ping/pong heartbeat, reconnecting on a cadence this guest
   chooses (the contract's reference backoff, or a fixed interval from the
   Connection page; either way never faster than the 1s floor). All
   of this is serviced NON-BLOCKING from the event loop (conn_service) — no
   call here ever waits, so the app stays responsive and never wedges. */

typedef enum {
    kConnIdle = 0,        /* no host configured / not started */
    kConnConnecting,      /* OTConnect in flight */
    kConnHandshaking,     /* connected socket, awaiting host hello */
    kConnConnected,       /* hello exchanged; heartbeat running */
    kConnBackoff,         /* waiting to redial after a failure */
    kConnNeedsCarbonLib   /* terminal: CarbonLib 1.6 absent */
} ConnPhase;

/* Load the saved target and arm auto-connect. Safe to call once at startup. */
void conn_init(void);

/* Send bye + orderly disconnect and close. Call before quitting. */
void conn_shutdown(void);
void conn_trace_poll(int force);

/* Pump the state machine. Call every event-loop pass (idle included). */
void conn_service(void);

/* conn_service() for nested Toolbox loops (see pump.h). Guarded against
   reentry, so a pumped callback cannot re-enter servicing mid-service. */
void now_wire_pump(void);

/* Point the connection at a new host/port and (re)connect immediately.
   host is a dotted quad; v1 has no DNS. */
void conn_set_target(const char *host, unsigned short port);

/* Drop any live connection and stop reconnecting until conn_set_target or
   conn_connect_now is called again. */
void conn_disconnect(void);

/* Force an immediate redial of the current target. */
void conn_connect_now(void);

ConnPhase conn_phase(void);
Boolean conn_is_connected(void);

/* Host-owned update publication. The offer is read-only until one of these
   is called by the Connections page or the shared `update` command. */
int now_wire_update_request(NowUpdateComponent component,
                            Boolean allow_unsigned, Boolean relaunch,
                            char *err, long cap);
Boolean now_wire_update_pending(NowUpdateComponent *component);
Boolean now_wire_update_relaunch_required(void);
Boolean now_wire_update_restart_required(void);

/* True while a transfer, stream, offer, or queued control frame needs the
   event loop to spin fast. The main loop drops its WaitNextEvent sleep to
   0 then - a ~100 ms idle sleep would starve the band/send pumps. */
Boolean conn_wants_fast_pump(void);

/* Human-facing one-line status, e.g. "Connected: Maxbook Pro (v0.1.0) - 12 ms"
   or "Reconnecting in 4s (no answer)". */
void conn_status(char *out, long cap);

/* A read-only picture of the connection for UI that composes its own
   words - the Workshop's Connection page and sidebar glance. Filling it
   copies and does arithmetic only: no allocation, no servicing, and no
   reaching into wire internals from window code. */
typedef struct {
    ConnPhase phase;
    char host[64];                /* the dialed or configured target */
    unsigned short port;
    char peer_name[64];           /* from hello; empty before one */
    char peer_version[32];
    char last_fail[96];           /* empty when nothing has failed */
    long retry_in_secs;           /* backoff: seconds to redial; else -1 */
    long connected_secs;          /* connected: since hello; else -1 */
    long quiet_secs;              /* since last inbound bytes; -1 if none */
    short contract_revision;
    Boolean transfer_active;      /* anything on the bulk path right now */
} ConnSnapshot;

void conn_snapshot(ConnSnapshot *out);

/* What to call the machine on the other end, for anything a human
   reads. It is the name that machine sent in its hello; before a
   connection there is no name to use (g.peer_name is cleared on every
   disconnect - see enter_backoff/conn_disconnect - not just overwritten
   by the next hello), so it degrades to "Other Mac" rather than
   protocol vocabulary. Never "the host" or "the other Mac" — guest and
   host are words for the code, and "Other Mac" is this application's
   naming seam's fallback (peer_name.h), not a sentence fragment.
   Truncates to cap, so button titles can ask for a short one. Thin
   wrapper over peer_name.h's now_peer_name(); every OTHER file should
   call this rather than reading g.peer_name directly. */
void conn_peer_label(char *out, long cap);

/* The TCP receive window Open Transport granted, or 0 if it kept its
   default. Small windows throttle inbound files to one segment per
   delayed ACK, so this is worth being able to see. */
long conn_rcv_window(void);
long conn_rcv_peak(void);
long conn_service_passes(void);

/* --- the wake plane ------------------------------------------------------

   How long an idle guest takes to NOTICE. Measured on 2026-08-06: a
   round trip cost a 115 ms median even when the answer was a zero-byte
   "nothing changed", so the remaining cost was neither work nor bytes
   but the sleep before the socket was looked at. These are the two
   quantities that separate the candidates, kept as distributions
   because a mean would launder exactly the tail a person notices. */

/* The sleep main.c asks WaitNextEvent for, in ticks. One place, because
   the wire is what a longer sleep costs. Never returns 0 - see main.c. */
long conn_sleep_ticks(void);

/* The idle half of it, settable so a shorter sleep can be compared
   against the standing one on a single boot. Clamped to 1..60. */
void conn_set_idle_sleep(long ticks);
long conn_idle_sleep(void);

/* Wake-on-data: an Open Transport notifier that calls WakeUpProcess when
   bytes land, so the sleep ends at the request rather than at its own
   expiry. OFF by default. It is a mechanism change on a CarbonLib
   floor, and one that has not had a metal pass may not be the thing a
   PowerBook silently depends on. */
void conn_set_wake(Boolean on);
Boolean conn_wake_is_on(void);
void conn_reset_wake_stats(void);

#include "loopstat.h"

typedef struct {
    LoopStat pass;          /* interval between conn_service passes */
    LoopStat wake;          /* T_DATA notification -> the read that took it */
    long data_events;       /* T_DATA notifications since the link came up */
    long wake_calls;        /* WakeUpProcess calls made */
    Boolean wake_enabled;
    Boolean notifier_live;  /* the notifier is installed and in data era */
    long sleep_ticks;       /* what the loop would sleep right now */
} ConnWakeStats;

void conn_wake_stats(ConnWakeStats *out);

/* Round-trip time of the last ping/pong in ms, or -1 if none yet. */
long conn_last_rtt_ms(void);

/* Send a ping immediately rather than waiting out kPingIntervalTicks -
   the Connection page's Test button, and the same send the scheduled
   heartbeat uses. A no-op without a connected session. The RTT it
   produces lands wherever conn_last_rtt_ms/conn_status already read it;
   this call only moves WHEN the next ping goes, not where its answer is
   reported. */
void conn_ping_now(void);

/* --- guest-initiated screenshot push ----------------------------------- */

/* Tells the host this machine's agent-access answer changed (agent.access),
   because hello stated it once and a tier changed since then would
   otherwise not reach the host until the link was rebuilt — leaving it
   enforcing a permission the person had already withdrawn.

   Call it AFTER the new tier is stored, never instead of storing it: this
   reports the fact, it does not carry it. Does nothing when no link is up,
   where the next hello is what says it. Call it through
   now_agent_access_set_tier rather than directly — that is the one place
   the tier changes, and so the one place that owes the host a word. */
void now_wire_announce_agent_access(void);

/* What THIS connection has been told about agent access, which is not the
   same question as what the tier is: they part company when a send did not
   happen (no link up, or a full control queue). False means this link has
   been told nothing, and `out` is untouched.

   The page shows the difference rather than assuming it away — and asks
   here rather than inferring it from watching the link come up, which is
   what it used to do. */
Boolean now_wire_agent_access_told(AgentAccessTier *out);

/* Browser request accepted by Web's guest-loopback listener. The host owns
   rendering; this only puts the bounded request on NOW's existing wire. */
int now_wire_web_request(const char *method, const char *target, long *id,
                         char *err, long cap);
void now_wire_web_cancel(long id);

/* Captures at the panel's depth and offers it to the host (capture.offer).
   Returns 0 once the offer is on the wire; -1 with a reason in err if the
   guest cannot offer right now. The outcome — accepted and sent, refused,
   or timed out — arrives later through the shot-note hook. */
int now_wire_offer_shot(char *err, long cap);

/* Offers a file to the host: offer, then the bytes if it says yes.
   0 = under way (the panel narrates the rest), -1 = err says why. */
int now_wire_send_file(const FSSpec *spec, char *err, long cap);

/* A send the host refused because something is already there. Wire
   code cannot ask a person (pump.h: a modal opened from a network
   callback nests inside whatever loop is already running), so it holds
   the staged bytes and raises this; the event loop asks and answers.
   Until it does, the send has no deadline — a question waits. */
Boolean now_wire_send_pending_replace(char *name, long cap);
void now_wire_send_resolve_replace(Boolean replace);

/* THE SAME QUESTION IN THE OTHER DIRECTION: somebody on the Mac dragged
   a file over here and this Macintosh already has one by that name. The
   pair above is the model, down to the reason — the offer arrives inside
   a pumped network callback, so it is left UNANSWERED and the question
   is raised for the event loop.

   The ordering is the product decision (Michelle, 2026-08-16): the
   person has already released, and no byte moves until they answer,
   because the unanswered offer is what holds the transfer. Release,
   then dialog, then bytes.

   Only a human's drop is asked about. An automated put with nobody at
   the machine keeps the old policy refusal, because inventing consent
   for it would be worse than refusing it. */
Boolean now_wire_put_pending_replace(char *name, long cap);
void now_wire_put_resolve_replace(Boolean replace);

/* --- browsing the other machine's share ---------------------------------
   Asking the same file.list the guest already answers. A listing is
   control-plane, so this works mid-transfer; only the answer is one at
   a time, and asking again replaces the question.

   The hook is called exactly once per request: with entries on success,
   or with error set and count 0 on a refusal or a silence. Names arrive
   DECODED to MacRoman - they are drawn and used as file names, and
   neither can hold anything else. */
typedef void (*ConnListing)(const char *path, const FileEntry *entries,
                            int count, Boolean more, long cursor,
                            const char *root, const char *error);
void conn_set_listing(ConnListing fn);

/* 0 once the question is on the wire; -1 with a reason in err. */
int now_wire_list_host(const char *path, long cursor, char *err, long cap);

/* --- pulling a file from the other machine -------------------------------
   Asks for one file and writes it into the downloads folder (prefs, or
   the Desktop) as the bytes arrive - never held whole in memory. The
   outcome arrives through the get-note hook. */
typedef void (*ConnGetNote)(const char *line);
void conn_set_get_note(ConnGetNote fn);

int now_wire_get_host(const char *path, const char *name,
                      char *err, long cap);

/* The inverted crossing: ask for the item the host published via
   continuity.offer, rather than a path this Mac names. Reuses the same
   pull machinery above whole - same one-transfer-wide gate, same
   progress, cancel and crc check - so a person watching the Files pane
   cannot tell the two apart once bytes start moving. 0 once
   continuity.grab is on the wire; -1 with a reason in err, including
   "nothing is being held out right now" when no offer is live.

   `id_out` (optional) receives the transfer id this ask started, for a
   caller that must later prove the file which landed is the file IT
   asked for rather than whatever the previous pull left behind — see
   now_wire_get_landed. */
int now_wire_get_offer(long *id_out, char *err, long cap);

/* The FSSpec a pull landed under, for `id` and no other. False when
   that transfer did not complete, or when the last one to complete was
   somebody else's.

   Every other caller is served by the get-note line, which says in
   words that a file arrived and where. This exists for the one caller
   that has to HAND THE FILE ON: the promise drag's send-data callback
   owes the Finder an FSSpec, and a sentence is not one. */
Boolean now_wire_get_landed(long id, FSSpec *spec_out);

/* DIAGNOSTIC. Why the last pull stopped, in the pull's OWN words: the
   call that refused and the code it returned.

   A pull that fails says so to a page, in a sentence written for a
   person ("X is already in Y"). The promise drag has no page: its
   caller sees only that nothing landed, and the slice-0 collision
   measurement spent a whole run unable to name the refusing layer
   because of it. This is that name, kept next to the failure rather
   than reconstructed from a note. Empty when the last pull completed. */
void now_wire_get_last_failure(char *out, long cap);

/* Where a PULL (file.get, the entry point above) actually lands.
   use=false (the default) means the downloads folder — byte-identical
   to every pull before this existed; use=true redirects it to the
   folder named by vref/dir, consumed at get_begin when the answer's
   file.begin arrives. Guest-side only; no contract change, the same
   reasoning now_wire_cloud_get_destination below already carries: this
   is a delivery the guest itself asked for, and the receiver is
   sovereign over where its own disk keeps it. */
void now_wire_get_destination(Boolean use, short vref, long dir);
Boolean now_wire_get_destination_get(short *vref, long *dir);

/* Which half of a pull is in flight. Asked and receiving-nothing-yet are
   different facts about the same machine, and one boolean could not tell
   them apart: a sender that has neither given a size nor delivered a
   byte looked exactly like a question nobody answered, so the pane had
   to infer from the counts and was late into Receiving by design. The
   wire knows; it says so. */
typedef enum {
    kWireGetNone = 0,
    kWireGetAsked,                    /* file.get is out, no answer yet */
    kWireGetReceiving                 /* file.begin seen; bytes landing */
} WireGetPhase;

/* True while a pull is in flight, so a window can show a bar. Every
   out-parameter is optional. */
Boolean now_wire_get_active(long *received, long *expected,
                            WireGetPhase *phase);

/* Stop the pull in flight: file.cancel to the other Mac (best effort),
   then abandon the receive here. 0 when a transfer was stopped, -1 with
   a reason in `err` when there was nothing to stop. A pull is never
   resumable, so the partial is deleted and nothing is left under the
   real name. Registered as the Files pane's canceller (files_pull.h).*/
int now_wire_get_cancel(char *err, long cap);

/* One-line progress reports for push transfers ("Sent to host (312 ms)").
   The Screenshots panel registers itself here; a NULL fn unhooks. */
typedef void (*ConnShotNote)(const char *line);
void conn_set_shot_note(ConnShotNote fn);

/* The same, for files the guest sends. A separate hook because it is a
   separate window: a file's progress reported into the Screenshots
   panel is indistinguishable from no report at all. */
typedef void (*ConnFileNote)(const char *line);
void conn_set_file_note(ConnFileNote fn);

/* --- asking about the other machine's cloud -----------------------------
   The cloud.* family: the modern machine's own iCloud, asked service
   by service. One direction by definition — this machine has no cloud
   to serve — and one question of each kind at a time; a second
   replaces the first, the browse rule.

   Replies arrive RAW through one hook and the iCloud page's store
   parses them (cloud_model.h): wire code correlates ids and nothing
   else, so the parsing half stays testable under the host cc. On an
   error the hook's `reply` is a plain MacRoman reason instead of a
   frame — kinds keep the two readings apart. */
typedef enum {
    kCloudAnswerReport = 0,           /* reply = the cloud.report frame */
    kCloudAnswerListing,              /* reply = the cloud.listing frame */
    kCloudAnswerCard,                 /* reply = the cloud.card frame */
    kCloudAnswerGetUnderWay,          /* reply = the file.offer frame */
    kCloudAnswerError                 /* reply = a reason, not a frame */
} CloudAnswerKind;
typedef void (*ConnCloudNote)(int kind, const char *reply);
void conn_set_cloud_note(ConnCloudNote fn);

/* Each returns 0 once the question is on the wire; -1 with a reason in
   err. A cloud.get's SUCCESS is not a cloud frame at all but the
   ordinary file.offer that follows into this machine's share; the hook
   reports it under way, and the Files machinery narrates the rest. */
int now_wire_cloud_services(char *err, long cap);
int now_wire_cloud_list(const char *service, long cursor,
                        char *err, long cap);
int now_wire_cloud_detail(const char *service, const char *item,
                          char *err, long cap);

/* True while a cloud.services/cloud.list/cloud.detail ask is awaiting
   its answer — the single slot the three share (a second ask replaces
   the first, above). The Contacts card prefetch (cloud_module.c)
   reads this before ever asking a cloud.detail of its own: prefetch
   traffic must be the only thing waiting on an idle wire, never
   layered under a page still loading or a person's own selection
   already in flight, and this is the one place that answer lives. */
Boolean now_wire_cloud_pending(void);

/* `size` is the contract's per-ask delivery size ("original",
   "fit1024", "fit640"), or NULL/"" to omit the field and take the
   host's configured default — the ask every guest before the field
   sent, byte for byte. */
int now_wire_cloud_get(const char *service, const char *item,
                       const char *size, char *err, long cap);

/* Where a cloud.get's answering offer lands. use=false (the default)
   means the share root — byte-identical to the pre-existing behavior;
   use=true redirects THAT offer's landing to the folder named by
   vref/dir through the pull path's entry point. Guest-side only, no
   contract change: the share bound governs what the sender may reach
   unbidden, and this delivery is one the guest asked for — the
   receiver is sovereign over its own disk. */
void now_wire_cloud_get_destination(Boolean use, short vref, long dir);
Boolean now_wire_cloud_get_destination_get(short *vref, long *dir);

/* EVERY inbound file, whichever lane carries it, read-only and in
   now_wire_get_active's shape: false when nothing is landing; otherwise
   fills what has arrived, what is expected, whether the receive answers
   our own cloud.get, and whether it is a PULL rather than a push. Every
   out-parameter is optional.

   Two lanes, one question, because the alternative is per-page wiring:
   the file.offer lane (a push, or a cloud.get's answer) and the
   file.get lane, whose UNATTENDED pulls — a continuity grab, whether
   `offer --take` sent it or a Finder drag promise did — have no page
   drawing them anywhere. An attended pull is left out: the page that
   asked for it reads now_wire_get_active and draws its own, and two
   windows reporting one transfer is worse than one (receive_progress.h
   makes the same argument for the Cloud page's downloads).

   `is_pull` exists because the two lanes stop differently:
   now_wire_get_cancel for a pull, now_wire_put_cancel for a push. A
   caller offering a person a Stop button must ask. */
Boolean now_wire_receive_active(long *received, long *expected,
                                Boolean *cloud_get,
                                char *name, long name_cap,
                                Boolean *is_pull);

/* The last inbound receive's one-line outcome ("Received IMG_1234.jpg"
   or why not) and its sequence number, which changes exactly when a
   receive ends — poll the number, read the line when it moved. This is
   the seam that lets a page replace "Receiving..." with how it went. */
long now_wire_receive_outcome(char *out, long cap);

/* Stop the receive in flight, from this side — now_wire_get_cancel one
   lane over: that one stops a pull we asked for, this one stops a push
   the host offered. file.cancel to the other Mac, then the same
   put_abort teardown an inbound file.cancel already runs, so the host
   hears the receive end in its own vocabulary (file.done ok:false
   "cancelled") rather than by the bytes stopping.

   0 when a receive was stopped, -1 with a reason in `err` when nothing
   was landing. The lane is one transfer wide, so it needs no id: there
   is only ever one receive this can mean. */
int now_wire_put_cancel(char *err, long cap);

/* --- one item as pixels (cloud.preview) ---------------------------------
   The photo preview: the host decodes, resizes and dithers; this side
   receives raw indexed rows over the bulk lane (preview.begin / bulk /
   preview.end, contract) and hands them to ONE hook as ONE settled
   answer — the batching rule: a preview lands as one delivery and one
   invalidation, never per bulk frame. On success `pixels` is filled
   and `fail_reason` NULL; on any failure (refusal, timeout, malformed
   begin, short transfer, lost link) `pixels` is NULL and the reason is
   plain MacRoman. The pixel buffer is WIRE-OWNED and valid only for
   the call: CopyBits it into your own GWorld before returning. */
typedef struct {
    long width;
    long height;
    long depth;                       /* 1 or 8, contract's enum */
    long row_bytes;
    long bytes;
    const unsigned char *pixels;      /* rows top-to-bottom */
} NowCloudPreviewPixels;
typedef void (*ConnCloudPreviewNote)(const NowCloudPreviewPixels *pixels,
                                     const char *fail_reason);
void conn_set_cloud_preview_note(ConnCloudPreviewNote fn);

/* Asks for one item as pixels fitting max_w x max_h at depth (1 or 8,
   cloud_preview_ask_depth's answer). One preview question at a time —
   unlike the ask kinds above this one cannot replace itself, because
   the answer is a bulk transfer already in flight; while one is
   pending or arriving this returns -1 and the view re-asks when the
   hook settles. */
int now_wire_cloud_preview(const char *service, const char *item,
                           long max_w, long max_h, long depth,
                           char *err, long cap);

/* --- talking to the other machine's model -------------------------------
   The chat.* family: the modern machine's model harness, asked one turn
   at a time. One direction by definition — this machine has no model to
   serve — and the conversation lives on the host, per connection, so a
   send carries only the turn just typed.

   A turn's answer STREAMS: many chat.delta frames, transient chat.status
   lines, then exactly one chat.result that never carries text. The
   pending turn therefore survives deltas and is cleared only by its
   result, a 60-second QUIET timeout (re-armed by every delta and
   status — status is the family's keep-alive while the model runs
   tools), or the link going away.

   Replies arrive RAW through one hook; chat_model.h parses. On kinds
   Error and Gap the `reply` is a plain MacRoman reason instead of a
   frame. The setter RETURNS the previous hook: the console verb borrows
   the stream for one turn and restores it, the exec-sink discipline. */
typedef enum {
    kChatAnswerProviders = 0,         /* reply = the providers catalog */
    kChatAnswerModels,                /* reply = one models page */
    kChatAnswerDelta,                 /* reply = the chat.delta frame */
    kChatAnswerStatus,                /* reply = the chat.status frame */
    kChatAnswerSwitch,
    kChatAnswerFollowUp,
    kChatAnswerResult,                /* reply = the chat.result frame */
    kChatAnswerGap,                   /* reply = a reason; turn continues */
    kChatAnswerError,                 /* reply = a reason; turn is over */
    kChatAnswerRoster,                /* reply = one saved-chats page */
    kChatAnswerStep,                  /* isolated command inspection */
    kChatAnswerTranscript,            /* reply = one history page */
    kChatAnswerProjects,              /* reply = one projects page */
    kChatAnswerSkills,                /* reply = one skillroster page */
    kChatAnswerQueued                 /* reply = host-owned pending item */
} ChatAnswerKind;
typedef void (*ConnChatNote)(int kind, const char *reply);
unsigned long now_wire_chat_epoch(void);
const char *now_wire_chat_desktop_mode(void);
ConnChatNote conn_set_chat_note(ConnChatNote fn);

/* Each returns 0 once the question is on the wire; -1 with a reason in
   err — including the local refusals that save a round trip: a send
   while a turn streams, or a prompt past the contract's prompt cap
   (chat_model.h mirrors it as kChatPromptMax).

   Discovery is two-step and LAZY (the contract's own words): providers
   first, then one selected provider's models a page at a time — the
   asker follows `more` with the next cursor. A send carries a model's
   REF from those pages, never its name: refs are host-minted and
   bounded, names are not (metal, 2026-08-02). */
int now_wire_chat_providers(char *err, long cap);
int now_wire_chat_model_page(const char *provider, long cursor,
                             char *err, long cap);
/* mode is "chat", "plan" or "build"; NULL or empty sends none, which
   the host reads as chat - the safe reading of silence. */
int now_wire_codex_send(const char *ref, const char *prompt, const char *model,
                         const char *review, const char *effort, char *err, long cap);
int now_wire_chat_send_mode(const char *ref, const char *prompt,
                            const char *mode, char *err, long cap);
int now_wire_chat_send(const char *ref, const char *prompt,
                       char *err, long cap);
int now_wire_chat_follow_up(const char *ref, const char *prompt, Boolean queue,
                            char *err, long cap);
int now_wire_chat_cancel(char *err, long cap);
int now_wire_chat_reset(const char *project, char *err, long cap);
/* The sessions half. Each answers exactly one frame, the models-page
   discipline: an ask carries its own cursor and the caller loops until
   the answer says there is no more. Nothing here transfers a
   transcript except now_wire_chat_history, and that one page at a
   time from the END. */
int now_wire_chat_sidebar(long cursor, const char *scope, const char *query,
                          const char *toggle, short width, Boolean hidden,
                          char *err, long cap);
int now_wire_chat_manage(const char *ref, const char *action, const char *name,
                         char *err, long cap);
int now_wire_chat_chats(long cursor, char *err, long cap);
int now_wire_chat_switch(const char *ref, Boolean directory, char *err, long cap);
int now_wire_chat_open(const char *ref, char *err, long cap);
int now_wire_chat_reply(const char *ref, const char *answer, char *err, long cap);
int now_wire_chat_view(long cursor, const char *view, const char *query, char *err, long cap);
int now_wire_chat_snapshot(long cursor, const char *revision, char *err, long cap);
int now_wire_chat_history(long cursor, char *err, long cap);
int now_wire_chat_projects(long cursor, Boolean codex, char *err, long cap);
/* The loadable-skills catalogue; a row's command is what a person
   types (or a popup inserts) into the prompt to load it. */
int now_wire_chat_skills(char *err, long cap);
/* The current saved chat has one host-owned pending prompt. `replace`
   stamps the selected model/mode/project; list and cancel name no item.
   `run` starts a normal streaming turn under its own request id. */
int now_wire_chat_queue(const char *op, const char *prompt,
                        const char *ref, const char *mode,
                        const char *project, char *err, long cap);
/* op is "select", "none" or "create"; ref names a project for select,
   name and home describe one for create. home is "host" or "guest" and
   the host REFUSES a create without it - see the contract. */
int now_wire_chat_project(const char *op, const char *ref,
                          const char *name, const char *home,
                          char *err, long cap);
Boolean now_wire_chat_turn_active(void);
/* True while an ASK (catalog, models page, roster, history, projects,
   open, project) is waiting for its answer. This family has ONE pending
   slot, so a caller that issues a second ask orphans the first: its
   answer reads as stale and its deadline goes with it. Ask this before
   adding one that nobody is waiting on. */
Boolean now_wire_chat_ask_pending(void);

/* --- asking the HOST to show one of its own windows ---------------------
   One direction by definition, the cloud and chat rule: the subject is
   a surface on the modern machine. `mirror` is the only name today.

   It exists because the Mirror is the HOST's rendering of THIS screen,
   and the person who wants it open is sitting here. Before this the
   only ways to open one in a running host were a click on that Mac and
   a launch flag, so anyone at this keyboard had no route at all.

   The note fires exactly once per ask: ok tells you what happened,
   reason is the host's own sentence, already MacRoman-expressible. A
   host too old for the family never answers, and the deadline turns
   that into "that Mac cannot show its Mirror" — a status line, not an
   error. */
typedef void (*ConnHostShowNote)(Boolean ok, const char *reason);
ConnHostShowNote conn_set_host_show_note(ConnHostShowNote fn);
int now_wire_host_show(const char *surface, char *err, long cap);
Boolean now_wire_host_show_pending(void);

/* Where a file the guest is sending has got to, so the panel can show a
   moving bar rather than a line that sits still for a minute. Returns
   false when nothing is being sent. */
typedef enum {
    kSendNothing = 0,
    kSendOffering,                    /* waiting for the host to answer */
    kSendSending                      /* bytes on the wire */
} SendPhase;
SendPhase now_wire_send_state(long *sent, long *total,
                              char *name, long name_cap);

/* Asks the host to open a live-stream bracket at the panel's depth. The
   bracket stays host-owned: the host answers stream.start (streaming
   begins) or declines; either lands via the shot-note hook. */
int now_wire_stream_request(char *err, long cap);

/* True while a stream bracket is open (either origin). */
Boolean now_wire_stream_active(void);

/* The active stream's negotiated minimum frame interval in ms: -1 when
   no stream is running, 0 when the host asked for no floor. Wire
   revision 1 makes this the HOST's number (stream.start); the guest
   only reports it. */
long now_wire_stream_interval_ms(void);

/* Ends the guest's current stream cleanly (stream.stopped, no reason). */
void now_wire_stream_stop(void);

/* --- exec: asking the far end for a line ---------------------------------

   For an interpreter running under exec.request that needs input mid-command
   - a confirmation, a "which one?", a name it cannot guess. Emits `prompt`
   (may be NULL) as exec.output, FLUSHES it so it actually leaves before the
   wait begins, and then pumps the wire until the host answers exec.input.

   Returns 1 with the line in `out`, or 0 - and 0 is an ordinary outcome, not
   an exception. It means one of: nothing is running under exec (a person at
   this Mac's own Console page is never prompted, because they would have no
   way to answer); the host cancelled; or the bounded wait expired. An
   interpreter MUST have an answer for 0 that does not involve asking again.

   THE WEDGE THIS IS SHAPED AROUND. This guest is cooperatively scheduled, so
   an unbounded wait here is a Mac that needs a power cycle - the `sertx`
   failure with a different cause. Hence: the wait is BOUNDED (30 s), it
   PUMPS rather than blocks so the machine stays alive and answerable
   throughout, and exec.cancel breaks it immediately. Untested on metal as of
   2026-07-28; docs/remote-console.md's checklist exercises this path
   deliberately and last. */
int now_exec_read_input(char *out, long cap, const char *prompt);

/* True while the exec this dispatch is running under has been told to
   stop. A verb that pumps for long stretches (chat's streamed turn is
   the one today) polls this so a host's exec.cancel ends the wait
   rather than outliving the exec that asked. False when nothing runs
   under exec — a person typing at this Mac's own console. */
Boolean now_wire_exec_cancelled(void);

#endif
