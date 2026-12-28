#ifndef NOW_CHAT_MODEL_H
#define NOW_CHAT_MODEL_H

/* The Chat page's store and parsers: catalog rows, streamed answer
   text wrapped as it arrives, and the reply-frame readers. Toolbox-free
   on purpose - the parsing half of a module is the half worth testing
   with the host cc (cloud_model.h is the pattern), so nothing here may
   include Carbon.

   Text arrives ALREADY MacRoman-expressible: the host converts before
   sending (contract, hostServesChat). Nothing here transcodes. */

#if TARGET_API_MAC_CARBON
#include <MacTypes.h>
#else
typedef unsigned char Boolean;
#endif

enum {
    kChatMaxProviders = 8,            /* the providers answer's maxItems */
    kChatPageRows = 16,               /* one models page, the frame bound */
    kChatMaxModels = 64,              /* accumulated across pages */
    kChatRefMax = 8,                  /* ChatSend.ref maxLength */
    kChatMaxLines = 600,              /* transcript ring */
    kChatCols = 96,                   /* stored bytes per line */
    kChatWrapCols = 88,               /* wrap width for streamed text */
    kChatPromptMax = 2048            /* ChatSend.prompt, before JSON encoding */
};

/* Buffers hold the contract's maxLength PLUS the terminator - a
   48-byte model name in a char[48] lost its last byte on metal
   (2026-08-02), which is the whole reason sends now carry a bounded
   REF instead of a name. */
typedef struct {
    char provider[25];                /* selector, sent back verbatim */
    char label[32];                   /* MacRoman, drawn in the popup */
    char state[16];                   /* serving | off | no-access | ... */
    char detail[96];                  /* MacRoman, display only */
    /* full | workspace | none - how far a turn with this provider
       reaches. ABSENT reads as "full": an older host that never heard
       of the field serves providers that all have tools, and greying
       the mode popup out on silence would take away something that
       works. */
    char tools[12];
} ChatProviderRow;

typedef struct {
    char ref[kChatRefMax + 1];        /* host-minted; never displayed */
    char label[32];                   /* the model's name for humans */
    char detail[96];
    char efforts[96];
    char effort[16];
    int selected, desktop;
} ChatModelRow;

int chat_efforts(const ChatModelRow *model, char levels[][16], int cap);

/* The sessions half. A roster row is metadata ONLY - the contract
   forbids transcript text here, and a buffer that could hold some
   would be an invitation to send it. */
enum {
    kChatRosterRows = 12,             /* the roster answer's maxItems */
    kChatHistoryRows = 24,            /* one history page's maxItems */
    kChatMaxChats = 224,               /* accumulated across pages */
    kChatMaxProjects = 512,
    kChatMaxSkills = 12               /* the skillroster's maxItems */
};

typedef struct {
    char ref[kChatRefMax + 1];        /* host-minted; never displayed */
    char label[32];                   /* the chat's title, MacRoman */
    char origin[8];                   /* "guest" | "host" - where typed */
    char project[kChatRefMax + 1];    /* empty when the chat is loose */
    char detail[48];                  /* "3 turns - 18 Aug", display only */
    char role[10], parent[9], draft[9], activity[10], title[81];
    Boolean expanded;
    int pinned;
    Boolean current;                  /* the conversation this link is on */
} ChatRosterRow;

typedef struct {
    char ref[kChatRefMax + 1];
    char label[32];
    char draft[kChatRefMax + 1];
    char home[8];                     /* "host" | "guest" | empty */
    Boolean current;
} ChatProjectRow;

/* One loadable skill. The command IS the payload: choosing a row types
   its command into the prompt, so there is no ref and no second
   loading path to drift from the slash the host already serves. */
typedef struct {
    char command[41];                 /* "/name", the contract's cap */
    char detail[64];                  /* display-only sentence, truncated */
} ChatSkillRow;

/* One transcript row as it arrives. `kind` is kChatLine* below: who
   said it is a DRAWING fact, and the page right-aligns a person's
   lines whether they were typed a second or a year ago. */
enum { kStepTool, kStepRead, kStepSearch, kStepRun, kStepEdit, kStepPlan, kStepElapsed };
typedef struct {
    char call[17];
    unsigned char action;
} ChatStepInfo;

typedef struct {
    int kind;
    Boolean continuation;
    char text[kChatCols];
    ChatStepInfo step;
} ChatHistoryRow;

enum {
    kChatActivityLegacy = 0,
    kChatActivityPending,
    kChatActivityRunning,
    kChatActivityCompleted,
    kChatActivityFailed,
    kChatActivityDenied,
    kChatActivityInterrupted
};

typedef struct {
    char text[128];
    char call[17];
    char verb[32];
    char outcome[97];
    int phase;
    int action, has_action;
} ChatActivity;

/* Parsers. A malformed frame reads as failure (-1 / 0), never a crash;
   the wire has already matched type, id and which shape was asked. */
const char *chat_parse_desktop_mode(const char *reply);
int chat_parse_providers(const char *reply, ChatProviderRow *rows,
                         int max);
/* One models page: returns the row count, sets *more when another page
   follows, and copies the echoed provider so a page that arrives after
   the person switched popups reads as stale, not as content. */
int chat_parse_models(const char *reply, ChatModelRow *rows, int max,
                      int *more, char *provider_out, long provider_cap);
typedef enum { kChatRowSame, kChatRowLabel, kChatRowStructure } ChatRowChange;
ChatRowChange chat_row_change(const ChatRosterRow *old, const ChatRosterRow *next);

/* One roster page: returns the row count and sets *more when another
   page follows, the models-page shape exactly. */
int chat_parse_roster(const char *reply, ChatRosterRow *rows, int max,
                      int *more);
int chat_parse_projects(const char *reply, ChatProjectRow *rows, int max,
                        int *more);
int chat_parse_skills(const char *reply, ChatSkillRow *rows, int max,
                      int *more);
/* One history page, OLDEST FIRST within the page so it appends in
   reading order; *more means older rows remain further back. */
int chat_parse_history(const char *reply, ChatHistoryRow *rows, int max,
                       int *more);

int chat_parse_delta(const char *reply, char *out, long cap, long *seq);
int chat_parse_activity(const char *reply, ChatActivity *out);
int chat_parse_status(const char *reply, char *out, long cap);
int chat_parse_result(const char *reply, int *ok,
                      char *code, long code_cap,
                      char *message, long message_cap);

/* --- wrap-at-append line feed -------------------------------------------
   Streamed chunks in, whole wrapped lines out through the sink. Chunk-
   safe: a delta may end mid-word, and the open tail carries into the
   next feed. CR and LF close the line; wrapping prefers the last space
   and hard-breaks a word longer than the width. One implementation for
   both faces - the page's transcript and the console verb's emit. */
typedef void (*ChatLineSink)(void *ctx, const char *line);

typedef struct {
    char open[kChatCols];
    int open_len;
    Boolean keep_breaks, continued;
    ChatLineSink sink;
    void *ctx;
} ChatLineFeed;

void chat_feed_reset(ChatLineFeed *feed, ChatLineSink sink, void *ctx);
void chat_feed_text(ChatLineFeed *feed, const char *chunk);
void chat_feed_flush(ChatLineFeed *feed);

/* --- the transcript ------------------------------------------------------
   A flat ring of pre-wrapped lines, the console's shape: no variable-
   height rows anywhere in this application, and none here. The person's
   turns carry a "> " prefix, markers "* ", the model's text none. While
   an answer streams, the feed's open tail is visible as one extra line
   so the page draws text the moment it arrives.

   Every line remembers WHO SAID IT, because that is a drawing fact:
   the page groups consecutive lines by role, and alignment must survive
   the ring dropping old lines. */
enum {
    kChatLineModel = 0,
    kChatLinePerson = 1,
    kChatLineMarker = 2,
    kChatLineWork = 3, kChatLineFailure, kChatLineElapsed
};

typedef struct {
    char lines[kChatMaxLines][kChatCols];
    unsigned char kind[kChatMaxLines];
    ChatStepInfo step[kChatMaxLines + 1];
    Boolean continued[kChatMaxLines];
    unsigned char adding_kind;        /* what take_line stamps next */
    int count;
    unsigned long dropped;
    ChatLineFeed feed;
    Boolean answering;
    /* The row selection lives HERE, with the rows it names, because a
       line index is only meaningful against a particular ring state.
       Held beside the page it highlights, it survived the ring rolling
       under it: the band drew over whatever text had moved into those
       slots and Copy returned it. */
    int sel_anchor;                   /* -1 when nothing is selected */
    int sel_extent;
} ChatTranscript;

/* A window into history, counted from the newest end on the host.
   newer counts rows evicted from the bottom when reading older pages. */
typedef struct {
    int taken, newer, forward;
    Boolean more;
} ChatHistoryWindow;

Boolean chat_history_prefetch(const ChatTranscript *t);
int chat_history_cursor(const ChatHistoryWindow *window);
int chat_history_merge(ChatHistoryWindow *window, ChatTranscript *t,
                       const ChatHistoryRow *rows, int n, Boolean more);
int chat_prepend_history(ChatTranscript *t, const ChatHistoryRow *rows, int n);
int chat_paragraph_start(const ChatTranscript *t, int row);
int chat_paragraph_end(const ChatTranscript *t, int row);
void chat_transcript_reset(ChatTranscript *t);
void chat_transcript_copy(ChatTranscript *to, const ChatTranscript *from);
/* Lines visible now, the open tail included while answering. */
int chat_transcript_count(const ChatTranscript *t);
const char *chat_transcript_line(const ChatTranscript *t, int index);
/* kChatLine* for the line; the streaming open tail is the model's. */
int chat_transcript_line_kind(const ChatTranscript *t, int index);
/* A whole entry, wrapped, every line carrying the prefix's indent and
   the given kind. */
void chat_transcript_add(ChatTranscript *t, int kind, const char *prefix,
                         const char *text);
void chat_transcript_begin_answer(ChatTranscript *t);
void chat_transcript_feed(ChatTranscript *t, const char *chunk);
void chat_transcript_end_answer(ChatTranscript *t);

/* --- the row selection ---------------------------------------------------
   A selection is a claim about ROWS, so it moves with them. Every line
   the ring drops takes the selection down one; the row that falls off
   the top leaves it; a selection whose every row has gone is cleared.
   Indices left standing still while the rows moved under them is the
   defect this exists to make impossible - the band highlighted
   unrelated text and Copy returned it. */
void chat_transcript_select(ChatTranscript *t, int anchor, int extent);
void chat_transcript_clear_selection(ChatTranscript *t);
/* Both -1 when nothing is selected. Anchor is where the drag began;
   extent is where it is now, and either may be the smaller. */
int chat_transcript_sel_anchor(const ChatTranscript *t);
int chat_transcript_sel_extent(const ChatTranscript *t);

#endif /* NOW_CHAT_MODEL_H */
