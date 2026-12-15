#include "CandidateWindow.h"

#include <commctrl.h>

#include <algorithm>

#include "Helper.h"

namespace tf {

namespace {

const wchar_t kClassName[] = L"TypeflyCandidateWindow";
constexpr UINT_PTR kBubbleTimer = 1;

// 颜色（浅色）
const COLORREF kBackground = RGB(255, 255, 255);
const COLORREF kBorder = RGB(210, 210, 214);
const COLORREF kText = RGB(28, 28, 30);
const COLORREF kSecondary = RGB(120, 120, 128);
const COLORREF kAccent = RGB(37, 99, 235);
const COLORREF kChipBg = RGB(226, 236, 255);
const COLORREF kError = RGB(200, 40, 40);
const COLORREF kButtonBg = RGB(242, 242, 247);

UINT dpiOf(HWND hwnd) {
    using Fn = UINT(WINAPI*)(HWND);
    static Fn fn = reinterpret_cast<Fn>(GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetDpiForWindow"));
    if (fn && hwnd) {
        UINT d = fn(hwnd);
        if (d) return d;
    }
    HDC dc = GetDC(nullptr);
    UINT d = UINT(GetDeviceCaps(dc, LOGPIXELSY));
    ReleaseDC(nullptr, dc);
    return d ? d : 96;
}

HFONT makeFont(int px, int weight) {
    return CreateFontW(-px, 0, 0, 0, weight, FALSE, FALSE, FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Microsoft YaHei UI");
}

SIZE measure(HDC dc, HFONT font, const std::wstring& s) {
    HGDIOBJ old = SelectObject(dc, font);
    SIZE sz{0, 0};
    GetTextExtentPoint32W(dc, s.c_str(), int(s.size()), &sz);
    SelectObject(dc, old);
    return sz;
}

void drawText(HDC dc, HFONT font, COLORREF color, int x, int y, const std::wstring& s) {
    HGDIOBJ old = SelectObject(dc, font);
    SetTextColor(dc, color);
    TextOutW(dc, x, y, s.c_str(), int(s.size()));
    SelectObject(dc, old);
}

}  // namespace

void unregisterCandidateClass() { UnregisterClassW(kClassName, g_hInst); }

namespace {

void registerClass() {
    static bool done = false;
    if (done) return;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_DROPSHADOW | CS_IME;
    wc.lpfnWndProc = DefWindowProcW;   // 真正的处理在 CandidateWindow::wndProc（创建时换上）
    wc.hInstance = g_hInst;
    wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
    wc.lpszClassName = kClassName;
    if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) done = true;
}

}  // namespace

RECT fallbackCaretRect() {
    RECT rc{0, 0, 0, 0};
    GUITHREADINFO gti{};
    gti.cbSize = sizeof(gti);
    if (GetGUIThreadInfo(GetCurrentThreadId(), &gti) && gti.hwndCaret) {
        rc = gti.rcCaret;
        MapWindowPoints(gti.hwndCaret, nullptr, reinterpret_cast<POINT*>(&rc), 2);
        return rc;
    }
    POINT pt;
    GetCursorPos(&pt);
    rc = {pt.x, pt.y, pt.x, pt.y + 20};
    return rc;
}

bool CandidateWindow::ensureWindow() {
    if (hwnd_ && IsWindow(hwnd_)) return true;
    registerClass();
    hwnd_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kClassName, L"", WS_POPUP, 0, 0, 10,
                            10, nullptr, nullptr, g_hInst, nullptr);
    if (!hwnd_) return false;
    SetWindowLongPtrW(hwnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    SetWindowLongPtrW(hwnd_, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&CandidateWindow::wndProc));
    // 鼠标停在「译」「润」上：提示全名和快捷键
    INITCOMMONCONTROLSEX icc{sizeof(icc), ICC_WIN95_CLASSES};
    InitCommonControlsEx(&icc);
    tip_ = CreateWindowExW(WS_EX_TOPMOST | WS_EX_NOACTIVATE, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_NOPREFIX | TTS_ALWAYSTIP,
                           CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, hwnd_, nullptr, g_hInst, nullptr);
    tipCount_ = 0;
    // Windows 11：圆角
    if (HMODULE dwm = LoadLibraryW(L"dwmapi.dll")) {
        using Fn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
        if (auto fn = reinterpret_cast<Fn>(GetProcAddress(dwm, "DwmSetWindowAttribute"))) {
            DWORD round = 3;   // DWMWCP_ROUNDSMALL
            fn(hwnd_, 33, &round, sizeof(round));   // DWMWA_WINDOW_CORNER_PREFERENCE
        }
        FreeLibrary(dwm);
    }
    return true;
}

void CandidateWindow::show(const typefly::PanelModel& m, const RECT& rc) {
    if (!m.visible) { hide(); return; }
    if (!ensureWindow()) return;
    KillTimer(hwnd_, kBubbleTimer);
    mode_ = Panel;
    pinyin_ = utf16(m.pinyin);
    chip_ = utf16(m.chip);
    sentence_ = utf16(m.sentence);
    preview_ = utf16(m.preview);
    message_ = utf16(m.message);
    isError_ = m.isError;
    items_.clear();
    for (const auto& s : m.items) items_.push_back(utf16(s));
    const Prefs& prefs = Prefs::current();
    keys_ = prefs.barKeys;
    size_ = prefs.barSize;
    lastRc_ = rc;
    buttons_.clear();
    for (const auto& a : m.actions) {
        // 翻译、润色按钮默认不显示（用翻译键、润色键，默认 Alt+1…9、Alt+`）；设置里打开「显示翻译按钮」才有
        if ((a.id.rfind("translate", 0) == 0 || a.id == "polish") && !prefs.barActions) continue;
        std::wstring full = utf16(a.label), key = utf16(a.key);
        std::wstring tip = key.empty() ? full : full + L" · " + key;
        // 小候选条：「译」「润」两个小按钮，全名和快捷键放在鼠标提示里
        std::wstring label = full;
        if (!keys_ && a.id.rfind("translate", 0) == 0 && !m.items.empty()) label = full.rfind(L"回复", 0) == 0 ? L"回复" : L"译";
        if (!keys_ && a.id == "polish" && !m.items.empty()) label = L"润";
        buttons_.push_back({a.id, label, keys_ ? key : L"", RECT{}, tip});
    }
    modes_.clear();
    if (prefs.barModes)
    for (const auto& t : m.modes) {   // 中 繁 日 英 韩 俄 越 泰 西 法 德
        typefly::InputMode x;
        if (typefly::inputModeFromTag(t, x)) modes_.push_back({"mode:" + t, utf16(typefly::inputModeShort(x)), L"", RECT{}});
    }
    currentMode_ = m.currentMode;
    segments_.clear();
    for (const auto& x : m.segments) segments_.push_back(utf16(x));
    focus_ = m.focusSegment;
    highlight_ = m.highlight;
    page_ = m.page;
    pages_ = m.pages;
    place(rc);
}

void CandidateWindow::bubble(const std::wstring& text, const RECT& rc) {
    if (!ensureWindow()) return;
    mode_ = Bubble;
    bubbleText_ = text;
    place(rc);
    SetTimer(hwnd_, kBubbleTimer, 1000, nullptr);   // 连按 Shift：同一个提示换字、重新计时
}

bool CandidateWindow::showingPanel() const { return hwnd_ && IsWindowVisible(hwnd_) && mode_ == Panel; }

std::string CandidateWindow::hitTest(POINT pt) const {
    if (mode_ != Panel) return "";
    for (const auto& b : buttons_)
        if (PtInRect(&b.rc, pt)) return b.id;
    for (const auto& b : modes_)
        if (PtInRect(&b.rc, pt)) return b.id;
    for (size_t i = 0; i < segRects_.size(); i++)
        if (PtInRect(&segRects_[i], pt)) return "seg:" + std::to_string(i);
    if (!segments_.empty() && PtInRect(&shrinkRect_, pt)) return "seg:shrink";
    if (!segments_.empty() && PtInRect(&growRect_, pt)) return "seg:grow";
    if (!modesOpen_ && modes_.size() > 1 && PtInRect(&modesChip_, pt)) return "modes:open";
    for (size_t i = 0; i < itemRects_.size(); i++)
        if (PtInRect(&itemRects_[i], pt)) return "pick:" + std::to_string(i);
    if (pages_ > 1 && PtInRect(&prevRect_, pt)) return "page:prev";
    if (pages_ > 1 && PtInRect(&nextRect_, pt)) return "page:next";
    return "";
}

void CandidateWindow::notice(const std::wstring& title, const std::wstring& text, const RECT& rc, int ms, const std::wstring& detail) {
    if (!ensureWindow()) return;
    mode_ = Notice;
    noticeTitle_ = title;
    noticeText_ = text;
    noticeDetail_ = detail;
    place(rc);
    SetTimer(hwnd_, kBubbleTimer, UINT(ms), nullptr);
}

void CandidateWindow::hide() {
    modesOpen_ = false;
    if (hwnd_ && IsWindowVisible(hwnd_)) ShowWindow(hwnd_, SW_HIDE);
}

void CandidateWindow::destroy() {
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

void CandidateWindow::place(const RECT& rc) {
    // 先挪到光标那里，才知道这块屏幕的缩放
    SetWindowPos(hwnd_, HWND_TOPMOST, rc.left, rc.bottom, 0, 0, SWP_NOACTIVATE | SWP_NOSIZE);
    HDC dc = GetDC(hwnd_);
    SIZE size = layout(dc, false);
    ReleaseDC(hwnd_, dc);
    float f = dpiOf(hwnd_) / 96.0f;
    int gap = int(4 * f);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    POINT pt{rc.left, rc.bottom};
    GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &mi);
    RECT work = mi.rcWork;
    int x = rc.left;
    int y = rc.bottom + gap;
    if (y + size.cy > work.bottom) y = rc.top - gap - size.cy;   // 下面放不下：放到上面
    if (x + size.cx > work.right) x = work.right - size.cx;
    if (x < work.left) x = work.left;
    if (y < work.top) y = work.top;
    SetWindowPos(hwnd_, HWND_TOPMOST, x, y, size.cx, size.cy, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    InvalidateRect(hwnd_, nullptr, FALSE);
    updateTips();
}

void CandidateWindow::updateTips() {
    if (!tip_) return;
    for (int i = 0; i < tipCount_; i++) {
        TTTOOLINFOW ti{};
        ti.cbSize = TTTOOLINFOW_V2_SIZE;
        ti.hwnd = hwnd_;
        ti.uId = UINT_PTR(i + 1);
        SendMessageW(tip_, TTM_DELTOOLW, 0, LPARAM(&ti));
    }
    tipCount_ = 0;
    if (mode_ != Panel) return;
    for (auto& b : buttons_) {
        if (b.tip.empty() || (b.tip == b.label)) continue;
        TTTOOLINFOW ti{};
        ti.cbSize = TTTOOLINFOW_V2_SIZE;
        ti.uFlags = TTF_SUBCLASS;
        ti.hwnd = hwnd_;
        ti.uId = UINT_PTR(++tipCount_);
        ti.rect = b.rc;
        ti.hinst = g_hInst;
        ti.lpszText = const_cast<wchar_t*>(b.tip.c_str());
        SendMessageW(tip_, TTM_ADDTOOLW, 0, LPARAM(&ti));
    }
}

namespace {

/// 自动换行的一段字：量出宽 w 时的高度；draw 时画在 (x, y)。maxH > 0 且放不下时只露出最后几行（停在最新的字上）
int wrapped(HDC dc, HFONT font, COLORREF color, const std::wstring& text, int x, int y, int w, int maxH, bool draw) {
    HGDIOBJ old = SelectObject(dc, font);
    RECT r{0, 0, w, 0};
    DrawTextW(dc, text.c_str(), int(text.size()), &r, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
    int h = r.bottom;
    int shown = maxH > 0 && h > maxH ? maxH : h;
    if (draw) {
        SaveDC(dc);
        IntersectClipRect(dc, x, y, x + w, y + shown);
        RECT out{x, y - (h - shown), x + w, y + shown};
        SetTextColor(dc, color);
        DrawTextW(dc, text.c_str(), int(text.size()), &out, DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
        RestoreDC(dc, -1);
    }
    SelectObject(dc, old);
    return shown;
}

int textWidth(HDC dc, HFONT font, const std::wstring& text, int w) {
    HGDIOBJ old = SelectObject(dc, font);
    RECT r{0, 0, w, 0};
    DrawTextW(dc, text.c_str(), int(text.size()), &r, DT_CALCRECT | DT_WORDBREAK | DT_NOPREFIX | DT_EDITCONTROL);
    SelectObject(dc, old);
    return r.right;
}

}  // namespace

/// 算大小（draw = false）或画出来
SIZE CandidateWindow::layout(HDC dc, bool draw) {
    // 候选条的大小（设置 › 候选条：小 中 大，默认小，和系统输入法的候选框差不多）
    float f = dpiOf(hwnd_) / 96.0f * (mode_ == Panel ? (size_ == 2 ? 1.3f : size_ == 1 ? 1.15f : 1.0f) : 1.0f);
    auto px = [f](float v) { return int(v * f + 0.5f); };
    const int pad = px(mode_ == Panel ? 7 : 10);   // 候选条比提示卡片紧一些
    SetBkMode(dc, TRANSPARENT);

    if (mode_ == Bubble) {
        HFONT big = makeFont(px(22), FW_SEMIBOLD);
        SIZE t = measure(dc, big, bubbleText_);
        SIZE out{t.cx + pad * 3, t.cy + pad * 2};
        if (draw) drawText(dc, big, kText, (out.cx - t.cx) / 2, pad, bubbleText_);
        DeleteObject(big);
        return out;
    }

    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    GetMonitorInfoW(MonitorFromWindow(hwnd_, MONITOR_DEFAULTTONEAREST), &mi);
    const int screenW = mi.rcWork.right - mi.rcWork.left, screenH = mi.rcWork.bottom - mi.rcWork.top;

    if (mode_ == Notice) {
        HFONT titleFont = makeFont(px(12), FW_NORMAL);
        HFONT body = makeFont(px(15), FW_NORMAL);
        HFONT detailFont = makeFont(px(13), FW_NORMAL);
        // 先按 440 宽排；太高就加宽，直到放得下（最宽屏幕的 90%）：长文整段显示，不截断
        int maxW = px(440);
        auto height = [&](int w) {
            int h = wrapped(dc, body, kText, noticeText_, 0, 0, w, 0, false);
            if (!noticeDetail_.empty()) h += px(8) + wrapped(dc, detailFont, kSecondary, noticeDetail_, 0, 0, w, 0, false);
            return h;
        };
        while (height(maxW) > screenH * 6 / 10 && maxW < screenW * 9 / 10) maxW = std::min(screenW * 9 / 10, maxW + px(160));
        int bodyW = std::max(textWidth(dc, body, noticeText_, maxW),
                             noticeDetail_.empty() ? 0 : textWidth(dc, detailFont, noticeDetail_, maxW));
        int x = pad + px(2), y = pad, width = bodyW;
        if (!noticeTitle_.empty()) {
            SIZE t = measure(dc, titleFont, noticeTitle_);
            if (draw) drawText(dc, titleFont, kSecondary, x, y, noticeTitle_);
            width = std::max<int>(width, std::min<int>(t.cx, maxW));
            y += t.cy + px(4);
        }
        y += wrapped(dc, body, kText, noticeText_, x, y, maxW, 0, draw);
        if (!noticeDetail_.empty()) {
            y += px(8);
            y += wrapped(dc, detailFont, kSecondary, noticeDetail_, x, y, maxW, 0, draw);
        }
        DeleteObject(titleFont);
        DeleteObject(body);
        DeleteObject(detailFont);
        return SIZE{width + pad * 2 + px(4), y + pad};
    }

    HFONT small = makeFont(px(12), FW_NORMAL);
    HFONT word = makeFont(px(15), FW_NORMAL);
    HFONT num = makeFont(px(11), FW_NORMAL);
    const int pad2 = pad;
    int y = pad2;
    int width = 0;
    bool buttonsInline = false;

    segRects_.clear();
    shrinkRect_ = growRect_ = RECT{};
    if (!segments_.empty()) {
        // 日文变换：一段一个按钮（正在改的那段蓝底白字），后面 ◀ ▶ 缩短 / 加长这段
        HFONT segFont = makeFont(px(16), FW_NORMAL);
        int x = pad;
        int rowH = measure(dc, segFont, L"中").cy + px(8);
        auto box = [&](const RECT& r, COLORREF bg) {
            HBRUSH b = CreateSolidBrush(bg);
            HGDIOBJ oldB = SelectObject(dc, b);
            HGDIOBJ oldP = SelectObject(dc, GetStockObject(NULL_PEN));
            RoundRect(dc, r.left, r.top, r.right, r.bottom, px(8), px(8));
            SelectObject(dc, oldP);
            SelectObject(dc, oldB);
            DeleteObject(b);
        };
        if (!chip_.empty()) {
            SIZE c = measure(dc, small, chip_);
            int w = c.cx + px(12);
            if (draw) {
                box(RECT{x, y + (rowH - c.cy) / 2 - px(1), x + w, y + (rowH + c.cy) / 2 + px(2)}, kChipBg);
                drawText(dc, small, kAccent, x + px(6), y + (rowH - c.cy) / 2, chip_);
            }
            x += w + px(8);
        }
        for (size_t i = 0; i < segments_.size(); i++) {
            SIZE t = measure(dc, segFont, segments_[i]);
            RECT r{x, y, x + t.cx + px(14), y + rowH};
            segRects_.push_back(r);
            bool on = int(i) == focus_;
            if (draw) {
                box(r, on ? kAccent : kButtonBg);
                drawText(dc, segFont, on ? RGB(255, 255, 255) : kText, r.left + px(7), y + (rowH - t.cy) / 2, segments_[i]);
            }
            x = r.right + px(3);
        }
        x += px(6);
        int bw = px(26);
        shrinkRect_ = RECT{x, y, x + bw, y + rowH};
        growRect_ = RECT{x + bw + px(3), y, x + bw * 2 + px(3), y + rowH};
        if (draw) {
            for (const RECT* r : {&shrinkRect_, &growRect_}) {
                box(*r, kButtonBg);
                const wchar_t* t = r == &shrinkRect_ ? L"◀" : L"▶";
                SIZE ts = measure(dc, small, t);
                drawText(dc, small, kText, r->left + (bw - ts.cx) / 2, y + (rowH - ts.cy) / 2, t);
            }
        }
        x = growRect_.right;
        width = std::max<int>(width, x - pad);
        y += rowH + px(6);
        DeleteObject(segFont);
    } else if (!chip_.empty() || !pinyin_.empty()) {
        int x = pad;
        int rowH = measure(dc, small, L"中").cy;
        if (!chip_.empty()) {
            SIZE c = measure(dc, small, chip_);
            int w = c.cx + px(12);
            if (draw) {
                HBRUSH b = CreateSolidBrush(kChipBg);
                HGDIOBJ oldB = SelectObject(dc, b);
                HGDIOBJ oldP = SelectObject(dc, GetStockObject(NULL_PEN));
                RoundRect(dc, x, y - px(1), x + w, y + rowH + px(2), px(8), px(8));
                SelectObject(dc, oldP);
                SelectObject(dc, oldB);
                DeleteObject(b);
                drawText(dc, small, kAccent, x + px(6), y, chip_);
            }
            x += w + px(8);
        }
        if (!pinyin_.empty()) {
            SIZE s = measure(dc, small, pinyin_);
            if (draw) drawText(dc, small, kSecondary, x + (chip_.empty() ? px(4) : 0), y, pinyin_);
            x += s.cx + px(4);
        }
        width = std::max<int>(width, x - pad);
        y += rowH + px(6);
    }

    itemRects_.clear();
    if (!items_.empty()) {
        int x = pad;
        int rowH = measure(dc, word, L"中").cy + px(6);
        for (size_t i = 0; i < items_.size(); i++) {
            std::wstring n = std::to_wstring(i + 1);
            SIZE ns = measure(dc, num, n);
            SIZE ws = measure(dc, word, items_[i]);
            int itemW = px(5) + ns.cx + px(3) + ws.cx + px(5);
            itemRects_.push_back(RECT{x, y, x + itemW, y + rowH});
            if (draw) {
                bool hl = int(i) == highlight_;
                if (hl) {
                    HBRUSH b = CreateSolidBrush(kAccent);
                    HGDIOBJ oldB = SelectObject(dc, b);
                    HGDIOBJ oldP = SelectObject(dc, GetStockObject(NULL_PEN));
                    RoundRect(dc, x, y, x + itemW, y + rowH, px(8), px(8));
                    SelectObject(dc, oldP);
                    SelectObject(dc, oldB);
                    DeleteObject(b);
                }
                int wy = y + (rowH - ws.cy) / 2;
                drawText(dc, num, hl ? RGB(220, 230, 255) : kSecondary, x + px(5), wy + (ws.cy - ns.cy) - px(2), n);
                drawText(dc, word, hl ? RGB(255, 255, 255) : kText, x + px(5) + ns.cx + px(3), wy, items_[i]);
            }
            x += itemW + px(2);
        }
        // 不止一页：右边「‹ 2/6 ›」，点了翻页（键盘 ↓ ↑ / PageDown PageUp 也行）
        prevRect_ = nextRect_ = RECT{};
        if (pages_ > 1) {
            x += px(6);
            int bw = px(24);
            std::wstring pg = std::to_wstring(page_ + 1) + L"/" + std::to_wstring(pages_);
            SIZE ps = measure(dc, num, pg);
            prevRect_ = RECT{x, y, x + bw, y + rowH};
            nextRect_ = RECT{x + bw + ps.cx + px(4), y, x + bw * 2 + ps.cx + px(4), y + rowH};
            if (draw) {
                auto arrow = [&](const RECT& r, const wchar_t* t, bool on) {
                    HBRUSH b = CreateSolidBrush(kButtonBg);
                    HGDIOBJ oldB = SelectObject(dc, b);
                    HGDIOBJ oldP = SelectObject(dc, GetStockObject(NULL_PEN));
                    RoundRect(dc, r.left, r.top + px(3), r.right, r.bottom - px(3), px(8), px(8));
                    SelectObject(dc, oldP);
                    SelectObject(dc, oldB);
                    DeleteObject(b);
                    SIZE ts = measure(dc, word, t);
                    drawText(dc, word, on ? kText : kSecondary, r.left + (bw - ts.cx) / 2, r.top + (rowH - ts.cy) / 2, t);
                };
                arrow(prevRect_, L"‹", page_ > 0);
                drawText(dc, num, kSecondary, prevRect_.right + px(2), y + (rowH - ps.cy) / 2, pg);
                arrow(nextRect_, L"›", page_ + 1 < pages_);
            }
            x = nextRect_.right;
        }
        // 同一行接着放：细分隔线 + 语言按钮 + 「译」「润」（不另起一行，候选条矮一半）
        if (!buttons_.empty() || !modes_.empty()) {
            x += px(8);
            if (draw) {
                HPEN pen = CreatePen(PS_SOLID, 1, kBorder);
                HGDIOBJ oldP = SelectObject(dc, pen);
                MoveToEx(dc, x, y + px(5), nullptr);
                LineTo(dc, x, y + rowH - px(5));
                SelectObject(dc, oldP);
                DeleteObject(pen);
            }
            x += px(8);
            int bh = rowH - px(6);
            drawButtons(dc, draw, x, y + px(3), bh, f);
            buttonsInline = true;
        }
        width = std::max<int>(width, x - pad);
        y += rowH + px(3);
    }

    if (!sentence_.empty()) {
        // 「输入框」：整段自动换行；很长时停在最新的字上
        HFONT sf = makeFont(px(15), FW_NORMAL);
        int w = std::min(px(520), screenW * 8 / 10);
        int tw = textWidth(dc, sf, sentence_, w);
        int h = wrapped(dc, sf, kText, sentence_, pad + px(4), y, w, screenH * 4 / 10, draw);
        DeleteObject(sf);
        width = std::max<int>(width, tw + px(4));
        y += h + px(8);
    }

    if (!preview_.empty()) {
        // 选字就翻译 / 正在翻的译文：自动换行，蓝色
        HFONT pf = makeFont(px(15), FW_NORMAL);
        int w = std::min(px(520), screenW * 8 / 10);
        int tw = textWidth(dc, pf, preview_, w);
        int h = wrapped(dc, pf, kAccent, preview_, pad + px(4), y, w, screenH * 3 / 10, draw);
        DeleteObject(pf);
        width = std::max<int>(width, tw + px(4));
        y += h + px(8);
    }

    if (!message_.empty()) {
        SIZE s = measure(dc, small, message_);
        if (draw) drawText(dc, small, isError_ ? kError : kText, pad + px(4), y, message_);
        width = std::max<int>(width, s.cx + px(4));
        y += s.cy + px(6);
    }

    if ((!buttons_.empty() || !modes_.empty()) && !buttonsInline) {
        // 只有按钮的时候（刚上屏的这句、选中的文字）：一行小按钮
        HFONT label = makeFont(px(13), FW_NORMAL);
        int h = measure(dc, label, L"中").cy + px(8);
        DeleteObject(label);
        int x = pad;
        drawButtons(dc, draw, x, y, h, f);
        width = std::max<int>(width, x - px(6) - pad);
        y += h + px(3);
    }

    DeleteObject(small);
    DeleteObject(word);
    DeleteObject(num);
    return SIZE{std::max<int>(width + pad2 * 2, px(60)), y + pad2};
}

void CandidateWindow::drawButtons(HDC dc, bool draw, int& x, int y, int h, float f) {
    auto px = [f](float v) { return int(v * f + 0.5f); };
    HFONT label = makeFont(px(13), FW_NORMAL);
    HFONT keyFont = makeFont(px(10), FW_NORMAL);
    auto pill = [&](const RECT& r, COLORREF bg) {
        HBRUSH br = CreateSolidBrush(bg);
        HGDIOBJ oldB = SelectObject(dc, br);
        HGDIOBJ oldP = SelectObject(dc, GetStockObject(NULL_PEN));
        RoundRect(dc, r.left, r.top, r.right, r.bottom, px(8), px(8));
        SelectObject(dc, oldP);
        SelectObject(dc, oldB);
        DeleteObject(br);
    };
    modesChip_ = RECT{};
    if (modes_.size() > 1 && !modesOpen_) {
        // 语言：平常只有一个小按钮（现在的「中」），点开才显示 中 日 英
        std::wstring cur;
        for (const auto& b : modes_)
            if (b.id == "mode:" + currentMode_) cur = b.label;
        if (cur.empty()) cur = modes_[0].label;
        SIZE ls = measure(dc, label, cur);
        int w = ls.cx + px(16);
        modesChip_ = RECT{x, y, x + w, y + h};
        for (auto& b : modes_) b.rc = RECT{};
        if (draw) {
            pill(modesChip_, kButtonBg);
            drawText(dc, label, kAccent, x + px(6), y + (h - ls.cy) / 2, cur);
            drawText(dc, keyFont, kSecondary, x + px(8) + ls.cx, y + (h - ls.cy) / 2 + px(2), L"▾");
        }
        x += w + px(6);
    } else if (!modes_.empty()) {
        int seg = px(24);
        int total = seg * int(modes_.size());
        if (draw) pill(RECT{x, y, x + total, y + h}, kButtonBg);
        for (size_t i = 0; i < modes_.size(); i++) {
            auto& b = modes_[i];
            int sx = x + seg * int(i);
            b.rc = RECT{sx, y, sx + seg, y + h};
            bool on = b.id == "mode:" + currentMode_;
            if (draw) {
                if (on) pill(RECT{sx + px(2), y + px(2), sx + seg - px(2), y + h - px(2)}, kAccent);
                SIZE ls = measure(dc, label, b.label);
                drawText(dc, label, on ? RGB(255, 255, 255) : kText, sx + (seg - ls.cx) / 2, y + (h - ls.cy) / 2, b.label);
            }
        }
        x += total + px(6);
    }
    for (size_t i = 0; i < buttons_.size(); i++) {
        auto& b = buttons_[i];
        SIZE ls = measure(dc, label, b.label);
        SIZE ks = measure(dc, keyFont, b.key);
        int w = px(8) + ls.cx + (b.key.empty() ? 0 : px(5) + ks.cx) + px(8);
        b.rc = RECT{x, y, x + w, y + h};
        if (draw) {
            bool primary = i == 0;
            pill(b.rc, primary ? kChipBg : kButtonBg);
            drawText(dc, label, primary ? kAccent : kText, x + px(8), y + (h - ls.cy) / 2, b.label);
            if (!b.key.empty()) drawText(dc, keyFont, kSecondary, x + px(8) + ls.cx + px(5), y + (h - ks.cy) / 2 + px(1), b.key);
        }
        x += w + px(5);
    }
    DeleteObject(label);
    DeleteObject(keyFont);
}

LRESULT CALLBACK CandidateWindow::wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto* self = reinterpret_cast<CandidateWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_SETCURSOR:
        if (self && LOWORD(lp) == HTCLIENT) {
            POINT pt;
            GetCursorPos(&pt);
            ScreenToClient(hwnd, &pt);
            if (!self->hitTest(pt).empty()) {
                SetCursor(LoadCursorW(nullptr, MAKEINTRESOURCEW(32649)));   // 手形
                return TRUE;
            }
        }
        break;
    case WM_LBUTTONDOWN:
        if (self && self->onAction) {
            POINT pt{short(LOWORD(lp)), short(HIWORD(lp))};
            std::string id = self->hitTest(pt);
            if (id == "modes:open") {   // 语言按钮：就地展开 中 日 英
                self->modesOpen_ = true;
                self->place(self->lastRc_);
                return 0;
            }
            if (id.rfind("mode:", 0) == 0) self->modesOpen_ = false;
            if (!id.empty()) {
                auto cb = self->onAction;   // 回调里可能重画、换按钮
                cb(id);
            }
        }
        return 0;
    case WM_TIMER:
        if (wp == kBubbleTimer) {
            KillTimer(hwnd, kBubbleTimer);
            if (self && self->mode_ != Panel) ShowWindow(hwnd, SW_HIDE);
        }
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC dc = BeginPaint(hwnd, &ps);
        RECT rc;
        GetClientRect(hwnd, &rc);
        // 先画到内存里再一次贴上，免得闪
        HDC mem = CreateCompatibleDC(dc);
        HBITMAP bmp = CreateCompatibleBitmap(dc, rc.right, rc.bottom);
        HGDIOBJ oldBmp = SelectObject(mem, bmp);
        HBRUSH bg = CreateSolidBrush(kBackground);
        FillRect(mem, &rc, bg);
        DeleteObject(bg);
        HBRUSH border = CreateSolidBrush(kBorder);
        FrameRect(mem, &rc, border);
        DeleteObject(border);
        if (self) self->layout(mem, true);
        BitBlt(dc, 0, 0, rc.right, rc.bottom, mem, 0, 0, SRCCOPY);
        SelectObject(mem, oldBmp);
        DeleteObject(bmp);
        DeleteDC(mem);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_NCDESTROY:
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        break;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

}  // namespace tf
