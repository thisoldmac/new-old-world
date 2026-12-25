#include "web_module.h"

#include <stdio.h>
#include <string.h>

#include "control_kind.h"
#include "prefs.h"
#include "nowlog.h"
#include "pump.h"
#include "web_model.h"
#include "web_port_dialog.h"
#include "web_proxy_ot.h"

enum {
    kMargin = 16,
    kLineHeight = 17
};

typedef struct {
    Rect group;
    Rect endpoint;
    Rect port_button;
    Rect enabled;
    Rect direct_note;
    Rect relay_note;
} WebRects;

static WindowRef g_owner;
static Boolean g_visible;
static WebRects g_r;
static ControlRef g_group;
static ControlRef g_port;
static ControlRef g_enabled;
static char g_status[128];

static void compute_rects(const Rect *body)
{
    short left = (short)(body->left + kMargin);
    short right = (short)(body->right - kMargin);
    short top = (short)(body->top + kMargin);
    short inner = (short)(left + 16);

    SetRect(&g_r.group, left, top, right, (short)(top + 153));
    SetRect(&g_r.endpoint, inner, (short)(top + 25),
            (short)(right - 130), (short)(top + 25 + kLineHeight));
    SetRect(&g_r.port_button, (short)(right - 118), (short)(top + 21),
            (short)(right - 12), (short)(top + 41));
    SetRect(&g_r.enabled, inner, (short)(top + 50),
            (short)(right - 12), (short)(top + 68));
    SetRect(&g_r.direct_note, inner, (short)(top + 81),
            (short)(right - 12), (short)(top + 81 + kLineHeight));
    SetRect(&g_r.relay_note, inner, (short)(top + 105),
            (short)(right - 12), (short)(top + 135));
}

static void show_control(ControlRef control, Boolean visible)
{
    if (control == NULL) return;
    if (visible) ShowControl(control); else HideControl(control);
}

static void move_control(ControlRef control, const Rect *r)
{
    if (control == NULL) return;
    MoveControl(control, r->left, r->top);
    SizeControl(control, (SInt16)(r->right - r->left),
                (SInt16)(r->bottom - r->top));
}

static void invalidate_words(void)
{
    if (g_owner != NULL) InvalWindowRect(g_owner, &g_r.group);
}

static OSErr web_create(WindowRef owner, const Rect *body)
{
    Str255 text;
    NowPrefs prefs;
    g_owner = owner;
    g_status[0] = '\0';
    compute_rects(body);
    CopyCStringToPascal("Browser Proxy", text);
    g_group = now_control_new(owner, &g_r.group, text, false, 0, 0, 0,
                              kControlGroupBoxTextTitleProc, 0);
    CopyCStringToPascal("Change Port\xC9", text);
    g_port = now_control_new(owner, &g_r.port_button, text, false, 0, 0, 1,
                             pushButProc, 0);
    now_prefs_load(&prefs);
    CopyCStringToPascal("Enable browser proxy", text);
    g_enabled = now_control_new(owner, &g_r.enabled, text, false,
                                prefs.web_proxy_enabled, 0, 1, checkBoxProc, 0);
    if (!g_group || !g_port || !g_enabled) return memFullErr;
    return noErr;
}

static void web_dispose(void)
{
    g_owner = NULL;
    g_group = g_port = g_enabled = NULL;
}

static void web_show(Boolean visible)
{
    g_visible = visible;
    show_control(g_group, visible);
    show_control(g_port, visible);
    show_control(g_enabled, visible);
}

static void web_layout(const Rect *body)
{
    compute_rects(body);
    move_control(g_group, &g_r.group);
    move_control(g_port, &g_r.port_button);
    move_control(g_enabled, &g_r.enabled);
}

/* One line of the page, drawn or described. A NULL writer means "draw";
   a writer means "describe". Both faces walk the same code so the
   observation plane cannot drift away from the pixels - the drift is
   what made sixteen pages look empty to the host. */
static void web_line(const WorkshopSceneWriter *writer, const Rect *r,
                     const char *line, TruncCode trunc)
{
    Str255 text;

    if (writer != NULL) {
        workshop_scene_add(writer, kWorkshopSceneStaticText, line, r, true);
        return;
    }
    MoveTo(r->left, (short)(r->top + 12));
    CopyCStringToPascal(line, text);
    TruncString((short)(r->right - r->left), text, trunc);
    DrawString(text);
}

static void web_content(const WorkshopSceneWriter *writer)
{
    NowPrefs prefs;
    char line[220];
    char value[180];

    /* The address Open Transport granted, when there is one. The page used
       to print "127.0.0.1:<preference>" whether or not anything was
       listening there, which is the same class of claim as the status line
       that said "Listening" while every request was being refused. */
    now_web_proxy_endpoint(value, sizeof value);
    if (value[0] != '\0') {
        snprintf(line, sizeof line, "HTTP proxy: %s", value);
    } else {
        now_prefs_load(&prefs);
        now_web_endpoint("127.0.0.1", prefs.web_proxy_port, value,
                         sizeof value);
        snprintf(line, sizeof line, "HTTP proxy: %s (not listening)", value);
    }
    web_line(writer, &g_r.endpoint, line, truncEnd);
    web_line(writer, &g_r.direct_note,
             "Set the browser's HTTP proxy to this loopback address. It is not exposed on the LAN.",
             truncEnd);
    web_line(writer, &g_r.relay_note,
             "Pages travel over New Old World's existing connection. Choose browser and page compatibility on this Mac.",
             truncEnd);
}

static void web_draw(void)
{
    if (g_owner == NULL || !g_visible) return;
    SetPortWindowPort(g_owner);
    UseThemeFont(kThemeSmallSystemFont, smSystemScript);
    web_content(NULL);
}

static void web_describe_scene(const WorkshopSceneWriter *writer)
{
    web_content(writer);
}

static Boolean web_click(const EventRecord *event, Point local)
{
    ControlRef control = NULL;
    (void)event;
    if (!g_visible || FindControl(local, g_owner, &control) == 0) return false;
    if (control == g_port || control == g_enabled) {
        NowPrefs prefs;
        if (!TrackControl(control, local, now_pump_action())) return true;
        now_prefs_load(&prefs);
        if (control == g_port) {
            unsigned short port = prefs.web_proxy_port;
            if (!now_web_edit_port(&port)) return true;
            now_prefs_load(&prefs);
            prefs.web_proxy_port = port;
        } else {
            prefs.web_proxy_enabled = !prefs.web_proxy_enabled;
        }
        if (now_prefs_save(&prefs) != noErr) {
            strcpy(g_status, "Could not save the proxy settings.");
        } else {
            SetControlValue(g_enabled, prefs.web_proxy_enabled);
            g_status[0] = '\0';
            if (prefs.web_proxy_enabled) {
                char reason[96];
                if (now_web_proxy_start(prefs.web_proxy_port, reason, sizeof reason))
                    now_log(kLogWarn, "web", "%s", reason);
            } else {
                now_web_proxy_stop();
            }
        }
        invalidate_words();
        return true;
    }
    return false;
}

static void web_activate(Boolean active)
{
    if (g_port == NULL) return;
    if (active) ActivateControl(g_port); else DeactivateControl(g_port);
    if (active) ActivateControl(g_enabled); else DeactivateControl(g_enabled);
}

static void web_status(char *out, long cap)
{
    /* Room for the listener line plus a refusal and the host's last word;
       the proxy composes them and this only chooses which voice wins. */
    char live[288];
    const char *text;
    now_web_proxy_status(live, sizeof live);
    text = g_status[0] ? g_status : live;
    if (cap <= 0) return;
    strncpy(out, text, (size_t)cap - 1);
    out[cap - 1] = '\0';
}

static const WorkshopModuleOps k_ops = {
    web_create, web_dispose, web_show, web_layout, web_draw, web_click,
    NULL, web_activate, NULL, web_status, web_describe_scene,
    /* copy_text: two sentences and a port, all visible at once. */
    NULL,
    NULL,   /* header */
    NULL    /* subtract_opaque */
};

const WorkshopModuleOps *web_module_ops(void) { return &k_ops; }
