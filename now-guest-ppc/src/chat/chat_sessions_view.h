#ifndef NOW_CHAT_SESSIONS_VIEW_H
#define NOW_CHAT_SESSIONS_VIEW_H

#include <Carbon.h>

#include "chat_model.h"

typedef void (*ChatSessionOpenProc)(int row);

OSErr chat_sessions_view_create(WindowRef owner, const Rect *bounds,
                                ChatSessionOpenProc open_proc);
void chat_sessions_view_dispose(void);
void chat_sessions_view_show(Boolean visible);
void chat_sessions_view_layout(const Rect *bounds);
/* The caller invokes this once after the complete paged roster settles. */
void chat_sessions_view_replace(const ChatRosterRow *rows, int count,
                                int selected);
void chat_sessions_view_select(int selected);
void chat_sessions_view_activate(Boolean active);
Boolean chat_sessions_view_owns(ControlRef control);
Boolean chat_sessions_view_available(void);
int chat_sessions_hit(Point local, const Rect *bounds);
const ChatRosterRow *chat_sessions_view_row(int row);
void chat_sessions_view_track(Point local);

#endif
