#ifndef NOW_CHAT_TYPESET_H
#define NOW_CHAT_TYPESET_H
#include "chat_model.h"
#include "chat_markdown.h"

typedef struct {
    unsigned char body[256], heading[256], code[256], detail[256], mono[256], emphasis[256], link[256];
} ChatWidths;

enum { kChatSpeaker, kChatBody, kChatHeading, kChatCode, kChatDetail, kChatFence, kChatSteps, kChatTable, kChatStep, kChatFailure, kChatElapsed, kChatOutput, kChatOutputNav };

enum { kTableColumns = 16, kTableArrow = 16 };
typedef struct {
    short width[kTableColumns];
    unsigned char align[kTableColumns], count, first, wide;
} ChatTable;

typedef struct {
    char text[kChatCols];
    unsigned char face[kChatCols];
    int x;
} ChatCell;

typedef struct {
    ChatCell cell[kTableColumns];
    int count, header, last, left, right;
} ChatTableBand;

typedef struct {
    char open[32][17];
    int count;
    char selected[17];
    int offset, size, more;
    ChatHistoryRow rows[kChatHistoryRows];
} ChatDisclosure;

/* One index entry per original line, including the live tail. The sentinel
   gives the height of the last line without storing a second transcript. */
typedef struct {
    ChatTable table[kChatMaxLines + 1]; /* indexed at header only */
    short header[kChatMaxLines + 1];
    int start[kChatMaxLines + 2];
    unsigned char style[kChatMaxLines + 1];
    unsigned char speaker[kChatMaxLines + 1];
    int count, width;
    int show_steps, literal;
    ChatDisclosure disclosure;
    unsigned char group[kChatMaxLines + 1];
} ChatPage;

int chat_group_open(const ChatPage *p, const ChatTranscript *t, int first);
void chat_group_toggle(ChatPage *p, const ChatTranscript *t, int first);
void chat_group_summary(const ChatTranscript *t, int first, char *out);
int chat_step_command(const ChatTranscript *t, int i);
int chat_output_rows(const ChatPage *p, const ChatTranscript *t, const ChatWidths *w,
                     int source, int wanted, char *out);
int chat_page_damage_start(const ChatPage *page, const ChatTranscript *source, int from);
void chat_page_fit(ChatPage *page, const ChatTranscript *source,
                   const ChatWidths *widths, int width, int first);
int chat_page_source(const ChatPage *page, int row);
typedef struct {
    unsigned char face[kChatCols];
    int block, indent;
    const ChatTableBand *table; /* borrowed until next table row */
} ChatRowStyle;

int chat_page_row(const ChatPage *page, const ChatTranscript *source,
                  const ChatWidths *widths, int row, char *out, ChatRowStyle *runs);
int chat_page_text(const ChatPage *page, const ChatTranscript *source,
                   const ChatWidths *widths, int row, char *out);
int chat_table_fit(ChatPage *p, const ChatTranscript *t, const ChatWidths *w, int first);
const ChatTableBand *chat_table_row(const ChatPage *p, const ChatTranscript *t,
                                    const ChatWidths *w, int i, int row, char *text);
int chat_table_scroll(ChatPage *p, int source, int direction);
#endif
