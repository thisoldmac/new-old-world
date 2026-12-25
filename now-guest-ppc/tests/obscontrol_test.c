#include "commands.h"
#include "obscontrol.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    const char *token = "now-element-11111111-2222-4333-8444-555555555555";
    NowAxControl item;
    char out[kNowCommandResultCap];
    long used = 0;
    long before;
    int i;
    int compact = now_obs_compact_controls(
        "{\"args\":{\"controlFormat\":\"tuple-v1\"}}");

    assert(compact);
    assert(!now_obs_compact_controls(NULL));
    assert(!now_obs_compact_controls("{}"));
    assert(!now_obs_compact_controls("{\"controlFormat\":\"tuple-v2\"}"));
    memset(&item, 0, sizeof item);
    item.left = -4; item.top = 15; item.right = 89; item.bottom = 101;
    item.visible = 1; item.value = -1; item.min = -9; item.max = 20;
    assert(now_obs_append_control(out, sizeof out, &used, 1, compact,
                                  token, "A\\\"B", 2, &item));
    assert(strcmp(out, "[\"now-element-11111111-2222-4333-8444-555555555555\","
                       "\"A\\\"B\",2,true,false,-4,15,89,101,-1,-9,20]") == 0);
    used = 0;
    assert(now_obs_append_control(out, sizeof out, &used, 1, 0, token, "x", 0, &item));
    assert(strstr(out, "{\"ref\":") == out && strstr(out, "\"bounds\":{\"left\":-4"));

    /* Allow for the command, process and window headers in a dense window. */
    used = 512;
    for (i = 0; i < 24; ++i) {
        assert(now_obs_append_control(out, sizeof out, &used, i == 0,
                                      compact, token, "Key", (unsigned)i, &item));
    }
    before = used;
    assert(!now_obs_append_control(out, used + 110, &used, 0, compact,
                                   token, "overflow", 0, &item));
    assert(used == before && out[used] == '\0' && out[used - 1] == ']');
    return 0;
}
