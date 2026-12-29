#include "chat_markdown.h"
#include <string.h>

static int digit(char c) { return c >= '0' && c <= '9'; }

static int word(char c)
{
    return digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
        || (unsigned char)c >= 128;
}

static int block_prefix(char *s, int *prefix)
{
    int n = 0;
    *prefix = 0;
    if (!strncmp(s, "> ", 2)) return kBlockQuote;
    if (*s && strchr("-*_", *s)) {
        while (s[n] == *s) ++n;
        if (n >= 3 && !s[n]) return kBlockRule;
    }
    n = 0;
    while (s[n] == ' ') ++n;
    if (s[n] && strchr("-*+", s[n]) && s[n+1] == ' ') {
        s[n] = (char)0xa5; /* MacRoman bullet */
        *prefix = n + 2;
    } else if (digit(s[n])) {
        while (digit(s[n])) ++n;
        if ((s[n] == '.' || s[n] == ')') && s[n+1] == ' ') *prefix = n + 2;
    }
    return *prefix ? kBlockList : kBlockText;
}

/* Bound speculative scans on the live tail. Unclosed spans stay literal
   until a later delta supplies the delimiter. */
static int closing(const char *s, int size)
{
    int i;
    for (i = size + 1; i < 512 && s[i]; ++i) {
        if (s[i] != *s || (size == 2 && s[i+1] != *s)) continue;
        if (*s != '`' && (s[i-1] == ' ' || (s[i-1] == *s && size == 1))) continue;
        if (*s == '_' && word(s[i+size])) continue;
        return i;
    }
    return 0;
}

static int link_end(const char *s, int *end)
{
    int i, j, depth = 1;
    for (i = 1; i < 512 && s[i] && s[i] != ']'; ++i) {}
    if (i <= 1 || s[i] != ']' || s[i+1] != '(') return 0;
    for (j = i + 2; j < 512 && s[j]; ++j) {
        if (s[j] == '(') ++depth;
        if (s[j] == ')' && !--depth) {
            *end = j;
            return i;
        }
    }
    return 0;
}

static void inline_runs(char *s, unsigned char *faces, char *text)
{
    int out = 0;
    while (*s) {
        int end, n;
        if (*s == '[' && (n = link_end(s, &end)) != 0) {
            memmove(text + out, s + 1, n - 1);
            memset(faces + out, kRunLink, n - 1);
            out += n - 1;
            text[out] = ' ';
            faces[out++] = kRunPlain;
            memmove(text + out, s + n + 1, end - n);
            memset(faces + out, kRunPlain, end - n);
            out += end - n;
            s += end + 1;
            continue;
        }
        if (*s == '\\' && s[1] && strchr("*_`[]\\", s[1])) {
            ++s;
        } else if (*s == '*' || *s == '_' || *s == '`') {
            int size = s[1] == *s ? 2 : 1;
            if (s[size] && s[size] != ' ' && s[size] != *s
                && (*s != '_' || s == text || !word(s[-1]))
                && (n = closing(s, size)) != 0) {
                int face = *s == '`' ? kRunMono : size == 2 ? kRunStrong : kRunEmphasis;
                memmove(text + out, s + size, n - size);
                memset(faces + out, face, n - size);
                out += n - size;
                s += n + size;
                continue;
            }
        }
        text[out] = *s++;
        faces[out++] = kRunPlain;
    }
    text[out] = 0;
}

void chat_markdown_cell(char *s, unsigned char *faces)
{
    inline_runs(s, faces, s);
}

int chat_markdown(char *text, unsigned char *faces, int *prefix)
{
    int block = block_prefix(text, prefix);
    if (block == kBlockRule) {
        strcpy(text, "---");
        memset(faces, 0, 3);
    } else {
        inline_runs(text + (block == kBlockQuote ? 2 : 0), faces, text);
    }
    return block;
}
