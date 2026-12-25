#include "chat_development.h"
#include "../development/development_toolchain_mac.h"
#include "prefs.h"
#include <stdio.h>
#include <string.h>

/* Measure on demand. The host cannot infer qualification from a project name. */
void chat_development_report(char *out, long cap)
{
    NowPrefs prefs;
    DevToolchain tools;
    now_prefs_load(&prefs);
    memset(&tools, 0, sizeof tools);
    if (!prefs.toolchain_dir || !prefs.toolchain_vref)
        snprintf(out, cap, "MPW not registered. Choose MPW Folder in Development.");
    else if (dev_toolchain_measure(prefs.toolchain_vref, prefs.toolchain_dir, &tools) != noErr)
        snprintf(out, cap, "MPW failed qualification. Check Development.");
    else
        snprintf(out, cap, "MPW qualified: %.48s %.24s", tools.id, tools.version);
}

/* Ordinary editable drafts. No implicit send, tool call or change of mode. */
void chat_development_draft(char action, char *out, long cap)
{
    const char *task = action == 't'
        ? "Build and test the Classic app. Check the project pin, tool access and existing edits first. "
          "Use the pinned MPW or Retro68 route. Report revision, diagnostics, tests and artifact identity. Do not deploy."
        : action == 'u'
        ? "Run the verified build from this conversation on this Mac. Check the connected target and existing processes. "
          "Stage under a fresh name, preserving the previous build. Verify both forks, creator and type against the artifact. "
          "Launch only that copy. Confirm a new matching process and capture its window. Report the path and rollback copy."
        : "Restore the previous verified app from this conversation on this Mac. Confirm its identity, target and both forks. "
          "Keep both copies. Launch the prior copy only if safe and verify its process and window.";
    snprintf(out, cap, "%s\rStop and ask if the project, product or target is ambiguous.", task);
}
