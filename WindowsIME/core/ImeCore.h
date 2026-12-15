// 输入法的按键逻辑，照 MacIME/Sources/InputController.swift 写。不依赖 Windows：
// 按键进来，产生「上屏 / 改下划线里的字 / 显示提示 / 找后台要译文」这些操作和候选条的内容，由 TSF 那层执行和显示。
// 平常像搜狗：打拼音，空格 / 数字上屏，Shift 切中英。
// 翻译：翻译键（译成那种语言，马上上屏）。Alt+` 润色，` 做表情包。0.8.12 起 Tab 不再翻译（用户：「删掉 Tab 翻译」），Tab 照原生输入法选候选。
#pragma once
#include <functional>
#include <map>
#include <string>
#include <vector>

#include "../engine/JapaneseEngine.h"
#include "../engine/PinyinEngine.h"
#include "../engine/WordLanguages.h"

namespace typefly {

struct Key {
    // Translate：翻译快捷键（默认 Alt+1…9），ch = 第几个（TSF 的语言快捷键表 hotkeyTargets，1 起；0 = 译成常用，双击 Ctrl 用）；Polish：润色快捷键（默认 Alt+`）
    enum Kind { Char, Enter, Tab, Space, Backspace, Escape, Left, Right, Up, Down, PageUp, PageDown, Function, Translate, Polish, Other };
    Kind kind = Other;
    char32_t ch = 0;      // kind == Char 时的字符；kind == Function 时是 F 几（6–10）
    bool shift = false;
    bool caps = false;    // 大写锁定开着
    bool click = false;   // 鼠标点了候选：ch 是 '1' + 第几个（泰文的数字键是字母，所以要分开）
};

/// 交给 TSF 那层按顺序执行的操作
struct Op {
    enum Kind {
        Commit,    // 上屏 text
        Compose,   // 下划线里换成 text
        Reclaim,   // 把光标前刚上屏的 text 拿回下划线（之后紧跟一个 Compose）；arg == "selection"：拿的是选中的这段
        Bubble,    // 光标旁闪一下「中 / 英」
        Notice,    // 光标旁的提示卡片：title + text（+ arg 灰色小字），显示 seconds 秒
        Request,   // 找后台程序：kind（translate / polish / sticker）、arg、text；结果用 onResult 送回来
        Meaning,   // 0.8.6 刚上屏的外文（翻译、润色出来的）：TSF 那层另找后台把它翻回母语，光标旁浮条显示。text = 上屏的字，arg = 它的语言
    };
    Kind kind;
    std::string text;   // UTF-8
    std::string title;  // Notice 的标题；Request 的种类
    std::string arg;    // Request 的参数（目标语言、润色风格）；Notice 的第二段；Meaning 的语言
    double seconds = 0;
    unsigned id = 0;    // Request 的编号
};

/// 候选条上能用鼠标点的按钮：id 是 translate:<语言>（= 那种语言的 翻译键）、polish（= 润色键 Alt+`）、send（= 回车）、cancel（= Esc）
struct PanelAction {
    std::string id;
    std::string label;   // 「译成日文」
    std::string key;     // 灰色小字的快捷键「右Ctrl」
};

/// 候选条显示的内容
struct PanelModel {
    bool visible = false;
    std::string chip;      // 左上角的状态：「译成英文」「已润色 · 礼貌」
    std::string pinyin;
    std::vector<std::string> items;
    int highlight = -1;
    int page = 0, pages = 1;   // 候选不止一页：候选条右边画「‹ 2/6 ›」，点或按 ↓ / PageDown 翻页
    std::string sentence;  // 「输入框」：攒着还没上屏的整段（长句、语音拿回来的），自动换行显示全
    std::string preview;   // 选字就翻译：这句的译文（还在生成时末尾是「 …」）
    std::string message;   // 「正在译成英文…」或出错
    bool isError = false;
    std::vector<PanelAction> actions;   // 快捷键写在按钮上或鼠标停在按钮上时提示（0.8.11 起候选条下面不再有一行快捷键提示）
    std::vector<std::string> modes;     // 按钮行左边的「中 日 英」切换（设置里选了两种以上才有）：hans hant ja en
    std::string currentMode;            // 现在打的那种（高亮）
    /// 日文变换（空格）后分好的几段（文节）：候选条上一段一个按钮，点了改那一段；focusSegment 是正在改的那段。
    /// 旁边的 ◀ ▶ 把这段缩短 / 加长（= ⇧← / ⇧→）
    std::vector<std::string> segments;
    int focusSegment = -1;
};

/// 按键的结果
enum class KeyResult {
    Pass,        // 不处理，交给 App
    Eaten,       // 处理了，App 收不到
    PassAfter,   // 先处理（比如把拼音按第一个候选上屏），再交给 App
};

/// 设置（由 TSF 那层从注册表读）
struct ImePrefs {
    std::vector<std::string> tabOrder{"en", "ja"};   // 勾了的外文（` 表情包用第一种的语言）
    std::vector<std::string> hotkeyTargets{"zh", "en", "ja"};
    std::vector<std::string> hotkeyKeys;              // 和 hotkeyTargets 一一对应的键怎么写（「Alt+1」），写在按钮上
    std::map<std::string, std::string> favorites;     // 「常用」：打哪种语言时键号最小的键先译成哪种（没设 = 勾了的里按列表顺序第一个不一样的）   // Alt+1…9 对应的语言：勾了的，按语言列表的固定顺序（不挪对方的语言）
    std::string partnerLanguage;                      // 最近拷贝的外文是哪种语言
    bool replyFresh = false;                          // 选中回复：15 分钟内选中 / 拷贝了对方的话（按钮叫「回复」，选中自己打的字也是回复）
    std::string writingStyle = "smooth";             // 0.8.1 说话风格（设置里选的）：Alt+` 按它润色
    std::string polishKeyText = "Alt+`";            // 润色快捷键怎么写（设置里改过就跟着改，空 = 不用）：写在按钮和提示上
    bool chinesePunctuation = true;
    bool emoji = true;                // 候选里出表情（打「哈哈」有 😄），设置 › 候选条
    bool englishWords = true;         // 英文打字出单词候选、空格纠正拼错（关了：字母直接打出去，和系统英文键盘一样），设置 › 输入语言
    std::string meaningLanguage = "zh";   // 选中外文按翻译键时译成的母语（zh 简体 / zh-Hant 繁体），连按两下 Ctrl+C 的意思也用它
    bool showMeaning = true;              // 0.8.6 翻译后显示母语意思：译文上屏后，光标旁浮条显示它翻回母语的意思（设置里的开关）
    std::vector<std::string> inputModes{"hans", "ja", "en"};   // 设置 › 输入语言里打开的（「中 日 英」按钮、Shift 轮流）
};

/// 输入语言：简体拼音、繁體拼音、日本語（罗马字）、English（字母直接打出来），
/// 还有一个词一个词打的 韩 俄 越 泰 西 法 德 葡（engine/WordLanguages）。
/// 只有一个键盘（和 iPhone 一样）：用候选条上的「中 日 英…」、单按 Shift、任务栏图标的右键菜单换。枚举的顺序就是轮流的顺序
enum class InputMode { Hans, Hant, Japanese, English, Korean, Russian, Vietnamese, Thai, Spanish, French, German, Portuguese };
constexpr InputMode kAllInputModes[] = {InputMode::Hans, InputMode::Hant, InputMode::Japanese, InputMode::English,
                                        InputMode::Korean, InputMode::Russian, InputMode::Vietnamese, InputMode::Thai,
                                        InputMode::Spanish, InputMode::French, InputMode::German, InputMode::Portuguese};
const char* inputModeTag(InputMode m);            // hans hant ja en ko ru vi th es fr de pt
bool inputModeFromTag(const std::string& tag, InputMode& out);
const char* inputModeShort(InputMode m);          // 按钮上的字：中 繁 日 英 韩 俄 越 泰 西 法 德 葡
const char* inputModeName(InputMode m);           // 换语言时光标旁的提示：中文简体 中文繁体 日文 英文 韩文…
/// 韩 俄 越 泰 西 法 德 葡：一个词一个词打的语言
bool wordLangOf(InputMode m, WordLang& out);

/// 说话风格（和 Shared/WritingStyle.swift 一致）：Alt+` 按设置里选的这一种润色
struct PolishStyleInfo { const char* id; const char* label; };
extern const PolishStyleInfo kWritingStyles[10];
std::string languageLabel(const std::string& code);
/// 粗略判断语言（和后台程序 Language.Detect 一样按文字判断）：ja ko ru th zh，拉丁字母为主给 "latin"，判断不了给空
std::string detectLanguage(const std::string& utf8);

class ImeCore {
public:
    explicit ImeCore(PinyinEngine& engine) : engine_(engine) {}

    /// 只判断会不会处理这个键，不改任何状态（TSF 的 OnTestKeyDown）
    KeyResult test(const Key& k) const;
    KeyResult handle(const Key& k);

    /// Shift 单按一下切中英：按下 Shift 时调 shiftDown，按下别的键时调 otherKeyDown，松开 Shift 时问 shiftUpToggles
    void shiftDown() { shiftAlone_ = true; }
    void otherKeyDown() { shiftAlone_ = false; }
    bool shiftUpToggles() const { return shiftAlone_; }
    /// 单按 Shift 换到哪种：设置里打开的几种按列表顺序轮流（最后一种之后回到第一种）；只开了一种时在它和英文之间切
    InputMode nextMode() const;
    /// 换输入语言。正在打的字母按新语言重新读（拼音字母 → 罗马字 → 假名；→ 英文就原样上屏）；
    /// 翻译、润色状态下攒着的句子不动，只有接着打的换语言
    void switchMode(InputMode m);
    void toggleEnglish();

    /// 鼠标点到别处、换输入框等：正在打的字该变成什么（按第一个候选），并清空状态（翻译中途也一样：发中文）
    std::string takeEverything(bool raw = false);
    void reset();

    /// 后台程序回话了（id 是 Request 的编号；过时的不理）
    void onResult(unsigned id, bool ok, const std::string& text);
    /// 译文、润色结果一边生成一边送来（到目前为止的全文）：先显示在候选框里，等 onResult 再上屏
    void onPartial(unsigned id, const std::string& text);

    /// 按 ` / 快捷键时把刚上屏的这句（run）拿回下划线；刚用 Win+H 语音输入时拿光标前这一段。
    /// wantsReclaimCheck 为 true 时，TSF 那层先看光标前的字：确实是 run 就 setReclaimable(run)，
    /// 语音输入后不是 run 时给光标前这一段，都不行就给空
    const std::string& run() const { return run_; }
    bool wantsReclaimCheck(const Key& k) const;
    /// selection：text 是文档里选中的一段（选中后按 翻译键 翻译、Alt+` 润色、` 做表情包）
    void setReclaimable(const std::string& text, bool selection = false) { reclaimText_ = text; reclaimSelection_ = selection && !text.empty(); }
    void clearRun() { run_.clear(); reclaimText_.clear(); reclaimSelection_ = false; }
    /// 0.9.0 按住说话：整理好上屏的这段算「刚上屏的一句」（接着按翻译键、润色键拿回来）
    void setRun(const std::string& text) { run_ = text.size() > 1800 ? std::string() : text; reclaimText_.clear(); reclaimSelection_ = false; }
    /// 光标前刚有一段不是打字打出来的字（Win + H 语音输入）：按 翻译键 能把这一段拿回来翻译
    bool externalText = false;
    char32_t charBeforeCaret = 0;     // 程序里光标前的那个字（TSF 那层打 . , 前读）：数字、字母后面的点保持半角
    bool plainField = false;          // 密码、网址、邮箱、数字框：英文字母直接打出去（不出候选、不纠正）

    bool composing() const {
        return !pinyin_.empty() || !picked_.empty() || !target_.empty() || holding_ || !sentence_.empty() || !letters_.empty() || deadKey_;
    }
    bool busy() const { return busy_; }
    static bool english;              // 英文状态（同一个程序里的输入框共用）
    ImePrefs prefs;
    InputMode mode = InputMode::Hans;
    /// 打到一半的全部上屏（raw = 字母、假名原样）
    void commitEverything(bool raw);
    /// 繁體：简体 → 繁体（词库是简体，候选和上屏时转。TSF 那层用 Windows 的转换）
    std::function<std::string(const std::string&)> toHant;
    /// 日文词库（没有就只出平假名、片假名）
    const JapaneseEngine* japanese = nullptr;
    /// 选过的日文写法（下次排前面）；没有就不记
    JapaneseMemory* jaMemory = nullptr;
    /// 系统自带的日文词库（Windows：微软日文输入法的转换）：读音（平假名）→ 整段转换，没有给空。
    /// 自己的词库没有的词（人名、新词）也能打出来；排在第 2 个
    std::function<std::string(const std::string&)> systemJapanese;
    /// 俄 韩 越 泰 西 法 德 葡的常用词表（TSF 那层读 words_<语言>.txt），没有就只出打的原样
    std::function<const WordList*(WordLang)> wordList;
    /// 自己打过的这几种语言的词（排最前、不被纠正）；没有就不记
    WordMemory* wordMemory = nullptr;
    /// 系统拼写检查（Windows ISpellChecker）：这种语言有就给，没有给 nullptr
    std::function<const SystemSpelling*(WordLang)> spelling;
    /// 日文变换中：点了候选条上的第 i 段（改那一段），或 ◀ ▶（step -1 / 1：缩短 / 加长正在改的那段）
    bool focusSegment(int i);
    bool resizeSegment(int step);
    bool converting() const { return !convSegs_.empty(); }
    /// 现在打的是哪种语言：zh zh-Hant ja en ko ru vi th es fr de pt
    std::string modeLanguage() const;
    /// 这段字是 own 语言时的「常用」目标（键号最小的那个，按钮上的「译成X」）。reading = 选中的外文（没设常用时先译成母语，好看懂）
    std::string favoriteFor(const std::string& own, bool reading = false) const;
    /// Alt+1…9 依次译成的语言：常用目标，再接其余勾了的（列表固定顺序），去掉 own 和常用
    std::vector<std::string> hotkeyList(const std::string& own, bool reading = false) const;

    std::vector<Op> takeOps() { std::vector<Op> o; o.swap(ops_); return o; }
    const PanelModel& panel() const { return panel_; }
    /// 没在打字、刚上屏了一句（还能拿回来翻译、润色）时，光标下的小按钮条；没有就 visible = false
    PanelModel idleBar() const;
    /// 选中了一段中文（还没按键）时的按钮条「译成日文」「润色」；选中外文不出（按 翻译键）
    PanelModel selectionBar(const std::string& selected) const;

private:
    static constexpr int kPageSize = 9;
    PinyinEngine& engine_;
    bool dry_ = false;        // test() 用：不学词、不产生操作
    std::string pinyin_;
    std::string groupInput_;  // 这段拼音开始选词前的原样，退格时恢复
    std::vector<Candidate> picked_;
    std::vector<Token> tokens_;
    std::string display_;
    std::vector<Candidate> candidates_;
    int page_ = 0;
    int highlight_ = 0;

    std::string target_;      // 翻译状态的目标语言；空 = 打中文
    std::string sentence_;    // 翻译、润色状态：打好的字，还没上屏
    bool busy_ = false;       // 正在翻译、润色
    unsigned requestId_ = 0;
    std::string busyText_;
    std::string partial_;     // 正在生成的译文 / 润色结果
    std::string errorMessage_;
    // 润色（Alt+`）：打好的字先留在下划线里（不翻译也不上屏）
    bool holding_ = false;
    std::string polishedStyle_;
    std::string polishLabel_;          // 正在润色的风格名（润好后显示「已润色 · 风格」）
    bool hasBeforePolish_ = false;
    std::string beforePolish_;
    std::string pendingTranslation_;   // 正在翻译、润色的原文
    std::string requestKind_;          // translate / polish

    std::string run_;         // 刚才一个词一个词上屏的这句（到上次回车为止）
    std::string reclaimText_; // 这次按键能拿回下划线的字（TSF 那层确认过）
    std::string sourceLang_;  // 选中的是外文时它的语言：按钮先译成母语（meaningLanguage）
    bool reclaimSelection_ = false;   // reclaimText_ 是选中的一段（不是光标前的）

    bool shiftAlone_ = false;
    RomajiState ja_, jaGroup_;   // 日文：罗马字 → 假名；jaGroup_ = 这段开始选词前的样子（退格时恢复）
    std::vector<std::string> jaReadings_;   // 每个日文候选用掉的读音（记住选择时用）
    std::vector<std::pair<std::string, std::string>> jaSegments_;
    // Shift + 字母（打到一半时）：这个词接下来按字母原样打（iPhone），回车、空格上屏
    std::string letters_;
    bool lettersKey(const Key& k, KeyResult& result);
    void finishLetters(const std::string& trailing);
    int rawIndex_ = -1;           // 候选里「打的字母原样」那一个（第一页最后）
    std::string rawLetters() const;   // 这段打的字母原样（日文是罗马字；不知道就空）
    bool jaForm(int f);           // 日文 F6–F10：平假名、全角片假名、半角片假名、全角字母、半角字母
    // 日文变换（照微软、谷歌日文输入法）：空格把整句分成几段（文节），←→ 换段，⇧←→ 改这段的长短，
    // 空格 / ↓ 换这段的候选，数字选，回车整句上屏。convFrom_ 是变换前的样子（Esc、退格回到它）
    struct ConvSeg {
        int start = 0, length = 0;
        std::vector<std::string> cands;
        int choice = 0;
        bool touched = false;     // 换过候选、改过长短（上屏时记住）
    };
    std::vector<std::string> convChars_;
    std::vector<ConvSeg> convSegs_;
    int convFocus_ = 0;
    bool convResized_ = false;
    RomajiState convFrom_;
    bool startConversion();
    bool conversionKey(const Key& k, KeyResult& result);
    void convFill(ConvSeg& seg, const std::string& best = "");
    void convResegmentFrom(int index);   // 第 index 段以后重新分（改了长短）
    std::string convText() const;
    /// 变换的结果放进 picked_（选好的词），记住改过的；finish：接着整句上屏（翻译、润色状态下加进整句）
    void endConversion(bool finish);
    void cancelConversion();   // Esc、退格：回到变换前的假名
    std::string jaRaw_;          // 这段日文打的罗马字原样（换语言时用）；退格、选词以后就不准了
    bool jaRawOk_ = true;
    void fillModes(PanelModel& m) const;   // 这句分几段选的（读音, 写法）：选完整句也记住
    bool jaLearning() const { return !dry_ && jaMemory && engine_.options.learn; }
    bool jaMode() const { return mode == InputMode::Japanese; }
    // 葡萄牙文：按了死键（' ` ~ ^ "），等下一个键（美式国际键盘：' a = á，~ a = ã，' 空格 = '）；0 = 没有
    char32_t deadKey_ = 0;
    bool deadKeyChar(const Key& k, WordLang l, KeyResult& result);
    void placeDeadMark(char32_t mark);   // 死键组不成字：打出符号本身（词中间的 ' 留在词里）
    // 俄 韩 越 泰 西 法 德 葡：正在打的一个词（pinyin_ / display_ 是它显示的样子，candidates_ 第 1 个是原样）
    WordComposer word_;
    std::string wordCorrection_;   // 空格上屏时换成它（候选里高亮的就是它）
    std::string wordHead_;         // 泰文：候选只换最后一个词，这是前面不动的那段
    bool wordMode() const { WordLang l; return wordLangOf(mode, l); }
    bool wordChar(const Key& k, WordLang l, KeyResult& result);
    void wordRaw();                   // 正在打的词照原样上屏（不纠正、不记）
    bool literal_ = false;            // 英文、西法德葡：刚打了数字或 @ _ . / 这些（账号、邮箱、网址），到空格前字母原样打
    void wordUpdate();
    void wordFinish(const std::string& text, const std::string& trailing);
    bool atSentenceStart() const;
    std::string out(const std::string& hans) const { return mode == InputMode::Hant && toHant ? toHant(hans) : hans; }
    KeyResult englishKey(const Key& k);
    bool japaneseChar(const Key& k, KeyResult& result);
    /// 候选条、按钮条上的翻译按钮（own = 这段字的语言）；没有可译的语言时 id 为空
    PanelAction translateAction(const std::string& own) const;
    char32_t lastCommitted_ = 0;
    bool jaNoSentence_ = false;       // 这句里选过表情：整句不记
    bool openQuote_ = true, openSingle_ = true;
    std::vector<Op> ops_;
    PanelModel panel_;

    bool buffering() const { return !target_.empty() || holding_; }
    bool canReclaim() const { return !reclaimText_.empty() && sentence_.empty() && !buffering(); }
    KeyResult handleKey(const Key& k);
    void emit(Op op) { if (!dry_) ops_.push_back(std::move(op)); }
    void emit(Op::Kind k, const std::string& t) { emit(Op{k, t}); }
    KeyResult handleChar(const Key& k);
    void passThrough(const std::string& text);
    void reclaimRun();
    bool enter();
    bool tabKey(const Key& k, KeyResult& result);
    KeyResult hotkeyAction(const Key& k);
    void startPolishWith(const std::string& requestStyle, const std::string& label);
    void emitMeaning(const std::string& text, const std::string& lang);
    std::string polishedLanguage(const std::string& text) const;
    bool makeStickers();
    bool space();
    bool backspace();
    bool escape();
    void endHolding();
    bool moveHighlight(int step);
    bool turnPage(int step);
    void update();
    void pick(int index);
    void finishGroup();
    void flushPinyin();
    void commit(const std::string& text, bool partOfRun = true);
    void startTranslation();
    void cancelRequest();
    void render();
    std::string punctuation(char32_t ch);
    std::string rawPinyin() const;
};

std::string toUtf8(char32_t c);
/// 去掉最后一个字（UTF-8）
void popLastChar(std::string& s);
std::string trim(const std::string& s);

}  // namespace typefly
