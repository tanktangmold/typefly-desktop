// TSF 文本服务：把按键交给 ImeCore，按它给的操作改文档（下划线里的字、上屏），显示候选条
#pragma once
#include <functional>
#include <memory>

#include "../core/ImeCore.h"
#include "CandidateWindow.h"
#include "Globals.h"
#include "Helper.h"

namespace tf {

class LangBarButton;

bool anyTextServiceBusy();
DWORD swapStateNow();
void setSwapState(DWORD state);

class TextService : public ITfTextInputProcessorEx,
                    public ITfKeyEventSink,
                    public ITfCompositionSink,
                    public ITfThreadFocusSink,
                    public ITfThreadMgrEventSink,
                    public ITfDisplayAttributeProvider,
                    public ITfTextEditSink,
                    public ITfCompartmentEventSink,
                    public ITfInputProcessorProfileActivationSink {
public:
    TextService();
    /// 有没打完的字（外壳等打完再换新版）
    bool busy() const;

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfTextInputProcessor(Ex)
    STDMETHODIMP Activate(ITfThreadMgr* tm, TfClientId id) override { return ActivateEx(tm, id, 0); }
    STDMETHODIMP ActivateEx(ITfThreadMgr* tm, TfClientId id, DWORD flags) override;
    STDMETHODIMP Deactivate() override;

    // ITfKeyEventSink
    STDMETHODIMP OnSetFocus(BOOL) override { return S_OK; }
    STDMETHODIMP OnTestKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyDown(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnTestKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnKeyUp(ITfContext* ctx, WPARAM wp, LPARAM lp, BOOL* eaten) override;
    STDMETHODIMP OnPreservedKey(ITfContext*, REFGUID, BOOL* eaten) override { *eaten = FALSE; return S_OK; }

    // ITfCompositionSink
    STDMETHODIMP OnCompositionTerminated(TfEditCookie ec, ITfComposition* comp) override;

    // ITfThreadFocusSink
    STDMETHODIMP OnSetThreadFocus() override;
    STDMETHODIMP OnKillThreadFocus() override;

    // ITfThreadMgrEventSink
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr*) override { return S_OK; }
    STDMETHODIMP OnSetFocus(ITfDocumentMgr* focus, ITfDocumentMgr* prev) override;
    STDMETHODIMP OnPushContext(ITfContext*) override { return S_OK; }
    STDMETHODIMP OnPopContext(ITfContext*) override { return S_OK; }

    // ITfTextEditSink：输入框里的字变了（用来发现 Win + H 语音输入进来的字）
    STDMETHODIMP OnEndEdit(ITfContext* ctx, TfEditCookie ec, ITfEditRecord* rec) override;

    // ITfCompartmentEventSink：系统的「输入法开 / 关」变了（Ctrl + 空格、程序自己关输入法）
    STDMETHODIMP OnChange(REFGUID guid) override;

    // ITfInputProcessorProfileActivationSink：在自由输入法的四个键盘（简体、繁體、日本語、English）之间换了
    STDMETHODIMP OnActivated(DWORD type, LANGID lang, REFCLSID clsid, REFGUID catid, REFGUID profile, HKL hkl,
                             DWORD flags) override;
    /// 任务栏图标上的字：中 繁 あ A（英文状态：英）
    const wchar_t* modeIconText() const;
    typefly::InputMode mode() const { return mode_; }
    /// 右键菜单里选了输入语言：这个程序马上换，别的程序下次打字时跟着换
    void chooseMode(typefly::InputMode m, ITfContext* ctx = nullptr, const char* how = "menu");

    // ITfDisplayAttributeProvider
    STDMETHODIMP EnumDisplayAttributeInfo(IEnumTfDisplayAttributeInfo** out) override;
    STDMETHODIMP GetDisplayAttributeInfo(REFGUID guid, ITfDisplayAttributeInfo** out) override;

    /// 语言栏按钮被点了：切中英
    void toggleEnglish(ITfContext* ctx);
    /// 右键任务栏的「中 / 英」：菜单（Tab 译成哪些语言、设置…）
    /// 设置面板（后台程序画的）：从 pt 上方弹出；已经开着就收起
    void openSettings(POINT pt);
    void openLanguageMenu(POINT pt);
    /// 0.9.6 右键菜单里的「截图」「语音输入…」「iPhone 版」：交给后台程序做
    void helperMenu(const char* what, POINT pt);
    /// 候选条 / 按钮条上点了按钮：和按对应的键一样（translate:<语言> = 那种语言的翻译键，polish = 润色键，send = 回车，cancel = Esc，pick:N = 选第 N 个）
    void onPanelAction(const std::string& id);

private:
    ~TextService();

    LONG ref_ = 1;
    ITfThreadMgr* threadMgr_ = nullptr;
    TfClientId clientId_ = TF_CLIENTID_NULL;
    DWORD threadFocusCookie_ = TF_INVALID_COOKIE;
    DWORD threadMgrCookie_ = TF_INVALID_COOKIE;
    TfGuidAtom inputAttr_ = TF_INVALID_GUIDATOM;
    ITfComposition* composition_ = nullptr;
    LangBarButton* langBar_ = nullptr;
    std::unique_ptr<typefly::ImeCore> core_;
    CandidateWindow window_;
    HWND msgWindow_ = nullptr;          // 收后台程序的结果、当菜单的主人
    bool stickerOpen_ = false;          // 表情包面板开着：数字、方向键等交给它
    unsigned stickerRequest_ = 0;
    RECT lastCaret_{0, 0, 0, 0};
    RECT sentCaret_{0, 0, 0, 0};
    ULONGLONG sentCaretAt_ = 0;
    // 语音输入：不是打字打出来的一段字进了输入框，就在光标旁的「输入框」卡片里显示整段
    ITfContext* watchedCtx_ = nullptr;
    DWORD textEditCookie_ = TF_INVALID_COOKIE;
    ULONGLONG lastKeyAt_ = 0, lastOwnEditAt_ = 0, voiceAt_ = 0;
    ULONGLONG typedAt_ = 0;   // 最后一次打字（字母、空格、回车、退格）：翻译键只拿 20 秒内刚打的那句
    ULONGLONG voiceRunAt_ = 0;   // 0.9.0 按住说话上屏的那段：2 分钟内按翻译键、润色键都能拿回来
    std::wstring voicePending_;
    bool onVoiceCopy(const std::wstring& text);
    void onVoiceDo();
    /// 按的是翻译 / 润色快捷键：1–9 = 译成第几种，10 = 润色，0 = 不是
    int hotkeySlot(WPARAM wp) const;
    ULONGLONG activeSentAt_ = 0;   // 上次跟后台程序说「在用」
    // 双击 Ctrl（规则和向导 guide/DoubleCtrl.cs 一样：每下 ≤300 毫秒、两下间隔 ≤350 毫秒、中间没按别的键、不是程序模拟的）：
    // 选中了字就由输入法译成「常用」并告诉向导（Local\Typefly.DoubleCtrl.Claimed）；没选中交给向导。12-14 起不再有单按右 Ctrl 翻译
    struct DoubleCtrl { DWORD downAt = 0, upAt = 0; bool down = false, clean = false, second = false, upValid = false; } dctrl_;
    void watchDoubleCtrl(WPARAM wp, LPARAM lp, bool isDown);
    bool onDoubleCtrl(DWORD at);
    LRESULT onHelperHotkey(int slot, DWORD at);
    void onHotkeyDo(int slot);
    ULONGLONG dctrlClaimedAt_ = 0;   // 双击 Ctrl 接手的时间：自己看到的和后台程序问的是同一下，只做一次
    std::wstring voiceText_;
    void watchContext(ITfDocumentMgr* dm);
    bool voiceActive() const;

    /// 第一次用时建 ImeCore（有的程序只调 OnKeyDown、不先调 OnTestKeyDown）
    bool ensureCore();
    bool translateKey(WPARAM wp, LPARAM lp, typefly::Key& key) const;
    static bool modifierDown();
    /// 执行 ImeCore 攒下的操作，更新候选条
    void apply(ITfContext* ctx);
    HRESULT editSession(ITfContext* ctx, DWORD flags, std::function<HRESULT(TfEditCookie)> fn);
    bool startComposition(TfEditCookie ec, ITfContext* ctx);
    void setComposition(TfEditCookie ec, ITfContext* ctx, const std::wstring& text);
    void commitText(TfEditCookie ec, ITfContext* ctx, const std::wstring& text);
    /// 0.8.13：刚上屏那段的第一个字在屏幕上的位置（意思卡片默认放在整段下面、横向从第一个字起）
    void rememberFirstChar(TfEditCookie ec, ITfContext* ctx, ITfRange* committed);
    RECT firstCharRect_{};
    bool haveFirstChar_ = false;
    void setAttribute(TfEditCookie ec, ITfContext* ctx, ITfRange* range, bool on);
    void moveCaretToEnd(TfEditCookie ec, ITfContext* ctx, ITfRange* range);
    bool caretRect(TfEditCookie ec, ITfContext* ctx, RECT& rc);
    void showPanel(const RECT* rc);
    void finishCompositionElsewhere();
    /// 按键前：读设置；要拿回刚上屏的字时先看光标前是什么
    void prepareKey(ITfContext* ctx, const typefly::Key& k);
    bool plainField(ITfContext* ctx);
    /// 账号、密码框（和系统键盘一样：每个键直接交给程序，不打拼音、不出候选条、不切语言、不翻译）
    bool secureField(ITfContext* ctx);
    int fieldScopes(ITfContext* ctx, bool& plain);   // 读 InputScope：1 = 账号密码框，plain = 只该打字母的框
    ITfContext* secureCtx_ = nullptr;
    ULONGLONG secureAt_ = 0;
    bool secureCached_ = false;
    bool secureNow_ = false;          // 这一下按键是在账号密码框里
    bool togglePunctuationKey(WPARAM wp, bool apply);
    void refreshPrefs();
    bool selectionBar_ = false;   // 开着的是「选中了字」的按钮条
    // 系统的中 / 英状态（别的输入法切过来时可能留着「关」，老式程序里按键就到不了这里）
    DWORD openCloseCookie_ = TF_INVALID_COOKIE;
    bool settingCompartment_ = false;
    ULONGLONG activatedAt_ = 0;
    typefly::InputMode mode_ = typefly::InputMode::Hans;
    DWORD profileCookie_ = TF_INVALID_COOKIE;
    void attachDictionaries(typefly::InputMode m);
    void setMode(typefly::InputMode m, ITfContext* ctx = nullptr);
    /// 系统换到了自由输入法的哪个键盘：简体那个（0804）用右键菜单选的语言，另外三个就是它自己的语言
    void applyProfile(const GUID& profile, const char* why);
    bool chineseProfile_ = true;
    typefly::PanelModel selBar_;   // 选中文字时的按钮条（点「中 日 英」后原样重画）
    void onIdleBarTimer();
    static constexpr UINT_PTR kIdleBarTimer = 0x7102;
    bool idleBarDue_ = false;   // English：打完停一下再出「译成中文」「润色」
    bool compartment(const GUID& g, ITfCompartment** out);
    void setCompartment(const GUID& g, DWORD value);
    DWORD compartmentValue(const GUID& g);
    void syncCompartments();
    ITfRange* caretAnchor(TfEditCookie ec, ITfContext* ctx);
    std::wstring textBeforeCaret(TfEditCookie ec, ITfContext* ctx, LONG max);
    bool reclaim(TfEditCookie ec, ITfContext* ctx, const std::wstring& text, bool selection = false);
    /// 文档里选中的一段（没选中、选了好几段、读不全都返回空）
    std::wstring selectedText(TfEditCookie ec, ITfContext* ctx);
    static bool isStickerKey(const typefly::Key& k);
    static std::string stickerKeyName(const typefly::Key& k);
    void closeSticker();
    void onHelperResult(HelperResult* r);
    // 0.8.6 翻译后显示母语意思：译文上屏后让后台把它翻回母语，光标旁浮条显示（不上屏、不进剪贴板、不抢焦点）。
    // 0.8.8：浮条和「只读的地方选中按翻译键」的译文小框是同一个卡片（后台程序的 Bubble）：这里只送位置和译文，
    // 接着打字、回车、换输入框时叫它收起；换窗口、点别处、Esc、到时间由卡片自己收。字不写日志
    void startMeaning(const std::string& text, const std::string& lang, const RECT& block);
    void dismissMeaning();
    unsigned meaningSeq_ = 0;
    bool meaningShown_ = false;       // 送过一张还没叫收起
    void sendCaret(const RECT& rc);
    bool ensureMsgWindow();
    static LRESULT CALLBACK msgProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp);
};

}  // namespace tf
