#ifndef NOW_CHAT_TYPESET_H
#define NOW_CHAT_TYPESET_H
#include "chat_model.h"
#include "chat_markdown.h"

typedef struct {
    unsigned char body[256], heading[256], code[256], detail[256], emphasis[256], link[256];
} ChatWidths;

enum { kChatSpeaker, kChatBody, kChatHeading, kChatCode, kChatDetail, kChatFence, kChatSteps };

/* One index entry per original line, including the live tail. The sentinel
   gives the height of the last line without storing a second transcript. */
typedef struct {
    short start[kChatMaxLines + 2];
    unsigned char style[kChatMaxLines + 1];
    unsigned char speaker[kChatMaxLines + 1];
    int count, width;
    int show_steps, literal;
} ChatPage;

int chat_page_damage_start(const ChatPage *page, const ChatTranscript *source, int from);
void chat_page_fit(ChatPage *page, const ChatTranscript *source,
                   const ChatWidths *widths, int width, int first);
int chat_page_source(const ChatPage *page, int row);
typedef struct {
    unsigned char face[kChatCols];
    int block, indent;
} ChatRowStyle;

int chat_page_row(const ChatPage *page, const ChatTranscript *source,
                  const ChatWidths *widths, int row, char *out, ChatRowStyle *runs);
int chat_page_text(const ChatPage *page, const ChatTranscript *source,
                   const ChatWidths *widths, int row, char *out);
#endif
