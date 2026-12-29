#include "chat_typeset.h"
#include <stdio.h>
#include <string.h>

/* Provider call identities survive a replacement snapshot. For older
   hosts a local ordinal is useful only while this conversation is open. */
static const char *identity(const ChatTranscript *t, int i, char fallback[17])
{
    if (*t->step[i].call) return t->step[i].call;
    snprintf(fallback, 17, "#%lu", t->dropped + i);
    return fallback;
}

static int open_index(const ChatPage *p, const ChatTranscript *t, int first)
{
    int n, i;
    char fallback[17];
    if (!p->disclosure.count) return -1;
    /* Prepending a page can reveal the real start of an open group. */
    for (i = first; i < t->count && t->kind[i] == kChatLineWork; ++i) {
        const char *key = identity(t, i, fallback);
        for (n = 0; n < p->disclosure.count; ++n)
            if (!strcmp(key, p->disclosure.open[n])) return n;
    }
    return -1;
}

int chat_group_open(const ChatPage *p, const ChatTranscript *t, int first)
{
    return open_index(p, t, first) >= 0;
}

void chat_group_toggle(ChatPage *p, const ChatTranscript *t, int first)
{
    ChatDisclosure *d = &p->disclosure;
    char fallback[17];
    int n = open_index(p, t, first);
    if (n >= 0) {
        --d->count;
        if (n != d->count) strcpy(d->open[n], d->open[d->count]);
    } else {
        if (d->count == (int)(sizeof d->open / sizeof d->open[0])) {
            --d->count;
            memmove(d->open, d->open+1, d->count * sizeof d->open[0]);
        }
        strcpy(d->open[d->count++], identity(t, first, fallback));
    }
}

int chat_step_command(const ChatTranscript *t, int i)
{
    int action = t->step[i].action;
    return *t->step[i].call &&
        (action == kStepRead || action == kStepSearch || action == kStepRun);
}

void chat_group_summary(const ChatTranscript *t, int first, char *out)
{
    static const char *names[] = {"tool", "read", "search", "command", "edit", "plan"};
    int counts[kStepElapsed] = {0};
    int i = first, n = 0, categories = 0, shown = 0;
    while (i < t->count && t->kind[i] == kChatLineWork) {
        int action = t->step[i].action;
        if (action >= kStepElapsed) action = kStepTool;
        if (!counts[action]++) ++categories;
        ++n;
        i = chat_paragraph_end(t, i);
    }
    if (n == 1) {
        snprintf(out, kChatCols, "%.88s", t->lines[first] + 2);
        return;
    }
    snprintf(out, kChatCols, "%d steps", n);
    for (i = 0; i < kStepElapsed; ++i) {
        int len = strlen(out);
        if (!counts[i]) continue;
        if (shown == 3) {
            snprintf(out+len, kChatCols-len, " +%d", categories-shown);
            break;
        }
        snprintf(out+len, kChatCols-len, "%s%d %s%s", shown++ ? ", " : "  -  ",
                 counts[i], names[i], counts[i] == 1 ? "" : i == kStepSearch ? "es" : "s");
    }
}

/* One optional inline page. It never takes slots in the message ring.
   Reassemble storage continuations before wrapping to the Monaco metrics. */
int chat_output_rows(const ChatPage *p, const ChatTranscript *t, const ChatWidths *w,
                     int source, int wanted, char *out)
{
    const ChatDisclosure *d = &p->disclosure;
    static char line[kChatHistoryRows*kChatCols];
    int i = 0, row = 0;
    if (!*d->selected || strcmp(d->selected, t->step[source].call)) return 0;
    while (i < d->size) {
        char *s = line;
        line[0] = 0;
        do { strcat(line, d->rows[i++].text); }
        while (i < d->size && d->rows[i].continuation);
        do {
            int used = 0, n = 0;
            while (s[n] && n < kChatCols-1) {
                used += w->mono[(unsigned char)s[n]];
                if (n && used > p->width - 32) break;
                ++n;
            }
            if (row == wanted) {
                memcpy(out, s, n);
                out[n] = 0;
                return kChatOutput;
            }
            ++row;
            s += n;
        } while (*s);
    }
    if (d->more || d->offset) {
        if (row == wanted) {
            strcpy(out, d->more ? "More output..." : "Back to command");
            return kChatOutputNav;
        }
        ++row;
    }
    return row;
}
