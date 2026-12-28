#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "chat_workbench.h"
#include "chat_drafts.h"

int main(void)
{
    ChatActivity activity;
    ChatPendingPrompt pending;
    ChatFollowState follow;
    char line[128];
    char escaped[513 * 6 + 1];
    char queued[4097];
    int i;

    ChatRosterRow row = {0};
    assert(chat_restore_sidebar("restore", 0, "", &row, 0));
    strcpy(row.ref, "access");
    assert(chat_restore_sidebar("codex", 0, "", &row, 1));
    strcpy(row.ref, "check");
    assert(chat_restore_sidebar("codex", 0, "", &row, 1));
    assert(!chat_restore_sidebar("codex", 1, "", &row, 1));
    assert(!chat_restore_sidebar("codex", 0, "find", &row, 1));
    assert(!chat_restore_sidebar("now", 0, "", &row, 1));
    strcpy(row.ref, "thread");
    assert(!chat_restore_sidebar("codex", 0, "", &row, 1));

    ChatDrafts drafts = {0};
    assert(!chat_draft_update(&drafts, "", "unbound"));
    assert(chat_draft_update(&drafts, "a", "one"));
    assert(chat_draft_update(&drafts, "b", "two"));
    assert(!strcmp(chat_draft_read(&drafts, "a"), "one"));
    assert(!chat_draft_update(&drafts, "a", "one"));
    assert(chat_draft_update(&drafts, "a", ""));
    assert(!*chat_draft_read(&drafts, "a"));
    assert(!strcmp(chat_draft_read(&drafts, "b"), "two"));
    for (i = 0; i < kChatDraftSlots; ++i) {
        snprintf(line, sizeof line, "identity-%d", i);
        assert(chat_draft_update(&drafts, line, "draft"));
    }
    assert(!*chat_draft_read(&drafts, "b"));
    assert(chat_show_stop(1, 0, 0));
    assert(!chat_show_stop(1, 0, 1));
    assert(!chat_show_stop(0, 0, 0));
    assert(!chat_show_stop(1, 1, 0));
    assert(chat_repeatable('a', 0) && chat_repeatable(8, 1));
    assert(chat_repeatable(28, 1) && chat_repeatable(31, 1));
    assert(!chat_repeatable(31, 0) && !chat_repeatable(30, 0));
    assert(!chat_repeatable(13, 1) && !chat_repeatable(3, 1));
    assert(!chat_repeatable(27, 1) && !chat_repeatable(9, 0));

    assert(chat_parse_activity(
        "{\"type\":\"chat.status\",\"id\":7,\"text\":\"Reading\","
        "\"call\":\"c1\",\"phase\":\"running\",\"verb\":\"Reading prefs.c\"}",
        &activity));
    assert(activity.phase == kChatActivityRunning);
    assert(strcmp(activity.call, "c1") == 0);
    chat_activity_placard(&activity, line, sizeof line);
    assert(strcmp(line, "Reading prefs.c...") == 0);

    assert(chat_parse_activity(
        "{\"type\":\"chat.status\",\"id\":7,\"text\":\"done\","
        "\"phase\":\"completed\",\"verb\":\"Read prefs.c\"}", &activity));
    chat_activity_placard(&activity, line, sizeof line);
    assert(line[0] == '\0');
    chat_activity_marker(&activity, line, sizeof line);
    assert(line[0] == '\0');

    assert(chat_parse_activity(
        "{\"type\":\"chat.status\",\"id\":7,\"text\":\"Could not write\","
        "\"phase\":\"failed\",\"verb\":\"Writing prefs.c\","
        "\"outcome\":\"disk is full\"}", &activity));
    assert(chat_activity_is_failure(&activity));
    chat_activity_marker(&activity, line, sizeof line);
    assert(strcmp(line, "Writing prefs.c - disk is full") == 0);

    assert(chat_parse_activity(
        "{\"type\":\"chat.status\",\"id\":7,\"text\":\"Thinking\"}",
        &activity));
    assert(activity.phase == kChatActivityLegacy);
    chat_activity_placard(&activity, line, sizeof line);
    assert(strcmp(line, "Thinking") == 0);

    assert(chat_workbench_parse_queue(
        "{\"type\":\"chat.queued\",\"id\":8,\"pending\":{"
        "\"prompt\":\"next turn\",\"mode\":\"plan\","
        "\"model\":\"Claude\",\"project\":\"NOW\"}}", &pending) == 1);
    assert(pending.pending);
    assert(strcmp(pending.prompt, "next turn") == 0);
    assert(strcmp(pending.mode, "plan") == 0);
    assert(chat_workbench_parse_queue(
        "{\"type\":\"chat.queued\",\"id\":9}", &pending) == 0);
    assert(!pending.pending);

    for (i = 0; i < 512; ++i) {
        memcpy(escaped + i * 6, "\\u0001", 6);
    }
    escaped[512 * 6] = '\0';
    snprintf(queued, sizeof queued,
             "{\"type\":\"chat.queued\",\"id\":10,\"pending\":{"
             "\"prompt\":\"%s\",\"mode\":\"chat\"}}", escaped);
    assert(chat_workbench_parse_queue(queued, &pending) == 1);
    for (i = 0; i < 512; ++i) assert(pending.prompt[i] == 1);
    assert(pending.prompt[512] == '\0');

    memset(escaped, 97, kChatPromptMax + 1);
    escaped[kChatPromptMax + 1] = 0;
    snprintf(queued, sizeof queued,
             "{\"type\":\"chat.queued\",\"id\":11,\"pending\":{"
             "\"prompt\":\"%s\",\"mode\":\"chat\"}}", escaped);
    assert(chat_workbench_parse_queue(queued, &pending) == -1);

    chat_follow_init(&follow);
    chat_follow_append(&follow, 3);
    assert(follow.following && follow.unseen == 0);
    chat_follow_browse(&follow);
    chat_follow_append(&follow, 3);
    assert(!follow.following && follow.unseen == 3);
    chat_follow_latest(&follow);
    assert(follow.following && follow.unseen == 0);
    return 0;
}
