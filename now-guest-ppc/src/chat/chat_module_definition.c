#include "chat_module.h"

#include <stddef.h>

const WorkshopModuleDefinition *chat_module_definition(void)
{
    static const WorkshopModuleDefinition definition = {
        kWorkshopChat,
        "chat",
        "Chat",
        "Conversations and coding sessions on your host Mac.",
        "Chat is not in this window yet.",
        "Ask Other Mac's model",
        141,
        kWorkshopModuleTierExperimental,
        NULL,
        0,
        false,
        kNowProductFeatureClassicPowerPC,
        chat_module_ops
    };

    return &definition;
}
