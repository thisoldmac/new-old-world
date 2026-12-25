#ifndef NOW_OBSCONTROL_H
#define NOW_OBSCONTROL_H

#include "axwalk.h"

int now_obs_compact_controls(const char *request);
int now_obs_append_control(char *out, long cap, long *used, int first,
                           int compact, const char *token, const char *escaped_title,
                           unsigned int occurrence, const NowAxControl *item);
#endif
