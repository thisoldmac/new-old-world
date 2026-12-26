#ifndef NOW_CHAT_DRAFTS_H
#define NOW_CHAT_DRAFTS_H

#include "chat_model.h"

enum { kChatDraftSlots = 6 };
typedef struct {
    char anchor[37];
    char text[kChatPromptMax + 1];
} ChatDraft;
typedef struct { ChatDraft slots[kChatDraftSlots]; } ChatDrafts;

const char *chat_draft_read(const ChatDrafts *book, const char *anchor);
int chat_draft_update(ChatDrafts *book, const char *anchor, const char *text);
void chat_drafts_load(ChatDrafts *book);
Boolean chat_drafts_save(const ChatDrafts *book);
#endif
