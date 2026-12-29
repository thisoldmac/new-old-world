/* The Chat page's parsers and transcript, run where a debugger exists:
     cc -Wall -Wextra -Werror -I ../src -I ../src/core -I ../src/chat \
        chat_model_test.c ../src/chat/chat_model.c ../src/core/json.c \
        -o /tmp/t && /tmp/t
   Worth proving off-metal: the catalog fills the popup whatever the
   states are, delta text survives escapes, results read their code,
   and the wrap-at-append transcript is chunk-safe - a delta ending
   mid-word continues into the next without a seam, CR and LF close
   lines, and the ring rolls without losing the newest text. */

#include <assert.h>
#include <stdio.h>
#include <string.h>

#include "chat_model.h"
#include "chat_typeset.h"

static void test_providers_fill_rows_whatever_their_state(void)
{
    ChatProviderRow rows[kChatMaxProviders];
    int n;

    n = chat_parse_providers(
        "{\"type\":\"chat.catalog\",\"id\":4,\"providers\":["
        "{\"provider\":\"anthropic\",\"label\":\"Anthropic\","
        "\"state\":\"serving\",\"detail\":\"Signed in\"},"
        "{\"provider\":\"ollama\",\"label\":\"Ollama\","
        "\"state\":\"unavailable\",\"detail\":\"Nothing at 11434\"},"
        "{\"provider\":\"omlx\",\"label\":\"oMLX\",\"state\":\"serving\"}]}",
        rows, kChatMaxProviders);
    assert(n == 3);
    assert(strcmp(rows[0].provider, "anthropic") == 0);
    assert(strcmp(rows[0].label, "Anthropic") == 0);
    assert(strcmp(rows[1].state, "unavailable") == 0);
    assert(strcmp(rows[1].detail, "Nothing at 11434") == 0);
    assert(strcmp(rows[2].detail, "") == 0);

    /* Malformed: no providers array. */
    assert(chat_parse_providers("{\"type\":\"chat.catalog\",\"id\":1}",
                                rows, kChatMaxProviders) == -1);
    /* Empty is an honest zero, not a failure. */
    assert(chat_parse_providers(
               "{\"type\":\"chat.catalog\",\"id\":1,\"providers\":[]}",
               rows, kChatMaxProviders) == 0);
}

static void test_model_pages_carry_refs_and_more(void)
{
    ChatModelRow rows[kChatPageRows];
    char from[25];
    int more = -1;
    int n;

    n = chat_parse_models(
        "{\"type\":\"chat.catalog\",\"id\":5,\"provider\":\"omlx\","
        "\"models\":["
        "{\"ref\":\"m1\",\"label\":\"Qwen3.5-122B-A10B-Heretic\"},"
        "{\"ref\":\"m2\",\"label\":\"qwen3-coder\",\"detail\":\"local\"}],"
        "\"more\":true}",
        rows, kChatPageRows, &more, from, sizeof from);
    assert(n == 2);
    assert(more == 1);
    assert(strcmp(from, "omlx") == 0);
    assert(strcmp(rows[0].ref, "m1") == 0);
    assert(strcmp(rows[0].label, "Qwen3.5-122B-A10B-Heretic") == 0);
    assert(strcmp(rows[1].detail, "local") == 0);

    {
        n = chat_parse_models("{\"models\":[{\"ref\":\"m4\",\"selected\":true,"
            "\"desktop\":true,\"effort\":\"high\",\"efforts\":\"low,high\"}]}",
            rows, kChatPageRows, &more, from, sizeof from);
        assert(n == 1 && rows[0].desktop && rows[0].selected);
        assert(!strcmp(rows[0].effort, "high"));
        {
            char levels[2][16];
            assert(chat_efforts(rows, levels, 2) == 2);
            assert(!strcmp(levels[1], "high"));
            assert(chat_efforts(rows, levels, 1) == 1);
        }
    }

    /* The last page: more false (or absent) ends the loop. */
    n = chat_parse_models(
        "{\"type\":\"chat.catalog\",\"id\":6,\"provider\":\"omlx\","
        "\"models\":[{\"ref\":\"m3\",\"label\":\"llama\"}],\"more\":false}",
        rows, kChatPageRows, &more, from, sizeof from);
    assert(n == 1 && more == 0);
    n = chat_parse_models(
        "{\"type\":\"chat.catalog\",\"id\":7,\"provider\":\"x\","
        "\"models\":[]}",
        rows, kChatPageRows, &more, from, sizeof from);
    assert(n == 0 && more == 0 && strcmp(from, "x") == 0);

    /* Malformed: no models array. */
    assert(chat_parse_models("{\"type\":\"chat.catalog\",\"id\":1}",
                             rows, kChatPageRows, &more, from,
                             sizeof from) == -1);
}

static void test_delta_and_status_decode_their_text(void)
{
    char text[256];
    long seq = -2;

    assert(chat_parse_delta(
               "{\"type\":\"chat.delta\",\"id\":9,\"seq\":3,"
               "\"text\":\"a \\\"quoted\\\" piece\\nnext\"}",
               text, sizeof text, &seq));
    assert(seq == 3);
    /* \n decodes to CR - Mac line endings, decode_body's rule. */
    assert(strcmp(text, "a \"quoted\" piece\rnext") == 0);

    /* A status with empty text is FOUND - it clears the line. */
    assert(chat_parse_status(
               "{\"type\":\"chat.status\",\"id\":9,\"text\":\"\"}",
               text, sizeof text));
    assert(text[0] == '\0');
    /* One with no text field at all is malformed. */
    assert(!chat_parse_status("{\"type\":\"chat.status\",\"id\":9}",
                              text, sizeof text));
}

static void test_result_reads_ok_code_and_message(void)
{
    int ok = -1;
    char code[24];
    char message[96];

    assert(chat_parse_result(
               "{\"type\":\"chat.result\",\"id\":9,\"ok\":false,"
               "\"code\":\"busy\",\"message\":\"An answer is arriving\"}",
               &ok, code, sizeof code, message, sizeof message));
    assert(ok == 0);
    assert(strcmp(code, "busy") == 0);
    assert(strcmp(message, "An answer is arriving") == 0);

    assert(chat_parse_result(
               "{\"type\":\"chat.result\",\"id\":10,\"ok\":true}",
               &ok, code, sizeof code, message, sizeof message));
    assert(ok == 1);
    assert(code[0] == '\0');

    /* No ok field: malformed, outputs unclaimed. */
    assert(!chat_parse_result("{\"type\":\"chat.result\",\"id\":1}",
                              &ok, code, sizeof code,
                              message, sizeof message));
}

/* --- the feed ----------------------------------------------------------- */

static char g_sunk[16][kChatCols];
static int g_sunk_count;

static void sink(void *ctx, const char *line)
{
    (void)ctx;
    strncpy(g_sunk[g_sunk_count], line, kChatCols - 1);
    ++g_sunk_count;
}

static void test_feed_is_chunk_safe_across_word_boundaries(void)
{
    ChatLineFeed feed;

    g_sunk_count = 0;
    chat_feed_reset(&feed, sink, NULL);
    /* One sentence split mid-word across three deltas. */
    chat_feed_text(&feed, "The quick brown fo");
    chat_feed_text(&feed, "x jumps over");
    chat_feed_text(&feed, " the lazy dog.\n");
    assert(g_sunk_count == 1);
    assert(strcmp(g_sunk[0], "The quick brown fox jumps over the lazy dog.")
           == 0);
}

static void test_feed_wraps_at_spaces_and_hard_breaks_long_words(void)
{
    ChatLineFeed feed;
    char long_text[400];
    int i;

    g_sunk_count = 0;
    chat_feed_reset(&feed, sink, NULL);
    /* 20 x "word " = 100 chars: must wrap at a space before 88. */
    long_text[0] = '\0';
    for (i = 0; i < 20; ++i) {
        strcat(long_text, "word ");
    }
    chat_feed_text(&feed, long_text);
    chat_feed_flush(&feed);
    assert(g_sunk_count == 2);
    assert(strlen(g_sunk[0]) <= kChatWrapCols);
    assert(g_sunk[0][strlen(g_sunk[0]) - 1] != ' ');

    /* A single word longer than the width hard-breaks. */
    g_sunk_count = 0;
    chat_feed_reset(&feed, sink, NULL);
    for (i = 0; i < 120; ++i) {
        chat_feed_text(&feed, "x");
    }
    chat_feed_flush(&feed);
    assert(g_sunk_count == 2);
    assert(strlen(g_sunk[0]) == kChatWrapCols);
}

static void test_transcript_streams_and_rolls(void)
{
    static ChatTranscript t;
    int i;

    chat_transcript_reset(&t);
    chat_transcript_add(&t, kChatLinePerson, "> ", "what runs here?");
    assert(chat_transcript_count(&t) == 1);
    assert(strcmp(chat_transcript_line(&t, 0), "> what runs here?") == 0);
    assert(chat_transcript_line_kind(&t, 0) == kChatLinePerson);

    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "Looking at the ");
    /* The open tail is visible mid-stream, and it is the model's. */
    assert(chat_transcript_count(&t) == 2);
    assert(strcmp(chat_transcript_line(&t, 1), "Looking at the ") == 0);
    assert(chat_transcript_line_kind(&t, 1) == kChatLineModel);
    chat_transcript_feed(&t, "process table.\nDone.");
    chat_transcript_end_answer(&t);
    assert(chat_transcript_count(&t) == 3);
    assert(strcmp(chat_transcript_line(&t, 1),
                  "Looking at the process table.") == 0);
    assert(strcmp(chat_transcript_line(&t, 2), "Done.") == 0);
    assert(chat_transcript_line_kind(&t, 1) == kChatLineModel);
    assert(chat_transcript_line_kind(&t, 2) == kChatLineModel);

    /* A wrapped person entry indents its continuation to the prefix,
       and EVERY wrapped line keeps the person's kind - alignment must
       not fall off at the wrap. */
    chat_transcript_reset(&t);
    {
        char long_prompt[300];

        long_prompt[0] = '\0';
        for (i = 0; i < 30; ++i) {
            strcat(long_prompt, "again ");
        }
        chat_transcript_add(&t, kChatLinePerson, "> ", long_prompt);
    }
    assert(chat_transcript_count(&t) >= 2);
    assert(chat_transcript_line(&t, 0)[0] == '>');
    assert(chat_transcript_line(&t, 1)[0] == ' ');
    assert(chat_transcript_line_kind(&t, 0) == kChatLinePerson);
    assert(chat_transcript_line_kind(&t, 1) == kChatLinePerson);

    /* A marker is its own kind. */
    chat_transcript_add(&t, kChatLineMarker, "* ", "cancelled");
    assert(chat_transcript_line_kind(&t, chat_transcript_count(&t) - 1)
           == kChatLineMarker);

    /* The ring rolls: the newest line survives, the oldest goes - and
       the kinds roll WITH their lines. */
    chat_transcript_reset(&t);
    chat_transcript_add(&t, kChatLinePerson, "> ", "first");
    for (i = 0; i < kChatMaxLines + 10; ++i) {
        char line[32];

        snprintf(line, sizeof line, "line %d", i);
        chat_transcript_add(&t, kChatLineModel, NULL, line);
    }
    assert(chat_transcript_count(&t) == kChatMaxLines);
    {
        char want[32];

        snprintf(want, sizeof want, "line %d", kChatMaxLines + 9);
        assert(strcmp(chat_transcript_line(&t, kChatMaxLines - 1), want)
               == 0);
    }
    /* The person's line rolled out; nothing left claims their kind. */
    for (i = 0; i < chat_transcript_count(&t); ++i) {
        assert(chat_transcript_line_kind(&t, i) == kChatLineModel);
    }
}

/* The sessions half. Frames are written the way the host writes them,
   which is the one thing a parser test must not invent - these are the
   shapes ChatServingTests asserts on the other side. */

static void test_structured_roster(void)
{
    ChatRosterRow rows[2];
    const char *reply = "{\"chats\":[{\"ref\":\"folder\",\"origin\":\"browse\","
        "\"label\":\"Project\",\"role\":\"project\",\"expanded\":true,\"draft\":\"d\"},"
        "{\"ref\":\"task\",\"origin\":\"codex\",\"label\":\"Title\",\"role\":\"thread\","
        "\"parent\":\"folder\",\"activity\":\"approval\",\"pinned\":false}]}";
    assert(chat_parse_roster(reply, rows, 2, NULL) == 2);
    assert(!strcmp(rows[0].role, "project") && rows[0].expanded);
    assert(!strcmp(rows[0].draft, "d") && rows[0].pinned == -1);
    assert(!strcmp(rows[1].role, "thread") && !strcmp(rows[1].parent, rows[0].ref));
    assert(!strcmp(rows[1].activity, "approval") && rows[1].pinned == 0);
}

static void test_roster_rows_carry_origin_and_never_transcript_text(void)
{
    const char *reply =
        "{\"type\":\"chat.roster\",\"id\":7,\"chats\":["
        "{\"ref\":\"c1\",\"label\":\"hello from the classic Mac\","
        "\"origin\":\"guest\",\"detail\":\"3 turns - 18 Aug\","
        "\"current\":true},"
        "{\"ref\":\"c2\",\"label\":\"typed upstairs\","
        "\"origin\":\"host\",\"project\":\"p3\"}"
        "],\"more\":true}";
    ChatRosterRow rows[kChatRosterRows];
    int more = 0;
    int n = chat_parse_roster(reply, rows, kChatRosterRows, &more);

    assert(n == 2);
    assert(more == 1);
    assert(strcmp(rows[0].ref, "c1") == 0);
    assert(strcmp(rows[0].origin, "guest") == 0);
    assert(rows[0].current);
    assert(rows[0].project[0] == '\0');
    assert(strcmp(rows[1].origin, "host") == 0);
    assert(strcmp(rows[1].project, "p3") == 0);
    assert(!rows[1].current);
}

/* Silence about origin must not claim this machine typed it: the chat
   a person needs warning about is the one they wrote somewhere else. */
static void test_a_row_with_no_origin_is_not_claimed_as_local(void)
{
    const char *reply =
        "{\"type\":\"chat.roster\",\"id\":1,\"chats\":["
        "{\"ref\":\"c1\",\"label\":\"older than the field\"}"
        "],\"more\":false}";
    ChatRosterRow rows[2];

    assert(chat_parse_roster(reply, rows, 2, NULL) == 1);
    assert(strcmp(rows[0].origin, "host") == 0);
}

static void test_projects_carry_their_home(void)
{
    const char *reply =
        "{\"type\":\"chat.projectroster\",\"id\":9,\"projects\":["
        "{\"ref\":\"p1\",\"label\":\"Beeper\",\"home\":\"guest\","
        "\"current\":true},"
        "{\"ref\":\"p2\",\"label\":\"Notes\",\"home\":\"host\"}"
        "],\"more\":false}";
    ChatProjectRow rows[kChatMaxProjects];
    int more = 1;
    int n = chat_parse_projects(reply, rows, kChatMaxProjects, &more);

    assert(n == 2);
    assert(more == 0);
    assert(strcmp(rows[0].home, "guest") == 0);
    assert(rows[0].current);
    assert(strcmp(rows[1].home, "host") == 0);
    assert(!rows[0].draft[0]);
    n = chat_parse_projects("{\"projects\":[{\"ref\":\"none\",\"draft\":\"x1234567\"},"
                            "{\"ref\":\"x2\",\"draft\":\"x3\"}],\"more\":true}",
                            rows, kChatMaxProjects, &more);
    assert(n == 2 && more && !strcmp(rows[0].draft, "x1234567"));
    assert(!strcmp(rows[1].draft, "x3"));
}

static void test_skills_carry_command_and_detail(void)
{
    const char *reply =
        "{\"type\":\"chat.skillroster\",\"id\":4,\"skills\":["
        "{\"command\":\"/classic-mac-carbon-ui\","
        "\"detail\":\"Windows, controls, redraw\"},"
        "{\"command\":\"/classic-mac-carbon-platform\"},"
        "{\"detail\":\"a row with no command is skipped\"}"
        "],\"more\":false}";
    ChatSkillRow rows[kChatMaxSkills];
    int more = 1;
    int n = chat_parse_skills(reply, rows, kChatMaxSkills, &more);

    assert(n == 2);
    assert(more == 0);
    assert(strcmp(rows[0].command, "/classic-mac-carbon-ui") == 0);
    assert(strcmp(rows[0].detail, "Windows, controls, redraw") == 0);
    assert(strcmp(rows[1].command, "/classic-mac-carbon-platform") == 0);
    assert(rows[1].detail[0] == '\0');
}

static void test_history_keeps_who_said_it(void)
{
    const char *reply =
        "{\"type\":\"chat.transcript\",\"id\":3,\"rows\":["
        "{\"kind\":\"person\",\"text\":\"what is running?\"},"
        "{\"kind\":\"tool\",\"text\":\"now_list_processes\"},"
        "{\"kind\":\"model\",\"text\":\"Finder and NOW.\"},"
        "{\"kind\":\"seance\",\"text\":\"from a later build\"}"
        "],\"more\":true}";
    ChatHistoryRow rows[kChatHistoryRows];
    int more = 0;
    int n = chat_parse_history(reply, rows, kChatHistoryRows, &more);

    assert(n == 4);
    assert(more == 1);
    assert(rows[0].kind == kChatLinePerson);
    assert(strcmp(rows[0].text, "what is running?") == 0);
    assert(rows[1].kind == kChatLineWork);
    assert(rows[2].kind == kChatLineModel);
    /* A kind from a later build is CONTENT: dropping it holes the
       transcript, and drawing it as the person's puts words in their
       mouth. */
    assert(rows[3].kind == kChatLineModel);
}

static void test_a_malformed_page_reads_as_failure(void)
{
    ChatRosterRow rows[2];
    ChatHistoryRow history[2];

    assert(chat_parse_roster("{\"type\":\"chat.roster\"}", rows, 2, NULL)
           == -1);
    assert(chat_parse_history("{}", history, 2, NULL) == -1);
    assert(chat_parse_roster(NULL, rows, 2, NULL) == -1);
}

/* The reach a provider reports, and what SILENCE about it means. An
   older host sends no `tools`, and every provider such a host serves
   has them — so absent must read as full, or the page would grey out a
   mode popup that works. */
static void test_provider_reach_defaults_to_full_when_absent(void)
{
    const char *reply =
        "{\"type\":\"chat.catalog\",\"id\":1,\"providers\":["
        "{\"provider\":\"claude\",\"label\":\"Claude\","
        "\"state\":\"serving\",\"tools\":\"none\"},"
        "{\"provider\":\"anthropic\",\"label\":\"Anthropic\","
        "\"state\":\"serving\"}"
        "]}";
    ChatProviderRow rows[kChatMaxProviders];
    int n = chat_parse_providers(reply, rows, kChatMaxProviders);

    assert(n == 2);
    assert(strcmp(rows[0].tools, "none") == 0);
    assert(strcmp(rows[1].tools, "full") == 0);
}

/* A selection is a claim about ROWS, and the ring moves rows. Held as
   bare line indices beside the transcript rather than inside it, the
   band kept naming slots after the lines under them had shifted: it
   highlighted unrelated text and Copy handed back the wrong lines. */
static void test_a_selection_moves_with_the_rows_it_named(void)
{
    static ChatTranscript t;
    int i;

    chat_transcript_reset(&t);
    assert(chat_transcript_sel_anchor(&t) == -1);
    assert(chat_transcript_sel_extent(&t) == -1);

    for (i = 0; i < kChatMaxLines; ++i) {
        char line[32];

        snprintf(line, sizeof line, "line %d", i);
        chat_transcript_add(&t, kChatLineModel, "", line);
    }
    assert(chat_transcript_count(&t) == kChatMaxLines);

    /* Select three rows in the middle, then push one line in: the ring
       is full, so every row moves down one and so must the band. */
    chat_transcript_select(&t, 100, 102);
    assert(strcmp(chat_transcript_line(&t, 100), "line 100") == 0);
    chat_transcript_add(&t, kChatLineModel, "", "one more");
    assert(chat_transcript_sel_anchor(&t) == 99);
    assert(chat_transcript_sel_extent(&t) == 101);
    assert(strcmp(chat_transcript_line(&t, 99), "line 100") == 0);

    /* A selection at the very top loses the row that fell off and
       keeps the ones that survived, rather than sliding onto a
       stranger. */
    chat_transcript_select(&t, 0, 1);
    chat_transcript_add(&t, kChatLineModel, "", "another");
    assert(chat_transcript_sel_anchor(&t) == 0);
    assert(chat_transcript_sel_extent(&t) == 0);

    /* Nothing it named survives: cleared, so no band is drawn and Copy
       falls back to the whole page. */
    chat_transcript_select(&t, 0, 0);
    chat_transcript_add(&t, kChatLineModel, "", "and another");
    assert(chat_transcript_sel_anchor(&t) == -1);
    assert(chat_transcript_sel_extent(&t) == -1);

    /* A STREAM rolls the ring the same way a whole entry does - the
       path the transcript actually spends its life on. */
    chat_transcript_select(&t, 10, 12);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "a streamed line\nand a second one\n");
    chat_transcript_end_answer(&t);
    assert(chat_transcript_sel_anchor(&t) == 8);
    assert(chat_transcript_sel_extent(&t) == 10);

    /* Opening another chat resets the rows, so it resets the claim. */
    chat_transcript_reset(&t);
    assert(chat_transcript_sel_anchor(&t) == -1);

    /* An index past the last row cannot be selected: the hit test
       clamps, and so does this, rather than storing a promise about a
       row that is not there. */
    chat_transcript_add(&t, kChatLineModel, "", "only line");
    chat_transcript_select(&t, 0, 40);
    assert(chat_transcript_sel_extent(&t) == 0);
    chat_transcript_select(&t, -1, 0);
    assert(chat_transcript_sel_anchor(&t) == -1);
}

static void test_history_seams(void)
{
    ChatTranscript source;
    ChatHistoryRow history[2];
    ChatPage page = {0};
    ChatWidths widths;
    char text[kChatCols];
    int more;
    memset(&widths, 5, sizeof widths);
    assert(chat_parse_history("{\"rows\":[{\"kind\":\"model\",\"text\":\"Hello \"},"
        "{\"kind\":\"model\",\"text\":\"world\",\"continuation\":true}]}",
        history, 2, &more) == 2);
    chat_transcript_reset(&source);
    chat_prepend_history(&source, history + 1, 1);
    chat_prepend_history(&source, history, 1);
    chat_page_fit(&page, &source, &widths, 150, 0);
    assert(page.start[2] == 2);
    chat_page_text(&page, &source, &widths, 1, text);
    assert(strcmp(text, "Hello world") == 0);
    assert(chat_paragraph_end(&source, 0) == 2);
}

static void test_activity_group(void)
{
    ChatTranscript t;
    ChatPage page = {0};
    ChatWidths widths;
    char text[kChatCols];
    memset(&widths, 5, sizeof widths);
    chat_transcript_reset(&t);
    chat_transcript_add(&t, kChatLineWork, "* ", "Read file");
    chat_transcript_add(&t, kChatLineWork, "* ", "Edited file");
    chat_page_fit(&page, &t, &widths, 240, 0);
    chat_transcript_add(&t, kChatLineMarker, "* ", "Failure");
    chat_page_fit(&page, &t, &widths, 240, 1);
    assert(chat_page_text(&page, &t, &widths, 0, text) == kChatSteps);
    assert(!strcmp(text, "2 steps  -  2 tools"));
    assert(chat_page_damage_start(&page, &t, 1) == 0);
    assert(chat_page_source(&page, 1) == 2);
    page.show_steps = 1;
    chat_page_fit(&page, &t, &widths, 240, 0);
    assert(chat_page_text(&page, &t, &widths, 1, text) == kChatDetail);
    assert(!strcmp(text, "Edited file"));
    assert(chat_page_damage_start(&page, &t, 1) == 1);
    assert(chat_page_source(&page, 2) == 2);
}

static void test_markdown(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    char text[kChatCols];
    memset(&w, 1, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_add(&t, kChatLineModel, NULL, "**bold** *em* `a_b` [site](url)");
    chat_transcript_add(&t, kChatLineModel, NULL, "- item");
    chat_transcript_add(&t, kChatLineModel, NULL, "> quote");
    chat_transcript_add(&t, kChatLineModel, NULL, "1. one");
    chat_transcript_add(&t, kChatLineModel, NULL, "---");
    chat_transcript_add(&t, kChatLineModel, NULL, "a_b_c **open");
    chat_transcript_add(&t, kChatLinePerson, "> ", "**raw**");
    chat_transcript_add(&t, kChatLineModel, NULL, "```");
    chat_transcript_add(&t, kChatLineModel, NULL, "**raw**");
    chat_page_fit(&p, &t, &w, 200, 0);
    ChatRowStyle r;
    chat_page_row(&p, &t, &w, 1, text, &r);
    assert(!strcmp(text, "bold em a_b site (url)"));
    assert(r.face[0] == kRunStrong && r.face[4] == kRunPlain);
    assert(r.face[5] == kRunEmphasis && r.face[8] == kRunMono);
    assert(r.face[12] == kRunLink && r.face[16] == kRunPlain);
    assert(!strcmp(chat_transcript_line(&t, 0), "**bold** *em* `a_b` [site](url)"));
    chat_page_row(&p, &t, &w, 2, text, &r);
    assert(r.block == kBlockList && !strcmp(text, "\245 item"));
    chat_page_row(&p, &t, &w, 3, text, &r);
    assert(r.block == kBlockQuote && !strcmp(text, "quote"));
    chat_page_row(&p, &t, &w, 4, text, &r);
    assert(r.block == kBlockList && !strcmp(text, "1. one"));
    chat_page_row(&p, &t, &w, 5, text, &r);
    assert(r.block == kBlockRule);
    chat_page_text(&p, &t, &w, 6, text);
    assert(!strcmp(text, "a_b_c **open"));
    chat_page_text(&p, &t, &w, p.start[6] + 1, text);
    assert(!strcmp(text, "**raw**"));
    assert(chat_page_text(&p, &t, &w, p.start[8], text) == kChatCode);
    assert(!strcmp(text, "**raw**"));
    p.literal = 1;
    chat_page_text(&p, &t, &w, 1, text);
    assert(!strcmp(text, chat_transcript_line(&t, 0)));
}

static void test_markdown_reflow(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    ChatRowStyle r;
    char text[kChatCols];
    int i;
    memset(&w, 1, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "**abcd");
    chat_page_fit(&p, &t, &w, 5, 0);
    assert(p.start[p.count] == 3);
    chat_transcript_feed(&t, "**");
    chat_page_fit(&p, &t, &w, 5, p.count - 1);
    assert(p.start[p.count] == 2);
    memset(w.heading, 2, sizeof w.heading);
    chat_page_fit(&p, &t, &w, 5, 0);
    chat_page_row(&p, &t, &w, 2, text, &r);
    assert(!strcmp(text, "cd") && r.face[0] == kRunStrong);
    chat_transcript_feed(&t, "\nx **ab**");
    chat_page_fit(&p, &t, &w, 5, 0);
    chat_page_row(&p, &t, &w, p.start[p.count]-1, text, &r);
    assert(!strcmp(text, "ab") && r.face[0] == kRunStrong);
    chat_transcript_feed(&t, "\n- alpha beta");
    chat_page_fit(&p, &t, &w, 8, 0);
    chat_page_row(&p, &t, &w, p.start[p.count]-1, text, &r);
    assert(!strcmp(text, "beta") && r.indent == 2);

    chat_transcript_feed(&t, "\n`");
    for (i = 0; i < 120; ++i) chat_transcript_feed(&t, "x");
    chat_page_fit(&p, &t, &w, 60, 0);
    chat_transcript_feed(&t, "`");
    chat_page_fit(&p, &t, &w, 60, p.count-1);
    chat_page_row(&p, &t, &w, p.start[p.count]-1, text, &r);
    assert(strlen(text) == 60 && r.face[59] == kRunMono);
}

static void test_table_stream(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    char text[kChatCols];
    memset(&w, 6, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "| Name | RAM |\n|---|---");
    chat_page_fit(&p, &t, &w, 220, 0);
    chat_transcript_feed(&t, ":|\n| **Wallstreet** | 512 MB |");
    chat_page_fit(&p, &t, &w, 220, p.count - 1);
    assert(p.start[p.count] == 3); /* speaker, header, one body row */
    chat_page_text(&p, &t, &w, 2, text);
    assert(!strcmp(text, "Wallstreet | 512 MB"));
    assert(!strcmp(chat_transcript_line(&t, 2), "| **Wallstreet** | 512 MB |"));
}

static void test_table_layout(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    ChatRowStyle r;
    char text[kChatCols];
    int last;
    memset(&w, 6, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "Feature | Description | Size\n:---|:---:|---:\n"
        "`a\\|b` | A long sentence wraps here and crosses a storage boundary "
        "without becoming two rows in the table. | 1\n"
        "*Italic* | **Bold** | 512 MB\nAfter table");
    chat_page_fit(&p, &t, &w, 240, 0);
    assert(p.table[0].count == 3 && !p.table[0].wide);
    assert(p.table[0].width[1] > p.table[0].width[2]);
    assert(chat_page_row(&p, &t, &w, 1, text, &r) == kChatTable);
    assert(r.table->header && r.table->cell[0].face[0] == kRunStrong);
    chat_page_row(&p, &t, &w, 2, text, &r);
    assert(!strcmp(r.table->cell[0].text, "a|b") && r.table->cell[0].face[1] == kRunMono);
    assert(!r.table->last && r.table->cell[2].x == 240 - 6 - 6);
    last = p.start[p.count] - 1;
    assert(chat_page_row(&p, &t, &w, last, text, &r) == kChatBody);
    assert(!strcmp(text, "After table"));
    chat_page_row(&p, &t, &w, last-1, text, &r);
    assert(r.table->cell[0].face[0] == kRunEmphasis);
    assert(r.table->cell[1].face[0] == kRunStrong);
    assert(r.table->cell[1].x > p.table[0].width[0]+6);
    assert(!chat_table_scroll(&p, 0, 1));

    chat_page_fit(&p, &t, &w, 120, 0);
    last = p.start[p.count];
    assert(p.table[0].wide && !chat_table_scroll(&p, 0, -1));
    assert(chat_table_scroll(&p, 0, 1));
    chat_page_row(&p, &t, &w, 1, text, &r);
    assert(r.table->left && r.table->right && !strcmp(text, "Description"));
    assert(chat_table_scroll(&p, 0, 1));
    assert(!chat_table_scroll(&p, 0, 1));
    chat_page_row(&p, &t, &w, 1, text, &r);
    assert(!strcmp(text, "Size") && !r.table->right && p.start[p.count] == last);
    assert(chat_table_scroll(&p, 0, -1));
    chat_page_fit(&p, &t, &w, 360, 0);
    assert(!p.table[0].wide && p.table[0].first == 0);
}

static void test_table_spare_width(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    ChatRowStyle r;
    char text[kChatCols];
    memset(&w, 8, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "Processor|Processor|Processor|Processor|Processor|Processor\n"
                             "---|---|---|---|---|---\n");
    chat_page_fit(&p, &t, &w, 400, 0);
    assert(p.table[0].wide);
    chat_page_row(&p, &t, &w, 1, text, &r);
    assert(r.table->count == 4 && r.table->last);
    assert(!strcmp(r.table->cell[3].text, "Processor"));
    chat_page_fit(&p, &t, &w, 600, 0);
    assert(!p.table[0].wide && p.table[0].width[5] == 100);
}

static void test_table_boundaries(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    int i;
    memset(&w, 5, sizeof w);
    chat_transcript_reset(&t);
    chat_transcript_begin_answer(&t);
    chat_transcript_feed(&t, "A | B\n---|oops\nA | B\n---|---|---\n"
                             "```\nA | B\n---|---\n```\n");
    chat_page_fit(&p, &t, &w, 200, 0);
    for (i = 0; i < p.count; ++i) assert(p.style[i] != kChatTable);
    chat_transcript_feed(&t, "A | B\n---");
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(p.style[8] == kChatBody);
    chat_transcript_feed(&t, "|---\nX | Y");
    chat_page_fit(&p, &t, &w, 200, p.count-1);
    assert(p.style[8] == kChatTable && p.header[10] == 8);
    assert(chat_page_damage_start(&p, &t, 10) == 8);
    p.literal = 1;
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(p.style[8] == kChatBody && p.start[10] > p.start[9]);
}

static void test_typeset(void)
{
    ChatTranscript source;
    ChatPage page = {0};
    ChatWidths widths;
    char text[kChatCols];
    int i;

    memset(&widths, 5, sizeof widths);
    widths.body['W'] = 12;
    chat_transcript_reset(&source);
    chat_transcript_add(&source, kChatLinePerson, "> ", "WW abc");
    chat_transcript_add(&source, kChatLinePerson, "> ", "more");
    chat_transcript_add(&source, kChatLineModel, NULL, "## Title");
    chat_transcript_add(&source, kChatLineModel, NULL, "```c");
    chat_transcript_add(&source, kChatLineModel, NULL, "  ## x");
    chat_transcript_add(&source, kChatLineModel, NULL, "```");
    chat_page_fit(&page, &source, &widths, 26, 0);
    assert(page.start[1] == 3 && page.start[2] == 4);
    assert(chat_page_source(&page, 2) == 0);
    assert(chat_page_source(&page, 3) == 1);
    assert(chat_page_text(&page, &source, &widths, 2, text) == kChatBody);
    assert(strcmp(text, "abc") == 0);
    assert(chat_page_text(&page, &source, &widths, 5, text) == kChatHeading);
    assert(strcmp(text, "Title") == 0);
    assert(chat_page_text(&page, &source, &widths, page.start[4], text) == kChatCode);
    assert(strcmp(text, "  ## ") == 0);
    chat_page_fit(&page, &source, &widths, 240, 0);
    assert(page.start[1] == 2);
    chat_transcript_begin_answer(&source);
    chat_transcript_feed(&source, "one");
    chat_page_fit(&page, &source, &widths, 240, 6);
    assert(chat_page_text(&page, &source, &widths, page.start[6], text) == kChatBody);
    for (i = 0; i < 50; ++i) chat_transcript_feed(&source, "W");
    chat_page_fit(&page, &source, &widths, 240, 6);
    assert(page.start[7] == page.start[6] + 3);

    /* At capacity a new answer may change neither the visible count
       nor the tail length. A discarded source row still forces reflow. */
    chat_transcript_reset(&source);
    chat_transcript_add(&source, kChatLinePerson, "> ", "old");
    for (i = 1; i < kChatMaxLines; ++i)
        chat_transcript_add(&source, kChatLineModel, NULL, "body");
    chat_page_fit(&page, &source, &widths, 240, 0);
    assert(page.speaker[1]);
    assert(source.dropped == 0);
    chat_transcript_add(&source, kChatLineModel, NULL, "more");
    assert(source.dropped == 1);
    chat_transcript_begin_answer(&source);
    chat_transcript_feed(&source, "tail");
    chat_page_fit(&page, &source, &widths, 240, 0);
    assert(page.count == kChatMaxLines + 1);
    assert(!page.speaker[1]);
    assert(chat_page_source(&page, page.start[page.count] - 1) == kChatMaxLines);
    chat_transcript_reset(&source);
    assert(source.dropped == 0);
}

static void test_history_window(void)
{
    static ChatTranscript t;
    ChatHistoryWindow w = {0};
    ChatHistoryRow rows[kChatHistoryRows] = {0};
    int i;
    chat_transcript_reset(&t);
    /* A long reply, followed backwards by a prompt split at a page seam. */
    for (i = 0; i < 5; ++i) {
        chat_history_merge(&w, &t, rows, kChatHistoryRows, 1);
        assert(chat_history_prefetch(&t));
    }
    rows[0].kind = kChatLinePerson;
    chat_history_merge(&w, &t, rows, 1, 1);
    assert(chat_history_prefetch(&t));
    rows[0].kind = kChatLineModel;
    rows[1].kind = kChatLinePerson;
    chat_history_merge(&w, &t, rows, 2, 1);
    assert(!chat_history_prefetch(&t));

    /* Walk off both ends. Row values are distances from the newest
       edge, so duplicates, skips and reversed pages all fail. */
    memset(&w, 0, sizeof w);
    chat_transcript_reset(&t);
    while (w.taken < kChatMaxLines + 40) {
        for (i = 0; i < kChatHistoryRows; ++i)
            snprintf(rows[i].text, kChatCols, "%d", w.taken + kChatHistoryRows - i);
        chat_history_merge(&w, &t, rows, kChatHistoryRows, 1);
    }
    assert(t.count == kChatMaxLines && w.newer == w.taken - t.count);
    assert(!chat_history_prefetch(&t));
    while (w.newer) {
        int cursor;
        w.forward = w.newer < kChatHistoryRows ? w.newer : kChatHistoryRows;
        if (w.forward > 13) {
            int old = w.newer;
            assert(chat_history_merge(&w, &t, rows, 13, 1) == 0);
            assert(w.newer == old && w.forward == 13);
        }
        cursor = chat_history_cursor(&w);
        for (i = 0; i < kChatHistoryRows; ++i)
            snprintf(rows[i].text, kChatCols, "%d", cursor + kChatHistoryRows - i);
        chat_history_merge(&w, &t, rows, kChatHistoryRows, 1);
        assert(w.newer == cursor && w.taken == cursor + t.count);
    }
    for (i = 0; i < t.count; ++i) {
        char want[32];
        snprintf(want, sizeof want, "%d", t.count - i);
        assert(!strcmp(t.lines[i] + (t.kind[i] == kChatLinePerson ? 2 : 0), want));
    }
}

static void test_sidebar_damage(void)
{
    ChatRosterRow row = {0}, next;
    strcpy(row.ref, "a");
    strcpy(row.title, "Thread");
    next = row;
    next.current = 1;
    strcpy(next.detail, "changed time");
    strcpy(next.label, "hidden");
    assert(chat_row_change(&row, &next) == kChatRowSame);
    strcpy(next.activity, "running");
    assert(chat_row_change(&row, &next) == kChatRowLabel);
    next = row;
    strcpy(next.title, "Renamed");
    assert(chat_row_change(&row, &next) == kChatRowLabel);
    next = row;
    strcpy(next.parent, "results");
    assert(chat_row_change(&row, &next) == kChatRowStructure);
    row = next;
    strcpy(next.detail, "Other folder");
    assert(chat_row_change(&row, &next) == kChatRowLabel);
    next.expanded = 1;
    assert(chat_row_change(&row, &next) == kChatRowStructure);
}

static void test_provider_error(void)
{
    ChatHistoryRow rows[2];
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    char text[kChatCols];
    memset(&w, 1, sizeof w);
    assert(chat_parse_history("{\"rows\":["
        "{\"kind\":\"note\",\"failed\":true,\"text\":\"Codex: Request \"},"
        "{\"kind\":\"note\",\"failed\":true,\"continuation\":true,\"text\":\"rejected.\"}]}",
        rows, 2, NULL) == 2);
    assert(rows[0].kind == kChatLineFailure && rows[1].kind == kChatLineFailure);
    chat_transcript_reset(&t);
    chat_prepend_history(&t, rows, 2);
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(chat_page_text(&p, &t, &w, 0, text) == kChatFailure);
    assert(!strcmp(text, "Codex: Request rejected."));
    assert(!chat_step_command(&t, 0));
}

static void test_timeline(void)
{
    ChatTranscript t;
    ChatPage p = {0};
    ChatWidths w;
    ChatHistoryRow rows[6];
    char text[kChatCols];
    memset(&w, 1, sizeof w);
    chat_transcript_reset(&t);
    assert(chat_parse_history("{\"rows\":["
        "{\"kind\":\"tool\",\"text\":\"Read file\",\"action\":\"read\",\"call\":\"a\"},"
        "{\"kind\":\"tool\",\"text\":\"Search\",\"action\":\"search\",\"call\":\"b\"},"
        "{\"kind\":\"model\",\"text\":\"**Next**\"},"
        "{\"kind\":\"tool\",\"text\":\"Edited app\",\"action\":\"edit\",\"call\":\"c\"},"
        "{\"kind\":\"tool\",\"text\":\"Plan\",\"action\":\"plan\",\"call\":\"e\"},"
        "{\"kind\":\"tool\",\"text\":\"Tests failed\",\"action\":\"run\",\"failed\":true,\"call\":\"d\"}]}",
        rows, 6, NULL) == 6);
    chat_prepend_history(&t, rows + 1, 5);
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(!p.group[0] && p.style[0] == kChatStep);
    chat_group_toggle(&p, &t, 0);
    assert(!strcmp(p.disclosure.open[0], "b"));
    chat_prepend_history(&t, rows, 1);
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(p.style[0] == kChatStep && p.style[3] == kChatSteps);
    assert(p.style[2] == kChatBody && p.style[5] == kChatFailure);
    assert(chat_step_command(&t, 5) && !chat_step_command(&t, 3));
    assert(chat_page_text(&p, &t, &w, 0, text) == kChatSteps);
    assert(!strcmp(text, "2 steps  -  1 read, 1 search"));
    chat_group_toggle(&p, &t, 3);
    chat_group_toggle(&p, &t, 0);
    strcpy(p.disclosure.selected, "d");
    strcpy(p.disclosure.rows[0].text, "$ make");
    p.disclosure.size = p.disclosure.more = 1;
    chat_page_fit(&p, &t, &w, 200, 0);
    assert(p.style[0] == kChatSteps && p.style[3] == kChatStep);
    assert(chat_page_text(&p, &t, &w, p.start[5]+1, text) == kChatOutput);
    assert(!strcmp(text, "$ make"));
    assert(chat_page_text(&p, &t, &w, p.start[5]+2, text) == kChatOutputNav);
}

static void desktop_mode(void)
{
    const char *mode = chat_parse_desktop_mode("{\"desktopMode\":\"live\"}");
    assert(mode && !strcmp(mode, "live"));
    assert(!chat_parse_desktop_mode("{}"));
    assert(!chat_parse_desktop_mode("{\"desktopMode\":\"unknown\"}"));
    assert(!chat_parse_desktop_mode("{\"desktopMode\":true}"));
}

static void stream_after_refresh(void)
{
    static ChatTranscript displayed, replacement;
    chat_transcript_reset(&replacement);
    chat_transcript_add(&replacement, kChatLineModel, "", "History");
    chat_transcript_copy(&displayed, &replacement);
    chat_transcript_begin_answer(&displayed);
    chat_transcript_feed(&displayed, "Live");
    chat_transcript_end_answer(&displayed);
    assert(displayed.count == 2 && !strcmp(displayed.lines[1], "Live"));
    assert(replacement.count == 1);
}

int main(void)
{
    stream_after_refresh();
    desktop_mode();
    test_provider_error();
    test_timeline();
    test_sidebar_damage();
    test_history_window();
    test_activity_group();
    test_table_stream();
    test_table_layout();
    test_table_spare_width();
    test_table_boundaries();
    test_markdown();
    test_markdown_reflow();
    test_typeset();
    test_history_seams();
    test_providers_fill_rows_whatever_their_state();
    test_model_pages_carry_refs_and_more();
    test_delta_and_status_decode_their_text();
    test_result_reads_ok_code_and_message();
    test_feed_is_chunk_safe_across_word_boundaries();
    test_feed_wraps_at_spaces_and_hard_breaks_long_words();
    test_transcript_streams_and_rolls();
    test_structured_roster();
    test_roster_rows_carry_origin_and_never_transcript_text();
    test_a_row_with_no_origin_is_not_claimed_as_local();
    test_projects_carry_their_home();
    test_skills_carry_command_and_detail();
    test_history_keeps_who_said_it();
    test_a_malformed_page_reads_as_failure();
    test_provider_reach_defaults_to_full_when_absent();
    test_a_selection_moves_with_the_rows_it_named();
    puts("chat_model_test: all passed");
    return 0;
}
