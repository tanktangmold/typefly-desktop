#include "TextService.h"

#include <algorithm>
#include <cwctype>
#include <inputscope.h>
#include <new>

#include "LangBarButton.h"

using typefly::Key;
using typefly::KeyResult;
using typefly::Op;

namespace tf {

// 系统的「输入法开 / 关」和「中文 / 英数」（值和微软 SDK 一致）
static const GUID kOpenClose = {0x58273aad, 0x01bb, 0x4164, {0x95, 0xc6, 0x75, 0x5b, 0xa0, 0xb5, 0x16, 0x2d}};
static const GUID kConversion = {0xccf05dd8, 0x4a87, 0x11d7, {0xa6, 0xe2, 0x00, 0x06, 0x5b, 0x84, 0x43, 0x5c}};
static constexpr DWORD kConversionNative = 0x0001;


namespace {

/// 在文档里改字要通过 edit session
class EditSession : public ITfEditSession {
public:
    EditSession(IUnknown* owner, ITfContext* ctx, std::function<HRESULT(TfEditCookie)> fn)
        : owner_(owner), ctx_(ctx), fn_(std::move(fn)) {
        owner_->AddRef();
        ctx_->AddRef();
        DllAddRef();
    }
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(ITfEditSession))) {
            *ppv = static_cast<ITfEditSession*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ULONG(InterlockedIncrement(&ref_)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG r = InterlockedDecrement(&ref_);
        if (r == 0) delete this;
        return ULONG(r);
    }
    STDMETHODIMP DoEditSession(TfEditCookie ec) override {
        try {
            return fn_(ec);
        } catch (...) {
            return E_FAIL;
        }
    }

private:
    ~EditSession() {
        ctx_->Release();
        owner_->Release();
        DllRelease();
    }
    LONG ref_ = 1;
    IUnknown* owner_;
    ITfContext* ctx_;
    std::function<HRESULT(TfEditCookie)> fn_;
};

/// 下划线的样子
TF_DISPLAYATTRIBUTE inputAttribute() {
    TF_DISPLAYATTRIBUTE a{};
    a.crText.type = TF_CT_NONE;
    a.crBk.type = TF_CT_NONE;
    a.lsStyle = TF_LS_SOLID;
    a.fBoldLine = FALSE;
    a.crLine.type = TF_CT_NONE;
    a.bAttr = TF_ATTR_INPUT;
    return a;
}

class DisplayAttributeInfo : public ITfDisplayAttributeInfo {
public:
    DisplayAttributeInfo() { DllAddRef(); }
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(ITfDisplayAttributeInfo))) {
            *ppv = static_cast<ITfDisplayAttributeInfo*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ULONG(InterlockedIncrement(&ref_)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG r = InterlockedDecrement(&ref_);
        if (r == 0) delete this;
        return ULONG(r);
    }
    STDMETHODIMP GetGUID(GUID* g) override {
        if (!g) return E_INVALIDARG;
        *g = GUID_TypeflyInputAttr;
        return S_OK;
    }
    STDMETHODIMP GetDescription(BSTR* b) override {
        if (!b) return E_INVALIDARG;
        *b = SysAllocString(L"自由输入法 Typefly：正在输入");
        return *b ? S_OK : E_OUTOFMEMORY;
    }
    STDMETHODIMP GetAttributeInfo(TF_DISPLAYATTRIBUTE* a) override {
        if (!a) return E_INVALIDARG;
        *a = inputAttribute();
        return S_OK;
    }
    STDMETHODIMP SetAttributeInfo(const TF_DISPLAYATTRIBUTE*) override { return E_NOTIMPL; }
    STDMETHODIMP Reset() override { return S_OK; }

private:
    ~DisplayAttributeInfo() { DllRelease(); }
    LONG ref_ = 1;
};

class EnumDisplayAttributeInfo : public IEnumTfDisplayAttributeInfo {
public:
    EnumDisplayAttributeInfo() { DllAddRef(); }
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(IEnumTfDisplayAttributeInfo))) {
            *ppv = static_cast<IEnumTfDisplayAttributeInfo*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ULONG(InterlockedIncrement(&ref_)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG r = InterlockedDecrement(&ref_);
        if (r == 0) delete this;
        return ULONG(r);
    }
    STDMETHODIMP Clone(IEnumTfDisplayAttributeInfo** out) override {
        if (!out) return E_INVALIDARG;
        auto* e = new (std::nothrow) EnumDisplayAttributeInfo();
        if (!e) return E_OUTOFMEMORY;
        e->index_ = index_;
        *out = e;
        return S_OK;
    }
    STDMETHODIMP Next(ULONG count, ITfDisplayAttributeInfo** out, ULONG* fetched) override {
        if (!out) return E_INVALIDARG;
        ULONG n = 0;
        while (n < count && index_ < 1) {
            auto* info = new (std::nothrow) DisplayAttributeInfo();
            if (!info) break;
            out[n++] = info;
            index_++;
        }
        if (fetched) *fetched = n;
        return n == count ? S_OK : S_FALSE;
    }
    STDMETHODIMP Reset() override {
        index_ = 0;
        return S_OK;
    }
    STDMETHODIMP Skip(ULONG count) override {
        index_ += count;
        return index_ <= 1 ? S_OK : S_FALSE;
    }

private:
    ~EnumDisplayAttributeInfo() { DllRelease(); }
    LONG ref_ = 1;
    ULONG index_ = 0;
};

}  // namespace

// 这个 DLL 里活着的输入法对象（外壳问「能不能换新版」时看有没有正在打的字）
static SRWLOCK g_liveLock = SRWLOCK_INIT;
static std::vector<TextService*> g_live;
// 外壳换新版时带过来的状态（bit 0：临时英文）；0x100 = 有
static DWORD g_swapState = 0;

TextService::TextService() {
    DllAddRef();
    AcquireSRWLockExclusive(&g_liveLock);
    g_live.push_back(this);
    ReleaseSRWLockExclusive(&g_liveLock);
}
TextService::~TextService() {
    AcquireSRWLockExclusive(&g_liveLock);
    g_live.erase(std::remove(g_live.begin(), g_live.end(), this), g_live.end());
    ReleaseSRWLockExclusive(&g_liveLock);
    DllRelease();
}

bool TextService::busy() const { return composition_ != nullptr || (core_ && core_->composing()); }

bool anyTextServiceBusy() {
    AcquireSRWLockShared(&g_liveLock);
    bool busy = false;
    for (auto* t : g_live)
        if (t->busy()) { busy = true; break; }
    ReleaseSRWLockShared(&g_liveLock);
    return busy;
}

DWORD swapStateNow() { return typefly::ImeCore::english ? 1 : 0; }
void setSwapState(DWORD state) { g_swapState = 0x100 | (state & 0xff); }

STDMETHODIMP TextService::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(ITfTextInputProcessor)) ||
        IsEqualIID(riid, __uuidof(ITfTextInputProcessorEx)))
        *ppv = static_cast<ITfTextInputProcessorEx*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfKeyEventSink)))
        *ppv = static_cast<ITfKeyEventSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfCompositionSink)))
        *ppv = static_cast<ITfCompositionSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfThreadFocusSink)))
        *ppv = static_cast<ITfThreadFocusSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfThreadMgrEventSink)))
        *ppv = static_cast<ITfThreadMgrEventSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfDisplayAttributeProvider)))
        *ppv = static_cast<ITfDisplayAttributeProvider*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfTextEditSink)))
        *ppv = static_cast<ITfTextEditSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfCompartmentEventSink)))
        *ppv = static_cast<ITfCompartmentEventSink*>(this);
    else if (IsEqualIID(riid, __uuidof(ITfInputProcessorProfileActivationSink)))
        *ppv = static_cast<ITfInputProcessorProfileActivationSink*>(this);
    if (!*ppv) return E_NOINTERFACE;
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) TextService::AddRef() { return ULONG(InterlockedIncrement(&ref_)); }
STDMETHODIMP_(ULONG) TextService::Release() {
    LONG r = InterlockedDecrement(&ref_);
    if (r == 0) delete this;
    return ULONG(r);
}

// MARK: - 启用 / 停用

namespace {
/// 诊断：一步花了超过 100 ms 才记（查切换、换版本时卡在哪）
struct StepTimer {
    const char* what;
    ULONGLONG t = GetTickCount64();
    void mark(const char* step) {
        ULONGLONG now = GetTickCount64();
        if (now - t > 100) diag("%s slow step %s: %llu ms", what, step, now - t);
        t = now;
    }
};
}  // namespace

STDMETHODIMP TextService::ActivateEx(ITfThreadMgr* tm, TfClientId id, DWORD flags) {
    if (!tm) return E_INVALIDARG;
    threadMgr_ = tm;
    threadMgr_->AddRef();
    diag("ActivateEx flags=%08lx", flags);
    StepTimer st{"activate"};
    window_.onAction = [this](const std::string& action) { onPanelAction(action); };
    clientId_ = id;
    // 切到自由输入法 = 要打中文：从中文开始（不管上次、别的输入法留下的是英文）
    activatedAt_ = GetTickCount64();
    // 外壳换成新版时：接着用换之前的中 / 英
    typefly::ImeCore::english = (g_swapState & 0x100) && (g_swapState & 1);
    g_swapState = 0;
    // 只有一个键盘：语言是输入法自己记着的（换回自由输入法时，英文回到上次的中文 / 日文）
    applyProfile(GUID_TypeflyProfile, "activate");
    st.mark("profile");
    syncCompartments();
    st.mark("compartments");
    // 窗口先建好再开始后台读词库：读日文、拼写检查时 Windows 在载入 DLL，那时建窗口要等它（PC 上等过 2.6 秒）
    ensureMsgWindow();
    st.mark("window");
    preloadDictionaries();
    st.mark("preload");
    ITfCompartment* oc = nullptr;
    if (compartment(kOpenClose, &oc)) {
        ITfSource* s = nullptr;
        if (SUCCEEDED(oc->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&s)))) {
            if (FAILED(s->AdviseSink(__uuidof(ITfCompartmentEventSink), static_cast<ITfCompartmentEventSink*>(this), &openCloseCookie_)))
                openCloseCookie_ = TF_INVALID_COOKIE;
            s->Release();
        }
        oc->Release();
    }

    ITfKeystrokeMgr* km = nullptr;
    if (SUCCEEDED(tm->QueryInterface(__uuidof(ITfKeystrokeMgr), reinterpret_cast<void**>(&km)))) {
        km->AdviseKeyEventSink(id, static_cast<ITfKeyEventSink*>(this), TRUE);
        km->Release();
    }
    ITfSource* src = nullptr;
    if (SUCCEEDED(tm->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
        src->AdviseSink(__uuidof(ITfThreadFocusSink), static_cast<ITfThreadFocusSink*>(this), &threadFocusCookie_);
        src->AdviseSink(__uuidof(ITfThreadMgrEventSink), static_cast<ITfThreadMgrEventSink*>(this), &threadMgrCookie_);
        if (FAILED(src->AdviseSink(__uuidof(ITfInputProcessorProfileActivationSink),
                                   static_cast<ITfInputProcessorProfileActivationSink*>(this), &profileCookie_)))
            profileCookie_ = TF_INVALID_COOKIE;
        src->Release();
    }
    st.mark("sinks");
    ITfCategoryMgr* cm = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr),
                                   reinterpret_cast<void**>(&cm)))) {
        cm->RegisterGUID(GUID_TypeflyInputAttr, &inputAttr_);
        cm->Release();
    }
    ITfDocumentMgr* focusDoc = nullptr;
    if (SUCCEEDED(tm->GetFocus(&focusDoc)) && focusDoc) {
        watchContext(focusDoc);
        focusDoc->Release();
    }
    st.mark("focus");
    helper::notify("active", true);   // 顺便把后台程序叫起来
    st.mark("helper");
    langBar_ = new (std::nothrow) LangBarButton(this);
    ITfLangBarItemMgr* lbm = nullptr;
    if (langBar_ && SUCCEEDED(tm->QueryInterface(__uuidof(ITfLangBarItemMgr), reinterpret_cast<void**>(&lbm)))) {
        lbm->AddItem(langBar_);
        lbm->Release();
    }
    st.mark("lang bar");
    return S_OK;
}

STDMETHODIMP TextService::Deactivate() {
    diag("Deactivate");
    StepTimer st{"deactivate"};
    if (openCloseCookie_ != TF_INVALID_COOKIE) {
        ITfCompartment* oc = nullptr;
        if (compartment(kOpenClose, &oc)) {
            ITfSource* s = nullptr;
            if (SUCCEEDED(oc->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&s)))) {
                s->UnadviseSink(openCloseCookie_);
                s->Release();
            }
            oc->Release();
        }
        openCloseCookie_ = TF_INVALID_COOKIE;
    }
    watchContext(nullptr);
    closeSticker();
    helper::notify("inactive");
    window_.destroy();
    if (msgWindow_) {
        SetWindowLongPtrW(msgWindow_, GWLP_USERDATA, 0);
        DestroyWindow(msgWindow_);
        msgWindow_ = nullptr;
    }
    SafeRelease(composition_);
    st.mark("windows");
    if (threadMgr_) {
        if (langBar_) {
            ITfLangBarItemMgr* lbm = nullptr;
            if (SUCCEEDED(threadMgr_->QueryInterface(__uuidof(ITfLangBarItemMgr), reinterpret_cast<void**>(&lbm)))) {
                lbm->RemoveItem(langBar_);
                lbm->Release();
            }
            st.mark("lang bar");
        }
        ITfSource* src = nullptr;
        if (SUCCEEDED(threadMgr_->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
            if (threadFocusCookie_ != TF_INVALID_COOKIE) src->UnadviseSink(threadFocusCookie_);
            if (threadMgrCookie_ != TF_INVALID_COOKIE) src->UnadviseSink(threadMgrCookie_);
            if (profileCookie_ != TF_INVALID_COOKIE) src->UnadviseSink(profileCookie_);
            src->Release();
        }
        ITfKeystrokeMgr* km = nullptr;
        if (SUCCEEDED(threadMgr_->QueryInterface(__uuidof(ITfKeystrokeMgr), reinterpret_cast<void**>(&km)))) {
            km->UnadviseKeyEventSink(clientId_);
            km->Release();
        }
    }
    threadFocusCookie_ = threadMgrCookie_ = profileCookie_ = TF_INVALID_COOKIE;
    if (langBar_) {
        langBar_->detach();
        SafeRelease(langBar_);
    }
    st.mark("sinks");
    core_.reset();
    SafeRelease(threadMgr_);
    clientId_ = TF_CLIENTID_NULL;
    releaseThreadCaches();
    st.mark("caches");
    return S_OK;
}

// MARK: - 系统的中 / 英状态

bool TextService::compartment(const GUID& g, ITfCompartment** out) {
    *out = nullptr;
    if (!threadMgr_) return false;
    ITfCompartmentMgr* cm = nullptr;
    if (FAILED(threadMgr_->QueryInterface(__uuidof(ITfCompartmentMgr), reinterpret_cast<void**>(&cm))) || !cm) return false;
    HRESULT hr = cm->GetCompartment(g, out);
    cm->Release();
    return SUCCEEDED(hr) && *out;
}

DWORD TextService::compartmentValue(const GUID& g) {
    ITfCompartment* c = nullptr;
    DWORD v = 0;
    if (compartment(g, &c)) {
        VARIANT var;
        VariantInit(&var);
        if (SUCCEEDED(c->GetValue(&var)) && var.vt == VT_I4) v = DWORD(var.lVal);
        VariantClear(&var);
        c->Release();
    }
    return v;
}

void TextService::setCompartment(const GUID& g, DWORD value) {
    ITfCompartment* c = nullptr;
    if (!compartment(g, &c)) return;
    VARIANT var;
    VariantInit(&var);
    var.vt = VT_I4;
    var.lVal = LONG(value);
    settingCompartment_ = true;
    c->SetValue(clientId_, &var);
    settingCompartment_ = false;
    c->Release();
}

/// 输入法一直是「开」（中英由自己管，关了老式程序就不把键给这里了）；中文 / 英文写到转换模式里，任务栏指示器也对得上
void TextService::syncCompartments() {
    if (compartmentValue(kOpenClose) != 1) setCompartment(kOpenClose, 1);
    setCompartment(kConversion, typefly::ImeCore::english || mode_ == typefly::InputMode::English ? 0 : kConversionNative);
}

STDMETHODIMP TextService::OnActivated(DWORD type, LANGID, REFCLSID clsid, REFGUID, REFGUID profile, HKL, DWORD flags) {
    try {
        if (type != TF_PROFILETYPE_INPUTPROCESSOR || !IsEqualCLSID(clsid, CLSID_Typefly) || !(flags & TF_IPSINK_FLAG_ACTIVE))
            return S_OK;
        activatedAt_ = GetTickCount64();
        applyProfile(profile, "switched");
        syncCompartments();
    } catch (...) {
    }
    return S_OK;
}

void TextService::applyProfile(const GUID& profile, const char* why) {
    chineseProfile_ = true;
    // 从别的输入法换回来：上次停在英文就回到最近的非英文；日文、繁体照旧
    typefly::InputMode m = chosenMode();
    if (m == typefly::InputMode::English) {
        m = mainMode();
        saveChosenMode(m);
    }
    // 另外装了日文输入法：从它（或别的输入法）换过来就是要打中文，不停在「日」
    if (m == typefly::InputMode::Japanese && hasOtherJapaneseKeyboard()) {
        m = typefly::InputMode::Hans;
        saveChosenMode(m);
    }
    wchar_t g[64];
    StringFromGUID2(profile, g, 64);
    diag("profile %s %s -> mode %s", why, utf8(g).c_str(), modeTag(m));
    setMode(m);
}

void TextService::chooseMode(typefly::InputMode m, ITfContext* ctx, const char* how) {
    diag("%s -> mode %s", how, modeTag(m));
    typefly::ImeCore::english = false;
    saveChosenMode(m);
    setMode(m, ctx);
    syncCompartments();
    if (langBar_) langBar_->update();
}

/// 换输入语言：打到一半的字母按新语言重新读（日文第一次用时读词库）。
/// ctx 有值 = 用户在这里点了按钮 / 按了 Shift：马上重画候选条；没有 = 跟着别的程序换的
void TextService::setMode(typefly::InputMode m, ITfContext* ctx) {
    bool changed = m != mode_;
    mode_ = m;
    diag("mode %s", modeTag(m));
    if (core_) {
        attachDictionaries(m);
        if (changed && (core_->composing() || ctx)) {
            core_->switchMode(m);
            apply(ctx);
        }
        core_->mode = m;
        if (changed && !ctx && !core_->composing()) {
            core_->clearRun();
            window_.hide();
        }
    }
    if (changed && langBar_) langBar_->update();
}

const wchar_t* TextService::modeIconText() const {
    if (typefly::ImeCore::english && mode_ != typefly::InputMode::English) return L"英";
    return modeIconLabel(mode_);
}

STDMETHODIMP TextService::OnChange(REFGUID guid) {
    if (settingCompartment_ || !IsEqualGUID(guid, kOpenClose)) return S_OK;
    try {
        if (compartmentValue(kOpenClose) != 0) return S_OK;
        // 被关了：刚按过键（Ctrl + 空格）= 切中 / 英；程序自己关的（比如进了密码框）= 切到英文
        bool byKey = GetTickCount64() - lastKeyAt_ < 800;
        if (ensureCore() && byKey && !typefly::ImeCore::english) {
            // Ctrl + 空格（用户自己按的）：和单按 Shift 一样，换到下一种打开的输入语言
            chooseMode(core_->nextMode(), nullptr, "ctrl+space");
        } else if (ensureCore() && (byKey || !typefly::ImeCore::english)) {
            core_->toggleEnglish();
            apply(nullptr);
        }
        syncCompartments();
        if (langBar_) langBar_->update();
    } catch (...) {
    }
    return S_OK;
}

// MARK: - 按键

bool TextService::modifierDown() {
    return GetKeyState(VK_CONTROL) < 0 || GetKeyState(VK_MENU) < 0 || GetKeyState(VK_LWIN) < 0 ||
           GetKeyState(VK_RWIN) < 0;
}

static bool isModifierKey(WPARAM vk) {
    switch (vk) {
    case VK_SHIFT: case VK_LSHIFT: case VK_RSHIFT:
    case VK_CONTROL: case VK_LCONTROL: case VK_RCONTROL:
    case VK_MENU: case VK_LMENU: case VK_RMENU:
    case VK_LWIN: case VK_RWIN: case VK_CAPITAL: case VK_NUMLOCK: case VK_SCROLL:
        return true;
    }
    return false;
}

static bool isShiftKey(WPARAM vk) { return vk == VK_SHIFT || vk == VK_LSHIFT || vk == VK_RSHIFT; }

static constexpr int kPolishSlot = 100;
static Key slotKey(int slot);

/// 这个按键是别的程序模拟出来的（SendInput）：双击 Ctrl 不算（和向导的键盘监听一样）
static bool injectedInput() {
    struct Source { int deviceType; int originId; };
    using Fn = BOOL(WINAPI*)(Source*);
    static Fn fn = reinterpret_cast<Fn>(reinterpret_cast<void*>(GetProcAddress(GetModuleHandleW(L"user32.dll"), "GetCurrentInputMessageSource")));
    Source s{};
    return fn && fn(&s) && s.originId == 2;   // IMO_INJECTED
}

void TextService::watchDoubleCtrl(WPARAM wp, LPARAM lp, bool isDown) {
    const bool ctrl = wp == VK_CONTROL || wp == VK_LCONTROL || wp == VK_RCONTROL;
    DoubleCtrl& d = dctrl_;
    if (!ctrl || injectedInput()) {
        if (isDown || ctrl) { d.clean = false; d.upValid = false; }   // 中间按了别的键（Ctrl + 字母之类）
        return;
    }
    const DWORD now = GetMessageTime();
    if (isDown) {
        if (d.down || (lp & (1 << 30))) return;   // 按着不放的自动重复（同一下也可能先后走 OnTestKeyDown、OnKeyDown）
        d.down = true;
        if (d.upValid && d.clean && DWORD(now - d.upAt) <= 350) {
            d.upValid = false;
            d.second = true;
            if (!secureNow_ && ensureMsgWindow()) PostMessageW(msgWindow_, WM_TYPEFLY_DOUBLECTRL, 0, LPARAM(now));
            return;
        }
        d.downAt = now;
        d.upValid = false;
        d.clean = true;
        return;
    }
    if (!d.down) return;   // 同一下松开走了两次
    d.down = false;
    if (d.second) { d.second = false; d.clean = false; return; }
    const bool mouse = GetAsyncKeyState(VK_LBUTTON) < 0 || GetAsyncKeyState(VK_RBUTTON) < 0 || GetAsyncKeyState(VK_MBUTTON) < 0;   // Ctrl + 点鼠标
    d.upValid = d.clean && !mouse && DWORD(now - d.downAt) <= 300;
    d.upAt = now;
}

/// 双击 Ctrl 的第二下：选中了字 → 150 毫秒内告诉向导「输入法接手了」，再把选中的字译成「常用」（和 Ctrl+1 一样，直接换掉选中的字）
bool TextService::onDoubleCtrl(DWORD at) {
    // 自己看到的这一下、和后台程序钩子问的这一下是同一下：接过就不再做
    if (dctrlClaimedAt_ && GetTickCount64() - dctrlClaimedAt_ < 600) return true;
    if (!ensureCore() || core_->composing()) return false;
    ITfContext* ctx = watchedCtx_;
    if (!ctx) return false;
    bool claimed = false;
    ctx->AddRef();
    try {
        std::wstring selected;
        if (!secureField(ctx))
            editSession(ctx, TF_ES_SYNC | TF_ES_READ, [this, ctx, &selected](TfEditCookie ec) {
                selected = selectedText(ec, ctx);
                return S_OK;
            });
        const bool has = selected.find_first_not_of(L" \t\r\n\x3000") != std::wstring::npos;
        const DWORD late = GetTickCount() - at;
        diag("double ctrl selected=%d late=%u", has ? 1 : 0, unsigned(late));
        if (has && late <= 150) {
            claimed = true;
            dctrlClaimedAt_ = GetTickCount64();
            HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, L"Local\\Typefly.DoubleCtrl.Claimed");
            if (ev) {
                SetEvent(ev);
                CloseHandle(ev);
            }
            // 商店程序（AppContainer）、低权限程序里上面这个事件落在它自己的名字空间、或者打不开：再请后台程序设一次（管道这些程序也连得上）
            helper::notify("dctrlclaim");
            closeSticker();
            selectionBar_ = false;
            lastKeyAt_ = GetTickCount64();
            Key k = slotKey(0);   // 0 = 译成常用（键号最小、不是这段字的语言）
            prepareKey(ctx, k);
            core_->handle(k);
            voiceAt_ = 0;
            apply(ctx);
        }
    } catch (...) {
    }
    ctx->Release();
    return claimed;
}

/// 0.7.8：后台程序拦下了语言键（或双击 Ctrl），问输入法接不接：正在打字、输入框里选中的字、刚上屏的一段 → 接（回 1，排队去做）；
/// 不接（回 0）时后台程序自己读选中的字（网页正文、聊天记录），没选中就把键原样补发回去
LRESULT TextService::onHelperHotkey(int slot, DWORD at) {
    if (slot == 0) return onDoubleCtrl(at) ? 1 : 0;
    if (!ensureCore()) return 0;
    ITfContext* ctx = watchedCtx_;
    if (!ctx || !ensureMsgWindow()) return 0;
    LRESULT took = 0;
    ctx->AddRef();
    try {
        if (core_->composing() || !secureField(ctx)) {
            Key k = slotKey(slot);
            prepareKey(ctx, k);
            if (core_->test(k) != KeyResult::Pass) {
                took = 1;
                PostMessageW(msgWindow_, WM_TYPEFLY_HOTKEY_DO, WPARAM(slot), 0);
            }
        }
    } catch (...) {
    }
    ctx->Release();
    diag("helper hotkey slot=%d took=%d", slot, int(took));
    return took;
}

/// 0.9.0 按住说话：后台程序送来识别、整理好的字。在输入框里（不是密码框）才接，排队插到光标处
bool TextService::onVoiceCopy(const std::wstring& text) {
    if (!ensureCore() || !ensureMsgWindow()) return false;
    ITfContext* ctx = watchedCtx_;
    if (!ctx || text.empty() || secureField(ctx)) return false;
    voicePending_ = text;
    PostMessageW(msgWindow_, WM_TYPEFLY_VOICE_DO, 0, 0);
    return true;
}

void TextService::onVoiceDo() {
    std::wstring text;
    text.swap(voicePending_);
    if (text.empty() || !ensureCore()) return;
    ITfContext* ctx = watchedCtx_;
    if (!ctx) return;
    ctx->AddRef();
    try {
        closeSticker();
        finishCompositionElsewhere();   // 正在打的字先上屏
        editSession(ctx, TF_ES_ASYNCDONTCARE | TF_ES_READWRITE, [this, ctx, text](TfEditCookie ec) {
            commitText(ec, ctx, text);
            RECT rc;
            if (caretRect(ec, ctx, rc)) lastCaret_ = rc;
            return S_OK;
        });
        core_->setRun(utf8(text));
        voiceRunAt_ = GetTickCount64();
        voiceAt_ = 0;
        diag("voice text inserted len=%d", int(text.size()));
    } catch (...) {
    }
    ctx->Release();
}

void TextService::onHotkeyDo(int slot) {
    if (!ensureCore()) return;
    ITfContext* ctx = watchedCtx_;
    if (!ctx) return;
    ctx->AddRef();
    try {
        closeSticker();
        lastKeyAt_ = GetTickCount64();
        Key k = slotKey(slot);
        prepareKey(ctx, k);
        KeyResult r = core_->handle(k);
        voiceAt_ = 0;
        apply(ctx);
    } catch (...) {
    }
    ctx->Release();
}

int TextService::hotkeySlot(WPARAM wp) const {
    unsigned mods = (GetKeyState(VK_SHIFT) < 0 ? 1 : 0) | (GetKeyState(VK_CONTROL) < 0 ? 2 : 0) | (GetKeyState(VK_MENU) < 0 ? 4 : 0) |
                    (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0 ? 8 : 0);
    if (!mods) return 0;   // 只认组合键（单个数字是选候选）
    const Prefs& p = Prefs::current();
    if (p.hotkeys[9].vk && p.hotkeys[9].vk == unsigned(wp) && p.hotkeys[9].mods == mods) return kPolishSlot;
    // 0.7.7：键跟着语言走：第几个 = langKeys（按键排好）里的位置，和 core 的 hotkeyTargets 一样
    for (size_t i = 0; i < p.langKeys.size(); i++)
        if (p.langKeys[i].key.vk && p.langKeys[i].key.vk == unsigned(wp) && p.langKeys[i].key.mods == mods) return int(i) + 1;
    return 0;
}

/// 0.8.14 翻译键默认 Alt+数字：吃掉 Alt+数字 后程序只看到 Alt 按下又松开，会去开菜单栏（Chrome 的 ⋮、记事本的菜单）。
/// 补一对没人用的键（0xE8，AutoHotkey 也这么做），Alt 中间有了别的键就不算单按。后台程序的钩子拦下时自己补，这里是输入法自己吃的时候
static void maskAlt() {
    INPUT in[2] = {};
    for (int i = 0; i < 2; i++) {
        in[i].type = INPUT_KEYBOARD;
        in[i].ki.wVk = 0xE8;
        in[i].ki.dwFlags = i ? KEYEVENTF_KEYUP : 0;
        in[i].ki.dwExtraInfo = 0x54594659;   // "TYFY"：后台程序的钩子不当成用户按的键
    }
    SendInput(2, in, sizeof(INPUT));
}

static Key slotKey(int slot) {
    Key k;
    k.kind = slot == kPolishSlot ? Key::Polish : Key::Translate;
    k.ch = slot == kPolishSlot ? 0 : char32_t(slot);
    return k;
}

bool TextService::translateKey(WPARAM wp, LPARAM lp, Key& key) const {
    key = Key();
    key.shift = GetKeyState(VK_SHIFT) < 0;
    key.caps = (GetKeyState(VK_CAPITAL) & 1) != 0;
    switch (wp) {
    case VK_RETURN: key.kind = Key::Enter; return true;
    case VK_TAB: key.kind = Key::Tab; return true;
    case VK_SPACE: key.kind = Key::Space; return true;
    case VK_BACK: key.kind = Key::Backspace; return true;
    case VK_ESCAPE: key.kind = Key::Escape; return true;
    case VK_LEFT: key.kind = Key::Left; return true;
    case VK_RIGHT: key.kind = Key::Right; return true;
    case VK_UP: key.kind = Key::Up; return true;
    case VK_DOWN: key.kind = Key::Down; return true;
    case VK_PRIOR: key.kind = Key::PageUp; return true;
    case VK_NEXT: key.kind = Key::PageDown; return true;
    case VK_F6: case VK_F7: case VK_F8: case VK_F9: case VK_F10:   // 日文：平假名、片假名、半角片假名、全角 / 半角字母
        key.kind = Key::Function;
        key.ch = char32_t(6 + (wp - VK_F6));
        return true;
    }
    BYTE state[256];
    if (!GetKeyboardState(state)) return false;
    state[VK_CONTROL] = state[VK_LCONTROL] = state[VK_RCONTROL] = 0;
    state[VK_MENU] = state[VK_LMENU] = state[VK_RMENU] = 0;
    wchar_t buf[8] = {0};
    UINT scan = UINT((lp >> 16) & 0xFF);
    // 第 3 位：不改键盘状态（不打乱死键）
    int n = ToUnicodeEx(UINT(wp), scan, state, buf, 8, 0x4, GetKeyboardLayout(0));
    if (n == 1 && buf[0] >= 0x20 && buf[0] != 0x7F) {
        key.kind = Key::Char;
        key.ch = buf[0];
    } else {
        key.kind = Key::Other;
    }
    return true;
}

bool TextService::ensureCore() {
    if (core_) return true;
    typefly::PinyinEngine* engine = sharedEngine();
    if (!engine) { diag("no engine"); return false; }
    core_.reset(new (std::nothrow) typefly::ImeCore(*engine));
    if (!core_) return false;
    core_->toHant = toTraditional;
    core_->mode = mode_;
    attachDictionaries(mode_);
    return true;
}

/// 第一次用到这种语言时接上它的词库（日文词库、俄 韩 越 泰 西 法 德 葡的词表和拼写检查）
void TextService::attachDictionaries(typefly::InputMode m) {
    if (!core_) return;
    typefly::WordLang wl;
    if (m == typefly::InputMode::Japanese) {
        core_->japanese = sharedJapanese();
        core_->jaMemory = sharedJapaneseMemory();
        core_->systemJapanese = systemJapanese;
    } else if (typefly::wordLangOf(m, wl)) {
        core_->wordList = sharedWordList;
        core_->wordMemory = sharedWordMemory();
        core_->spelling = systemSpelling;
    }
}

STDMETHODIMP TextService::OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    lastKeyAt_ = GetTickCount64();
    watchDoubleCtrl(wp, lp, true);
    if (meaningShown_ && !isModifierKey(wp) && !isShiftKey(wp)) dismissMeaning();   // 接着打字、回车：意思浮条收起
    // 这个程序里在用自由输入法：告诉后台程序（Ctrl+C 马上说，看外文的意思要用；别的键最多 2 秒说一次）
    if ((wp == 'C' && GetKeyState(VK_CONTROL) < 0) || lastKeyAt_ - activeSentAt_ > 2000) {
        activeSentAt_ = lastKeyAt_;
        // 0.8.15：打字时带上自己的版本（后台程序自检：哪个程序里还是旧版输入法、钩子有没有收到同一批键）
        helper::notify(std::string("active") + kSep + TYPEFLY_VERSION);
    }
    try {
        if (!ensureCore()) return S_OK;
        // 账号、密码框：和系统键盘一样，每个键直接交给程序（Shift 也不切语言）
        secureNow_ = !core_->composing() && secureField(ctx);
        if (secureNow_) {
            core_->otherKeyDown();
            if (window_.showingPanel()) window_.hide();
            return S_OK;
        }
        if (isShiftKey(wp)) {
            // 切输入法的组合键（Ctrl / Alt + Shift）里的 Shift 不算单按：刚切过来 0.4 秒内不认
            if (modifierDown() || GetTickCount64() - activatedAt_ < 400) core_->otherKeyDown(); else core_->shiftDown();
            return S_OK;
        }
        core_->otherKeyDown();
        if (isModifierKey(wp)) return S_OK;
        if (togglePunctuationKey(wp, false)) { *eaten = TRUE; return S_OK; }
        if (int slot = hotkeySlot(wp)) {
            // 翻译键（默认 Alt+1…9）译成那种语言、润色键（默认 Alt+`）：有东西可译时才吃掉，不然照常给程序（Office 的 Alt+数字）
            Key k = slotKey(slot);
            prepareKey(ctx, k);
            *eaten = core_->test(k) != KeyResult::Pass;
            diag("hotkey test slot=%d eaten=%d", slot, *eaten ? 1 : 0);
            return S_OK;
        }
        if (modifierDown()) { closeSticker(); return S_OK; }
        Key k;
        if (!translateKey(wp, lp, k)) return S_OK;
        if (stickerOpen_) {
            if (isStickerKey(k)) { *eaten = TRUE; return S_OK; }
            closeSticker();
        }
        prepareKey(ctx, k);
        *eaten = core_->test(k) != KeyResult::Pass;
    } catch (...) {
        *eaten = FALSE;
    }
    diag("OnTestKeyDown ctx=%d eaten=%d", ctx ? 1 : 0, *eaten ? 1 : 0);
    return S_OK;
}

STDMETHODIMP TextService::OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    lastKeyAt_ = GetTickCount64();
    watchDoubleCtrl(wp, lp, true);
    try {
        if (!ensureCore()) return S_OK;
        secureNow_ = !core_->composing() && secureField(ctx);
        if (secureNow_) {
            core_->otherKeyDown();
            return S_OK;
        }
        if (isShiftKey(wp)) {
            // 切输入法的组合键（Ctrl / Alt + Shift）里的 Shift 不算单按：刚切过来 0.4 秒内不认
            if (modifierDown() || GetTickCount64() - activatedAt_ < 400) core_->otherKeyDown(); else core_->shiftDown();
            return S_OK;
        }
        core_->otherKeyDown();
        if (isModifierKey(wp)) return S_OK;
        if (togglePunctuationKey(wp, true)) { *eaten = TRUE; return S_OK; }
        if (int slot = hotkeySlot(wp)) {
            closeSticker();
            Key k = slotKey(slot);
            prepareKey(ctx, k);
            KeyResult r = core_->handle(k);
            *eaten = r == KeyResult::Eaten;
            voiceAt_ = 0;
            apply(ctx);
            if (*eaten && GetKeyState(VK_MENU) < 0) maskAlt();
            diag("hotkey slot=%d eaten=%d", slot, *eaten ? 1 : 0);
            return S_OK;
        }
        if (modifierDown()) { closeSticker(); return S_OK; }
        Key k;
        if (!translateKey(wp, lp, k)) return S_OK;
        if (stickerOpen_) {
            if (isStickerKey(k)) {
                std::string reply;
                bool ok = helper::transact(std::string("stickerkey") + kSep + stickerKeyName(k), reply, 1500, false);
                if (!ok || reply != std::string("ok") + kSep + "open") stickerOpen_ = false;
                // 面板已经被鼠标关掉（gone）或后台没回话：这个键照常处理
                if (ok && reply != std::string("ok") + kSep + "gone") {
                    *eaten = TRUE;
                    return S_OK;
                }
            } else {
                closeSticker();
            }
        }
        prepareKey(ctx, k);
        KeyResult r = core_->handle(k);
        *eaten = r == KeyResult::Eaten;
        if (k.kind == Key::Char || k.kind == Key::Space || k.kind == Key::Enter || k.kind == Key::Backspace) typedAt_ = GetTickCount64();
        voiceAt_ = 0;   // 按过键了：语音那段要么拿回来了，要么用户接着打字
        apply(ctx);
    } catch (...) {
    }
    diag("OnKeyDown ctx=%d eaten=%d", ctx ? 1 : 0, *eaten ? 1 : 0);
    return S_OK;
}

bool TextService::isStickerKey(const Key& k) {
    switch (k.kind) {
    case Key::Left: case Key::Right: case Key::Enter: case Key::Tab: case Key::Escape: return true;
    case Key::Char: return k.ch >= '1' && k.ch <= '9';
    default: return false;
    }
}

std::string TextService::stickerKeyName(const Key& k) {
    switch (k.kind) {
    case Key::Left: return "left";
    case Key::Right: return "right";
    case Key::Enter: return "enter";
    case Key::Tab: return "tab";
    case Key::Escape: return "esc";
    default: return std::string(1, char(k.ch));
    }
}

void TextService::closeSticker() {
    if (!stickerOpen_) return;
    stickerOpen_ = false;
    helper::notify(std::string("stickerkey") + kSep + "close");
}

static ITfContext* compositionContext(ITfComposition* comp) {
    if (!comp) return nullptr;
    ITfRange* r = nullptr;
    ITfContext* c = nullptr;
    if (SUCCEEDED(comp->GetRange(&r))) {
        r->GetContext(&c);
        r->Release();
    }
    return c;
}

void TextService::refreshPrefs() {
    const Prefs& p = Prefs::current();
    core_->prefs.tabOrder = p.tabOrder();
    core_->prefs.hotkeyTargets = p.hotkeyOrder();
    core_->prefs.hotkeyKeys.clear();
    for (const auto& l : p.langKeys) core_->prefs.hotkeyKeys.push_back(utf8(Prefs::hotkeyText(l.key)));
    core_->prefs.partnerLanguage = p.partnerLanguage;
    core_->prefs.replyFresh = p.replyFresh;
    core_->prefs.meaningLanguage = p.meaningLanguage;
    core_->prefs.showMeaning = p.showMeaning;
}

void TextService::onPanelAction(const std::string& id) {
    if (!ensureCore()) return;
    ITfContext* ctx = compositionContext(composition_);
    if (!ctx && watchedCtx_) {
        ctx = watchedCtx_;
        ctx->AddRef();
    }
    if (!ctx) return;
    try {
        Key k;
        bool ok = true;
        if (id.rfind("translate", 0) == 0) {
            // translate:<语言> = 按这种语言的翻译键（0.8.12 起没有 Tab 翻译了）；表里没有它就按「常用」
            std::string lang = id.size() > 10 ? id.substr(10) : "";
            const auto& t = core_->prefs.hotkeyTargets;
            auto it = std::find(t.begin(), t.end(), lang);
            k = slotKey(it == t.end() ? 0 : int(it - t.begin()) + 1);
        } else if (id == "polish") {
            k = slotKey(kPolishSlot);   // 0.8.2：润色按钮 = 润色键（按说话风格），⇧Tab 的风格选单删了
        } else if (id == "send") {
            k.kind = Key::Enter;
        } else if (id == "cancel") {
            k.kind = Key::Escape;
        } else if (id == "page:prev" || id == "page:next") {
            k.kind = id == "page:next" ? Key::PageDown : Key::PageUp;
        } else if (id.rfind("mode:", 0) == 0) {
            typefly::InputMode m;
            if (typefly::inputModeFromTag(id.substr(5), m)) {
                bool wasSelection = selectionBar_ && !core_->composing();
                chooseMode(m, wasSelection ? nullptr : ctx, "button");
                if (wasSelection) {   // 选中文字的按钮条：留着，只换高亮
                    selBar_.currentMode = modeTag(m);
                    window_.show(selBar_, lastCaret_.bottom ? lastCaret_ : fallbackCaretRect());
                    selectionBar_ = true;
                }
            }
            ok = false;
        } else if (id.rfind("seg:", 0) == 0) {
            // 日文变换：点了一段（改那一段）或 ◀ ▶（缩短 / 加长正在改的那段）
            std::string what = id.substr(4);
            bool done = what == "shrink" ? core_->resizeSegment(-1)
                      : what == "grow"   ? core_->resizeSegment(1)
                                         : core_->focusSegment(std::atoi(what.c_str()));
            if (done) {
                lastKeyAt_ = GetTickCount64();
                apply(ctx);
            }
            ok = false;
        } else if (id.rfind("pick:", 0) == 0) {
            int n = std::atoi(id.c_str() + 5);
            k.kind = Key::Char;
            k.ch = char32_t('1' + n);
            k.click = true;
            ok = n >= 0 && n < 9;
        } else {
            ok = false;
        }
        if (ok) {
            lastKeyAt_ = GetTickCount64();
            closeSticker();
            selectionBar_ = false;
            prepareKey(ctx, k);
            core_->handle(k);
            voiceAt_ = 0;
            apply(ctx);
        }
    } catch (...) {
    }
    ctx->Release();
}

/// 程序告诉的输入框种类（InputScope）是密码、网址、邮箱、文件名、数字、电话这些：不该改写打的字母
bool TextService::plainField(ITfContext* ctx) {
    bool plain = false;
    fieldScopes(ctx, plain);
    return plain;
}

/// 读光标所在输入框的 InputScope。返回 1：密码、邮箱 / 用户名、登录名、电话、数字、半角英数（系统输入法在这些框里也直接打字）
int TextService::fieldScopes(ITfContext* ctx, bool& plain) {
    static const GUID kPropInputScope = {0x1713dd5a, 0x68e7, 0x4a5b, {0x9a, 0xf6, 0x59, 0x2a, 0x59, 0x5c, 0x77, 0x8d}};
    static const IID kIidInputScope = {0xfde1eaee, 0x6924, 0x4cdf, {0x91, 0xe7, 0xda, 0x38, 0xcf, 0xf5, 0x55, 0x9d}};
    plain = false;
    int secure = 0;
    editSession(ctx, TF_ES_SYNC | TF_ES_READ, [&](TfEditCookie ec) {
        ITfProperty* prop = nullptr;
        if (FAILED(ctx->GetProperty(kPropInputScope, &prop)) || !prop) return S_OK;
        TF_SELECTION sel{};
        ULONG got = 0;
        if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &got)) && got == 1 && sel.range) {
            VARIANT v;
            VariantInit(&v);
            if (SUCCEEDED(prop->GetValue(ec, sel.range, &v)) && v.vt == VT_UNKNOWN && v.punkVal) {
                ITfInputScope* is = nullptr;
                if (SUCCEEDED(v.punkVal->QueryInterface(kIidInputScope, (void**)&is)) && is) {
                    InputScope* scopes = nullptr;
                    UINT n = 0;
                    if (SUCCEEDED(is->GetInputScopes(&scopes, &n)) && scopes) {
                        for (UINT i = 0; i < n; i++) {
                            int s = scopes[i];
                            // 网址框不算：浏览器地址栏也是网址框，在里面打英文单词搜东西要有候选（网址里的 . / : 本来就照原样）
                            if ((s > IS_URL && s <= IS_LOGINNAME) || (s >= IS_DIGITS && s <= IS_TELEPHONE_LOCALNUMBER) || s == IS_PRIVATE)
                                plain = true;
                            // 网址框（浏览器地址栏也是）不算：地址栏里还要能打中文搜东西
                            if ((s >= IS_EMAIL_USERNAME && s <= IS_LOGINNAME) || s == IS_PASSWORD || s == IS_DIGITS || s == IS_NUMBER ||
                                (s >= IS_TELEPHONE_FULLTELEPHONENUMBER && s <= IS_TELEPHONE_LOCALNUMBER) || s == IS_ALPHANUMERIC_HALFWIDTH)
                                secure = 1;
                        }
                        CoTaskMemFree(scopes);
                    }
                    is->Release();
                }
            }
            VariantClear(&v);
            sel.range->Release();
        }
        prop->Release();
        return S_OK;
    });
    return secure;
}

bool TextService::secureField(ITfContext* ctx) {
    if (!ctx) return false;
    ULONGLONG now = GetTickCount64();
    if (ctx == secureCtx_ && now - secureAt_ < 500) return secureCached_;
    bool secure = false;
    // 程序说这个框不要输入法（密码框常这样）
    ITfCompartmentMgr* cm = nullptr;
    if (SUCCEEDED(ctx->QueryInterface(IID_ITfCompartmentMgr, (void**)&cm)) && cm) {
        for (const GUID* g : {&GUID_COMPARTMENT_KEYBOARD_DISABLED, &GUID_COMPARTMENT_EMPTYCONTEXT}) {
            ITfCompartment* c = nullptr;
            if (SUCCEEDED(cm->GetCompartment(*g, &c)) && c) {
                VARIANT v;
                VariantInit(&v);
                if (SUCCEEDED(c->GetValue(&v)) && v.vt == VT_I4 && v.lVal) secure = true;
                VariantClear(&v);
                c->Release();
            }
        }
        cm->Release();
    }
    if (!secure) {
        bool plain = false;
        secure = fieldScopes(ctx, plain) == 1;
    }
    // 老式 Windows 输入框：密码框（ES_PASSWORD）
    if (!secure) {
        GUITHREADINFO gti{};
        gti.cbSize = sizeof(gti);
        if (GetGUIThreadInfo(GetCurrentThreadId(), &gti) && gti.hwndFocus) {
            wchar_t cls[32] = {0};
            GetClassNameW(gti.hwndFocus, cls, 32);
            if ((_wcsicmp(cls, L"Edit") == 0 || wcsstr(cls, L"EDIT")) && (GetWindowLongW(gti.hwndFocus, GWL_STYLE) & ES_PASSWORD))
                secure = true;
        }
    }
    if (secure != secureCached_ || ctx != secureCtx_) diag("secure field %d", secure ? 1 : 0);
    secureCtx_ = ctx;
    secureAt_ = now;
    secureCached_ = secure;
    return secure;
}

/// Ctrl+.：中文标点 ↔ 英文标点（微软拼音、搜狗一样）
bool TextService::togglePunctuationKey(WPARAM wp, bool doIt) {
    if (wp != VK_OEM_PERIOD || GetKeyState(VK_CONTROL) >= 0 || GetKeyState(VK_MENU) < 0 || GetKeyState(VK_SHIFT) < 0 ||
        GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0)
        return false;
    if (mode_ != typefly::InputMode::Hans && mode_ != typefly::InputMode::Hant && mode_ != typefly::InputMode::Japanese) return false;
    if (typefly::ImeCore::english || (core_ && core_->composing())) return false;
    if (doIt) {
        bool on = !Prefs::current(true).chinesePunctuation;
        Prefs::setFlag(L"ChinesePunctuation", on);
        if (core_) core_->prefs.chinesePunctuation = on;
        window_.bubble(on ? L"中文标点 。，" : L"英文标点 .,",
                       lastCaret_.bottom ? lastCaret_ : fallbackCaretRect());
    }
    return true;
}

void TextService::prepareKey(ITfContext* ctx, const Key& k) {
    const Prefs& p = Prefs::current();
    core_->prefs.tabOrder = p.tabOrder();
    core_->prefs.hotkeyTargets = p.hotkeyOrder();
    core_->prefs.partnerLanguage = p.partnerLanguage;
    core_->prefs.replyFresh = p.replyFresh;
    core_->prefs.polishKeyText = utf8(Prefs::hotkeyText(p.hotkeys[9]));
    core_->prefs.writingStyle = p.writingStyle;
    core_->prefs.chinesePunctuation = p.chinesePunctuation;
    core_->prefs.emoji = p.emoji;
    core_->prefs.englishWords = p.englishWords;
    core_->prefs.meaningLanguage = p.meaningLanguage;
    core_->prefs.showMeaning = p.showMeaning;
    core_->externalText = voiceActive();
    // 英文：密码、网址、邮箱、数字这些框里字母直接打出去（看程序告诉的输入框种类）
    if (mode_ == typefly::InputMode::English && !core_->composing() && k.kind == Key::Char) core_->plainField = ctx && plainField(ctx);
    if (!core_->composing() && k.kind == Key::Char) syncLearned();
    // 打 . , 前看光标前是什么字：数字、字母后面的点保持半角（3.14、example.com）
    core_->charBeforeCaret = 0;
    if (ctx && !core_->composing() && k.kind == Key::Char && (k.ch == '.' || k.ch == ',')) {
        std::wstring before;
        editSession(ctx, TF_ES_SYNC | TF_ES_READ, [this, ctx, &before](TfEditCookie ec) {
            before = textBeforeCaret(ec, ctx, 1);
            return S_OK;
        });
        if (!before.empty() && before.back() < 0x80) core_->charBeforeCaret = char32_t(before.back());
        else if (!before.empty()) core_->charBeforeCaret = 0x3000;   // 中文、假名：照常出 。，
    }
    core_->prefs.inputModes = enabledModes();
    // 别的程序里换了输入语言（中日英按钮、Shift、右键菜单）：这里也跟着换
    if (!core_->composing()) {
        typefly::InputMode m = chosenMode();
        if (m != mode_) {
            diag("follow menu -> mode %s", modeTag(m));
            setMode(m);
        }
    }
    std::string give;
    bool fromSelection = false;
    if (ctx && core_->wantsReclaimCheck(k)) {
        std::wstring before, selected;
        editSession(ctx, TF_ES_SYNC | TF_ES_READ, [this, ctx, &before, &selected](TfEditCookie ec) {
            selected = selectedText(ec, ctx);
            if (selected.empty()) before = textBeforeCaret(ec, ctx, 2000);
            return S_OK;
        });
        std::wstring run = utf16(core_->run());
        if (!selected.empty()) {
            // 选字就翻译：单按翻译键时选中的中文译成外文、外文（日文、英文…）译成中文；
            // 润色键和 `（表情包）只接中文，免得在代码编辑器里抢走 ` 键
            std::string sel = utf8(selected);
            std::string lang = typefly::detectLanguage(sel);
            bool translateOnly = k.kind == Key::Translate;
            if (lang == "zh" || (translateOnly && !lang.empty())) { give = sel; fromSelection = true; }
        } else if (!run.empty() && before.size() >= run.size() && before.compare(before.size() - run.size(), run.size(), run) == 0 &&
                   ((k.kind != Key::Translate && k.kind != Key::Polish) || GetTickCount64() - typedAt_ < 20000 ||
                    GetTickCount64() - voiceRunAt_ < 120000)) {
            // 翻译键：只拿 20 秒内刚打的（打完过一会儿再按，多半是给程序的快捷键）；按住说话上屏的那段 2 分钟内都拿
            give = core_->run();
        } else if ((k.kind == Key::Translate || k.kind == Key::Polish) && core_->externalText) {
            // 刚用 Win+H 语音输入：光标前这一段
            size_t nl = before.find_last_of(L"\r\n\v\x2029");
            std::wstring para = nl == std::wstring::npos ? before : before.substr(nl + 1);
            size_t a = para.find_first_not_of(L" \t\x3000");
            if (a != std::wstring::npos) give = utf8(para.substr(a));
        }
    }
    core_->setReclaimable(give, fromSelection);
}

STDMETHODIMP TextService::OnTestKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    watchDoubleCtrl(wp, lp, false);
    if (secureNow_) return S_OK;   // 账号、密码框：Shift 不切语言
    *eaten = core_ && isShiftKey(wp) && core_->shiftUpToggles() && !modifierDown();
    return S_OK;
}

STDMETHODIMP TextService::OnKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) {
    if (!eaten) return E_INVALIDARG;
    *eaten = FALSE;
    watchDoubleCtrl(wp, lp, false);
    if (secureNow_) return S_OK;
    if (core_ && isShiftKey(wp) && core_->shiftUpToggles() && !modifierDown()) {
        // 0.8.8（用户 12-14「Shift 轮流全部」）：单按 Shift 按 设置 › 输入语言 的顺序换到下一种打开的语言，
        // 连着快按每一下都算（不再有 300 毫秒保护）；光标旁的提示跟着换字。
        // 还在「字母直接打出去」的状态里（Ctrl + 空格、密码框留下的）就先回来
        if (typefly::ImeCore::english) toggleEnglish(ctx);
        else chooseMode(core_->nextMode(), ctx, "shift");
        *eaten = TRUE;
    }
    return S_OK;
}

void TextService::toggleEnglish(ITfContext* ctx) {
    if (!ensureCore()) return;
    try {
        core_->toggleEnglish();
        apply(ctx);
        syncCompartments();
    } catch (...) {
    }
    if (langBar_) langBar_->update();
}

// MARK: - 改文档

HRESULT TextService::editSession(ITfContext* ctx, DWORD flags, std::function<HRESULT(TfEditCookie)> fn) {
    // 自己改的字不算「语音输入进来的」
    auto marked = [this, fn = std::move(fn)](TfEditCookie ec) {
        HRESULT hr = fn(ec);
        lastOwnEditAt_ = GetTickCount64();
        return hr;
    };
    lastOwnEditAt_ = GetTickCount64();
    auto* s = new (std::nothrow) EditSession(static_cast<ITfTextInputProcessorEx*>(this), ctx, std::move(marked));
    if (!s) return E_OUTOFMEMORY;
    HRESULT hrSession = E_FAIL;
    HRESULT hr = ctx->RequestEditSession(clientId_, s, flags, &hrSession);
    s->Release();
    if (FAILED(hr) || FAILED(hrSession)) diag("edit session failed hr=%08lx session=%08lx", hr, hrSession);
    return SUCCEEDED(hr) ? hrSession : hr;
}

/// 正在打的这段所在的文档（语言栏按钮点击时没有 ctx）

void TextService::apply(ITfContext* ctx) {
    std::vector<Op> ops = core_->takeOps();
    std::vector<Op> edits, notices, requests, meanings;
    std::wstring bubble;
    for (auto& op : ops) {
        switch (op.kind) {
        case Op::Bubble: bubble = utf16(op.text); break;
        case Op::Notice: notices.push_back(op); break;
        case Op::Request: requests.push_back(op); break;
        case Op::Meaning: meanings.push_back(op); break;
        default: edits.push_back(op); break;
        }
    }
    typefly::PanelModel panel = core_->panel();
    selectionBar_ = false;
    // 没在打字、刚上屏了一句：光标下留一条小按钮「译成日文」「润色」（不会按右 Ctrl 也能用）
    // English：打完一个词停 0.8 秒没再打才出（不挡着正在打的字）
    if (!panel.visible && mode_ == typefly::InputMode::English && !idleBarDue_) {
        if (core_->idleBar().visible && ensureMsgWindow()) SetTimer(msgWindow_, kIdleBarTimer, 800, nullptr);
    } else if (!panel.visible) {
        panel = core_->idleBar();
        // 翻译按钮默认不显示：刚打完一句不弹按钮条（0.8.14 起也不再闪快捷键小提示，用户：不需要弹窗说明使用方式）
        if (panel.visible && !Prefs::current().barActions) panel.visible = false;
    }
    idleBarDue_ = false;
    ITfContext* owned = nullptr;
    if (!ctx) ctx = owned = compositionContext(composition_);
    if (!edits.empty() && ctx) {
        editSession(ctx, TF_ES_ASYNCDONTCARE | TF_ES_READWRITE, [this, ctx, edits, panel, meanings](TfEditCookie ec) {
            haveFirstChar_ = false;
            for (const auto& e : edits) {
                if (e.kind == Op::Commit) commitText(ec, ctx, utf16(e.text));
                else if (e.kind == Op::Reclaim) { if (!reclaim(ec, ctx, utf16(e.text), e.arg == "selection")) diag("reclaim failed"); }
                else setComposition(ec, ctx, utf16(e.text));
            }
            RECT rc;
            if (!caretRect(ec, ctx, rc)) rc = fallbackCaretRect();
            lastCaret_ = rc;
            // 0.8.13 意思卡片：刚上屏的整段 = 第一个字 ～ 上屏后的光标（多行译文也不被盖住）；第一个字取不到就只用光标这一行
            RECT block = rc;
            if (haveFirstChar_ && firstCharRect_.top <= rc.top) {
                block.left = firstCharRect_.left;
                block.top = firstCharRect_.top;
                block.right = std::max(firstCharRect_.right, rc.right);
                block.bottom = std::max(firstCharRect_.bottom, rc.bottom);
            }
            for (const auto& m : meanings) startMeaning(m.text, m.arg, block);
            if (panel.visible) {
                window_.show(panel, rc);
                sendCaret(rc);
            } else {
                window_.hide();
            }
            return S_OK;
        });
    } else if (panel.visible) {
        window_.show(panel, lastCaret_.bottom ? lastCaret_ : fallbackCaretRect());
    } else {
        window_.hide();
    }
    SafeRelease(owned);
    if (!bubble.empty()) window_.bubble(bubble, lastCaret_.bottom ? lastCaret_ : fallbackCaretRect());
    for (const auto& n : notices)
        window_.notice(utf16(n.title), utf16(n.text), lastCaret_.bottom ? lastCaret_ : fallbackCaretRect(), int(n.seconds * 1000),
                       utf16(n.arg));
    if (edits.empty() || !ctx)
        for (const auto& m : meanings) startMeaning(m.text, m.arg, lastCaret_.bottom ? lastCaret_ : fallbackCaretRect());
    for (const auto& r : requests) {
        if (!ensureMsgWindow()) {
            core_->onResult(r.id, false, "自由输入法 Typefly出错：建不了窗口");
            continue;
        }
        std::string req = r.title + kSep + r.arg + kSep + r.text;
        if (r.title == "translate" || r.title == "polish") req += std::string(1, kSep) + "stream";   // 一边生成一边送回来
        if (r.title == "sticker") {
            const RECT& c = lastCaret_;
            req += kSep + std::to_string(c.left) + "," + std::to_string(c.top) + "," + std::to_string(c.right) + "," +
                   std::to_string(c.bottom);
            stickerOpen_ = true;
            stickerRequest_ = r.id;
        }
        helper::requestAsync(msgWindow_, r.id, req);
    }
}

void TextService::onIdleBarTimer() {
    if (msgWindow_) KillTimer(msgWindow_, kIdleBarTimer);
    if (!core_ || core_->composing() || !core_->idleBar().visible) return;
    idleBarDue_ = true;
    apply(nullptr);
}

void TextService::sendCaret(const RECT& rc) {
    ULONGLONG now = GetTickCount64();
    if (EqualRect(&rc, &sentCaret_) || now - sentCaretAt_ < 800) return;
    sentCaret_ = rc;
    sentCaretAt_ = now;
    helper::notify(std::string("caret") + kSep + std::to_string(rc.left) + "," + std::to_string(rc.top) + "," +
                   std::to_string(rc.right) + "," + std::to_string(rc.bottom));
}

// MARK: - 后台程序的结果

bool TextService::ensureMsgWindow() {
    if (msgWindow_ && IsWindow(msgWindow_)) return true;
    static bool registered = false;
    if (!registered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = DefWindowProcW;
        wc.hInstance = g_hInst;
        wc.lpszClassName = L"TypeflyServiceWindow";
        if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) registered = true;
    }
    msgWindow_ = CreateWindowExW(WS_EX_TOOLWINDOW, L"TypeflyServiceWindow", L"", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr,
                                 g_hInst, nullptr);
    if (!msgWindow_) return false;
    SetWindowLongPtrW(msgWindow_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    SetWindowLongPtrW(msgWindow_, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(&TextService::msgProc));
    return true;
}

LRESULT CALLBACK TextService::msgProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_TIMER && wp == kIdleBarTimer) {
        auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (!self) { KillTimer(hwnd, wp); return 0; }
        self->AddRef();
        try {
            self->onIdleBarTimer();
        } catch (...) {}
        self->Release();
        return 0;
    }
    if (msg == WM_TYPEFLY_HOTKEY || msg == WM_TYPEFLY_HOTKEY_DO) {
        auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        LRESULT r = 0;
        if (self) {
            self->AddRef();
            try {
                if (msg == WM_TYPEFLY_HOTKEY) r = self->onHelperHotkey(int(wp), DWORD(lp));
                else self->onHotkeyDo(int(wp));
            } catch (...) {}
            self->Release();
        }
        return r;
    }
    if (msg == WM_COPYDATA || msg == WM_TYPEFLY_VOICE_DO) {
        auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        LRESULT r = 0;
        if (self) {
            self->AddRef();
            try {
                if (msg == WM_TYPEFLY_VOICE_DO) self->onVoiceDo();
                else if (auto* cd = reinterpret_cast<const COPYDATASTRUCT*>(lp); cd && cd->dwData == kVoiceCopyData && cd->lpData &&
                         cd->cbData >= sizeof(wchar_t) && cd->cbData < 64 * 1024)
                    r = self->onVoiceCopy(std::wstring(static_cast<const wchar_t*>(cd->lpData), cd->cbData / sizeof(wchar_t))) ? 1 : 0;
            } catch (...) {}
            self->Release();
        }
        return r;
    }
    if (msg == WM_TYPEFLY_DOUBLECTRL) {
        auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (self) {
            self->AddRef();
            try { self->onDoubleCtrl(DWORD(lp)); } catch (...) {}
            self->Release();
        }
        return 0;
    }
    if (msg == WM_TYPEFLY_RESULT) {
        auto* r = reinterpret_cast<HelperResult*>(lp);
        auto* self = reinterpret_cast<TextService*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (self) {
            self->AddRef();
            try { self->onHelperResult(r); } catch (...) {}
            self->Release();
        }
        delete r;
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

void TextService::onHelperResult(HelperResult* r) {
    if (!r || !core_) return;
    if (r->id == stickerRequest_) {
        if (!r->ok) {
            stickerOpen_ = false;
            window_.notice(L"做不了表情包", utf16(r->text), lastCaret_.bottom ? lastCaret_ : fallbackCaretRect(), 6000);
        }
        return;
    }
    if (r->partial) core_->onPartial(r->id, r->text);
    else core_->onResult(r->id, r->ok, r->text);
    apply(nullptr);
}

// MARK: - 翻译后显示母语意思（0.8.6）

void TextService::startMeaning(const std::string& text, const std::string& lang, const RECT& rc) {
    dismissMeaning();
    if (!core_) return;
    const std::string native = core_->prefs.meaningLanguage.empty() ? std::string("zh") : core_->prefs.meaningLanguage;
    // meaningcard · 第几次 · 刚上屏那段的位置（0.8.13 起：第一个字到光标；以前只是光标） · 母语 · 译文 · 译文的语言。后台显示「正在核对意思…」，一边收一边显示，
    // 8 秒 + 每 10 个字 1 秒（最多 20 秒）；没能核对显示 3 秒。原文、译文、意思都不写日志
    helper::notify(std::string("meaningcard") + kSep + std::to_string(++meaningSeq_) + kSep + std::to_string(rc.left) + "," +
                   std::to_string(rc.top) + "," + std::to_string(rc.right) + "," + std::to_string(rc.bottom) + kSep + native + kSep + text +
                   kSep + lang);
    meaningShown_ = true;
    diag("meaning requested lang=%s chars=%u", lang.c_str(), unsigned(text.size()));
}

void TextService::dismissMeaning() {
    if (!meaningShown_) return;
    meaningShown_ = false;
    // 带上第几次：收起比显示先到（两条各走各的线程）时，那张就不再弹出来
    helper::notify(std::string("cardhide") + kSep + std::to_string(meaningSeq_));
}

// MARK: - 拿回刚上屏的字

/// 光标位置（有下划线时是下划线的开头），选中了一段字时返回空
ITfRange* TextService::caretAnchor(TfEditCookie ec, ITfContext* ctx) {
    ITfRange* anchor = nullptr;
    if (composition_) {
        ITfRange* r = nullptr;
        if (SUCCEEDED(composition_->GetRange(&r)) && r) {
            r->Clone(&anchor);
            r->Release();
        }
    } else {
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched && sel.range) {
            BOOL empty = FALSE;
            if (SUCCEEDED(sel.range->IsEmpty(ec, &empty)) && empty) anchor = sel.range;
            else sel.range->Release();
        }
    }
    if (anchor) anchor->Collapse(ec, TF_ANCHOR_START);
    return anchor;
}

std::wstring TextService::textBeforeCaret(TfEditCookie ec, ITfContext* ctx, LONG max) {
    std::wstring out;
    ITfRange* anchor = caretAnchor(ec, ctx);
    if (!anchor) return out;
    LONG moved = 0;
    if (SUCCEEDED(anchor->ShiftStart(ec, -max, &moved, nullptr)) && moved < 0) {
        std::wstring buf(size_t(-moved) + 1, L'\0');
        ULONG got = 0;
        if (SUCCEEDED(anchor->GetText(ec, 0, &buf[0], ULONG(-moved), &got))) out.assign(buf.c_str(), got);
    }
    anchor->Release();
    return out;
}

static constexpr ULONG kMaxSelection = 4000;

std::wstring TextService::selectedText(TfEditCookie ec, ITfContext* ctx) {
    std::wstring out;
    if (composition_) return out;
    TF_SELECTION sel[2]{};
    ULONG fetched = 0;
    if (FAILED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 2, sel, &fetched)) || fetched == 0) return out;
    if (fetched == 1 && sel[0].range) {
        BOOL empty = TRUE;
        if (SUCCEEDED(sel[0].range->IsEmpty(ec, &empty)) && !empty) {
            std::wstring buf(kMaxSelection + 1, L'\0');
            ULONG got = 0;
            // 读满了说明可能没读全：不接（宁可不动，也不能只替换一半）
            if (SUCCEEDED(sel[0].range->GetText(ec, 0, &buf[0], kMaxSelection + 1, &got)) && got > 0 && got <= kMaxSelection)
                out.assign(buf.c_str(), got);
        }
    }
    for (ULONG i = 0; i < fetched; i++) SafeRelease(sel[i].range);
    return out;
}

bool TextService::reclaim(TfEditCookie ec, ITfContext* ctx, const std::wstring& text, bool selection) {
    if (text.empty()) return false;
    ITfRange* r = nullptr;
    LONG len = LONG(text.size()), moved = 0;
    bool located = false;
    if (selection) {
        // 选中的那段：确认还是这些字，下划线就盖在它上面
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (!composition_ && SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched && sel.range) {
            r = sel.range;
            located = true;
        }
    } else {
        r = caretAnchor(ec, ctx);
        located = r && SUCCEEDED(r->ShiftStart(ec, -len, &moved, nullptr)) && moved == -len;
    }
    if (!r) return false;
    bool ok = false;
    if (located) {
        std::wstring buf(size_t(len) + 1, L'\0');
        ULONG got = 0;
        // 多读一个字：范围比 text 长（选中的变了）也不接
        if (SUCCEEDED(r->GetText(ec, 0, &buf[0], ULONG(len) + 1, &got)) && got == ULONG(len) &&
            buf.compare(0, size_t(len), text) == 0) {
            if (composition_) {
                ok = SUCCEEDED(composition_->ShiftStart(ec, r));
            } else {
                ITfContextComposition* cc = nullptr;
                if (SUCCEEDED(ctx->QueryInterface(__uuidof(ITfContextComposition), reinterpret_cast<void**>(&cc)))) {
                    ITfComposition* comp = nullptr;
                    if (SUCCEEDED(cc->StartComposition(ec, r, static_cast<ITfCompositionSink*>(this), &comp)) && comp) {
                        SafeRelease(composition_);
                        composition_ = comp;
                        ok = true;
                    }
                    cc->Release();
                }
            }
        }
    }
    r->Release();
    return ok;
}

// MARK: - 语音输入进来的字

void TextService::watchContext(ITfDocumentMgr* dm) {
    if (watchedCtx_) {
        ITfSource* src = nullptr;
        if (textEditCookie_ != TF_INVALID_COOKIE &&
            SUCCEEDED(watchedCtx_->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
            src->UnadviseSink(textEditCookie_);
            src->Release();
        }
        textEditCookie_ = TF_INVALID_COOKIE;
        SafeRelease(watchedCtx_);
    }
    if (!dm) return;
    ITfContext* ctx = nullptr;
    if (FAILED(dm->GetTop(&ctx)) || !ctx) return;
    ITfSource* src = nullptr;
    if (SUCCEEDED(ctx->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
        if (SUCCEEDED(src->AdviseSink(__uuidof(ITfTextEditSink), static_cast<ITfTextEditSink*>(this), &textEditCookie_)))
            watchedCtx_ = ctx, ctx = nullptr;
        else
            textEditCookie_ = TF_INVALID_COOKIE;
        src->Release();
    }
    SafeRelease(ctx);
}

bool TextService::voiceActive() const { return voiceAt_ && GetTickCount64() - voiceAt_ < 120000; }

STDMETHODIMP TextService::OnEndEdit(ITfContext* ctx, TfEditCookie ec, ITfEditRecord* rec) {
    try {
        if (!ctx || composition_ || typefly::ImeCore::english) return S_OK;
        ULONGLONG now = GetTickCount64();
        // 选中了一段字（鼠标拖、⇧方向键）：光标下弹按钮「译成中文」/「译成日文」「润色」；取消选中就收起
        BOOL selChanged = FALSE;
        if (rec && SUCCEEDED(rec->GetSelectionStatus(&selChanged)) && selChanged && now - lastOwnEditAt_ > 600 && ensureCore()) {
            std::wstring sel = selectedText(ec, ctx);
            typefly::PanelModel bar;
            if (!sel.empty() && sel.find_first_not_of(L" \t\r\n\x3000") != std::wstring::npos) {
                // 在正在打字的输入框里选的：不是对方的话（选中回复不记）
                static ULONGLONG selinSentAt = 0;
                if (now - selinSentAt > 300) { selinSentAt = now; helper::notify("selin"); }
                refreshPrefs();
                bar = core_->selectionBar(utf8(sel));
                if (!Prefs::current().barActions) bar.visible = false;   // 按钮默认不显示：选中后按翻译键、润色键
            }
            if (bar.visible) {
                RECT rc;
                if (!caretRect(ec, ctx, rc)) rc = fallbackCaretRect();
                lastCaret_ = rc;
                window_.show(bar, rc);
                selBar_ = bar;
                selectionBar_ = true;
                return S_OK;
            }
            // 鼠标点到别处：选中的字、刚上屏的那句的按钮条都收起（打字时光标也会动，那不算）
            if (selectionBar_ || (window_.showingPanel() && now - lastKeyAt_ > 600)) {
                window_.hide();
                selectionBar_ = false;
            }
        }
        // 打字、粘贴（Ctrl + V 也是按键）、自己上屏的字都不算
        if (now - lastKeyAt_ < 600 || now - lastOwnEditAt_ < 600) return S_OK;
        std::wstring before = textBeforeCaret(ec, ctx, 2000);
        size_t nl = before.find_last_of(L"\r\n\v\x2029");
        std::wstring para = nl == std::wstring::npos ? before : before.substr(nl + 1);
        size_t a = para.find_first_not_of(L" \t\x3000");
        para = a == std::wstring::npos ? L"" : para.substr(a);
        if (para.size() < 4 || para == voiceText_) return S_OK;
        voiceText_ = para;
        voiceAt_ = now;
        RECT rc;
        if (!caretRect(ec, ctx, rc)) rc = lastCaret_.bottom ? lastCaret_ : fallbackCaretRect();
        lastCaret_ = rc;
        // 0.8.14（用户：不需要弹窗说明使用方式）：以前这里在光标旁弹「输入框 · 说完按 Tab 翻译」卡片显示整段，删了。
        // 整段照旧记在 voiceText_：说完按翻译键、润色键还是拿这一段
    } catch (...) {
    }
    return S_OK;
}

/// 0.8.3：左键点任务栏的「中 / 英」：后台程序弹出输入语言菜单（换语言、设置…），和 Mac 菜单栏一样
void TextService::openLanguageMenu(POINT pt) {
    AllowSetForegroundWindow(ASFW_ANY);   // 让后台程序的菜单拿到焦点（点别处才会收起）
    helper::notify(std::string("langmenu") + kSep + std::to_string(pt.x) + "," + std::to_string(pt.y), true);
}

void TextService::helperMenu(const char* what, POINT pt) {
    AllowSetForegroundWindow(ASFW_ANY);
    helper::notify(std::string("menu") + kSep + what + kSep + std::to_string(pt.x) + "," + std::to_string(pt.y), true);
}

void TextService::openSettings(POINT pt) {
    AllowSetForegroundWindow(ASFW_ANY);   // 让后台程序的面板能出到最前面、能打字
    helper::notify(std::string("settings") + kSep + std::to_string(pt.x) + "," + std::to_string(pt.y) + kSep + "toggle" + kSep +
                       std::to_string(GetTickCount64()), true);   // 点击的时间：后台程序记下慢在哪
}

bool TextService::startComposition(TfEditCookie ec, ITfContext* ctx) {
    ITfInsertAtSelection* ins = nullptr;
    ITfContextComposition* cc = nullptr;
    ITfRange* range = nullptr;
    bool ok = false;
    if (SUCCEEDED(ctx->QueryInterface(__uuidof(ITfInsertAtSelection), reinterpret_cast<void**>(&ins))) &&
        SUCCEEDED(ins->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, &range)) && range &&
        SUCCEEDED(ctx->QueryInterface(__uuidof(ITfContextComposition), reinterpret_cast<void**>(&cc)))) {
        ITfComposition* comp = nullptr;
        if (SUCCEEDED(cc->StartComposition(ec, range, static_cast<ITfCompositionSink*>(this), &comp)) && comp) {
            SafeRelease(composition_);
            composition_ = comp;
            TF_SELECTION sel{};
            sel.range = range;
            sel.style.ase = TF_AE_NONE;
            sel.style.fInterimChar = FALSE;
            ctx->SetSelection(ec, 1, &sel);
            ok = true;
        }
    }
    SafeRelease(cc);
    SafeRelease(range);
    SafeRelease(ins);
    return ok;
}

void TextService::setAttribute(TfEditCookie ec, ITfContext* ctx, ITfRange* range, bool on) {
    ITfProperty* prop = nullptr;
    if (FAILED(ctx->GetProperty(GUID_PROP_ATTRIBUTE, &prop))) return;
    if (on && inputAttr_ != TF_INVALID_GUIDATOM) {
        VARIANT v;
        v.vt = VT_I4;
        v.lVal = LONG(inputAttr_);
        prop->SetValue(ec, range, &v);
    } else {
        prop->Clear(ec, range);
    }
    prop->Release();
}

void TextService::moveCaretToEnd(TfEditCookie ec, ITfContext* ctx, ITfRange* range) {
    ITfRange* end = nullptr;
    if (FAILED(range->Clone(&end))) return;
    end->Collapse(ec, TF_ANCHOR_END);
    TF_SELECTION sel{};
    sel.range = end;
    sel.style.ase = TF_AE_NONE;
    sel.style.fInterimChar = FALSE;
    ctx->SetSelection(ec, 1, &sel);
    end->Release();
}

void TextService::setComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text) {
    if (text.empty()) {
        if (!composition_) return;
        ITfRange* r = nullptr;
        if (SUCCEEDED(composition_->GetRange(&r))) {
            setAttribute(ec, ctx, r, false);
            r->SetText(ec, 0, L"", 0);
            r->Release();
        }
        composition_->EndComposition(ec);
        SafeRelease(composition_);
        return;
    }
    if (!composition_ && !startComposition(ec, ctx)) return;
    ITfRange* r = nullptr;
    if (FAILED(composition_->GetRange(&r))) return;
    r->SetText(ec, 0, text.c_str(), LONG(text.size()));
    setAttribute(ec, ctx, r, true);
    moveCaretToEnd(ec, ctx, r);
    r->Release();
}

void TextService::commitText(TfEditCookie ec, ITfContext* ctx, const std::wstring& text) {
    if (!composition_ && !startComposition(ec, ctx)) {
        // 开不了下划线（只读之类）：直接插到光标处
        ITfInsertAtSelection* ins = nullptr;
        if (SUCCEEDED(ctx->QueryInterface(__uuidof(ITfInsertAtSelection), reinterpret_cast<void**>(&ins)))) {
            ITfRange* r = nullptr;
            if (SUCCEEDED(ins->InsertTextAtSelection(ec, 0, text.c_str(), LONG(text.size()), &r)) && r) {
                rememberFirstChar(ec, ctx, r);
                moveCaretToEnd(ec, ctx, r);
                r->Release();
            }
            ins->Release();
        }
        return;
    }
    ITfRange* r = nullptr;
    if (SUCCEEDED(composition_->GetRange(&r))) {
        r->SetText(ec, 0, text.c_str(), LONG(text.size()));
        setAttribute(ec, ctx, r, false);
        rememberFirstChar(ec, ctx, r);
        moveCaretToEnd(ec, ctx, r);
        r->Release();
    }
    composition_->EndComposition(ec);
    SafeRelease(composition_);
}

void TextService::rememberFirstChar(TfEditCookie ec, ITfContext* ctx, ITfRange* committed) {
    haveFirstChar_ = false;
    ITfContextView* view = nullptr;
    if (!committed || FAILED(ctx->GetActiveView(&view)) || !view) return;
    ITfRange* first = nullptr;
    if (SUCCEEDED(committed->Clone(&first)) && first) {
        LONG moved = 0;
        first->Collapse(ec, TF_ANCHOR_START);
        if (SUCCEEDED(first->ShiftEnd(ec, 1, &moved, nullptr)) && moved == 1) {
            BOOL clipped = FALSE;
            RECT r{};
            if (SUCCEEDED(view->GetTextExt(ec, first, &r, &clipped)) && r.bottom > r.top && !(r.left == 0 && r.top == 0)) {
                firstCharRect_ = r;
                haveFirstChar_ = true;
            }
        }
        first->Release();
    }
    view->Release();
}

bool TextService::caretRect(TfEditCookie ec, ITfContext* ctx, RECT& rc) {
    ITfContextView* view = nullptr;
    if (FAILED(ctx->GetActiveView(&view)) || !view) return false;
    ITfRange* range = nullptr;
    if (composition_) {
        composition_->GetRange(&range);
    } else {
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (SUCCEEDED(ctx->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched) range = sel.range;
    }
    bool ok = false;
    if (range) {
        BOOL clipped = FALSE;
        RECT r{};
        if (SUCCEEDED(view->GetTextExt(ec, range, &r, &clipped)) &&
            !(r.left == 0 && r.top == 0 && r.right == 0 && r.bottom == 0)) {
            rc = r;
            ok = true;
        }
        range->Release();
    }
    view->Release();
    return ok;
}

// MARK: - 打字被打断

STDMETHODIMP TextService::OnCompositionTerminated(TfEditCookie ec, ITfComposition* comp) {
    diag("OnCompositionTerminated");
    // App 结束了下划线（比如鼠标点到别处）：按第一个候选上屏
    try {
        if (comp && core_ && core_->composing()) {
            std::wstring text = utf16(core_->takeEverything(false));
            ITfRange* r = nullptr;
            if (SUCCEEDED(comp->GetRange(&r))) {
                ITfContext* c = nullptr;
                if (SUCCEEDED(r->GetContext(&c)) && c) {
                    setAttribute(ec, c, r, false);
                    r->SetText(ec, 0, text.c_str(), LONG(text.size()));
                    moveCaretToEnd(ec, c, r);
                    c->Release();
                }
                r->Release();
            }
        } else if (core_) {
            core_->reset();
            core_->takeOps();
        }
    } catch (...) {
    }
    if (comp == composition_) SafeRelease(composition_);
    window_.hide();
    return S_OK;
}

void TextService::finishCompositionElsewhere() {
    if (!composition_ || !core_) return;
    ITfContext* ctx = compositionContext(composition_);
    if (!ctx) return;
    std::wstring text = utf16(core_->takeEverything(false));
    editSession(ctx, TF_ES_ASYNC | TF_ES_READWRITE, [this, ctx, text](TfEditCookie ec) {
        if (!composition_) return S_OK;
        ITfRange* r = nullptr;
        if (SUCCEEDED(composition_->GetRange(&r))) {
            setAttribute(ec, ctx, r, false);
            r->SetText(ec, 0, text.c_str(), LONG(text.size()));
            moveCaretToEnd(ec, ctx, r);
            r->Release();
        }
        composition_->EndComposition(ec);
        SafeRelease(composition_);
        return S_OK;
    });
    ctx->Release();
}

STDMETHODIMP TextService::OnKillThreadFocus() {
    window_.hide();
    stickerOpen_ = false;
    // 切窗口不算「不用输入法了」：切到别的程序马上就要选字拷贝（连按两下 Ctrl+C 看意思）
    return S_OK;
}

STDMETHODIMP TextService::OnSetThreadFocus() {
    helper::notify("active");
    // 切回这个程序：跟上别的程序里右键菜单选的输入语言（任务栏图标也跟着变）
    try {
        if (!(core_ && core_->composing())) {
            typefly::InputMode m = chosenMode();
            if (m != mode_) setMode(m);
        }
    } catch (...) {
    }
    return S_OK;
}

STDMETHODIMP TextService::OnSetFocus(ITfDocumentMgr* focus, ITfDocumentMgr*) {
    diag("OnSetFocus doc=%d", focus ? 1 : 0);
#ifdef TYPEFLY_VERSION
    // 这个程序开着的时候装了新版：它还在用旧的，提醒一次要重开
    static bool versionChecked = false;
    if (focus && !versionChecked && !hostedByShell()) {   // 外壳载入的：装了新版外壳自己会换
        versionChecked = true;
        try {
            std::wstring disk = installedVersion(), mine = utf16(TYPEFLY_VERSION);
            if (!disk.empty() && disk != mine) {
                diag("old version in this app: %s, installed %s", TYPEFLY_VERSION, utf8(disk).c_str());
                window_.notice(L"自由输入法 Typefly已更新到 " + disk, L"这个程序还在用旧版 " + mine + L"，完全退出再打开，才有新功能。",
                               fallbackCaretRect(), 10000);
            }
        } catch (...) {
        }
    }
#endif
    // 换了输入框：正在打的字留在原来那里
    try {
        finishCompositionElsewhere();
        if (core_) core_->clearRun();   // 刚上屏的那句在原来的输入框里，Tab 不能再拿回来
        closeSticker();
        // 0.8.13：focus 为空 = 这个程序整个失去焦点（比如点进意思卡片里选字）：卡片不收，换到别的程序由后台程序自己看着收
        if (focus) dismissMeaning();
        voiceAt_ = 0;
        voiceText_.clear();
        watchContext(focus);
    } catch (...) {
    }
    window_.hide();
    return S_OK;
}

// MARK: - 下划线样式

STDMETHODIMP TextService::EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = new (std::nothrow) tf::EnumDisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP TextService::GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) {
    if (!out) return E_INVALIDARG;
    *out = nullptr;
    if (!IsEqualGUID(guid, GUID_TypeflyInputAttr)) return E_INVALIDARG;
    *out = new (std::nothrow) DisplayAttributeInfo();
    return *out ? S_OK : E_OUTOFMEMORY;
}

}  // namespace tf
