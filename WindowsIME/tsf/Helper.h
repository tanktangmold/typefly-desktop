// 和后台程序 Typefly.exe 说话：命名管道 \\.\pipe\Typefly-<用户 SID>，一条消息一个请求，字段用 \x1F 分开。
// 后台没开时自动启动它。网络请求（翻译、润色）在后台线程里等，结果 PostMessage 回输入法的窗口。
#pragma once
#include <map>
#include <string>

#include "Globals.h"

namespace tf {

constexpr char kSep = '\x1F';
constexpr UINT WM_TYPEFLY_RESULT = WM_APP + 0x31;
constexpr UINT WM_TYPEFLY_DOUBLECTRL = WM_APP + 0x32;   // 选中了字时双击 Ctrl：lParam = 第二下按下的消息时间
// 0.7.8：后台程序的全局键盘钩子先拦下语言键，问输入法接不接（SendMessageTimeout 到 TypeflyServiceWindow）：
// wParam = 第几个语言键（1 起，按键排好的顺序；0 = 双击 Ctrl），lParam = 按下的时间（GetTickCount）。回 1 = 输入法接了
constexpr UINT WM_TYPEFLY_HOTKEY = WM_APP + 0x33;
constexpr UINT WM_TYPEFLY_HOTKEY_DO = WM_APP + 0x34;   // 输入法自己排队去做（不在别人等着的消息里改字）
// 0.9.0 按住说话：后台程序把识别、整理好的字用 WM_COPYDATA（dwData = kVoiceCopyData，UTF-16）送给前台程序里的输入法，
// 输入法接了回 1，自己排队（WM_TYPEFLY_VOICE_DO）插到光标处，算刚上屏的一句；不接（没在输入框、密码框）回 0，后台程序自己打进去
constexpr ULONG_PTR kVoiceCopyData = 0x54595643;   // "TYVC"
constexpr UINT WM_TYPEFLY_VOICE_DO = WM_APP + 0x35;

/// 后台线程送回来的结果（lParam），收到的人 delete
struct HelperResult {
    unsigned id = 0;
    bool ok = false;
    std::string text;   // 译文，或出错说明
    bool partial = false;   // 还在生成：text 是到目前为止的全文，之后还有
};

namespace helper {

/// 同步问一次（只用于很快的请求，比如表情包按键）；连不上返回 false
bool transact(const std::string& request, std::string& reply, DWORD timeoutMs, bool launch);
/// 在后台线程里问，结果 PostMessage(hwnd, WM_TYPEFLY_RESULT, 0, HelperResult*)；
/// 后台程序先回的 "part\x1F…" 消息一条一条送来（partial = true），最后一条才是结果
void requestAsync(HWND hwnd, unsigned id, const std::string& request);
/// 在后台线程里说一声，不等回复
void notify(const std::string& request, bool launch = false);

}  // namespace helper

/// 输入法设置（注册表 HKCU\Software\Typefly，后台程序的设置窗口也写这里）
struct Prefs {
    std::vector<std::string> targets;      // Tab 译成的语言
    std::string partnerLanguage;           // 最近拷贝的外文的语言（3 小时内）
    bool replyFresh = false;               // 选中回复：15 分钟内选中 / 拷贝了对方的话
    std::string writingStyle = "smooth";   // 0.8.1 说话风格（润色键，默认 Alt+`）
    bool chinesePunctuation = true;
    bool clipboardMeaning = true;
    std::string meaningLanguage = "zh";    // 选中外文译成：zh 简体 / zh-Hant 繁体
    bool showMeaning = true;               // 0.8.6 翻译后显示母语意思（设置 › 翻译）
    // 候选条（设置 › 候选条）：默认最小的一套（照微软、谷歌、苹果的候选框，小、不挡字）
    bool barTranslate = true;              // 显示「译」按钮
    bool barPolish = true;                 // 显示「润」按钮
    bool barKeys = false;                  // 按钮上写快捷键（不开时只在鼠标停在按钮上时提示）
    bool barModes = true;                  // 显示语言按钮（一个「中」，点开换 中 日 英）
    int barSize = 0;                       // 0 小 1 中 2 大
    bool emoji = true;                     // 候选里出表情（打「哈哈」有 😄）
    bool englishWords = true;              // 英文打字出单词候选（设置 › 输入语言）
    // 12-14 用户：翻译、润色以快捷键为主。候选条、刚上屏后的「译」「润」按钮默认不显示（设置 › 翻译 › 显示翻译按钮）
    bool barActions = false;
    // 快捷键：0–8 = 译成 targets 里第 1–9 种，9 = 润色。mods：1 Shift 2 Ctrl 4 Alt 8 Win；vk 0 = 不用
    struct Hotkey { unsigned mods = 0, vk = 0; };
    Hotkey hotkeys[10];   // 0.7.7 起只用 [9] 润色；翻译键跟着语言走（langKeys）
    /// 0.7.7（用户：快捷键直接写在语言后面）：打开的输入语言和它的翻译键，按键排好（Alt+1…9、别的键、没有键）。
    /// 注册表 LangKeys = "hans=4:49,ja=4:50,en=4:51"（按输入语言记，空 = 不用）；没记的拿下一个空着的 Alt+数字（0.8.14 起）
    struct LangKey { std::string tag, code; Hotkey key; };
    std::vector<LangKey> langKeys;
    /// 输入语言 tag（hans hant ja …）的键，没有 = {0,0}
    Hotkey keyFor(const std::string& tag) const;
    /// 「常用」：打哪种语言时键号最小的那个键先译成哪种（注册表 Favorites = "zh:ja,ja:zh"）
    std::map<std::string, std::string> favorites;
    std::vector<std::string> tabOrder() const;
    /// 翻译键对应的语言，按键排好（= langKeys 的语言）
    std::vector<std::string> hotkeyOrder() const;
    /// 读注册表（1 秒内的重复读用缓存）
    static const Prefs& current(bool force = false);
    static void setTargets(const std::vector<std::string>& t);
    static void setFlag(const wchar_t* name, bool on);
    /// 「Alt+1」这样的写法
    static std::wstring hotkeyText(const Hotkey& h);
};

}  // namespace tf
