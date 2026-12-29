#include "chat_typeset.h"
#include <string.h>

/* Scratch belongs to a single synchronous fit or paint, never a pump.
   Oversize or irregular rows fall back to the ordinary transcript. */
enum { kRowBytes = 2048, kPadding = 6, kMinColumn = 78 };
typedef struct {
    char bytes[kRowBytes], *cell[kTableColumns];
    unsigned char face[kRowBytes];
} TableScratch;
static TableScratch scratch;

static int blank(char c) { return c == ' ' || c == '\t'; }

static int split(const ChatTranscript *t, int i)
{
    int end = chat_paragraph_end(t, i), count = 0, n = 0;
    char *s = scratch.bytes, *out, *tail;
    if (chat_transcript_line_kind(t, i) != kChatLineModel) return 0;
    for (; i < end; ++i) {
        const char *part = chat_transcript_line(t, i);
        int length = strlen(part);
        if (n + length >= kRowBytes) return 0;
        memcpy(s + n, part, length + 1);
        n += length;
    }
    if (!strchr(s, '|')) return 0;
    while (blank(*s)) ++s;
    if (*s == '|') ++s;
    while (*s) {
        if (count == kTableColumns) return 0;
        while (blank(*s)) ++s;
        scratch.cell[count++] = out = s;
        while (*s && *s != '|') {
            if (*s == '\\' && s[1] == '|') ++s;
            *out++ = *s++;
        }
        if (*s) ++s;
        tail = scratch.cell[count-1];
        while (out > tail && blank(out[-1])) --out;
        *out = 0;
        while (blank(*s)) ++s;
    }
    return count;
}

static int separator(ChatTable *table)
{
    int c;
    for (c = 0; c < table->count; ++c) {
        char *s = scratch.cell[c];
        int left = *s == ':';
        if (left) ++s;
        if (*s != '-') return 0;
        while (*s == '-') ++s;
        if (*s == ':') {
            table->align[c] = left ? 1 : 2;
            ++s;
        }
        if (*s) return 0;
    }
    return 1;
}

static int advance(const ChatWidths *w, int face, unsigned char ch)
{
    return (face == kRunMono ? w->code : face == kRunStrong ? w->heading :
            face == kRunEmphasis ? w->emphasis : face == kRunLink ? w->link : w->body)[ch];
}

static unsigned char *format(char *s, int header)
{
    unsigned char *face = scratch.face + (s - scratch.bytes);
    chat_markdown_cell(s, face);
    if (header) memset(face, kRunStrong, strlen(s));
    return face;
}

/* Leave short labels at natural width. Share remaining space between
   long columns, retaining a readable minimum before enabling paging. */
static void distribute(ChatTable *table, int width)
{
    int c, remaining = table->count, minimum = 0;
    for (c = 0; c < table->count; ++c)
        minimum += table->width[c] < kMinColumn ? table->width[c] : kMinColumn;
    if (minimum > width) {
        int slots, cap;
        table->wide = 1;
        width -= 2 * kTableArrow;
        slots = width / kMinColumn;
        cap = slots ? width / slots : width;
        for (c = 0; c < table->count; ++c)
            if (table->width[c] > cap) table->width[c] = cap;
        return;
    }
    while (remaining) {
        int cap = width / remaining, fixed = 0;
        for (c = 0; c < table->count; ++c) {
            int size = table->width[c];
            if (size > 0 && size <= cap) {
                table->width[c] = -size;
                width -= size;
                ++fixed;
            }
        }
        if (!fixed) {
            for (c = 0; c < table->count; ++c)
                if (table->width[c] > 0) table->width[c] = cap;
            break;
        }
        remaining -= fixed;
    }
    for (c = 0; c < table->count; ++c) {
        if (table->width[c] < 0) table->width[c] = -table->width[c];
        if (!remaining) {
            int spare = width / (table->count - c);
            table->width[c] += spare;
            width -= spare;
        }
    }
}

static int wrap_cell(const ChatWidths *w, char *s, int header, int limit,
                     int align, int wanted, ChatCell *cell)
{
    unsigned char *face = format(s, header);
    int row = 0;
    do {
        int used = 0, n = 0, space = -1, before = 0;
        while (s[n] && n < kChatCols - 1) {
            int dx = advance(w, face[n], s[n]);
            if (s[n] == ' ') { space = n; before = used; }
            if (n && used + dx > limit) break;
            used += dx;
            ++n;
        }
        if (s[n] && space > 0) { n = space; used = before; }
        if (cell && row == wanted) {
            memcpy(cell->text, s, n);
            cell->text[n] = 0;
            memcpy(cell->face, face, n);
            cell->x += (limit - used) * align / 2;
            break;
        }
        if (s[n] == ' ') ++n;
        s += n;
        face += n;
        ++row;
    } while (*s);
    return row;
}

int chat_table_fit(ChatPage *p, const ChatTranscript *t, const ChatWidths *w, int first)
{
    ChatTable table = {0};
    int divider = chat_paragraph_end(t, first), end, i, c, height;
    if (p->width < 64 || divider >= p->count) return 0;
    table.count = split(t, first);
    if (table.count < 2 || split(t, divider) != table.count || !separator(&table)) return 0;
    for (end = first; end < p->count; end = chat_paragraph_end(t, end)) {
        if (end == divider) continue;
        if (split(t, end) != table.count) break;
        for (c = 0; c < table.count; ++c) {
            char *s = scratch.cell[c];
            unsigned char *face = format(s, end == first);
            int size = 2 * kPadding;
            while (*s) size += advance(w, *face++, *s++);
            if (size > 16000) size = 16000;
            if (size > table.width[c]) table.width[c] = size;
        }
    }
    distribute(&table, p->width);
    if (table.wide && p->table[first].first < table.count)
        table.first = p->table[first].first;
    p->table[first] = table;
    height = p->start[first] + p->speaker[first];
    for (i = first; i < end;) {
        int next = chat_paragraph_end(t, i), rows = 0;
        if (i != divider) {
            split(t, i);
            for (c = 0; c < table.count; ++c) {
                int n = wrap_cell(w, scratch.cell[c], i == first,
                                  table.width[c] - 2*kPadding, 0, -1, NULL);
                if (n > rows) rows = n;
            }
        }
        height += rows;
        do {
            p->header[i] = first;
            p->style[i] = kChatTable;
            if (i != first) p->speaker[i] = 0;
            p->start[++i] = height;
        } while (i < next);
    }
    return end;
}

static int visible_end(const ChatTable *table, int width)
{
    int c = table->first;
    if (table->wide) width -= 2*kTableArrow;
    while (c < table->count && width >= table->width[c]) width -= table->width[c++];
    return c;
}

int chat_table_scroll(ChatPage *p, int source, int direction)
{
    ChatTable *table;
    if (source < 0 || source >= p->count || p->style[source] != kChatTable) return 0;
    table = &p->table[p->header[source]];
    if (!table->wide) return 0;
    if (direction < 0 && table->first) --table->first;
    else if (direction > 0 && visible_end(table, p->width) < table->count) ++table->first;
    else return 0;
    return 1;
}

const ChatTableBand *chat_table_row(const ChatPage *p, const ChatTranscript *t,
                                    const ChatWidths *w, int i, int row, char *text)
{
    static ChatTableBand band;
    const ChatTable *table = &p->table[p->header[i]];
    int c, end = visible_end(table, p->width), x = table->wide ? kTableArrow : 0;
    memset(&band, 0, sizeof band);
    if (split(t, i) != table->count) return &band;
    band.header = p->header[i] == i;
    band.last = row + p->start[i] + p->speaker[i] + 1 == p->start[i+1];
    band.left = !row && table->first > 0;
    band.right = !row && end < table->count;
    for (c = table->first; c < end; ++c) {
        ChatCell *cell = &band.cell[band.count++];
        cell->x = x + kPadding;
        wrap_cell(w, scratch.cell[c], band.header, table->width[c] - 2*kPadding,
                  table->align[c], row, cell);
        if (c != table->first) strncat(text, " | ", kChatCols - 1 - strlen(text));
        strncat(text, cell->text, kChatCols - 1 - strlen(text));
        x += table->width[c];
    }
    return &band;
}
