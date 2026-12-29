#ifndef NOW_CHAT_WORKBENCH_H
#define NOW_CHAT_WORKBENCH_H

#include "chat_model.h"

Boolean chat_restore_sidebar(const char *scope, long cursor, const char *query,
                             const ChatRosterRow *rows, int count);

Boolean chat_repeatable(unsigned char key, Boolean has_text);
Boolean chat_show_stop(Boolean streaming, Boolean searching, Boolean has_text);

typedef struct {
    Boolean pending;
    char prompt[kChatPromptMax + 1];
    char mode[8];
    char model[32];
    char project[32];
} ChatPendingPrompt;

typedef struct {
    Boolean following;
    int unseen;
} ChatFollowState;

/* Returns 1 for a valid answer with an item, 0 for a valid empty queue,
   and -1 for a malformed answer. */
int chat_workbench_parse_queue(const char *reply, ChatPendingPrompt *out);

void chat_follow_init(ChatFollowState *state);
void chat_follow_browse(ChatFollowState *state);
void chat_follow_latest(ChatFollowState *state);
void chat_follow_append(ChatFollowState *state, int lines);

Boolean chat_activity_is_failure(const ChatActivity *activity);
void chat_activity_placard(const ChatActivity *activity, char *out, long cap);
void chat_activity_marker(const ChatActivity *activity, char *out, long cap);

#endif
