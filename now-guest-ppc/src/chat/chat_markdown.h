#ifndef NOW_CHAT_MARKDOWN_H
#define NOW_CHAT_MARKDOWN_H

enum { kRunPlain, kRunStrong, kRunEmphasis, kRunMono, kRunLink };
enum { kBlockText, kBlockList, kBlockQuote, kBlockRule };

/* Compact one assembled MacRoman paragraph in place. Each output byte
   has one face. prefix counts the list marker and its following space. */
void chat_markdown_cell(char *text, unsigned char *faces);
int chat_markdown(char *text, unsigned char *faces, int *prefix);
#endif
