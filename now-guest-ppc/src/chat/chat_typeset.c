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
    if (kind == kChatLineFailure) return kChatFailure;
    if (kind == kChatLineElapsed) return kChatElapsed;
    if (kind == kChatLineWork) return page->show_steps ? kChatDetail : kChatStep;
    if (kind == kChatLineMarker) return kChatDetail;
    if (page->literal || kind == kChatLinePerson) return kChatBody;
    if (i && (page->style[i-1] == kChatCode || page->style[i-1] == kChatFence))
        return !strncmp(s, "```", 3) ? kChatDetail : kChatCode;
    if (!strncmp(s, "```", 3)) return kChatFence;
    return heading_prefix(s) ? kChatHeading : kChatBody;
}

static const unsigned char *metrics(const ChatWidths *w, int style)
{
    if (style == kChatCode) return w->code;
    if (style == kChatStep || style == kChatFailure) return w->mono;
    if (style == kChatHeading) return w->heading;
    if (style == kChatBody) return w->body;
    return w->detail;
}

/* Fit and draw use the same break decisions. Preserve indentation and
   split a wide token even when there is no word boundary. */
static int wrap(const ChatPage *p, const ChatTranscript *t, const ChatWidths *w,
                int i, int wanted, char *out, ChatRowStyle *runs)
{
    int style = p->style[i], row = 0;
    int limit = p->width - (style == kChatFence ? 36 : 0);
    const unsigned char *advance = metrics(w, style);
    if (style == kChatStep || style == kChatFailure) limit -= 28;
    if (chat_transcript_line_kind(t, i) == kChatLinePerson && limit >= 180)
        limit -= (limit + 22) / 6;
    /* The guest is cooperative. No pump or Toolbox calls while the
       paragraph scratch area is borrowed. Storage seams are invisible. */
    static char paragraph[(kChatMaxLines + 1) * kChatCols];
    static unsigned char faces[sizeof paragraph];
    int offset = 0;
    int block = kBlockText, prefix = 0, hanging = 0;
    int markdown = !p->literal && chat_transcript_line_kind(t, i) == kChatLineModel
                   && (style == kChatBody || style == kChatHeading);
    int end = chat_paragraph_end(t, i), j;
    char *tail = paragraph;
    char *s = paragraph;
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
    if (markdown) {
        block = chat_markdown(s, faces, &prefix);
        if (block == kBlockQuote) limit -= 10;
        if (block == kBlockRule) limit = 32767;
        for (j = 0; j < prefix; ++j) hanging += advance[(unsigned char)s[j]];
        if (hanging >= limit / 2) hanging = 0;
    }
    do {
        int n = 0, used = row ? hanging : 0, space = -1;
        while (s[n] && n < kChatCols - 1) {
            int face = markdown ? faces[offset + n] : kRunPlain;
            const unsigned char *width = face == kRunMono ? w->code :
                face == kRunStrong ? w->heading : face == kRunEmphasis ? w->emphasis :
                face == kRunLink ? w->link : advance;
            used += width[(unsigned char)s[n]];
            if (s[n] == ' ') space = n;
            if (used > limit && n) break;
            ++n;
        }
        if (s[n] && space > 0 && style != kChatCode) n = space;
        if (row == wanted) {
            if (runs && markdown) {
                runs->block = block;
                runs->indent = row ? hanging : 0;
                memcpy(runs->face, faces + offset, n);
            }
            memcpy(out, s, n);
            out[n] = 0;
            return row;
        }
        if (style != kChatCode && s[n] == ' ') ++n;
        s += n;
        offset += n;
        ++row;
    } while (*s);
    return row;
}

/* A new step changes the count on the first row of its group even
   though the last step occupies no additional screen space. */
int chat_page_damage_start(const ChatPage *p, const ChatTranscript *t, int from)
{
    int first = chat_paragraph_start(t, from);
    /* A separator can turn the previous paragraph into a header. New
       cells can also change the wrap of every earlier row in the table. */
    if (first > 0 && first < chat_transcript_count(t)
        && (p->style[first-1] == kChatTable || strchr(chat_transcript_line(t, first), '|'))
        && chat_transcript_line_kind(t, first) == kChatLineModel
        && chat_transcript_line_kind(t, first-1) == kChatLineModel)
        first = chat_paragraph_start(t, first-1);
    if (first > 0 && first < p->count && p->style[first] == kChatTable)
        first = p->header[first];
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
    if (!first) memset(p->table, 0, sizeof p->table);
    p->width = width;
    p->count = chat_transcript_count(t);
    p->start[0] = 0;
    first = chat_page_damage_start(p, t, first);
    for (i = first; i < p->count;) {
        int end = chat_paragraph_end(t, i);
        int height;
        kind = chat_transcript_line_kind(t, i);
        p->group[i] = !p->show_steps && kind == kChatLineWork
            && (!i || t->kind[i-1] != kChatLineWork)
            && end < p->count && chat_transcript_line_kind(t, end) == kChatLineWork;
        p->speaker[i] = (kind == kChatLinePerson || kind == kChatLineModel)
            && (!i || kind != chat_transcript_line_kind(t, i-1));
        if (kind == kChatLineModel && p->speaker[i]) {
            int prior = i - 1;
            while (prior >= 0 && (t->kind[prior] == kChatLineWork
                   || t->kind[prior] == kChatLineFailure)) --prior;
            if (prior >= 0 && t->kind[prior] == kChatLineModel) p->speaker[i] = 0;
        }
        p->style[i] = style_for(p, t, i);
        if (!p->literal && kind == kChatLineModel && p->style[i] == kChatBody) {
            int next = chat_table_fit(p, t, w, i);
            if (next) { i = next; continue; }
        }
        if (p->group[i] && !chat_group_open(p, t, i)) {
            while (end < p->count && chat_transcript_line_kind(t, end) == kind) ++end;
            p->style[i] = kChatSteps;
            height = p->start[i] + 1;
        } else {
            height = p->start[i] + p->speaker[i] + p->group[i] + wrap(p, t, w, i, -1, NULL, NULL);
            if (kind == kChatLineWork || kind == kChatLineFailure)
                height += chat_output_rows(p, t, w, i, -1, NULL);
        }
        while (++i < end) {
            p->start[i] = height;
            p->speaker[i] = p->group[i] = 0;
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

int chat_page_row(const ChatPage *p, const ChatTranscript *t,
                   const ChatWidths *w, int row, char *out, ChatRowStyle *runs)
{
    int i = chat_page_source(p, row);
    if (runs) memset(runs, 0, sizeof *runs);
    out[0] = 0;
    if (i < 0 || row < 0 || row >= p->start[p->count]) return kChatBody;
    row -= p->start[i] + p->speaker[i];
    if (row < 0) return kChatSpeaker;
    if (p->style[i] == kChatTable) {
        const ChatTableBand *band = chat_table_row(p, t, w, i, row, out);
        if (runs) runs->table = band;
        return kChatTable;
    }
    if (p->group[i]) {
        if (!row) {
            chat_group_summary(t, i, out);
            return kChatSteps;
        }
        --row;
    }
    if ((p->style[i] == kChatStep || p->style[i] == kChatFailure)
        && *p->disclosure.selected && !strcmp(p->disclosure.selected, t->step[i].call)) {
        int lines = wrap(p, t, w, i, -1, NULL, NULL);
        if (row >= lines) return chat_output_rows(p, t, w, i, row-lines, out);
    }
    wrap(p, t, w, i, row, out, runs);
    return p->style[i];
}

int chat_page_text(const ChatPage *p, const ChatTranscript *t,
                   const ChatWidths *w, int row, char *out)
{
    return chat_page_row(p, t, w, row, out, NULL);
}
