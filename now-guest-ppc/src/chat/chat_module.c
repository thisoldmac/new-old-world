#include "chat_module.h"
#include "chat_development.h"
#include "chat_editor.h"
#include "chat_drafts.h"
#include "../workshop/confirm.h"
#include "control_kind.h"

#include <stdio.h>
#include <string.h>

#include "chat_layout.h"
#include "chat_review.h"
#include "chat_typeset.h"
#include "chat_model.h"
#include "chat_workbench.h"
#include "chat_project_dialog.h"
#include "chat_sessions_view.h"
#include "../core/contract.h"
#include "../core/json.h"
#include "../core/pump.h"
#include "../core/wire.h"
#include "workshop_scene_text.h"

/* The Chat page: a transcript of pre-wrapped lines (the Console's
   shape - no variable-height rows anywhere in this application), a
   model popup rebuilt from the host's catalog, and a REAL edit-text
   control for the prompt - the Control Manager owns its pixels, caret
   and selection, so typing repaints nothing of ours. The model runs on
   the OTHER Mac; this page sends one turn and draws what streams back.
   All parsing lives in chat_model.c where the host cc can test it;
   this file is controls, rects and pixels.

   Wire replies arrive through chat_note() from inside the pump, which
   may itself be running under a tracking loop - so the note only
   mutates state and invalidates. Drawing happens in chat_draw() on the
   update event, from state alone - and the damage is per ROW: a chunk
   that only lengthens the open tail line invalidates that one line's
   rect, never the pane (metal, 2026-08-02: whole-pane damage per chunk
   read as flicker at streaming cadence).

   The prompt is CLASSIC TEXTEDIT, not an Appearance edit-text control,
   and the choice is measured, not taste: this window has no root
   control ON PURPOSE (workshop_window.c says why - embedding broke
   click routing in a WaitNextEvent app), so SetKeyboardFocus fails and
   the control CDEF's keys never arrive; the console's first field died
   of exactly this, and an emulator run of the control here (2026-08-02)
   typed into a field that stayed empty. TE needs no focus machinery:
   TEKey inserts and draws incrementally, TEClick places the caret and
   tracks selection, TEIdle blinks, TEActivate follows the window - the
   same text engine every classic dialog field is made of. */

/* 136 belongs to the Photos size pop-up, which landed on main first;
   these two moved up rather than silently sharing its ID. A duplicate
   'MENU' number is a resource-fork collision Rez does not have to
   report and the loser of which simply never appears. */
enum {
    kChatModelsMenuID = 137,
    kChatProvidersMenuID = 138,
    /* 139-142 are spoken for (Browser, View, two icon suites); these
       two took the next free pair rather than sharing, for the reason
       stated above. */
    kChatModeMenuID = 143,
    kChatProjectMenuID = 144,
    kChatSkillsMenuID = 145,
    kChatEffortMenuID = 146
};

static WindowRef g_owner;
static Rect g_body;                   /* kept for prompt-growth relayout */
static ChatLayoutRects g_r;
static Boolean g_layout_codex;
static int g_prompt_lines = 1;        /* TE line count, clamped, laid out */
static ControlRef g_more_btn;
static Boolean g_more;
static ControlRef g_provider_popup;
static ControlRef g_model_popup;
static ControlRef g_mode_popup;
static ControlRef g_effort_popup;
static char g_efforts[12][16];
static int g_effort_count, g_effort_sel;
static ControlRef g_project_popup;
static ControlRef g_skills_popup;
static ControlRef g_sidebar_toggle;
static ControlRef g_new_btn;
static ControlRef g_send_btn;
static ControlRef g_stop_btn;
static ControlRef g_latest_btn;
static ControlRef g_queue_cancel_btn;
static ControlRef g_scroll;
static ControlActionUPP g_scroll_action_upp;
static short g_font;

static ChatTranscript g_transcript;
/* Two-step, lazy: the provider popup holds the providers answer; the
   model popup holds ONLY the selected provider's models, asked when it
   is selected and accumulated page by page (the wire follows `more`
   from here). What a send carries is the selected row's REF. */
static ChatProviderRow g_providers[kChatMaxProviders];
static int g_provider_count;
static int g_provider_sel;
static ChatModelRow g_models[kChatMaxModels];
static int g_model_count;
static int g_model_sel = -1;
static char g_models_provider[25];    /* whose models are loading/loaded */
static Boolean g_models_loading;
static Boolean g_asked_catalog;

/* The sessions half of the page. Rosters are PAGES the host mints refs
   for, held only as long as the connection: a ref is a promise about
   one link, and reconnecting mints new ones. */
/* The extra slot holds an in-flight project draft, never a visible command. */
static ChatRosterRow g_chats[kChatMaxChats + 1];
static ControlRef g_harness, g_destination;
static char g_scope[9] = "restore";
static char g_query[81], g_toggle[9], g_folder_ref[9];
static short g_width = 220;
static Boolean g_managing;
static unsigned long g_activity_check;
static int g_focus_row = -1;
static char g_focus_ref[9];

static Boolean codex_sidebar(void)
{
    return !strcmp(g_scope, "codex");
}
static int g_chat_count;
static int g_chat_sel = -1;           /* index into g_chats, or -1 */
static int g_chat_top;                /* first visible sidebar row */
/* Three states, because "nobody has asked" and "asked and heard
   nothing back" are different things and only one of them is worth
   showing a person a spinner for. The wire declares an unanswered ask
   dead after 15 seconds (kChatAskTimeoutTicks) and reports it as
   kChatAnswerError; without this the panel sat on "(asking...)"
   forever, which reads as a hang and was exactly what the first build
   on metal showed. */
enum {
    kChatListIdle = 0,
    kChatListLoading = 1,
    kChatListUnanswered = 2
};
static int g_chats_state;
/* The page WANTS its listings; when it gets to ask for them is the
   wire's business. See ask_when_free. */
static Boolean g_want_lists;
static Boolean g_want_catalog;
static Boolean g_want_history;
static Boolean g_want_models;
/* The next roster answer REPLACES the rows rather than appending: set
   by every fresh ask, consumed by the first page. The rows themselves
   stay drawn until then — clearing them at the ask put "(asking...)"
   over a list the person was reading. */
static Boolean g_roster_restart;
static ChatProjectRow g_projects[kChatMaxProjects];
static int g_project_count;
/* The roster's restart rule, applied to the projects: the next answer
   REPLACES the rows, later pages of it append. */
static Boolean g_project_restart;
/* Refresh both NOW menus after filing or creating a project. */
static Boolean g_filing_project;
/* The loadable skills, listed once per connection: the catalogue is
   part of the app bundle over there and does not move under a running
   host. Choosing one TYPES its command into the prompt - visible,
   editable, sent by the person - so the popup adds no second loading
   path beside the slash the host already serves. */
static ChatSkillRow g_skills[kChatMaxSkills];
static int g_skill_count;
static Boolean g_want_skills;
/* Once per CONNECTION, and the contract says so in as many words: the
   guest never caches this roster across connections. So the ask is
   armed by the same shape as the catalog's — a flag set when the ask
   goes out and cleared, with the rows, when the link drops. */
static Boolean g_asked_skills;
static Boolean g_sidebar_shown = true;
/* What this turn may do. Build is NOT the default: the safe tier is the
   one that changes nothing, and the host reads an absent mode the same
   way — one rule, agreed on both sides rather than defaulted twice. */
static const char *const kChatModes[] = { "chat", "plan", "build" };
static const char *const kCodexModes[] = { "Ask", "Auto", "Bypass" };
static int g_codex_mode;
static int g_mode_sel;                /* index into kChatModes */
/* History paging: how many rows of the open chat have been taken from
   its newest end, and whether older ones remain. */
static ChatHistoryWindow g_history;
/* One saved viewport, shared by detail views and background refresh. */
static const char *g_view;
static char g_view_query[81];
static ChatTranscript g_back_transcript;
static ChatHistoryWindow g_back_history;
static ChatFollowState g_back_follow;
static int g_back_top;
static void leave_view(void);
static Boolean g_prefetch;
static Boolean g_jump_earlier;
static Boolean g_history_loading;
static Boolean g_probe, g_refresh_failed, g_resume, g_restore_page;
static unsigned long g_refresh_at, g_save_at, g_chat_epoch;
static char g_revision[37], g_anchor[37], g_turn_state[16];
static ChatDrafts g_drafts;
static Boolean g_drafts_loaded, g_dirty;
static int g_opening = -1;
static char g_next_chat[kChatRefMax + 1];
static char g_search;
/* Only text survives a disconnect. Recovery is explicit so no stale
   thread, destination or authority can follow the draft to a new host. */
static char g_recovery[kChatPromptMax + 1];
static Boolean g_uncertain;
static char g_last_sent[kChatPromptMax + 1];
static Boolean g_offline;
static char g_saved_prompt[kChatPromptMax + 1];
static char g_codex_prompt[kChatPromptMax + 1];
static char g_codex_ref[kChatRefMax + 1];
static short g_saved_start, g_saved_end;
static void find_in_page(void);
static Boolean g_reattached;
static char g_follow_up[8], g_desktop_wait[12];
static Boolean g_submitting;
static Boolean g_submitted_queue;
static char g_submitted[kChatPromptMax + 1];
static ChatHistoryRow g_history_rows[kChatHistoryRows];
static ChatReview g_request;
static ChatPanel g_panel;
static Boolean g_deciding, g_accepted, g_reply_waiting;
static const char *g_reply_hint;
static void submit_reply(void);
static int g_detail_page, g_choices;
enum { kDetails, kChoices, kDecline, kAccept, kPanelControls };
static ControlRef g_panel_btn[kPanelControls];
static void dismiss_request(const char *marker);
static void sync_panel(void);
static void detail_page(void);
static void reply_request(Boolean allow);
static char g_decision_ref[9], g_answer[513];

static ChatRosterRow g_thread;  /* Snapshot independent of directory paging. */

static Boolean in_codex(void)
{
    return g_thread.ref[0] != 0;
}

static Boolean reading_only(void)
{
    return strcmp(g_thread.origin, "archive") == 0;
}

static TEHandle g_te;                 /* the prompt; TE draws it */

static char g_status[128];            /* the transient chat.status line */
static ChatActivity g_activity;
static ChatPendingPrompt g_pending_prompt;
static Boolean g_want_queue_list;
static int g_queue_op;                /* 1 list, 2 replace, 3 cancel */
static Boolean g_queue_run_after_replace;
static char g_last_failure_call[17];
static char g_last_failure_marker[128];
static Boolean g_running_queue;
static Boolean g_running_queue_committed;
static Boolean g_streaming;
static Boolean g_visible;
/* A modal opened from this page PUMPS THE WIRE while it runs (pump.h),
   so a roster answer can land mid-dialog and rebuild a popup. The
   dialog owns the current port for its whole life and none of the
   Control Manager calls a rebuild makes take a port: Draw1Control,
   SetControlValue and HiliteControl would all paint our control into
   the DIALOG. So a rebuild does not run at all while one is up - it is
   owed, and the click that opened the dialog performs it on the way
   out, once, from the same state. */
static Boolean g_modal_up;

/* Scroll state, the Console's discipline: pinned to the newest line
   unless the person scrolled away, surviving module switches. */
static int g_top;
static ChatFollowState g_follow;

/* Idle caches: repaint only what changed, because during a transfer
   the loop runs unslept. */
static int g_shown_lines = -1;
static int g_drawn_rows;
static int g_shown_open_len = -1;
static char g_shown_status[128];
/* The band's own cache. A stream that rolls the ring moves the
   selection down with its rows, and that changes drawn pixels without
   changing the line count the caches above watch. */
static int g_shown_sel_lo = -1;
static int g_shown_sel_hi = -1;

/* --- small helpers ------------------------------------------------------ */

static void inval(const Rect *r)
{
    if (g_owner != NULL) {
        InvalWindowRect(g_owner, r);
    }
}

/* The page's shape, in one place. Every caller of the layout reads this
   rather than assembling its own spec — two spellings of "is the
   sidebar open" is how a click lands on a row a draw never made. */
static ChatLayoutSpec layout_spec(void)
{
    ChatLayoutSpec spec;

    spec.codex = codex_sidebar() || in_codex();
    spec.sidebar_width = g_width;
    spec.sidebar_shown = g_sidebar_shown;
    spec.prompt_lines = g_prompt_lines;
    return spec;
}

static void draw_at(short x, short y, const char *s)
{
    Str255 p;

    CopyCStringToPascal(s, p);
    MoveTo(x, y);
    DrawString(p);
}

static int visible_lines(void)
{
    return chat_layout_visible_lines(&g_r);
}

static long prompt_size(void);

static ChatPage g_page;
static ChatWidths g_widths;
static int g_open_length = -1;
static unsigned long g_dropped, g_shown_dropped;
static short g_mono;

static void reflow_activity(int top);

static void reset_page(void)
{
    chat_transcript_reset(&g_transcript);
    g_page.count = 0;
    g_page.show_steps = 0;
    g_page.literal = 0;
    g_open_length = -1;
    g_shown_lines = -1;
    g_dropped = g_shown_dropped = 0;
}

static void measure_font(unsigned char *widths, short font, short size, Style face)
{
    int i;
    TextFont(font);
    TextSize(size);
    TextFace(face);
    for (i = 0; i < 256; ++i) widths[i] = (unsigned char)CharWidth((short)i);
}

static int page_rows(void)
{
    int width = g_r.transcript.right - g_r.transcript.left - 40;
    int count = chat_transcript_count(&g_transcript);
    if (g_page.count != count || g_page.width != width
        || g_open_length != g_transcript.feed.open_len
        || g_dropped != g_transcript.dropped) {
        int first = g_page.count && g_dropped == g_transcript.dropped
                    ? g_page.count - 1 : 0;
        chat_page_fit(&g_page, &g_transcript, &g_widths, width, first);
        g_open_length = g_transcript.feed.open_len;
        g_dropped = g_transcript.dropped;
    }
    return g_page.start[g_page.count];
}

static int max_top(void)
{
    int lines = page_rows();
    int fit = visible_lines();

    return lines > fit ? lines - fit : 0;
}

static void sync_scrollbar(void)
{
    if (g_scroll == NULL) {
        return;
    }
    if (g_top > max_top()) g_top = max_top();
    if (GetControlMaximum(g_scroll) != max_top()) SetControlMaximum(g_scroll, (short)max_top());
    if (GetControlValue(g_scroll) != g_top) SetControlValue(g_scroll, (short)g_top);
}

static void invalidate_conversation(void)
{
    Rect pane = g_body;
    pane.left = g_r.transcript.left;
    inval(&pane);
}

static void inval_status(void)
{
    Rect row = g_r.status;
    row.right = g_r.send_button.right;
    inval(&row);
}

/* These setters can redraw even when the effective state is unchanged. */
static void set_visible(ControlRef control, Boolean visible, Boolean draw)
{
    if (IsControlVisible(control) != visible) SetControlVisibility(control, visible, draw);
}

static void set_title(ControlRef control, ConstStr255Param title)
{
    Str255 old;
    GetControlTitle(control, old);
    if (memcmp(old, title, title[0] + 1)) SetControlTitle(control, title);
}

static void set_hilite(ControlRef control, short part)
{
    if (GetControlHilite(control) != part) HiliteControl(control, part);
}

static void sync_latest_control(void)
{
    Str255 title;
    char latest[32];

    if (g_latest_btn == NULL) return;
    snprintf(latest, sizeof latest, "Latest%s%d",
             g_follow.unseen > 0 ? " " : "",
             g_follow.unseen > 0 ? g_follow.unseen : 0);
    if (g_follow.unseen == 0) strcpy(latest, "Latest");
    CopyCStringToPascal(latest, title);
    set_title(g_latest_btn, title);
    set_visible(g_latest_btn,
                         g_visible && (!g_follow.following || g_history.newer), true);
}

static Boolean desktop_owned(void);

static void sync_workbench_controls(void)
{
    Str255 title;

    Boolean stop = chat_show_stop(g_streaming, g_search != 0, prompt_size() > 0) && !*g_request.text;
    Boolean live = g_streaming && in_codex();

    sync_panel();
    if (g_stop_btn != NULL && !stop) set_visible(g_stop_btn, false, true);
    if (g_send_btn != NULL) {
        set_hilite(g_send_btn, (short)(g_search ? 0 : g_view ? (g_history_loading ? 255 : 0) : g_offline || (codex_sidebar() && !in_codex()) || reading_only() || g_history.newer
                      || g_history_loading || g_submitting
                      || (live ? !g_follow_up[0] : (in_codex() && g_models_loading))
                      ? 255 : 0));
        CopyCStringToPascal((g_search == 'k' || g_search == 'K') ? "Search" : g_search ? "Find" :
                            g_view ? "Back" : live ? (!strcmp(g_follow_up, "steer") ? "Steer"
                                   : !strcmp(g_follow_up, "queue") ? "Queue" : "Send")
                                 : g_streaming ? "Queue"
                                        : (g_pending_prompt.pending
                                           && prompt_size() == 0
                                           ? "Run Queue" : "Send"), title);
        set_title(g_send_btn, title);
        set_visible(g_send_btn, g_visible && !stop && (!*g_request.text || g_search || g_view), true);
    }
    if (g_stop_btn != NULL && stop) {
        CopyCStringToPascal(live && !strcmp(g_follow_up, "queue") ? "Detach" : "Stop", title);
        set_title(g_stop_btn, title);
        set_visible(g_stop_btn, g_visible, true);
    }
    sync_latest_control();
    inval_status();
    if (g_queue_cancel_btn != NULL) {
        CopyCStringToPascal(in_codex() ? "Earlier" : "Cancel Queue", title);
        set_title(g_queue_cancel_btn, title);
        set_visible(g_queue_cancel_btn, g_visible
            && (in_codex() ? g_history.more && !g_streaming && !g_history_loading
                           : g_pending_prompt.pending), true);
    }
}

/* Damage for transcript lines [from, to) in transcript coordinates,
   clipped to the rows the pane shows. The streaming path's whole point:
   one lengthened tail line invalidates one row's rect. */
static Boolean row_rect(int from, int to, Rect *r)
{
    int first, last;
    page_rows();
    if (from < 0 || from >= g_page.count || to <= from) return false;
    if (to > g_page.count) to = g_page.count;
    first = g_page.start[chat_page_damage_start(&g_page, &g_transcript, from)] - g_top;
    last = g_page.start[to] - g_top;
    if (first < 0) first = 0;
    if (last > visible_lines()) last = visible_lines();
    if (first >= last) return false;
    *r = g_r.transcript;
    ++r->left;
    --r->right;
    r->top += 4 + first * kChatLineHeight;
    r->bottom = r->top + (last - first) * kChatLineHeight;
    return true;
}

static void inval_rows(int from, int to)
{
    Rect r;
    if (row_rect(from, to, &r)) inval(&r);
}

/* --- transcript selection ------------------------------------------------
   Row-granular: anchor and extent are LINE indices into the ring, -1
   when nothing is selected. Rows rather than characters, because the
   ring stores pre-wrapped fixed-height lines and a row is the unit
   both the draw and the hit test already share. Copy emits the
   selected rows; no selection keeps the whole-page scene copy.

   The indices live in the TRANSCRIPT, not here, because they are only
   meaningful against one ring state: a stream that rolls the ring
   moves every surviving row down one, and a selection held out here
   stayed where it was and highlighted whatever arrived in its place. */
static int sel_anchor(void)
{
    return chat_transcript_sel_anchor(&g_transcript);
}

static int sel_extent(void)
{
    return chat_transcript_sel_extent(&g_transcript);
}

static Boolean has_selection(void)
{
    return sel_anchor() >= 0;
}

static int sel_lo(void)
{
    return sel_anchor() < sel_extent() ? sel_anchor() : sel_extent();
}

static int sel_hi(void)
{
    int hi = sel_anchor() > sel_extent() ? sel_anchor() : sel_extent();
    return hi < 0 ? -1 : chat_paragraph_end(&g_transcript, hi) - 1;
}

/* The band on screen now matches the state: either it was just drawn
   by the live tracking, or the damage for it is already queued. Idle
   compares against this, so recording it keeps a settled selection
   from costing a whole-pane repaint it does not need. */
static void note_selection_drawn(void);

static void clear_selection(void)
{
    if (has_selection()) {
        inval_rows(sel_lo(), sel_hi() + 1);
    }
    chat_transcript_clear_selection(&g_transcript);
    note_selection_drawn();
}

static void note_selection_drawn(void)
{
    g_shown_sel_lo = sel_lo();
    g_shown_sel_hi = sel_hi();
}

/* Which transcript line a local point lands on, or -1. Clamped to the
   rows the pane shows, so a drag past an edge selects to that edge
   rather than off into rows that are not drawn. */
static int transcript_line_at(Point local)
{
    int lines = page_rows();
    int fit = visible_lines();
    int row;

    if (lines == 0 || fit <= 0 || !PtInRect(local, &g_r.transcript)) {
        return -1;
    }
    row = (local.v - (g_r.transcript.top + 4)) / kChatLineHeight;
    if (row < 0) {
        row = 0;
    }
    if (row >= fit) {
        row = fit - 1;
    }
    row += g_top;
    if (row >= lines) {
        row = lines - 1;
    }
    return chat_page_source(&g_page, row);
}

/* InvertRect over transcript rows [from, to), clipped to the visible
   window - inval_rows's math, drawn immediately. Live-tracking
   feedback only; every update event reconstructs the same bands from
   the selection state in emit_transcript. */
static void invert_transcript_rows(int from, int to)
{
    Rect r;
    if (row_rect(from, to, &r)) InvertRect(&r);
}

/* --- the prompt (TextEdit) ----------------------------------------------- */

static void prompt_grew_or_shrank(void);

/* TextEdit erases to the current port background, which the surrounding
   Platinum window leaves gray even for incremental keyboard updates. */
static void begin_prompt(RGBColor *saved)
{
    RGBColor white = { 0xffff, 0xffff, 0xffff };
    GetBackColor(saved);
    RGBBackColor(&white);
    TextFont(g_font);
    TextSize(kChatTextSize);
    TextFace(normal);
}

static void prompt_key(short key)
{
    RGBColor saved;
    begin_prompt(&saved);
    if (key < 28 || key > 31) chat_editor_record(g_te);
    TEKey(key, g_te);
    if (g_choices && !g_search && (key < 28 || key > 31))
        SetControlValue(g_panel_btn[kChoices], 1);
    RGBBackColor(&saved);
    prompt_grew_or_shrank();
}

static void prompt_rects(Rect *view, Rect *dest)
{
    *view = g_r.input;
    InsetRect(view, 8, 6);
    /* Destination matches the view's width, so TE wraps at the well's
       edge; the well itself grows with the line count (layout), and
       past the cap TEAutoView scrolls the caret's line into sight. */
    *dest = *view;
}

static long prompt_size(void)
{
    return g_te != NULL ? (*g_te)->teLength : 0;
}

static long prompt_text(char *out, long cap)
{
    long len = prompt_size();
    CharsHandle chars;

    if (len > cap - 1) {
        len = cap - 1;
    }
    chars = g_te != NULL ? TEGetText(g_te) : NULL;
    if (chars == NULL) {
        len = 0;
    } else {
        HLock((Handle)chars);
        memcpy(out, *chars, (size_t)len);
        HUnlock((Handle)chars);
    }
    out[len] = '\0';
    return len;
}

static void prompt_clear(void)
{
    if (g_te == NULL) {
        return;
    }
    TESetText("", 0, g_te);
    inval(&g_r.input);                /* TESetText mutates, never draws */
    prompt_grew_or_shrank();          /* a grown well shrinks back */
}

static void prompt_set(const char *text)
{
    long len = text != NULL ? (long)strlen(text) : 0;

    if (g_te == NULL) return;
    if (len > kChatPromptMax) len = kChatPromptMax;
    TESetText(text != NULL ? text : "", len, g_te);
    TESetSelect(len, len, g_te);
    inval(&g_r.input);
    prompt_grew_or_shrank();
}

/* The host only supplies an opaque identity. Unsent text stays in
   Preferences, independent of both the connection and the editor cache. */
static void checkpoint_prompt(void)
{
    static char text[kChatPromptMax + 1];
    if (*g_anchor && !g_search && !g_request.question && prompt_size() <= kChatPromptMax) {
        prompt_text(text, sizeof text);
        if (chat_draft_update(&g_drafts, g_anchor, text)) g_dirty = true;
    }
    if (g_dirty && chat_drafts_save(&g_drafts)) g_dirty = false;
}

static void leave_conversation(void)
{
    dismiss_request(NULL);
    checkpoint_prompt();
    memset(&g_page.disclosure, 0, sizeof g_page.disclosure);
    g_anchor[0] = g_revision[0] = g_turn_state[0] = 0;
    g_probe = g_refresh_failed = false;
}

static void bind_snapshot(const char *reply)
{
    char anchor[37] = "";
    g_revision[0] = g_turn_state[0] = 0;
    now_json_find_string(reply, "revision", g_revision, sizeof g_revision);
    if (strspn(g_revision, "0123456789abcdefABCDEF-") != strlen(g_revision)) *g_revision = 0;
    now_json_find_string(reply, "state", g_turn_state, sizeof g_turn_state);
    if (!*g_anchor && now_json_find_string(reply, "anchor", anchor, sizeof anchor) && *anchor) {
        const char *saved;
        if (!g_drafts_loaded) { chat_drafts_load(&g_drafts); g_drafts_loaded = true; }
        strcpy(g_anchor, anchor);
        saved = chat_draft_read(&g_drafts, anchor);
        if (*saved && !prompt_size() && !g_search && !*g_request.text) prompt_set(saved);
    }
}

static void finish_search(void)
{
    if (!g_search) return;
    g_search = 0;
    prompt_set(g_saved_prompt);
    TESetSelect(g_saved_start, g_saved_end, g_te);
    TESelView(g_te);
    g_saved_prompt[0] = 0;
    sync_workbench_controls();
    inval_status();
}

/* A queue run is only a delivered turn once the host emits lifecycle or
   answer data for it. Until then the prompt stays in the composer: an older
   host's silence or a busy refusal is non-delivery, and must remain retryable.
   Once accepted, give the live transcript the same person's row that a
   reopened host transcript already carries. */
static void commit_running_queue_prompt(void)
{
    if (!g_running_queue || g_running_queue_committed
        || !g_pending_prompt.pending) {
        return;
    }
    chat_transcript_end_answer(&g_transcript);
    chat_transcript_add(&g_transcript, kChatLinePerson, "> ",
                        g_pending_prompt.prompt);
    chat_transcript_begin_answer(&g_transcript);
    g_running_queue_committed = true;
    chat_follow_latest(&g_follow);
    g_top = max_top();
    sync_scrollbar();
    inval(&g_r.transcript);
}

static void clear_queue_projection(void)
{
    memset(&g_pending_prompt, 0, sizeof g_pending_prompt);
    g_queue_op = 0;
    g_queue_run_after_replace = false;
    g_last_failure_call[0] = '\0';
    g_last_failure_marker[0] = '\0';
    sync_workbench_controls();
}

static void finish_turn(void)
{
    Boolean queued = g_running_queue;

    g_streaming = false;
    g_desktop_wait[0] = g_follow_up[0] = 0;
    g_running_queue = false;
    g_running_queue_committed = false;
    if (queued) g_want_queue_list = true;
    sync_workbench_controls();
}

static void scroll_to(int top, Boolean from_person)
{
    int limit = max_top();

    if (from_person && !g_history_loading && !g_streaming && !g_want_history
        && g_opening < 0 && !g_submitting) {
        if (top < g_top && top <= visible_lines() && g_history.more) {
            g_history.forward = 0;
            g_want_history = true;
        } else if (top > g_top && top >= limit - visible_lines() && g_history.newer) {
            g_history.forward = g_history.newer < kChatHistoryRows
                ? g_history.newer : kChatHistoryRows;
            g_want_history = true;
        }
    }
    if (top < 0) {
        top = 0;
    }
    if (top > limit) {
        top = limit;
    }
    if (from_person) {
        if (top >= limit && !g_history.newer) chat_follow_latest(&g_follow);
        else chat_follow_browse(&g_follow);
        sync_latest_control();
        inval_status();
    }
    if (top == g_top) {
        return;
    }
    g_top = top;
    sync_scrollbar();
    inval(&g_r.transcript);
}

/* --- the two popups ------------------------------------------------------ */

static MenuRef popup_menu(ControlRef popup, short fallback_id)
{
    MenuRef menu = NULL;
    Size got = 0;

    if (popup != NULL
        && GetControlData(popup, kControlEntireControl,
                          kControlPopupButtonMenuHandleTag,
                          sizeof menu, (Ptr)&menu, &got) == noErr
        && got == (Size)sizeof menu && menu != NULL) {
        return menu;
    }
    return GetMenuHandle(fallback_id);
}

static void fill_menu_item(MenuRef menu, short item, const char *text,
                           Boolean enabled)
{
    Str255 label;

    /* Appended as a placeholder then renamed: AppendMenu interprets
       metacharacters, and a label is data, not a menu program. */
    CopyCStringToPascal("x", label);
    AppendMenu(menu, label);
    CopyCStringToPascal(text, label);
    SetMenuItemText(menu, item, label);
    if (!enabled) {
        DisableMenuItem(menu, item);
    }
}

static void rebuild_provider_popup(void)
{
    MenuRef menu = popup_menu(g_provider_popup, kChatProvidersMenuID);
    int i;

    if (g_modal_up) {
        return;                       /* a dialog owns the port */
    }
    if (menu == NULL) {
        strcpy(g_status, "A popup menu resource is missing (138)");
        return;
    }
    if (g_provider_sel >= g_provider_count) {
        g_provider_sel = 0;
    }
    while (CountMenuItems(menu) > 0) {
        DeleteMenuItem(menu, 1);
    }
    for (i = 0; i < g_provider_count; ++i) {
        const ChatProviderRow *row = &g_providers[i];
        char text[64];

        if (strcmp(row->state, "serving") == 0) {
            snprintf(text, sizeof text, "%.40s", row->label);
        } else {
            snprintf(text, sizeof text, "%.30s (%.14s)",
                     row->label, row->state);
        }
        fill_menu_item(menu, (short)(i + 1), text,
                       strcmp(row->state, "serving") == 0);
    }
    if (g_provider_count == 0) {
        fill_menu_item(menu, 1, "(none)", true);
    }
    if (g_provider_popup != NULL) {
        SetControlMaximum(g_provider_popup, CountMenuItems(menu));
        SetControlValue(g_provider_popup, (short)(g_provider_sel + 1));
        if (g_visible && !in_codex() && g_more) {
            Draw1Control(g_provider_popup);
        }
    }
}

static Boolean desktop_owned(void)
{
    /* A live Desktop turn can steer while Desktop still owns settings. */
    if (in_codex() && g_streaming && !strcmp(g_follow_up, "queue")) return true;
    return in_codex() && g_model_sel >= 0 && g_model_sel < g_model_count
        && g_models[g_model_sel].desktop;
}

static void sync_mode_popup(void);

static void rebuild_effort_popup(void)
{
    MenuRef menu = popup_menu(g_effort_popup, kChatEffortMenuID);
    ChatModelRow *model = g_model_sel >= 0 && g_model_sel < g_model_count
        ? &g_models[g_model_sel] : NULL;
    Boolean desktop = desktop_owned();
    int i;
    g_effort_count = 0;
    g_effort_sel = 0;
    if (!menu) return;
    while (CountMenuItems(menu)) DeleteMenuItem(menu, 1);
    if (model && in_codex()) {
        g_effort_count = chat_efforts(model, g_efforts, 12);
        for (i = 0; i < g_effort_count; ++i) {
            char title[16];
            strcpy(title, g_efforts[i]);
            title[0] = (char)(title[0] - 'a' + 'A');
            if (!strcmp(title, "Xhigh")) strcpy(title, "Extra High");
            fill_menu_item(menu, i + 1, title, true);
            if (!strcmp(model->effort, g_efforts[i])) g_effort_sel = i;
        }
    }
    if (!g_effort_count || (desktop && strcmp(model->effort, g_efforts[g_effort_sel]))) {
        while (CountMenuItems(menu)) DeleteMenuItem(menu, 1);
        fill_menu_item(menu, 1, desktop && model->effort[0] ? model->effort : "Default", false);
        g_effort_count = g_effort_sel = 0;
    }
    SetControlMaximum(g_effort_popup, CountMenuItems(menu));
    SetControlValue(g_effort_popup, g_effort_sel + 1);
    set_hilite(g_effort_popup, desktop || g_effort_count < 2 ? 255 : 0);
    set_hilite(g_model_popup, desktop ? 255 : 0);
    sync_mode_popup();
    if (g_visible && in_codex()) Draw1Control(g_effort_popup);
}

static void rebuild_model_popup(void)
{
    MenuRef menu = popup_menu(g_model_popup, kChatModelsMenuID);
    int i;

    if (g_modal_up) {
        return;                       /* a dialog owns the port */
    }
    if (menu == NULL) {
        strcpy(g_status, "A popup menu resource is missing (137)");
        return;
    }
    if (g_model_sel >= g_model_count) {
        g_model_sel = g_model_count > 0 ? 0 : -1;
    }
    if (g_model_sel < 0 && g_model_count > 0) {
        g_model_sel = 0;
    }
    /* The empty transcript labels the model catalog's readiness. */
    if (chat_transcript_count(&g_transcript) == 0) {
        inval(&g_r.transcript);
    }
    while (CountMenuItems(menu) > 0) {
        DeleteMenuItem(menu, 1);
    }
    for (i = 0; i < g_model_count; ++i) {
        fill_menu_item(menu, (short)(i + 1), g_models[i].label, true);
    }
    if (g_model_count == 0) {
        fill_menu_item(menu, 1,
                       g_models_loading ? "(asking...)"
                                        : "(pick a provider)",
                       false);
    }
    rebuild_effort_popup();
    if (g_model_popup != NULL) {
        SetControlMaximum(g_model_popup, CountMenuItems(menu));
        SetControlValue(g_model_popup,
                        (short)(g_model_sel >= 0 ? g_model_sel + 1 : 1));
        if (g_visible && !g_more) {
            Draw1Control(g_model_popup);
        }
    }
}

/* The skills pop-up: item 1 is the label the closed popup shows, the
   rows are the commands. Dimmed until the roster arrives - an empty
   menu that drops down to nothing reads as a broken control. */
static void rebuild_skills_popup(void)
{
    MenuRef menu = popup_menu(g_skills_popup, kChatSkillsMenuID);
    int i;

    if (g_modal_up) {
        return;                       /* a dialog owns the port */
    }
    if (menu == NULL) {
        return;
    }
    while (CountMenuItems(menu) > 0) {
        DeleteMenuItem(menu, 1);
    }
    fill_menu_item(menu, 1, "Skills", true);
    for (i = 0; i < g_skill_count; ++i) {
        fill_menu_item(menu, (short)(i + 2), g_skills[i].command, true);
    }
    if (g_skills_popup != NULL) {
        SetControlMaximum(g_skills_popup, CountMenuItems(menu));
        SetControlValue(g_skills_popup, 1);
        set_hilite(g_skills_popup,
                      (short)(g_skill_count > 0 ? 0 : 255));
        if (g_visible && !in_codex() && g_more) {
            Draw1Control(g_skills_popup);
        }
    }
}

/* New Chat chooses a destination without moving the open conversation.
   Codex supplies its own projectless draft as the first row. */
static void select_destination(const char *ref)
{
    int i;
    if (!strcmp(ref, "none")) ref = "";
    if (ref != g_folder_ref) strcpy(g_folder_ref, ref);
    /* Browsing another folder sets the next New Chat destination. The
       composer must still show the workspace that will receive Send. */
    if (in_codex()) ref = g_thread.project;
    if (!g_destination) return;
    for (i = 0; i < g_project_count; ++i)
        if (!strcmp(g_projects[i].ref, ref)) break;
    i = i == g_project_count ? 1 : i + (codex_sidebar() ? 1 : 2);
    if (GetControlValue(g_destination) != i) SetControlValue(g_destination, i);
}

static void rebuild_destination(void)
{
    MenuRef menu = popup_menu(g_destination, 148);
    int i, item = 1;
    Str255 before = {0}, after = {0};
    if (!menu || g_modal_up) return;
    if (GetControlValue(g_destination) > 0 && GetControlValue(g_destination) <= CountMenuItems(menu))
        GetMenuItemText(menu, GetControlValue(g_destination), before);
    while (CountMenuItems(menu)) DeleteMenuItem(menu, CountMenuItems(menu));
    fill_menu_item(menu, item++, "Don't work in a project", true);
    for (i = codex_sidebar() ? 1 : 0; i < g_project_count; ++i)
        fill_menu_item(menu, item++, g_projects[i].label, !codex_sidebar() || g_projects[i].draft[0]);
    if (GetControlMaximum(g_destination) != item - 1) SetControlMaximum(g_destination, item - 1);
    select_destination(g_folder_ref);
    GetMenuItemText(menu, GetControlValue(g_destination), after);
    if (g_visible && !g_more && memcmp(before, after, after[0] + 1)) inval(&g_r.destination);
    set_hilite(g_destination, codex_sidebar() && !g_project_count ? 255 : 0);
}

/* The project pop-up: "No project" first, always, then the host's
   roster. Item 1 is the decline, so a person can always get out of a
   project without finding one to switch to. */
static void rebuild_project_popup(void)
{
    MenuRef menu = popup_menu(g_project_popup, kChatProjectMenuID);
    int i;
    int current = 0;

    if (g_modal_up) {
        return;                       /* a dialog owns the port */
    }
    if (menu == NULL) {
        return;
    }
    while (CountMenuItems(menu) > 0) {
        DeleteMenuItem(menu, 1);
    }
    if (codex_sidebar()) {
        rebuild_destination();
        return;
    }
    fill_menu_item(menu, 1, "No project", true);
    for (i = 0; i < g_project_count; ++i) {
        char text[64];

        /* Where its code lives, on the row that chooses it. "here" is
           this machine, because at this keyboard "guest" is a word
           about somebody else's. */
        if (strcmp(g_projects[i].home, "guest") == 0) {
            snprintf(text, sizeof text, "%.40s (here)", g_projects[i].label);
        } else if (strcmp(g_projects[i].home, "host") == 0) {
            snprintf(text, sizeof text, "%.40s (Other Mac)",
                     g_projects[i].label);
        } else {
            snprintf(text, sizeof text, "%.40s", g_projects[i].label);
        }
        fill_menu_item(menu, (short)(i + 2), text, true);
        if (g_projects[i].current) {
            current = i + 1;
        }
    }
    select_destination(current ? g_projects[current - 1].ref : "");
    rebuild_destination();
    /* Last, after a separator: the one row that is a verb. */
    fill_menu_item(menu, (short)(g_project_count + 2), "-", false);
    fill_menu_item(menu, (short)(g_project_count + 3),
                   "New Project...", true);
    if (g_project_popup != NULL) {
        SetControlMaximum(g_project_popup, CountMenuItems(menu));
        SetControlValue(g_project_popup, (short)(current + 1));
        if (g_visible && !in_codex() && g_more) {
            Draw1Control(g_project_popup);
        }
    }
}

/* Ask for the saved chats, from the top. The roster is metadata, so
   this is cheap enough to re-ask whenever the list could have moved -
   after a send, a new chat, or a filing. */
static int sidebar_page(long cursor, char *err, long cap)
{
    Boolean restore = chat_restore_sidebar(g_scope, cursor, g_query, g_chats, g_chat_count);
    int rc = now_wire_chat_sidebar(cursor, restore ? "restore" : g_scope, g_query, cursor ? "" : g_toggle,
                                   g_width, !g_sidebar_shown, err, cap);
    if (!rc) {
        g_toggle[0] = 0;
        g_restore_page = restore;
    }
    return rc;
}

static void ask_chats(void)
{
    char err[96];

    if (sidebar_page(0, err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        g_chats_state = kChatListUnanswered;
        inval_status();
        if (!chat_sessions_view_available()) inval(&g_r.sidebar);
        return;
    }
    g_roster_restart = true;
    g_chats_state = kChatListLoading;
}

static void ask_catalog(void);
static void ask_history(void);
static void ask_models(void);
static void run_queue(void);
static void open_chat(int row);
static void opened_chat(int row);
static void open_visible_chat(int row);

/* A paged roster can reorder between a click and the next free ask. */
static int pending_chat_row(void)
{
    int i;
    for (i = 0; i < g_chat_count; ++i)
        if (!strcmp(g_chats[i].ref, g_next_chat)) return i;
    return -1;
}
static void choose_project(void);
static void begin_now_chat(void);
static Boolean g_resetting;

static void apply_layout(void);

static void composer_controls(void)
{
    Boolean show = g_visible && (!codex_sidebar() || in_codex());
    Str255 label;
    CopyCStringToPascal(g_more ? "Done" : "More", label);
    set_title(g_more_btn, label);
    set_visible(g_destination, g_visible && !g_more, true);
    set_visible(g_more_btn, show && !in_codex(), true);
    set_visible(g_model_popup, show && !g_more, true);
    set_visible(g_effort_popup, show && in_codex() && !g_more, true);
    set_visible(g_mode_popup, show && !g_more, true);
    set_visible(g_provider_popup, show && g_more, true);
    set_visible(g_project_popup, show && g_more, true);
    set_visible(g_skills_popup, show && g_more, true);
}

static void want_models(void);

static void show_settings(void)
{
    static const char *const ordinary[] = { "Chat", "Plan", "Build" };
    MenuRef menu = popup_menu(g_mode_popup, kChatModeMenuID);
    int i;
    g_more = false;
    if (menu != NULL) {
        for (i = 0; i < 3; i++) {
            Str255 title;
            CopyCStringToPascal(in_codex() ? kCodexModes[i] : ordinary[i], title);
            SetMenuItemText(menu, i + 1, title);
        }
        SetControlValue(g_mode_popup, (short)(1 + (in_codex() ? g_codex_mode : g_mode_sel)));
        sync_mode_popup();
    }
    if (g_provider_count && g_provider_sel >= 0 && g_provider_sel < g_provider_count
        && strcmp(g_models_provider, in_codex() ? "codex" : g_providers[g_provider_sel].provider))
        want_models();
    if (layout_spec().codex != g_layout_codex) apply_layout();
    chat_sessions_view_show(g_visible && g_r.sidebar_visible > 0);
    composer_controls();
    sync_workbench_controls();
}

/* Every listing this page wants is recorded as a WANT and issued here,
   one at a time, only when the wire's single ask slot is free. The
   want sites used to call the wire directly, and a second ask ORPHANS
   the first: its answer arrives carrying a kind the pending no longer
   names, is dropped as stale, and the deadline that would have
   reported the silence goes with it — so the sidebar reads
   "(asking...)" forever. Measured three ways on the emulator
   (2026-08-19): the projects ask stomping the roster, the catalog ask
   stomping it, and New Chat stomping its own reset. */
static void ask_when_free(void)
{
    if (now_wire_chat_ask_pending()) return;
    /* A want is CONSUMED only by an ask that can be issued. Down here
       is the one place that knows whether it can, so the connection
       gate belongs here and applies to every want alike: three of them
       used to clear the flag and then send into a dead link, which
       spends the want on nothing and leaves the page with an empty
       transcript and no listings and nothing left to re-arm them. */
    if (conn_phase() != kConnConnected) {
        return;                       /* every want survives the drop */
    }
    if (g_reply_waiting) {
        submit_reply();
        return;
    }
    if (*g_next_chat && g_chats_state != kChatListLoading && g_opening < 0
        && !g_submitting && !g_history_loading) {
        int row = pending_chat_row();
        g_next_chat[0] = 0;
        if (row >= 0) open_chat(row);
        else {
            chat_sessions_view_select(g_chat_sel);
            strcpy(g_status, "Thread no longer listed.");
            inval_status();
        }
        return;
    }
    if (now_wire_chat_turn_active()) {
        /* Rejoining clears the previous thread's settings. The model
           catalog uses the ask slot, independent of the live stream. */
        if (in_codex() && g_want_models) {
            g_want_models = false;
            ask_models();
            return;
        }
        if (g_want_lists && g_chats_state != kChatListLoading) {
            g_want_lists = false;
            ask_chats();
        }
        return;
    }
    if (g_want_history) {
        /* First: the person just opened a chat and is looking at an
           empty transcript. */
        g_want_history = false;
        ask_history();
        return;
    }
    if (g_want_catalog) {
        g_want_catalog = false;
        ask_catalog();
        return;
    }
    if (g_want_models) {
        g_want_models = false;
        ask_models();
        return;
    }
    if (g_want_lists) {
        if (g_chats_state == kChatListLoading) {
            return;                   /* a roster page is already in flight */
        }
        g_want_lists = false;
        ask_chats();
        return;
    }
    if (g_want_skills) {
        char err[96];

        g_want_skills = false;
        if (now_wire_chat_skills(err, sizeof err) == 0) {
            g_asked_skills = true;
        }
        return;
    }
    /* Last on purpose: an older host ignores this additive family for the
       full ask timeout, which must not hide its established Chat catalog. */
    if (g_want_queue_list && !in_codex()) {
        char err[96];

        if (now_wire_chat_queue("list", NULL, NULL, NULL, NULL,
                                err, sizeof err) == 0) {
            g_want_queue_list = false;
            g_queue_op = 1;
        }
        return;
    }
    /* Lowest priority. Never shift the origin of a scrolled window. */
    if (in_codex() && !strcmp(g_thread.role, "thread") && !g_streaming &&
        !g_view && !g_search && !*g_request.text && !g_submitting && !g_history_loading &&
        g_opening < 0 && g_follow.following && !g_history.newer &&
        (long)(TickCount() - g_refresh_at) >= 0) {
        char err[96];
        g_refresh_at = TickCount() + 300;
        if (!now_wire_chat_snapshot(0, g_revision, err, sizeof err)) {
            memset(&g_back_history, 0, sizeof g_back_history);
            g_probe = g_history_loading = true;
        }
    }
}

/* Ask for the projects, from the top. The rows are REPLACED by the
   first page of the answer, not emptied at the ask: an ask that is
   refused - and with one slot for the whole family they often are -
   would otherwise leave a count of zero under a menu still showing the
   old rows, and a click then maps an existing project onto the item
   number the New Project verb sits at. The roster's restart flag is
   the pattern; this is the same one. */
static void ask_projects(void)
{
    char err[96];

    if (now_wire_chat_projects(0, codex_sidebar(), err, sizeof err) != 0) {
        return;                       /* the popup simply stays as it was */
    }
    g_project_restart = true;
}

static void reset_history(void)
{
    memset(&g_history, 0, sizeof g_history);
    g_prefetch = g_jump_earlier = false;
}

static void ask_history(void)
{
    char err[96];

    long cursor = chat_history_cursor(&g_history);
    int rc = g_view ? now_wire_chat_view(cursor, g_view, g_view_query, err, sizeof err)
                    : now_wire_chat_snapshot(cursor, cursor ? g_revision : "", err, sizeof err);
    if (rc == 0) {
        g_history_loading = true;
        if (!g_history.taken) {
            strcpy(g_status, "Loading conversation...");
            g_prefetch = true;
            sync_workbench_controls();
        }
    } else {
        g_history.forward = 0;
        g_prefetch = g_jump_earlier = false;
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
    }
}

/* Probes run only in the conversation, so the detail view's back buffer
   is free. Keep the displayed revision usable until every page is ready. */
static void receive_refresh(const char *reply, int n, Boolean more)
{
    char err[96], revision[37];
    int room = kChatMaxLines - g_back_history.taken;
    g_probe = false;
    if (!g_follow.following || g_view || g_search || g_streaming || g_history.newer
        || *g_next_chat || has_selection()) return;
    if (g_refresh_failed || n < 0) inval_status();
    g_refresh_failed = n < 0;
    if (!g_back_history.taken && now_json_find_bool(reply, "unchanged", 0)) {
        bind_snapshot(reply);
        return;
    }
    if (n <= 0) return;
    if (!g_back_history.taken) chat_transcript_reset(&g_back_transcript);
    if (room > n) room = n;
    chat_history_merge(&g_back_history, &g_back_transcript, g_history_rows + n - room,
                       room, more || room < n);
    if (more && chat_history_prefetch(&g_back_transcript)) {
        if (!now_json_find_string(reply, "revision", revision, sizeof revision)
            || !*revision || strspn(revision, "0123456789abcdefABCDEF-") != strlen(revision)
            || now_wire_chat_snapshot(g_back_history.taken, revision, err, sizeof err)) {
            g_refresh_failed = true;
            inval_status();
        } else g_probe = g_history_loading = true;
        return;
    }
    bind_snapshot(reply);
    reset_page();
    chat_transcript_copy(&g_transcript, &g_back_transcript);
    g_history = g_back_history;
    g_refresh_at = TickCount() + 300;
    g_top = max_top();
    g_shown_lines = chat_transcript_count(&g_transcript);
    sync_scrollbar();
    sync_workbench_controls();
    inval(&g_r.transcript);
}

/* Anchor the actual wrapped line, not just its source paragraph. When
   the page starts in a continued paragraph, measure from its end. */
static void receive_history(const char *reply)
{
    int more = 0, n = chat_parse_history(reply, g_history_rows, kChatHistoryRows, &more);
    int anchor = chat_page_source(&g_page, g_top);
    int offset = anchor < 0 ? 0 : g_top - g_page.start[anchor];
    int below = anchor < 0 ? 0 : g_page.start[anchor + 1] - g_top;
    Boolean first = !g_history.taken, forward = g_history.forward > 0;
    Boolean joined = !forward && anchor == 0 && g_transcript.count && g_transcript.continued[0];
    int shift;

    g_history_loading = false;
    if (g_probe) {
        receive_refresh(reply, n, more);
        return;
    }
    if (first && !g_view && n >= 0) {
        bind_snapshot(reply);
        g_refresh_at = TickCount() + 300;
        g_refresh_failed = false;
    }
    if (first) g_status[0] = 0;
    if (n <= 0) {
        if (n < 0 || more || forward) strcpy(g_status, "Could not load messages.");
        else g_history.more = false;
        g_history.forward = 0;
        g_prefetch = g_jump_earlier = false;
        if (first) inval(&g_r.transcript);
        inval_status();
        sync_workbench_controls();
        return;
    }
    if (first) { reset_page(); g_page.literal = g_page.show_steps = g_view != NULL; }
    if (g_prefetch && n > kChatMaxLines - g_transcript.count) {
        int room = kChatMaxLines - g_transcript.count;
        shift = chat_history_merge(&g_history, &g_transcript, g_history_rows + n - room, room, true);
    } else {
        shift = chat_history_merge(&g_history, &g_transcript, g_history_rows, n, more);
    }
    if (first && g_view && !strcmp(g_view, "setup")) {
        char report[160];
        chat_development_report(report, sizeof report);
        chat_transcript_add(&g_transcript, kChatLineModel, "", report);
    }
    if (g_history.forward) {
        g_want_history = true;
        return;
    }
    g_page.count = 0;
    page_rows();
    if (first || (g_prefetch && g_follow.following)) {
        chat_follow_latest(&g_follow);
        g_top = max_top();
    } else {
        int old = anchor + shift;
        chat_follow_browse(&g_follow);
        if (old < 0) g_top = 0;
        else if (old >= g_page.count) g_top = max_top();
        else if (joined) {
            old = chat_paragraph_start(&g_transcript, old);
            g_top = g_page.start[old + 1] - below;
        } else g_top = g_page.start[old] + offset;
        if (g_jump_earlier) g_top -= visible_lines() - 1;
        if (g_top < 0) g_top = 0;
    }
    g_jump_earlier = false;
    g_prefetch = g_prefetch && g_history.more && chat_history_prefetch(&g_transcript);
    g_want_history = g_prefetch;
    /* Prepending above the viewport changes only the scroll range,
       unless it rewraps the first visible paragraph. */
    if (first || !g_follow.following || anchor <= 0 || g_top == 0)
        inval(&g_r.transcript);
    g_shown_lines = chat_transcript_count(&g_transcript);
    sync_scrollbar();
    if (first || !g_prefetch) sync_workbench_controls();
}

/* The mode popup is a PROMISE about what a turn may do, so it follows
   the selected provider's reach rather than standing on its own. A
   text-only relay gets a dimmed popup and a status line saying why —
   offering Build to a model with no hands is the thing that sent a
   person into build mode against a model that could not build (metal,
   2026-08-19). */
static void sync_mode_popup(void)
{
    Boolean has_tools = true;

    if (g_provider_sel >= 0 && g_provider_sel < g_provider_count) {
        has_tools = strcmp(g_providers[g_provider_sel].tools, "none") != 0;
    }
    if (g_mode_popup == NULL) {
        return;
    }
    if (in_codex()) {
        MenuRef mode = popup_menu(g_mode_popup, kChatModeMenuID);
        Str255 title;
        CopyCStringToPascal(desktop_owned() ? "Desktop" : kCodexModes[0], title);
        if (mode) SetMenuItemText(mode, 1, title);
        SetControlValue(g_mode_popup, desktop_owned() ? 1 : g_codex_mode + 1);
        set_hilite(g_mode_popup, desktop_owned() ? 255 : 0);
        if (g_visible) Draw1Control(g_mode_popup);
        return;
    }
    set_hilite(g_mode_popup, (short)(has_tools ? 0 : 255));
    if (!has_tools) {
        /* Chat is what the host will run for it anyway: a turn with no
           tools is the tier that changes nothing, whatever this popup
           was left showing. */
        g_mode_sel = 0;
        SetControlValue(g_mode_popup, 1);
    }
}

/* Want the selected provider's models. Lazy by design: nothing is
   listed until somebody selects it — and split in two like every other
   listing on this page, because the ask is refused while any other one
   is in flight. What is TRUE the moment a person picks a provider
   happens here (the models on the menu are not this provider's); the
   ask itself waits for the wire's single slot. Sending from here meant
   picking a provider during any in-flight listing was refused, and the
   popup stayed empty with nothing to retry it — a hole the skills ask,
   now issued on every page show, walks straight into. */
static void want_models(void)
{
    g_model_count = 0;
    g_model_sel = -1;
    g_models_loading = false;
    g_models_provider[0] = '\0';
    g_want_models = false;
    if (in_codex()) {
        strcpy(g_models_provider, "codex");
        g_models_loading = g_want_models = true;
        rebuild_model_popup();
        return;
    }
    if (g_provider_sel < 0 || g_provider_sel >= g_provider_count
        || strcmp(g_providers[g_provider_sel].state, "serving") != 0) {
        rebuild_model_popup();
        return;
    }
    /* What this provider can actually DO, on the line under the
       transcript, the moment it is picked. The host puts a provider's
       REACH at the front of its detail - two of them cannot use tools
       at all - and a person at this machine otherwise learns that from
       the model apologising a turn later. Transient by design: the
       first delta of the next answer clears it. */
    if (g_providers[g_provider_sel].detail[0] != '\0') {
        snprintf(g_status, sizeof g_status, "%.120s",
                 g_providers[g_provider_sel].detail);
        inval_status();
    }
    strncpy(g_models_provider, g_providers[g_provider_sel].provider,
            sizeof g_models_provider - 1);
    g_models_provider[sizeof g_models_provider - 1] = '\0';
    /* Loading from this moment: the ask is owed, and the status line
       says so rather than reading as a provider with no models. */
    g_models_loading = true;
    g_want_models = true;
    rebuild_model_popup();
}

/* The ask itself, issued by ask_when_free against the provider
   want_models settled on. */
static void ask_models(void)
{
    char err[96];

    if (g_models_provider[0] == '\0') {
        return;
    }
    if (now_wire_chat_model_page(g_models_provider, 0,
                                 err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        g_models_loading = false;
    }
}

/* --- wire notes --------------------------------------------------------- */

/* Layout uses the same measured glyph advances as the transcript. */
static short g_review_lines[kChatReviewMax + 1];
static int panel_lines(short *start, int *end)
{
    const char *text = g_detail_page ? g_request.text : g_request.summary;
    int width = g_panel.frame.right - g_panel.frame.left - 20;
    int n = 0, offset = 0;
    while (text[offset]) {
        start[n++] = offset;
        offset += chat_review_line(text + offset, width, g_widths.mono);
    }
    start[n] = offset;
    *end = n;
    return (n + g_panel.rows - 1) / g_panel.rows;
}

static void panel_title(int i, const char *label)
{
    Str255 text;
    CopyCStringToPascal(label, text);
    set_title(g_panel_btn[i], text);
}

static void sync_panel(void)
{
    int count, pages;
    Boolean pending = *g_request.text && g_visible;
    if (!g_panel_btn[0]) return;
    if (pending) {
        pages = panel_lines(g_review_lines, &count);
        if (g_detail_page > pages) g_detail_page = pages;
        panel_title(kDetails, !g_detail_page ? "Details" : g_detail_page < pages ? "Next" : "Less");
        panel_title(kDecline, g_request.question ? "Skip" : "Deny");
        panel_title(kAccept, g_request.question ? "Answer" : "Allow");
        for (int i = 0; i < kPanelControls; ++i)
            set_hilite(g_panel_btn[i], g_deciding || g_reply_waiting || g_search || g_view ? 255 : 0);
    }
    for (int i = 0; i < kPanelControls; ++i)
        set_visible(g_panel_btn[i], pending && (i != kChoices || g_choices > 0), true);
}

static void draw_panel(void)
{
    RGBColor paper = {65535, 64250, 57825}, ink = {10280, 8995, 6425}, saved, back;
    Rect area = g_panel.frame;
    char title[96];
    int count, pages = panel_lines(g_review_lines, &count);
    const char *text = g_detail_page ? g_request.text : g_request.summary;
    int first = g_detail_page ? (g_detail_page - 1) * g_panel.rows : 0;
    int last = first + g_panel.rows;
    /* Workshop draws native controls first. Leave their row untouched. */
    area.bottom = g_panel.detail.top - 4;
    GetForeColor(&saved);
    GetBackColor(&back);
    RGBBackColor(&paper);
    RGBForeColor(&ink);
    EraseRect(&area);
    FrameRect(&area);
    TextFont(g_font);
    TextSize(10);
    TextFace(bold);
    if (g_detail_page) snprintf(title, sizeof title, "Details  %d of %d", g_detail_page, pages);
    else snprintf(title, sizeof title, "%s%s%s", g_request.title,
                  g_request.question || !strcmp(g_request.title, "Permission requested") ? "" : "?",
                  count > last ? "  (more)" : "");
    MoveTo(area.left + 9, area.top + 14);
    DrawText(title, 0, strlen(title));
    TextFont(g_mono);
    TextSize(9);
    TextFace(normal);
    for (int i = first; i < last && i < count; ++i) {
        int end = g_review_lines[i+1];
        while (end > g_review_lines[i] && (text[end-1] == '\r' || text[end-1] == '\n')) --end;
        MoveTo(area.left + 9, area.top + 28 + 13 * (i - first));
        DrawText(text, g_review_lines[i], end - g_review_lines[i]);
    }
    RGBForeColor(&saved);
    RGBBackColor(&back);
    TextFont(g_font);
    TextSize(kChatTextSize);
}

static void refresh_panel(void)
{
    apply_layout();
    sync_workbench_controls();
    g_shown_lines = -1;
    inval(&g_body);
}

static void detail_page(void)
{
    int count;
    if (!g_detail_page || g_detail_page < panel_lines(g_review_lines, &count)) ++g_detail_page;
    else g_detail_page = 0;
    refresh_panel();
}

static void dismiss_request(const char *marker)
{
    if (!*g_request.text) return;
    finish_search();
    if (g_request.question) chat_editor_question(g_te, false);
    g_reply_waiting = false;
    g_reply_hint = NULL;
    memset(&g_request, 0, sizeof g_request);
    g_detail_page = g_choices = 0;
    if (marker) {
        chat_transcript_end_answer(&g_transcript);
        chat_transcript_add(&g_transcript, kChatLineMarker, "* ", marker);
        chat_transcript_begin_answer(&g_transcript);
    }
    g_want_lists = true;
    prompt_grew_or_shrank();
    refresh_panel();
}

static void receive_request(const char *reply)
{
    char expired[9];
    static ChatReview next;
    strcpy(next.allow, g_request.allow);
    if (*g_request.text && now_json_find_string(reply, "expiredRef", expired, sizeof expired)
        && !strcmp(expired, g_request.allow)) dismiss_request("Request expired.");
    if (!chat_review_read(&next, reply, in_codex())) return;
    dismiss_request(NULL);
    finish_search();
    if (next.question) {
        MenuRef menu = popup_menu(g_panel_btn[kChoices], 149);
        const char *choices = now_json_value(reply, "choiceLabels");
        checkpoint_prompt();
        chat_editor_question(g_te, true);
        if (menu) {
            char label[220], option[256];
            while (CountMenuItems(menu)) DeleteMenuItem(menu, 1);
            fill_menu_item(menu, 1, "Choose...", true);
            while (now_json_array_string(choices, g_choices, label, sizeof label)) {
                ++g_choices;
                snprintf(option, sizeof option, "%d. %s", g_choices, label);
                fill_menu_item(menu, g_choices + 1, option, true);
            }
            SetControlMaximum(g_panel_btn[kChoices], g_choices + 1);
            SetControlValue(g_panel_btn[kChoices], 1);
        }
    }
    g_request = next;
    g_want_lists = true;
    prompt_grew_or_shrank();
    refresh_panel();
}

static void reply_request(Boolean allow)
{
    int selected;
    if (!*g_request.text || g_deciding || g_reply_waiting || g_opening >= 0 || g_search || g_view) return;
    g_answer[0] = 0;
    if (allow && g_request.question) {
        selected = g_choices ? GetControlValue(g_panel_btn[kChoices]) - 1 : 0;
        if (selected > 0) snprintf(g_answer, sizeof g_answer, "%d", selected);
        else if (prompt_size() > 0 && prompt_size() <= 512)
            prompt_text(g_answer, sizeof g_answer);
        else {
            g_reply_hint = prompt_size() ? "Use up to 512 bytes." : "Choose or type an answer.";
            strcpy(g_status, g_reply_hint);
            inval_status();
            return;
        }
    }
    strcpy(g_decision_ref, g_request.allow);
    g_accepted = allow;
    g_reply_hint = NULL;
    g_reply_waiting = true;
    submit_reply();
    sync_workbench_controls();
}

/* A background roster refresh can occupy the one ask slot when the
   user clicks. Hold the exact response until the slot is free. */
static void submit_reply(void)
{
    char err[128];
    if (now_wire_chat_ask_pending()) return;
    g_reply_waiting = false;
    if (!*g_request.text || strcmp(g_request.allow, g_decision_ref)) return;
    if (now_wire_chat_reply(g_accepted ? g_request.allow : g_request.deny,
                            *g_answer ? g_answer : NULL, err, sizeof err)) {
        g_reply_hint = "Response not sent. Please try again.";
        strcpy(g_status, g_reply_hint);
    } else g_deciding = true;
    sync_workbench_controls();
}

static void chat_note(int kind, const char *reply)
{
    if (g_history_loading && (kind == kChatAnswerResult || kind == kChatAnswerError)) {
        g_history_loading = g_prefetch = g_probe = false;
        g_refresh_failed = true;
        g_history.forward = 0;
        sync_workbench_controls();
        inval_status();
        return;
    }
    switch (kind) {
    case kChatAnswerProviders: {
        char kept[25];

        /* Keep the person's provider choice across a re-ask when it
           still exists; otherwise fall to the first serving one. */
        kept[0] = '\0';
        if (g_provider_sel >= 0 && g_provider_sel < g_provider_count) {
            strcpy(kept, g_providers[g_provider_sel].provider);
        }
        g_provider_count = chat_parse_providers(reply, g_providers,
                                                kChatMaxProviders);
        if (g_provider_count < 0) {
            g_provider_count = 0;
        }
        g_provider_sel = -1;
        {
            int i;

            for (i = 0; i < g_provider_count; ++i) {
                if (kept[0] != '\0'
                    && strcmp(g_providers[i].provider, kept) == 0) {
                    g_provider_sel = i;
                    break;
                }
            }
            for (i = 0; g_provider_sel < 0 && i < g_provider_count; ++i) {
                if (strcmp(g_providers[i].state, "serving") == 0) {
                    g_provider_sel = i;
                }
            }
        }
        if (g_provider_sel < 0) {
            g_provider_sel = 0;
        }
        rebuild_provider_popup();
        want_models();                /* lazy step two, for the selection */
        g_status[0] = '\0';
        break;
    }
    case kChatAnswerModels: {
        ChatModelRow page[kChatPageRows];
        char from[25];
        int more = 0;
        int n = chat_parse_models(reply, page, kChatPageRows, &more,
                                  from, sizeof from);
        int i;

        /* A page for a provider the person has switched away from is
           stale, not content. */
        if (n < 0 || strcmp(from, g_models_provider) != 0) {
            break;
        }
        for (i = 0; i < n && g_model_count < kChatMaxModels; ++i) {
            if (in_codex() && page[i].selected) g_model_sel = g_model_count;
            g_models[g_model_count++] = page[i];
        }
        if (more && g_model_count < kChatMaxModels) {
            char err[96];

            /* The pagination loop, invisible to the person: keep
               asking until the host says done. */
            if (now_wire_chat_model_page(g_models_provider,
                                         (long)g_model_count,
                                         err, sizeof err) != 0) {
                g_models_loading = false;
            }
        } else {
            g_models_loading = false;
        }
        rebuild_model_popup();
        sync_workbench_controls();
        break;
    }
    case kChatAnswerRoster: {
        int more = 0;
        int n;
        int i;

        if (!now_json_find_bool(reply, "ok", 1)) {
            g_chats_state = kChatListUnanswered;
            strcpy(g_status, "Could not load chats. Control-0 retries.");
            inval_status();
            break;
        }
        if (g_offline) {
            g_offline = false;
            reset_page();
            g_top = 0;
            chat_follow_latest(&g_follow);
            g_status[0] = 0;
            inval(&g_r.transcript);
        }
        if (g_roster_restart) {
            /* The first page of a fresh roster replaces what was
               drawn; later pages of the same listing append. */
            char scope[9];
            if (now_json_find_string(reply, "navigator", scope, sizeof scope)
                && (!strcmp(scope, "codex") || !strcmp(scope, "now"))) {
                if (g_restore_page) {
                    ChatRosterRow *row = &g_chats[kChatMaxChats];
                    memset(row, 0, sizeof *row);
                    g_resume = now_json_find_string(reply, "resumeRef", row->ref, sizeof row->ref)
                        && *row->ref;
                    if (g_resume) {
                        now_json_find_text(reply, "resumeLabel", row->label, sizeof row->label);
                        strcpy(row->origin, !strcmp(scope, "codex") ? "codex" : "guest");
                        strcpy(row->role, "thread");
                    }
                    g_width = now_json_find_int(reply, "width", 220);
                    g_sidebar_shown = !now_json_find_bool(reply, "collapsed", 0);
                    inval(&g_body);
                }
                if (strcmp(g_scope, scope)) {
                    strcpy(g_scope, scope);
                    apply_layout();
                    composer_controls();
                }
                if (GetControlValue(g_harness) != (codex_sidebar() ? 1 : 2))
                    SetControlValue(g_harness, codex_sidebar() ? 1 : 2);
            }
            g_roster_restart = false;
            g_chat_count = 0;
            g_chat_sel = -1;
            g_chat_top = 0;
        }
        n = chat_parse_roster(reply, &g_chats[g_chat_count],
                              kChatMaxChats - g_chat_count, &more);
        if (n < 0) {
            g_chats_state = kChatListIdle;
            break;
        }
        for (i = 0; i < n; ++i) {
            if (g_chats[g_chat_count + i].current &&
                (g_chat_sel < 0 || !strcmp(g_chats[g_chat_count + i].parent, g_thread.parent))) {
                g_chat_sel = g_chat_count + i;
                if (in_codex() && !strcmp(g_thread.ref, g_chats[g_chat_sel].ref)
                    && (strcmp(g_thread.label, g_chats[g_chat_sel].label)
                        || strcmp(g_thread.title, g_chats[g_chat_sel].title))) {
                    g_thread = g_chats[g_chat_sel];
                    inval_status();
                }
            }
        }
        if (more && n == 0) {
            g_chats_state = kChatListUnanswered;
            break;
        }
        g_chat_count += n;
        if (more && g_chat_count < kChatMaxChats) {
            char err[96];

            /* The pagination loop, invisible to the person - the models
               loop's shape, for the same reason. */
            if (sidebar_page((long)g_chat_count, err,
                                    sizeof err) != 0) {
                g_chats_state = kChatListIdle;
            }
        } else {
            g_chats_state = kChatListIdle;
            g_focus_row = -1;
            for (i = 0; i < g_chat_count && *g_focus_ref; ++i)
                if (!strcmp(g_focus_ref, g_chats[i].ref)) { g_focus_row = i; break; }
            chat_sessions_view_replace(g_chats, g_chat_count, g_focus_row >= 0 ? g_focus_row : g_chat_sel);
            if (!in_codex()) {
                sync_workbench_controls();
                /* The empty pane describes the action in the settled roster. */
                if (codex_sidebar() && !g_view && !chat_transcript_count(&g_transcript))
                    inval(&g_r.transcript);
            }
            if (g_chat_sel >= 0 && !in_codex())
                chat_editor_bind(g_chats[g_chat_sel].ref);
            if (*g_next_chat) {
                g_resume = false;
                chat_sessions_view_select(pending_chat_row());
                break;
            }
            if (g_resume) {
                g_resume = false;
                for (i = 0; i < g_chat_count; ++i)
                    if (!strcmp(g_chats[i].ref, g_chats[kChatMaxChats].ref)) break;
                open_chat(i < g_chat_count ? i : kChatMaxChats);
                break;
            }
            /* The roster is done, so the slot is free: now the projects.
               Chained rather than parallel, for the reason stated at the
               ask site. */
            ask_projects();
        }
        if (!chat_sessions_view_available()) inval(&g_r.sidebar);
        break;
    }
    case kChatAnswerProjects: {
        int more = 0;
        int n;

        if (g_project_restart) {
            /* The first page of a fresh listing replaces what the menu
               is showing; later pages of the same listing append. */
            g_project_restart = false;
            g_project_count = 0;
        }
        n = chat_parse_projects(reply, &g_projects[g_project_count],
                                kChatMaxProjects - g_project_count,
                                &more);
        if (n < 0) {
            break;
        }
        g_project_count += n;
        if (more && n && g_project_count < kChatMaxProjects) {
            char err[96];

            if (!now_wire_chat_projects((long)g_project_count, codex_sidebar(), err, sizeof err)) break;
        }
        if (codex_sidebar() && g_project_count && strcmp(g_projects[0].ref, "none"))
            g_project_count = 0;
        rebuild_project_popup();
        /* The host mints a cheap projectless destination. Opening it
           selects a workspace only. thread/start waits for the first send. */
        if (codex_sidebar() && !in_codex() && g_project_count && g_projects[0].draft[0]
            && !g_search && !*g_query && !*g_folder_ref && !*g_next_chat && g_opening < 0
            && !now_wire_chat_ask_pending()) choose_project();
        sync_workbench_controls();
        break;
    }
    case kChatAnswerSkills: {
        int more = 0;
        int n = chat_parse_skills(reply, g_skills, kChatMaxSkills, &more);

        if (n < 0) {
            break;
        }
        g_skill_count = n;            /* one page carries the tree today */
        rebuild_skills_popup();
        break;
    }
    case kChatAnswerStep: {
        ChatDisclosure *d = &g_page.disclosure;
        if (!*d->selected) break;
        d->size = chat_parse_history(reply, d->rows, kChatHistoryRows, &d->more);
        if (d->size <= 0) {
            d->size = 1;
            d->more = false;
            strcpy(d->rows[0].text, "Command output unavailable.");
        }
        reflow_activity(g_top);
        break;
    }
    case kChatAnswerTranscript:
        receive_history(reply);
        break;
    case kChatAnswerDelta: {
        char text[kNowMaxControl];

        if (chat_parse_delta(reply, text, sizeof text, NULL)) {
            commit_running_queue_prompt();
            chat_transcript_feed(&g_transcript, text);
            if (g_status[0] != '\0') {
                g_status[0] = '\0';
                inval_status();
            }
        }
        break;
    }
    case kChatAnswerStatus:
        if (in_codex()) {
            char action[8];
            if (now_json_find_string(reply, "followUp", action, sizeof action)
                && (!strcmp(action, "steer") || !strcmp(action, "queue"))) {
                strcpy(g_follow_up, action);
                sync_mode_popup();
                sync_workbench_controls();
            }
        }
        if (in_codex() && now_json_value(reply, "desktopWait"))
            now_json_find_string(reply, "desktopWait", g_desktop_wait, sizeof g_desktop_wait);
        receive_request(reply);
        if (chat_parse_activity(reply, &g_activity)) {
            char marker[128];

            if (g_activity.phase != kChatActivityLegacy
                && g_activity.phase != kChatActivityCompleted) {
                commit_running_queue_prompt();
            }
            chat_activity_placard(&g_activity, g_status, sizeof g_status);
            chat_activity_marker(&g_activity, marker, sizeof marker);
            if (g_activity.outcome[0] && (g_activity.phase == kChatActivityCompleted
                || (g_activity.phase == kChatActivityFailed && g_activity.has_action))) {
                ChatStepInfo *step;
                int kind = g_activity.action == kStepElapsed ? kChatLineElapsed :
                    g_activity.phase == kChatActivityFailed ? kChatLineFailure : kChatLineWork;
                chat_transcript_end_answer(&g_transcript);
                chat_transcript_add(&g_transcript, kind, "* ", g_activity.outcome);
                step = &g_transcript.step[chat_paragraph_start(&g_transcript, g_transcript.count-1)];
                step->action = g_activity.action;
                strcpy(step->call, g_activity.call);
                marker[0] = 0;
                chat_transcript_begin_answer(&g_transcript);
            }
            if (marker[0] != '\0'
                && (g_activity.call[0] == '\0'
                    ? strcmp(g_last_failure_marker, marker) != 0
                    : strcmp(g_last_failure_call, g_activity.call) != 0)) {
                chat_transcript_end_answer(&g_transcript);
                chat_transcript_add(&g_transcript, kChatLineMarker,
                                    "* ", marker);
                chat_transcript_begin_answer(&g_transcript);
                strncpy(g_last_failure_call, g_activity.call,
                        sizeof g_last_failure_call - 1);
                strncpy(g_last_failure_marker, marker,
                        sizeof g_last_failure_marker - 1);
            } else if (!chat_activity_is_failure(&g_activity)) {
                g_last_failure_call[0] = '\0';
                g_last_failure_marker[0] = '\0';
            }
            inval_status();
        }
        break;
    case kChatAnswerFollowUp: {
        char draft[kChatPromptMax + 1];
        Boolean queued = g_submitted_queue;
        g_submitting = false;
        if (now_json_find_bool(reply, "ok", 0)) {
            prompt_text(draft, sizeof draft);
            if (!g_search && !strcmp(draft, g_submitted)) prompt_clear();
            chat_transcript_end_answer(&g_transcript);
            chat_transcript_add(&g_transcript, kChatLinePerson, queued ? "Queued: " : "> ", g_submitted);
            if (g_streaming) chat_transcript_begin_answer(&g_transcript);
            strcpy(g_status, queued ? "Queued on Desktop" : "Sent to active turn");
        } else {
            strcpy(g_status, "Input unconfirmed. Check Codex before retrying.");
        }
        g_submitted[0] = 0;
        sync_workbench_controls();
        break;
    }
    case kChatAnswerQueued: {
        ChatPendingPrompt answered;
        int has = chat_workbench_parse_queue(reply, &answered);

        if (has >= 0) {
            g_pending_prompt = answered;
            if (has > 0) {
                if (g_queue_op == 2) {
                    static char draft[kChatPromptMax + 1];
                    prompt_text(draft, sizeof draft);
                    if (!strcmp(draft, answered.prompt)) prompt_clear();
                }
                snprintf(g_status, sizeof g_status, "Queued: %.110s",
                         answered.prompt);
            } else {
                g_status[0] = '\0';
            }
        }
        if (g_queue_run_after_replace && has > 0) {
            g_queue_run_after_replace = false;
            g_queue_op = 0;
            run_queue();
            break;
        }
        if (has < 0) g_queue_run_after_replace = false;
        g_queue_op = 0;
        sync_workbench_controls();
        inval_status();
        break;
    }
    case kChatAnswerGap:
        chat_transcript_end_answer(&g_transcript);
        chat_transcript_add(&g_transcript, kChatLineMarker, "* ", reply);
        chat_transcript_begin_answer(&g_transcript);
        break;
    case kChatAnswerSwitch: {
        int row = g_opening;
        g_opening = -1;
        if (g_deciding) {
            g_deciding = false;
            if (now_json_find_bool(reply, "ok", 0)) {
                if (!strcmp(g_decision_ref, g_request.allow)) {
                    char marker[80];
                    snprintf(marker, sizeof marker, "%s - %s",
                        g_request.question ? (g_accepted ? "Answered" : "Skipped")
                                           : (g_accepted ? "Allowed" : "Denied"), g_request.title);
                    dismiss_request(marker);
                }
                strcpy(g_status, "Response delivered");
            } else {
                strcpy(g_status, "Response refused. Check the question or choice.");
                chat_transcript_add(&g_transcript, kChatLineMarker, "", g_status);
                inval(&g_r.transcript);
            }
            g_answer[0] = 0;
            sync_workbench_controls();
            break;
        }
        if (g_managing) {
            g_managing = false;
            if (now_json_find_bool(reply, "ok", 0)) {
                g_status[0] = 0;
                g_want_lists = true;
            } else strcpy(g_status, "Could not update this thread.");
            inval_status();
            break;
        }

        if (row < 0 || (row >= g_chat_count && row != kChatMaxChats)) break;
        if (!now_json_find_bool(reply, "ok", 0)) {
            chat_sessions_view_select(g_chat_sel);
            select_destination(g_thread.project);
            strcpy(g_status, "Could not switch. Refresh the list and try again.");
            inval_status();
            break;
        }
        if (!strcmp(g_chats[row].origin, "browse")) {
            opened_chat(row);
            g_status[0] = 0;
            inval_status();
            break;
        }
        dismiss_request(NULL);
        g_last_sent[0] = 0;
        g_streaming = now_wire_chat_turn_active();
        g_reattached = g_streaming;
        g_desktop_wait[0] = g_follow_up[0] = 0;
        opened_chat(row);
        if (g_reattached) {
            int n = chat_parse_history(reply, g_history_rows, kChatHistoryRows, NULL);
            g_want_history = false;
            now_json_find_string(reply, "followUp", g_follow_up, sizeof g_follow_up);
            if (n > 0) {
                chat_prepend_history(&g_transcript, g_history_rows, n);
                g_page.count = 0;
                g_shown_lines = -1;
                g_top = max_top();
                sync_scrollbar();
                inval(&g_r.transcript);
            } else {
                chat_transcript_add(&g_transcript, kChatLineMarker, "* ", "Rejoined active turn.");
            }
            chat_transcript_begin_answer(&g_transcript);
            strcpy(g_status, "Working...");
        } else g_status[0] = 0;
        sync_workbench_controls();
        break;
    }
    case kChatAnswerResult: {
        int ok = 0;
        dismiss_request(NULL);
        char code[24];
        static char message[kNowMaxControl];
        int parsed = chat_parse_result(reply, &ok, code, sizeof code,
                                       message, sizeof message);

        g_history_loading = false;
        if (g_resetting) {
            g_resetting = false;
            if (parsed && ok) begin_now_chat();
            else {
                if (in_codex()) {
                    strcpy(g_scope, "codex");
                    SetControlValue(g_harness, 1);
                }
                strcpy(g_status, "Could not start a new chat. Refresh the project list.");
                g_want_lists = true;
                inval_status();
            }
            break;
        }
        if (g_reattached || (g_streaming && g_transcript.dropped && g_follow.following)) {
            g_reattached = false;
            if (parsed && ok) {
                reset_history();
                g_want_history = true;
            }
        }
        if (parsed) g_last_sent[0] = 0;
        if (parsed && ok) commit_running_queue_prompt();
        if (g_queue_op != 0) {
            g_queue_op = 0;
            g_queue_run_after_replace = false;
            sync_workbench_controls();
        }
        chat_transcript_end_answer(&g_transcript);
        if (parsed && !ok) {
            char line[128];
            if (in_codex() && !g_search && prompt_size() == 0
                && !strcmp(g_thread.ref, g_codex_ref)
                && now_json_find_bool(reply, "notSubmitted", 0))
                prompt_set(g_codex_prompt);

            if (!strcmp(code, "provider-error") && message[0]) {
                chat_transcript_add(&g_transcript, kChatLineFailure, "* ", message);
                line[0] = 0;
            } else if (message[0] != '\0') {
                snprintf(line, sizeof line, "%.20s - %.90s", code, message);
            } else {
                snprintf(line, sizeof line, "%.20s", code);
            }
            if (*line && (strcmp(code, "cancelled") || !g_last_failure_marker[0]))
                chat_transcript_add(&g_transcript, kChatLineMarker, "* ", line);
        }
        if (g_streaming && parsed) g_want_lists = true;
        if (in_codex() && g_streaming && parsed && ok) {
            strcpy(g_thread.role, "thread");
            /* A first turn gives a project draft its durable title. */
            want_models();
        }
        finish_turn();
        g_status[0] = '\0';
        inval_status();
        if (g_filing_project) {
            g_filing_project = false;
            ask_projects();
        }
        break;
    }
    case kChatAnswerError:
        g_filing_project = false;
        g_resetting = false;
        g_opening = -1;
        g_history_loading = false;
        /* An unanswered LISTING is not a dead turn: it means this host
           said nothing, which the contract reads as one that predates
           the family. The panel has to stop claiming to be asking. */
        /* Any unanswered ask ends the listing's spinner, whichever kind
           timed out. The wire has ONE pending slot, so a silence
           reported against a later ask is silence for this one too, and
           a panel that kept claiming to be asking would be the same lie
           by a longer route. */
        if (g_chats_state == kChatListLoading) {
            g_chats_state = kChatListUnanswered;
            if (!chat_sessions_view_available()) inval(&g_r.sidebar);
        }
        g_queue_op = 0;
        g_queue_run_after_replace = false;
        chat_transcript_end_answer(&g_transcript);
        chat_transcript_add(&g_transcript, kChatLineMarker, "* ", reply);
        finish_turn();
        g_status[0] = '\0';
        inval_status();
        break;
    default:
        break;
    }
    /* Mutation only - the header's promise. The idle pass pins the
       tail, syncs the scrollbar and computes the damage; pinning HERE
       made idle's before/after top comparison read "nothing scrolled"
       and the history above the tail was never repainted (metal,
       2026-08-02: new chunks rewrote the bottom rows in place). */
}

/* --- actions ------------------------------------------------------------ */

static void ask_catalog(void)
{
    char err[96];

    if (now_wire_chat_providers(err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    g_asked_catalog = true;
}

static void send_prompt(void)
{
    char prompt[kChatPromptMax + 1];
    char err[96];

    if (prompt_size() == 0) {
        return;
    }
    if (prompt_size() > kChatPromptMax) {
        strcpy(g_status, "Shorten the prompt before sending");
        inval_status();
        return;
    }
    if ((in_codex() && g_models_loading) || g_model_sel < 0 || g_model_sel >= g_model_count) {
        strcpy(g_status, "Pick a serving model first");
        inval_status();
        return;
    }
    prompt_text(prompt, sizeof prompt);
    /* The mode rides every send. It is the popup's value and nothing
       else — the host gates on it, so a page that sent one thing and
       showed another would be lying about what the turn may do. */
    if ((in_codex()
         ? now_wire_codex_send(g_thread.ref, prompt, g_models[g_model_sel].ref,
                               desktop_owned() ? "Ask" : kCodexModes[g_codex_mode],
                               g_effort_count ? g_efforts[g_effort_sel] : "", err, sizeof err)
         : now_wire_chat_send_mode(g_models[g_model_sel].ref, prompt,
                                   kChatModes[g_mode_sel], err, sizeof err)) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    if (in_codex()) {
        g_want_lists = true;
        strcpy(g_codex_prompt, prompt);
        strcpy(g_codex_ref, g_thread.ref);
    }
    strcpy(g_last_sent, prompt);
    chat_transcript_add(&g_transcript, kChatLinePerson, "> ", prompt);
    chat_transcript_begin_answer(&g_transcript);
    prompt_clear();
    checkpoint_prompt();
    g_streaming = true;
    if (!in_codex()) g_want_lists = true;
    g_running_queue = false;
    g_running_queue_committed = false;
    chat_follow_latest(&g_follow);
    g_top = max_top();
    sync_workbench_controls();
    sync_scrollbar();
    /* Accepted-and-silent is the stretch that reads as a hang; say
       who we are waiting for until the first delta clears it. */
    snprintf(g_status, sizeof g_status, "Waiting for %.40s...",
             in_codex() ? "Codex" : g_models[g_model_sel].label);
    inval_status();
    inval(&g_r.transcript);
}

static const char *current_project_ref(void)
{
    int i;

    for (i = 0; i < g_project_count; ++i) {
        if (g_projects[i].current) return g_projects[i].ref;
    }
    return NULL;
}

static Boolean queue_prompt(void)
{
    char prompt[kChatPromptMax + 1];
    char err[96];

    if (prompt_size() == 0 || g_model_sel < 0
        || g_model_sel >= g_model_count) return false;
    prompt_text(prompt, sizeof prompt);
    if (now_wire_chat_queue("replace", prompt, g_models[g_model_sel].ref,
                            kChatModes[g_mode_sel], current_project_ref(),
                            err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return false;
    }
    g_queue_op = 2;
    strcpy(g_status, "Saving queued prompt...");
    inval_status();
    return true;
}

static void run_queue(void)
{
    char err[96];

    if (now_wire_chat_queue("run", NULL, NULL, NULL, NULL,
                            err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    g_streaming = true;
    if (!in_codex()) g_want_lists = true;
    g_running_queue = true;
    g_running_queue_committed = false;
    chat_transcript_begin_answer(&g_transcript);
    chat_follow_latest(&g_follow);
    strcpy(g_status, "Starting queued prompt...");
    sync_workbench_controls();
    inval_status();
}

static void cancel_queue(void)
{
    char err[96];

    if (now_wire_chat_queue("cancel", NULL, NULL, NULL, NULL,
                            err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    g_queue_op = 3;
    strcpy(g_status, "Cancelling queued prompt...");
    inval_status();
}

static void send_or_queue(void)
{
    if (g_resetting || g_filing_project || g_offline) return;
    if (g_search) { find_in_page(); return; }
    if (g_view) { leave_view(); return; }
    if (*g_request.text) { if (g_request.question) reply_request(true); return; }
    if (codex_sidebar() && !in_codex()) {
        if (g_chat_count == 1 && !strcmp(g_chats[0].ref, "access")) {
            open_chat(0);
            return;
        }
        strcpy(g_status, "Waiting for a workspace. Your draft is kept.");
        inval_status();
        return;
    }
    if (g_more) {
        g_more = false;
        composer_controls();
        invalidate_conversation();
    }
    if (*g_next_chat || g_opening >= 0 || g_history_loading || g_want_history || g_submitting
        || reading_only() || g_history.newer) {
        SysBeep(1);
        return;
    }
    if (g_streaming && in_codex()) {
        char err[96];
        if (prompt_size() == 0) return;
        if (!g_follow_up[0] || prompt_size() > kChatPromptMax) {
            strcpy(g_status, "Input unavailable. Draft kept.");
        } else {
            prompt_text(g_submitted, sizeof g_submitted);
            g_submitted_queue = !strcmp(g_follow_up, "queue");
            if (now_wire_chat_follow_up(g_thread.ref, g_submitted,
                                        g_submitted_queue, err, sizeof err)) {
                snprintf(g_status, sizeof g_status, "%.90s", err);
            } else {
                g_submitting = true;
                strcpy(g_status, "Sending...");
            }
        }
        sync_workbench_controls();
    }
    else if (g_streaming) (void)queue_prompt();
    else if (g_pending_prompt.pending && prompt_size() > 0) {
        if (queue_prompt()) g_queue_run_after_replace = true;
    }
    else if (g_pending_prompt.pending) run_queue();
    else send_prompt();
}

static void stop_turn(void)
{
    char err[96];

    if (g_streaming && now_wire_chat_cancel(err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
    }
}

static void open_draft(const char *ref, const char *folder, const char *label)
{
    ChatRosterRow *draft = &g_chats[kChatMaxChats];
    if (!*ref || g_opening >= 0) return;
    memset(draft, 0, sizeof *draft);
    strcpy(draft->origin, "codex");
    strcpy(draft->role, "draft");
    strcpy(draft->ref, ref);
    if (strcmp(folder, "none")) strcpy(draft->project, folder);
    strcpy(draft->detail, label);
    strcpy(draft->label, "New Chat");
    open_chat(kChatMaxChats);
}

static void start_project(int index)
{
    if (index < 0 || index >= g_chat_count) return;
    open_draft(g_chats[index].draft, g_chats[index].ref, g_chats[index].label);
}

static void choose_project(void)
{
    int i;
    const char *ref = *g_folder_ref ? g_folder_ref : "none";
    for (i = 0; i < g_project_count; ++i) {
        ChatProjectRow *project = &g_projects[i];
        if (strcmp(project->ref, ref)) continue;
        if (project->draft[0]) {
            open_draft(project->draft, project->ref, project->label);
            return;
        }
    }
    strcpy(g_status, "Choose an available project or no project.");
    inval_status();
}

static void new_chat(void)
{
    char err[96];

    finish_search();
    if (g_opening >= 0 || g_submitting || g_history_loading || g_want_history
        || g_chats_state == kChatListLoading || now_wire_chat_ask_pending()) return;
    if (codex_sidebar()) { choose_project(); return; }
    if (g_streaming) {
        strcpy(g_status, "Stop the answer first");
        inval_status();
        return;
    }
    if (now_wire_chat_reset(*g_folder_ref ? g_folder_ref : "none", err, sizeof err) != 0) {
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    g_resetting = true;
}

static void begin_now_chat(void)
{
    leave_conversation();
    g_view = NULL;
    g_status[0] = 0;
    memset(&g_thread, 0, sizeof g_thread);
    show_settings();
    invalidate_conversation();
    clear_queue_projection();
    chat_editor_switch(g_te, "");
    prompt_grew_or_shrank();
    reset_page();
    g_top = 0;
    chat_follow_latest(&g_follow);
    reset_history();
    sync_scrollbar();
    inval(&g_r.transcript);
    /* The chat just left is saved and listed, and this one is now the
       current row — both facts come from the host, so re-ask rather
       than guessing at the list. Recorded as wants, never asked here:
       the reset above holds the wire's one ask slot until its result
       lands, and asking now orphaned it (the "(asking...)" wedge). */
    g_want_lists = true;
    g_want_queue_list = true;
    /* A fresh page deserves a fresh catalog: the host's providers may
       have changed since the last ask (metal, 2026-08-02: a runtime
       started after the first ask stayed invisible until relaunch). */
    g_want_catalog = true;
}

/* --- scrolling ---------------------------------------------------------- */

static pascal void scroll_action(ControlRef control, ControlPartCode part)
{
    int page = visible_lines() - 1;

    if (page < 1) {
        page = 1;
    }
    switch (part) {
    case kControlUpButtonPart:
        scroll_to(g_top - 1, true);
        break;
    case kControlDownButtonPart:
        scroll_to(g_top + 1, true);
        break;
    case kControlPageUpPart:
        scroll_to(g_top - page, true);
        break;
    case kControlPageDownPart:
        scroll_to(g_top + page, true);
        break;
    default:
        break;
    }
    (void)control;
}

/* --- the ops ------------------------------------------------------------ */

static OSErr chat_create(WindowRef owner, const Rect *body)
{
    Str255 text;

    g_owner = owner;
    g_body = *body;
    g_prompt_lines = 1;
    {
        ChatLayoutSpec spec = layout_spec();

        chat_layout_compute(body, &spec, &g_r);
    }
    if (g_font == 0) {
        Str255 geneva;

        CopyCStringToPascal("Geneva", geneva);
        GetFNum(geneva, &g_font);
    }
    reset_page();

    text[0] = 0;
    g_provider_popup = now_control_new(owner, &g_r.provider_popup, text, false,
                                  popupTitleLeftJust, kChatProvidersMenuID,
                                  0, popupMenuProc + popupFixedWidth, 0);
    g_model_popup = now_control_new(owner, &g_r.model_popup, text, false,
                               popupTitleLeftJust, kChatModelsMenuID, 0,
                               popupMenuProc + popupFixedWidth, 0);
    g_effort_popup = now_control_new(owner, &g_r.effort_popup, text, false,
                                popupTitleLeftJust, kChatEffortMenuID, 0,
                                popupMenuProc + popupFixedWidth, 0);
    g_mode_popup = now_control_new(owner, &g_r.mode_popup, text, false,
                              popupTitleLeftJust, kChatModeMenuID, 0,
                              popupMenuProc + popupFixedWidth, 0);
    g_project_popup = now_control_new(owner, &g_r.project_popup, text, false,
                                 popupTitleLeftJust, kChatProjectMenuID, 0,
                                 popupMenuProc + popupFixedWidth, 0);
    g_skills_popup = now_control_new(owner, &g_r.skills_popup, text, false,
                                popupTitleLeftJust, kChatSkillsMenuID, 0,
                                popupMenuProc + popupFixedWidth, 0);
    /* The rail's own affordance, one page down: a bevel button whose
       title says which way it goes. */
    CopyCStringToPascal("<", text);
    g_sidebar_toggle = now_control_new(owner, &g_r.sidebar_toggle, text,
                                  false, 0, 0, 1, pushButProc, 0);
    CopyCStringToPascal("More", text);
    g_more_btn = now_control_new(owner, &g_r.more_button, text, false, 0, 0, 1,
                                pushButProc, 0);
    text[0] = 0;
    g_harness = now_control_new(owner, &g_r.harness, text, false, popupTitleLeftJust,
                                147, 0, popupMenuProc + popupFixedWidth, 0);
    g_destination = now_control_new(owner, &g_r.destination, text, false, popupTitleLeftJust,
                                    148, 0, popupMenuProc + popupFixedWidth, 0);
    if (g_harness) {
        MenuRef menu = popup_menu(g_harness, 147);
        if (menu) DisableMenuItem(menu, 3);
        SetControlMaximum(g_harness, 3);
        SetControlValue(g_harness, 1);
    }
    CopyCStringToPascal("New Chat", text);
    g_new_btn = now_control_new(owner, &g_r.new_button, text, false, 0, 0, 1,
                           pushButProc, 0);
    for (int i = 0; i < kPanelControls; ++i) {
        g_panel_btn[i] = i == kChoices
            ? now_control_new(owner, &g_r.send_button, text, false, popupTitleLeftJust,
                              149, 0, popupMenuProc + popupFixedWidth, 0)
            : now_control_new(owner, &g_r.send_button, text, false, 0, 0, 1, pushButProc, 0);
        if (!g_panel_btn[i]) return memFullErr;
    }
    CopyCStringToPascal("Send", text);
    g_send_btn = now_control_new(owner, &g_r.send_button, text, false, 0, 0, 1,
                            pushButProc, 0);
    CopyCStringToPascal("Stop", text);
    g_stop_btn = now_control_new(owner, &g_r.stop_button, text, false, 0, 0, 1,
                                pushButProc, 0);
    CopyCStringToPascal("Latest", text);
    g_latest_btn = now_control_new(owner, &g_r.latest_button, text, false,
                                  0, 0, 1, pushButProc, 0);
    CopyCStringToPascal("Cancel Queue", text);
    g_queue_cancel_btn = now_control_new(owner, &g_r.queue_cancel_button,
                                        text, false, 0, 0, 1,
                                        pushButProc, 0);
    g_scroll_action_upp = NewControlActionUPP(scroll_action);
    g_scroll = now_control_new(owner, &g_r.scrollbar, text, false, 0, 0, 0,
                          scrollBarProc, 0);
    (void)chat_sessions_view_create(owner, &g_r.sidebar, open_visible_chat);
    {
        Rect view;
        Rect dest;

        Str255 monaco;
        SetPortWindowPort(owner);
        CopyCStringToPascal("Monaco", monaco);
        GetFNum(monaco, &g_mono);
        measure_font(g_widths.code, g_mono, kChatTextSize, normal);
        measure_font(g_widths.detail, g_font, 9, normal);
        measure_font(g_widths.mono, g_mono, 9, normal);
        measure_font(g_widths.emphasis, g_font, kChatTextSize, italic);
        measure_font(g_widths.link, g_font, kChatTextSize, underline);
        measure_font(g_widths.heading, g_font, kChatTextSize, bold);
        /* TENew samples the current port's text state. */
        measure_font(g_widths.body, g_font, kChatTextSize, normal);
        TextFont(g_font);
        TextSize(kChatTextSize);
        TextFace(normal);
        prompt_rects(&view, &dest);
        g_te = TENew(&dest, &view);
        if (g_te != NULL) {
            TEAutoView(true, g_te);
        }
    }
    if (g_more_btn == NULL || g_provider_popup == NULL || g_model_popup == NULL
        || g_mode_popup == NULL || g_effort_popup == NULL || g_project_popup == NULL
        || g_skills_popup == NULL
        || g_sidebar_toggle == NULL
        || g_destination == NULL || g_harness == NULL || g_new_btn == NULL || g_send_btn == NULL || g_stop_btn == NULL
        || g_latest_btn == NULL || g_queue_cancel_btn == NULL
        || g_scroll == NULL || g_te == NULL
        || g_scroll_action_upp == NULL) {
        return memFullErr;
    }
    rebuild_provider_popup();
    rebuild_model_popup();
    rebuild_project_popup();
    rebuild_skills_popup();
    SetControlValue(g_mode_popup, (short)(g_mode_sel + 1));
    sync_mode_popup();
    conn_set_chat_note(chat_note);
    chat_follow_init(&g_follow);
    sync_workbench_controls();
    return noErr;
}

static void chat_dispose(void)
{
    dismiss_request(NULL);
    checkpoint_prompt();
    chat_editor_reset();
    /* The window owns the controls (DisposeWindow takes them); this
       module releases only what it constructed itself. */
    conn_set_chat_note(NULL);
    chat_sessions_view_dispose();
    if (g_scroll_action_upp != NULL) {
        DisposeControlActionUPP(g_scroll_action_upp);
        g_scroll_action_upp = NULL;
    }
    if (g_te != NULL) {
        TEDispose(g_te);              /* ours, not the window's */
        g_te = NULL;
    }
    g_more_btn = NULL;
    g_provider_popup = NULL;
    g_model_popup = NULL;
    g_mode_popup = NULL;
    g_effort_popup = NULL;
    g_project_popup = NULL;
    g_skills_popup = NULL;
    /* The roster went with the controls: it is per-connection state
       held only for a popup that no longer exists, and a page recreated
       later must ask again rather than draw what a previous link said. */
    g_skill_count = 0;
    g_want_skills = false;
    g_asked_skills = false;
    g_sidebar_toggle = NULL;
    g_destination = NULL;
    g_project_count = 0;
    g_folder_ref[0] = 0;
    g_harness = NULL;
    g_new_btn = NULL;
    memset(g_panel_btn, 0, sizeof g_panel_btn);
    g_send_btn = NULL;
    g_stop_btn = NULL;
    g_latest_btn = NULL;
    g_queue_cancel_btn = NULL;
    g_scroll = NULL;
    g_owner = NULL;
}

static void chat_show(Boolean visible)
{
    if (!visible) checkpoint_prompt();
    g_visible = visible;
    if (visible) {
        /* Asked on SHOW rather than on create: a page nobody has opened
           has no business spending a slow wire on a listing, and the
           roster can have moved since the last time it was open.

           ONE ASK AT A TIME, AND THIS PAGE DOES NOT DECIDE WHEN. The
           wire keeps a single pending slot for this family (wire.c ::
           g_chatask), so a second ask issued before the first is
           answered ORPHANS it: the answer arrives carrying a kind the
           pending no longer names and is discarded as stale, and the
           deadline that would have reported the silence went with it —
           so the sidebar reads "(asking...)" forever, which is the
           failure a person sees. Measured twice on the emulator
           (2026-08-19): first the projects ask stomping the roster, then
           the CATALOG ask stomping it, because opening the page asks for
           both. So the page only ever records that it wants the
           listings, and asks when the wire is free. */
        g_want_lists = true;
        show_settings();
        if (!g_asked_skills) {
            g_want_skills = true;
        }
        ShowControl(g_sidebar_toggle);
        set_visible(g_harness, g_r.sidebar_visible > 0, true);
        ShowControl(g_new_btn);
        sync_workbench_controls();
        ShowControl(g_scroll);
        if (g_te != NULL) {
            TEActivate(g_te);         /* the caret follows the page */
        }
        /* Every show, not once per connection: the host's providers
           change while this page is elsewhere (metal, 2026-08-02).
           A want, not an ask — the roster may already be in flight. */
        g_want_catalog = true;
        g_want_queue_list = !in_codex();
        /* Force the caches stale so the first draw is whole. */
        g_shown_lines = -1;
        g_shown_status[0] = '\0';
    } else {
        if (g_te != NULL) {
            TEDeactivate(g_te);       /* keys must not land in a hidden page */
        }
        HideControl(g_more_btn);
        HideControl(g_provider_popup);
        HideControl(g_model_popup);
        HideControl(g_effort_popup);
        HideControl(g_mode_popup);
        HideControl(g_project_popup);
        HideControl(g_skills_popup);
        HideControl(g_sidebar_toggle);
        HideControl(g_destination);
        HideControl(g_harness);
        HideControl(g_new_btn);
        HideControl(g_send_btn);
        for (int i = 0; i < kPanelControls; ++i) HideControl(g_panel_btn[i]);
        HideControl(g_stop_btn);
        HideControl(g_latest_btn);
        HideControl(g_queue_cancel_btn);
        HideControl(g_scroll);
        chat_sessions_view_show(false);
    }
}

static void apply_layout(void)
{
    ChatLayoutSpec spec = layout_spec();
    int anchor = chat_page_source(&g_page, g_top);
    short old_width = g_r.transcript.right - g_r.transcript.left;

    Str255 toggle;
    g_layout_codex = spec.codex;
    chat_layout_compute(&g_body, &spec, &g_r);
    if (*g_request.text) {
        Rect *rects[] = { &g_panel.detail, &g_panel.choices, &g_panel.decline, &g_panel.accept };
        chat_layout_panel(&g_r, &g_panel, g_detail_page > 0);
        for (int i = 0; i < kPanelControls; ++i) {
            Rect *r = rects[i];
            MoveControl(g_panel_btn[i], r->left, r->top);
            SizeControl(g_panel_btn[i], r->right - r->left, r->bottom - r->top);
        }
        sync_panel();
    }
    CopyCStringToPascal(g_r.sidebar_visible ? "<" : ">", toggle);
    set_title(g_sidebar_toggle, toggle);
    set_hilite(g_sidebar_toggle,
                  g_body.right - g_body.left < kChatSidebarMinBodyWidth ? 255 : 0);
    MoveControl(g_more_btn, g_r.more_button.left, g_r.more_button.top);
    MoveControl(g_provider_popup, g_r.provider_popup.left,
                g_r.provider_popup.top);
    SizeControl(g_provider_popup,
                (short)(g_r.provider_popup.right - g_r.provider_popup.left),
                (short)(g_r.provider_popup.bottom - g_r.provider_popup.top));
    MoveControl(g_model_popup, g_r.model_popup.left, g_r.model_popup.top);
    SizeControl(g_model_popup,
                (short)(g_r.model_popup.right - g_r.model_popup.left),
                (short)(g_r.model_popup.bottom - g_r.model_popup.top));
    MoveControl(g_sidebar_toggle, g_r.sidebar_toggle.left,
                g_r.sidebar_toggle.top);
    SizeControl(g_sidebar_toggle,
                (short)(g_r.sidebar_toggle.right - g_r.sidebar_toggle.left),
                (short)(g_r.sidebar_toggle.bottom - g_r.sidebar_toggle.top));
    MoveControl(g_effort_popup, g_r.effort_popup.left, g_r.effort_popup.top);
    SizeControl(g_effort_popup, g_r.effort_popup.right - g_r.effort_popup.left,
                g_r.effort_popup.bottom - g_r.effort_popup.top);
    MoveControl(g_mode_popup, g_r.mode_popup.left, g_r.mode_popup.top);
    SizeControl(g_mode_popup,
                (short)(g_r.mode_popup.right - g_r.mode_popup.left),
                (short)(g_r.mode_popup.bottom - g_r.mode_popup.top));
    MoveControl(g_project_popup, g_r.project_popup.left,
                g_r.project_popup.top);
    SizeControl(g_project_popup,
                (short)(g_r.project_popup.right - g_r.project_popup.left),
                (short)(g_r.project_popup.bottom - g_r.project_popup.top));
    MoveControl(g_skills_popup, g_r.skills_popup.left,
                g_r.skills_popup.top);
    SizeControl(g_skills_popup,
                (short)(g_r.skills_popup.right - g_r.skills_popup.left),
                (short)(g_r.skills_popup.bottom - g_r.skills_popup.top));
    MoveControl(g_new_btn, g_r.new_button.left, g_r.new_button.top);
    SizeControl(g_new_btn,
                (short)(g_r.new_button.right - g_r.new_button.left),
                (short)(g_r.new_button.bottom - g_r.new_button.top));
    MoveControl(g_send_btn, g_r.send_button.left, g_r.send_button.top);
    SizeControl(g_send_btn,
                (short)(g_r.send_button.right - g_r.send_button.left),
                (short)(g_r.send_button.bottom - g_r.send_button.top));
    MoveControl(g_stop_btn, g_r.stop_button.left, g_r.stop_button.top);
    SizeControl(g_stop_btn,
                (short)(g_r.stop_button.right - g_r.stop_button.left),
                (short)(g_r.stop_button.bottom - g_r.stop_button.top));
    MoveControl(g_latest_btn, g_r.latest_button.left,
                g_r.latest_button.top);
    SizeControl(g_latest_btn,
                (short)(g_r.latest_button.right - g_r.latest_button.left),
                (short)(g_r.latest_button.bottom - g_r.latest_button.top));
    MoveControl(g_queue_cancel_btn, g_r.queue_cancel_button.left,
                g_r.queue_cancel_button.top);
    SizeControl(g_queue_cancel_btn,
                (short)(g_r.queue_cancel_button.right
                        - g_r.queue_cancel_button.left),
                (short)(g_r.queue_cancel_button.bottom
                        - g_r.queue_cancel_button.top));
    MoveControl(g_scroll, g_r.scrollbar.left, g_r.scrollbar.top);
    SizeControl(g_scroll,
                (short)(g_r.scrollbar.right - g_r.scrollbar.left),
                (short)(g_r.scrollbar.bottom - g_r.scrollbar.top));
    MoveControl(g_destination, g_r.destination.left, g_r.destination.top);
    SizeControl(g_destination, g_r.destination.right - g_r.destination.left, kChatTopRowHeight);
    if (g_r.sidebar_visible) {
        MoveControl(g_harness, g_r.harness.left, g_r.harness.top);
        SizeControl(g_harness, g_r.harness.right - g_r.harness.left, kChatTopRowHeight);
    }
    set_visible(g_harness, g_visible && g_r.sidebar_visible, true);
    chat_sessions_view_layout(&g_r.sidebar);
    chat_sessions_view_show(g_visible && g_sidebar_shown
                            && g_r.sidebar_visible > 0);
    if (g_te != NULL) {
        Rect view;
        Rect dest;

        prompt_rects(&view, &dest);
        (*g_te)->viewRect = view;
        (*g_te)->destRect = dest;
        TECalText(g_te);
        TESelView(g_te);              /* keep the caret's line in sight */
    }
    page_rows();
    if (g_follow.following) g_top = max_top();
    else if (anchor >= 0 && anchor < g_page.count
             && old_width != g_r.transcript.right - g_r.transcript.left)
        g_top = g_page.start[anchor];
    if (g_top > max_top()) g_top = max_top();
    sync_scrollbar();
}

static void chat_layout_op(const Rect *body)
{
    g_body = *body;
    apply_layout();
    prompt_grew_or_shrank();
}

/* After any edit that can change TE's line count. The well grows and
   the page above it moves - once per line boundary, never per key. */
static void prompt_grew_or_shrank(void)
{
    int lines = g_te != NULL ? (*g_te)->nLines : 1;
    Rect moved;

    static Boolean had_text;
    Boolean has_text = prompt_size() != 0;
    if (has_text != had_text) {
        had_text = has_text;
        if (g_streaming) sync_workbench_controls();
    }

    /* Classic TE omits the empty line after a final Return. */
    if (g_te && (*g_te)->teLength > 0
        && (*(*g_te)->hText)[(*g_te)->teLength - 1] == '\r') ++lines;
    if (lines > 1) --lines; /* The resting composer already fits two lines. */
    if (lines < 1) lines = 1;
    if (lines > kChatPromptMaxLines) {
        lines = kChatPromptMaxLines;
    }
    if (lines == g_prompt_lines) {
        return;
    }
    g_prompt_lines = lines;
    apply_layout();
    /* The transcript and editor share a moving edge. */
    moved = g_body;
    moved.top = g_r.transcript.top;
    moved.left = g_r.transcript.left;
    inval(&moved);
    g_shown_lines = -1;               /* the pane's rows all moved */
}

static void draw_runs(const char *text, const unsigned char *faces, int style)
{
    int start = 0;
    while (text[start]) {
        int end = start + 1;
        int face = faces[start];
        while (text[end] && faces[end] == face) ++end;
        TextFont(face == kRunMono ? g_mono : g_font);
        TextFace(face == kRunStrong ? bold : face == kRunEmphasis ? italic :
                 face == kRunLink ? underline :
                 face == kRunPlain && style == kChatHeading ? bold : normal);
        DrawText(text, start, end - start);
        start = end;
    }
}

static void draw_markdown(short x, short y, short right, int style,
                          const char *text, const ChatRowStyle *runs)
{
    if (runs->block == kBlockRule) {
        MoveTo(x, y - 4);
        LineTo(right, y - 4);
        return;
    }
    if (runs->block == kBlockQuote) {
        MoveTo(x + 2, y + 3 - kChatLineHeight);
        LineTo(x + 2, y + 2);
        x += 10;
    }
    MoveTo(x + runs->indent, y);
    draw_runs(text, runs->face, style);
}

static void draw_table(short x, Rect band, short baseline, const ChatTableBand *row)
{
    RGBColor header = {0xe700, 0xe800, 0xea00};
    RGBColor rule = {0xd400, 0xd600, 0xd900};
    RGBColor ink = {0x1400, 0x1800, 0x2200};
    int i;
    band.left = x;
    band.right = x + g_page.width;
    if (row->header) {
        RGBBackColor(&header);
        EraseRect(&band);
    }
    if (row->last) {
        RGBForeColor(&rule);
        MoveTo(x, band.bottom - 1);
        LineTo(band.right - 1, band.bottom - 1);
    }
    RGBForeColor(&ink);
    if (row->header) {
        short mid = band.top + kChatLineHeight / 2;
        if (row->left) {
            MoveTo(x + 10, mid - 4);
            LineTo(x + 6, mid);
            LineTo(x + 10, mid + 4);
        }
        if (row->right) {
            MoveTo(band.right - 10, mid - 4);
            LineTo(band.right - 6, mid);
            LineTo(band.right - 10, mid + 4);
        }
    }
    for (i = 0; i < row->count; ++i) {
        const ChatCell *cell = &row->cell[i];
        MoveTo(x + cell->x, baseline);
        draw_runs(cell->text, cell->face, kChatBody);
    }
}

/* The scene and QuickDraw walk the same measured rows. Only content
   lives here. The browser, buttons, scroll thumb and caret remain native. */
static void draw_fitted(Rect bounds, const char *s);

static void step_triangle(short x, short top, Boolean open)
{
    Rect r;
    ThemeButtonDrawInfo info;
    SetRect(&r, x, top+3, x+11, top+14);
    info.state = kThemeStateActive;
    info.value = open ? kThemeDisclosureDown : kThemeDisclosureRight;
    info.adornment = kThemeAdornmentNone;
    DrawThemeButton(&r, kThemeDisclosureButton, &info, NULL, NULL, NULL, 0);
}

static void draw_step(Rect band, int source, int row, int style, const char *text)
{
    RGBColor muted = {0x3800,0x4100,0x5000}, error = {0x9000,0x1700,0x1800};
    RGBColor wash = {0xf000,0xf100,0xf300}, white = {0xffff,0xffff,0xffff};
    Boolean output = style == kChatOutput || style == kChatOutputNav;
    Boolean command = style == kChatStep || style == kChatFailure;
    Boolean first = row == g_page.start[source] + g_page.group[source];
    Rect label = band;
    label.left += 16;
    label.right -= 16;
    if (style == kChatSteps) {
        step_triangle(label.left, band.top, g_page.style[source] != kChatSteps);
        label.left += 15;
    } else if (command) {
        if (style == kChatStep && (g_page.group[source] ||
            (source && g_transcript.kind[source-1] == kChatLineWork))) label.left += 14;
        if (first && chat_step_command(&g_transcript, source))
            step_triangle(label.left, band.top,
                !strcmp(g_transcript.step[source].call, g_page.disclosure.selected));
        label.left += 14;
    } else if (output) {
        label.left += 26;
        RGBBackColor(&wash);
        EraseRect(&label);
        label.left += 6;
    }
    TextFont(command || style == kChatOutput ? g_mono : g_font);
    TextSize(9);
    TextFace(style == kChatSteps ? bold : style == kChatOutputNav ? underline : normal);
    RGBForeColor(style == kChatFailure ? &error : &muted);
    if (command || style == kChatOutput) draw_at(label.left, band.bottom-4, text);
    else draw_fitted(label, text);
    RGBBackColor(&white);
    TextFace(normal);
}

static void paint_message(Rect band, short y, int source, int kind, int style,
                          const char *text, const ChatRowStyle *runs)
{
    RGBColor paper = { 0xffff, 0xffff, 0xffff };
    RGBColor wash = { 0xe400, 0xee00, 0xfa00 };
    RGBColor ink = { 0x1400, 0x1800, 0x2200 };
    RGBColor muted = { 0x4200, 0x4800, 0x5300 };
    RGBColor code = { 0xf000, 0xf100, 0xf300 };
    RGBColor green = { 0x1000, 0x5700, 0x4900 };
    Boolean person = kind == kChatLinePerson;
    Boolean label = style == kChatSpeaker;
    Boolean detail = style == kChatDetail || style == kChatFence;
    short x = band.left + 16;
    if (label && person) return;

    if (person || style == kChatCode || style == kChatFence) {
        Rect panel = band;
        InsetRect(&panel, 9, 0);
        if (person) {
            panel.left += (panel.right - panel.left) / 6;
            if (style == kChatBody && g_page.speaker[source]
                && g_page.start[source + 1] == g_page.start[source] + 2
                && (source + 1 == g_page.count
                    || chat_transcript_line_kind(&g_transcript, source + 1) != kind)) {
                short width = 16;
                const unsigned char *p = (const unsigned char *)text;
                while (*p) width += g_widths.body[*p++];
                if (panel.right - width > panel.left) panel.left = panel.right - width;
            }
            x = panel.left + 8;
        }
        RGBBackColor(person ? &wash : &code);
        EraseRect(&panel);
    }
    TextFont(style == kChatCode ? g_mono : g_font);
    TextSize(detail || label ? 9 : kChatTextSize);
    TextFace(label || style == kChatHeading ? bold : normal);
    RGBForeColor(label ? &green : detail ? &muted : &ink);
    if (style == kChatTable) {
        draw_table(x, band, y - 1, runs->table);
    } else if (style == kChatFence) {
        TextFace(bold);
        draw_at(x, y - 1, "Code");
        TextFace(normal);
        if (strcmp(text, "Code")) draw_at(x + 36, y - 1, text);
    } else if (!person && (style == kChatBody || style == kChatHeading)) {
        draw_markdown(x, y - 1, band.right - 16, style, text, runs);
    } else {
        draw_at(x, y - (label ? 0 : 1), text);
    }
    RGBBackColor(&paper);
}

static void emit_transcript(const WorkshopSceneWriter *writer)
{
    Rect f = g_r.transcript;
    Rect inner = f;
    Rect band;
    RgnHandle saved = NewRgn();
    RGBColor white = { 0xFFFF, 0xFFFF, 0xFFFF };
    RGBColor saved_back;
    int fit = visible_lines();
    int lines = page_rows();
    RGBColor saved_fore;
    int i;
    short x = (short)(f.left + 14);
    short y = (short)(f.top + 4 + (kChatLineHeight - 3));

    /* Erase per ROW, never the pane in one go: BeginUpdate clips this
       to the damaged region, and a row's blank moment is microseconds
       where a whole-pane erase is a visible white flash at streaming
       cadence. Every pixel is still reconstructed from state - the
       bands above and below the rows included, for the reset case. */
    if (writer != NULL) {
        workshop_scene_add(writer, kWorkshopScenePanel, "Transcript", &f,
                           true);
        InsetRect(&inner, 1, 1);
    } else {
        GetForeColor(&saved_fore);
        FrameRect(&f);
        InsetRect(&inner, 1, 1);
        if (saved != NULL) {
            GetClip(saved);
            ClipRect(&inner);
        }
        /* EraseRect erases to the port's CURRENT back color, not white - a
           themed back color (workshop_sidebar.c's pattern) left it tinted
           here, so transcript rows painted whatever the port last set. */
        GetBackColor(&saved_back);
        RGBBackColor(&white);
        band = inner;
        band.bottom = (short)(f.top + 4);
        EraseRect(&band);
        band = inner;
        band.top = (short)(f.top + 4 + fit * kChatLineHeight);
        EraseRect(&band);
        TextFont(g_font);
        TextSize(kChatTextSize);
        TextFace(normal);
    }
    for (i = 0; i < fit; ++i) {
        int line = g_top + i;

        band = inner;
        band.top = (short)(f.top + 4 + i * kChatLineHeight);
        band.bottom = (short)(band.top + kChatLineHeight);
        if (writer == NULL) {
            EraseRect(&band);
        }
        if (line < lines) {
            char text[kChatCols];
            int source = chat_page_source(&g_page, line);
            int kind = chat_transcript_line_kind(&g_transcript, source);
            ChatRowStyle runs;
            int style = chat_page_row(&g_page, &g_transcript, &g_widths, line, text, &runs);
            if (style == kChatSpeaker)
                strcpy(text, g_view && !strcmp(g_view, "changes") ? "Patch"
                             : g_view && !strcmp(g_view, "output") ? "Output"
                             : g_view && !strcmp(g_view, "setup") ? "Development"
                             : kind == kChatLinePerson ? "You"
                             : in_codex() ? "Codex" : "Assistant");
            if (writer != NULL) {
                workshop_scene_add(writer, kWorkshopSceneStaticText, text,
                                   &band, true);
            } else {
                if (style == kChatSteps || style == kChatStep || style == kChatFailure
                    || style == kChatElapsed || style == kChatOutput || style == kChatOutputNav)
                    draw_step(band, source, line, style, text);
                else paint_message(band, y, source, kind, style, text, &runs);
            }
            if (writer == NULL && has_selection()
                && source >= sel_lo() && source <= sel_hi()) {
                /* The selection band, from state - the same rows the
                   live tracking inverted. After the text, so the
                   glyphs invert with the row (the sidebar's lesson). */
                InvertRect(&band);
            }
        }
        y = (short)(y + kChatLineHeight);
    }
    if (lines == 0) {
        char empty[80];
        char peer[40];

        conn_peer_label(peer, sizeof peer);
        if (g_view) {
            strcpy(empty, g_history_loading || g_want_history ? "Reading history..."
                : *g_view_query ? "No matches in this conversation." : "No details recorded for this view.");
        } else if (in_codex()) {
            if (!strcmp(g_thread.role, "draft") && !g_thread.project[0])
                strcpy(empty, "Start a conversation without a project.");
            else if (!strcmp(g_thread.role, "draft"))
                snprintf(empty, sizeof empty, "Start a new conversation in %.40s.", g_thread.detail);
            else strcpy(empty, g_history_loading || g_want_history
                          ? "Loading Codex history..." : "No messages on this page.");
        } else if (codex_sidebar()) {
            if (g_chat_count == 1 && !strcmp(g_chats[0].ref, "access"))
                snprintf(empty, sizeof empty, "Choose %.31s or switch to NOW Chat.", g_chats[0].label);
            else if (g_chat_count == 1 && !strcmp(g_chats[0].ref, "check"))
                strcpy(empty, "Check approval on the host or switch to NOW Chat.");
            else if (g_chat_count == 1 && !strcmp(g_chats[0].role, "empty"))
                strcpy(empty, "Switch to NOW Chat above the list.");
            else strcpy(empty, "Open a thread or choose a project for a new chat.");
        } else if (g_model_count > 0) {
            snprintf(empty, sizeof empty, "Start a conversation on %.24s or open a saved chat.",
                     peer);
        } else {
            snprintf(empty, sizeof empty, "Waiting for %.24s's models...",
                     peer);
        }

        if (writer != NULL) {
            band = inner;
            band.top = (short)(f.top + 4);
            band.bottom = (short)(band.top + kChatLineHeight);
            workshop_scene_add(writer, kWorkshopSceneStaticText, empty,
                               &band, true);
        } else {
            TextSize(kChatTextSize);
            TextFace(normal);
            draw_at(x, f.top + 26, empty);
        }
    }
    if (writer == NULL) {
        RGBBackColor(&saved_back);
        RGBForeColor(&saved_fore);
        TextFace(normal);
        TextFont(g_font);
    }
    if (saved != NULL) {
        if (writer == NULL) {
            SetClip(saved);
        }
        DisposeRgn(saved);
    }
}

static void draw_fitted(Rect bounds, const char *s)
{
    Str255 title;
    CopyCStringToPascal(s, title);
    TruncString(bounds.right - bounds.left - 4, title, truncEnd);
    MoveTo(bounds.left + 2, bounds.top + 14);
    DrawString(title);
}

static Boolean activity_visible(void)
{
    return !g_view && !g_search && !g_offline && !*g_request.text &&
        (g_streaming || (in_codex() && !strcmp(g_turn_state, "running")));
}

static void draw_status_line(void)
{
    Rect bounds = g_r.status;
    const char *title = in_codex() ? (*g_thread.title ? g_thread.title : g_thread.label)
        : g_chat_sel >= 0 && g_chat_sel < g_chat_count ? g_chats[g_chat_sel].label
        : chat_transcript_count(&g_transcript) ? "Conversation" : "New conversation";
    const char *notice = g_search == 'K' || g_search == 'F' ? "No match on this page"
        : g_search == 'k' ? "Find a chat or project"
        : g_search ? "Find in conversation"
        : g_view ? (*g_view_query ? "Search results" : !strcmp(g_view, "changes")
            ? "Changes" : !strcmp(g_view, "output") ? "Command output" : !strcmp(g_view, "setup") ? "Development setup" : "Work history")
        : g_streaming && !*g_request.text && !strcmp(g_follow_up, "queue")
            && !strcmp(g_desktop_wait, "approval") ? "Waiting for Desktop approval"
        : g_streaming && !*g_request.text && !strcmp(g_follow_up, "queue")
            && !strcmp(g_desktop_wait, "question") ? "Waiting for a Desktop answer"
        : *g_request.text ? (g_deciding || g_reply_waiting ? "Sending..."
            : g_request.question ? "Your answer needed" : "Approval needed")
        : g_streaming ? (*g_status ? g_status : NULL)
        : g_status[0] ? g_status
        : g_history.newer ? "Choose Latest to reply"
        : NULL;
    bounds.right = g_r.send_button.right;
    if (g_streaming && !in_codex()) bounds.right = g_r.stop_button.left - kChatRowGap;
    if (!g_follow.following || g_history.newer) bounds.right = g_r.latest_button.left - kChatRowGap;
    if (in_codex() ? g_history.more && !g_streaming && !g_history_loading
                   : g_pending_prompt.pending)
        bounds.right = g_r.queue_cancel_button.left - kChatRowGap;
    EraseRect(&bounds);
    if (activity_visible()) {
        RGBColor dot = {0x1800,0x5100,0x8300}, saved;
        Rect r;
        int j, mid = (bounds.top + bounds.bottom) / 2;
        GetForeColor(&saved);
        RGBForeColor(&dot);
        for (j = 0; j < 3; ++j) {
            int x = bounds.left + 6*j;
            SetRect(&r, x, mid-2, x+4, mid+2);
            if (j == (int)((TickCount()/20)%3)) PaintOval(&r);
            else FrameOval(&r);
        }
        RGBForeColor(&saved);
        bounds.left += 20;
    }
    TextFont(g_font);
    TextSize(notice ? 9 : kChatTextSize);
    TextFace(notice ? normal : bold);
    draw_fitted(bounds, notice ? notice : title);
    TextFace(normal);
}

static void draw_input(void)
{
    Rect f = g_r.input;
    RGBColor saved;

    begin_prompt(&saved);
    EraseRect(&f);
    FrameRect(&f);
    if (g_te != NULL) TEUpdate(&(*g_te)->viewRect, g_te);
    RGBBackColor(&saved);
}

/* The saved-chats panel: a framed white well of one-line rows, the
   rail's own shape. Drawn from state alone on the update event, like
   every other rectangle on this page — nothing here is drawn as a side
   effect of a click. */
static void draw_sidebar(void)
{
    RGBColor white = { 0xFFFF, 0xFFFF, 0xFFFF };
    RGBColor saved_back;
    int i;

    if (chat_sessions_view_available()
        || !g_sidebar_shown || g_r.sidebar.right <= g_r.sidebar.left) {
        return;
    }
    GetBackColor(&saved_back);
    RGBBackColor(&white);
    EraseRect(&g_r.sidebar);
    RGBBackColor(&saved_back);
    FrameRect(&g_r.sidebar);
    TextFont(g_font);
    TextSize(9);
    for (i = 0; i < g_r.sidebar_visible; ++i) {
        int index = g_chat_top + i;
        const Rect *row = &g_r.sidebar_rows[i];
        char line[64];

        if (index >= g_chat_count) {
            break;
        }
        TextFace(index == g_chat_sel ? bold : normal);
        /* One glyph for where it was typed. A chat a person wrote at
           the other Mac is the one they need warning about before they
           open it, and a whole word does not fit a 132-pixel row. */
        snprintf(line, sizeof line, "%s %.28s",
                 strcmp(g_chats[index].origin, "guest") == 0 ? "*" : "-",
                 g_chats[index].label);
        draw_at((short)(row->left + 3), (short)(row->bottom - 3), line);
        if (index == g_chat_sel) {
            /* The open one, inverted the way a list marks selection —
               ONCE, after the text, so the glyphs invert with the row.
               Inverting before and after cancelled out under srcOr and
               left white text on the white well: the selected row read
               as empty. */
            InvertRect(row);
        }
    }
    TextFace(normal);
    if (g_chat_count == 0) {
        const char *empty = "(no saved chats)";

        if (g_chats_state == kChatListLoading) {
            empty = "(asking...)";
        } else if (g_chats_state == kChatListUnanswered) {
            /* NOT "(no saved chats)": this side never heard back, and
               claiming the person has none would be inventing an answer
               out of silence. */
            empty = "(no answer)";
        }
        draw_at((short)(g_r.sidebar.left + 4),
                (short)(g_r.sidebar.top + 14), empty);
    }
}

/* The browser paints its own background. Transcript rows erase and
   paint in bands. Erasing both to gray first exposes a blank frame. */
static void chat_opaque(RgnHandle background, RgnHandle scratch)
{
    RectRgn(scratch, &g_r.transcript);
    DiffRgn(background, scratch, background);
    if (g_r.sidebar_visible && chat_sessions_view_available()) {
        RectRgn(scratch, &g_r.sidebar);
        DiffRgn(background, scratch, background);
    }
}

static void chat_draw(void)
{
    emit_transcript(NULL);
    g_drawn_rows = g_page.start[g_page.count];
    draw_sidebar();
    draw_status_line();
    draw_input();
    if (*g_request.text) draw_panel();
    g_shown_dropped = g_transcript.dropped;
    g_shown_lines = chat_transcript_count(&g_transcript);
    g_shown_open_len = g_transcript.feed.open_len;
    note_selection_drawn();
    strncpy(g_shown_status, g_status, sizeof g_shown_status - 1);
}

static void chat_describe_scene(const WorkshopSceneWriter *writer)
{
    emit_transcript(writer);
    if (*g_request.text)
        workshop_scene_add(writer, kWorkshopScenePanel, g_request.title, &g_panel.frame, true);
    /* The saved-chats rows, so what a person can click something else
       can see. A list drawn with QuickDraw and absent from the scene is
       a control that exists for eyes only, which is the shape of gap
       the act plane keeps finding. */
    if (g_r.sidebar_visible) {
        int i;

        workshop_scene_add(writer, kWorkshopScenePanel, "Saved chats",
                           &g_r.sidebar, true);
        for (i = 0; i < g_r.sidebar_visible; ++i) {
            int index = g_chat_top + i;

            if (index >= g_chat_count) {
                break;
            }
            workshop_scene_add(writer, kWorkshopSceneStaticText,
                               g_chats[index].label,
                               &g_r.sidebar_rows[i], true);
        }
    }
    if (g_status[0] != '\0') {
        workshop_scene_add(writer, kWorkshopSceneStaticText, g_status,
                           &g_r.status, true);
    }
    /* The prompt well is a TextEdit record, not a control, so nothing
       else would mention it. Its contents are what the person is still
       typing; the rect is reported, the keystrokes are not. */
    workshop_scene_add(writer, kWorkshopScenePanel, "Prompt", &g_r.input,
                       true);
}

/* Edit>Copy: the transcript and the status line — the prompt's own
   keystrokes are deliberately not described above, so they are not
   copyable either; a person mid-sentence does not want Copy to hand
   someone else what they have not sent yet.

   Served by pointing this page's own describe_scene at a buffer
   instead of at the host, so what lands on the clipboard is by
   construction what the page describes, which is by construction what
   it drew. */
static long chat_copy_text(char *out, long cap)
{
    WorkshopSceneText sink;
    WorkshopSceneWriter writer;

    /* A selection narrows Copy to exactly the rows it covers - from
       the ring, not the screen, so a selection scrolled half out of
       view still copies whole. No selection keeps the whole-page
       scene copy this always was. */
    if (has_selection() && out != NULL && cap > 1) {
        int lines = chat_transcript_count(&g_transcript);
        int lo = sel_lo();
        int hi = sel_hi();
        long used = 0;
        int i;

        if (hi >= lines) {
            hi = lines - 1;
        }
        for (i = lo; i <= hi; ++i) {
            const char *text = chat_transcript_line(&g_transcript, i);
            long n;
            if (i > lo && chat_paragraph_start(&g_transcript, i) < i) {
                if (used > 0) --used;
                if (chat_transcript_line_kind(&g_transcript, i) != kChatLineModel
                    && strlen(text) >= 2) text += 2;
            }
            n = (long)strlen(text);

            if (used + n + 1 > cap - 1) {
                break;                /* what fits, whole rows only */
            }
            memcpy(out + used, text, (size_t)n);
            used += n;
            out[used++] = '\r';
        }
        out[used] = '\0';
        return used;
    }
    workshop_scene_text_begin(&sink, &writer, out, cap);
    chat_describe_scene(&writer);
    return workshop_scene_text_end(&sink);
}

/* Open the chat in sidebar slot `row`. The transcript is CLEARED and
   refilled from the host a page at a time: what was on screen belonged
   to the chat being left, and leaving it there would read as one
   conversation with a seam in it. */
static void open_visible_chat(int row)
{
    const ChatRosterRow *shown = chat_sessions_view_row(row);
    if (!shown) return;
    if (g_chats_state == kChatListLoading || row >= g_chat_count
        || strcmp(shown->ref, g_chats[row].ref)) {
        if (!strcmp(shown->role, "thread") || !*shown->role)
            strcpy(g_next_chat, shown->ref);
        return;
    }
    open_chat(row);
}

static void open_chat(int row)
{
    char err[96];

    g_focus_ref[0] = 0;
    g_focus_row = -1;
    TEActivate(g_te);
    if (row >= 0 && row < g_chat_count &&
        (!*g_chats[row].role || !strcmp(g_chats[row].role, "thread"))) {
        g_next_chat[0] = 0;
        if (g_chats_state == kChatListLoading || g_opening >= 0 || g_submitting
            || g_history_loading || now_wire_chat_ask_pending()) {
            if (row != g_opening || g_managing) strcpy(g_next_chat, g_chats[row].ref);
            return;
        }
    }
    if (g_chats_state == kChatListLoading || g_opening >= 0 || g_submitting) return;
    if (row >= 0 && row < g_chat_count && *g_chats[row].role
        && strcmp(g_chats[row].role, "thread")) {
        if (!strcmp(g_chats[row].role, "empty")) { chat_sessions_view_select(g_chat_sel); return; }
        if (strcmp(g_chats[row].role, "more")) {
            g_focus_row = row;
            strcpy(g_focus_ref, g_chats[row].ref);
        }
        if (!strcmp(g_chats[row].role, "project")) select_destination(g_chats[row].ref);
        if (!strcmp(g_chats[row].ref, "results")) g_query[0] = 0;
        else strcpy(g_toggle, g_chats[row].ref);
        g_want_lists = true;
        return;
    }
    if (row < 0 || (row >= g_chat_count && row != kChatMaxChats)
        || g_opening >= 0 || g_history_loading || now_wire_chat_ask_pending()) {
        chat_sessions_view_select(g_chat_sel);
        strcpy(g_status, g_streaming ? "Stop the answer first"
                                    : "Loading chats. Try again in a moment.");
        inval_status();
        return;
    }
    finish_search();
    if (now_wire_chat_switch(g_chats[row].ref,
                             !strcmp(g_chats[row].origin, "browse"), err, sizeof err) != 0) {
        chat_sessions_view_select(g_chat_sel);
        snprintf(g_status, sizeof g_status, "%.120s", err);
        inval_status();
        return;
    }
    g_opening = row;
    strcpy(g_status, "Opening...");
    inval_status();
}

static void opened_chat(int row)
{
    if (strcmp(g_chats[row].origin, "browse") == 0) {
        g_want_lists = true;
        return;
    }
    g_view = NULL;
    leave_conversation();
    Boolean keep_prompt = row == kChatMaxChats && prompt_size() &&
        (!in_codex() || !strcmp(g_thread.role, "draft")) &&
        !chat_editor_has_draft(g_chats[row].ref);
    memset(&g_thread, 0, sizeof g_thread);
    if (strcmp(g_chats[row].origin, "codex") == 0
        || strcmp(g_chats[row].origin, "archive") == 0) {
        g_thread = g_chats[row];
    }
    g_chat_sel = row == kChatMaxChats ? -1 : row;
    select_destination(g_chats[row].project);
    if (g_query[0]) { g_query[0] = 0; g_want_lists = true; }
    if (in_codex() || !strcmp(g_models_provider, "codex")) want_models();
    show_settings();
    invalidate_conversation();
    clear_queue_projection();
    if (keep_prompt) chat_editor_rebind(g_chats[row].ref);
    else chat_editor_switch(g_te, g_chats[row].ref);
    prompt_grew_or_shrank();
    reset_page();
    reset_history();
    chat_sessions_view_select(*g_next_chat ? pending_chat_row() : row);
    g_top = 0;
    chat_follow_latest(&g_follow);
    inval(&g_r.transcript);
    if (!chat_sessions_view_available()) inval(&g_r.sidebar);
    /* A want: the chat.open above holds the wire's one ask slot until
       its result lands, and asking for history now would orphan it. */
    g_want_history = true;
    g_want_lists = true;
    g_want_queue_list = !in_codex();
}

static void toggle_sidebar(void)
{
    g_sidebar_shown = !g_sidebar_shown;
    g_want_lists = true;
    apply_layout();
    prompt_grew_or_shrank();
    /* The whole body: the transcript changed width, so its wrapped
       lines and the panel beside it are both stale. */
    inval(&g_body);
    if (g_sidebar_shown && g_chat_count == 0
        && g_chats_state != kChatListLoading) {
        g_want_lists = true;
    }
}

static void thread_action(int row, char key)
{
    char name[81] = "", err[96];
    ChatRosterRow *item;
    const char *action;
    if (row < 0 || row >= g_chat_count || g_opening >= 0 || now_wire_chat_ask_pending()) return;
    item = &g_chats[row];
    if (strcmp(item->role, "thread")) return;
    if (key == 'p') {
        if (item->pinned < 0) return;
        action = item->pinned ? "unpin" : "pin";
    } else if (key == 'r') {
        strcpy(name, *item->title ? item->title : item->label);
        if (!chat_rename_thread(name, sizeof name)) return;
        action = "rename";
    } else {
        if (!now_confirm("Archive this thread?", item->label, "Archive")) return;
        action = "archive";
    }
    if (now_wire_chat_manage(item->ref, action, name, err, sizeof err) == 0) {
        g_managing = true;
        g_opening = row;
        strcpy(g_status, "Updating thread...");
    } else snprintf(g_status, sizeof g_status, "%.90s", err);
    inval_status();
}

static void context_menu(int row, Point local)
{
    MenuRef menu;
    short choice;
    ChatRosterRow *item;
    if (row < 0 || row >= g_chat_count || now_wire_chat_ask_pending()) return;
    item = &g_chats[row];
    if (strcmp(item->role, "thread") && !item->draft[0]) return;
    menu = NewMenu(149, (ConstStr255Param)"\p");
    if (!menu) return;
    if (item->draft[0]) AppendMenu(menu, (ConstStr255Param)"\pNew Chat Here");
    else {
        AppendMenu(menu, item->pinned == 1 ? (ConstStr255Param)"\pUnpin" : (ConstStr255Param)"\pPin");
        AppendMenu(menu, (ConstStr255Param)"\pRename...;Archive...");
        if (item->pinned < 0) DisableMenuItem(menu, 1);
    }
    InsertMenu(menu, hierMenu);
    LocalToGlobal(&local);
    choice = LoWord(PopUpMenuSelect(menu, local.v, local.h, 1));
    DeleteMenu(149);
    DisposeMenu(menu);
    if (choice == 1 && item->draft[0]) start_project(row);
    else if (choice >= 1 && choice <= 3) thread_action(row, "pra"[choice - 1]);
}

/* Keep the disclosure under the pointer. A subsequent delta must not
   pull the reader away from the output she just opened. */
static void reflow_activity(int top)
{
    g_page.count = 0;
    page_rows();
    scroll_to(top, false);
    if (g_top == max_top() && !g_history.newer) chat_follow_latest(&g_follow);
    else chat_follow_browse(&g_follow);
    sync_latest_control();
    sync_scrollbar();
    inval(&g_r.transcript);
}

static Boolean activate_step(int row)
{
    ChatDisclosure *d = &g_page.disclosure;
    int source, style, top = g_top;
    char label[kChatCols], err[96];
    if (g_view || row < 0 || row >= page_rows()) return false;
    source = chat_page_source(&g_page, row);
    if (source < 0 || source >= g_transcript.count) return false;
    if (g_transcript.kind[source] != kChatLineWork &&
        g_transcript.kind[source] != kChatLineFailure) return false;
    style = chat_page_text(&g_page, &g_transcript, &g_widths, row, label);
    if (style == kChatSteps) {
        chat_group_toggle(&g_page, &g_transcript, source);
        if (row >= g_top + visible_lines()-2) top = row - visible_lines()/3;
    } else if ((style == kChatStep || style == kChatFailure || style == kChatOutputNav)
               && chat_step_command(&g_transcript, source)) {
        const char *ref = g_transcript.step[source].call;
        if (now_wire_chat_ask_pending() || g_history_loading) return true;
        if (style != kChatOutputNav && !strcmp(ref, d->selected)) {
            d->selected[0] = 0;
        } else {
            int offset = style == kChatOutputNav && d->more ? d->offset + d->size : 0;
            if (now_wire_chat_view(offset, "output", ref, err, sizeof err)) {
                snprintf(g_status, sizeof g_status, "%.95s", err);
                inval_status();
                return true;
            }
            strcpy(d->selected, ref);
            d->offset = offset;
            d->size = 1;
            d->more = false;
            strcpy(d->rows[0].text, "Reading command output...");
            top = g_page.start[source] - 1;
            if (top < 0) top = 0;
        }
    } else return false;
    reflow_activity(top);
    return true;
}

static Boolean scroll_table(int source, int direction)
{
    int header, end;
    if (!chat_table_scroll(&g_page, source, direction)) return false;
    header = g_page.header[source];
    end = header + 1;
    while (end < g_page.count && g_page.style[end] == kChatTable
           && g_page.header[end] == header) ++end;
    inval_rows(header, end);
    return true;
}

static Boolean chat_click(const EventRecord *event, Point local)
{
    ControlRef control;
    ControlPartCode part;
    int row;

    if (g_r.sidebar_visible && local.h >= g_r.sidebar.right &&
        local.h < g_r.transcript.left && local.v >= g_r.sidebar.top) {
        while (StillDown()) {
            now_wire_pump();
            GetMouse(&local);
        }
        g_width = local.h - g_r.sidebar.left;
        if (g_width < 150) g_width = 150;
        if (g_width > 320) g_width = 320;
        apply_layout();
        inval(&g_body);
        g_want_lists = true;
        return true;
    }
    part = FindControl(local, g_owner, &control);
    if (part && *g_request.text) {
        for (int i = 0; i < kPanelControls; ++i) {
            char ref[9];
            if (control != g_panel_btn[i]) continue;
            strcpy(ref, g_request.allow);
            if (TrackControl(control, local, i == kChoices ? (ControlActionUPP)-1L : now_pump_action())
                && !strcmp(ref, g_request.allow)) {
                if (i == kDetails) detail_page();
                else if (i == kChoices) sync_panel();
                else reply_request(i == kAccept);
            }
            return true;
        }
    }
    if (control == g_destination && part != 0) {
        if (g_streaming || g_submitting || g_history_loading || g_want_history ||
            g_opening >= 0 || now_wire_chat_ask_pending()) {
            strcpy(g_status, "Finish the current request before changing projects.");
            inval_status();
        } else if (TrackControl(control, local, (ControlActionUPP)-1L)) {
            int picked = GetControlValue(control);
            int index = picked - (codex_sidebar() ? 1 : 2);
            if (picked == 1) g_folder_ref[0] = 0;
            else if (index >= 0 && index < g_project_count) strcpy(g_folder_ref, g_projects[index].ref);
            else return true;
            if (codex_sidebar() || chat_transcript_count(&g_transcript)) {
                new_chat();
            } else {
                char err[96];
                if (now_wire_chat_project(*g_folder_ref ? "select" : "none",
                                          g_folder_ref, NULL, NULL, err, sizeof err) == 0)
                    g_filing_project = true;
                else {
                    snprintf(g_status, sizeof g_status, "%.95s", err);
                    inval_status();
                }
            }
        }
        return true;
    }
    if (control == g_harness && part != 0) {
        if (g_streaming || g_opening >= 0 || g_want_history || g_history_loading || now_wire_chat_ask_pending()) {
            strcpy(g_status, "Finish the current request before switching harnesses.");
            inval_status();
        } else if (TrackControl(control, local, (ControlActionUPP)-1L)) {
            Boolean next = GetControlValue(control) == 1;
            if (GetControlValue(control) == 3) {
                SetControlValue(control, codex_sidebar() ? 1 : 2);
                return true;
            }
            if (next != codex_sidebar()) {
                strcpy(g_scope, next ? "codex" : "now");
                g_toggle[0] = g_folder_ref[0] = g_query[0] = 0;
                g_project_count = 0;
                rebuild_project_popup();
                finish_search();
                g_focus_ref[0] = 0;
                g_focus_row = -1;
                if (!next) new_chat();
                if (next) {
                    leave_conversation();
                    g_view = NULL;
                    chat_editor_switch(g_te, "");
                    reset_page();
                    g_chat_sel = -1;
                    reset_history();
                    g_top = 0;
                    sync_scrollbar();
                    clear_queue_projection();
                }
                show_settings();
                g_want_lists = true;
                inval(&g_body);
            }
        }
        return true;
    }
    if (chat_sessions_view_owns(control) && part != 0) {
        row = chat_sessions_hit(local, &g_r.sidebar);
        if (event->modifiers & controlKey) {
            context_menu(row, local);
            return true;
        }
        if (row >= 0 && row < g_chat_count && !strcmp(g_chats[row].role, "project")) {
            select_destination(g_chats[row].ref);
            if (event->modifiers & optionKey) { start_project(row); return true; }
        }
        chat_sessions_view_track(local);
        return true;
    }
    if (control == g_more_btn && part != 0) {
        if (TrackControl(g_more_btn, local, now_pump_action())) {
            g_more = !g_more;
            composer_controls();
            invalidate_conversation();
        }
        return true;
    }
    if (control == g_provider_popup && part != 0) {
        /* Popup CDEFs run their own action; never hand them the pump. */
        if (TrackControl(g_provider_popup, local,
                         (ControlActionUPP)-1L) != 0) {
            int picked = GetControlValue(g_provider_popup) - 1;

            if (picked >= 0 && picked < g_provider_count
                && picked != g_provider_sel) {
                g_provider_sel = picked;
                sync_mode_popup();
                want_models();        /* lazy: listed on selection */
            }
        }
        return true;
    }
    if (desktop_owned() && (control == g_model_popup || control == g_effort_popup
                            || control == g_mode_popup)) return true;
    if (control == g_effort_popup && part != 0) {
        if (TrackControl(control, local, (ControlActionUPP)-1L)) {
            int picked = GetControlValue(control) - 1;
            if (picked >= 0 && picked < g_effort_count) g_effort_sel = picked;
        }
        return true;
    }
    if (control == g_model_popup && part != 0) {
        if (TrackControl(g_model_popup, local,
                         (ControlActionUPP)-1L) != 0) {
            int picked = GetControlValue(g_model_popup) - 1;

            if (picked >= 0 && picked < g_model_count) {
                if (picked != g_model_sel) {
                    g_model_sel = picked;
                    rebuild_effort_popup();
                }
            }
        }
        return true;
    }
    if (control == g_mode_popup && part != 0) {
        if (TrackControl(g_mode_popup, local, (ControlActionUPP)-1L) != 0) {
            int picked = GetControlValue(g_mode_popup) - 1;

            if (picked >= 0
                && picked < (int)(sizeof kChatModes / sizeof kChatModes[0])) {
                if (!in_codex()) g_mode_sel = picked;
                else {
                    if (picked != 2 || g_codex_mode == 2 ||
                        now_choose("Bypass Codex safeguards?",
                                   "Allow full host and network access.",
                                   "Cancel", "Bypass") == kNowChoiceAlternative)
                        g_codex_mode = picked;
                    SetControlValue(g_mode_popup, (short)(g_codex_mode + 1));
                }
            }
        }
        return true;
    }
    if (control == g_project_popup && part != 0) {
        short before = GetControlValue(g_project_popup);

        if (TrackControl(g_project_popup, local,
                         (ControlActionUPP)-1L) != 0) {
            int picked = GetControlValue(g_project_popup) - 1;
            char err[96];
            int ok;

            /* Item 1 is always the decline, so the index into the
               roster is one less than the item. */
            if (picked == 0) {
                ok = now_wire_chat_project("none", NULL, NULL, NULL,
                                           err, sizeof err) == 0;
            } else if (picked - 1 < g_project_count) {
                ok = now_wire_chat_project("select",
                                           g_projects[picked - 1].ref,
                                           NULL, NULL, err,
                                           sizeof err) == 0;
            } else if (picked == g_project_count + 2) {
                char name[48];
                char home[8];
                Boolean got;

                /* The verb row. The popup must not sit on it while the
                   dialog runs - it is not a state a person can be in. */
                SetControlValue(g_project_popup, before);
                Draw1Control(g_project_popup);
                ok = 1;
                /* The dialog owns the port until it is disposed, and it
                   pumps the wire meanwhile: no popup of ours may draw
                   until it is gone. */
                g_modal_up = true;
                got = now_chat_project_new(name, sizeof name,
                                           home, sizeof home);
                g_modal_up = false;
                /* Once, on the way out: whatever landed while the
                   dialog was up mutated the menus and drew nothing. */
                rebuild_provider_popup();
                rebuild_model_popup();
                rebuild_project_popup();
                rebuild_skills_popup();
                if (!got) return true;
                ok = now_wire_chat_project("create", NULL, name, home, err, sizeof err) == 0;
            } else {
                return true;           /* the separator */
            }
            if (ok) g_filing_project = true;
            if (!ok) {
                snprintf(g_status, sizeof g_status, "%.120s", err);
                inval_status();
            }
        }
        return true;
    }
    if (control == g_skills_popup && part != 0) {
        if (TrackControl(g_skills_popup, local,
                         (ControlActionUPP)-1L) != 0) {
            int picked = GetControlValue(g_skills_popup) - 2;

            /* Item 1 is the label; rows follow. Choosing one TYPES the
               command into the prompt - the person still sends it, so
               the popup is a shortcut for the slash, not a new path. */
            SetControlValue(g_skills_popup, 1);
            Draw1Control(g_skills_popup);
            if (picked >= 0 && picked < g_skill_count && g_te != NULL) {
                char insert[48];
                long len;

                snprintf(insert, sizeof insert, "%s ",
                         g_skills[picked].command);
                len = (long)strlen(insert);
                if (prompt_size() + len <= kChatPromptMax) {
                    RGBColor saved;
                    begin_prompt(&saved);
                    TEInsert(insert, len, g_te);
                    RGBBackColor(&saved);
                    prompt_grew_or_shrank();
                } else {
                    strcpy(g_status, "The prompt is full");
                    inval_status();
                }
            }
        }
        return true;
    }
    if (control == g_sidebar_toggle && part != 0) {
        if (TrackControl(g_sidebar_toggle, local, now_pump_action()) != 0) {
            toggle_sidebar();
        }
        return true;
    }
    if (control == g_new_btn && part != 0) {
        if (TrackControl(g_new_btn, local, now_pump_action()) != 0) {
            new_chat();
        }
        return true;
    }
    if (control == g_send_btn && part != 0) {
        if (TrackControl(g_send_btn, local, now_pump_action()) != 0) {
            send_or_queue();
        }
        return true;
    }
    if (control == g_stop_btn && part != 0) {
        if (TrackControl(g_stop_btn, local, now_pump_action()) != 0) {
            stop_turn();
        }
        return true;
    }
    if (control == g_latest_btn && part != 0) {
        if (TrackControl(g_latest_btn, local, now_pump_action()) != 0) {
            if (g_history_loading) return true;
            if (g_history.newer) {
                reset_history();
                g_want_history = true;
            }
            chat_follow_latest(&g_follow);
            g_top = max_top();
            sync_scrollbar();
            sync_workbench_controls();
            inval(&g_r.transcript);
        }
        return true;
    }
    if (control == g_queue_cancel_btn && part != 0) {
        if (TrackControl(g_queue_cancel_btn, local, now_pump_action()) != 0) {
            if (in_codex()) {
                g_jump_earlier = true;
                g_want_history = true;
            }
            else cancel_queue();
        }
        return true;
    }
    if (control == g_scroll && part != 0) {
        if (part == kControlIndicatorPart) {
            /* Thumb tracking takes NULL; the value lands at mouse-up. */
            if (TrackControl(g_scroll, local, NULL) != 0) {
                scroll_to(GetControlValue(g_scroll), true);
            }
        } else {
            TrackControl(g_scroll, local, g_scroll_action_upp);
        }
        return true;
    }
    row = chat_layout_sidebar_row_at(&g_r, local.h, local.v);
    if (row >= 0) {
        open_chat(g_chat_top + row);
        return true;
    }
    if (PtInRect(local, &g_r.input)) {
        g_focus_ref[0] = 0;
        g_focus_row = -1;
        TEActivate(g_te);
        if (has_selection()) {
            invert_transcript_rows(sel_lo(), sel_hi() + 1);
            chat_transcript_clear_selection(&g_transcript);
        }
        if (g_te != NULL) {
            /* TEClick tracks selection until mouse-up without pumping
               the wire - the same brief, unavoidable stall as a thumb
               drag, and documented with them. */
            RGBColor saved;
            begin_prompt(&saved);
            TEClick(local, (event->modifiers & shiftKey) != 0, g_te);
            RGBBackColor(&saved);
        }
        return true;
    }
    if (PtInRect(local, &g_r.transcript)) {
        int line = transcript_line_at(local);
        if (g_te) TESetSelect(prompt_size(), prompt_size(), g_te);

        if (line >= 0 && line < g_page.count && g_page.style[line] == kChatTable
            && g_page.header[line] == line
            && g_top + (local.v - g_r.transcript.top - 4) / kChatLineHeight
               == g_page.start[line] + g_page.speaker[line]) {
            int x = local.h - g_r.transcript.left - 17;
            int direction = x >= 0 && x < kTableArrow ? -1 :
                            x >= g_page.width - kTableArrow && x < g_page.width ? 1 : 0;
            if (direction && scroll_table(line, direction)) return true;
        }
        /* Row selection. This tracking loop is OURS, so pump.h's rule
           binds it: every pass services the wire. Unlike TEClick above
           - a Toolbox loop with no hook to give - nothing here stops us
           calling now_wire_pump, and not calling it left the connection
           dead for as long as a finger rested on the transcript: the
           15 s ask deadline never evaluated, no deltas drained, no ping
           answered, and the CPU pegged, because a mouse held still made
           this a spin loop.

           Feedback is drawn live (the delta rows invert as the mouse
           moves); the state redraws identically on the next update
           event. The OLD band comes off by hand first - an invalidation
           cannot repaint while the mouse is down, so leaving it to
           clear_selection alone left the previous highlight on screen
           for the whole drag. */
        if (has_selection()) {
            invert_transcript_rows(sel_lo(), sel_hi() + 1);
        }
        clear_selection();
        if (line >= 0 && activate_step(g_top + (local.v - g_r.transcript.top - 4) / kChatLineHeight))
            return true;
        if (line >= 0) {
            Point where;

            chat_transcript_select(&g_transcript, line, line);
            invert_transcript_rows(line, line + 1);
            while (StillDown()) {
                int hit;
                int old_lo;
                int old_hi;

                now_wire_pump();
                if (!has_selection()) {
                    /* The ring rolled every selected row away while the
                       mouse was down; there is nothing left to extend. */
                    break;
                }
                GetMouse(&where);
                hit = transcript_line_at(where);
                if (hit < 0 || hit == sel_extent()) {
                    continue;
                }
                old_lo = sel_lo();
                old_hi = sel_hi();
                chat_transcript_select(&g_transcript, sel_anchor(), hit);
                /* Invert only what changed sides. */
                if (sel_lo() < old_lo) {
                    invert_transcript_rows(sel_lo(), old_lo);
                } else if (sel_lo() > old_lo) {
                    invert_transcript_rows(old_lo, sel_lo());
                }
                if (sel_hi() > old_hi) {
                    invert_transcript_rows(old_hi + 1, sel_hi() + 1);
                } else if (sel_hi() < old_hi) {
                    invert_transcript_rows(sel_hi() + 1, old_hi + 1);
                }
            }
            /* Live tracking drew the settled band itself; idle must not
               read it as damage and repaint the pane behind it. */
            note_selection_drawn();
        }
        return true;
    }
    (void)event;
    return false;
}

static Boolean contains_query(const char *text, const char *query)
{
    size_t n = strlen(query);
    size_t left = strlen(text);
    if (!n) return false;
    for (; left >= n; ++text, --left)
    {
        size_t i;
        for (i = 0; i < n; ++i) {
            unsigned char a = text[i], b = query[i];
            if (a >= 'A' && a <= 'Z') a += 32;
            if (b >= 'A' && b <= 'Z') b += 32;
            if (a != b) break;
        }
        if (i == n) return true;
    }
    return false;
}

static void leave_view(void)
{
    if (!g_view || g_history_loading) return;
    g_view = NULL;
    reset_page();
    chat_transcript_copy(&g_transcript, &g_back_transcript);
    g_history = g_back_history;
    g_follow = g_back_follow;
    g_top = g_back_top;
    g_want_history = g_prefetch = g_jump_earlier = false;
    g_status[0] = 0;
    sync_scrollbar();
    sync_workbench_controls();
    inval(&g_r.transcript);
}

static void inspect_history(const char *view, const char *query)
{
    if (g_view) leave_view();
    if (g_streaming || g_history_loading || g_opening >= 0 || g_offline) return;
    chat_transcript_copy(&g_back_transcript, &g_transcript);
    g_back_history = g_history;
    g_back_follow = g_follow;
    g_back_top = g_top;
    g_view = view;
    strcpy(g_view_query, query);
    reset_history();
    reset_page();
    chat_follow_latest(&g_follow);
    g_top = 0;
    g_want_history = true;
    sync_workbench_controls();
    inval(&g_r.transcript);
}

static void find_in_page(void)
{
    static char query[kChatPromptMax + 1];
    Boolean chats = g_search == 'k' || g_search == 'K';
    int i, count = chats ? g_chat_count : chat_transcript_count(&g_transcript);
    int from = chats ? g_chat_sel : sel_hi();
    prompt_text(query, sizeof query);
    if (chats && strcmp(g_scope, "restore")) {
        snprintf(g_query, sizeof g_query, "%.80s", query);
        finish_search();
        if (!g_sidebar_shown) toggle_sidebar();
        g_want_lists = true;
        return;
    }
    if (!*query) { finish_search(); return; }
    for (i = 1; i <= count; ++i) {
        int j = (from + i) % count;
        if (chats) {
            if (!contains_query(g_chats[j].label, query)
                && !contains_query(g_chats[j].detail, query)) continue;
            finish_search();
            open_chat(j);
        } else {
            if (!contains_query(chat_transcript_line(&g_transcript, j), query)) continue;
            finish_search();
            j = chat_paragraph_start(&g_transcript, j);
            page_rows();
            scroll_to(g_page.start[j], true);
            chat_transcript_select(&g_transcript, j, j);
            inval(&g_r.transcript);
        }
        return;
    }
    if (!chats && !g_streaming && !g_history_loading && g_opening < 0
        && !g_offline && strlen(query) <= 80 && (in_codex() || g_chat_sel >= 0)) {
        finish_search();
        inspect_history("search", query);
        return;
    }
    g_search = chats ? 'K' : 'F';
    TESetSelect(0, prompt_size(), g_te);
    inval_status();
}

Boolean chat_edit_enabled(char key)
{
    if (!g_visible || !g_te) return false;
    if (key == 'p' || key == 'r' || key == 'h')
        return g_focus_row < 0 && g_chat_sel >= 0 && g_chat_sel < g_chat_count
            && !strcmp(g_chats[g_chat_sel].role, "thread")
            && (key != 'p' || g_chats[g_chat_sel].pinned >= 0);
    if (key == 'e' || key == 't' || key == 'u' || key == 'g' || key == 'q')
        return !g_search && !g_offline && !g_history_loading && g_opening < 0 &&
            (!codex_sidebar() || in_codex()) && !*g_request.text && !g_streaming &&
            (key == 'e' || (!prompt_size() && !reading_only() && (key != 'q' || has_selection())));
    if (key == 'w' || key == 'y' || key == 'o')
        return !g_streaming && !g_search && !g_offline && !g_history_loading
            && g_opening < 0 && (in_codex() || g_chat_sel >= 0)
            && (key != 'y' || in_codex());
    if (key == 'j') return *g_request.text && !g_deciding && !g_search;
    if (key == 'd') return *g_recovery && !g_search && !prompt_size()
        && !g_offline && !reading_only() && (!codex_sidebar() || in_codex());
    if (key == 'c') return (*g_te)->selEnd > (*g_te)->selStart;
    if (key == 'b' || key == 'n' || key == 'f' || key == 'k') return true;
    if (key == '.') return g_streaming;
    if (reading_only() && !g_search) return false;
    if (key == 'x') return (*g_te)->selEnd > (*g_te)->selStart;
    if (key == 'z') return !g_search && chat_editor_undoable();
    if (key == 'a') return prompt_size() > 0;
    return key == 'v' || key == 'l';
}

Boolean chat_edit(char key)
{
    RGBColor saved;
    if (!chat_edit_enabled(key)) return false;
    if (key == 'e') { inspect_history("setup", ""); return true; }
    if (key == 't' || key == 'u' || key == 'g' || key == 'q') {
        static char draft[kChatPromptMax + 1];
        if (key == 'q') {
            int i;
            long bytes = 0;
            for (i = sel_lo(); i <= sel_hi(); ++i)
                bytes += 1 + (long)strlen(chat_transcript_line(&g_transcript, i));
            if (bytes > kChatPromptMax - 64) {
                strcpy(g_status, "Select a smaller excerpt.");
                inval_status();
                return true;
            }
            strcpy(draft, "Review this excerpt:\r");
            chat_copy_text(draft + strlen(draft), sizeof draft - strlen(draft));
        } else {
            chat_development_draft(key, draft, sizeof draft);
        }
        if (g_view) leave_view();
        prompt_set(draft);
        prompt_grew_or_shrank();
        sync_workbench_controls();
        return true;
    }
    if (key == 'w' || key == 'y' || key == 'o') {
        inspect_history(key == 'w' ? "work" : key == 'y' ? "changes" : "output", "");
        return true;
    }
    if (key == 'j') { detail_page(); return true; }
    if (key == 'd') {
        prompt_set(g_recovery);
        g_recovery[0] = 0;
        g_uncertain = false;
        prompt_grew_or_shrank();
        sync_workbench_controls();
        return true;
    }
    if (key == 'p' || key == 'r' || key == 'h') { thread_action(g_chat_sel, key); return true; }
    if (key == 'b') { toggle_sidebar(); return true; }
    if (key == 'n') { new_chat(); return true; }
    if (key == '.') { stop_turn(); return true; }
    if (key == 'l') {
        g_focus_row = -1;
        g_focus_ref[0] = 0;
        finish_search();
        clear_selection();
        TEActivate(g_te);
        TESelView(g_te);
        return true;
    }
    if (key == 'f' || key == 'k') {
        if (!g_search) {
            prompt_text(g_saved_prompt, sizeof g_saved_prompt);
            g_saved_start = (*g_te)->selStart;
            g_saved_end = (*g_te)->selEnd;
            prompt_set("");
        }
        g_focus_row = -1;
        g_focus_ref[0] = 0;
        g_search = key;
        clear_selection();
        TESetSelect(0, prompt_size(), g_te);
        TEActivate(g_te);
        sync_workbench_controls();
        inval_status();
        return true;
    }
    begin_prompt(&saved);
    if (g_choices && !g_search && (key == 'v' || key == 'x' || key == 'z'))
        SetControlValue(g_panel_btn[kChoices], 1);
    if (!chat_editor_edit(g_te, key)) {
        strcpy(g_status, "Check the clipboard text and prompt length.");
        inval_status();
    }
    RGBBackColor(&saved);
    prompt_grew_or_shrank();
    inval(&g_r.input);
    return true;
}

void chat_repeat_key(const EventRecord *event)
{
    unsigned char c = (unsigned char)(event->message & charCodeMask);
    if (!g_visible || !g_te || g_focus_row >= 0 || (!g_search && reading_only())
        || !chat_repeatable(c, prompt_size() > 0)) return;
    if (c >= 32 && c != 127 && prompt_size() >= kChatPromptMax
        && (*g_te)->selStart == (*g_te)->selEnd) return;
    prompt_key((short)(char)c);
}

static Boolean chat_key(const EventRecord *event)
{
    char c = (char)(event->message & charCodeMask);

    if (!g_visible) {
        return false;
    }
    if ((event->modifiers & cmdKey) != 0) {
        return false;                 /* menu equivalents stay the app's */
    }
    if (*g_request.text && !g_search && !g_view && (event->modifiers & controlKey)
        && (c == 25 || c == 14 || c == 'y' || c == 'n')) {
        if (event->what == keyDown) reply_request(c == 25 || c == 'y');
        return true;
    }
    if (!g_search && c == 27 && g_view) { leave_view(); return true; }
    if (!g_search && c == 27 && *g_query) {
        g_focus_ref[0] = 0;
        g_focus_row = -1;
        TEActivate(g_te);
        g_query[0] = 0;
        g_want_lists = true;
        return true;
    }
    if (g_search && c == 27) { finish_search(); return true; }
    if (g_search && (c == 13 || c == 3)) { find_in_page(); return true; }
    if (!g_search && c == 9 && g_r.sidebar_visible && g_chat_count) {
        if (g_focus_row < 0) {
            g_focus_row = g_chat_sel >= 0 ? g_chat_sel : 0;
            strcpy(g_focus_ref, g_chats[g_focus_row].ref);
            chat_sessions_view_select(g_focus_row);
            TEDeactivate(g_te);
        } else {
            g_focus_row = -1;
            g_focus_ref[0] = 0;
            TEActivate(g_te);
        }
        return true;
    }
    if (!g_search && g_focus_row >= 0 && g_focus_row < g_chat_count) {
        ChatRosterRow *item = &g_chats[g_focus_row];
        if (c >= 32 && c < 127) {
            static char prefix[32];
            static unsigned long last;
            int i;
            unsigned long now = TickCount();
            if (now - last > 60) prefix[0] = 0;
            last = now;
            if (strlen(prefix) < sizeof prefix - 1) strncat(prefix, &c, 1);
            for (i = 0; i < g_chat_count; ++i) {
                int j = (g_focus_row + i) % g_chat_count;
                char start[32];
                snprintf(start, sizeof start, "%.*s", (int)strlen(prefix), g_chats[j].label);
                if (!contains_query(start, prefix)) continue;
                g_focus_row = j;
                strcpy(g_focus_ref, g_chats[j].ref);
                if (*g_chats[j].draft) select_destination(g_chats[j].ref);
                chat_sessions_view_select(j);
                break;
            }
            return true;
        }
        if (c == 13 || c == 3) {
            if (g_focus_row == g_chat_sel && !strcmp(item->role, "thread")) {
                g_focus_row = -1;
                g_focus_ref[0] = 0;
                TEActivate(g_te);
            } else open_chat(g_focus_row);
            return true;
        }
        if (c == 0x1c || c == 0x1d) {
            if ((!strcmp(item->role, "project") || !strcmp(item->role, "section")) &&
                ((c == 0x1d) != item->expanded)) open_chat(g_focus_row);
            else if (c == 0x1c && *item->parent) {
                int i;
                for (i = g_focus_row - 1; i >= 0; --i) {
                    if (strcmp(item->parent, g_chats[i].ref)) continue;
                    g_focus_row = i;
                    strcpy(g_focus_ref, g_chats[i].ref);
                    chat_sessions_view_select(i);
                    break;
                }
            }
            return true;
        }
        if (c == 27) {
            g_focus_row = -1;
            g_focus_ref[0] = 0;
            chat_sessions_view_select(g_chat_sel);
            TEActivate(g_te);
            return true;
        }
        if (c != 0x1E && c != 0x1F) return true;
    }
    /* Empty composer only. The sidebar owns disclosure arrows and
       TextEdit owns all caret movement once there is a draft. */
    if (!g_search && g_focus_row < 0 && !prompt_size() && (c == 0x1c || c == 0x1d)) {
        int row, bottom = g_top + visible_lines(), lines = page_rows();
        for (row = g_top; row < bottom && row < lines; ++row) {
            int source = chat_page_source(&g_page, row);
            if (source >= 0 && g_page.style[source] == kChatTable
                && g_page.table[g_page.header[source]].wide)
                return scroll_table(source, c == 0x1c ? -1 : 1);
        }
        if (!g_view) {
            int direction = c == 0x1d;
            if (!direction && *g_page.disclosure.selected) {
                g_page.disclosure.selected[0] = 0;
                reflow_activity(g_top);
                return true;
            }
            for (row = (bottom < lines ? bottom : lines) - 1; row >= g_top; --row) {
                int i = chat_page_source(&g_page, row);
                if (g_page.group[i] && g_page.start[i] == row
                    && (g_page.style[i] == kChatSteps) == direction)
                    return activate_step(row);
                if (direction && (g_page.style[i] == kChatStep || g_page.style[i] == kChatFailure)
                    && chat_step_command(&g_transcript, i)
                    && row == g_page.start[i] + g_page.group[i]) return activate_step(row);
            }
        }
    }
    if (!g_search && (c == 0x1E || c == 0x1F) && (g_focus_row >= 0 || prompt_size() == 0)
        && g_r.sidebar_visible && g_chat_count > 0) {
        int from = g_focus_row >= 0 ? g_focus_row : g_chat_sel;
        int row = from < 0 ? 0 : from + (c == 0x1E ? -1 : 1);
        if (row >= 0 && row < g_chat_count) {
            g_focus_row = row;
            strcpy(g_focus_ref, g_chats[row].ref);
            if (*g_chats[row].draft) select_destination(g_chats[row].ref);
            chat_sessions_view_select(row);
        }
        return true;
    }
    if ((event->modifiers & controlKey) && c >= '0' && c <= '9') {
        if (c == '0') g_want_lists = true;
        else open_chat(c - '1');
        return true;
    }
    if (c == '\r' || c == 3) {
        /* Shift-Return is an actual TextEdit newline. Plain Return
           submits when idle and queues while busy; Stop stays separate. */
        if ((event->modifiers & shiftKey) != 0 && g_te != NULL) {
            if (reading_only() || (prompt_size() >= kChatPromptMax
                && (*g_te)->selStart == (*g_te)->selEnd)) return true;
            prompt_key('\r');
        } else {
            send_or_queue();
        }
        return true;
    }
    if (c == 0x0B || c == 0x0C) {     /* page up / page down */
        scroll_to(g_top + (c == 0x0C ? visible_lines() - 1
                                     : -(visible_lines() - 1)), true);
        return true;
    }
    g_focus_ref[0] = 0;
    g_focus_row = -1;
    if (g_search == 'K') g_search = 'k';
    if (g_search == 'F') g_search = 'f';
    if (!g_search && reading_only()) return true;
    if (g_te != NULL) {
        /* The contract's cap, enforced at the door: a printable key at
           the limit is dropped unless it replaces a selection; editing
           keys always pass. TEKey draws its own change - no inval. */
        if ((unsigned char)c >= 0x20
            && prompt_size() >= kChatPromptMax
            && (*g_te)->selStart == (*g_te)->selEnd) {
            return true;
        }
        prompt_key((short)c);
        return true;
    }
    return false;
}

static void chat_activate(Boolean active)
{
    if (g_provider_popup == NULL) {
        return;
    }
    if (active) {
        ActivateControl(g_more_btn);
        ActivateControl(g_provider_popup);
        ActivateControl(g_model_popup);
        ActivateControl(g_effort_popup);
        set_hilite(g_model_popup, desktop_owned() ? 255 : 0);
        set_hilite(g_effort_popup, desktop_owned() || g_effort_count < 2 ? 255 : 0);
        ActivateControl(g_mode_popup);
        sync_mode_popup();
        ActivateControl(g_harness);
        ActivateControl(g_destination);
        ActivateControl(g_new_btn);
        ActivateControl(g_send_btn);
        for (int i = 0; i < kPanelControls; ++i) ActivateControl(g_panel_btn[i]);
        sync_panel();
        ActivateControl(g_stop_btn);
        ActivateControl(g_latest_btn);
        ActivateControl(g_queue_cancel_btn);
        ActivateControl(g_scroll);
        chat_sessions_view_activate(true);
        if (g_te != NULL && g_visible) {
            TEActivate(g_te);
        }
    } else {
        DeactivateControl(g_more_btn);
        DeactivateControl(g_provider_popup);
        DeactivateControl(g_model_popup);
        DeactivateControl(g_effort_popup);
        DeactivateControl(g_mode_popup);
        DeactivateControl(g_harness);
        DeactivateControl(g_destination);
        DeactivateControl(g_new_btn);
        DeactivateControl(g_send_btn);
        for (int i = 0; i < kPanelControls; ++i) DeactivateControl(g_panel_btn[i]);
        DeactivateControl(g_stop_btn);
        DeactivateControl(g_latest_btn);
        DeactivateControl(g_queue_cancel_btn);
        DeactivateControl(g_scroll);
        chat_sessions_view_activate(false);
        if (g_te != NULL) {
            TEDeactivate(g_te);
        }
    }
}

/* A modal pumps the wire. Keep the displayed action and both one-use
   refs together even if the host cancels the turn during review. */
/* The transcript holds the complete scrollable action. The final native
   choice never grants authority on Return or on a stale request. */
static void chat_idle(void)
{
    int count;

    /* Nearly free: compare the caches, invalidate only what moved. */
    if (!g_visible) {
        return;
    }
    {
        static unsigned long next;
        static Boolean shown;
        Boolean visible = activity_visible();
        if (shown != visible) { shown = visible; inval_status(); }
        else if (visible && (long)(TickCount()-next) >= 0) {
            Rect pulse = g_r.status;
            next = TickCount()+20;
            pulse.right = pulse.left+18;
            inval(&pulse);
        }
    }
    count = chat_transcript_count(&g_transcript);
    if (count != g_shown_lines
        || g_transcript.dropped != g_shown_dropped
        || g_transcript.feed.open_len != g_shown_open_len) {
        int old_top = g_top;
        int old_count = g_shown_lines;

        if (g_follow.following) {
            g_top = max_top();
        }
        sync_scrollbar();
        /* The smallest honest damage. Rows shift only when the view
           scrolled or lost lines; otherwise a chunk touched the open
           tail line and maybe closed a line above it - just those. */
        /* A closing delimiter can shorten the tail. Erase stale rows too. */
        if (g_shown_lines < 0 || g_top != old_top || page_rows() < g_drawn_rows
            || g_transcript.dropped != g_shown_dropped || count < g_shown_lines) {
            inval(&g_r.transcript);
        } else if (count > g_shown_lines) {
            inval_rows(g_shown_lines > 0 ? g_shown_lines - 1 : 0, count);
        } else {
            inval_rows(count > 0 ? count - 1 : 0, count);
        }
        if (!g_follow.following && count > old_count && old_count >= 0) {
            chat_follow_append(&g_follow, count - old_count);
            sync_latest_control();
        }
        g_shown_dropped = g_transcript.dropped;
        g_shown_lines = count;
        g_shown_open_len = g_transcript.feed.open_len;
    }
    if (sel_lo() != g_shown_sel_lo || sel_hi() != g_shown_sel_hi) {
        /* The rows under the band moved, so the band on screen is over
           the wrong text. Only the transcript is stale. */
        inval(&g_r.transcript);
        g_shown_sel_lo = sel_lo();
        g_shown_sel_hi = sel_hi();
    }
    if (strcmp(g_status, g_shown_status) != 0) {
        inval_status();
        strncpy(g_shown_status, g_status, sizeof g_shown_status - 1);
    }
    /* The caret. TEIdle is a blink check against TickCount - well
       within the idle budget while the page is up. */
    if (g_te != NULL) {
        TEIdle(g_te);
    }
    /* The catalog is asked once per connection; a page shown before
       the wire came up asks as soon as it is there. Both listings go
       through the one dispatcher — two direct asks in one idle pass
       was one of the stomps it exists to end. */
    if (!g_asked_catalog && conn_phase() == kConnConnected) {
        g_want_catalog = true;
    }
    if (!g_asked_skills && conn_phase() == kConnConnected) {
        /* The same shape, and the contract's own words: the guest never
           caches the skills roster across connections. A first ask that
           timed out re-arms here too, rather than leaving the popup
           dimmed until somebody leaves the page and comes back. */
        g_want_skills = true;
    }
    if ((long)(TickCount() - g_save_at) >= 0) {
        checkpoint_prompt();
        g_save_at = TickCount() + 60;
    }
    if ((long)(TickCount() - g_activity_check) >= 0) {
        int i;
        if (g_chat_count == 1 && !strcmp(g_chats[0].ref, "check")) {
            g_want_lists = true;
            g_activity_check = TickCount() + 60;
        } else g_activity_check = TickCount() + 300;
        for (i = 0; i < g_chat_count; ++i)
            if (!strcmp(g_chats[i].activity, "running") || !strcmp(g_chats[i].activity, "approval"))
                g_want_lists = true;
    }
    /* The Workshop only idles the selected page. A reconnect can
       start and finish while another page is frontmost. */
    if (conn_phase() != kConnConnected || g_chat_epoch != now_wire_chat_epoch()) {
        g_chat_epoch = now_wire_chat_epoch();
        if (g_asked_catalog || in_codex() || g_chat_count > 0) {
            /* A model ref is valid only for the catalog's connection.
               Keep the provider preference, but never send a stale ref
               while the new host is still loading its catalog. */
            g_model_count = 0;
            g_model_sel = -1;
            g_models_loading = g_want_models = false;
            g_models_provider[0] = 0;
            rebuild_model_popup();
            g_focus_ref[0] = 0;
            g_focus_row = -1;
            strcpy(g_scope, "restore");
            g_toggle[0] = g_folder_ref[0] = g_query[0] = 0;
            g_project_count = 0;
            rebuild_project_popup();
            g_chat_count = 0;
            g_deciding = false;
            g_managing = false;
            g_resetting = g_filing_project = false;
            g_next_chat[0] = 0;
            g_chat_sel = g_opening = -1;
            finish_search();
            dismiss_request(NULL);
            checkpoint_prompt();
            if (prompt_size() && *g_anchor && !g_dirty) {
                prompt_clear();
            } else if (prompt_size()) {
                g_uncertain = false;
                prompt_text(g_recovery, sizeof g_recovery);
                prompt_clear();
            }
            else if (*g_last_sent && !*g_recovery) {
                strcpy(g_recovery, g_last_sent);
                g_uncertain = true;
            }
            g_last_sent[0] = 0;
            g_page.disclosure.selected[0] = 0;
            g_anchor[0] = g_revision[0] = g_turn_state[0] = 0;
            g_resume = g_probe = g_history_loading = g_want_history = false;
            g_refresh_failed = false;
            g_offline = true;
            g_view = NULL;
            chat_editor_reset();
            g_reattached = false;
            dismiss_request(NULL);
            g_codex_mode = 0;
            g_submitting = false;
            g_follow_up[0] = g_submitted[0] = 0;
            g_codex_ref[0] = g_codex_prompt[0] = 0;
            g_chats_state = kChatListIdle;
            chat_sessions_view_replace(g_chats, 0, -1);
            g_want_lists = true;
            if (in_codex()) {
                memset(&g_thread, 0, sizeof g_thread);
                g_history_loading = g_want_history = false;
                reset_history();
                chat_follow_latest(&g_follow);
                sync_workbench_controls();
                show_settings();
                strcpy(g_status, "Disconnected. Waiting to restore the conversation.");
                finish_turn();
                inval(&g_body);
            }
        }
        g_asked_catalog = false;      /* re-ask after a reconnect */
        g_asked_skills = false;
        if (g_skill_count > 0) {
            /* A roster is a promise about ONE link. Dropped here, once,
               when the link is: rebuilding per idle pass would be the
               flicker loop the page's own rules forbid. */
            g_skill_count = 0;
            rebuild_skills_popup();
        }
    } else ask_when_free();
}

static const char *chat_header(Boolean title)
{
    if (g_offline) return title ? "Offline" : "Reconnecting...";
    if (!in_codex() && codex_sidebar()) return title ? "Codex" : "Select a project or thread";
    if (!in_codex()) {
        static char context[90];
        int i;
        if (title) return "NOW Chat";
        if (!g_provider_count || g_provider_sel < 0 || g_provider_sel >= g_provider_count)
            return NULL;
        for (i = 0; i < g_project_count; ++i) {
            if (g_projects[i].current) {
                snprintf(context, sizeof context, "%.40s   /   %.40s",
                         g_providers[g_provider_sel].label, g_projects[i].label);
                return context;
            }
        }
        return g_providers[g_provider_sel].label;
    }
    if (title) return "Codex";
    return *g_thread.detail ? g_thread.detail : "Codex workspace";
}

static void chat_status_text(char *out, long cap)
{
    if (conn_phase() != kConnConnected) {
        snprintf(out, (size_t)cap, "Chat needs the connection");
        return;
    }
    if (g_offline) {
        snprintf(out, (size_t)cap, "Restoring conversations...");
        return;
    }
    if (*g_request.text) {
        snprintf(out, (size_t)cap, "%s", g_deciding || g_reply_waiting ? "Sending decision..."
            : g_reply_hint ? g_reply_hint
            : g_request.question ? (!g_choices && g_request.free_text ? "Type your answer below. Control-N skips."
                          : g_choices && !g_request.free_text ? "Choose an answer or type its number."
                          : "Type an answer or choose an option. Control-N skips.")
                         : "Control-Y allows once. Control-N denies.");
        return;
    }
    if (g_streaming) {
        snprintf(out, (size_t)cap, "%s", !strcmp(g_follow_up,"queue")
            ? "Desktop owns this turn. Check Desktop for unanswered requests."
            : g_status[0] ? g_status : "Receiving reply...");
        return;
    }
    if (g_refresh_failed) {
        snprintf(out, (size_t)cap, "History unavailable. Keeping the last view. Control-0 retries.");
        return;
    }
    if (*g_recovery) {
        snprintf(out, (size_t)cap, "%s", g_uncertain
            ? "Previous connection: check history before using Edit > Recover Draft."
            : "Unsent text saved. Open its chat and choose Edit > Recover Draft.");
        return;
    }
    if (in_codex() && !g_view && *g_turn_state && strcmp(g_turn_state, "completed")) {
        const char *message;
        if (!strcmp(g_turn_state, "failed"))
            message = "Last turn failed. See the conversation for details.";
        else if (!strcmp(g_turn_state, "interrupted"))
            message = "Turn interrupted in Codex.";
        else if (!g_follow.following || g_history.newer)
            message = "Choose Latest to follow Codex.";
        else if (!strcmp(g_turn_state, "running"))
            message = "Working in Codex...";
        else
            message = "Waiting for Codex. Checking for updates...";
        snprintf(out, (size_t)cap, "%s", message);
        return;
    }
    if (in_codex()) {
        const char *mode = now_wire_chat_desktop_mode();
        snprintf(out, (size_t)cap, "%s", !strcmp(mode, "revoked") ? "Codex access revoked on the host."
                 : reading_only() ? "Read only"
                 : desktop_owned() && !strcmp(mode, "reconnect") ? "Reconnect Desktop in Connections on the host."
                 : desktop_owned() && !strcmp(mode, "live") ? "Desktop - Live control"
                 : desktop_owned() && !strcmp(mode, "queue") ? "Desktop - Messages will queue"
                 : desktop_owned() ? "Desktop sets the model and permissions."
                 : g_codex_mode == 2 ? "Bypass: full host and network access"
                 : g_codex_mode == 1 ? "Codex reviews requests" : "Ask before escalation");
        return;
    }
    if (g_model_count > 0) {
        /* Every listed row answers a send - the host lists only what
           it can serve; the loading tail keeps the count honest. */
        snprintf(out, (size_t)cap, "%d model%s from %.24s%s",
                 g_model_count, g_model_count == 1 ? "" : "s",
                 g_models_provider,
                 g_models_loading ? " (more coming)" : "");
        return;
    }
    if (g_models_loading) {
        snprintf(out, (size_t)cap, "Asking %.24s for its models...",
                 g_models_provider);
        return;
    }
    if (g_provider_count > 0) {
        char peer[40];

        conn_peer_label(peer, sizeof peer);
        snprintf(out, (size_t)cap, "%d provider%s on %.24s",
                 g_provider_count, g_provider_count == 1 ? "" : "s", peer);
        return;
    }
    if (g_asked_catalog) {
        char peer[40];

        conn_peer_label(peer, sizeof peer);
        snprintf(out, (size_t)cap, "%.24s offers no chat", peer);
        return;
    }
    snprintf(out, (size_t)cap, "Asking about models...");
}

const WorkshopModuleOps *chat_module_ops(void)
{
    static const WorkshopModuleOps k_ops = {
        chat_create,
        chat_dispose,
        chat_show,
        chat_layout_op,
        chat_draw,
        chat_click,
        chat_key,
        chat_activate,
        chat_idle,
        chat_status_text,
        chat_describe_scene,
        chat_copy_text,
        chat_header,
        chat_opaque
    };

    return &k_ops;
}
