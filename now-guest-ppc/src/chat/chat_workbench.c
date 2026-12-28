#include "chat_workbench.h"

#include <stdio.h>
#include <string.h>

#include "../core/contract.h"
#include "../core/json.h"

Boolean chat_restore_sidebar(const char *scope, long cursor, const char *query,
                             const ChatRosterRow *rows, int count)
{
    if (cursor) return 0;
    if (!strcmp(scope, "restore")) return 1;
    /* Approval may finish before the first poll or after several checks.
       Only the access screen should resume a thread on refresh. */
    return !strcmp(scope, "codex") && !*query && count == 1
        && (!strcmp(rows[0].ref, "access") || !strcmp(rows[0].ref, "check"));
}

Boolean chat_repeatable(unsigned char key, Boolean has_text)
{
    return key >= 32 || key == 8 || key == 28 || key == 29
        || (has_text && (key == 30 || key == 31));
}

Boolean chat_show_stop(Boolean streaming, Boolean searching, Boolean has_text)
{
    return streaming && !searching && !has_text;
}

static char g_pending_object[kNowMaxControl + 1];

static int hex_digit(char c)
{
    return (c >= '0' && c <= '9')
        || (c >= 'a' && c <= 'f')
        || (c >= 'A' && c <= 'F');
}

/* find_text deliberately clips into its caller's buffer. For a queued
   prompt clipping would silently change work the person asked the host to
   retain, so count decoded characters first. Every JSON escape and every
   UTF-8 code point becomes one MacRoman byte in json.c. */
static int text_fits(const char *value, long cap)
{
    const unsigned char *p = (const unsigned char *)value;
    long decoded = 0;

    if (p == NULL || *p++ != '"' || cap < 1) return 0;
    while (*p != '\0' && *p != '"') {
        int bytes = 1;

        if (decoded >= cap - 1) return 0;
        if (*p == '\\') {
            ++p;
            if (*p == 'u') {
                if (!hex_digit((char)p[1]) || !hex_digit((char)p[2])
                    || !hex_digit((char)p[3]) || !hex_digit((char)p[4])) {
                    return 0;
                }
                p += 5;
            } else if (*p != '\0') {
                ++p;
            } else {
                return 0;
            }
        } else {
            if ((*p & 0xE0) == 0xC0) bytes = 2;
            else if ((*p & 0xF0) == 0xE0) bytes = 3;
            else if ((*p & 0xF8) == 0xF0) bytes = 4;
            while (bytes-- > 0) {
                if (*p == '\0') return 0;
                ++p;
            }
        }
        ++decoded;
    }
    return *p == '"';
}

int chat_workbench_parse_queue(const char *reply, ChatPendingPrompt *out)
{
    const char *pending;
    const char *prompt;

    if (reply == NULL || out == NULL) return -1;
    memset(out, 0, sizeof *out);
    pending = now_json_value(reply, "pending");
    if (pending == NULL) return 0;
    if (now_json_next_object(pending, g_pending_object,
                             sizeof g_pending_object) == NULL) {
        return -1;
    }
    prompt = now_json_value(g_pending_object, "prompt");
    if (!text_fits(prompt, sizeof out->prompt)
        || !now_json_find_text(g_pending_object, "prompt", out->prompt,
                            sizeof out->prompt)
        || !now_json_find_string(g_pending_object, "mode", out->mode,
                                 sizeof out->mode)) {
        return -1;
    }
    now_json_find_text(g_pending_object, "model", out->model,
                       sizeof out->model);
    now_json_find_text(g_pending_object, "project", out->project,
                       sizeof out->project);
    out->pending = 1;
    return 1;
}

void chat_follow_init(ChatFollowState *state)
{
    state->following = 1;
    state->unseen = 0;
}

void chat_follow_browse(ChatFollowState *state)
{
    state->following = 0;
}

void chat_follow_latest(ChatFollowState *state)
{
    state->following = 1;
    state->unseen = 0;
}

void chat_follow_append(ChatFollowState *state, int lines)
{
    if (lines <= 0 || state->following) return;
    if (state->unseen > 999 - lines) state->unseen = 999;
    else state->unseen += lines;
}

Boolean chat_activity_is_failure(const ChatActivity *activity)
{
    return activity != NULL
        && (activity->phase == kChatActivityFailed
            || activity->phase == kChatActivityDenied
            || activity->phase == kChatActivityInterrupted);
}

void chat_activity_placard(const ChatActivity *activity, char *out, long cap)
{
    const char *text;

    if (out == NULL || cap <= 0) return;
    out[0] = '\0';
    if (activity == NULL || activity->phase == kChatActivityCompleted
        || chat_activity_is_failure(activity)) return;
    text = activity->verb[0] != '\0' ? activity->verb : activity->text;
    if (text[0] == '\0') return;
    snprintf(out, (size_t)cap, "%.120s%s", text,
             (activity->phase == kChatActivityPending
              || activity->phase == kChatActivityRunning) ? "..." : "");
}

void chat_activity_marker(const ChatActivity *activity, char *out, long cap)
{
    const char *verb;
    const char *outcome;

    if (out == NULL || cap <= 0) return;
    out[0] = '\0';
    if (!chat_activity_is_failure(activity)) return;
    verb = activity->verb[0] != '\0' ? activity->verb : activity->text;
    outcome = activity->outcome;
    if (outcome[0] != '\0') {
        snprintf(out, (size_t)cap, "%.31s - %.90s", verb, outcome);
    } else {
        snprintf(out, (size_t)cap, "%.120s", verb);
    }
}
