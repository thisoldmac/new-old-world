/* The Chat page's geometry, run where a debugger exists:
     cc -Wall -Wextra -Werror -I ../src -I ../src/chat \
        chat_layout_test.c ../src/chat/chat_layout.c -o /tmp/t && /tmp/t
   Worth proving off-metal: nothing overlaps at the minimum and the
   standard size, the scrollbar abuts the pane, and every rect stays
   inside the body - click and draw read these same numbers. */

#include <assert.h>
#include <stdio.h>

#include "chat_layout.h"
#include "chat_review.h"
#include <string.h>

static void no_overlap(const Rect *a, const Rect *b)
{
    assert(a->right <= b->left || b->right <= a->left
           || a->bottom <= b->top || b->bottom <= a->top);
}

static void inside(const Rect *r, const Rect *body)
{
    assert(r->left >= body->left && r->right <= body->right);
    assert(r->top >= body->top && r->bottom <= body->bottom);
    assert(r->left < r->right && r->top < r->bottom);
}

static short preferred_width;

static ChatLayoutSpec spec_of(int prompt_lines, int sidebar_shown)
{
    ChatLayoutSpec spec;

    spec.codex = 0;
    spec.sidebar_width = preferred_width;
    spec.sidebar_shown = (Boolean)sidebar_shown;
    spec.prompt_lines = prompt_lines;
    return spec;
}

static void check_lines(const Rect *body, int prompt_lines)
{
    ChatLayoutRects r;
    ChatLayoutSpec spec = spec_of(prompt_lines, 1);

    chat_layout_compute(body, &spec, &r);
    for (int expanded = 0; expanded < 2; ++expanded) {
        ChatLayoutRects a = r;
        ChatPanel p;
        chat_layout_panel(&a, &p, expanded);
        inside(&p.frame, body);
        inside(&p.detail, &p.frame);
        inside(&p.choices, &p.frame);
        inside(&p.decline, &p.frame);
        inside(&p.accept, &p.frame);
        no_overlap(&p.frame, &a.transcript);
        no_overlap(&p.frame, &a.input);
        no_overlap(&p.detail, &p.choices);
        no_overlap(&p.choices, &p.decline);
        no_overlap(&p.decline, &p.accept);
        assert(a.scrollbar.bottom == a.transcript.bottom);
        assert(a.transcript.bottom - a.transcript.top >= 40);
    }
    assert(r.input.bottom - r.input.top >= 28);
    assert(r.new_button.left == body->left + kChatMargin);
    assert(r.model_popup.top > r.input.bottom);
    assert(r.mode_popup.top == r.send_button.top);
    inside(&r.destination, body);
    assert(r.destination.top > r.input.bottom);
    no_overlap(&r.destination, &r.model_popup);
    no_overlap(&r.destination, &r.mode_popup);
    no_overlap(&r.destination, &r.more_button);
    no_overlap(&r.destination, &r.send_button);
    assert(r.input.right == r.send_button.right);
    assert(r.status.top == r.new_button.top);
    if (r.sidebar_visible) {
        assert(r.input.left == r.transcript.left);
        assert(r.input.left == r.more_button.left);
        assert(r.sidebar.bottom == r.send_button.bottom);
        inside(&r.harness, body);
        no_overlap(&r.harness, &r.new_button);
        no_overlap(&r.harness, &r.sidebar);
        no_overlap(&r.harness, &r.transcript);
        assert(r.harness.top == r.transcript.top);
        no_overlap(&r.input, &r.sidebar);
    }
    inside(&r.provider_popup, body);
    inside(&r.model_popup, body);
    inside(&r.new_button, body);
    inside(&r.transcript, body);
    inside(&r.scrollbar, body);
    inside(&r.status, body);
    inside(&r.input, body);
    inside(&r.send_button, body);
    inside(&r.stop_button, body);
    inside(&r.latest_button, body);
    inside(&r.queue_cancel_button, body);

    if (r.sidebar_visible > 0) inside(&r.sidebar, body);
    inside(&r.sidebar_toggle, body);
    inside(&r.mode_popup, body);
    inside(&r.project_popup, body);

    inside(&r.more_button, body);
    no_overlap(&r.more_button, &r.model_popup);
    no_overlap(&r.more_button, &r.provider_popup);
    no_overlap(&r.model_popup, &r.mode_popup);
    no_overlap(&r.mode_popup, &r.send_button);
    no_overlap(&r.skills_popup, &r.send_button);
    no_overlap(&r.model_popup, &r.new_button);
    no_overlap(&r.provider_popup, &r.project_popup);
    no_overlap(&r.sidebar_toggle, &r.mode_popup);
    no_overlap(&r.input, &r.transcript);
    inside(&r.skills_popup, body);
    no_overlap(&r.project_popup, &r.skills_popup);
    /* The list and the text it sits beside, which is the whole point of
       giving the transcript a left edge that moves. */
    if (r.sidebar_visible > 0) {
        no_overlap(&r.sidebar, &r.transcript);
        no_overlap(&r.sidebar, &r.status);
        no_overlap(&r.sidebar, &r.project_popup);
    }
    no_overlap(&r.transcript, &r.status);
    no_overlap(&r.status, &r.input);
    no_overlap(&r.input, &r.send_button);
    no_overlap(&r.send_button, &r.stop_button);
    no_overlap(&r.status, &r.queue_cancel_button);
    no_overlap(&r.status, &r.latest_button);
    no_overlap(&r.queue_cancel_button, &r.latest_button);

    /* The classic one-pixel frame overlap, exactly. */
    assert(r.scrollbar.left == r.transcript.right - 1);
    assert(r.scrollbar.top == r.transcript.top);
    assert(r.scrollbar.bottom == r.transcript.bottom);

    /* The pane must hold a useful number of rows even at minimum -
       including with the prompt grown to its full height. */
    assert(chat_layout_visible_lines(&r) >= 8);
    spec.codex = 1;
    chat_layout_compute(body, &spec, &r);
    assert(r.latest_button.top == r.new_button.top);
    assert(r.send_button.top > r.input.bottom);
    assert(r.destination.top == r.model_popup.top);
    assert(r.mode_popup.top == r.send_button.top);
    assert(r.input.right == r.send_button.right);
    assert(r.destination.left == r.input.left);
    assert(r.destination.right - r.destination.left >= 160);
    assert(r.destination.bottom <= r.send_button.bottom);
    no_overlap(&r.destination, &r.model_popup);
    no_overlap(&r.destination, &r.effort_popup);
    assert(r.effort_popup.right > r.effort_popup.left);
    assert(r.mode_popup.right - r.mode_popup.left >= 94);
    assert(r.model_popup.right > r.model_popup.left);
    no_overlap(&r.model_popup, &r.effort_popup);
    no_overlap(&r.effort_popup, &r.mode_popup);
    no_overlap(&r.input, &r.send_button);
    no_overlap(&r.input, &r.stop_button);
    no_overlap(&r.queue_cancel_button, &r.latest_button);
    no_overlap(&r.new_button, &r.queue_cancel_button);
    no_overlap(&r.stop_button, &r.status);
}

/* Collapsing gives the text the list's width back, and leaves NOTHING
   behind to click: an empty rect is unhittable, where an off-screen one
   is a click that does something invisible. */
static void check_collapse(const Rect *body)
{
    ChatLayoutRects open;
    ChatLayoutRects shut;
    ChatLayoutSpec open_spec = spec_of(1, 1);
    ChatLayoutSpec shut_spec = spec_of(1, 0);
    int i;

    chat_layout_compute(body, &open_spec, &open);
    chat_layout_compute(body, &shut_spec, &shut);

    if (body->right - body->left < kChatSidebarMinBodyWidth) {
        assert(open.sidebar_visible == 0);
        assert(open.transcript.left == shut.transcript.left);
        return;
    }
    assert(open.sidebar_visible > 4);
    assert(shut.sidebar_visible == 0);
    assert(shut.transcript.left < open.transcript.left);
    assert(shut.transcript.right == open.transcript.right);
    assert(shut.sidebar.right == shut.sidebar.left);
    for (i = 0; i < kChatSidebarRows; ++i) {
        assert(shut.sidebar_rows[i].right == shut.sidebar_rows[i].left);
    }

    /* Every visible row inside the panel, in order, no gaps or overlaps. */
    for (i = 0; i < open.sidebar_visible; ++i) {
        assert(open.sidebar_rows[i].top >= open.sidebar.top);
        assert(open.sidebar_rows[i].bottom <= open.sidebar.bottom);
        if (i > 0) {
            assert(open.sidebar_rows[i].top
                   == open.sidebar_rows[i - 1].bottom);
        }
    }
}

/* The click and the draw read ONE answer. A row that highlights as
   itself and acts as its neighbour is the defect this exists to stop. */
static void check_hit_test(const Rect *body)
{
    ChatLayoutRects r;
    ChatLayoutSpec spec = spec_of(1, 1);
    int i;

    chat_layout_compute(body, &spec, &r);
    for (i = 0; i < r.sidebar_visible; ++i) {
        short mid_v = (short)((r.sidebar_rows[i].top
                               + r.sidebar_rows[i].bottom) / 2);
        short mid_h = (short)((r.sidebar_rows[i].left
                               + r.sidebar_rows[i].right) / 2);

        assert(chat_layout_sidebar_row_at(&r, mid_h, mid_v) == i);
        assert(chat_layout_sidebar_row_at(&r, mid_h,
                                          r.sidebar_rows[i].top) == i);
    }
    /* Outside the panel, and inside the transcript, is not a row. */
    assert(chat_layout_sidebar_row_at(&r, (short)(r.transcript.left + 4),
                                     (short)(r.transcript.top + 4)) == -1);
    assert(chat_layout_sidebar_row_at(&r, (short)(r.sidebar.left + 4),
                                     (short)(r.sidebar.bottom + 2)) == -1);

    /* Collapsed, nothing hits at all. */
    spec = spec_of(1, 0);
    chat_layout_compute(body, &spec, &r);
    assert(chat_layout_sidebar_row_at(&r, (short)(body->left + 10),
                                     (short)(body->top + 60)) == -1);
}

static void check(const Rect *body)
{
    ChatLayoutRects one;
    ChatLayoutRects three;
    ChatLayoutRects capped;
    int lines;

    for (lines = 1; lines <= kChatPromptMaxLines; ++lines) {
        check_lines(body, lines);
    }
    check_collapse(body);
    check_hit_test(body);

    /* The well grows by exactly one transcript row per prompt line,
       upward - the bottom edge and the Send button never move. */
    {
        ChatLayoutSpec one_spec = spec_of(1, 1);
        ChatLayoutSpec three_spec = spec_of(3, 1);

        chat_layout_compute(body, &one_spec, &one);
        chat_layout_compute(body, &three_spec, &three);
    }
    assert(three.input.bottom == one.input.bottom);
    assert(three.send_button.top == one.send_button.top);
    assert(three.stop_button.top == three.status.top);
    assert(three.stop_button.bottom < three.input.top);
    assert(one.input.top - three.input.top == 2 * kChatLineHeight);
    assert(three.transcript.bottom < one.transcript.bottom);

    /* Out-of-range counts clamp instead of walking off the page. */
    {
        ChatLayoutSpec spec = spec_of(99, 1);

        chat_layout_compute(body, &spec, &capped);
    }
    assert(capped.input.top
           == one.input.top - (kChatPromptMaxLines - 1) * kChatLineHeight);
    {
        ChatLayoutSpec spec = spec_of(0, 1);

        chat_layout_compute(body, &spec, &capped);
    }
    assert(capped.input.top == one.input.top);
}

static void check_request(void)
{
    ChatReview r = {0};
    unsigned char widths[256];
    const char *permission = "{\"approval\":\"Run command {\\\"command\\\":\\\"make app\\\"}\","
                             "\"allowRef\":\"a1\",\"denyRef\":\"d1\"}";
    const char *question = "{\"questionIndex\":2,\"questionCount\":3,\"question\":\"Build?\",\"freeText\":false,"
                           "\"allowRef\":\"q1\",\"denyRef\":\"d2\"}";
    assert(!chat_review_read(&r, permission, 0));
    assert(chat_review_read(&r, permission, 1));
    assert(!r.question && !strcmp(r.title, "Run command"));
    assert(!strcmp(r.summary, "make app"));
    assert(!strcmp(r.text, "Run command {\"command\":\"make app\"}"));
    assert(chat_review_read(&r,
        "{\"approval\":\"Run command {\\\"command\\\":\\\"pwd\\\",\\\"cwd\\\":\\\"/work\\\"}\","
        "\"allowRef\":\"a2\",\"denyRef\":\"d2\"}", 1));
    assert(!strcmp(r.summary, "pwd\rIn  /work"));
    assert(chat_review_read(&r, question, 0));
    assert(!strcmp(r.title, "Question 2 of 3"));
    assert(r.question && !r.free_text && !strcmp(r.text, "Build?"));
    assert(!chat_review_read(&r, question, 1));
    assert(!chat_review_read(&r, "{\"question\":\"Other\",\"allowRef\":\"q2\"}", 1));
    assert(!strcmp(r.allow, "q1") && !strcmp(r.deny, "d2"));
    memset(widths, 6, sizeof widths);
    {
        const char *first = "{\"reviewKind\":\"approval\",\"reviewPart\":\"Run command \","
            "\"reviewIndex\":0,\"reviewCount\":2,\"allowRef\":\"a4\",\"denyRef\":\"d4\"}";
        const char *last = "{\"reviewKind\":\"approval\",\"reviewPart\":\"make\","
            "\"reviewIndex\":1,\"reviewCount\":2,\"allowRef\":\"a4\",\"denyRef\":\"d4\"}";
        assert(!chat_review_read(&r, last, 1));
        assert(!chat_review_read(&r, first, 1));
        assert(!chat_review_read(&r, "{\"reviewKind\":\"approval\",\"reviewPart\":\"wrong\","
            "\"reviewIndex\":1,\"reviewCount\":2,\"allowRef\":\"a5\",\"denyRef\":\"d5\"}", 1));
        assert(!chat_review_read(&r, last, 1));
        assert(!chat_review_read(&r, first, 1));
        assert(chat_review_read(&r, last, 1));
        assert(!strcmp(r.text, "Run command make") && !r.question);
    }
    assert(chat_review_line("abc def", 30, widths) == 4);
    assert(chat_review_line("abcdef", 30, widths) == 5);
    assert(chat_review_line("a\rb", 30, widths) == 2);
    assert(chat_review_line("a", 1, widths) == 1);
}

int main(void)
{
    check_request();
    Rect body;

    /* The Workshop's body at the window minimum (620x430 content less
       rail and chrome - the narrow case worth checking). */
    body.top = 38;
    body.left = 128;
    body.bottom = 407;
    body.right = 620;
    check(&body);

    /* The standard size. */
    body.top = 38;
    body.left = 160;
    body.bottom = 455;
    body.right = 744;
    check(&body);

    {
        ChatLayoutRects r;
        ChatLayoutSpec spec = spec_of(1, 1);
        body.right = body.left + 840;
        chat_layout_compute(&body, &spec, &r);
        assert(r.sidebar.right - r.sidebar.left >= 200);
        assert(r.provider_popup.right - r.provider_popup.left >= 160);
        assert(r.project_popup.right - r.project_popup.left >= 160);
        assert(r.stop_button.right == r.send_button.right);
        assert(r.transcript.right - r.transcript.left >= 540);
        check(&body);
    }
    /* Exercise either side of each automatic list / width change. */
    body.bottom = body.top + 383;
    for (int width = 492; width <= 900; ++width) {
        body.right = body.left + width;
        check_lines(&body, 1);
        check_lines(&body, kChatPromptMaxLines);
    }
    for (int preferred = 150; preferred <= 320; preferred += 10) {
        preferred_width = preferred;
        for (int width = 580; width <= 1000; width += 10) {
            body.right = body.left + width;
            check_lines(&body, 1);
            check_lines(&body, kChatPromptMaxLines);
        }
    }
    puts("chat_layout_test: all passed");
    return 0;
}
