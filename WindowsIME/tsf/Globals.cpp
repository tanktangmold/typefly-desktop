#include "Globals.h"

#include <algorithm>
#include <unordered_map>
#include <cstdarg>
#include <cstdio>
#include <spellcheck.h>

namespace tf {

HINSTANCE g_hInst = nullptr;
LONG g_refCount = 0;

// {40334E93-6FFB-4AB6-B95A-A7584C1A14C1}
const CLSID CLSID_Typefly = {0x40334e93, 0x6ffb, 0x4ab6, {0xb9, 0x5a, 0xa7, 0x58, 0x4c, 0x1a, 0x14, 0xc1}};
// {0D5DEE43-94B8-4925-A9ED-19D0E9D7BEED}
const GUID GUID_TypeflyProfile = {0x0d5dee43, 0x94b8, 0x4925, {0xa9, 0xed, 0x19, 0xd0, 0xe9, 0xd7, 0xbe, 0xed}};
// {2C22F5D2-8A22-42A7-9C59-FFE946E95C66}
const GUID GUID_TypeflyProfileHant = {0x2c22f5d2, 0x8a22, 0x42a7, {0x9c, 0x59, 0xff, 0xe9, 0x46, 0xe9, 0x5c, 0x66}};
// {14D22059-F531-4C97-89C4-4AB4C6296447}
const GUID GUID_TypeflyProfileJa = {0x14d22059, 0xf531, 0x4c97, {0x89, 0xc4, 0x4a, 0xb4, 0xc6, 0x29, 0x64, 0x47}};
// {61C54333-6877-43B7-8E6B-AF68879344F7}
const GUID GUID_TypeflyProfileEn = {0x61c54333, 0x6877, 0x43b7, {0x8e, 0x6b, 0xaf, 0x68, 0x87, 0x93, 0x44, 0xf7}};

const ModeProfile kModeProfiles[4] = {
    {typefly::InputMode::Hans, MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED), &GUID_TypeflyProfile, "hans"},
    {typefly::InputMode::Hant, MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_TRADITIONAL), &GUID_TypeflyProfileHant, "hant"},
    {typefly::InputMode::Japanese, MAKELANGID(LANG_JAPANESE, SUBLANG_JAPANESE_JAPAN), &GUID_TypeflyProfileJa, "ja"},
    {typefly::InputMode::English, MAKELANGID(LANG_ENGLISH, SUBLANG_ENGLISH_US), &GUID_TypeflyProfileEn, "en"},
};

const char* modeTag(typefly::InputMode m) { return typefly::inputModeTag(m); }

const wchar_t* modeLabel(typefly::InputMode m) {
    static const wchar_t* labels[] = {L"中文简体（拼音）", L"中文繁体（拼音）", L"日文（罗马字）", L"英文", L"韩文（两班式）",
                                      L"俄文（ЙЦУКЕН）", L"越南文（Telex）", L"泰文（Kedmanee）", L"西班牙文", L"法文", L"德文", L"葡萄牙文"};
    return labels[int(m)];
}

const wchar_t* modeIconLabel(typefly::InputMode m) {
    static const wchar_t* labels[] = {L"中", L"繁", L"あ", L"A", L"韩", L"俄", L"越", L"泰", L"西", L"法", L"德", L"葡"};
    return labels[int(m)];
}

/// 用户在 Windows 里另外装了日文输入法（语言列表里有日语，比如微软日文输入法）：
/// 用 Win+空格 换到自由输入法（任务栏上是「中」）就是要打中文，不接着上次的「日」
bool hasOtherJapaneseKeyboard() {
    static int cached = -1;
    if (cached >= 0) return cached == 1;
    cached = 0;
    wchar_t buf[512] = {};
    DWORD bytes = sizeof(buf) - sizeof(wchar_t);
    if (RegGetValueW(HKEY_CURRENT_USER, L"Control Panel\\International\\User Profile", L"Languages", RRF_RT_REG_MULTI_SZ, nullptr, buf,
                     &bytes) == ERROR_SUCCESS)
        for (const wchar_t* p = buf; *p; p += wcslen(p) + 1)
            if (_wcsnicmp(p, L"ja", 2) == 0) cached = 1;
    return cached == 1;
}

typefly::InputMode chosenMode() {
    wchar_t buf[16] = {};
    DWORD size = sizeof(buf);
    typefly::InputMode m;
    // 俄 韩 越…也认得（以前只认 中 繁 日 英：选了俄文、切到别的程序再切回来就变回中文）
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"InputMode", RRF_RT_REG_SZ, nullptr, buf, &size) == ERROR_SUCCESS &&
        typefly::inputModeFromTag(utf8(buf), m))
        return m;
    return mainMode();
}

/// 母语：Windows「语言」列表（设置 › 时间和语言 › 语言，和 iPhone、Mac 的首选语言一样）里第一个自由输入法支持的
/// （zh zh-Hant ja ko ru vi th es fr de pt en），读不到列表时看界面语言，都不支持就是 en。
/// 界面是英文、语言列表里第一个是中文的人（常见）按中文算
static std::string nativeLanguage() {
    static std::string cached;
    if (!cached.empty()) return cached;
    std::wstring buf;
    DWORD bytes = 0;
    if (RegGetValueW(HKEY_CURRENT_USER, L"Control Panel\\International\\User Profile", L"Languages", RRF_RT_REG_MULTI_SZ, nullptr,
                     nullptr, &bytes) == ERROR_SUCCESS && bytes > 0) {
        buf.resize(bytes / sizeof(wchar_t) + 1);
        if (RegGetValueW(HKEY_CURRENT_USER, L"Control Panel\\International\\User Profile", L"Languages", RRF_RT_REG_MULTI_SZ, nullptr,
                         &buf[0], &bytes) != ERROR_SUCCESS)
            buf.clear();
    }
    if (buf.empty() || !buf[0]) {
        ULONG count = 0, len = 0;
        if (GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, nullptr, &len) && len > 0) {
            buf.assign(len, L'\0');
            if (!GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, &buf[0], &len)) buf.clear();
        }
    }
    std::string found = "en";
    for (size_t pos = 0; pos < buf.size() && buf[pos];) {
        std::wstring name(buf.c_str() + pos);
        pos += name.size() + 1;
        std::string n = utf8(name);
        for (auto& c : n) c = char(tolower((unsigned char)c));
        std::string lang = n.substr(0, n.find('-'));
        if (lang == "zh") {
            bool hant = n.find("hant") != std::string::npos || n.find("-tw") != std::string::npos || n.find("-hk") != std::string::npos ||
                        n.find("-mo") != std::string::npos;
            found = hant ? "zh-Hant" : "zh";
            break;
        }
        if (lang == "ja" || lang == "ko" || lang == "ru" || lang == "vi" || lang == "th" || lang == "es" || lang == "fr" ||
            lang == "de" || lang == "pt" || lang == "en") {
            found = lang;
            break;
        }
    }
    cached = found;
    return cached;
}

/// 没在设置里选过时打开的输入语言：母语那种 + 英文；中文、日文母语也带上日文
static std::vector<std::string> defaultModes() {
    std::string n = nativeLanguage();
    if (n == "zh") return {"hans", "ja", "en"};
    if (n == "zh-Hant") return {"hant", "ja", "en"};
    if (n == "en") return {"en"};
    return {n, "en"};
}

// MARK: - 系统的日文词库（IFELanguage，msime.h）

// 不能放在匿名命名空间里：那样 GCC 认定这个接口没有别的实现，把 fe->Open() 之类的调用直接换成 __cxa_pure_virtual，
// 静态链接时它是个空的弱符号，调用就跳到无效地址，打日文时整个程序闪退（0.6.5 在 Claude、终端里闪退）。
// build.sh 会检查 DLL 里有没有这种跳到 DLL 外面的调用
namespace typefly_com {
struct MORRSLT;
MIDL_INTERFACE("019F7152-E6DB-11d0-83C3-00C04FDDB82E") IFELanguage : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE Open() = 0;
    virtual HRESULT STDMETHODCALLTYPE Close() = 0;
    virtual HRESULT STDMETHODCALLTYPE GetJMorphResult(DWORD, DWORD, INT, const WCHAR*, DWORD*, MORRSLT**) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetConversionModeCaps(DWORD*) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetPhonetic(BSTR, LONG, LONG, BSTR*) = 0;
    virtual HRESULT STDMETHODCALLTYPE GetConversion(BSTR, LONG, LONG, BSTR*) = 0;
};
const IID kIID_IFELanguage = {0x019F7152, 0xE6DB, 0x11d0, {0x83, 0xC3, 0x00, 0xC0, 0x4F, 0xDD, 0xB8, 0x2E}};
}  // namespace typefly_com
using typefly_com::IFELanguage;
using typefly_com::kIID_IFELanguage;

// COM 对象跟着线程（输入法每个程序的界面线程一个）。不放在线程局部变量里：外壳换新版时这个 DLL 会被卸掉，
// 线程局部变量的析构登记在线程结束时才跑，那时 DLL 已经不在了
namespace {
struct ThreadCaches {
    DWORD thread = 0;
    ISpellCheckerFactory* factory = nullptr;
    bool triedFactory = false;
    ISpellChecker* checkers[typefly::kWordLangCount] = {};
    bool tried[typefly::kWordLangCount] = {};
    typefly::SystemSpelling spelling[typefly::kWordLangCount];
    ~ThreadCaches() {
        for (auto*& c : checkers) SafeRelease(c);
        SafeRelease(factory);
    }
};
SRWLOCK g_cachesLock = SRWLOCK_INIT;
std::vector<ThreadCaches*> g_caches;

ThreadCaches& threadCaches() {
    DWORD me = GetCurrentThreadId();
    AcquireSRWLockExclusive(&g_cachesLock);
    ThreadCaches* found = nullptr;
    for (auto* c : g_caches)
        if (c->thread == me) { found = c; break; }
    if (!found) {
        found = new ThreadCaches();
        found->thread = me;
        g_caches.push_back(found);
    }
    ReleaseSRWLockExclusive(&g_cachesLock);
    return *found;
}
}  // namespace

void releaseThreadCaches() {
    DWORD me = GetCurrentThreadId();
    ThreadCaches* mine = nullptr;
    AcquireSRWLockExclusive(&g_cachesLock);
    for (size_t i = 0; i < g_caches.size(); i++)
        if (g_caches[i]->thread == me) { mine = g_caches[i]; g_caches.erase(g_caches.begin() + i); break; }
    ReleaseSRWLockExclusive(&g_cachesLock);
    delete mine;
}

// 微软日文输入法的转换（IFELanguage）放在自己的线程里：打字的线程最多等 120 毫秒，等不到就不用（候选照样有自己词库的）。
// 以前在打字的线程里直接调：用 Win+空格 在自由输入法和微软日文输入法之间来回切时会卡住整个程序（0.6.5 用户报告）
namespace {
struct FeWorker {
    SRWLOCK lock = SRWLOCK_INIT;
    CONDITION_VARIABLE wake = CONDITION_VARIABLE_INIT, done = CONDITION_VARIABLE_INIT;
    std::string want;              // 等着转换的假名
    std::unordered_map<std::string, std::string> results;
    bool running = false;
    bool unavailable = false;      // 没有微软日文输入法，或连着两次超时：不再用
    int timeouts = 0;
};
FeWorker g_fe;

DWORD WINAPI feThread(LPVOID module) {
    HRESULT hrInit = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    IFELanguage* fe = nullptr;
    CLSID clsid;
    if (SUCCEEDED(CLSIDFromProgID(L"MSIME.Japan", &clsid)) &&
        SUCCEEDED(CoCreateInstance(clsid, nullptr, CLSCTX_INPROC_SERVER, kIID_IFELanguage, reinterpret_cast<void**>(&fe))) && fe) {
        if (FAILED(fe->Open())) { fe->Release(); fe = nullptr; }
    }
    diag("system japanese dictionary %s", fe ? "ready" : "unavailable");
    AcquireSRWLockExclusive(&g_fe.lock);
    if (!fe) g_fe.unavailable = true;
    for (;;) {
        // 30 秒没事做：线程退出（DLL 换新版时不留着旧的）
        while (g_fe.want.empty() && !g_fe.unavailable)
            if (!SleepConditionVariableSRW(&g_fe.wake, &g_fe.lock, 30000, 0) && g_fe.want.empty()) break;
        if (g_fe.want.empty() || g_fe.unavailable) break;
        std::string kana = g_fe.want;
        ReleaseSRWLockExclusive(&g_fe.lock);
        std::string result;
        std::wstring w = utf16(kana);
        BSTR in = SysAllocStringLen(w.data(), UINT(w.size())), out = nullptr;
        if (in && SUCCEEDED(fe->GetConversion(in, 1, -1, &out)) && out) result = utf8(std::wstring(out, SysStringLen(out)));
        if (in) SysFreeString(in);
        if (out) SysFreeString(out);
        AcquireSRWLockExclusive(&g_fe.lock);
        if (g_fe.results.size() > 2000) g_fe.results.clear();
        g_fe.results[kana] = result;
        if (g_fe.want == kana) g_fe.want.clear();
        WakeAllConditionVariable(&g_fe.done);
    }
    g_fe.running = false;
    g_fe.want.clear();
    ReleaseSRWLockExclusive(&g_fe.lock);
    if (fe) { fe->Close(); fe->Release(); }
    if (SUCCEEDED(hrInit)) CoUninitialize();
    FreeLibraryAndExitThread(static_cast<HMODULE>(module), 0);
}
}  // namespace

std::string systemJapanese(const std::string& kana) {
    if (kana.empty()) return "";
    AcquireSRWLockExclusive(&g_fe.lock);
    std::string result;
    auto it = g_fe.results.find(kana);
    if (it != g_fe.results.end() || g_fe.unavailable) {
        if (it != g_fe.results.end()) result = it->second;
        ReleaseSRWLockExclusive(&g_fe.lock);
        return result;
    }
    if (!g_fe.running) {
        HMODULE self = nullptr;
        if (GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&feThread), &self)) {
            HANDLE t = CreateThread(nullptr, 0, feThread, self, 0, nullptr);
            if (t) { CloseHandle(t); g_fe.running = true; }
            else FreeLibrary(self);
        }
        if (!g_fe.running) { ReleaseSRWLockExclusive(&g_fe.lock); return ""; }
    }
    g_fe.want = kana;
    WakeAllConditionVariable(&g_fe.wake);
    ULONGLONG until = GetTickCount64() + 120;
    for (;;) {
        it = g_fe.results.find(kana);
        if (it != g_fe.results.end()) { result = it->second; g_fe.timeouts = 0; break; }
        ULONGLONG now = GetTickCount64();
        if (now >= until || g_fe.unavailable) {
            if (now >= until && ++g_fe.timeouts >= 3) {   // 连着三次等不到：这个程序里不再用（自己的词库够用）
                g_fe.unavailable = true;
                diag("system japanese too slow: off");
            }
            break;
        }
        SleepConditionVariableSRW(&g_fe.done, &g_fe.lock, DWORD(until - now), 0);
    }
    ReleaseSRWLockExclusive(&g_fe.lock);
    return result;
}

// MARK: - 系统的拼写检查（ISpellChecker，spellcheck.h，Windows 8 起）

namespace {
const CLSID kCLSID_SpellCheckerFactory = {0x7ab36653, 0x1796, 0x484b, {0xbd, 0xfa, 0xe7, 0x4f, 0x1d, 0xb7, 0xc1, 0xdc}};
const IID kIID_ISpellCheckerFactory = {0x8e018a9d, 0x2415, 0x4677, {0xbf, 0x08, 0x79, 0x4e, 0xa6, 0x1f, 0x94, 0xbb}};
}  // namespace

const typefly::SystemSpelling* systemSpelling(typefly::WordLang l) {
    ThreadCaches& tc = threadCaches();
    ISpellCheckerFactory*& factory = tc.factory;
    bool& triedFactory = tc.triedFactory;
    ISpellChecker** checkers = tc.checkers;
    bool* tried = tc.tried;
    typefly::SystemSpelling* spelling = tc.spelling;
    const int i = int(l);
    if (!tried[i]) {
        tried[i] = true;
        if (!triedFactory) {
            triedFactory = true;
            if (FAILED(CoCreateInstance(kCLSID_SpellCheckerFactory, nullptr, CLSCTX_INPROC_SERVER, kIID_ISpellCheckerFactory,
                                        reinterpret_cast<void**>(&factory))))
                factory = nullptr;
        }
        static const wchar_t* tags[typefly::kWordLangCount][2] = {{L"ru-RU", L"ru"}, {L"ko-KR", L"ko"}, {L"vi-VN", L"vi"}, {L"th-TH", L"th"},
                                            {L"es-ES", L"es"}, {L"fr-FR", L"fr"}, {L"de-DE", L"de"}, {L"pt-BR", L"pt-PT"},
                                            {L"en-US", L"en"}};
        for (const wchar_t* tag : tags[i]) {
            BOOL ok = FALSE;
            if (factory && SUCCEEDED(factory->IsSupported(tag, &ok)) && ok && SUCCEEDED(factory->CreateSpellChecker(tag, &checkers[i])))
                break;
            checkers[i] = nullptr;
        }
        // 0.8.7（照 Mac 1.0.54）：上面几个名字都没有时，按前缀找系统装了的（pt → pt-BR、es → es-MX、de → de-CH 这些）
        if (!checkers[i] && factory) {
            std::wstring code = utf16(typefly::wordLangCode(l));
            IEnumString* langs = nullptr;
            if (SUCCEEDED(factory->get_SupportedLanguages(&langs)) && langs) {
                LPOLESTR name = nullptr;
                while (!checkers[i] && langs->Next(1, &name, nullptr) == S_OK && name) {
                    std::wstring n = name;
                    CoTaskMemFree(name);
                    name = nullptr;
                    bool match = _wcsicmp(n.c_str(), code.c_str()) == 0 ||
                                 (n.size() > code.size() && _wcsnicmp(n.c_str(), code.c_str(), code.size()) == 0 &&
                                  (n[code.size()] == L'-' || n[code.size()] == L'_'));
                    if (match && FAILED(factory->CreateSpellChecker(n.c_str(), &checkers[i]))) checkers[i] = nullptr;
                    if (checkers[i]) diag("spell checker %s by prefix", utf8(n).c_str());
                }
                langs->Release();
            }
        }
        ISpellChecker* c = checkers[i];
        if (c) {
            spelling[i].misspelled = [c](const std::string& w) {
                std::wstring text = utf16(w);
                IEnumSpellingError* errors = nullptr;
                bool bad = false;
                if (SUCCEEDED(c->Check(text.c_str(), &errors)) && errors) {
                    ISpellingError* e = nullptr;
                    if (errors->Next(&e) == S_OK && e) { bad = true; e->Release(); }
                    errors->Release();
                }
                return bad;
            };
            spelling[i].guesses = [c](const std::string& w) {
                std::vector<std::string> out;
                std::wstring text = utf16(w);
                IEnumString* list = nullptr;
                if (SUCCEEDED(c->Suggest(text.c_str(), &list)) && list) {
                    LPOLESTR s = nullptr;
                    while (out.size() < 8 && list->Next(1, &s, nullptr) == S_OK && s) {
                        out.push_back(utf8(s));
                        CoTaskMemFree(s);
                        s = nullptr;
                    }
                    list->Release();
                }
                return out;
            };
        }
        diag("system spelling %s %s", typefly::wordLangCode(l), c ? "ready" : "unavailable");
    }
    return checkers[i] ? &spelling[i] : nullptr;
}

std::wstring installedVersion() {
    wchar_t path[MAX_PATH];
    if (!GetModuleFileNameW(g_hInst, path, MAX_PATH)) return L"";
    DWORD dummy = 0, size = GetFileVersionInfoSizeW(path, &dummy);
    if (!size) return L"";
    std::vector<unsigned char> buf(size);
    if (!GetFileVersionInfoW(path, 0, size, buf.data())) return L"";
    VS_FIXEDFILEINFO* fi = nullptr;
    UINT len = 0;
    if (!VerQueryValueW(buf.data(), L"\\", reinterpret_cast<void**>(&fi), &len) || !fi) return L"";
    return std::to_wstring(HIWORD(fi->dwFileVersionMS)) + L"." + std::to_wstring(LOWORD(fi->dwFileVersionMS)) + L"." +
           std::to_wstring(HIWORD(fi->dwFileVersionLS));
}

typefly::InputMode mainMode() {
    wchar_t buf[16] = {};
    DWORD size = sizeof(buf);
    typefly::InputMode m = typefly::InputMode::Hans;
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"MainMode", RRF_RT_REG_SZ, nullptr, buf, &size) == ERROR_SUCCESS &&
        typefly::inputModeFromTag(utf8(buf), m) && m != typefly::InputMode::English)
        return m;
    // 没选过：默认打开的第一种不是英文的（只有英文时就是英文）
    for (const auto& t : enabledModes())
        if (t != "en" && typefly::inputModeFromTag(t, m)) return m;
    return typefly::InputMode::English;
}

std::vector<std::string> enabledModes() {
    wchar_t buf[256] = {};
    DWORD size = sizeof(buf);
    std::vector<std::string> out;
    if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"InputModes", RRF_RT_REG_SZ, nullptr, buf, &size) == ERROR_SUCCESS) {
        std::string s = utf8(buf);
        size_t pos = 0;
        while (pos <= s.size()) {
            size_t c = s.find(',', pos);
            std::string t = s.substr(pos, c == std::string::npos ? std::string::npos : c - pos);
            typefly::InputMode m;
            if (typefly::inputModeFromTag(t, m) && std::find(out.begin(), out.end(), t) == out.end()) out.push_back(t);
            if (c == std::string::npos) break;
            pos = c + 1;
        }
    }
    if (out.empty()) out = defaultModes();
    return out;
}

void saveChosenMode(typefly::InputMode m) {
    std::wstring tag = utf16(modeTag(m));
    RegSetKeyValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"InputMode", REG_SZ, tag.c_str(),
                    DWORD((tag.size() + 1) * sizeof(wchar_t)));
    if (m != typefly::InputMode::English)
        RegSetKeyValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"MainMode", REG_SZ, tag.c_str(),
                        DWORD((tag.size() + 1) * sizeof(wchar_t)));
}

typefly::InputMode modeForProfile(const GUID& profile) {
    for (const auto& p : kModeProfiles)
        if (IsEqualGUID(profile, *p.profile)) return p.mode;
    return typefly::InputMode::Hans;
}
// {84E5EE15-D2FC-4C10-A7F2-41B0F1EB6F9E}
const GUID GUID_TypeflyInputAttr = {0x84e5ee15, 0xd2fc, 0x4c10, {0xa7, 0xf2, 0x41, 0xb0, 0xf1, 0xeb, 0x6f, 0x9e}};

const GUID kTfcatTipcapImmersiveSupport = {0x13A016DF, 0x560B, 0x46CD, {0x94, 0x7A, 0x4C, 0x3A, 0xF1, 0xE0, 0xE3, 0x5D}};
const GUID kTfcatTipcapSystraySupport = {0x25504FB4, 0x7BAB, 0x4BC1, {0x9C, 0x69, 0xCF, 0x81, 0x89, 0x0F, 0x0E, 0xF5}};
const GUID kLbiInputMode = {0x2C77A81E, 0x41CC, 0x4178, {0xA3, 0xA7, 0x5F, 0x8A, 0x98, 0x75, 0x68, 0xE6}};

std::wstring utf16(const std::string& s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), nullptr, 0);
    std::wstring w(n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), int(s.size()), &w[0], n);
    return w;
}

std::string utf8(const std::wstring& w) {
    if (w.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), int(w.size()), nullptr, 0, nullptr, nullptr);
    std::string s(n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), int(w.size()), &s[0], n, nullptr, nullptr);
    return s;
}

std::wstring moduleDir() {
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_hInst, path, MAX_PATH);
    std::wstring p(path, n);
    size_t slash = p.find_last_of(L"\\/");
    return slash == std::wstring::npos ? L"." : p.substr(0, slash);
}

std::wstring g_serverPath;

bool hostedByShell() {
    static int hosted = -1;
    if (hosted < 0) {
        std::wstring dir = moduleDir();
        size_t slash = dir.find_last_of(L"\\/");
        hosted = slash != std::wstring::npos &&
                 GetFileAttributesW((dir.substr(0, slash) + L"\\current.txt").c_str()) != INVALID_FILE_ATTRIBUTES;
    }
    return hosted == 1;
}

std::wstring installDir() {
    std::wstring dir = moduleDir();
    if (!hostedByShell()) return dir;
    return dir.substr(0, dir.find_last_of(L"\\/"));
}

static std::string narrowPath(const std::wstring& w) {
    // 安装目录是 Program Files（只有英文字母），用系统代码页给 ifstream
    int n = WideCharToMultiByte(CP_ACP, 0, w.data(), int(w.size()), nullptr, 0, nullptr, nullptr);
    std::string s(n, '\0');
    WideCharToMultiByte(CP_ACP, 0, w.data(), int(w.size()), &s[0], n, nullptr, nullptr);
    return s;
}

// 记住的词存在 %APPDATA%\Typefly\learned.tsv（每行「词<TAB>编码<TAB>次数」，只有选过的词，不记按键）
/// 记住的词的文件（%APPDATA%\\Typefly 下）：几个程序各有一份引擎，靠文件的修改时间、大小看出别的程序存过
struct MemoryFile {
    const wchar_t* name;
    FILETIME time{};
    ULONGLONG size = ~0ULL;

    std::wstring path(bool create) const {
        wchar_t buf[MAX_PATH];
        DWORD n = GetEnvironmentVariableW(L"APPDATA", buf, MAX_PATH);
        if (n == 0 || n >= MAX_PATH) return {};
        std::wstring dir = std::wstring(buf) + L"\\Typefly";
        if (create) CreateDirectoryW(dir.c_str(), nullptr);
        return dir + L"\\" + name;
    }
    void stamp(FILETIME& t, ULONGLONG& sz) const {
        WIN32_FILE_ATTRIBUTE_DATA a;
        std::wstring p = path(false);
        if (p.empty() || !GetFileAttributesExW(p.c_str(), GetFileExInfoStandard, &a)) {
            t = FILETIME{};
            sz = 0;
            return;
        }
        t = a.ftLastWriteTime;
        sz = (ULONGLONG(a.nFileSizeHigh) << 32) | a.nFileSizeLow;
    }
    bool changedElsewhere() const {
        FILETIME t;
        ULONGLONG sz;
        stamp(t, sz);
        return CompareFileTime(&t, &time) != 0 || sz != size;
    }
    void remember() { stamp(time, size); }
    std::string read() const {
        std::wstring p = path(false);
        if (p.empty()) return {};
        HANDLE h = CreateFileW(p.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
                               OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (h == INVALID_HANDLE_VALUE) return {};
        std::string out;
        LARGE_INTEGER li;
        if (GetFileSizeEx(h, &li) && li.QuadPart > 0 && li.QuadPart < (4 << 20)) {
            out.resize(size_t(li.QuadPart));
            DWORD got = 0;
            if (!ReadFile(h, &out[0], DWORD(out.size()), &got, nullptr)) got = 0;
            out.resize(got);
        }
        CloseHandle(h);
        return out;
    }
    void write(const std::string& text) {
        std::wstring p = path(true);
        if (p.empty()) return;
        std::wstring tmp = p + L".tmp";
        HANDLE h = CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
        if (h == INVALID_HANDLE_VALUE) return;
        DWORD written = 0;
        BOOL ok = WriteFile(h, text.data(), DWORD(text.size()), &written, nullptr);
        CloseHandle(h);
        if (ok && written == text.size()) MoveFileExW(tmp.c_str(), p.c_str(), MOVEFILE_REPLACE_EXISTING);
        else DeleteFileW(tmp.c_str());
        remember();
    }
};

static MemoryFile g_learnedFile{L"learned.tsv"};      // 拼音（简体、繁體共用）
static MemoryFile g_japaneseFile{L"learned_ja.tsv"};  // 日文选过的写法
static MemoryFile g_wordsFile{L"learned_words.tsv"};  // 俄 韩 越 泰 西 法 德 葡打过的词

static INIT_ONCE g_engineOnce = INIT_ONCE_STATIC_INIT;
static typefly::PinyinEngine* g_engine = nullptr;

static const void* mapFile(const std::wstring& path, size_t& size);
static const void* g_keptViews[3] = {};   // 一直映射着的词库：拼音、日文、日文连接表

static BOOL CALLBACK loadEngine(PINIT_ONCE, PVOID, PVOID*) {
    auto* e = new (std::nothrow) typefly::PinyinEngine();
    if (!e) return TRUE;
    std::wstring dir = moduleDir();
    // 词库只读映射（几个程序共用同一份内存），词不复制；进程结束前不放
    size_t size = 0;
    const void* dict = mapFile(dir + L"\\pinyin_dict.txt", size);
    g_keptViews[0] = dict;
    if (dict && e->load(static_cast<const char*>(dict), size, narrowPath(dir + L"\\pinyin_bigram.txt"))) {
        e->setLearned(g_learnedFile.read());
        g_learnedFile.remember();
        // 存之前：别的程序（记事本、浏览器…）这期间也记了词，先合起来再存
        e->onLearnedChanged = [e] {
            if (g_learnedFile.changedElsewhere()) e->mergeLearned(g_learnedFile.read());
            g_learnedFile.write(e->serializeLearned());
        };
    }
    g_engine = e;
    diag("engine loaded from %s", utf8(dir).c_str());
    return TRUE;
}

static INIT_ONCE g_diagOnce = INIT_ONCE_STATIC_INIT;
static bool g_diagOn = false;
static char g_diagProc[MAX_PATH] = "";

static BOOL CALLBACK checkDiag(PINIT_ONCE, PVOID, PVOID*) {
    DWORD value = 0, size = sizeof(value);
    g_diagOn = RegGetValueW(HKEY_CURRENT_USER, L"Software\\Typefly", L"Diag", RRF_RT_REG_DWORD, nullptr, &value,
                            &size) == ERROR_SUCCESS && value == 1;
    if (GetEnvironmentVariableW(L"TYPEFLY_DIAG", nullptr, 0) > 0) g_diagOn = true;   // 测试程序用
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(nullptr, path, MAX_PATH);
    std::wstring p(path, n);
    size_t slash = p.find_last_of(L"\\/");
    std::string name = utf8(slash == std::wstring::npos ? p : p.substr(slash + 1));
    snprintf(g_diagProc, sizeof(g_diagProc), "%s", name.c_str());
    return TRUE;
}

void diag(const char* fmt, ...) {
    InitOnceExecuteOnce(&g_diagOnce, checkDiag, nullptr, nullptr);
    if (!g_diagOn) return;
    char msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);
    SYSTEMTIME t;
    GetLocalTime(&t);
    char line[768];
    int len = snprintf(line, sizeof(line), "%02d:%02d:%02d.%03d %s[%lu/%lu] %s\r\n", t.wHour, t.wMinute, t.wSecond,
                       t.wMilliseconds, g_diagProc, GetCurrentProcessId(), GetCurrentThreadId(), msg);
    HANDLE f = CreateFileW(L"C:\\Users\\Public\\Typefly-diag.log", FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE,
                           nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    DWORD written = 0;
    WriteFile(f, line, DWORD(len > 0 ? std::min<int>(len, sizeof(line) - 1) : 0), &written, nullptr);
    CloseHandle(f);
}

static LONG g_preloading = 0;
bool preloading() { return g_preloading != 0; }

static DWORD WINAPI preloadThread(LPVOID module) {
    sharedEngine();
    InterlockedExchange(&g_preloading, 0);
    // 线程开着时 DLL 不能被卸掉：开线程前多拿了一次引用，在这里放
    FreeLibraryAndExitThread(static_cast<HMODULE>(module), 0);
}

static LONG g_preloadStarted = 0;

void preloadDictionaries() {
    if (InterlockedExchange(&g_preloadStarted, 1)) return;
    HMODULE self = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&preloadThread), &self)) return;
    InterlockedExchange(&g_preloading, 1);
    HANDLE t = CreateThread(nullptr, 0, preloadThread, self, 0, nullptr);
    if (t) CloseHandle(t);
    else { InterlockedExchange(&g_preloading, 0); FreeLibrary(self); }
}

typefly::PinyinEngine* sharedEngine() {
    InitOnceExecuteOnce(&g_engineOnce, loadEngine, nullptr, nullptr);
    return g_engine;
}

void syncLearned() {
    typefly::PinyinEngine* e = sharedEngine();
    if (e && g_learnedFile.changedElsewhere()) {
        e->setLearned(g_learnedFile.read());   // 别的程序记了新词（或在设置里清掉了）：用文件里的
        g_learnedFile.remember();
        diag("learned words reloaded");
    }
    typefly::JapaneseMemory* m = sharedJapaneseMemory();
    if (m && g_japaneseFile.changedElsewhere()) {
        m->load(g_japaneseFile.read());
        g_japaneseFile.remember();
    }
    typefly::WordMemory* w = sharedWordMemory();
    if (w && g_wordsFile.changedElsewhere()) {
        w->load(g_wordsFile.read());
        g_wordsFile.remember();
    }
}

// MARK: - 日文词库

static INIT_ONCE g_japaneseOnce = INIT_ONCE_STATIC_INIT;
static typefly::JapaneseEngine* g_japanese = nullptr;

/// 只读映射整个文件（进程结束前不放）
static const void* mapFile(const std::wstring& path, size_t& size) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return nullptr;
    LARGE_INTEGER li{};
    const void* view = nullptr;
    if (GetFileSizeEx(f, &li) && li.QuadPart > 0) {
        HANDLE m = CreateFileMappingW(f, nullptr, PAGE_READONLY, 0, 0, nullptr);
        if (m) {
            view = MapViewOfFile(m, FILE_MAP_READ, 0, 0, 0);
            CloseHandle(m);
        }
        size = size_t(li.QuadPart);
    }
    CloseHandle(f);
    return view;
}

static BOOL CALLBACK loadJapanese(PINIT_ONCE, PVOID, PVOID*) {
    std::wstring dir = moduleDir();
    size_t ds = 0, cs = 0;
    const void* d = mapFile(dir + L"\\ja_dict.txt", ds);
    const void* c = mapFile(dir + L"\\ja_conn.bin", cs);
    g_keptViews[1] = d;
    g_keptViews[2] = c;
    auto* e = new (std::nothrow) typefly::JapaneseEngine();
    if (e && d && c && e->load(static_cast<const char*>(d), ds, static_cast<const unsigned char*>(c), cs)) g_japanese = e;
    else delete e;
    if (g_japanese) {   // 常用说法（小文件，读进来）
        size_t ps = 0;
        if (const void* p = mapFile(dir + L"\\ja_phrases.txt", ps)) {
            g_japanese->loadPhrases(std::string(static_cast<const char*>(p), ps));
            UnmapViewOfFile(p);
        }
    }
    diag("japanese dictionary %s", g_japanese ? "loaded" : "missing");
    return TRUE;
}

static INIT_ONCE g_jaMemoryOnce = INIT_ONCE_STATIC_INIT;
static typefly::JapaneseMemory* g_jaMemory = nullptr;

static BOOL CALLBACK loadJapaneseMemory(PINIT_ONCE, PVOID, PVOID*) {
    auto* m = new (std::nothrow) typefly::JapaneseMemory();
    if (!m) return TRUE;
    m->load(g_japaneseFile.read());
    g_japaneseFile.remember();
    // 存之前：别的程序这期间也记了，先合起来再存
    m->onChanged = [m] {
        if (g_japaneseFile.changedElsewhere()) m->merge(g_japaneseFile.read());
        g_japaneseFile.write(m->serialize());
    };
    g_jaMemory = m;
    return TRUE;
}

static INIT_ONCE g_wordMemoryOnce = INIT_ONCE_STATIC_INIT;
static typefly::WordMemory* g_wordMemory = nullptr;

static BOOL CALLBACK loadWordMemory(PINIT_ONCE, PVOID, PVOID*) {
    auto* m = new (std::nothrow) typefly::WordMemory();
    if (!m) return TRUE;
    m->load(g_wordsFile.read());
    g_wordsFile.remember();
    m->onChanged = [m] {
        if (g_wordsFile.changedElsewhere()) m->merge(g_wordsFile.read());
        g_wordsFile.write(m->serialize());
    };
    g_wordMemory = m;
    return TRUE;
}

typefly::WordMemory* sharedWordMemory() {
    InitOnceExecuteOnce(&g_wordMemoryOnce, loadWordMemory, nullptr, nullptr);
    return g_wordMemory;
}

// MARK: - 俄 韩 越 泰 西 法 德 葡的常用词表

static INIT_ONCE g_wordListOnce[typefly::kWordLangCount] = {INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT,
                                      INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT, INIT_ONCE_STATIC_INIT,
                                      INIT_ONCE_STATIC_INIT};
static typefly::WordList* g_wordLists[typefly::kWordLangCount] = {};

static BOOL CALLBACK loadWordList(PINIT_ONCE, PVOID param, PVOID*) {
    auto l = static_cast<typefly::WordLang>(reinterpret_cast<intptr_t>(param));
    size_t size = 0;
    const void* view = mapFile(moduleDir() + L"\\words_" + utf16(typefly::wordLangCode(l)) + L".txt", size);
    if (view) {
        g_wordLists[int(l)] = new (std::nothrow) typefly::WordList(l, std::string(static_cast<const char*>(view), size));
        UnmapViewOfFile(view);
    }
    diag("word list %s %s", typefly::wordLangCode(l), g_wordLists[int(l)] ? "loaded" : "missing");
    return TRUE;
}

const typefly::WordList* sharedWordList(typefly::WordLang l) {
    InitOnceExecuteOnce(&g_wordListOnce[int(l)], loadWordList, reinterpret_cast<PVOID>(intptr_t(l)), nullptr);
    return g_wordLists[int(l)];
}

typefly::JapaneseMemory* sharedJapaneseMemory() {
    InitOnceExecuteOnce(&g_jaMemoryOnce, loadJapaneseMemory, nullptr, nullptr);
    return g_jaMemory;
}

const typefly::JapaneseEngine* sharedJapanese() {
    InitOnceExecuteOnce(&g_japaneseOnce, loadJapanese, nullptr, nullptr);
    return g_japanese;
}

// MARK: - 繁体

static INIT_ONCE g_hantOnce = INIT_ONCE_STATIC_INIT;
static typefly::HantMap* g_hant = nullptr;

static BOOL CALLBACK loadHant(PINIT_ONCE, PVOID, PVOID*) {
    size_t size = 0;
    const void* view = mapFile(moduleDir() + L"\\hant_map.txt", size);
    auto* m = new (std::nothrow) typefly::HantMap();
    if (m && view && m->load(std::string(static_cast<const char*>(view), size))) g_hant = m;
    else delete m;
    if (view) UnmapViewOfFile(view);
    diag("hant map %s", g_hant ? "loaded" : "missing");
    return TRUE;
}

std::string toTraditional(const std::string& s) {
    if (s.empty()) return s;
    InitOnceExecuteOnce(&g_hantOnce, loadHant, nullptr, nullptr);
    if (g_hant) return g_hant->convert(s);
    // 没有词表：用 Windows 自带的逐字转换
    std::wstring w = utf16(s);
    int n = LCMapStringEx(L"zh-CN", LCMAP_TRADITIONAL_CHINESE, w.c_str(), int(w.size()), nullptr, 0, nullptr, nullptr, 0);
    if (n <= 0) return s;
    std::wstring out(size_t(n), L'\0');
    LCMapStringEx(L"zh-CN", LCMAP_TRADITIONAL_CHINESE, w.c_str(), int(w.size()), &out[0], n, nullptr, nullptr, 0);
    return utf8(out);
}

void releaseShared() {
    // 同一个 DLL 之后可能又被载入（DLL 被钉住时还是这一份）：读词库的「只做一次」都重来
    InitOnceInitialize(&g_engineOnce);
    InitOnceInitialize(&g_japaneseOnce);
    InitOnceInitialize(&g_jaMemoryOnce);
    InitOnceInitialize(&g_wordMemoryOnce);
    for (auto& o : g_wordListOnce) InitOnceInitialize(&o);
    InitOnceInitialize(&g_hantOnce);
    InterlockedExchange(&g_preloadStarted, 0);
    delete g_engine;
    g_engine = nullptr;
    delete g_japanese;
    g_japanese = nullptr;
    delete g_jaMemory;
    g_jaMemory = nullptr;
    delete g_wordMemory;
    g_wordMemory = nullptr;
    for (auto*& l : g_wordLists) { delete l; l = nullptr; }
    delete g_hant;
    g_hant = nullptr;
    for (auto*& v : g_keptViews)
        if (v) { UnmapViewOfFile(v); v = nullptr; }
    for (auto* c : g_caches) delete c;   // 别的线程的（正常时已经在停用时放掉了）
    g_caches.clear();
}

}  // namespace tf
