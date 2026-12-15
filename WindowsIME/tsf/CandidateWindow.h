// 候选条：光标下面的小窗口（拼音、候选、提示），以及切中英时的「中 / 英」小提示
#pragma once
#include <functional>
#include <string>
#include <vector>

#include "../core/ImeCore.h"
#include "Globals.h"

namespace tf {

class CandidateWindow {
public:
    ~CandidateWindow() { destroy(); }
    /// rc：下划线里的字（或光标）在屏幕上的位置
    void show(const typefly::PanelModel& model, const RECT& rc);
    void bubble(const std::wstring& text, const RECT& rc);
    /// 提示卡片：标题 + 几行字（翻译出错、做不了表情包之类）
    /// detail：灰色小字的第二段（比如原文）。长文不截断：卡片变宽，整段显示
    void notice(const std::wstring& title, const std::wstring& text, const RECT& rc, int ms, const std::wstring& detail = L"");
    /// 开着的是候选条 / 按钮条（不是提示卡片）
    bool showingPanel() const;
    /// 点了按钮（id 见 PanelAction）或候选（"pick:序号"）。窗口不抢焦点，点完输入框还是原来的
    std::function<void(const std::string&)> onAction;
    void hide();
    void destroy();

private:
    HWND hwnd_ = nullptr;
    enum Mode { Panel, Bubble, Notice };
    Mode mode_ = Panel;
    std::wstring pinyin_, bubbleText_, chip_, message_, noticeTitle_, noticeText_, noticeDetail_, sentence_, preview_;
    bool isError_ = false;
    std::vector<std::wstring> items_;
    struct Button { std::string id; std::wstring label, key; RECT rc; std::wstring tip; };
    std::vector<Button> buttons_;
    std::vector<Button> modes_;    // 按钮行左边的「中 日 英」（id mode:hans …）
    std::string currentMode_;
    std::vector<RECT> itemRects_;
    // 日文变换：分好的几段（一段一个按钮，focus_ 那段高亮）和 ◀ ▶（缩短 / 加长）
    std::vector<std::wstring> segments_;
    int focus_ = -1;
    std::vector<RECT> segRects_;
    RECT shrinkRect_{}, growRect_{};
    // 小候选条（设置 › 候选条）
    bool keys_ = false;            // 按钮上写快捷键
    bool modesOpen_ = false;       // 语言按钮点开了（三个都显示）
    int size_ = 0;                 // 0 小 1 中 2 大
    RECT modesChip_{};             // 收起时的那一个语言按钮
    RECT lastRc_{};
    HWND tip_ = nullptr;           // 鼠标停在按钮上的提示（全名 + 快捷键）
    int tipCount_ = 0;
    void updateTips();
    void drawButtons(HDC dc, bool draw, int& x, int y, int h, float f);
    int page_ = 0, pages_ = 1;
    RECT prevRect_{}, nextRect_{};
    std::string hitTest(POINT pt) const;
    int highlight_ = -1;

    bool ensureWindow();
    void place(const RECT& rc);
    SIZE layout(HDC dc, bool draw);
    static LRESULT CALLBACK wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
};

/// 下划线位置拿不到时，用系统的光标位置
RECT fallbackCaretRect();
void unregisterCandidateClass();

}  // namespace tf
