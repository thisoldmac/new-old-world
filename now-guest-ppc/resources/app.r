#include "Types.r"
#include "Processes.r"
#include "Dialogs.r"
#include "Finder.r"

type 'NOWo' as 'STR ';
resource 'NOWo' (0, purgeable) {
    "New Old World"
};

/* The Finder decides whether an application may be DROPPED ON by reading
   its FREFs, so a second one - local id 1, file type '****', "any
   document" - is what turns NOW's icon into a target. It arrives in the
   same change as main.c's kAEOpenDocuments handler on purpose: an FREF
   without a handler is an icon that accepts a drop and then does nothing
   with it, which is the more expensive half of the two to diagnose.
 *
   The local ids in the two lists below are how a BNDL pairs an FREF with
   an icon family: FREF local 0 -> 'ICN#' local 0 -> ICN# 128 (the
   application's own icon), FREF local 1 -> 'ICN#' local 1 -> ICN# 200.
   200 rather than 129 because 129 and up are already the Workshop
   sidebar's ics# resources - an ICN# 129 declared here would join the
   Screenshots camera into one icon family, and the Finder would show
   every dropped document as a camera. */
resource 'BNDL' (128) {
    'NOWo', 0,
    {
        'ICN#', { 0, 128, 1, 200 },
        'FREF', { 0, 128, 1, 129 }
    }
};

resource 'FREF' (128) {
    'APPL', 0, ""
};

resource 'FREF' (129) {
    '****', 1, ""
};

/* The drop-target document icon: a page with its corner turned, and a
   downward arrow through it - "this goes to the other Mac". One-pixel
   1-bit art at both sizes, drawn at each size rather than decimated,
   with solid-silhouette masks (the same rules the sidebar icons above
   follow). It is a plain 'ICN#'/'ics#' pair with no colour siblings:
   the Finder synthesises the colour depths from the 1-bit family, and a
   badly hand-authored icl8 looks worse than a synthesised one. */
resource 'ICN#' (200) {
    {
        $"00000000 00000000 03FFF000 02001800"
        $"02001400 02001200 02001100 02001080"
        $"02001FC0 02000040 02000040 02000040"
        $"0203C040 0203C040 0203C040 0203C040"
        $"0203C040 0203C040 0203C040 021FF840"
        $"020FF040 0207E040 0203C040 02018040"
        $"02000040 02000040 02000040 02000040"
        $"02000040 03FFFFC0 00000000 00000000",
        $"00000000 00000000 03FFF000 03FFF800"
        $"03FFFC00 03FFFE00 03FFFF00 03FFFF80"
        $"03FFFFC0 03FFFFC0 03FFFFC0 03FFFFC0"
        $"03FFFFC0 03FFFFC0 03FFFFC0 03FFFFC0"
        $"03FFFFC0 03FFFFC0 03FFFFC0 03FFFFC0"
        $"03FFFFC0 03FFFFC0 03FFFFC0 03FFFFC0"
        $"03FFFFC0 03FFFFC0 03FFFFC0 03FFFFC0"
        $"03FFFFC0 03FFFFC0 00000000 00000000"
    }
};

resource 'ics#' (200) {
    {
        $"0000 1FC0 1060 1050 1078 1008 1188 1188"
        $"1188 1188 17E8 13C8 1188 1008 1FF8 0000",
        $"0000 1FC0 1FE0 1FF0 1FF8 1FF8 1FF8 1FF8"
        $"1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 0000"
    }
};

/* Finder's Get Info version, and what a version-checking installer or
   deploy script reads. It was absent, so the Finder showed this app with
   no version at all - and "is the machine running the build I just sent?"
   had only the in-app build stamp to answer it. Kept in step with
   NOW_PRODUCT_VERSION and lifecycle in contract/product_version.h; BCD
   0x00,0x20 is major 0, minor 2, bugfix 0. Pre-alpha maps to the
   NumVersion development stage and carries its positive sequence. */
resource 'vers' (1) {
    0x00, 0x20,
    development, 0x01,
    verUS,
    "0.2.0-prealpha.1",
    "0.2.0-prealpha.1, New Old World"
};

/* The application icon family — 'ICN#', 'ics#' and their four colour
   siblings — lives in assets/icons/classic/now-icons.r, which this target
   Rez'es alongside this file. It used to be two hand-written 1-bit
   resources here: a one-pixel frame, drawn at 32 and again at 16 so the
   small size would not be a decimated copy of the large one.

   They are gone rather than kept as a fallback, because Rez'ing two
   definitions of 'ICN#' (128) is a duplicate-resource error, not a
   precedence rule. The BNDL above still points at { 'ICN#', 128 } and
   still resolves — the family simply arrives from the other file now, and
   with four more depths than a hand-written one could carry.

   The ics# resources BELOW this comment are a different thing entirely:
   the Workshop's own module icons at 129 and up. They stay. */

/* The Workshop sidebar's module icons, 16x16 1-bit with solid-silhouette
   masks, same rules as ics#(128): drawn at their real size, one-pixel
   art, mask is what the system fills for a selected state.
   129 camera (Screenshots), 130 folder (Files), 131 terminal (Console),
   132 globe (Connection), 133 row list (Processes), 134 chip (Hardware),
   135 lined page (Logs), 136 boxed app tiles (Software), 137 key (MCP),
   138 gauge (Diagnostics), 139 linked nodes (Networking),
   140 cloud (iCloud), 141 speech bubble (Chat),
   142 sliders (Preferences), 143 mirror, 144 development, 145 web. */
resource 'ics#' (129) {
    {
        $"0000 0000 0780 7FFE 4002 43C2 4422 4812"
        $"4812 4422 43C2 4002 7FFE 0000 0000 0000",
        $"0000 0000 0780 7FFE 7FFE 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 7FFE 7FFE 7FFE 0000 0000 0000"
    }
};

resource 'ics#' (130) {
    {
        $"0000 0000 0000 3E00 7FFE 4002 4002 4002"
        $"4002 4002 4002 4002 7FFE 0000 0000 0000",
        $"0000 0000 0000 3E00 7FFE 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 7FFE 7FFE 7FFE 0000 0000 0000"
    }
};

resource 'ics#' (131) {
    {
        $"0000 0000 7FFE 4002 4802 4402 4202 4402"
        $"4802 4002 40F2 4002 7FFE 0000 0000 0000",
        $"0000 0000 7FFE 7FFE 7FFE 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 7FFE 7FFE 7FFE 0000 0000 0000"
    }
};

resource 'ics#' (132) {
    {
        $"0000 0000 07E0 1998 2184 4182 4182 7FFE"
        $"4182 4182 2184 1998 07E0 0000 0000 0000",
        $"0000 0000 07E0 1FF8 3FFC 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 3FFC 1FF8 07E0 0000 0000 0000"
    }
};

/* 133: a framed list of rows - the process list (Processes). */
resource 'ics#' (133) {
    {
        $"0000 7FFE 4002 5FFA 4002 5FFA 4002 5FFA"
        $"4002 5FFA 4002 5FFA 4002 7FFE 0000 0000",
        $"0000 7FFE 7FFE 7FFE 7FFE 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 7FFE 7FFE 7FFE 7FFE 0000 0000"
    }
};

/* 134 chip (Hardware): a die with pins on all four sides. */
resource 'ics#' (134) {
    {
        $"0000 0490 0490 1FF8 1008 700E 1008 1188"
        $"718E 1188 1008 700E 1FF8 0490 0490 0000",
        $"0000 0490 0490 1FF8 1FF8 7FFE 1FF8 1FF8"
        $"7FFE 1FF8 1FF8 7FFE 1FF8 0490 0490 0000"
    }
};

/* 135 lined page (Logs): a document outline with text lines of varying
   length inside - distinct from 133's full-width table. */
resource 'ics#' (135) {
    {
        $"0000 1FF8 1008 1008 17E8 1008 17C8 1008"
        $"17E8 1008 1788 1008 1008 1FF8 0000 0000",
        $"0000 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8"
        $"1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 0000 0000"
    }
};

/* 136 boxed app tiles (Software): a container holding three rows of two
   application squares - "what is installed" - distinct from 133's table,
   134's chip, and 135's lined document. */
resource 'ics#' (136) {
    {
        $"0000 1FF8 1008 1668 1668 1008 1668 1668"
        $"1008 1668 1668 1008 1FF8 0000 0000 0000",
        $"0000 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8"
        $"1FF8 1FF8 1FF8 1FF8 1FF8 0000 0000 0000"
    }
};

/* 137 key (MCP): a ring on the left with a toothed shaft running right -
   permission, which is the only thing this page decides. Distinct from
   132's globe, which is about reaching the other Mac rather than about
   who may reach this one. */
resource 'ics#' (137) {
    {
        $"0000 0000 0000 0000 3800 4400 47FC 4448"
        $"3848 0000 0000 0000 0000 0000 0000 0000",
        $"0000 0000 0000 0000 7C00 7C00 7FFC 7FFC"
        $"7FFC 0000 0000 0000 0000 0000 0000 0000"
    }
};

/* 138 gauge (Diagnostics): a framed dial with a needle - measurement,
   distinct from 134's chip (what this Mac IS) and 133's table. */
resource 'ics#' (138) {
    {
        $"0000 0000 0000 7FFE 4002 4022 4042 4082"
        $"4102 4202 4382 4002 7FFE 0000 0000 0000",
        $"0000 0000 0000 7FFE 7FFE 7FFE 7FFE 7FFE"
        $"7FFE 7FFE 7FFE 7FFE 7FFE 0000 0000 0000"
    }
};

/* 139: Networking. A globe - circle with a meridian and two parallels,
   which reads at 16x16 where a plug or a cable does not. */
resource 'ics#' (139) {
    {
        $"0000 07E0 1818 2424 4426 4A22 9241 9241"
        $"9241 4A22 4426 2424 1818 07E0 0000 0000",
        $"0000 07E0 1FF8 3FFC 7FFE 7FFE FFFF FFFF"
        $"FFFF 7FFE 7FFE 3FFC 1FF8 07E0 0000 0000"
    }
};

resource 'ics#' (140) {
    {
        $"0000 0000 0000 03C0 0C30 1008 2004 4002"
        $"8001 8001 8001 4002 3FFC 0000 0000 0000",
        $"0000 0000 0000 03C0 0FF0 1FF8 3FFC 7FFE"
        $"FFFF FFFF FFFF 7FFE 3FFC 0000 0000 0000"
    }
};

/* Chat: a speech balloon, tail toward the sidebar text. */
resource 'ics#' (141) {
    {
        $"0000 0000 0FF8 1004 2002 2492 2002 1004"
        $"0FF8 00E0 00C0 0080 0000 0000 0000 0000",
        $"0000 0000 0FF8 1FFC 3FFE 3FFE 3FFE 1FFC"
        $"0FF8 00E0 00C0 0080 0000 0000 0000 0000"
    }
};

/* 142 sliders (Preferences). Three tracks with their knobs at different
   settings - the era's own icon for "settings", and legible at 16 in one
   bit, which a gear is not. Mask equals the art here rather than filling
   a silhouette: this is line art with deliberate gaps, and a solid mask
   would punch a white block out of the selection band. */
resource 'ics#' (142) {
    {
        $"0000 0000 0E00 3FFC 0E00 0000 0070 3FFC"
        $"0070 0000 0700 3FFC 0700 0000 0000 0000",
        $"0000 0000 0E00 3FFC 0E00 0000 0070 3FFC"
        $"0070 0000 0700 3FFC 0700 0000 0000 0000"
    }
};

/* 143: Mirror. A framed pane with a diagonal highlight across it - the
   glancing reflection a mirror or a screen shows, and the one shape at
   this size that is not already 138's dial, 135's document or 136's
   tiles. 141 and 142 went to Chat and Preferences in the same merge
   window, so Mirror moved up rather than fight for its old slot. */
resource 'ics#' (143) {
    {
        $"0000 0000 3FFC 200C 2014 2024 2044 2084"
        $"2104 2204 2404 2804 3004 3FFC 0000 0000",
        $"0000 0000 3FFC 3FFC 3FFC 3FFC 3FFC 3FFC"
        $"3FFC 3FFC 3FFC 3FFC 3FFC 3FFC 0000 0000"
    }
};

/* 144: Development. A compact hammer over a project sheet. */
resource 'ics#' (144) {
    {
        $"0000 1800 3C00 1C00 0E00 0700 0380 01C0"
        $"00E0 0070 0038 001C 001E 003F 0000 0000",
        $"0000 3C00 7E00 3E00 1F00 0F80 07C0 03E0"
        $"01F0 00F8 007C 003E 003F 007F 0000 0000"
    }
};

/* 145: Web. A small document with a globe meridian; deliberately distinct
   from Connection's globe, because this row names pages rather than a link. */
resource 'ics#' (145) {
    {
        $"0000 1FF8 1008 13C8 1428 1818 1428 13C8"
        $"1008 1FF8 0070 01FC 03FE 01FC 0070 0000",
        $"0000 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8 1FF8"
        $"1FF8 1FF8 0070 01FC 03FE 01FC 0070 0000"
    }
};

resource 'SIZE' (-1) {
    reserved,
    acceptSuspendResumeEvents,
    reserved,
    canBackground,
    /* Must be doesActivateOnFGSwitch: with needsActivateOnFGSwitch set,
       CarbonLib refuses to start the process on OS 9 ("could not start
       up"). Carbon apps handle their own activation. */
    doesActivateOnFGSwitch,
    backgroundAndForeground,
    dontGetFrontClicks,
    ignoreChildDiedEvents,
    is32BitCompatible,
    isHighLevelEventAware,
    onlyLocalHLEvents,
    notStationeryAware,
    dontUseTextEditServices,
    reserved,
    reserved,
    reserved,
    6 * 1024 * 1024,
    3 * 1024 * 1024
};

resource 'ALRT' (200) {
    {100, 100, 210, 480},
    200,
    {
        OK, visible, silent;
        OK, visible, silent;
        OK, visible, silent;
        OK, visible, silent
    },
    centerMainScreen
};

resource 'DITL' (200) {
    {
        /* 1 */ {76, 290, 96, 358}, Button { enabled, "OK" };
        /* 2 */ {14, 20, 66, 358}, StaticText { disabled, "^0" };
    }
};

/* The Connection page's address/port editor. A movable-modal DIALOG
   because the Dialog Manager's edit-text items take clicks and keys
   where an Appearance edit-text control does not in this app (see
   conn_edit_dialog.c). Item numbers match the enum there. */
resource 'DLOG' (301) {
    {120, 140, 300, 500},
    movableDBoxProc,
    invisible,
    noGoAway,
    0,
    301,
    "Connection",
    centerMainScreen
};

resource 'DITL' (301) {
    {
        /* 1 Save    */ {144, 274, 164, 344}, Button { enabled, "Save" };
        /* 2 Cancel  */ {144, 190, 164, 260}, Button { enabled, "Cancel" };
        /* 3 addr    */ {22, 96, 38, 344}, EditText { enabled, "" };
        /* 4 port    */ {50, 96, 66, 176}, EditText { enabled, "" };
        /* 5 status  */ {82, 20, 130, 344}, StaticText { disabled, "" };
        /* 6 */ {22, 20, 38, 90}, StaticText { disabled, "Address:" };
        /* 7 */ {50, 20, 66, 90}, StaticText { disabled, "Port:" };
    }
};

/* The Web page's numeric port editor. Like Connection's editor above, this
   is a real Dialog Manager edit item and its modal loop pumps the wire. */
resource 'DLOG' (302) {
    {140, 170, 280, 470}, movableDBoxProc, invisible, noGoAway,
    0, 302, "Web Proxy Port", centerMainScreen
};

resource 'DITL' (302) {
    {
        /* 1 Save   */ {104, 214, 124, 284}, Button { enabled, "Save" };
        /* 2 Cancel */ {104, 130, 124, 200}, Button { enabled, "Cancel" };
        /* 3 Port   */ {26, 76, 42, 180}, EditText { enabled, "" };
        /* 4 status */ {58, 16, 92, 284}, StaticText { disabled, "" };
        /* 5 label  */ {26, 16, 42, 70}, StaticText { disabled, "Port:" };
    }
};

/* The Chat page's New Project editor: a name and where the project is
   authoritative. Same Dialog Manager idiom as 301/302 - the modal loop
   pumps the wire. */
resource 'DLOG' (304) {
    {140, 150, 226, 494}, movableDBoxProc, invisible, noGoAway,
    0, 304, "Rename Thread", centerMainScreen
};
resource 'DITL' (304) {
    {
        {50, 250, 70, 328}, Button { enabled, "Rename" };
        {50, 164, 70, 238}, Button { enabled, "Cancel" };
        {16, 16, 34, 328}, EditText { enabled, "" }
    }
};

resource 'DLOG' (303) {
    {140, 150, 316, 470}, movableDBoxProc, invisible, noGoAway,
    0, 303, "New Project", centerMainScreen
};

resource 'DITL' (303) {
    {
        /* 1 Create */ {140, 234, 160, 304}, Button { enabled, "Create" };
        /* 2 Cancel */ {140, 150, 160, 220}, Button { enabled, "Cancel" };
        /* 3 name   */ {20, 76, 36, 304}, EditText { enabled, "" };
        /* 4 here   */ {48, 16, 64, 304},
            RadioButton { enabled, "On this Mac, built here with MPW" };
        /* 5 there  */ {70, 16, 86, 304},
            RadioButton { enabled, "On Other Mac, built there and sent here" };
        /* 6 status */ {94, 16, 132, 304}, StaticText { disabled, "" };
        /* 7 label  */ {20, 16, 36, 70}, StaticText { disabled, "Name:" };
    }
};



/* The Apple menu. Item 1 is the About box; item 2 is a separator, below
   which AppendResMenu('DRVR') lists whatever the Apple Menu Items folder
   holds - the standard OS 9 idiom, unchanged under CarbonLib. The title
   is the `apple` keyword, which Rez encodes as the Apple-glyph character
   the Menu Manager expects in slot zero. */
resource 'MENU' (128) {
    128, textMenuProc, allEnabled, enabled, apple,
    {
        "About New Old World\xC9", noIcon, noKey, noMark, plain;
        "-", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (130) {
    130, textMenuProc, allEnabled, enabled, "Depth",
    {
        "1-bit", noIcon, noKey, noMark, plain;
        "2-bit", noIcon, noKey, noMark, plain;
        "4-bit", noIcon, noKey, noMark, plain;
        "8-bit", noIcon, noKey, noMark, plain;
        "16-bit", noIcon, noKey, noMark, plain;
        "32-bit", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (131) {
    131, textMenuProc, allEnabled, enabled, "Chunk",
    {
        "1 K", noIcon, noKey, noMark, plain;
        "2 K", noIcon, noKey, noMark, plain;
        "4 K", noIcon, noKey, noMark, plain;
        "8 K", noIcon, noKey, noMark, plain;
        "16 K", noIcon, noKey, noMark, plain;
        "32 K", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (132) {
    132, textMenuProc, allEnabled, enabled, "Pacing",
    {
        "None", noIcon, noKey, noMark, plain;
        "2 ms", noIcon, noKey, noMark, plain;
        "5 ms", noIcon, noKey, noMark, plain;
        "10 ms", noIcon, noKey, noMark, plain;
        "20 ms", noIcon, noKey, noMark, plain
    }
};

/* The Software page's domain pop-up. Item order is load-bearing:
   software_module.c maps items 1-5 to the domain keys in k_domains_ui. */
resource 'MENU' (134) {
    134, textMenuProc, allEnabled, enabled, "Show",
    {
        "Applications", noIcon, noKey, noMark, plain;
        "Extensions", noIcon, noKey, noMark, plain;
        "Control Panels", noIcon, noKey, noMark, plain;
        "Startup Items", noIcon, noKey, noMark, plain;
        "Apple Menu Items", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (135) {
    135, textMenuProc, allEnabled, enabled, "iCloud",
    {
        "(none)", noIcon, noKey, noMark, plain
    }
};

/* The Photos view's download-size pop-up. Item order is load-bearing:
   cloud_model.c's cloud_size_token maps items 1-4 to the contract's
   four size tokens (original / long1600 / long1024 / long640), largest
   first, and cloud_photos_view.c's k_size_stops maps the same items to
   the longest edge each one asks for.
   There is NO "host default" item any more: an item that cannot say on
   screen what it will deliver is not an answer to "at what size?", so
   the host's own setting arrives as data (cloud.report defaultSize)
   and is preselected instead.
   Each longN stop names the LONGEST edge, which is why the wording
   below says "long side" rather than a box: a 640x480 BOX gave a
   portrait photo the short edge's number. The text is the FALLBACK
   wording only — rebuild_size_menu rewrites every item via
   SetMenuItemText to the selected photo's exact result ("480 x 640")
   whenever the entry states its width/height, and restores this
   literal wording on no selection or when it does not. */
resource 'MENU' (136) {
    136, textMenuProc, allEnabled, enabled, "Size",
    {
        "Original", noIcon, noKey, noMark, plain;
        "Long side 1600", noIcon, noKey, noMark, plain;
        "Long side 1024", noIcon, noKey, noMark, plain;
        "Long side 640", noIcon, noKey, noMark, plain
    }
};

/* The Chat page's model pop-up: a placeholder the catalog rewrites. */
resource 'MENU' (137) {
    137, textMenuProc, allEnabled, enabled, "Models",
    {
        "(ask Other Mac)", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (147) {
    147, textMenuProc, allEnabled, enabled, "Harness",
    {
        "Codex", noIcon, noKey, noMark, plain;
        "NOW Chat", noIcon, noKey, noMark, plain;
        "Claude", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (149) {
    149, textMenuProc, allEnabled, enabled, "Answers",
    { "Choose...", noIcon, noKey, noMark, plain }
};

resource 'MENU' (148) {
    148, textMenuProc, allEnabled, enabled, "New Chat Project",
    {
        "No project", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (146) {
    146, textMenuProc, allEnabled, enabled, "Reasoning",
    { "Default", noIcon, noKey, noMark, plain }
};

/* The Chat page's provider pop-up, rewritten the same way. */
resource 'MENU' (138) {
    138, textMenuProc, allEnabled, enabled, "Providers",
    {
        "(none)", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (139) {
    139, textMenuProc, allEnabled, enabled, "Browser",
    {
        "Classilla", noIcon, noKey, noMark, plain;
        "MacWeb", noIcon, noKey, noMark, plain;
        "Generic 68K", noIcon, noKey, noMark, plain
    }
};

resource 'MENU' (140) {
    140, textMenuProc, allEnabled, enabled, "View",
    {
        "Compatible Page", noIcon, noKey, noMark, plain;
        "Reader", noIcon, noKey, noMark, plain;
        "AI Layout", noIcon, noKey, noMark, plain
    }
};

/* The Chat page's mode pop-up. Item order is load-bearing: chat_module.c
   maps items 1-3 to chat/plan/build, and the host reads an absent or
   unrecognised mode as chat - the tier that changes nothing. */
resource 'MENU' (143) {
    143, textMenuProc, allEnabled, enabled, "Mode",
    {
        "Chat", noIcon, noKey, noMark, plain;
        "Plan", noIcon, noKey, noMark, plain;
        "Build", noIcon, noKey, noMark, plain
    }
};

/* The Chat page's project pop-up, rewritten from the host's roster the
   way the model pop-up is. Item 1 is always "No project". */
resource 'MENU' (144) {
    144, textMenuProc, allEnabled, enabled, "Project",
    {
        "No project", noIcon, noKey, noMark, plain
    }
};

/* The Chat page's skills pop-up, rewritten from the host's skill
   roster. Item 1 is the label; choosing a row types its /command into
   the prompt. */
resource 'MENU' (145) {
    145, textMenuProc, allEnabled, enabled, "Skills",
    {
        "Skills", noIcon, noKey, noMark, plain
    }
};

/* The Connection page's Retry pop-up. Item order is load-bearing:
   conn_fields.c maps items 1-4 to 0/2/5/10 seconds. */
resource 'MENU' (133) {
    133, textMenuProc, allEnabled, enabled, "Retry",
    {
        "Automatic backoff", noIcon, noKey, noMark, plain;
        "2 seconds", noIcon, noKey, noMark, plain;
        "5 seconds", noIcon, noKey, noMark, plain;
        "10 seconds", noIcon, noKey, noMark, plain
    }
};
