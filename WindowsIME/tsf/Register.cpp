// 注册：COM 类（InprocServer32）、TSF 输入法（简体中文键盘）、能力类别
#include "Globals.h"

namespace tf {

static std::wstring clsidString() {
    wchar_t buf[64];
    StringFromGUID2(CLSID_Typefly, buf, 64);
    return buf;
}

static std::wstring clsidKey() { return L"Software\\Classes\\CLSID\\" + clsidString(); }

static bool setString(HKEY key, const wchar_t* name, const std::wstring& value) {
    return RegSetValueExW(key, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
                          DWORD((value.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}

/// 登记的 DLL：外壳注册时是外壳（C:\\Program Files\\Typefly\\TypeflyIME64.dll），否则是这个 DLL 自己
static std::wstring serverPath() {
    if (!g_serverPath.empty()) return g_serverPath;
    wchar_t path[MAX_PATH];
    DWORD n = GetModuleFileNameW(g_hInst, path, MAX_PATH);
    return n == 0 || n >= MAX_PATH ? L"" : std::wstring(path, n);
}

bool RegisterServer() {
    std::wstring path = serverPath();
    if (path.empty()) return false;
    HKEY key = nullptr, inproc = nullptr;
    bool ok = RegCreateKeyExW(HKEY_LOCAL_MACHINE, clsidKey().c_str(), 0, nullptr, REG_OPTION_NON_VOLATILE, KEY_WRITE,
                              nullptr, &key, nullptr) == ERROR_SUCCESS;
    ok = ok && setString(key, nullptr, kDisplayName);
    ok = ok && RegCreateKeyExW(key, L"InprocServer32", 0, nullptr, REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &inproc,
                               nullptr) == ERROR_SUCCESS;
    ok = ok && setString(inproc, nullptr, path);
    ok = ok && setString(inproc, L"ThreadingModel", L"Apartment");
    if (inproc) RegCloseKey(inproc);
    if (key) RegCloseKey(key);
    return ok;
}

void UnregisterServer() { RegDeleteTreeW(HKEY_LOCAL_MACHINE, clsidKey().c_str()); }

bool RegisterProfile() {
    HRESULT hrInit = CoInitialize(nullptr);
    ITfInputProcessorProfileMgr* mgr = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                  __uuidof(ITfInputProcessorProfileMgr), reinterpret_cast<void**>(&mgr));
    if (SUCCEEDED(hr)) {
        std::wstring iconPath = serverPath();
        const wchar_t* icon = iconPath.c_str();
        ULONG n = ULONG(iconPath.size());
        // 只有一个键盘（和 iPhone 一样）：中 繁 日 英 在输入法里面换。0.4.0–0.4.3 的另外三个键盘去掉
        for (const auto& p : kModeProfiles) {
            if (p.mode == typefly::InputMode::Hans)
                hr = mgr->RegisterProfile(CLSID_Typefly, p.lang, *p.profile, kDisplayName, ULONG(wcslen(kDisplayName)), icon, n,
                                          UINT(-kIconResource), nullptr, 0, TRUE, 0);
            else
                mgr->UnregisterProfile(CLSID_Typefly, p.lang, *p.profile, 0);
        }
        mgr->Release();
    }
    if (SUCCEEDED(hrInit)) CoUninitialize();
    return SUCCEEDED(hr);
}

void UnregisterProfile() {
    HRESULT hrInit = CoInitialize(nullptr);
    ITfInputProcessorProfileMgr* mgr = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                   __uuidof(ITfInputProcessorProfileMgr), reinterpret_cast<void**>(&mgr)))) {
        for (const auto& p : kModeProfiles) mgr->UnregisterProfile(CLSID_Typefly, p.lang, *p.profile, 0);
        mgr->Release();
    }
    if (SUCCEEDED(hrInit)) CoUninitialize();
}

static const GUID* categories() {
    static const GUID list[] = {GUID_TFCAT_TIP_KEYBOARD, GUID_TFCAT_DISPLAYATTRIBUTEPROVIDER,
                                kTfcatTipcapImmersiveSupport, kTfcatTipcapSystraySupport};
    return list;
}
static constexpr int kCategoryCount = 4;

bool RegisterCategories() {
    HRESULT hrInit = CoInitialize(nullptr);
    ITfCategoryMgr* mgr = nullptr;
    HRESULT hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr),
                                  reinterpret_cast<void**>(&mgr));
    if (SUCCEEDED(hr)) {
        for (int i = 0; i < kCategoryCount && SUCCEEDED(hr); i++)
            hr = mgr->RegisterCategory(CLSID_Typefly, categories()[i], CLSID_Typefly);
        mgr->Release();
    }
    if (SUCCEEDED(hrInit)) CoUninitialize();
    return SUCCEEDED(hr);
}

void UnregisterCategories() {
    HRESULT hrInit = CoInitialize(nullptr);
    ITfCategoryMgr* mgr = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER, __uuidof(ITfCategoryMgr),
                                   reinterpret_cast<void**>(&mgr)))) {
        for (int i = 0; i < kCategoryCount; i++) mgr->UnregisterCategory(CLSID_Typefly, categories()[i], CLSID_Typefly);
        mgr->Release();
    }
    if (SUCCEEDED(hrInit)) CoUninitialize();
}

}  // namespace tf
