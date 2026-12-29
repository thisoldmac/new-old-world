#include "chat_editor.h"
#include "chat_model.h"
#include <string.h>

/* Connection-scoped refs must never revive a draft on a different host. */
typedef struct {
    char text[kChatPromptMax + 1];
    short length, start, end;
} Draft;
typedef struct {
    char ref[kChatRefMax + 1];
    Draft draft;
} SavedDraft;

static SavedDraft saved[12];
static char current[kChatRefMax + 1];
static int next;
static Draft undo;
static Boolean recorded;

static void capture(TEHandle te, Draft *d)
{
    d->length = (*te)->teLength;
    d->start = (*te)->selStart;
    d->end = (*te)->selEnd;
    if (d->length) memcpy(d->text, *(*te)->hText, d->length);
    d->text[d->length] = 0;
}

static void restore(TEHandle te, const Draft *d)
{
    TESetText(d->text, d->length, te);
    TESetSelect(d->start, d->end, te);
}

/* An answer borrows the editor, never its draft or undo history. */
void chat_editor_question(TEHandle te, Boolean begin)
{
    static Draft draft, saved_undo;
    static Boolean can_undo;
    if (begin) {
        capture(te, &draft);
        saved_undo = undo;
        can_undo = recorded;
        recorded = false;
        TESetText("", 0, te);
    } else {
        restore(te, &draft);
        recorded = can_undo;
        undo = saved_undo;
        memset(&draft, 0, sizeof draft);
        memset(&saved_undo, 0, sizeof saved_undo);
    }
}

Boolean chat_editor_has_draft(const char *ref)
{
    int i;
    for (i = 0; i < 12; ++i)
        if (*ref && !strcmp(saved[i].ref, ref) && saved[i].draft.length) return true;
    return false;
}

void chat_editor_reset(void)
{
    memset(saved, 0, sizeof saved);
    memset(&undo, 0, sizeof undo);
    recorded = false;
    current[0] = 0;
    next = 0;
}

/* A project change before first send keeps the text and undo state. */
void chat_editor_rebind(const char *ref)
{
    strcpy(current, ref);
}

void chat_editor_bind(const char *ref)
{
    if (!current[0]) strcpy(current, ref);
}

void chat_editor_switch(TEHandle te, const char *ref)
{
    int i;
    Draft incoming = {0};
    if (!te) return;
    recorded = false;
    for (i = 0; i < 12; ++i) {
        if (*ref && !strcmp(saved[i].ref, ref)) {
            incoming = saved[i].draft;
            saved[i].ref[0] = 0;
            next = i;
            break;
        }
    }
    if (current[0] && (*te)->teLength) {
        if (!strcmp(current, ref)) return;
        strcpy(saved[next].ref, current);
        capture(te, &saved[next].draft);
        next = (next + 1) % 12;
    }
    strcpy(current, ref);
    restore(te, &incoming);
}

void chat_editor_record(TEHandle te)
{
    capture(te, &undo);
    recorded = true;
}

Boolean chat_editor_undoable(void) { return recorded; }

Boolean chat_editor_edit(TEHandle te, char command)
{
    ScrapRef scrap;
    Size n;
    short start = (*te)->selStart, end = (*te)->selEnd;
    static char text[kChatPromptMax + 1];

    switch (command) {
    case 'a':
        TESetSelect(0, (*te)->teLength, te);
        return true;
    case 'z':
        if (!recorded) return false;
        restore(te, &undo);
        recorded = false;
        return true;
    case 'c':
    case 'x':
        if (end <= start) return false;
        memcpy(text, *(*te)->hText + start, end - start);
        if (ClearCurrentScrap() || GetCurrentScrap(&scrap)
            || PutScrapFlavor(scrap, kScrapFlavorTypeText,
                              kScrapFlavorMaskNone, end - start, text)) return false;
        if (command == 'x') {
            chat_editor_record(te);
            TEDelete(te);
        }
        return true;
    case 'v':
        if (GetCurrentScrap(&scrap)
            || GetScrapFlavorSize(scrap, kScrapFlavorTypeText, &n)
            || n <= 0 || n > kChatPromptMax - (*te)->teLength + end - start
            || GetScrapFlavorData(scrap, kScrapFlavorTypeText, &n, text)
            || memchr(text, 0, n)) return false;
        {
            Size i, out = 0;
            for (i = 0; i < n; ++i) {
                if (text[i] == '\n' && i && text[i-1] == '\r') continue;
                text[out++] = text[i] == '\n' ? '\r' : text[i];
            }
            chat_editor_record(te);
            TEDelete(te);
            TEInsert(text, out, te);
            TESetSelect(start + out, start + out, te);
        }
        return true;
    default: return false;
    }
}
