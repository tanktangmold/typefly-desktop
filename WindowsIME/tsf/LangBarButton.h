// 任务栏输入法图标旁的「中 / 英」按钮：显示当前状态，点一下切换
#pragma once
#include "Globals.h"

namespace tf {

class TextService;

class LangBarButton : public ITfLangBarItemButton, public ITfSource {
public:
    explicit LangBarButton(TextService* owner);

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfLangBarItem
    STDMETHODIMP GetInfo(TF_LANGBARITEMINFO* info) override;
    STDMETHODIMP GetStatus(DWORD* status) override;
    STDMETHODIMP Show(BOOL) override { return E_NOTIMPL; }
    STDMETHODIMP GetTooltipString(BSTR* tip) override;
    // ITfLangBarItemButton
    STDMETHODIMP OnClick(TfLBIClick click, POINT pt, const RECT* area) override;
    /// 右键菜单：设置…、四种输入语言（当前的打勾）、版本号
    STDMETHODIMP InitMenu(ITfMenu* menu) override;
    STDMETHODIMP OnMenuSelect(UINT id) override;
    STDMETHODIMP GetIcon(HICON* icon) override;
    STDMETHODIMP GetText(BSTR* text) override;
    // ITfSource
    STDMETHODIMP AdviseSink(REFIID riid, IUnknown* unk, DWORD* cookie) override;
    STDMETHODIMP UnadviseSink(DWORD cookie) override;

    /// 中英状态变了：让任务栏重新取图标和文字
    void update();
    /// 输入法停用时断开
    void detach() { owner_ = nullptr; }

private:
    ~LangBarButton();
    LONG ref_ = 1;
    TextService* owner_;
    ITfLangBarItemSink* sink_ = nullptr;
};

}  // namespace tf
