#include "chat_workbench.h"

#include <stdio.h>
#include <string.h>

#include "../core/json.h"

int chat_workbench_parse_queue(const char *reply, ChatPendingPrompt *out)
{
    const char *pending;
    char object[768];

    if (reply == NULL || out == NULL) return -1;
    memset(out, 0, sizeof *out);
    pending = now_json_value(reply, "pending");
    if (pending == NULL) return 0;
    if (now_json_next_object(pending, object, sizeof object) == NULL) {
        return -1;
    }
    if (!now_json_find_text(object, "prompt", out->prompt,
                            sizeof out->prompt)
        || !now_json_find_string(object, "mode", out->mode,
                                 sizeof out->mode)) {
        return -1;
    }
    now_json_find_text(object, "model", out->model, sizeof out->model);
    now_json_find_text(object, "project", out->project,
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
