// Windows 输入法（TSF 文本服务）共用的东西：编号、DLL 引用计数、字符串转换、拼音引擎
#pragma once
#ifndef UNICODE
#define UNICODE
#endif
#include <windows.h>
#include <msctf.h>
#include <ctfutb.h>

#include "TsfCompat.h"

#include <string>
#include <vector>

#include "../engine/HantMap.h"
#include "../engine/JapaneseEngine.h"
#include "../engine/PinyinEngine.h"
#include "../core/ImeCore.h"

namespace tf {

extern HINSTANCE g_hInst;
extern LONG g_refCount;

// 自由输入法自己的编号（不能改，改了用户要重新添加键盘）
extern const CLSID CLSID_Typefly;
extern const GUID GUID_TypeflyProfile;       // 简体拼音（0804）
extern const GUID GUID_TypeflyProfileHant;   // 繁體拼音（0404）
extern const GUID GUID_TypeflyProfileJa;     // 日本語（0411）
extern const GUID GUID_TypeflyProfileEn;     // English（0409）
extern const GUID GUID_TypeflyInputAttr;
// SDK 里有声明、mingw 的库里没有值的几个（值和微软 SDK 一致，来源：rime/weasel WeaselTSF/Globals.cpp）
extern const GUID kTfcatTipcapImmersiveSupport;
extern const GUID kTfcatTipcapSystraySupport;
extern const GUID kLbiInputMode;

constexpr LANGID kLangId = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED);
constexpr int kIconResource = 101;
constexpr wchar_t kDisplayName[] = L"自由输入法 Typefly";

inline void DllAddRef() { InterlockedIncrement(&g_refCount); }
inline void DllRelease() { InterlockedDecrement(&g_refCount); }

std::wstring utf16(const std::string& s);
std::string utf8(const std::wstring& s);
std::wstring moduleDir();
/// 安装文件夹（Typefly.exe 在这里）：0.5.3 起输入法在它下面的版本文件夹里，由外壳（TypeflyIME64.dll）载入
std::wstring installDir();
/// 是不是由外壳载入的（装了新版时外壳会自己换，不用提醒重开程序）
bool hostedByShell();
/// 外壳换版本时用：注册时登记的路径（空 = 这个 DLL 自己）
extern std::wstring g_serverPath;
/// 这个线程用过的系统 COM 对象（日文词库、拼写检查）：输入法在这个线程停用时放掉
void releaseThreadCaches();
/// DLL 被卸掉前（外壳换成新版后）：放掉词库、引擎
void releaseShared();

/// 整个程序共用一个拼音引擎，第一次用时读词库
typefly::PinyinEngine* sharedEngine();
/// 输入法在这个程序里开始用时，在后台线程先把拼音词库读好（43 万词，慢的电脑要一秒左右），打第一个字时不卡
void preloadDictionaries();
/// 后台还在读词库（这时不能卸掉这个 DLL）
bool preloading();
/// 开始打一个新词前：别的程序记过新词就重新读（每个程序各有一份引擎）
void syncLearned();
/// 日文词库（ja_dict.txt、ja_conn.bin 映射进内存，第一次切到日本語时读）；读不到返回 nullptr
const typefly::JapaneseEngine* sharedJapanese();
/// 选过的日文写法（%APPDATA%\Typefly\learned_ja.tsv，几个程序合着记）
typefly::JapaneseMemory* sharedJapaneseMemory();
/// 俄 韩 越 泰 西 法 德 葡的常用词表（words_<语言>.txt，第一次用这种语言时读）；读不到返回 nullptr
const typefly::WordList* sharedWordList(typefly::WordLang l);
/// 这几种语言自己打过的词（%APPDATA%\Typefly\learned_words.tsv，几个程序合着记）
typefly::WordMemory* sharedWordMemory();
/// Windows 自带的拼写检查（ISpellChecker）：装了这种语言的就给，没有给 nullptr（这个线程第一次用时建好）
const typefly::SystemSpelling* systemSpelling(typefly::WordLang l);
/// 简体 → 繁体（Windows 自带的转换 + 台湾、香港常用写法）
std::string toTraditional(const std::string& s);

/// 自由输入法的四个键盘
struct ModeProfile {
    typefly::InputMode mode;
    LANGID lang;
    const GUID* profile;
    const char* tag;   // 设置、安装脚本里用的名字：hans hant ja en
};
extern const ModeProfile kModeProfiles[4];
typefly::InputMode modeForProfile(const GUID& profile);
/// 在「自由输入法」（简体那个键盘）里用右键菜单选的输入语言：存在 HKCU\Software\Typefly 的 InputMode，所有程序共用
typefly::InputMode chosenMode();
bool hasOtherJapaneseKeyboard();
void saveChosenMode(typefly::InputMode m);   // 也记下最近的非英文（MainMode）
typefly::InputMode mainMode();
/// 磁盘上装着的输入法版本（"0.4.5"）。程序开着时装了新版：这个程序里跑的还是旧的，和它不一样
std::wstring installedVersion();
/// 微软日文输入法（Windows 自带）的整段转换：平假名 → 汉字假名混写；用不了时给空（这个线程第一次用时建好）
std::string systemJapanese(const std::string& kana);               // 最近用的非英文语言
std::vector<std::string> enabledModes();     // 设置 › 输入语言里打开的：hans hant ja en ko ru vi th es fr de（默认 中 日 英）
const char* modeTag(typefly::InputMode m);
/// 菜单、提示里的名字：中文简体（拼音）、俄文（ЙЦУКЕН）…
const wchar_t* modeLabel(typefly::InputMode m);
/// 任务栏图标上的字：中 繁 あ A 韩 俄 越 泰 西 法 德
const wchar_t* modeIconLabel(typefly::InputMode m);

/// 诊断记录：只在注册表 HKCU\Software\Typefly 的 Diag = 1 时写到 C:\Users\Public\Typefly-diag.log。
/// 只记哪一步被调用、结果如何（进程名、事件名、是否处理），绝不记按了什么键、打了什么字
void diag(const char* fmt, ...);

/// 释放 COM 指针
template <class T> void SafeRelease(T*& p) {
    if (p) { p->Release(); p = nullptr; }
}

}  // namespace tf
