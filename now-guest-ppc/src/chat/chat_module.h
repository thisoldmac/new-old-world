#ifndef NOW_CHAT_MODULE_H
#define NOW_CHAT_MODULE_H

#include "../workshop/workshop_module.h"

Boolean chat_edit_enabled(char key);
Boolean chat_edit(char key);
const WorkshopModuleOps *chat_module_ops(void);
const WorkshopModuleDefinition *chat_module_definition(void);

#endif /* NOW_CHAT_MODULE_H */
