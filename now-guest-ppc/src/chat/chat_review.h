#ifndef NOW_CHAT_REVIEW_H
#define NOW_CHAT_REVIEW_H

#include "chat_layout.h"

typedef struct ChatReview {
    char text[769], summary[769], title[48], allow[9], deny[9];
    Boolean question, free_text;
} ChatReview;

/* A replay of a parked request must leave a partly typed answer intact. */
Boolean chat_review_read(ChatReview *out, const char *reply, Boolean codex);
int chat_review_line(const char *text, int width, const unsigned char widths[256]);

#endif
