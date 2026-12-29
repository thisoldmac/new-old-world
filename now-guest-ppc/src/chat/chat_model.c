#include "chat_model.h"

#include <string.h>

#include "../core/json.h"

/* Parsers first, feed and transcript below. Everything is bounded
   writes into caller storage; a malformed frame reads as failure and
   leaves the outputs unclaimed. */

const char *chat_parse_desktop_mode(const char *reply)
{
    char mode[16];
    if (!reply || !now_json_find_string(reply, "desktopMode", mode, sizeof mode)) return NULL;
    if (!strcmp(mode, "live")) return "live";
    if (!strcmp(mode, "queue")) return "queue";
    if (!strcmp(mode, "reconnect")) return "reconnect";
    if (!strcmp(mode, "revoked")) return "revoked";
    return NULL;
}

int chat_parse_providers(const char *reply, ChatProviderRow *rows,
                         int max)
{
    const char *p;
    char object[512];
    int count = 0;

    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "providers");
    if (p == NULL) {
        return -1;
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatProviderRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_text(object, "provider", row->provider,
                                sizeof row->provider)) {
            continue;                 /* a row without its selector is no row */
        }
        if (!now_json_find_text(object, "label", row->label,
                                sizeof row->label)) {
            strncpy(row->label, row->provider, sizeof row->label - 1);
        }
        if (!now_json_find_string(object, "tools", row->tools,
                                  sizeof row->tools)) {
            strcpy(row->tools, "full");
        }
        if (!now_json_find_string(object, "state", row->state,
                                  sizeof row->state)) {
            strcpy(row->state, "serving");
        }
        now_json_find_text(object, "detail", row->detail,
                           sizeof row->detail);
        ++count;
    }
    return count;
}

int chat_parse_models(const char *reply, ChatModelRow *rows, int max,
                      int *more, char *provider_out, long provider_cap)
{
    const char *p;
    char object[512];
    int count = 0;

    if (more != NULL) {
        *more = 0;
    }
    if (provider_out != NULL && provider_cap > 0) {
        provider_out[0] = '\0';
    }
    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "models");
    if (p == NULL) {
        return -1;
    }
    if (more != NULL) {
        *more = now_json_find_bool(reply, "more", 0) == 1;
    }
    if (provider_out != NULL && provider_cap > 0) {
        now_json_find_text(reply, "provider", provider_out, provider_cap);
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatModelRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_string(object, "ref", row->ref,
                                  sizeof row->ref)) {
            continue;                 /* a row without its ref is no row */
        }
        if (!now_json_find_text(object, "label", row->label,
                                sizeof row->label)) {
            strncpy(row->label, row->ref, sizeof row->label - 1);
        }
        now_json_find_text(object, "detail", row->detail,
                           sizeof row->detail);
        now_json_find_string(object, "efforts", row->efforts, sizeof row->efforts);
        now_json_find_string(object, "effort", row->effort, sizeof row->effort);
        row->selected = now_json_find_bool(object, "selected", 0);
        row->desktop = row->selected && now_json_find_bool(object, "desktop", 0);
        ++count;
    }
    return count;
}

int chat_efforts(const ChatModelRow *model, char levels[][16], int cap)
{
    const char *p = model->efforts;
    int n = 0;
    while (*p && n < cap) {
        size_t len = strspn(p, "abcdefghijklmnopqrstuvwxyz");
        if (!len || len > 15 || (p[len] && p[len] != ',')) break;
        memcpy(levels[n], p, len);
        levels[n++][len] = 0;
        p += len;
        if (*p) ++p;
    }
    return n;
}

ChatRowChange chat_row_change(const ChatRosterRow *old, const ChatRosterRow *next)
{
    /* Item IDs are positions. Reparenting or reordering changes their meaning.
       Selection is owned by the browser, and most metadata is never drawn. */
    if (strcmp(old->ref, next->ref) || strcmp(old->parent, next->parent)
        || strcmp(old->role, next->role) || old->expanded != next->expanded)
        return kChatRowStructure;
    if (strcmp(old->activity, next->activity)
        || strcmp(*old->title ? old->title : old->label,
                  *next->title ? next->title : next->label)
        || (!strcmp(next->parent, "results") && strncmp(old->detail, next->detail, 12)))
        return kChatRowLabel;
    return kChatRowSame;
}

int chat_parse_roster(const char *reply, ChatRosterRow *rows, int max,
                      int *more)
{
    const char *p;
    char object[1280];
    int count = 0;

    if (more != NULL) {
        *more = 0;
    }
    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "chats");
    if (p == NULL) {
        return -1;
    }
    if (more != NULL) {
        *more = now_json_find_bool(reply, "more", 0) == 1;
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatRosterRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_string(object, "ref", row->ref,
                                  sizeof row->ref)) {
            continue;                 /* a row without its ref is no row */
        }
        if (!now_json_find_text(object, "label", row->label,
                                sizeof row->label)) {
            strncpy(row->label, row->ref, sizeof row->label - 1);
        }
        /* Absent origin reads as the OTHER machine, never as this one:
           a chat this guest did not type is the one a person needs
           warning about, so silence must not claim local authorship. */
        if (!now_json_find_string(object, "origin", row->origin,
                                  sizeof row->origin)) {
            strcpy(row->origin, "host");
        }
        now_json_find_string(object, "project", row->project,
                             sizeof row->project);
        now_json_find_text(object, "detail", row->detail,
                           sizeof row->detail);
        now_json_find_string(object, "role", row->role, sizeof row->role);
        now_json_find_string(object, "parent", row->parent, sizeof row->parent);
        now_json_find_string(object, "draft", row->draft, sizeof row->draft);
        now_json_find_string(object, "activity", row->activity, sizeof row->activity);
        now_json_find_text(object, "title", row->title, sizeof row->title);
        row->expanded = now_json_find_bool(object, "expanded", 0);
        row->pinned = now_json_find_bool(object, "pinned", -1);
        row->current = now_json_find_bool(object, "current", 0) == 1;
        ++count;
    }
    return count;
}

int chat_parse_projects(const char *reply, ChatProjectRow *rows, int max,
                        int *more)
{
    const char *p;
    char object[512];
    int count = 0;

    if (more != NULL) {
        *more = 0;
    }
    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "projects");
    if (p == NULL) {
        return -1;
    }
    if (more != NULL) {
        *more = now_json_find_bool(reply, "more", 0) == 1;
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatProjectRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_string(object, "ref", row->ref,
                                  sizeof row->ref)) {
            continue;
        }
        if (!now_json_find_text(object, "label", row->label,
                                sizeof row->label)) {
            strncpy(row->label, row->ref, sizeof row->label - 1);
        }
        now_json_find_string(object, "draft", row->draft, sizeof row->draft);
        now_json_find_string(object, "home", row->home, sizeof row->home);
        row->current = now_json_find_bool(object, "current", 0) == 1;
        ++count;
    }
    return count;
}

int chat_parse_skills(const char *reply, ChatSkillRow *rows, int max,
                      int *more)
{
    const char *p;
    char object[512];
    int count = 0;

    if (more != NULL) {
        *more = 0;
    }
    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "skills");
    if (p == NULL) {
        return -1;
    }
    if (more != NULL) {
        *more = now_json_find_bool(reply, "more", 0) == 1;
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatSkillRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_text(object, "command", row->command,
                                sizeof row->command)) {
            continue;
        }
        now_json_find_text(object, "detail", row->detail,
                           sizeof row->detail);
        ++count;
    }
    return count;
}

static int step_action(const char *object)
{
    char value[16];
    if (!now_json_find_string(object, "action", value, sizeof value)) return kStepTool;
    if (!strcmp(value, "read")) return kStepRead;
    if (!strcmp(value, "search")) return kStepSearch;
    if (!strcmp(value, "run")) return kStepRun;
    if (!strcmp(value, "edit")) return kStepEdit;
    if (!strcmp(value, "plan")) return kStepPlan;
    if (!strcmp(value, "elapsed")) return kStepElapsed;
    return kStepTool;
}

int chat_parse_history(const char *reply, ChatHistoryRow *rows, int max,
                       int *more)
{
    const char *p;
    char object[kChatCols * 6 + 128];
    char kind[12];
    int count = 0;

    if (more != NULL) {
        *more = 0;
    }
    if (reply == NULL || rows == NULL || max <= 0) {
        return -1;
    }
    p = now_json_array(reply, "rows");
    if (p == NULL) {
        return -1;
    }
    if (more != NULL) {
        *more = now_json_find_bool(reply, "more", 0) == 1;
    }
    while (count < max
           && (p = now_json_next_object(p, object, sizeof object)) != NULL) {
        ChatHistoryRow *row = &rows[count];

        memset(row, 0, sizeof *row);
        if (!now_json_find_text(object, "text", row->text,
                                sizeof row->text)) {
            continue;
        }
        row->continuation = now_json_find_bool(object, "continuation", 0) == 1;
        kind[0] = 0;
        /* Anything but "person" draws as the model said it. A row whose
           kind this build has never heard of is still CONTENT - dropping
           it would put a hole in a transcript, and drawing it as the
           person's would put words in their mouth. */
        if (now_json_find_string(object, "kind", kind, sizeof kind)
            && strcmp(kind, "person") == 0) {
            row->kind = kChatLinePerson;
        } else if (!strcmp(kind, "tool")) {
            row->step.action = step_action(object);
            now_json_find_string(object, "call", row->step.call, sizeof row->step.call);
            row->kind = row->step.action == kStepElapsed ? kChatLineElapsed :
                now_json_find_bool(object, "failed", 0) ? kChatLineFailure : kChatLineWork;
        } else if (!strcmp(kind, "note")) {
            row->kind = now_json_find_bool(object, "failed", 0)
                ? kChatLineFailure : kChatLineMarker;
        } else {
            row->kind = kChatLineModel;
        }
        ++count;
    }
    return count;
}

int chat_parse_delta(const char *reply, char *out, long cap, long *seq)
{
    if (reply == NULL || out == NULL || cap <= 0) {
        return 0;
    }
    if (seq != NULL) {
        *seq = now_json_find_int(reply, "seq", -1);
    }
    return now_json_find_text(reply, "text", out, cap);
}

static int activity_phase(const char *phase)
{
    if (strcmp(phase, "pending") == 0) return kChatActivityPending;
    if (strcmp(phase, "running") == 0) return kChatActivityRunning;
    if (strcmp(phase, "completed") == 0) return kChatActivityCompleted;
    if (strcmp(phase, "failed") == 0) return kChatActivityFailed;
    if (strcmp(phase, "denied") == 0) return kChatActivityDenied;
    if (strcmp(phase, "interrupted") == 0) return kChatActivityInterrupted;
    return -1;
}

int chat_parse_activity(const char *reply, ChatActivity *out)
{
    char phase[16];

    if (reply == NULL || out == NULL) return 0;
    memset(out, 0, sizeof *out);
    if (!now_json_find_text(reply, "text", out->text, sizeof out->text)) {
        return 0;
    }
    if (!now_json_find_string(reply, "phase", phase, sizeof phase)) {
        out->phase = kChatActivityLegacy;
        return 1;
    }
    {
        char value[16];
        out->has_action = now_json_find_string(reply, "action", value, sizeof value);
        out->action = step_action(reply);
    }
    out->phase = activity_phase(phase);
    if (out->phase < 0) return 0;
    now_json_find_string(reply, "call", out->call, sizeof out->call);
    now_json_find_text(reply, "verb", out->verb, sizeof out->verb);
    now_json_find_text(reply, "outcome", out->outcome, sizeof out->outcome);
    return 1;
}

int chat_parse_status(const char *reply, char *out, long cap)
{
    ChatActivity activity;

    if (reply == NULL || out == NULL || cap <= 0) {
        return 0;
    }
    /* An absent text is a malformed status; an EMPTY one is a real
       answer that clears the line, and find_text reports it as found. */
    if (!chat_parse_activity(reply, &activity)) return 0;
    strncpy(out, activity.text, (size_t)cap - 1);
    out[cap - 1] = '\0';
    return 1;
}

int chat_parse_result(const char *reply, int *ok,
                      char *code, long code_cap,
                      char *message, long message_cap)
{
    int parsed_ok;

    if (reply == NULL || ok == NULL) {
        return 0;
    }
    parsed_ok = now_json_find_bool(reply, "ok", -1);
    if (parsed_ok < 0) {
        return 0;
    }
    *ok = parsed_ok;
    if (code != NULL && code_cap > 0) {
        code[0] = '\0';
        now_json_find_string(reply, "code", code, code_cap);
    }
    if (message != NULL && message_cap > 0) {
        message[0] = '\0';
        now_json_find_text(reply, "message", message, message_cap);
    }
    return 1;
}


/* --- the line feed ------------------------------------------------------ */

void chat_feed_reset(ChatLineFeed *feed, ChatLineSink sink, void *ctx)
{
    feed->open[0] = '\0';
    feed->open_len = 0;
    feed->keep_breaks = feed->continued = 0;
    feed->sink = sink;
    feed->ctx = ctx;
}

static void feed_emit(ChatLineFeed *feed)
{
    feed->open[feed->open_len] = '\0';
    if (feed->sink != NULL) {
        feed->sink(feed->ctx, feed->open);
    }
    feed->open_len = 0;
    feed->open[0] = '\0';
}

/* Close the open line at its best break: the last space when there is
   one, else the full width (a word longer than the line hard-breaks,
   which is what a terminal would do too). */
static void feed_wrap(ChatLineFeed *feed)
{
    int break_at = -1;
    int i;

    for (i = feed->open_len - 1; i > 0; --i) {
        if (feed->open[i] == ' ') {
            break_at = i;
            break;
        }
    }
    if (break_at <= 0) {
        feed_emit(feed);
        return;
    }
    {
        char tail[kChatCols];
        int tail_len = feed->open_len - break_at - 1;

        memcpy(tail, feed->open + break_at + 1, (size_t)tail_len);
        feed->open_len = break_at;
        feed_emit(feed);
        memcpy(feed->open, tail, (size_t)tail_len);
        feed->open_len = tail_len;
        feed->open[tail_len] = '\0';
    }
}

void chat_feed_text(ChatLineFeed *feed, const char *chunk)
{
    const char *p;

    if (chunk == NULL) {
        return;
    }
    for (p = chunk; *p != '\0'; ++p) {
        if (*p == '\r' || *p == '\n') {
            feed_emit(feed);
            feed->continued = 0;
            continue;
        }
        feed->open[feed->open_len++] = *p;
        feed->open[feed->open_len] = '\0';
        if (feed->open_len >= kChatWrapCols) {
            if (feed->keep_breaks) {
                feed_emit(feed);
                feed->continued = 1;
            } else feed_wrap(feed);
        }
    }
}

void chat_feed_flush(ChatLineFeed *feed)
{
    if (feed->open_len > 0) {
        feed_emit(feed);
    }
}

/* --- the transcript ----------------------------------------------------- */

/* One line has just left the top of the ring, so every surviving row
   answers to an index one lower. The selection follows them down. */
static void selection_rolled(ChatTranscript *t)
{
    if (t->sel_anchor < 0) {
        return;
    }
    --t->sel_anchor;
    --t->sel_extent;
    if (t->sel_anchor < 0 && t->sel_extent < 0) {
        t->sel_anchor = -1;           /* every row it named is gone */
        t->sel_extent = -1;
        return;
    }
    if (t->sel_anchor < 0) {
        t->sel_anchor = 0;            /* the top row fell off; the rest hold */
    }
    if (t->sel_extent < 0) {
        t->sel_extent = 0;
    }
}

static void transcript_take_line(void *ctx, const char *line)
{
    ChatTranscript *t = (ChatTranscript *)ctx;

    if (t->count == kChatMaxLines) {
        memmove(t->lines[0], t->lines[1],
                (size_t)(kChatMaxLines - 1) * kChatCols);
        memmove(t->step, t->step + 1, sizeof t->step[0] * (kChatMaxLines - 1));
        memmove(t->kind, t->kind + 1, (size_t)(kChatMaxLines - 1));
        memmove(t->continued, t->continued + 1, sizeof(Boolean) * (kChatMaxLines - 1));
        --t->count;
        ++t->dropped;
        selection_rolled(t);
    }
    strncpy(t->lines[t->count], line, kChatCols - 1);
    t->lines[t->count][kChatCols - 1] = '\0';
    t->continued[t->count] = t->feed.continued;
    memset(&t->step[t->count], 0, sizeof t->step[0]);
    t->kind[t->count] = t->adding_kind;
    ++t->count;
}

void chat_transcript_copy(ChatTranscript *to, const ChatTranscript *from)
{
    *to = *from;
    to->feed.ctx = to; /* The next streamed line belongs to the displayed copy. */
}

void chat_transcript_reset(ChatTranscript *t)
{
    t->count = 0;
    t->dropped = 0;
    t->answering = 0;
    t->adding_kind = kChatLineModel;
    t->sel_anchor = -1;
    t->sel_extent = -1;
    chat_feed_reset(&t->feed, transcript_take_line, t);
    t->feed.keep_breaks = 1;
}

void chat_transcript_select(ChatTranscript *t, int anchor, int extent)
{
    int last = chat_transcript_count(t) - 1;

    if (anchor < 0 || extent < 0 || last < 0) {
        chat_transcript_clear_selection(t);
        return;
    }
    if (anchor > last) {
        anchor = last;
    }
    if (extent > last) {
        extent = last;
    }
    t->sel_anchor = anchor;
    t->sel_extent = extent;
}

void chat_transcript_clear_selection(ChatTranscript *t)
{
    t->sel_anchor = -1;
    t->sel_extent = -1;
}

int chat_transcript_sel_anchor(const ChatTranscript *t)
{
    return t->sel_anchor;
}

int chat_transcript_sel_extent(const ChatTranscript *t)
{
    return t->sel_extent;
}

int chat_transcript_count(const ChatTranscript *t)
{
    /* The open tail is one visible line while an answer streams, so
       text appears the moment it arrives rather than at the next wrap. */
    if (t->answering && t->feed.open_len > 0) {
        return t->count + 1;
    }
    return t->count;
}

const char *chat_transcript_line(const ChatTranscript *t, int index)
{
    if (index < 0 || index >= chat_transcript_count(t)) {
        return "";
    }
    if (index == t->count) {
        return t->feed.open;
    }
    return t->lines[index];
}

int chat_transcript_line_kind(const ChatTranscript *t, int index)
{
    if (index < 0 || index >= chat_transcript_count(t)
        || index == t->count) {       /* the open tail is the model's */
        return kChatLineModel;
    }
    return t->kind[index];
}

/* The adapter for chat_transcript_add: the prefix on the first line,
   the same width of spaces on continuations, so a wrapped entry still
   reads as one. */
typedef struct {
    ChatTranscript *transcript;
    ChatLineFeed *feed;
    const char *prefix;
    size_t prefix_len;
    int first;
} PrefixedSink;

static void prefixed_take_line(void *ctx, const char *text)
{
    PrefixedSink *state = (PrefixedSink *)ctx;
    char line[kChatCols];
    size_t i;

    line[0] = '\0';
    if (state->prefix_len > 0 && state->prefix_len < sizeof line - 1) {
        if (state->first) {
            strcpy(line, state->prefix);
        } else {
            for (i = 0; i < state->prefix_len; ++i) {
                line[i] = ' ';
            }
            line[state->prefix_len] = '\0';
        }
    }
    strncat(line, text, sizeof line - strlen(line) - 1);
    transcript_take_line(state->transcript, line);
    state->transcript->continued[state->transcript->count - 1] = state->feed->continued;
    state->first = 0;
}

void chat_transcript_add(ChatTranscript *t, int kind, const char *prefix,
                         const char *text)
{
    /* A whole entry through its own feed, so wrapping is the one
       implementation. */
    ChatLineFeed feed;
    PrefixedSink state;

    state.feed = &feed;
    state.transcript = t;
    state.prefix = prefix;
    state.prefix_len = prefix != NULL ? strlen(prefix) : 0;
    state.first = 1;
    t->adding_kind = (unsigned char)kind;
    chat_feed_reset(&feed, prefixed_take_line, &state);
    feed.keep_breaks = 1;
    chat_feed_text(&feed, text != NULL ? text : "");
    chat_feed_flush(&feed);
    if (state.first) {
        /* Nothing was emitted - an empty entry still occupies a line;
           a blank prompt is a thing a person can send and should see. */
        prefixed_take_line(&state, "");
    }
    /* Streamed lines landing later are the model's. */
    t->adding_kind = kChatLineModel;
}

void chat_transcript_begin_answer(ChatTranscript *t)
{
    chat_feed_flush(&t->feed);
    t->feed.continued = 0;
    t->answering = 1;
}

void chat_transcript_feed(ChatTranscript *t, const char *chunk)
{
    chat_feed_text(&t->feed, chunk);
}

void chat_transcript_end_answer(ChatTranscript *t)
{
    chat_feed_flush(&t->feed);
    t->answering = 0;
    t->feed.continued = 0;
}

static int joins(const ChatTranscript *t, int i)
{
    return i > 0 && i < chat_transcript_count(t)
        && chat_transcript_line_kind(t, i) == chat_transcript_line_kind(t, i - 1)
        && (i == t->count ? t->feed.continued : t->continued[i]);
}

int chat_paragraph_start(const ChatTranscript *t, int row)
{
    while (joins(t, row)) --row;
    return row;
}

int chat_paragraph_end(const ChatTranscript *t, int row)
{
    while (joins(t, row + 1)) ++row;
    return row + 1;
}

static void put_history_row(ChatTranscript *t, int i, const ChatHistoryRow *row)
{
    int kind = row->kind;
    const char *prefix = kind == kChatLineModel ? "" : kind == kChatLinePerson ? "> " : "* ";
    strcpy(t->lines[i], prefix);
    strncat(t->lines[i], row->text, kChatCols - 1 - strlen(prefix));
    t->step[i] = row->step;
    t->kind[i] = kind;
    t->continued[i] = row->continuation;
}

int chat_prepend_history(ChatTranscript *t, const ChatHistoryRow *rows, int n)
{
    int keep, i;
    if (n < 1 || n > kChatHistoryRows || t->answering) return 0;
    keep = t->count < kChatMaxLines - n ? t->count : kChatMaxLines - n;
    memmove(t->lines[n], t->lines[0], keep * sizeof t->lines[0]);
    memmove(t->step + n, t->step, keep * sizeof t->step[0]);
    memmove(t->kind + n, t->kind, keep * sizeof t->kind[0]);
    memmove(t->continued + n, t->continued, keep * sizeof t->continued[0]);
    for (i = 0; i < n; ++i) put_history_row(t, i, rows + i);
    t->count = keep + n;
    chat_transcript_clear_selection(t);
    return n;
}

Boolean chat_history_prefetch(const ChatTranscript *t)
{
    int i;
    /* Four ordinary frames, extended through the newest prompt. Read
       past its first line so a multi-line prompt survives a page seam. */
    if (t->count == kChatMaxLines) return 0;
    if (t->count < 4 * kChatHistoryRows) return 1;
    for (i = t->count - 1; i >= 0 && t->kind[i] != kChatLinePerson; --i) {}
    while (i >= 0 && t->kind[i] == kChatLinePerson) --i;
    return i < 0;
}

int chat_history_cursor(const ChatHistoryWindow *w)
{
    return w->forward ? w->newer - w->forward : w->taken;
}

/* Return the displacement of existing source rows. Forward reads use
   the same end-relative cursor as older reads. A byte-limited answer
   may stop short of the seam: retry closer, never splice across a gap. */
int chat_history_merge(ChatHistoryWindow *w, ChatTranscript *t,
                       const ChatHistoryRow *rows, int n, Boolean more)
{
    int i, drop, keep;
    if (n < 1 || n > kChatHistoryRows || t->answering) return 0;
    if (!w->forward) {
        drop = t->count + n - kChatMaxLines;
        if (drop > 0) w->newer += drop;
        w->taken += n;
        w->more = more;
        return chat_prepend_history(t, rows, n);
    }
    if (n < w->forward) {
        w->forward = n;
        return 0;
    }
    rows += n - w->forward;
    n = w->forward;
    w->forward = 0;
    drop = t->count + n - kChatMaxLines;
    if (drop < 0) drop = 0;
    keep = t->count - drop;
    if (drop) {
        memmove(t->lines, t->lines[drop], keep * sizeof t->lines[0]);
        memmove(t->step, t->step + drop, keep * sizeof t->step[0]);
        memmove(t->kind, t->kind + drop, keep * sizeof t->kind[0]);
        memmove(t->continued, t->continued + drop, keep * sizeof t->continued[0]);
        w->taken -= drop;
        w->more = 1;
    }
    for (i = 0; i < n; ++i) put_history_row(t, keep + i, rows + i);
    t->count = keep + n;
    w->newer -= n;
    chat_transcript_clear_selection(t);
    return -drop;
}
