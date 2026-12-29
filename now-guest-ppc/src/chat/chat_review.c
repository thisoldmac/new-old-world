#include "chat_review.h"
#include "../core/json.h"
#include <string.h>
#include <stdio.h>

/* One ordered wire stream. A missing part or changed decision identity
   discards the assembly. No fragment alone can create an Allow control. */
static Boolean receive_part(ChatReview *next, const char *reply, Boolean codex)
{
    static char text[kChatReviewMax + 1], allow[9], deny[9], kind[12];
    static int count, expected;
    char incoming[12], part[514];
    int index = now_json_find_int(reply, "reviewIndex", -1);
    int total = now_json_find_int(reply, "reviewCount", -1);
    if (!now_json_find_string(reply, "reviewKind", incoming, sizeof incoming)
        || (strcmp(incoming, "question") && (!codex || strcmp(incoming, "approval")))
        || !now_json_find_text(reply, "reviewPart", part, sizeof part)
        || !part[0] || strlen(part) > 512 || total < 1 || total > 16) {
        count = 0;
        return 0;
    }
    if (!index) {
        text[0] = 0;
        strcpy(allow, next->allow);
        strcpy(deny, next->deny);
        strcpy(kind, incoming);
        expected = 0;
        count = total;
    }
    if (total != count || index != expected || strcmp(allow, next->allow)
        || strcmp(deny, next->deny) || strcmp(kind, incoming)
        || strlen(text) + strlen(part) > kChatReviewMax) {
        count = 0;
        return 0;
    }
    strcat(text, part);
    if (++expected < count) return 0;
    count = 0;
    next->question = !strcmp(kind, "question");
    strcpy(next->text, text);
    return 1;
}

Boolean chat_review_read(ChatReview *out, const char *reply, Boolean codex)
{
    static ChatReview next;
    const char *json;
    if (!now_json_value(reply, "allowRef")) return 0;
    memset(&next, 0, sizeof next);
    if (!now_json_find_string(reply, "allowRef", next.allow, sizeof next.allow)
        || !*next.allow || !strcmp(next.allow, out->allow)
        || !now_json_find_string(reply, "denyRef", next.deny, sizeof next.deny)
        || !*next.deny || !strcmp(next.allow, next.deny)) return 0;
    if (now_json_value(reply, "reviewPart")) {
        if (!receive_part(&next, reply, codex)) return 0;
    } else {
        next.question = now_json_find_text(reply, "question", next.text, sizeof next.text);
        if (!next.question && (!codex ||
            !now_json_find_text(reply, "approval", next.text, sizeof next.text))) return 0;
    }
    if (!*next.text) return 0;
    next.free_text = now_json_find_bool(reply, "freeText", 1);
    strcpy(next.title, next.question ? "Question" : "Permission requested");
    if (next.question) {
        int index = now_json_find_int(reply, "questionIndex", 0);
        int count = now_json_find_int(reply, "questionCount", 0);
        if (count > 1 && index > 0 && index <= count)
            snprintf(next.title, sizeof next.title, "Question %d of %d", index, count);
    }
    json = strchr(next.text, '{');
    if (!next.question && json && json > next.text + 1 && json[-1] == ' '
        && json - next.text < (int)sizeof next.title) {
        memcpy(next.title, next.text, json - next.text - 1);
        next.title[json - next.text - 1] = 0;
        if (now_json_find_text(json, "reason", next.summary, sizeof next.summary)
            && *next.summary) {
            char command[769];
            if (now_json_find_text(json, "command", command, sizeof command)
                && strlen(next.summary) + strlen(command) + 2 < sizeof next.summary) {
                strcat(next.summary, "\r");
                strcat(next.summary, command);
            }
        } else if (now_json_find_text(json, "command", next.summary, sizeof next.summary)) {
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
