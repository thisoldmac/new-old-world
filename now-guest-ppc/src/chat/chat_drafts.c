#include "chat_drafts.h"
#include <string.h>

static int slot(const ChatDrafts *book, const char *anchor)
{
    int i;
    for (i = 0; i < kChatDraftSlots; ++i)
        if (*anchor && !strcmp(book->slots[i].anchor, anchor)) return i;
    return kChatDraftSlots;
}

const char *chat_draft_read(const ChatDrafts *book, const char *anchor)
{
    int i = slot(book, anchor);
    return i == kChatDraftSlots ? "" : book->slots[i].text;
}

int chat_draft_update(ChatDrafts *book, const char *anchor, const char *text)
{
    int i = slot(book, anchor);
    ChatDraft *rows = book->slots;

    if (!*anchor || strlen(anchor) >= sizeof rows->anchor || strlen(text) > kChatPromptMax)
        return 0;
    if (!strcmp(chat_draft_read(book, anchor), text)) return 0;
    if (!*text) {
        memmove(rows + i, rows + i + 1, (kChatDraftSlots - i - 1) * sizeof *rows);
        memset(&rows[kChatDraftSlots - 1], 0, sizeof *rows);
    } else {
        if (i == kChatDraftSlots) --i;
        memmove(rows + 1, rows, i * sizeof *rows);
        memset(rows, 0, sizeof *rows);
        strcpy(rows->anchor, anchor);
        strcpy(rows->text, text);
    }
    return 1;
}

#if TARGET_API_MAC_CARBON
#include <Carbon.h>
#include "../core/product_identity.h"

static OSErr draft_file(FSSpec *spec)
{
    Str255 name;
    short volume;
    long folder;
    OSErr err = FindFolder(kOnSystemDisk, kPreferencesFolderType, kCreateFolder, &volume, &folder);
    if (err != noErr) return err;
    BlockMoveData("\pNew Old World Drafts v1", name, 24);
    return FSMakeFSSpec(volume, folder, name, spec);
}

void chat_drafts_load(ChatDrafts *book)
{
    FSSpec spec;
    short file;
    int i;
    long size = sizeof *book;

    if (draft_file(&spec) != noErr || FSpOpenDF(&spec, fsRdPerm, &file) != noErr) return;
    if (FSRead(file, &size, book) != noErr || size != sizeof *book)
        memset(book, 0, sizeof *book);
    FSClose(file);
    for (i = 0; i < kChatDraftSlots; ++i) {
        book->slots[i].anchor[36] = 0;
        book->slots[i].text[kChatPromptMax] = 0;
    }
}

Boolean chat_drafts_save(const ChatDrafts *book)
{
    FSSpec spec;
    short file;
    long size = sizeof *book;
    OSErr err = draft_file(&spec);
    if (err == fnfErr) err = FSpCreate(&spec, PRODUCT_CREATOR_CODE, 'pref', smSystemScript);
    if (err != noErr || FSpOpenDF(&spec, fsRdWrPerm, &file) != noErr) return false;
    err = FSWrite(file, &size, book);
    return FSClose(file) == noErr && err == noErr && size == sizeof *book;
}
#endif
