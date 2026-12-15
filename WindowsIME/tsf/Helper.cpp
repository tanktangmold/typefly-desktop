#include "Helper.h"
#include "Globals.h"

#include <sddl.h>

#include <algorithm>
#include <new>

namespace tf {

namespace {

std::wstring pipeName() {
    static std::wstring name;
    if (!name.empty()) return name;
    std::wstring sid = L"user";
    HANDLE token = nullptr;
    if (OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        BYTE buf[256];
        DWORD len = 0;
        if (GetTokenInformation(token, TokenUser, buf, sizeof(buf), &len)) {
            LPWSTR s = nullptr;
            if (ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER*>(buf)->User.Sid, &s)) {
                sid = s;
                LocalFree(s);
            }
        }
        CloseHandle(token);
    }
    name = L"\\\\.\\pipe\\Typefly-" + sid;
    return name;
}

/// 这个程序能不能替用户启动后台程序：沙盒（AppContainer、低完整性）里启动的也会在沙盒里，
/// 以管理员身份运行的程序启动的也是管理员身份；这些情况不启动，等开机自动运行或别的程序叫起它
bool canLaunchFromHere() {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
    bool ok = true;
    DWORD len = 0;
    DWORD isContainer = 0;
    if (GetTokenInformation(token, TokenIsAppContainer, &isContainer, sizeof(isContainer), &len) && isContainer) ok = false;
    TOKEN_ELEVATION elev{};
    if (ok && GetTokenInformation(token, TokenElevation, &elev, sizeof(elev), &len) && elev.TokenIsElevated) ok = false;
    BYTE buf[64];
    if (ok && GetTokenInformation(token, TokenIntegrityLevel, buf, sizeof(buf), &len)) {
        PSID sid = reinterpret_cast<TOKEN_MANDATORY_LABEL*>(buf)->Label.Sid;
        DWORD level = *GetSidSubAuthority(sid, *GetSidSubAuthorityCount(sid) - 1);
        if (level < SECURITY_MANDATORY_MEDIUM_RID) ok = false;
    }
    CloseHandle(token);
    return ok;
}

/// 后台程序没在跑：启动它（同一个进程里 10 秒内不重复）
bool launchHelper() {
    static const bool allowed = canLaunchFromHere();
    if (!allowed) return false;
    static ULONGLONG lastTry = 0;
    ULONGLONG now = GetTickCount64();
    if (lastTry && now - lastTry < 10000) return false;
    lastTry = now;
    std::wstring exe = installDir() + L"\\Typefly.exe";
    std::wstring cmd = L"\"" + exe + L"\" --background";
    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    // 跳出这个程序的作业对象（有的程序退出时会把子进程一起关掉）；不允许跳出就照常启动
    std::wstring dir = installDir();
    DWORD flags = CREATE_NO_WINDOW | DETACHED_PROCESS;
    if (!CreateProcessW(exe.c_str(), &cmd[0], nullptr, nullptr, FALSE, flags | CREATE_BREAKAWAY_FROM_JOB, nullptr,
                        dir.c_str(), &si, &pi) &&
        !CreateProcessW(exe.c_str(), &cmd[0], nullptr, nullptr, FALSE, flags, nullptr, dir.c_str(), &si, &pi)) {
        diag("launch helper failed %lu", GetLastError());
        return false;
    }
    CloseHandle(pi.hThread);
    CloseHandle(pi.hProcess);
    diag("helper launched");
    return true;
}

HANDLE connect(DWORD timeoutMs, bool launch) {
    std::wstring name = pipeName();
    ULONGLONG start = GetTickCount64();
    bool launched = false;
    for (;;) {
        HANDLE h = CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        if (h != INVALID_HANDLE_VALUE) {
            DWORD mode = PIPE_READMODE_MESSAGE;
            SetNamedPipeHandleState(h, &mode, nullptr, nullptr);
            return h;
        }
        DWORD err = GetLastError();
        ULONGLONG elapsed = GetTickCount64() - start;
        if (elapsed >= timeoutMs) return INVALID_HANDLE_VALUE;
        if (err == ERROR_PIPE_BUSY) {
            WaitNamedPipeW(name.c_str(), DWORD(std::min<ULONGLONG>(1000, timeoutMs - elapsed)));
            continue;
        }
        if (!launch) return INVALID_HANDLE_VALUE;
        if (!launched) {
            launched = true;
            if (!launchHelper()) return INVALID_HANDLE_VALUE;
        }
        Sleep(150);
    }
}

bool readMessage(HANDLE h, std::string& reply) {
    reply.clear();
    char buf[8192];
    for (;;) {
        DWORD got = 0;
        BOOL ok = ReadFile(h, buf, sizeof(buf), &got, nullptr);
        reply.append(buf, got);
        if (ok) return true;
        if (GetLastError() != ERROR_MORE_DATA) return false;
    }
}

const std::string kPart = std::string("part") + kSep;

/// onPart：收到 "part\x1F…" 时调用（可以为空：那就跳过这些消息）
template <class F>
bool roundTrip(HANDLE h, const std::string& request, std::string& reply, F onPart) {
    DWORD written = 0;
    if (!WriteFile(h, request.data(), DWORD(request.size()), &written, nullptr)) return false;
    for (;;) {
        if (!readMessage(h, reply)) return false;
        if (reply.compare(0, kPart.size(), kPart) != 0) return true;
        onPart(reply.substr(kPart.size()));
    }
}

bool roundTrip(HANDLE h, const std::string& request, std::string& reply) {
    return roundTrip(h, request, reply, [](const std::string&) {});
}

struct Job {
    HWND hwnd;
    unsigned id;
    std::string request;
    bool wantsReply;
    bool launch;
};

DWORD WINAPI worker(LPVOID p) {
    Job* job = static_cast<Job*>(p);
    std::string reply;
    bool sent = false;
    try {
        HANDLE h = connect(job->launch ? 8000 : 300, job->launch);
        if (h != INVALID_HANDLE_VALUE) {
            sent = roundTrip(h, job->request, reply, [&](const std::string& part) {
                if (!job->wantsReply) return;
                auto* r = new (std::nothrow) HelperResult();
                if (!r) return;
                r->id = job->id;
                r->ok = true;
                r->partial = true;
                r->text = part;
                if (!PostMessageW(job->hwnd, WM_TYPEFLY_RESULT, 0, reinterpret_cast<LPARAM>(r))) delete r;
            });
            CloseHandle(h);
        }
    } catch (...) {
    }
    if (job->wantsReply) {
        auto* r = new (std::nothrow) HelperResult();
        if (r) {
            r->id = job->id;
            if (!sent) {
                r->ok = false;
                r->text = "连不上自由输入法 Typefly的后台程序（Typefly.exe）：请重新运行安装";
            } else {
                size_t sep = reply.find(kSep);
                r->ok = reply.compare(0, sep, "ok") == 0;
                r->text = sep == std::string::npos ? "" : reply.substr(sep + 1);
            }
            if (!PostMessageW(job->hwnd, WM_TYPEFLY_RESULT, 0, reinterpret_cast<LPARAM>(r))) delete r;
        }
    }
    delete job;
    // 线程跑完前 DLL 不能被卸载：开始时多拿了一份 DLL 的引用，这里放掉再退出
    FreeLibraryAndExitThread(g_hInst, 0);
    return 0;
}

void start(Job* job) {
    HMODULE self = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, reinterpret_cast<LPCWSTR>(&worker), &self)) {
        delete job;
        return;
    }
    HANDLE t = CreateThread(nullptr, 0, worker, job, 0, nullptr);
    if (t) CloseHandle(t);
    else { delete job; FreeLibrary(self); }
}

}  // namespace

namespace helper {

bool transact(const std::string& request, std::string& reply, DWORD timeoutMs, bool launch) {
    HANDLE h = connect(timeoutMs, launch);
    if (h == INVALID_HANDLE_VALUE) return false;
    bool ok = roundTrip(h, request, reply);
    CloseHandle(h);
    return ok;
}

void requestAsync(HWND hwnd, unsigned id, const std::string& request) {
    if (auto* job = new (std::nothrow) Job{hwnd, id, request, true, true}) start(job);
}

void notify(const std::string& request, bool launch) {
    if (auto* job = new (std::nothrow) Job{nullptr, 0, request, false, launch}) start(job);
}

}  // namespace helper

// MARK: - 设置

namespace {

const wchar_t kPrefsKey[] = L"Software\\Typefly";

std::wstring regString(const wchar_t* name) {
    wchar_t buf[512];
    DWORD size = sizeof(buf);
    if (RegGetValueW(HKEY_CURRENT_USER, kPrefsKey, name, RRF_RT_REG_SZ, nullptr, buf, &size) != ERROR_SUCCESS) return L"";
    return buf;
}

bool regFlag(const wchar_t* name, bool def) {
    DWORD v = 0, size = sizeof(v);
    if (RegGetValueW(HKEY_CURRENT_USER, kPrefsKey, name, RRF_RT_REG_DWORD, nullptr, &v, &size) != ERROR_SUCCESS) return def;
    return v != 0;
}

bool knownLanguage(const std::string& c) {
    static const char* codes[] = {"en", "ja", "ko", "zh", "zh-Hant", "fr", "de", "es", "ru", "th", "vi", "pt"};
    for (auto* k : codes)
        if (c == k) return true;
    return false;
}

bool isNative(const std::string& c) { return c == "zh"; }   // Windows 版打的是简体拼音：母语是中文

}  // namespace

std::vector<std::string> Prefs::hotkeyOrder() const {
    std::vector<std::string> out;
    for (const auto& l : langKeys) out.push_back(l.code);
    return out;
}

Prefs::Hotkey Prefs::keyFor(const std::string& tag) const {
    for (const auto& l : langKeys)
        if (l.tag == tag) return l.key;
    return {};
}

namespace {
std::string tagCode(const std::string& tag) { return tag == "hans" ? "zh" : tag == "hant" ? "zh-Hant" : tag; }

/// 0.8.14：新分的翻译键 = Alt+数字（以前 Ctrl+数字，浏览器拿它换标签页）；排顺序时 Alt+数字、Ctrl+数字一样按数字算
constexpr unsigned kDefaultMods = 4;
bool digitKey(const Prefs::Hotkey& k) { return (k.mods == 2 || k.mods == 4) && k.vk >= '1' && k.vk <= '9'; }

/// 键的先后：Alt+1…9 按数字，别的键其次，没有键最后（同一档按输入语言列表顺序）
int keyRank(const Prefs::Hotkey& k, size_t listAt) {
    if (!k.vk) return 1000 + int(listAt);
    if (digitKey(k)) return int(k.vk - '0');
    return 100 + int(listAt);
}

/// LangKeys + 打开的输入语言 → 排好的 langKeys（和后台程序的 ImePrefs.LangKeys 一样的规则）
std::vector<Prefs::LangKey> readLangKeys(const std::string& raw) {
    std::map<std::string, Prefs::Hotkey> saved;
    std::map<std::string, bool> has;
    size_t at = 0;
    while (at < raw.size()) {
        size_t comma = raw.find(',', at);
        std::string one = raw.substr(at, comma == std::string::npos ? std::string::npos : comma - at);
        size_t eq = one.find('=');
        if (eq != std::string::npos && eq > 0) {
            std::string tag = one.substr(0, eq), k = one.substr(eq + 1);
            size_t colon = k.find(':');
            Prefs::Hotkey h;
            if (colon != std::string::npos) {
                h.mods = unsigned(std::strtoul(k.substr(0, colon).c_str(), nullptr, 10));
                h.vk = unsigned(std::strtoul(k.substr(colon + 1).c_str(), nullptr, 10));
            }
            saved[tag] = h;
            has[tag] = true;
        }
        if (comma == std::string::npos) break;
        at = comma + 1;
    }
    const std::vector<std::string> modes = enabledModes();
    std::vector<std::pair<int, Prefs::LangKey>> out;
    bool used[10] = {};
    for (const auto& m : modes)
        if (has[m] && digitKey(saved[m])) used[saved[m].vk - '0'] = true;
    // 列表顺序 = 输入语言的固定顺序（中 繁 日 英 韩 俄 越 泰 西 法 德 葡）
    size_t listAt = 0;
    for (const auto& mode : typefly::kAllInputModes) {
        const std::string tag = modeTag(mode);
        if (std::find(modes.begin(), modes.end(), tag) == modes.end()) continue;
        Prefs::LangKey l{tag, tagCode(tag), {}};
        if (has[tag]) l.key = saved[tag];
        else
            for (unsigned n = 1; n <= 9; n++)
                if (!used[n]) { used[n] = true; l.key = {kDefaultMods, '0' + n}; break; }
        out.push_back({keyRank(l.key, listAt), l});
        listAt++;
    }
    std::stable_sort(out.begin(), out.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    std::vector<Prefs::LangKey> list;
    for (auto& o : out) list.push_back(o.second);
    return list;
}
}  // namespace

std::vector<std::string> Prefs::tabOrder() const {
    std::vector<std::string> list = targets;
    if (!partnerLanguage.empty() && knownLanguage(partnerLanguage) && !isNative(partnerLanguage)) {
        list.erase(std::remove(list.begin(), list.end(), partnerLanguage), list.end());
        list.insert(list.begin(), partnerLanguage);
    }
    return list;
}

const Prefs& Prefs::current(bool force) {
    static Prefs cached;
    static ULONGLONG at = 0;
    ULONGLONG now = GetTickCount64();
    if (!force && at && now - at < 1000) return cached;
    at = now;
    Prefs p;
    std::string t = utf8(regString(L"Targets"));
    size_t pos = 0;
    while (pos <= t.size()) {
        size_t comma = t.find(',', pos);
        std::string code = t.substr(pos, comma == std::string::npos ? std::string::npos : comma - pos);
        // 12-14：中文简体也能勾（打日文、英文时 翻译键 译成中文）
        if (knownLanguage(code) && std::find(p.targets.begin(), p.targets.end(), code) == p.targets.end())
            p.targets.push_back(code);
        if (comma == std::string::npos) break;
        pos = comma + 1;
    }
    // 0.7.7：译成的语言 = 打开的输入语言（开关打开 = 能打这种字，也能译成它），按键排好
    p.langKeys = readLangKeys(utf8(regString(L"LangKeys")));
    if (!p.langKeys.empty()) {
        p.targets.clear();
        for (const auto& l : p.langKeys) p.targets.push_back(l.code);
    }
    if (p.targets.empty()) p.targets = {"en", "ja"};
    ULONGLONG partnerAt = 0;
    DWORD size = sizeof(partnerAt);
    if (RegGetValueW(HKEY_CURRENT_USER, kPrefsKey, L"PartnerLanguageAt", RRF_RT_REG_QWORD, nullptr, &partnerAt, &size) ==
        ERROR_SUCCESS) {
        FILETIME ft;
        GetSystemTimeAsFileTime(&ft);
        ULONGLONG unixNow = ((ULONGLONG(ft.dwHighDateTime) << 32 | ft.dwLowDateTime) - 116444736000000000ULL) / 10000000ULL;
        // 选中回复（选中了对方的话）15 分钟有效；拷贝的外文 3 小时
        bool fromSelection = regString(L"PartnerSource") == L"selection";
        if (unixNow - partnerAt < (fromSelection ? 15 * 60 : 3 * 3600)) p.partnerLanguage = utf8(regString(L"PartnerLanguage"));
        p.replyFresh = !p.partnerLanguage.empty() && unixNow - partnerAt < 15 * 60;
    }
    std::string writing = utf8(regString(L"WritingStyle"));
    if (!writing.empty()) p.writingStyle = writing;
    p.chinesePunctuation = regFlag(L"ChinesePunctuation", true);
    p.clipboardMeaning = regFlag(L"ClipboardMeaning", true);
    p.barTranslate = regFlag(L"BarTranslate", true);
    p.barPolish = regFlag(L"BarPolish", true);
    p.barKeys = regFlag(L"BarKeys", false);
    p.barModes = regFlag(L"BarModes", true);
    p.emoji = regFlag(L"Emoji", true);
    p.englishWords = regFlag(L"EnglishWords", true);
    p.barActions = regFlag(L"BarActions", false);
    p.showMeaning = regFlag(L"ShowMeaning", true);
    for (int i = 0; i < 10; i++) p.hotkeys[i] = {kDefaultMods, unsigned(i < 9 ? '1' + i : VK_OEM_3)};   // 润色默认 Alt+`（0.8.14；12-14 用户：Ctrl+0 不顺手）
    {
        // 设置里改过：HotkeyKeys = "4:49,4:50,…,4:192"（10 个，空 = 不用；0.7.7 起只用最后一个 = 润色）
        std::string keys = utf8(regString(L"HotkeyKeys"));
        size_t at = 0;
        for (int i = 0; i < 10 && at <= keys.size() && !keys.empty(); i++) {
            size_t comma = keys.find(',', at);
            std::string one = keys.substr(at, comma == std::string::npos ? std::string::npos : comma - at);
            size_t colon = one.find(':');
            unsigned mods = 0, vk = 0;
            if (colon != std::string::npos) {
                mods = unsigned(std::strtoul(one.substr(0, colon).c_str(), nullptr, 10));
                vk = unsigned(std::strtoul(one.substr(colon + 1).c_str(), nullptr, 10));
            }
            p.hotkeys[i] = {mods, vk};
            if (comma == std::string::npos) break;
            at = comma + 1;
        }
    }
    {
        std::string favs = utf8(regString(L"Favorites"));   // "zh:ja,ja:zh"
        size_t at = 0;
        while (at < favs.size()) {
            size_t comma = favs.find(',', at);
            std::string one = favs.substr(at, comma == std::string::npos ? std::string::npos : comma - at);
            size_t colon = one.find(':');
            if (colon != std::string::npos && colon > 0 && colon + 1 < one.size()) p.favorites[one.substr(0, colon)] = one.substr(colon + 1);
            if (comma == std::string::npos) break;
            at = comma + 1;
        }
    }
    {
        DWORD v = 0, size = sizeof(v);
        if (RegGetValueW(HKEY_CURRENT_USER, kPrefsKey, L"BarSize", RRF_RT_REG_DWORD, nullptr, &v, &size) == ERROR_SUCCESS && v <= 2)
            p.barSize = int(v);
    }
    std::string meaning = utf8(regString(L"MeaningLanguage"));
    if (meaning == "zh" || meaning == "zh-Hant") p.meaningLanguage = meaning;
    cached = p;
    return cached;
}

std::wstring Prefs::hotkeyText(const Hotkey& h) {
    if (!h.vk) return L"";
    std::wstring s;
    if (h.mods & 2) s += L"Ctrl+";
    if (h.mods & 4) s += L"Alt+";
    if (h.mods & 1) s += L"Shift+";
    if (h.mods & 8) s += L"Win+";
    if ((h.vk >= '0' && h.vk <= '9') || (h.vk >= 'A' && h.vk <= 'Z')) s += wchar_t(h.vk);
    else if (h.vk == VK_OEM_3) s += L"`";
    else if (h.vk >= VK_F1 && h.vk <= VK_F24) s += L"F" + std::to_wstring(h.vk - VK_F1 + 1);
    else if (h.vk >= VK_NUMPAD0 && h.vk <= VK_NUMPAD9) s += L"Num" + std::to_wstring(h.vk - VK_NUMPAD0);
    else {
        wchar_t name[32] = {0};
        UINT scan = MapVirtualKeyW(h.vk, MAPVK_VK_TO_VSC);
        if (GetKeyNameTextW(LONG(scan << 16), name, 32) > 0) s += name; else s += L"?";
    }
    return s;
}

void Prefs::setTargets(const std::vector<std::string>& t) {
    std::string joined;
    for (const auto& c : t) joined += (joined.empty() ? "" : ",") + c;
    std::wstring w = utf16(joined);
    RegSetKeyValueW(HKEY_CURRENT_USER, kPrefsKey, L"Targets", REG_SZ, w.c_str(), DWORD((w.size() + 1) * sizeof(wchar_t)));
    current(true);
}

void Prefs::setFlag(const wchar_t* name, bool on) {
    DWORD v = on ? 1 : 0;
    RegSetKeyValueW(HKEY_CURRENT_USER, kPrefsKey, name, REG_DWORD, &v, sizeof(v));
    current(true);
}

}  // namespace tf
