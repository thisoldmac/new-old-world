#include "chat_sessions_view.h"

#include <stdio.h>
#include <string.h>

#include "control_kind.h"

enum { kChatSessionColumn = 'name' };

static ControlRef g_browser;
static DataBrowserItemDataUPP g_data_upp;
static DataBrowserItemNotificationUPP g_notify_upp;
static ChatSessionOpenProc g_open_proc;
static ChatRosterRow g_rows[kChatMaxChats];
static int g_count;
static Boolean g_rebuilding;

static OSStatus item_data(ControlRef browser, DataBrowserItemID item,
                          DataBrowserPropertyID property,
                          DataBrowserItemDataRef data, Boolean change)
{
    CFStringRef text;

    (void)browser;
    if (change || property != kChatSessionColumn || item < 1
        || item > (DataBrowserItemID)g_count) {
        return errDataBrowserPropertyNotSupported;
    }
    {
        char label[40];

        const ChatRosterRow *row = &g_rows[item - 1];

        snprintf(label, sizeof label, "%s%.31s",
                 strcmp(row->origin, "guest") == 0 ? "Mac: " : "",
                 row->label);
        text = CFStringCreateWithCString(NULL, label,
                                         kCFStringEncodingMacRoman);
    }
    if (text == NULL) return memFullErr;
    SetDataBrowserItemDataText(data, text);
    CFRelease(text);
    return noErr;
}

static void item_notify(ControlRef browser, DataBrowserItemID item,
                        DataBrowserItemNotification message)
{
    (void)browser;
    if (!g_rebuilding && message == kDataBrowserItemSelected
        && item >= 1 && item <= (DataBrowserItemID)g_count
        && g_open_proc != NULL) {
        g_open_proc((int)item - 1);
    }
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
    column.propertyDesc.propertyType = kDataBrowserTextType;
    column.propertyDesc.propertyFlags = kDataBrowserListViewSelectionColumn;
    column.headerBtnDesc.version = kDataBrowserListViewLatestHeaderDesc;
    column.headerBtnDesc.minimumWidth = 80;
    column.headerBtnDesc.maximumWidth = 300;
    column.headerBtnDesc.btnContentInfo.contentType = kControlNoContent;
    if (SetDataBrowserCallbacks(g_browser, &callbacks) != noErr
        || AddDataBrowserListViewColumn(g_browser, &column, 0) != noErr) {
        now_control_dispose(g_browser);
        g_browser = NULL;
        dispose_callbacks();
        return noErr;
    }
    SetDataBrowserListViewHeaderBtnHeight(g_browser, 0);
    SetDataBrowserTableViewRowHeight(g_browser, 19);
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
    int i;

    if (count < 0) count = 0;
    if (count > kChatMaxChats) count = kChatMaxChats;
    g_rebuilding = true;
    if (g_browser != NULL) {
        RemoveDataBrowserItems(g_browser, kDataBrowserNoItem, 0, NULL,
                               kDataBrowserItemNoProperty);
    }
    g_count = count;
    for (i = 0; i < count; ++i) {
        g_rows[i] = rows[i];
        ids[i] = (DataBrowserItemID)(i + 1);
    }
    if (g_browser != NULL && count > 0) {
        AddDataBrowserItems(g_browser, kDataBrowserNoItem, (UInt32)count,
                            ids, kDataBrowserItemNoProperty);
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

void chat_sessions_view_track(Point local)
{
    if (g_browser != NULL) {
        TrackControl(g_browser, local, (ControlActionUPP)-1L);
    }
}
