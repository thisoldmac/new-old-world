#ifndef NOW_CHAT_EDITOR_H
#define NOW_CHAT_EDITOR_H
#include <Carbon.h>

Boolean chat_editor_has_draft(const char *ref);
void chat_editor_reset(void);
void chat_editor_question(TEHandle te, Boolean begin);
void chat_editor_record(TEHandle te);
void chat_editor_switch(TEHandle te, const char *ref);
void chat_editor_rebind(const char *ref);
void chat_editor_bind(const char *ref);
Boolean chat_editor_undoable(void);
Boolean chat_editor_edit(TEHandle te, char command);
#endif
