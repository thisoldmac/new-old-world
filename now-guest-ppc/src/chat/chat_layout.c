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
    short preferred_width = spec ? spec->sidebar_width : 0;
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
    if (sidebar_shown && preferred_width >= 150) {
        short max = right - left - 416;
        if (max < 150) max = 150;
        pane_left = left + (preferred_width > max ? max : preferred_width) + kChatRowGap;
    }
    {
        short toggle = sidebar_shown ? pane_left - kChatRowGap - kChatToggleWidth
                                     : pane_left;
        short heading = sidebar_shown ? pane_left : toggle + kChatToggleWidth + kChatRowGap;
        short edge = right;
        set_rect(&out->new_button, left, top, toggle - kChatRowGap, top + kChatTopRowHeight);
        set_rect(&out->sidebar_toggle, toggle, top, toggle + kChatToggleWidth, top + kChatTopRowHeight);
        if (!history) {
            set_rect(&out->stop_button, right - kChatStopButtonWidth, top, right, top + kChatTopRowHeight);
            edge = out->stop_button.left - kChatRowGap;
        }
        set_rect(&out->latest_button, edge - kChatLatestButtonWidth, top, edge, top + kChatTopRowHeight);
        edge = out->latest_button.left - kChatRowGap;
        set_rect(&out->queue_cancel_button, edge - (history ? 68 : kChatQueueCancelWidth),
                 top, edge, top + kChatTopRowHeight);
        edge = out->queue_cancel_button.left - kChatRowGap;
        set_rect(&out->status, heading, top, edge,
                 top + kChatTopRowHeight);
    }
    if (!sidebar_shown) pane_left = left;
    /* Both faces of the toolbar have the same leading and trailing actions.
       The editor never shifts when the user checks a project or provider. */
    {
        short row = bottom - kChatTopRowHeight;
        short start = pane_left + 56 + kChatRowGap;
        short end = right - kChatSendButtonWidth - kChatRowGap;
        short provider = (end - start - kChatSkillsPopupWidth - 2 * kChatRowGap) / 2;
        if (provider > kChatProviderPopupWidth) provider = kChatProviderPopupWidth;
        set_rect(&out->more_button, pane_left, row, start - kChatRowGap, bottom);
        set_rect(&out->send_button, right - kChatSendButtonWidth, row, right, bottom);
        set_rect(&out->mode_popup, end - (history ? 96 : kChatModePopupWidth), row, end, bottom);
        set_rect(&out->model_popup, start, row, out->mode_popup.left - kChatRowGap, bottom);
        set_rect(&out->provider_popup, start, row, start + provider, bottom);
        set_rect(&out->skills_popup, end - kChatSkillsPopupWidth, row, end, bottom);
        set_rect(&out->project_popup, out->provider_popup.right + kChatRowGap, row,
                 out->skills_popup.left - kChatRowGap, bottom);
        set_rect(&out->effort_popup, out->mode_popup.left - 106, row,
                 out->mode_popup.left - kChatRowGap, bottom);
        if (history) {
            out->model_popup.right = out->effort_popup.left - kChatRowGap;
            out->model_popup.left = pane_left;
            out->stop_button = out->send_button;
        }
        /* Keep the project and model together under the prompt. Wrap
           that pair before either native popup loses its readable title. */
        if (out->model_popup.right - out->model_popup.left < 360) {
            row -= kChatTopRowHeight + kChatRowGap;
            set_rect(&out->destination, pane_left, row, pane_left + 196, row + kChatTopRowHeight);
            set_rect(&out->model_popup, out->destination.right + kChatRowGap, row,
                     right, row + kChatTopRowHeight);
        } else {
            set_rect(&out->destination, out->model_popup.left, row,
                     out->model_popup.left + 196, bottom);
            out->model_popup.left = out->destination.right + kChatRowGap;
        }
        set_rect(&out->input, pane_left, row - kChatRowGap - input_h, right, row - kChatRowGap);
    }
    y = top + kChatTopRowHeight + kChatRowGap;
    /* The sidebar, and the transcript starting where it ends. Collapsed,
       every one of its rects is EMPTY rather than off-screen: a draw or
       a hit test that reads a stale slot then lands nowhere, which is
       the failure that shows up as a click doing something invisible. */
    set_rect(&out->harness, 0, 0, 0, 0);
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

        set_rect(&out->harness, left, y, pane_left - kChatRowGap, y + kChatTopRowHeight);
        y += kChatTopRowHeight + kChatRowGap;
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

    y = top + kChatTopRowHeight + kChatRowGap;
    /* The transcript takes what remains, scrollbar flush right. The
       classic inset: the bar overlaps the pane frame by one pixel. */
    set_rect(&out->transcript, pane_left, y,
             (short)(right - kChatScrollBarWidth + 1),
             (short)(out->input.top - kChatRowGap));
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

void chat_layout_panel(ChatLayoutRects *r, ChatPanel *p, Boolean expanded)
{
    int left = r->transcript.left, right = r->scrollbar.right;
    int bottom = r->transcript.bottom, y = bottom - 26;
    int available = bottom - r->transcript.top - 48 - 54;
    p->rows = expanded ? 8 : 2;
    if (p->rows * 13 > available) p->rows = available / 13;
    if (p->rows < 1) p->rows = 1;
    set_rect(&p->frame, left, bottom - 54 - p->rows * 13, right, bottom);
    set_rect(&p->detail, left + 6, y, left + 84, y + 20);
    set_rect(&p->accept, right - 78, y, right - 6, y + 20);
    set_rect(&p->decline, right - 151, y, right - 84, y + 20);
    set_rect(&p->choices, left + 90, y, right - 157, y + 20);
    r->transcript.bottom = r->scrollbar.bottom = p->frame.top - kChatRowGap;
}
