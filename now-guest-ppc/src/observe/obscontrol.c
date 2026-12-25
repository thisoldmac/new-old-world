#include "obscontrol.h"
#include "json.h"

#include <stdio.h>
#include <string.h>

int now_obs_compact_controls(const char *request)
{
    char format[16];
    return now_json_find_string(request, "controlFormat", format, sizeof format)
        && strcmp(format, "tuple-v1") == 0;
}

int now_obs_append_control(char *out, long cap, long *used, int first,
                           int compact, const char *token, const char *escaped_title,
                           unsigned int occurrence, const NowAxControl *item)
{
    static const char object[] =
        "%s{\"ref\":\"%s\",\"title\":\"%s\","
        "\"occurrence\":%u,\"visible\":%s,\"enabled\":%s,"
        "\"bounds\":{\"left\":%d,\"top\":%d,\"right\":%d,"
        "\"bottom\":%d},\"value\":%d,\"min\":%d,\"max\":%d}";
    static const char tuple[] =
        "%s[\"%s\",\"%s\",%u,%s,%s,%d,%d,%d,%d,%d,%d,%d]";
    /* Keep the array closures, count, truncation flag and live count
       writable even if a long title exhausts this control's budget. */
    long room = cap - *used - 96;
    int n;

    if (room <= 0) return 0;
    n = snprintf(out + *used, (size_t)room, compact ? tuple : object,
                 first ? "" : ",", token, escaped_title, occurrence,
                 item->visible ? "true" : "false",
                 item->enabled ? "true" : "false",
                 (int)item->left, (int)item->top, (int)item->right,
                 (int)item->bottom, (int)item->value, (int)item->min,
                 (int)item->max);
    if (n < 0 || n >= room) {
        out[*used] = '\0';
        return 0;
    }
    *used += n;
    return 1;
}
