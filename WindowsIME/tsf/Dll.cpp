// DLL 入口：COM 类工厂、注册 / 注销（regsvr32 调用）
#include <new>

#include "Globals.h"
#include "CandidateWindow.h"
#include "TextService.h"

namespace tf {
bool RegisterServer();
void UnregisterServer();
bool RegisterProfile();
void UnregisterProfile();
bool RegisterCategories();
void UnregisterCategories();
}  // namespace tf

using namespace tf;

namespace {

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
    STDMETHODIMP_(ULONG) AddRef() override { DllAddRef(); return 2; }
    STDMETHODIMP_(ULONG) Release() override { DllRelease(); return 1; }
    STDMETHODIMP CreateInstance(IUnknown* outer, REFIID riid, void** ppv) override {
        if (!ppv) return E_INVALIDARG;
        *ppv = nullptr;
        if (outer) return CLASS_E_NOAGGREGATION;
        TextService* ts = new (std::nothrow) TextService();
        if (!ts) return E_OUTOFMEMORY;
        HRESULT hr = ts->QueryInterface(riid, ppv);
        ts->Release();
        return hr;
    }
    STDMETHODIMP LockServer(BOOL lock) override {
        if (lock) DllAddRef(); else DllRelease();
        return S_OK;
    }
};

ClassFactory g_factory;

}  // namespace

extern "C" BOOL WINAPI DllMain(HINSTANCE hInst, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_hInst = hInst;
        DisableThreadLibraryCalls(hInst);
    } else if (reason == DLL_PROCESS_DETACH) {
        unregisterCandidateClass();
        UnregisterClassW(L"TypeflyServiceWindow", hInst);
        // 外壳换成新版后把这个 DLL 卸掉（不是程序退出）：词库、引擎的内存放掉，文件也不再占着
        if (!reserved) releaseShared();
    }
    return TRUE;
}

// MARK: - 给外壳（TypeflyIME64.dll）用的

STDAPI DllRegisterServer();
STDAPI DllUnregisterServer();

/// 现在可以换成新版吗：没有打到一半的字
extern "C" BOOL WINAPI TypeflyCanSwap() { return anyTextServiceBusy() ? FALSE : TRUE; }
/// 换之前的状态（临时英文），新版启动时接着用
extern "C" DWORD WINAPI TypeflyGetState() { return swapStateNow(); }
extern "C" void WINAPI TypeflySetState(DWORD state) { setSwapState(state); }
/// 注册：登记的是外壳的路径
extern "C" HRESULT WINAPI TypeflyRegister(const wchar_t* serverPath) {
    g_serverPath = serverPath ? serverPath : L"";
    HRESULT hr = DllRegisterServer();
    g_serverPath.clear();
    return hr;
}
extern "C" HRESULT WINAPI TypeflyUnregister() { return DllUnregisterServer(); }
/// 外壳卸掉这一版之前：放掉词库、引擎、映射的文件（DLL 被运行库钉住时 DllMain 不会再跑）
extern "C" void WINAPI TypeflyRelease() { releaseShared(); }
extern "C" LONG WINAPI TypeflyRefs() { return g_refCount; }

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, void** ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, CLSID_Typefly)) return CLASS_E_CLASSNOTAVAILABLE;
    return g_factory.QueryInterface(riid, ppv);
}

STDAPI DllCanUnloadNow() { return g_refCount <= 0 && !preloading() ? S_OK : S_FALSE; }

STDAPI DllRegisterServer() {
    if (!RegisterServer() || !RegisterProfile() || !RegisterCategories()) {
        UnregisterCategories();
        UnregisterProfile();
        UnregisterServer();
        return E_FAIL;
    }
    return S_OK;
}

STDAPI DllUnregisterServer() {
    UnregisterCategories();
    UnregisterProfile();
    UnregisterServer();
    return S_OK;
}
