#include "chat_layout.h"

#include <stddef.h>

static void set_rect(Rect *r, short left, short top,
                     short right, short bottom)
{
    r->left = left;
    r->top = top;
    r->right = right;
    r->bottom = bottom;
}

void chat_layout_compute(const Rect *body, const ChatLayoutSpec *spec,
                         ChatLayoutRects *out)
{
    short left = (short)(body->left + kChatMargin);
    short right = (short)(body->right - kChatMargin);
    short top = (short)(body->top + kChatMargin);
    short bottom = (short)(body->bottom - kChatMargin);
    short input_h;
    short y;
    short pane_left;
    int history = spec && spec->codex;
    int prompt_lines = spec != NULL ? spec->prompt_lines : 1;
    int sidebar_shown = (spec == NULL || spec->sidebar_shown)
        && body->right - body->left >= kChatSidebarMinBodyWidth;
    int i;

    if (prompt_lines < 1) {
        prompt_lines = 1;
    }
    if (prompt_lines > kChatPromptMaxLines) {
        prompt_lines = kChatPromptMaxLines;
    }
    input_h = (short)(kChatInputHeight
                      + (prompt_lines - 1) * kChatLineHeight);

    /* The same column guides align both toolbars, the page and its editor.
       Keep the two navigation actions accessible with the list folded. */
    pane_left = (short)(left + (sidebar_shown
                    ? (right - left >= 740 ? 214 : right - left >= 620 ? 176
                       : kChatSidebarWidth) : kChatNewButtonWidth)
                    + kChatRowGap);
    set_rect(&out->new_button, left, top, pane_left - kChatRowGap,
             top + kChatTopRowHeight);
    set_rect(&out->provider_popup, pane_left, top,
             pane_left + kChatProviderPopupWidth, top + kChatTopRowHeight);
    set_rect(&out->model_popup, out->provider_popup.right + kChatRowGap,
             top, right, top + kChatTopRowHeight);
    y = top + kChatTopRowHeight + kChatRowGap;
    set_rect(&out->sidebar_toggle, out->new_button.right - kChatToggleWidth,
             y, out->new_button.right, y + kChatTopRowHeight);
    set_rect(&out->mode_popup, pane_left, y, pane_left + kChatModePopupWidth,
             y + kChatTopRowHeight);
    set_rect(&out->skills_popup, right - kChatSkillsPopupWidth, y,
             right, y + kChatTopRowHeight);
    set_rect(&out->project_popup, out->mode_popup.right + kChatRowGap, y,
             out->skills_popup.left - kChatRowGap, y + kChatTopRowHeight);
    if (history) {
        out->sidebar_toggle.top = top;
        out->sidebar_toggle.bottom = top + kChatTopRowHeight;
        if (!sidebar_shown) {
            out->sidebar_toggle.left += kChatToggleWidth + kChatRowGap;
            out->sidebar_toggle.right += kChatToggleWidth + kChatRowGap;
            out->provider_popup.left += kChatToggleWidth + kChatRowGap;
        }
        out->new_button.right = out->sidebar_toggle.left - kChatRowGap;
    }
    if (!sidebar_shown) pane_left = left;

    /* Bottom row: the prompt well with Send against the right edge.
       The well is the one rect that grows with its text. */
    set_rect(&out->send_button, right - kChatSendButtonWidth,
             bottom - 5 - kChatTopRowHeight, right, bottom - 5);
    set_rect(&out->input, pane_left,
             (short)(bottom - input_h),
             (short)(out->send_button.left - kChatRowGap), bottom);

    /* The status line sits just above the input row. */
    set_rect(&out->status, pane_left,
             (short)(out->input.top - kChatRowGap - kChatStatusHeight),
             right, (short)(out->input.top - kChatRowGap));
    set_rect(&out->stop_button, right - kChatStopButtonWidth,
             out->status.top, right, out->status.bottom);
    {
        short edge = history ? right : out->stop_button.left - kChatRowGap;
        short row = history ? top : out->status.top;
        set_rect(&out->latest_button, edge - kChatLatestButtonWidth,
                 row, edge, row + kChatTopRowHeight);
        edge = out->latest_button.left - kChatRowGap;
        set_rect(&out->queue_cancel_button, edge - (history ? 68 : kChatQueueCancelWidth),
                 row, edge, row + kChatTopRowHeight);
        out->status.right = (history ? out->stop_button.left
                                     : out->queue_cancel_button.left) - kChatRowGap;
    }

    if (history) {
        set_rect(&out->send_button, right - kChatSendButtonWidth,
                 bottom - kChatTopRowHeight, right, bottom);
        set_rect(&out->stop_button, out->send_button.left - kChatRowGap - kChatStopButtonWidth,
                 out->send_button.top, out->send_button.left - kChatRowGap, bottom);
        set_rect(&out->status, pane_left, out->send_button.top,
                 out->stop_button.left - kChatRowGap, bottom);
        set_rect(&out->input, pane_left, out->status.top - kChatRowGap - input_h,
                 right, out->status.top - kChatRowGap);
    }
    y = (short)(out->sidebar_toggle.bottom + kChatRowGap);
    /* The sidebar, and the transcript starting where it ends. Collapsed,
       every one of its rects is EMPTY rather than off-screen: a draw or
       a hit test that reads a stale slot then lands nowhere, which is
       the failure that shows up as a click doing something invisible. */
    out->sidebar.left = 0;
    out->sidebar.top = 0;
    out->sidebar.right = 0;
    out->sidebar.bottom = 0;
    out->sidebar_visible = 0;
    for (i = 0; i < kChatSidebarRows; ++i) {
        out->sidebar_rows[i].left = 0;
        out->sidebar_rows[i].top = 0;
        out->sidebar_rows[i].right = 0;
        out->sidebar_rows[i].bottom = 0;
    }
    if (sidebar_shown) {
        short list_bottom = bottom;
        int fits;

        set_rect(&out->sidebar, left, y, pane_left - kChatRowGap, list_bottom);
        /* One row of inset at each end, so the frame is not a row's
           top pixel — the rail's own arithmetic. */
        fits = (list_bottom - y - 4) / kChatSidebarRowHeight;
        if (fits < 0) {
            fits = 0;
        }
        if (fits > kChatSidebarRows) {
            fits = kChatSidebarRows;
        }
        out->sidebar_visible = fits;
        for (i = 0; i < fits; ++i) {
            set_rect(&out->sidebar_rows[i],
                     (short)(out->sidebar.left + 1),
                     (short)(y + 2 + i * kChatSidebarRowHeight),
                     (short)(out->sidebar.right - 1),
                     (short)(y + 2 + (i + 1) * kChatSidebarRowHeight));
        }
    }

    /* The transcript takes what remains, scrollbar flush right. The
       classic inset: the bar overlaps the pane frame by one pixel. */
    set_rect(&out->transcript, pane_left, y,
             (short)(right - kChatScrollBarWidth + 1),
             (short)((history ? out->input.top : out->status.top) - kChatRowGap));
    set_rect(&out->scrollbar,
             (short)(out->transcript.right - 1), y,
             right, out->transcript.bottom);
}

int chat_layout_sidebar_row_at(const ChatLayoutRects *r, short h, short v)
{
    int i;

    if (r == NULL) {
        return -1;
    }
    for (i = 0; i < r->sidebar_visible && i < kChatSidebarRows; ++i) {
        const Rect *row = &r->sidebar_rows[i];

        if (h >= row->left && h < row->right
            && v >= row->top && v < row->bottom) {
            return i;
        }
    }
    return -1;
}

int chat_layout_visible_lines(const ChatLayoutRects *r)
{
    int height = r->transcript.bottom - r->transcript.top - 8;

    if (height < kChatLineHeight) {
        return 1;
    }
    return height / kChatLineHeight;
}
