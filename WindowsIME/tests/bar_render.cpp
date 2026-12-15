// 候选条画成 BMP（不占用户屏幕：在 SSH 的后台会话里跑）。
// 用法：bar_render.exe <目录>   → bar-*.bmp + bar.txt（每张图的宽高，确认只有一行）
#define private public
#include "../tsf/CandidateWindow.h"
#undef private
#include "../tsf/Globals.h"
#include "../tsf/Helper.h"
#include <cstdio>
#include <string>

static bool saveBmp(HDC mem, HBITMAP bmp, int w, int h, const std::wstring& path) {
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof(bi.bmiHeader);
    bi.bmiHeader.biWidth = w;
    bi.bmiHeader.biHeight = -h;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    std::string bits(size_t(w) * h * 4, '\0');
    GetDIBits(mem, bmp, 0, h, bits.data(), &bi, DIB_RGB_COLORS);
    BITMAPFILEHEADER fh{};
    fh.bfType = 0x4D42;
    fh.bfOffBits = sizeof(fh) + sizeof(bi.bmiHeader);
    fh.bfSize = fh.bfOffBits + DWORD(bits.size());
    FILE* f = _wfopen(path.c_str(), L"wb");
    if (!f) return false;
    fwrite(&fh, sizeof fh, 1, f);
    fwrite(&bi.bmiHeader, sizeof bi.bmiHeader, 1, f);
    fwrite(bits.data(), 1, bits.size(), f);
    fclose(f);
    return true;
}

using namespace tf;
int wmain(int argc, wchar_t** argv) {
    if (argc < 2) return 9;
    std::wstring dir = argv[1];
    g_hInst = GetModuleHandleW(nullptr);
    std::string log;
    auto render = [&](const char* name, const typefly::PanelModel& m, bool keys) {
        const_cast<Prefs&>(Prefs::current()).barKeys = keys;
        const_cast<Prefs&>(Prefs::current()).barActions = keys;   // 第二组：按钮全打开、按钮上写快捷键（最挤的情况）
        CandidateWindow cw;
        RECT rc{300, 300, 301, 322};
        cw.show(m, rc);
        RECT wr{};
        GetWindowRect(cw.hwnd_, &wr);
        int w = wr.right - wr.left, h = wr.bottom - wr.top;
        HDC screen = GetDC(nullptr);
        HDC mem = CreateCompatibleDC(screen);
        HBITMAP bmp = CreateCompatibleBitmap(screen, w, h);
        HGDIOBJ old = SelectObject(mem, bmp);
        RECT all{0, 0, w, h};
        FillRect(mem, &all, (HBRUSH)GetStockObject(WHITE_BRUSH));
        cw.layout(mem, true);
        SelectObject(mem, old);
        std::wstring path = dir + L"\\bar-" + std::wstring(name, name + strlen(name)) + (keys ? L"-keys" : L"") + L".bmp";
        saveBmp(mem, bmp, w, h, path);
        DeleteObject(bmp);
        DeleteDC(mem);
        ReleaseDC(nullptr, screen);
        log += std::string(name) + (keys ? " (keys on buttons)" : "") + ": " + std::to_string(w) + "x" + std::to_string(h) + "\n";
        cw.destroy();
    };
    // 打拼音、有候选：以前下面一行「Tab 回复对方（英文） · Ctrl+` 润色 · ` 做表情包」
    typefly::PanelModel typing;
    typing.visible = true;
    typing.pinyin = "ni hao";
    typing.items = {"你好", "拟好", "你", "尼", "泥"};
    typing.highlight = 0;
    typing.actions = {{"translate:en", "回复对方（英文）", "Alt+2"}, {"polish", "润色", "Alt+`"}};
    // 0.8.12：没有 Tab 预览了。按 翻译键 后正在译：左上角写「回复对方 · 英文」，译文一边出一边显示，不出按钮
    typefly::PanelModel target;
    target.visible = true;
    target.chip = "回复对方 · 英文";
    target.preview = "Hello, see you tomor …";
    for (bool keys : {false, true}) {
        render("typing", typing, keys);
        render("translate", target, keys);
    }
    FILE* f = _wfopen((dir + L"\\bar.txt").c_str(), L"wb");
    if (f) { fwrite(log.data(), 1, log.size(), f); fclose(f); }
    printf("%s", log.c_str());
    return 0;
}
