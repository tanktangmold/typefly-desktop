#include <string>
#include "LangBarButton.h"

#include <algorithm>
#include <cstring>
#include <iterator>
#include <cwchar>
#include <olectl.h>

#include "TextService.h"

#define TYPEFLY_WIDEN2(x) L##x
#define TYPEFLY_WIDEN(x) TYPEFLY_WIDEN2(x)
#ifdef TYPEFLY_VERSION
#define TYPEFLY_VERSION_W TYPEFLY_WIDEN(TYPEFLY_VERSION)
#endif

namespace tf {

namespace {

/// 画一个「中」或「英」的小图标
HICON makeModeIcon(const wchar_t* text) {
    int s = GetSystemMetrics(SM_CXSMICON);
    if (s <= 0) s = 16;
    BITMAPINFO bi{};
    bi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bi.bmiHeader.biWidth = s;
    bi.bmiHeader.biHeight = -s;
    bi.bmiHeader.biPlanes = 1;
    bi.bmiHeader.biBitCount = 32;
    bi.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    HDC dc = CreateCompatibleDC(nullptr);
    HBITMAP color = CreateDIBSection(dc, &bi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!color || !bits) { DeleteDC(dc); return nullptr; }
    HGDIOBJ oldBmp = SelectObject(dc, color);
    std::memset(bits, 0, size_t(s) * s * 4);
    HFONT font = CreateFontW(-int(s * 0.74f), 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                             OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY, DEFAULT_PITCH,
                             L"Microsoft YaHei UI");
    HGDIOBJ oldFont = SelectObject(dc, font);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, RGB(255, 255, 255));
    RECT rc{0, 0, s, s};
    DrawTextW(dc, text, -1, &rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX);
    GdiFlush();
    // 蓝色圆角方块上的白字（英文状态是灰色方块）：和微信输入法、微软拼音的「中」一眼分得开。
    // 白字的亮度当字的覆盖度，方块的边用 4×4 超采样抗锯齿
    bool english = text[0] == L'英';
    const int br = english ? 142 : 0, bgc = english ? 142 : 122, bb = english ? 147 : 255;
    auto* px = static_cast<DWORD*>(bits);
    const float r = s * 0.24f, inset = s * 0.03f;
    for (int y = 0; y < s; y++) {
        for (int x = 0; x < s; x++) {
            int hits = 0;
            for (int sy = 0; sy < 4; sy++)
                for (int sx = 0; sx < 4; sx++) {
                    float fx = x + (sx + 0.5f) / 4, fy = y + (sy + 0.5f) / 4;
                    float lo = inset + r, hi = s - inset - r;
                    float dx = fx < lo ? lo - fx : fx > hi ? fx - hi : 0;
                    float dy = fy < lo ? lo - fy : fy > hi ? fy - hi : 0;
                    if (fx >= inset && fx <= s - inset && fy >= inset && fy <= s - inset && dx * dx + dy * dy <= r * r) hits++;
                }
            DWORD& p = px[y * s + x];
            float ta = (p & 0xFF) / 255.0f;      // 字
            float cov = hits / 16.0f;            // 方块
            auto ch = [&](int c) { return DWORD(((255 * ta + c * (1 - ta)) * cov) + 0.5f); };
            p = DWORD(cov * 255 + 0.5f) << 24 | ch(br) << 16 | ch(bgc) << 8 | ch(bb);
        }
    }
    SelectObject(dc, oldFont);
    DeleteObject(font);
    SelectObject(dc, oldBmp);
    DeleteDC(dc);
    HBITMAP mask = CreateBitmap(s, s, 1, 1, nullptr);
    ICONINFO ii{};
    ii.fIcon = TRUE;
    ii.hbmMask = mask;
    ii.hbmColor = color;
    HICON icon = CreateIconIndirect(&ii);
    DeleteObject(mask);
    DeleteObject(color);
    return icon;
}

}  // namespace

LangBarButton::LangBarButton(TextService* owner) : owner_(owner) { DllAddRef(); }
LangBarButton::~LangBarButton() {
    SafeRelease(sink_);
    DllRelease();
}

STDMETHODIMP LangBarButton::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(ITfLangBarItem)) ||
        IsEqualIID(riid, __uuidof(ITfLangBarItemButton)))
        *ppv = static_cast<ITfLangBarItemButton*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfSource)))
        *ppv = static_cast<ITfSource*>(this);
    if (!*ppv) return E_NOINTERFACE;
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) LangBarButton::AddRef() { return ULONG(InterlockedIncrement(&ref_)); }
STDMETHODIMP_(ULONG) LangBarButton::Release() {
    LONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return ULONG(r);
}

STDMETHODIMP LangBarButton::GetInfo(TF_LANGBARITEMINFO* info) {
    if (!info) return E_INVALIDARG;
    info->clsidService = CLSID_Typefly;
    info->guidItem = kLbiInputMode;
    info->dwStyle = TF_LBI_STYLE_BTN_BUTTON | TF_LBI_STYLE_SHOWNINTRAY;
    info->ulSort = 0;
    wcsncpy(info->szDescription, L"中 / 英", TF_LBI_DESC_MAXLEN);
    info->szDescription[TF_LBI_DESC_MAXLEN - 1] = 0;
    return S_OK;
}

STDMETHODIMP LangBarButton::GetStatus(DWORD* status) {
    if (!status) return E_INVALIDARG;
    *status = 0;
    return S_OK;
}

STDMETHODIMP LangBarButton::GetTooltipString(BSTR* tip) {
    if (!tip) return E_INVALIDARG;
    // 带上版本号：装好后鼠标停在「中」上就能核对
    std::wstring t = modeLabel(owner_ ? owner_->mode() : typefly::InputMode::Hans);
    if (typefly::ImeCore::english && owner_ && owner_->mode() != typefly::InputMode::English) t += L"：英文状态";
    t += L"（点一下：换输入语言、设置）";
#ifdef TYPEFLY_VERSION
    t += L"\n自由输入法 Typefly " TYPEFLY_VERSION_W;
#endif
    *tip = SysAllocString(t.c_str());
    return *tip ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::OnClick(TfLBIClick click, POINT pt, const RECT*) {
    if (!owner_) return S_OK;
    // 0.8.3 左键：输入语言菜单（打开的语言，点一个就换；设置…），和 Mac 菜单栏一样。右键：系统用 InitMenu 的同样内容
    if (click == TF_LBI_CLK_LEFT) owner_->openLanguageMenu(pt);
    return S_OK;
}

namespace {
constexpr UINT kMenuSettings = 1, kMenuVersion = 2, kMenuShot = 3, kMenuVoice = 4, kMenuPhone = 5, kMenuModeBase = 10;
/// 菜单里的语言：中 繁 日 英 一直有；韩 俄 越 泰 西 法 德 葡 在设置里打开了才有
bool inMenu(typefly::InputMode m, const std::vector<std::string>& enabled) {
    typefly::WordLang l;
    if (!typefly::wordLangOf(m, l)) return true;
    return std::find(enabled.begin(), enabled.end(), typefly::inputModeTag(m)) != enabled.end();
}
}  // namespace

STDMETHODIMP LangBarButton::InitMenu(ITfMenu* menu) {
    if (!menu) return E_INVALIDARG;
    auto add = [menu](UINT id, DWORD flags, const std::wstring& text) {
        menu->AddMenuItem(id, flags, nullptr, nullptr, text.c_str(), ULONG(text.size()), nullptr);
    };
    // 0.9.6（用户 12-15：右键「中」看不到截图入口）：和左键菜单一样，语言在上，截图、语音输入、iPhone 版、设置在下
    typefly::InputMode current = owner_ ? owner_->mode() : typefly::InputMode::Hans;
    const auto enabled = enabledModes();
    for (UINT i = 0; i < std::size(typefly::kAllInputModes); i++) {
        typefly::InputMode m = typefly::kAllInputModes[i];
        if (!(inMenu(m, enabled) || m == current)) continue;
        std::wstring label = modeLabel(m);
        std::wstring key = Prefs::hotkeyText(Prefs::current().keyFor(modeTag(m)));   // 0.7.7：语言后面写上它的翻译键
        if (!key.empty()) label += L"    " + key;
        add(kMenuModeBase + i, m == current ? TF_LBMENUF_RADIOCHECKED : 0, label);
    }
    add(0, TF_LBMENUF_SEPARATOR, L"");
    add(kMenuShot, 0, L"截图");
    add(kMenuVoice, 0, L"语音输入…");
    add(kMenuPhone, 0, L"iPhone 版（App Store）…");
    add(kMenuSettings, 0, L"设置（AI 服务、说话风格、快捷键）…");
    add(0, TF_LBMENUF_SEPARATOR, L"");
#ifdef TYPEFLY_VERSION
    add(kMenuVersion, TF_LBMENUF_GRAYED, L"自由输入法 Typefly " TYPEFLY_VERSION_W);
#endif
    return S_OK;
}

STDMETHODIMP LangBarButton::OnMenuSelect(UINT id) {
    if (!owner_) return S_OK;
    try {
        if (id == kMenuSettings) {
            POINT pt;
            GetCursorPos(&pt);
            owner_->openSettings(pt);
        } else if (id == kMenuShot || id == kMenuVoice || id == kMenuPhone) {
            POINT pt;
            GetCursorPos(&pt);
            owner_->helperMenu(id == kMenuShot ? "shot" : id == kMenuVoice ? "voice" : "iphone", pt);
        } else if (id >= kMenuModeBase && id < kMenuModeBase + std::size(typefly::kAllInputModes)) {
            owner_->chooseMode(typefly::kAllInputModes[id - kMenuModeBase]);
        }
    } catch (...) {
    }
    return S_OK;
}

STDMETHODIMP LangBarButton::GetIcon(HICON* icon) {
    if (!icon) return E_INVALIDARG;
    *icon = makeModeIcon(owner_ ? owner_->modeIconText() : L"中");
    return *icon ? S_OK : E_FAIL;
}

STDMETHODIMP LangBarButton::GetText(BSTR* text) {
    if (!text) return E_INVALIDARG;
    *text = SysAllocString(owner_ ? owner_->modeIconText() : L"中");
    return *text ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::AdviseSink(REFIID riid, IUnknown* unk, DWORD* cookie) {
    if (!unk || !cookie) return E_INVALIDARG;
    if (!IsEqualIID(riid, __uuidof(ITfLangBarItemSink))) return CONNECT_E_CANNOTCONNECT;
    if (sink_) return CONNECT_E_ADVISELIMIT;
    if (FAILED(unk->QueryInterface(__uuidof(ITfLangBarItemSink), reinterpret_cast<void**>(&sink_)))) {
        sink_ = nullptr;
        return E_NOINTERFACE;
    }
    *cookie = 1;
    return S_OK;
}

STDMETHODIMP LangBarButton::UnadviseSink(DWORD cookie) {
    if (cookie != 1 || !sink_) return CONNECT_E_NOCONNECTION;
    SafeRelease(sink_);
    return S_OK;
}

void LangBarButton::update() {
    if (sink_) sink_->OnUpdate(TF_LBI_ICON | TF_LBI_TEXT | TF_LBI_TOOLTIP);
}

}  // namespace tf
