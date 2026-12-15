// 自由输入法的「外壳」：注册给 Windows 的就是这个小 DLL（C:\Program Files\Typefly\TypeflyIME64.dll），它很少变。
// 真正的输入法在版本文件夹里（C:\Program Files\Typefly\<版本>\TypeflyCore64.dll），文件夹名写在 current.txt。
// 程序开着时装了新版：下次切回这个程序、换输入框时，外壳把旧的输入法停掉、换成新版接着用，不用关掉程序重开。
// 正在打字（有没上屏的字）时不换，等下一次。
#ifndef UNICODE
#define UNICODE
#endif
#include <windows.h>
#include <msctf.h>
#include <cstdio>
#include <new>
#include <string>
#include <vector>

#include "../tsf/TsfCompat.h"

namespace {

HINSTANCE g_hInst = nullptr;
LONG g_refCount = 0;   // 外壳自己的对象和 LockServer
const CLSID CLSID_Typefly = {0x40334e93, 0x6ffb, 0x4ab6, {0xb9, 0x5a, 0xa7, 0x58, 0x4c, 0x1a, 0x14, 0xc1}};
constexpr UINT WM_TYPEFLY_SWAP = WM_APP + 0x51;
constexpr UINT_PTR kCheckTimer = 1;
constexpr UINT kCheckEveryMs = 3000;   // 焦点通知没来时也能换：每 3 秒看一眼 current.txt（只读一个小文件）

#ifdef _WIN64
constexpr wchar_t kCoreName[] = L"TypeflyCore64.dll";
#else
constexpr wchar_t kCoreName[] = L"TypeflyCore32.dll";
#endif

/// 诊断记录（和输入法一样：注册表 HKCU\\Software\\Typefly 的 Diag = 1 时写到 C:\\Users\\Public\\Typefly-diag.log）。
/// 只记换版本的步骤和文件夹名，不记按键、不记字
void diag(const char* fmt, const std::wstring& a = L"", const std::wstring& b = L"") {
    static int on = -1;
    if (on < 0) {
        DWORD v = 0, size = sizeof(v);
        on = (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"Diag", RRF_RT_REG_DWORD, nullptr, &v, &size) == ERROR_SUCCESS && v == 1) ||
             GetEnvironmentVariableW(L"TYPEFLY_DIAG", nullptr, 0) > 0;
    }
    if (!on) return;
    auto narrow = [](const std::wstring& w) {
        std::string s;
        for (wchar_t c : w) s += c < 128 ? char(c) : '?';
        return s;
    };
    char msg[400];
    snprintf(msg, sizeof(msg), fmt, narrow(a).c_str(), narrow(b).c_str());
    SYSTEMTIME t;
    GetLocalTime(&t);
    char line[512];
    int len = snprintf(line, sizeof(line), "%02d:%02d:%02d.%03d shell[%lu/%lu] %s\r\n", t.wHour, t.wMinute, t.wSecond,
                       t.wMilliseconds, GetCurrentProcessId(), GetCurrentThreadId(), msg);
    HANDLE f = CreateFileW(L"C:\\Users\\Public\\Typefly-diag.log", FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    DWORD written = 0;
    WriteFile(f, line, DWORD(len > 0 && len < int(sizeof(line)) ? len : 0), &written, nullptr);
    CloseHandle(f);
}

template <class T> void SafeRelease(T*& p) {
    if (p) { p->Release(); p = nullptr; }
}

std::wstring loaderDir() {
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_hInst, path, MAX_PATH);
    std::wstring p(path, n);
    size_t slash = p.find_last_of(L"\\/");
    return slash == std::wstring::npos ? L"." : p.substr(0, slash);
}

/// current.txt 里写的版本文件夹（"0.5.3-20261211-230102"）；没有就是空（老的装法：输入法就在外壳旁边）
std::wstring currentFolder() {
    std::wstring path = loaderDir() + L"\\current.txt";
    HANDLE h = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                           OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (h == INVALID_HANDLE_VALUE) return L"";
    char buf[128] = {};
    DWORD got = 0;
    ReadFile(h, buf, sizeof(buf) - 1, &got, nullptr);
    CloseHandle(h);
    std::string s(buf, got);
    if (s.size() >= 3 && (unsigned char)s[0] == 0xEF) s = s.substr(3);   // UTF-8 BOM
    while (!s.empty() && (s.back() == '\r' || s.back() == '\n' || s.back() == ' ')) s.pop_back();
    std::wstring w;
    for (char c : s) {
        // 只认版本号能用的字（防止写坏的文件指到别处）
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '.' || c == '-' || c == '_')
            w += wchar_t(c);
        else
            return L"";
    }
    return w;
}

// MARK: - 版本文件夹里的输入法

struct Core {
    std::wstring folder;
    HMODULE mod = nullptr;
    LPFNGETCLASSOBJECT getClass = nullptr;
    HRESULT(STDAPICALLTYPE* canUnload)() = nullptr;
    BOOL(WINAPI* canSwap)() = nullptr;
    DWORD(WINAPI* getState)() = nullptr;
    void(WINAPI* setState)(DWORD) = nullptr;
    HRESULT(WINAPI* registerAt)(const wchar_t*) = nullptr;
    HRESULT(WINAPI* unregister)() = nullptr;
    void(WINAPI* release)() = nullptr;
    LONG(WINAPI* refs)() = nullptr;   // 它里面还活着的对象数（诊断用）
    LONG users = 0;   // 在用它的外壳对象
    bool reported = false;
};

CRITICAL_SECTION g_lock;
Core* g_current = nullptr;
std::vector<Core*> g_retired;   // 换下来、还没放掉的旧版

struct Lock {
    Lock() { EnterCriticalSection(&g_lock); }
    ~Lock() { LeaveCriticalSection(&g_lock); }
};

Core* loadCore(const std::wstring& folder) {
    std::wstring path = loaderDir() + (folder.empty() ? L"" : L"\\" + folder) + L"\\" + kCoreName;
    HMODULE m = LoadLibraryExW(path.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    diag("load core %s: %s", folder, m ? L"ok" : L"failed");
    if (!m) return nullptr;
    auto* c = new (std::nothrow) Core();
    if (!c) { FreeLibrary(m); return nullptr; }
    c->folder = folder;
    c->mod = m;
    c->getClass = reinterpret_cast<LPFNGETCLASSOBJECT>(GetProcAddress(m, "DllGetClassObject"));
    c->canUnload = reinterpret_cast<HRESULT(STDAPICALLTYPE*)()>(GetProcAddress(m, "DllCanUnloadNow"));
    c->canSwap = reinterpret_cast<BOOL(WINAPI*)()>(GetProcAddress(m, "TypeflyCanSwap"));
    c->getState = reinterpret_cast<DWORD(WINAPI*)()>(GetProcAddress(m, "TypeflyGetState"));
    c->setState = reinterpret_cast<void(WINAPI*)(DWORD)>(GetProcAddress(m, "TypeflySetState"));
    c->registerAt = reinterpret_cast<HRESULT(WINAPI*)(const wchar_t*)>(GetProcAddress(m, "TypeflyRegister"));
    c->unregister = reinterpret_cast<HRESULT(WINAPI*)()>(GetProcAddress(m, "TypeflyUnregister"));
    c->release = reinterpret_cast<void(WINAPI*)()>(GetProcAddress(m, "TypeflyRelease"));
    c->refs = reinterpret_cast<LONG(WINAPI*)()>(GetProcAddress(m, "TypeflyRefs"));
    if (!c->getClass || !c->canUnload) {
        FreeLibrary(m);
        delete c;
        return nullptr;
    }
    return c;
}

/// 现在该用的那一版（current.txt 变了就读新的，旧的放进 g_retired）；调用时拿着 g_lock
Core* currentCore() {
    std::wstring folder = currentFolder();
    if (g_current && g_current->folder == folder) return g_current;
    if (Core* c = loadCore(folder)) {
        if (g_current) g_retired.push_back(g_current);
        g_current = c;
    }
    return g_current;
}

/// 没有人用、自己也说可以卸的旧版：放掉（不在 DllMain 里调）
void freeRetired() {
    std::vector<Core*> drop;
    {
        Lock l;
        for (size_t i = 0; i < g_retired.size();) {
            Core* c = g_retired[i];
            if (c->users == 0 && c->canUnload() == S_OK) {
                drop.push_back(c);
                g_retired.erase(g_retired.begin() + i);
            } else {
                if (!c->reported) {
                    c->reported = true;
                    wchar_t why[80];
                    swprintf(why, 80, L"users %ld, objects %ld", c->users, c->refs ? c->refs() : -1L);
                    diag("keep old core %s: %s", c->folder, why);
                }
                i++;
            }
        }
    }
    for (Core* c : drop) {
        diag("free core %s", c->folder);
        // 先让它放掉词库、引擎（DLL 可能被运行库钉住卸不掉，DllMain 就不会跑）
        if (c->release) c->release();
        FreeLibrary(c->mod);
        delete c;
    }
}

HRESULT createIn(Core* c, REFIID riid, void** ppv) {
    *ppv = nullptr;
    IClassFactory* f = nullptr;
    HRESULT hr = c->getClass(CLSID_Typefly, __uuidof(IClassFactory), reinterpret_cast<void**>(&f));
    if (FAILED(hr) || !f) return FAILED(hr) ? hr : E_FAIL;
    hr = f->CreateInstance(nullptr, riid, ppv);
    f->Release();
    return hr;
}

// 下划线的样子：外壳自己回答（和输入法里的一样）。不交给版本文件夹里的输入法：
// Windows 会一直留着这些对象，交给旧版的话旧版就永远放不掉
const GUID GUID_TypeflyInputAttr = {0x84e5ee15, 0xd2fc, 0x4c10, {0xa7, 0xf2, 0x41, 0xb0, 0xf1, 0xeb, 0x6f, 0x9e}};

class AttrInfo : public ITfDisplayAttributeInfo {
public:
    AttrInfo() { InterlockedIncrement(&g_refCount); }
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
        *b = SysAllocString(L"自由输入法：正在输入");
        return *b ? S_OK : E_OUTOFMEMORY;
    }
    STDMETHODIMP GetAttributeInfo(TF_DISPLAYATTRIBUTE* a) override {
        if (!a) return E_INVALIDARG;
        *a = TF_DISPLAYATTRIBUTE{};
        a->crText.type = TF_CT_NONE;
        a->crBk.type = TF_CT_NONE;
        a->lsStyle = TF_LS_SOLID;
        a->fBoldLine = FALSE;
        a->crLine.type = TF_CT_NONE;
        a->bAttr = TF_ATTR_INPUT;
        return S_OK;
    }
    STDMETHODIMP SetAttributeInfo(const TF_DISPLAYATTRIBUTE*) override { return E_NOTIMPL; }
    STDMETHODIMP Reset() override { return S_OK; }

private:
    ~AttrInfo() { InterlockedDecrement(&g_refCount); }
    LONG ref_ = 1;
};

class AttrEnum : public IEnumTfDisplayAttributeInfo {
public:
    AttrEnum() { InterlockedIncrement(&g_refCount); }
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
        auto* e = new (std::nothrow) AttrEnum();
        if (!e) return E_OUTOFMEMORY;
        e->index_ = index_;
        *out = e;
        return S_OK;
    }
    STDMETHODIMP Next(ULONG count, ITfDisplayAttributeInfo** out, ULONG* fetched) override {
        if (!out) return E_INVALIDARG;
        ULONG n = 0;
        while (n < count && index_ < 1) {
            auto* info = new (std::nothrow) AttrInfo();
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
    ~AttrEnum() { InterlockedDecrement(&g_refCount); }
    LONG ref_ = 1;
    ULONG index_ = 0;
};

// MARK: - 外壳对象：Windows 看到的输入法

class Shell : public ITfTextInputProcessorEx,
              public ITfDisplayAttributeProvider,
              public ITfThreadMgrEventSink,
              public ITfThreadFocusSink {
public:
    Shell() { InterlockedIncrement(&g_refCount); }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        *ppv = nullptr;
        if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(ITfTextInputProcessor)) ||
            IsEqualIID(riid, __uuidof(ITfTextInputProcessorEx)))
            *ppv = static_cast<ITfTextInputProcessorEx*>(this);
        else if (IsEqualIID(riid, __uuidof(ITfDisplayAttributeProvider)))
            *ppv = static_cast<ITfDisplayAttributeProvider*>(this);
        else if (IsEqualIID(riid, __uuidof(ITfThreadMgrEventSink)))
            *ppv = static_cast<ITfThreadMgrEventSink*>(this);
        else if (IsEqualIID(riid, __uuidof(ITfThreadFocusSink)))
            *ppv = static_cast<ITfThreadFocusSink*>(this);
        if (!*ppv) return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ULONG(InterlockedIncrement(&ref_)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG r = InterlockedDecrement(&ref_);
        if (r == 0) delete this;
        return ULONG(r);
    }

    STDMETHODIMP Activate(ITfThreadMgr* tm, TfClientId id) override { return ActivateEx(tm, id, 0); }

    STDMETHODIMP ActivateEx(ITfThreadMgr* tm, TfClientId id, DWORD flags) override {
        if (!tm) return E_INVALIDARG;
        tm_ = tm;
        tm_->AddRef();
        id_ = id;
        flags_ = flags;
        Core* c = acquireCurrent();
        HRESULT hr = c ? startWith(c, 0, false) : E_FAIL;
        diag("activate %s: %s", c ? c->folder : L"(no core)", SUCCEEDED(hr) ? L"ok" : L"failed");
        if (FAILED(hr)) {
            SafeRelease(tm_);
            return hr;
        }
        ITfSource* src = nullptr;
        if (SUCCEEDED(tm_->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
            if (FAILED(src->AdviseSink(__uuidof(ITfThreadMgrEventSink), static_cast<ITfThreadMgrEventSink*>(this), &mgrCookie_)))
                mgrCookie_ = TF_INVALID_COOKIE;
            if (FAILED(src->AdviseSink(__uuidof(ITfThreadFocusSink), static_cast<ITfThreadFocusSink*>(this), &focusCookie_)))
                focusCookie_ = TF_INVALID_COOKIE;
            src->Release();
        }
        ensureWindow();
        diag("sinks: thread mgr %s, thread focus %s", mgrCookie_ != TF_INVALID_COOKIE ? L"ok" : L"failed",
             focusCookie_ != TF_INVALID_COOKIE ? L"ok" : L"failed");
        diag("message window %s", wnd_ ? L"ok" : L"failed");
        if (wnd_) SetTimer(wnd_, kCheckTimer, kCheckEveryMs, nullptr);
        return S_OK;
    }

    STDMETHODIMP Deactivate() override {
        if (tm_) {
            ITfSource* src = nullptr;
            if (SUCCEEDED(tm_->QueryInterface(__uuidof(ITfSource), reinterpret_cast<void**>(&src)))) {
                if (mgrCookie_ != TF_INVALID_COOKIE) src->UnadviseSink(mgrCookie_);
                if (focusCookie_ != TF_INVALID_COOKIE) src->UnadviseSink(focusCookie_);
                src->Release();
            }
        }
        mgrCookie_ = focusCookie_ = TF_INVALID_COOKIE;
        if (wnd_) {
            KillTimer(wnd_, kCheckTimer);
            SetWindowLongPtrW(wnd_, GWLP_USERDATA, 0);
            DestroyWindow(wnd_);
            wnd_ = nullptr;
        }
        stopInner();
        SafeRelease(tm_);
        freeRetired();
        return S_OK;
    }

    // ITfDisplayAttributeProvider：外壳自己回答（见 AttrInfo）
    STDMETHODIMP EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) override {
        if (!out) return E_INVALIDARG;
        *out = new (std::nothrow) AttrEnum();
        return *out ? S_OK : E_OUTOFMEMORY;
    }
    STDMETHODIMP GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) override {
        if (!out) return E_INVALIDARG;
        *out = nullptr;
        if (!IsEqualGUID(guid, GUID_TypeflyInputAttr)) return E_INVALIDARG;
        *out = new (std::nothrow) AttrInfo();
        return *out ? S_OK : E_OUTOFMEMORY;
    }

    // 切回这个程序、换了输入框：看看有没有装新版
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnSetFocus(ITfDocumentMgr*, ITfDocumentMgr*) override {
        diag("focus: document");
        queueCheck();
        return S_OK;
    }
    STDMETHODIMP OnPushContext(ITfContext*) override { return S_OK; }
    STDMETHODIMP OnPopContext(ITfContext*) override { return S_OK; }
    STDMETHODIMP OnSetThreadFocus() override {
        diag("focus: thread");
        queueCheck();
        return S_OK;
    }
    STDMETHODIMP OnKillThreadFocus() override { return S_OK; }

private:
    ~Shell() {
        stopInner();
        InterlockedDecrement(&g_refCount);
    }

    static Core* acquireCurrent() {
        Lock l;
        Core* c = currentCore();
        if (c) InterlockedIncrement(&c->users);
        return c;
    }

    /// 在 c 这一版里建一个输入法对象，用同一个线程管理器启动它（c->users 已经加过，失败时减回去）
    HRESULT startWith(Core* c, DWORD state, bool keepState) {
        if (keepState && c->setState) c->setState(state);
        ITfTextInputProcessorEx* ex = nullptr;
        HRESULT hr = createIn(c, __uuidof(ITfTextInputProcessorEx), reinterpret_cast<void**>(&ex));
        if (SUCCEEDED(hr) && ex) hr = ex->ActivateEx(tm_, id_, flags_);
        if (FAILED(hr) || !ex) {
            if (ex) {
                ex->Deactivate();
                ex->Release();
            }
            InterlockedDecrement(&c->users);
            return FAILED(hr) ? hr : E_FAIL;
        }
        inner_ = ex;
        core_ = c;
        return S_OK;
    }

    void stopInner() {
        if (inner_) {
            inner_->Deactivate();
            SafeRelease(inner_);
        }
        if (core_) {
            InterlockedDecrement(&core_->users);
            core_ = nullptr;
        }
    }

    void queueCheck() {
        if (wnd_) PostMessageW(wnd_, WM_TYPEFLY_SWAP, 0, 0);
    }

    /// 装了新版、现在没在打字：换成新版
    void swapIfNewer() {
        if (!tm_ || !inner_ || !core_) return;
        ULONGLONG now = GetTickCount64();
        if (lastCheck_ && now - lastCheck_ < 1000) return;
        lastCheck_ = now;
        std::wstring folder = currentFolder();
        if (folder == core_->folder || folder == badFolder_) {
            freeRetired();
            return;
        }
        if (core_->canSwap && !core_->canSwap()) {   // 正在打字：下次再换
            diag("busy, swap later");
            return;
        }
        diag("new version installed %s, running %s", folder, core_->folder);
        Core* old = core_;
        // 先载入新版：载入不了（文件夹不在、文件坏了）就不动现在这个
        Core* c = acquireCurrent();
        if (!c || c == old) {
            if (c) InterlockedDecrement(&c->users);
            badFolder_ = folder;
            diag("could not load %s, staying on %s", folder, old->folder);
            return;
        }
        DWORD state = core_->getState ? core_->getState() : 0;
        InterlockedIncrement(&old->users);   // 换的时候旧版不能被放掉
        stopInner();
        bool ok = SUCCEEDED(startWith(c, state, true));
        diag(ok ? "swapped %s -> %s" : "could not start %s, staying on %s", ok ? old->folder : folder, ok ? folder : old->folder);
        if (!ok) {
            // 新版起不来：记下这个文件夹不再试，接着用旧版
            badFolder_ = folder;
            InterlockedIncrement(&old->users);
            startWith(old, state, true);
        }
        InterlockedDecrement(&old->users);
        freeRetired();
    }

    void ensureWindow() {
        static bool registered = false;
        if (!registered) {
            WNDCLASSEXW wc{};
            wc.cbSize = sizeof(wc);
            wc.lpfnWndProc = &Shell::wndProc;
            wc.hInstance = g_hInst;
            wc.lpszClassName = L"TypeflyShellWindow";
            if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) registered = true;
        }
        wnd_ = CreateWindowExW(0, L"TypeflyShellWindow", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, g_hInst,
                               nullptr);
        if (wnd_) SetWindowLongPtrW(wnd_, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
    }

    static LRESULT CALLBACK wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
        if (msg == WM_TYPEFLY_SWAP || (msg == WM_TIMER && wp == kCheckTimer)) {
            if (auto* self = reinterpret_cast<Shell*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA))) {
                self->AddRef();
                self->swapIfNewer();
                self->Release();
            }
            return 0;
        }
        return DefWindowProcW(hwnd, msg, wp, lp);
    }

    LONG ref_ = 1;
    ITfThreadMgr* tm_ = nullptr;
    TfClientId id_ = TF_CLIENTID_NULL;
    DWORD flags_ = 0;
    ITfTextInputProcessorEx* inner_ = nullptr;
    Core* core_ = nullptr;       // inner_ 是哪一版的
    std::wstring badFolder_;     // 起不来的新版
    DWORD mgrCookie_ = TF_INVALID_COOKIE, focusCookie_ = TF_INVALID_COOKIE;
    HWND wnd_ = nullptr;
    ULONGLONG lastCheck_ = 0;
};

class ClassFactory : public IClassFactory {
public:
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        if (IsEqualIID(riid, __uuidof(IUnknown)) || IsEqualIID(riid, __uuidof(IClassFactory))) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { InterlockedIncrement(&g_refCount); return 2; }
    STDMETHODIMP_(ULONG) Release() override { InterlockedDecrement(&g_refCount); return 1; }
    STDMETHODIMP CreateInstance(IUnknown* outer, REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        *ppv = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        Shell* s = new (std::nothrow) Shell();
        if (!s) return E_OUTOFMEMORY;
        HRESULT hr = s->QueryInterface(riid, ppv);
        s->Release();
        return hr;
    }
    STDMETHODIMP LockServer(BOOL lock) override {
        if (lock) InterlockedIncrement(&g_refCount); else InterlockedDecrement(&g_refCount);
        return S_OK;
    }
};

ClassFactory g_factory;

}  // namespace

extern "C" BOOL WINAPI DllMain(HINSTANCE hInst, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_hInst = hInst;
        DisableThreadLibraryCalls(hInst);
        InitializeCriticalSection(&g_lock);
    } else if (reason == DLL_PROCESS_DETACH) {
        UnregisterClassW(L"TypeflyShellWindow", hInst);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, CLSID_Typefly)) return CLASS_E_CLASSNOTAVAILABLE;
    return g_factory.QueryInterface(riid, ppv);
}

STDAPI DllCanUnloadNow() {
    if (g_refCount > 0) return S_FALSE;
    {
        Lock l;
        if (g_current) {
            g_retired.push_back(g_current);
            g_current = nullptr;
        }
    }
    freeRetired();
    Lock l;
    if (g_refCount > 0 || !g_retired.empty()) return S_FALSE;
    return S_OK;
}

/// 注册：用现在这版输入法的注册代码，登记的路径是外壳自己
STDAPI DllRegisterServer() {
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_hInst, path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return E_FAIL;
    Lock l;
    Core* c = currentCore();
    if (!c || !c->registerAt) return E_FAIL;
    return c->registerAt(path);
}

STDAPI DllUnregisterServer() {
    Lock l;
    Core* c = currentCore();
    if (!c || !c->unregister) return E_FAIL;
    return c->unregister();
}
