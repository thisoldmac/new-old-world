#include "chat_sessions_view.h"

#include <stdio.h>
#include <string.h>

#include "control_kind.h"
#include "chat_editor.h"
#include "db_hilite.h"

enum { kChatSessionColumn = 'name' };

static ControlRef g_browser;
static DataBrowserItemDataUPP g_data_upp;
static DataBrowserItemNotificationUPP g_notify_upp;
static ChatSessionOpenProc g_open_proc;
static ChatRosterRow g_rows[kChatMaxChats];
static int g_count;
static Boolean g_rebuilding;
static Boolean g_tree;
static IconRef g_folder;
static short g_width, g_height;
static unsigned long g_pulse;
enum { kItemHeight = 20, kItemPitch = kItemHeight + 1 };
static int g_pending = -1;

/* A CFM guest must still launch on older CarbonLibs without containers. */
typedef OSStatus (*Disclosure)(ControlRef, DataBrowserPropertyID, Boolean);
typedef OSStatus (*Container)(ControlRef, DataBrowserItemID);
static Container open_group, close_group;
static Boolean enable_tree(void)
{
    CFragConnectionID conn;
    Ptr main_addr, symbol;
    Str255 err;
    CFragSymbolClass cls;
    Disclosure disclosure;
    if (GetSharedLibrary((ConstStr255Param)"\pCarbonLib", kPowerPCCFragArch,
                         kFindCFrag, &conn, &main_addr, err) != noErr) return false;
    if (FindSymbol(conn, (ConstStr255Param)"\pSetDataBrowserListViewDisclosureColumn",
                   (Ptr *)&disclosure, &cls) != noErr
        || FindSymbol(conn, (ConstStr255Param)"\pOpenDataBrowserContainer",
                      (Ptr *)&open_group, &cls) != noErr
        || FindSymbol(conn, (ConstStr255Param)"\pCloseDataBrowserContainer",
                      (Ptr *)&close_group, &cls) != noErr
        || FindSymbol(conn, (ConstStr255Param)"\pAddDataBrowserItems",
                      &symbol, &cls) != noErr) return false;
    return disclosure(g_browser, kChatSessionColumn, true) == noErr;
}

static Boolean container(const ChatRosterRow *row)
{
    return !strcmp(row->role, "section") || !strcmp(row->role, "project");
}

static int parent_of(int index)
{
    int i;
    if (!*g_rows[index].parent) return 0;
    for (i = index - 1; i >= 0; --i)
        if (container(&g_rows[i]) && !strcmp(g_rows[i].ref, g_rows[index].parent))
            return i + 1;
    return 0;
}

static OSStatus item_data(ControlRef browser, DataBrowserItemID item,
                          DataBrowserPropertyID property,
                          DataBrowserItemDataRef data, Boolean change)
{
    CFStringRef text;

    const ChatRosterRow *row;
    char label[160];
    const char *mark = "";
    const char *title;
    Str255 fitted;
    int depth = 0, parent;
    (void)browser;
    if (change || item < 1 || item > (DataBrowserItemID)g_count)
        return errDataBrowserPropertyNotSupported;
    row = &g_rows[item - 1];
    if (property == kDataBrowserItemIsContainerProperty
        || property == kDataBrowserContainerIsOpenableProperty
        || property == kDataBrowserContainerIsClosableProperty)
        return SetDataBrowserItemDataBooleanValue(data, g_tree && container(row));
    if (property == kDataBrowserContainerIsSortableProperty)
        return SetDataBrowserItemDataBooleanValue(data, false);
    if (property != kChatSessionColumn) return errDataBrowserPropertyNotSupported;
    if (!strcmp(row->role, "project") && g_folder) SetDataBrowserItemDataIcon(data, g_folder);
    title = *row->title ? row->title : row->label;
    if (!strcmp(row->activity, "approval")) mark = "? ";
    else if (!strcmp(row->activity, "failed")) mark = "! ";
    else if (!strcmp(row->activity, "running")) mark = g_pulse & 1 ? ">> " : " > ";
    else if (chat_editor_has_draft(row->ref)) mark = "Edit: ";
    else if (!strcmp(row->activity, "unread")) mark = "\245 ";
    else if (!strcmp(row->role, "more")) mark = row->ref[0] == 'b' ? "< " : "> ";
    else if (!strcmp(row->role, "empty")) mark = "- ";
    else if (!g_tree && container(row)) mark = row->expanded ? "- " : "+ ";
    parent = parent_of(item - 1);
    while (parent) { ++depth; parent = parent_of(parent - 1); }
    if (!strcmp(row->role, "thread") && !strcmp(row->parent, "results"))
        snprintf(label, sizeof label, "%s%.12s: %s", mark, row->detail, title);
    else
        snprintf(label, sizeof label, "%*s%s%s", g_tree ? 0 : depth * 3, "", mark, title);
    if (!strcmp(row->role, "section")) {
        int i;
        for (i = 0; label[i]; ++i)
            if (label[i] >= 'a' && label[i] <= 'z') label[i] -= 32;
    }
    CopyCStringToPascal(label, fitted);
    if (g_width > 100) {
        short font = GetPortTextFont(GetQDGlobalsThePort());
        short size = GetPortTextSize(GetQDGlobalsThePort());
        TextFont(3); /* Geneva */
        TextSize(10);
        TruncString(g_width - 44 - (g_tree ? 24 * (depth + 1) : 0), fitted, truncEnd);
        TextFont(font);
        TextSize(size);
    }
    text = CFStringCreateWithPascalString(NULL, fitted, kCFStringEncodingMacRoman);
    if (text == NULL) return memFullErr;
    SetDataBrowserItemDataText(data, text);
    CFRelease(text);
    return noErr;
}

static void item_notify(ControlRef browser, DataBrowserItemID item,
                        DataBrowserItemNotification message)
{
    (void)browser;
    if (g_rebuilding || !item || item > (DataBrowserItemID)g_count) return;
    if ((message == kDataBrowserContainerOpened && !g_rows[item - 1].expanded)
        || (message == kDataBrowserContainerClosed && g_rows[item - 1].expanded)
        || (message == kDataBrowserItemSelected && (!g_tree || !container(&g_rows[item - 1]))))
        g_pending = (int)item - 1;

}

static void dispose_callbacks(void)
{
    if (g_data_upp != NULL) {
        DisposeDataBrowserItemDataUPP(g_data_upp);
        g_data_upp = NULL;
    }
    if (g_notify_upp != NULL) {
        DisposeDataBrowserItemNotificationUPP(g_notify_upp);
        g_notify_upp = NULL;
    }
}

OSErr chat_sessions_view_create(WindowRef owner, const Rect *bounds,
                                ChatSessionOpenProc open_proc)
{
    DataBrowserCallbacks callbacks;
    DataBrowserListViewColumnDesc column;

    g_open_proc = open_proc;
    {
        Rect initial = *bounds;

        if (initial.right <= initial.left || initial.bottom <= initial.top) {
            SetRect(&initial, 0, 0, 16, 16);
        }
        if (CreateDataBrowserControl(owner, &initial, kDataBrowserListView,
                                 &g_browser) != noErr) return noErr;
    }
    now_control_adopt(owner, g_browser, kNowControlProcDataBrowser);
    memset(&callbacks, 0, sizeof callbacks);
    callbacks.version = kDataBrowserLatestCallbacks;
    InitDataBrowserCallbacks(&callbacks);
    g_data_upp = NewDataBrowserItemDataUPP(item_data);
    g_notify_upp = NewDataBrowserItemNotificationUPP(item_notify);
    if (g_data_upp == NULL || g_notify_upp == NULL) {
        now_control_dispose(g_browser);
        g_browser = NULL;
        dispose_callbacks();
        return noErr;
    }
    callbacks.u.v1.itemDataCallback = g_data_upp;
    callbacks.u.v1.itemNotificationCallback = g_notify_upp;
    memset(&column, 0, sizeof column);
    column.propertyDesc.propertyID = kChatSessionColumn;
    column.propertyDesc.propertyType = kDataBrowserIconAndTextType;
    column.propertyDesc.propertyFlags = kDataBrowserListViewSelectionColumn;
    column.headerBtnDesc.version = kDataBrowserListViewLatestHeaderDesc;
    column.headerBtnDesc.minimumWidth = 80;
    column.headerBtnDesc.maximumWidth = 320;
    column.headerBtnDesc.btnContentInfo.contentType = kControlNoContent;
    if (SetDataBrowserCallbacks(g_browser, &callbacks) != noErr
        || AddDataBrowserListViewColumn(g_browser, &column, 0) != noErr) {
        now_control_dispose(g_browser);
        g_browser = NULL;
        dispose_callbacks();
        return noErr;
    }
    g_tree = enable_tree();
    now_browser_fill_hilite(g_browser);
    GetIconRef(kOnSystemDisk, kSystemIconsCreator, kGenericFolderIcon, &g_folder);
    SetDataBrowserListViewHeaderBtnHeight(g_browser, 0);
    SetDataBrowserTableViewRowHeight(g_browser, kItemHeight);
    SetDataBrowserHasScrollBars(g_browser, false, true);
    SetDataBrowserSelectionFlags(g_browser,
                                 kDataBrowserSelectOnlyOne
                                 | kDataBrowserNeverEmptySelectionSet);
    HideControl(g_browser);
    return noErr;
}

void chat_sessions_view_dispose(void)
{
    /* The Workshop window owns the browser itself. */
    if (g_folder) ReleaseIconRef(g_folder);
    g_folder = NULL;
    dispose_callbacks();
    g_browser = NULL;
    g_open_proc = NULL;
    g_count = 0;
}

void chat_sessions_view_show(Boolean visible)
{
    if (g_browser == NULL) return;
    if (visible) ShowControl(g_browser);
    else HideControl(g_browser);
}

void chat_sessions_view_layout(const Rect *bounds)
{
    short width;
    short height;

    if (g_browser == NULL) return;
    width = (short)(bounds->right - bounds->left);
    height = (short)(bounds->bottom - bounds->top);
    if (width <= 16 || height <= 0) {
        HideControl(g_browser);
        return;
    }
    g_width = width;
    g_height = height;
    MoveControl(g_browser, bounds->left, bounds->top);
    SizeControl(g_browser, width, height);
    SetDataBrowserTableViewNamedColumnWidth(g_browser, kChatSessionColumn,
                                           (UInt16)(width - 16));
}

void chat_sessions_view_select(int selected)
{
    DataBrowserItemID item;

    if (g_browser == NULL || selected < 0 || selected >= g_count) return;
    item = (DataBrowserItemID)(selected + 1);
    g_rebuilding = true;
    SetDataBrowserSelectedItems(g_browser, 1, &item,
                                kDataBrowserItemsAssign);
    /* RevealDataBrowserItem scrolls the disclosure column out of view
       on CarbonLib. Only move vertically, by whole native rows. */
    {
        UInt32 top = 0, left = 0, y = selected * kItemPitch;
        GetDataBrowserScrollPosition(g_browser, &top, &left);
        if (y < top) top = y;
        else if (y + kItemPitch > top + g_height - 2)
            top = y + kItemPitch - g_height + 2;
        SetDataBrowserScrollPosition(g_browser, top, 0);
    }
    g_rebuilding = false;
}

void chat_sessions_view_activate(Boolean active)
{
    if (g_browser == NULL) return;
    if (active) ActivateControl(g_browser);
    else DeactivateControl(g_browser);
}

void chat_sessions_view_replace(const ChatRosterRow *rows, int count,
                                int selected)
{
    DataBrowserItemID ids[kChatMaxChats];
    UInt32 top = 0, left = 0;
    int i;

    if (count == g_count && count > 0 && !memcmp(rows, g_rows, count * sizeof *rows)) {
        return;
    }
    if (count < 0) count = 0;
    if (count > kChatMaxChats) count = kChatMaxChats;
    g_rebuilding = true;
    if (g_browser != NULL) {
        GetDataBrowserScrollPosition(g_browser, &top, &left);
        RemoveDataBrowserItems(g_browser, kDataBrowserNoItem, 0, NULL,
                               kDataBrowserItemNoProperty);
    }
    g_count = count;
    for (i = 0; i < count; ++i) {
        g_rows[i] = rows[i];
        ids[i] = (DataBrowserItemID)(i + 1);
    }
    if (g_browser != NULL && count > 0) {
        if (g_tree) {
            for (i = 0; i < count; ++i) {
                AddDataBrowserItems(g_browser, parent_of(i), 1, &ids[i], kDataBrowserItemNoProperty);
                if (container(&g_rows[i]) && g_rows[i].expanded)
                    open_group(g_browser, ids[i]);
            }
        } else AddDataBrowserItems(g_browser, kDataBrowserNoItem, (UInt32)count,
                                   ids, kDataBrowserItemNoProperty);
        SetDataBrowserScrollPosition(g_browser, top, 0);
        if (selected >= 0 && selected < count) {
            DataBrowserItemID item = (DataBrowserItemID)(selected + 1);
            SetDataBrowserSelectedItems(g_browser, 1, &item,
                                        kDataBrowserItemsAssign);
        }
    }
    g_rebuilding = false;
}

Boolean chat_sessions_view_owns(ControlRef control)
{
    return control != NULL && control == g_browser;
}

Boolean chat_sessions_view_available(void)
{
    return g_browser != NULL;
}

int chat_sessions_hit(Point local, const Rect *bounds)
{
    UInt32 top = 0, left = 0;
    DataBrowserItemID item;
    Rect box;
    int row;
    if (!g_browser || !PtInRect(local, bounds) || local.h >= bounds->right - 16) return -1;
    GetDataBrowserScrollPosition(g_browser, &top, &left);
    row = ((int)top + local.v - bounds->top - 1) / kItemPitch;
    if (row < 0 || row >= g_count ||
        GetDataBrowserTableViewItemID(g_browser, row, &item) != noErr ||
        !item || item > (DataBrowserItemID)g_count) return -1;
    if (GetDataBrowserItemPartBounds(g_browser, item, kChatSessionColumn,
            kDataBrowserPropertyEnclosingPart, &box) != noErr ||
        local.v < box.top || local.v >= box.bottom) return -1;
    return (int)item - 1;
}

void chat_sessions_pulse(void)
{
    unsigned long pulse = TickCount() / 30;
    int i;
    if (!g_browser || g_rebuilding || pulse == g_pulse) return;
    g_pulse = pulse;
    for (i = 0; i < g_count; ++i) {
        DataBrowserItemID item = i + 1;
        if (!strcmp(g_rows[i].activity, "running"))
            UpdateDataBrowserItems(g_browser, g_tree ? parent_of(i) : 0, 1, &item,
                                   kDataBrowserItemNoProperty, kChatSessionColumn);
    }
}

void chat_sessions_view_track(Point local)
{
    if (g_browser != NULL) {
        g_pending = -1;
        TrackControl(g_browser, local, (ControlActionUPP)-1L);
        if (g_pending >= 0 && g_open_proc) g_open_proc(g_pending);
        g_pending = -1;
    }
}
