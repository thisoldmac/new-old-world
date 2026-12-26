#include "chat_review.h"
#include "../core/json.h"
#include <string.h>

Boolean chat_review_read(ChatReview *out, const char *reply, Boolean codex)
{
    ChatReview next;
    const char *json;
    memset(&next, 0, sizeof next);
    if (!now_json_find_string(reply, "allowRef", next.allow, sizeof next.allow)
        || !*next.allow || !strcmp(next.allow, out->allow)
        || !now_json_find_string(reply, "denyRef", next.deny, sizeof next.deny)
        || !*next.deny || !strcmp(next.allow, next.deny)) return 0;
    next.question = now_json_find_text(reply, "question", next.text, sizeof next.text);
    if (!next.question && (!codex ||
        !now_json_find_text(reply, "approval", next.text, sizeof next.text))) return 0;
    if (!*next.text) return 0;
    next.free_text = now_json_find_bool(reply, "freeText", 1);
    strcpy(next.title, next.question ? "Question" : "Permission requested");
    json = strchr(next.text, '{');
    if (!next.question && json && json > next.text + 1 && json[-1] == ' '
        && json - next.text < (int)sizeof next.title) {
        memcpy(next.title, next.text, json - next.text - 1);
        next.title[json - next.text - 1] = 0;
        if (now_json_find_text(json, "command", next.summary, sizeof next.summary)) {
            char folder[769];
            if (now_json_find_text(json, "cwd", folder, sizeof folder)
                && strlen(next.summary) + strlen(folder) + 5 < sizeof next.summary) {
                strcat(next.summary, "\rIn  ");
                strcat(next.summary, folder);
            }
        } else if (!now_json_find_text(json, "grantRoot", next.summary, sizeof next.summary))
            strcpy(next.summary, json);
    }
    if (!*next.summary) strcpy(next.summary, next.text);
    *out = next;
    return 1;
}

/* Include the break in the consumed range. Details page through the
   original printable request, never a reconstructed or shortened command. */
int chat_review_line(const char *text, int width, const unsigned char widths[256])
{
    int n = 0, space = 0;
    while (text[n]) {
        unsigned char c = (unsigned char)text[n];
        if (c == '\r' || c == '\n') return n + 1;
        width -= widths[c];
        if (width < 0 && n) return space ? space : n;
        if (c == ' ') space = n + 1;
        ++n;
    }
    return n;
}
