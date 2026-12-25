#include "chat_typeset.h"
#include <string.h>
#include <stdio.h>

static int heading_prefix(const char *s)
{
    int n = 0;
    while (s[n] == '#' && n < 6) ++n;
    return n && s[n] == ' ' ? n + 1 : 0;
}

static int style_for(const ChatPage *page, const ChatTranscript *t, int i)
{
    const char *s = chat_transcript_line(t, i);
    int kind = chat_transcript_line_kind(t, i);
    if (kind == kChatLineMarker || kind == kChatLineWork) return kChatDetail;
    if (kind == kChatLinePerson) return kChatBody;
    if (i && (page->style[i-1] == kChatCode || page->style[i-1] == kChatFence))
        return !strncmp(s, "```", 3) ? kChatDetail : kChatCode;
    if (!strncmp(s, "```", 3)) return kChatFence;
    return heading_prefix(s) ? kChatHeading : kChatBody;
}

static const unsigned char *metrics(const ChatWidths *w, int style)
{
    if (style == kChatCode) return w->code;
    if (style == kChatHeading) return w->heading;
    if (style == kChatBody) return w->body;
    return w->detail;
}

/* Fit and draw use the same break decisions. Preserve indentation and
   split a wide token even when there is no word boundary. */
static int wrap(const ChatPage *p, const ChatTranscript *t, const ChatWidths *w,
                int i, int wanted, char *out)
{
    int style = p->style[i], row = 0;
    int limit = p->width - (style == kChatFence ? 36 : 0);
    const unsigned char *advance = metrics(w, style);
    if (chat_transcript_line_kind(t, i) == kChatLinePerson && limit >= 180)
        limit -= (limit + 22) / 6;
    /* The guest is cooperative. No pump or Toolbox calls while the
       paragraph scratch area is borrowed. Storage seams are invisible. */
    static char paragraph[(kChatMaxLines + 1) * kChatCols];
    int end = chat_paragraph_end(t, i), j;
    char *tail = paragraph;
    const char *s = paragraph;
    for (j = i; j < end; ++j) {
        const char *piece = chat_transcript_line(t, j);
        if (chat_transcript_line_kind(t, j) != kChatLineModel
            && piece[0] && piece[1] == ' ') piece += 2;
        strcpy(tail, piece);
        tail += strlen(piece);
    }
    if (style == kChatHeading) s += heading_prefix(s);
    if (style == kChatFence) s = s[3] ? s + 3 : "Code";
    if (style == kChatDetail && !strcmp(s, "```")) s = "";
    do {
        int n = 0, used = 0, space = -1;
        while (s[n] && n < kChatCols - 1) {
            used += advance[(unsigned char)s[n]];
            if (s[n] == ' ') space = n;
            if (used > limit && n) break;
            ++n;
        }
        if (s[n] && space > 0 && style != kChatCode) n = space;
        if (row == wanted) {
            memcpy(out, s, n);
            out[n] = 0;
            return row;
        }
        s += n;
        if (style != kChatCode && *s == ' ') ++s;
        ++row;
    } while (*s);
    return row;
}

/* A new step changes the count on the first row of its group even
   though the last step occupies no additional screen space. */
int chat_page_damage_start(const ChatPage *p, const ChatTranscript *t, int from)
{
    int first = chat_paragraph_start(t, from);
    if (!p->show_steps)
        while (first > 0 && first < p->count
               && chat_transcript_line_kind(t, first) == kChatLineWork
               && chat_transcript_line_kind(t, first - 1) == kChatLineWork) --first;
    return first;
}

void chat_page_fit(ChatPage *p, const ChatTranscript *t, const ChatWidths *w,
                   int width, int first)
{
    int i, kind;
    if (width != p->width || first > p->count) first = 0;
    p->width = width;
    p->count = chat_transcript_count(t);
    p->start[0] = 0;
    first = chat_page_damage_start(p, t, first);
    for (i = first; i < p->count;) {
        int end = chat_paragraph_end(t, i);
        int height;
        kind = chat_transcript_line_kind(t, i);
        p->speaker[i] = kind != kChatLineMarker && kind != kChatLineWork
            && (!i || kind != chat_transcript_line_kind(t, i-1));
        p->style[i] = style_for(p, t, i);
        if (kind == kChatLineWork && !p->show_steps) {
            while (end < p->count && chat_transcript_line_kind(t, end) == kind) ++end;
            p->style[i] = kChatSteps;
            height = p->start[i] + 1;
        } else {
            height = p->start[i] + p->speaker[i] + wrap(p, t, w, i, -1, NULL);
        }
        while (++i < end) {
            p->start[i] = height;
            p->speaker[i] = 0;
            p->style[i] = p->style[i - 1];
        }
        p->start[end] = height;
    }
}

int chat_page_source(const ChatPage *p, int row)
{
    int lo = 0, hi = p->count;
    while (lo + 1 < hi) {
        int mid = (lo + hi) / 2;
        if (p->start[mid] <= row) lo = mid;
        else hi = mid;
    }
    return p->count ? lo : -1;
}

int chat_page_text(const ChatPage *p, const ChatTranscript *t,
                   const ChatWidths *w, int row, char *out)
{
    int i = chat_page_source(p, row);
    out[0] = 0;
    if (i < 0 || row < 0 || row >= p->start[p->count]) return kChatBody;
    row -= p->start[i] + p->speaker[i];
    if (row < 0) return kChatSpeaker;
    if (p->style[i] == kChatSteps) {
        int n = 0;
        do {
            ++n;
            i = chat_paragraph_end(t, i);
        } while (i < p->count && chat_transcript_line_kind(t, i) == kChatLineWork);
        snprintf(out, kChatCols, "Show activity (%d step%s)", n, n == 1 ? "" : "s");
        return kChatSteps;
    }
    wrap(p, t, w, i, row, out);
    return p->style[i];
}
