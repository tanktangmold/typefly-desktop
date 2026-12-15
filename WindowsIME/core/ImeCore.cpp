#include "ImeCore.h"

#include <algorithm>
#include <set>

#include "../engine/EmojiWords.h"

namespace typefly {

bool ImeCore::english = false;

const PolishStyleInfo kWritingStyles[10] = {
    {"smooth", "通顺"}, {"polite", "礼貌"}, {"warm", "亲切"}, {"eq", "高情商"}, {"concise", "简洁"},
    {"formal", "正式"}, {"playful", "幽默"}, {"keigo", "日式敬语"}, {"trade", "外贸专业"}, {"mine", "自定义"},
};

std::string languageLabel(const std::string& code) {
    static const std::pair<const char*, const char*> labels[] = {
        {"en", "英文"}, {"ja", "日文"}, {"ko", "韩文"}, {"zh", "中文"}, {"zh-Hant", "繁体"}, {"fr", "法文"},
        {"de", "德文"}, {"es", "西班牙文"}, {"ru", "俄文"}, {"th", "泰文"}, {"vi", "越南文"}, {"pt", "葡萄牙文"},
    };
    for (const auto& l : labels)
        if (code == l.first) return l.second;
    return code;
}

std::string detectLanguage(const std::string& s) {
    int kana = 0, hangul = 0, han = 0, latin = 0, cyrillic = 0, thai = 0;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = s[i];
        char32_t v;
        int n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        if (n == 1) v = c;
        else if (n == 2) v = c & 0x1F;
        else if (n == 3) v = c & 0x0F;
        else v = c & 0x07;
        for (int k = 1; k < n && i + k < s.size(); k++) v = (v << 6) | (s[i + k] & 0x3F);
        i += n;
        if ((v >= 0x3040 && v <= 0x30FF) || (v >= 0x31F0 && v <= 0x31FF) || (v >= 0xFF66 && v <= 0xFF9F)) kana++;
        else if ((v >= 0xAC00 && v <= 0xD7AF) || (v >= 0x1100 && v <= 0x11FF) || (v >= 0x3130 && v <= 0x318F)) hangul++;
        else if ((v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)) han++;
        else if ((v >= 'A' && v <= 'Z') || (v >= 'a' && v <= 'z') || (v >= 0xC0 && v <= 0x24F)) latin++;
        else if (v >= 0x400 && v <= 0x4FF) cyrillic++;
        else if (v >= 0xE00 && v <= 0xE7F) thai++;
    }
    if (kana >= 1 && kana * 10 >= han) return "ja";
    if (hangul >= 2) return "ko";
    if (cyrillic > latin && cyrillic >= 3) return "ru";
    if (thai >= 3) return "th";
    if (han > latin) return "zh";
    if (latin >= 1) return "latin";
    return "";
}

std::string toUtf8(char32_t c) {
    std::string s;
    if (c < 0x80) s += char(c);
    else if (c < 0x800) { s += char(0xC0 | (c >> 6)); s += char(0x80 | (c & 0x3F)); }
    else if (c < 0x10000) { s += char(0xE0 | (c >> 12)); s += char(0x80 | ((c >> 6) & 0x3F)); s += char(0x80 | (c & 0x3F)); }
    else { s += char(0xF0 | (c >> 18)); s += char(0x80 | ((c >> 12) & 0x3F)); s += char(0x80 | ((c >> 6) & 0x3F)); s += char(0x80 | (c & 0x3F)); }
    return s;
}

static char32_t lastChar(const std::string& s) {
    if (s.empty()) return 0;
    size_t i = s.size() - 1;
    while (i > 0 && (static_cast<unsigned char>(s[i]) & 0xC0) == 0x80) i--;
    const unsigned char* p = reinterpret_cast<const unsigned char*>(s.data()) + i;
    if (p[0] < 0x80) return p[0];
    if ((p[0] & 0xE0) == 0xC0) return char32_t(p[0] & 0x1F) << 6 | (p[1] & 0x3F);
    if ((p[0] & 0xF0) == 0xE0) return char32_t(p[0] & 0x0F) << 12 | char32_t(p[1] & 0x3F) << 6 | (p[2] & 0x3F);
    return char32_t(p[0] & 0x07) << 18 | char32_t(p[1] & 0x3F) << 12 | char32_t(p[2] & 0x3F) << 6 | (p[3] & 0x3F);
}

void popLastChar(std::string& s) {
    if (s.empty()) return;
    size_t i = s.size() - 1;
    while (i > 0 && (static_cast<unsigned char>(s[i]) & 0xC0) == 0x80) i--;
    s.erase(i);
}

std::string trim(const std::string& s) {
    auto space = [](char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; };
    size_t a = 0, b = s.size();
    while (a < b && space(s[a])) a++;
    while (b > a && space(s[b - 1])) b--;
    return s.substr(a, b - a);
}

// MARK: - 按键

KeyResult ImeCore::test(const Key& k) const {
    ImeCore copy = *this;
    copy.dry_ = true;
    return copy.handle(k);
}

bool ImeCore::wantsReclaimCheck(const Key& k) const {
    if (busy_ || english || !sentence_.empty() || buffering()) return false;
    if (k.kind == Key::Translate || k.kind == Key::Polish) return true;   // 快捷键：刚打的、选中的字拿来译 / 润色
    if (mode == InputMode::English && k.kind == Key::Char) return false;   // 英文里的 ` 照常打出来
    if (mode == InputMode::Russian && k.kind == Key::Char) return false;   // 俄文里 ` 是 ё
    if (mode == InputMode::Portuguese && k.kind == Key::Char) return false;   // 葡萄牙文里 ` 是死键（` a = à）
    // 0.8.12 Tab 翻译删了：Tab 不再拿字（只有 翻译键、Alt+`、` 表情包拿回刚打的、选中的、语音输入的那段）
    if (k.kind != Key::Char || k.ch != '`' || k.shift) return false;
    return !composing() || !run_.empty();
}

KeyResult ImeCore::handle(const Key& k) {
    KeyResult r = handleKey(k);
    reclaimText_.clear();
    reclaimSelection_ = false;
    return r;
}

KeyResult ImeCore::handleKey(const Key& k) {
    if (!composing() && !busy_) sourceLang_.clear();   // 新的一句
    // 正在翻译、润色：只认 Esc（取消）
    if (busy_) {
        if (k.kind == Key::Escape) cancelRequest();
        return KeyResult::Eaten;
    }
    // 翻译、润色快捷键（Alt+1…9、Alt+`）：没在打字时只在有刚打的字、选中的字可译时才用，不然原样给程序（Office 的 Alt+数字 照常用）
    if ((k.kind == Key::Translate || k.kind == Key::Polish) && !composing()) return hotkeyAction(k);
    // 英文：字母进候选（和别的语言一样打词），其他键照常直接给程序
    if (mode == InputMode::English && !composing() &&
        (plainField || !prefs.englishWords || !(k.kind == Key::Char && ((k.ch >= 'a' && k.ch <= 'z') || (k.ch >= 'A' && k.ch <= 'Z')))))
        return englishKey(k);
    if (english) return KeyResult::Pass;
    bool hadError = !errorMessage_.empty();
    errorMessage_.clear();
    KeyResult result = KeyResult::Pass;
    // 葡萄牙文按了死键以后不是字符的键：空格 = 符号本身（' 空格 = '），退格、Esc = 不要这个死键，
    // 回车、Tab、方向键…：先打出符号，键再照常处理
    bool placedMark = false;
    if (deadKey_ && k.kind != Key::Char) {
        const char32_t mark = deadKey_;
        deadKey_ = 0;
        if (k.kind == Key::Backspace || k.kind == Key::Escape) {
            render();
            return KeyResult::Eaten;
        }
        placeDeadMark(mark);
        if (k.kind == Key::Space) return KeyResult::Eaten;
        placedMark = true;
    }

    if (!letters_.empty() && lettersKey(k, result)) return result;
    if (converting() && conversionKey(k, result)) return result;
    if (k.kind == Key::Function) {
        if (jaMode() && !pinyin_.empty() && jaForm(int(k.ch))) return KeyResult::Eaten;
        return composing() ? KeyResult::Eaten : KeyResult::Pass;
    }

    const bool wasComposing = composing();
    // ` 键：把正在打的这句做成表情包
    // 英文里的 ` 照常打出来（和以前一样）
    // 葡萄牙文里 ` 是死键（` a = à），也不做表情包
    if (k.kind == Key::Char && k.ch == '`' && !k.shift && !k.click && mode != InputMode::Russian && mode != InputMode::English &&
        mode != InputMode::Portuguese &&
        (wasComposing || canReclaim())) {
        makeStickers();
        return KeyResult::Eaten;
    }

    if (k.kind != Key::Char && k.kind != Key::Backspace) literal_ = false;   // 空格、回车、Tab、方向键：下一个词照常出候选
    switch (k.kind) {
    case Key::Enter:
        if (enter()) return KeyResult::Eaten;
        run_.clear();   // 回车发出去了：下一句重新算
        break;
    case Key::Tab:
        if (tabKey(k, result)) return result;
        run_.clear();
        break;
    case Key::Translate:
    case Key::Polish:
        return hotkeyAction(k);
    case Key::Space:
        if (space()) return KeyResult::Eaten;
        passThrough(" ");
        break;
    case Key::Backspace:
        if (backspace()) return KeyResult::Eaten;
        popLastChar(run_);
        break;
    case Key::Escape:
        if (escape()) return KeyResult::Eaten;
        break;
    case Key::Left:
    case Key::Right:
        if (moveHighlight(k.kind == Key::Left ? -1 : 1)) return KeyResult::Eaten;
        run_.clear();
        break;
    case Key::Down:
    case Key::PageDown:
    case Key::Up:
    case Key::PageUp:
        if (turnPage(k.kind == Key::Down || k.kind == Key::PageDown ? 1 : -1)) return KeyResult::Eaten;
        run_.clear();
        break;
    case Key::Other:
        if (wasComposing) return KeyResult::Eaten;
        run_.clear();
        break;
    case Key::Char:
        result = handleChar(k);
        break;
    }
    if (result == KeyResult::Pass && hadError) render();
    if (result == KeyResult::Pass && placedMark) result = KeyResult::PassAfter;   // 符号已经上屏了：TSF 那层要先执行
    return result;
}

/// English：字母、空格直接交给程序，记下这句（停一下光标下出「译成中文」「润色」，点了把这句拿回来）
KeyResult ImeCore::englishKey(const Key& k) {
    errorMessage_.clear();
    // PassAfter：键照常交给程序，但 TSF 那层要先叫到这里（记下这句）
    switch (k.kind) {
    case Key::Char:
        passThrough(toUtf8(k.ch));
        lastCommitted_ = k.ch;
        return KeyResult::PassAfter;
    case Key::Space:
        passThrough(" ");
        return KeyResult::PassAfter;
    case Key::Backspace:
        popLastChar(run_);
        return KeyResult::PassAfter;
    default:
        if (run_.empty()) return KeyResult::Pass;
        run_.clear();
        return KeyResult::PassAfter;
    }
}

/// 日文：字母 → 假名，数字选词，, . → 、。，- → ー
bool ImeCore::japaneseChar(const Key& k, KeyResult& result) {
    char32_t ch = k.ch;
    const bool wasComposing = composing();
    result = KeyResult::Eaten;
    bool letter = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z');
    if (letter && (k.shift || k.caps) && !wasComposing) {   // 大写字母直接打出来
        passThrough(toUtf8(ch));
        result = KeyResult::Pass;
        return true;
    }
    if (letter || ch == '-' || (ch == '\'' && !pinyin_.empty())) {
        if (ja_.empty()) { jaRaw_.clear(); jaRawOk_ = true; }
        jaRaw_ += char(ch);
        ja_.feed(char(ch));
        pinyin_ = ja_.display();
        update();
        return true;
    }
    if (pinyin_.empty()) return false;
    if (ch >= '1' && ch <= '9') {
        pick(page_ * kPageSize + int(ch - '1'));
        return true;
    }
    if (ch == '=' || ch == '[' || ch == ']') {
        turnPage(ch == '[' ? -1 : 1);
        return true;
    }
    if (ch == ',' || ch == '.') {   // 读音里接着打 、。（一起转换）
        ja_.appendKana(ch == ',' ? "、" : "。");
        jaRawOk_ = false;
        pinyin_ = ja_.display();
        update();
        return true;
    }
    return false;
}

KeyResult ImeCore::handleChar(const Key& k) {
    const bool wasComposing = composing();
    char32_t ch = k.ch;
    if (WordLang wl; wordLangOf(mode, wl)) {
        KeyResult r;
        if (wordChar(k, wl, r)) return r;
    }
    // 打到一半按 Shift + 字母：这个大写字母和后面的字母原样打（iPhone、Typefly），回车、空格上屏（微软拼音）
    if (wasComposing && k.shift && !k.caps && !k.click && ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) &&
        (jaMode() || mode == InputMode::Hans || mode == InputMode::Hant) && (!pinyin_.empty() || converting())) {
        if (converting()) endConversion(false);
        std::string raw = rawLetters();
        if (raw.empty()) raw = jaMode() ? ja_.committed() : rawPinyin();
        letters_ = raw + toUtf8(ch >= 'a' && ch <= 'z' ? ch - 32 : ch);
        ja_ = RomajiState();
        pinyin_.clear();
        candidates_.clear();
        tokens_.clear();
        display_.clear();
        rawIndex_ = -1;
        render();
        return KeyResult::Eaten;
    }
    if (jaMode()) {
        KeyResult r;
        if (japaneseChar(k, r)) return r;
    }
    // 字母：拼音
    if ((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
        if ((k.shift || k.caps) && !wasComposing) {   // 大写字母直接打出来
            passThrough(toUtf8(ch));
            return KeyResult::Pass;
        }
        if (pinyin_.empty()) groupInput_.clear();
        pinyin_ += char(ch >= 'A' && ch <= 'Z' ? ch + 32 : ch);
        update();
        return KeyResult::Eaten;
    }
    if (ch == '\'' && !pinyin_.empty()) {
        pinyin_ += '\'';
        update();
        return KeyResult::Eaten;
    }
    // 数字选词
    if (ch >= '1' && ch <= '9' && !pinyin_.empty()) {
        pick(page_ * kPageSize + int(ch - '1'));
        return KeyResult::Eaten;
    }
    // 翻页
    if (!pinyin_.empty() && (ch == '-' || ch == '=' || ch == '[' || ch == ']')) {
        turnPage(ch == '-' || ch == '[' ? -1 : 1);
        return KeyResult::Eaten;
    }
    // 标点和其他字符：先把拼音按第一个候选选完
    flushPinyin();
    std::string out = punctuation(ch);
    if (buffering()) {
        hasBeforePolish_ = false;
        polishedStyle_.clear();
        sentence_ += out;
        render();
        return KeyResult::Eaten;
    }
    if (out != toUtf8(ch)) {
        commit(out);
        return KeyResult::Eaten;
    }
    lastCommitted_ = ch;
    passThrough(out);
    return wasComposing ? KeyResult::PassAfter : KeyResult::Pass;
}

/// 字符交给 App 自己打（数字、英文标点）：也算在这句里
void ImeCore::passThrough(const std::string& text) {
    if (buffering()) return;
    run_ += text;
    if (run_.size() > 1800) run_.clear();
}

/// 选中回复：选中的是自己打的回复要点吗？中文，或者中文夹着片假名（ターコイズ）、没有平假名（和 Mac 一样）。
/// 真的日文（有平假名）不算：选中了是要看意思，照常译成中文
static bool ownReplyText(const std::string& text, const std::string& lang) {
    if (lang == "zh") return true;
    if (lang != "ja") return false;
    bool han = false, hira = false;
    for (char32_t c : toU32(text)) {
        if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF)) han = true;
        if (c >= 0x3041 && c <= 0x309F) hira = true;
    }
    return han && !hira;
}

/// 把刚上屏的这句放回下划线（TSF 那层确认过光标前就是这些字），没法确认就不动
void ImeCore::reclaimRun() {
    if (!canReclaim()) { run_.clear(); return; }
    Op op{Op::Reclaim, reclaimText_};
    if (reclaimSelection_) op.arg = "selection";
    // 选中的是外文（日文、英文…）：先译成中文
    std::string lang = reclaimSelection_ ? detectLanguage(reclaimText_) : "";
    sourceLang_ = !lang.empty() && lang != "zh" ? lang : "";
    if (prefs.replyFresh && !prefs.partnerLanguage.empty() && ownReplyText(reclaimText_, lang)) sourceLang_.clear();   // 写成给对方的回复
    emit(op);
    sentence_ = reclaimText_;
    run_.clear();
    reclaimText_.clear();
    reclaimSelection_ = false;
}

const char* inputModeTag(InputMode m) {
    switch (m) {
    case InputMode::Hant: return "hant";
    case InputMode::Japanese: return "ja";
    case InputMode::English: return "en";
    case InputMode::Korean: return "ko";
    case InputMode::Russian: return "ru";
    case InputMode::Vietnamese: return "vi";
    case InputMode::Thai: return "th";
    case InputMode::Spanish: return "es";
    case InputMode::French: return "fr";
    case InputMode::German: return "de";
    case InputMode::Portuguese: return "pt";
    default: return "hans";
    }
}

const char* inputModeShort(InputMode m) {
    static const char* names[] = {"中", "繁", "日", "英", "韩", "俄", "越", "泰", "西", "法", "德", "葡"};
    return names[int(m)];
}

bool inputModeFromTag(const std::string& tag, InputMode& out) {
    for (InputMode m : kAllInputModes)
        if (tag == inputModeTag(m)) { out = m; return true; }
    return false;
}

bool wordLangOf(InputMode m, WordLang& out) {
    switch (m) {
    case InputMode::Korean: out = WordLang::Korean; return true;
    case InputMode::Russian: out = WordLang::Russian; return true;
    case InputMode::Vietnamese: out = WordLang::Vietnamese; return true;
    case InputMode::Thai: out = WordLang::Thai; return true;
    case InputMode::Spanish: out = WordLang::Spanish; return true;
    case InputMode::French: out = WordLang::French; return true;
    case InputMode::German: out = WordLang::German; return true;
    case InputMode::Portuguese: out = WordLang::Portuguese; return true;
    case InputMode::English: out = WordLang::English; return true;
    default: return false;
    }
}

InputMode ImeCore::nextMode() const {
    // 0.8.8（用户 12-14「Shift 轮流全部」）：单按 Shift 按 设置 › 输入语言 列表的顺序换到下一种打开的语言，
    // 最后一种之后回到第一种（只开两种时就是两种之间来回）。只开了一种：和英文字母之间来回
    auto on = [&](InputMode m) {
        return std::find(prefs.inputModes.begin(), prefs.inputModes.end(), inputModeTag(m)) != prefs.inputModes.end();
    };
    constexpr int n = int(sizeof(kAllInputModes) / sizeof(kAllInputModes[0]));
    int at = 0;
    for (int i = 0; i < n; i++)
        if (kAllInputModes[i] == mode) at = i;
    for (int k = 1; k <= n; k++) {
        InputMode m = kAllInputModes[(at + k) % n];
        if (on(m) && m != mode) return m;
    }
    return mode == InputMode::English ? InputMode::Hans : InputMode::English;
}

const char* inputModeName(InputMode m) {
    static const char* names[] = {"中文简体", "中文繁体", "日文", "英文", "韩文", "俄文", "越南文", "泰文", "西班牙文", "法文", "德文", "葡萄牙文"};
    return names[int(m)];
}

void ImeCore::fillModes(PanelModel& m) const {
    if (prefs.inputModes.size() < 2) return;
    for (InputMode x : kAllInputModes)
        if (std::find(prefs.inputModes.begin(), prefs.inputModes.end(), inputModeTag(x)) != prefs.inputModes.end())
            m.modes.push_back(inputModeTag(x));
    m.currentMode = inputModeTag(mode);
}

void ImeCore::switchMode(InputMode m) {
    shiftAlone_ = false;
    english = false;
    if (m == mode) { render(); return; }
    deadKey_ = 0;   // 葡萄牙文按了死键还没打字母：不要了
    const char* name = inputModeName(m);   // 光标旁短暂显示换到的语言（连按时同一个提示换字）
    if (busy_) {
        mode = m;
        emit(Op::Bubble, name);
        render();
        return;
    }
    if (converting()) endConversion(false);
    if (buffering()) {   // 翻译、润色状态：攒着的句子不动，打到一半的先按原来的语言选完
        flushPinyin();
        ja_ = RomajiState();
        jaSegments_.clear();
        word_.keys.clear();
        mode = m;
        emit(Op::Bubble, name);
        render();
        return;
    }
    // 打到一半：已经选好的词先上屏，还没选的字母按新语言重新读
    std::string done, letters;
    if (!pinyin_.empty() || !picked_.empty()) {
        for (const auto& c : picked_) done += out(c.word);
        if (WordLang wl; wordLangOf(mode, wl)) {
            // 越南文、西法德葡按的就是字母：按新语言重新读；俄 韩 泰打出来的字照原样上屏
            bool ascii = wl == WordLang::Vietnamese || wl == WordLang::Spanish || wl == WordLang::French || wl == WordLang::German ||
                         wl == WordLang::Portuguese || wl == WordLang::English;
            if (ascii) letters = fromU32(word_.keys);
            else done += pinyin_;
            word_.keys.clear();
        } else if (jaMode()) {
            if (jaRawOk_ && picked_.empty()) letters = jaRaw_;
            else done += ja_.committed();   // 罗马字原样不知道了：假名上屏
        } else {
            letters = rawPinyin();
        }
        pinyin_.clear();
        ja_ = RomajiState();
        jaSegments_.clear();
        picked_.clear();
        groupInput_.clear();
        candidates_.clear();
        tokens_.clear();
        display_.clear();
        page_ = highlight_ = 0;
        if (!done.empty()) commit(done);
    }
    mode = m;
    emit(Op::Bubble, name);
    if (letters.empty()) { render(); return; }
    if (WordLang wl; wordLangOf(m, wl)) {
        // 打错了语言（ghbdtn）：字母按新语言的键位重新读（привет）
        word_.lang = wl;
        word_.keys.clear();
        for (char c : letters) {
            char32_t ch = (unsigned char)c;
            char32_t x = physicalKey(wl, ch, ch >= 'A' && ch <= 'Z');
            if (x && isWordLetter(wl, x)) word_.keys += x;
        }
        wordUpdate();
    } else if (m == InputMode::English) {
        commit(letters);
        render();
    } else if (m == InputMode::Japanese) {
        jaRaw_.clear();
        jaRawOk_ = true;
        for (char c : letters) {
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '\'') {
                jaRaw_ += c;
                ja_.feed(c);
            }
        }
        pinyin_ = ja_.display();
        update();
    } else {
        for (char c : letters)
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) pinyin_ += char(c >= 'A' && c <= 'Z' ? c + 32 : c);
        update();
    }
}

void ImeCore::toggleEnglish() {
    shiftAlone_ = false;
    english = !english;
    if (english && composing()) {
        // 打到一半按 Shift：打的字母原样上屏（微软拼音）；日文是罗马字，变换中的上屏转好的
        if (converting()) endConversion(true);
        if (!letters_.empty()) finishLetters("");
        std::string raw = rawLetters();
        if (!raw.empty() && picked_.empty() && sentence_.empty() && !buffering()) {
            reset();
            commit(raw);
        } else if (composing()) {
            commitEverything(true);
        }
    }
    emit(Op::Bubble, english ? "英" : "中");
}

bool ImeCore::enter() {
    if (holding_) {
        flushPinyin();
        std::string s = sentence_;
        const bool polished = hasBeforePolish_;
        endHolding();
        if (s.empty()) render(); else commit(s);
        if (polished && !s.empty()) emitMeaning(s, polishedLanguage(s));   // Alt+` 润色出来的不是母语：也显示意思
        return true;
    }
    if (pinyin_.empty() && picked_.empty()) return false;
    // 回车：打的字母原样上屏（和搜狗一样）；日文是打的假名原样上屏
    std::string text;
    for (const auto& c : picked_) text += out(c.word);
    commit(text + rawPinyin());
    return true;
}

/// 0.8.12 Tab 还给原生习惯（用户：「删掉 Tab 翻译」，翻译只用 翻译键）：
/// 中文、日文有候选时 Tab = 下一个候选、⇧Tab = 上一个（微软拼音、Google / 微软日文输入法；日文变换时在 conversionKey 里）；
/// 英文和一个词一个词打的语言（系统输入法没有候选）：正在打的词原样上屏，Tab 照常给程序（表单里跳到下一格）；
/// 没在打字：交给程序。润色后留在下划线里的整句：Tab 不做别的（回车上屏、Esc 改回）
bool ImeCore::tabKey(const Key& k, KeyResult& result) {
    if (!composing()) return false;   // 没在打字：Tab 照常给程序（result 不动）
    result = KeyResult::Eaten;
    if (wordMode() && !pinyin_.empty()) {
        wordRaw();
        run_.clear();
        result = KeyResult::PassAfter;
        return true;
    }
    if (!pinyin_.empty() && !candidates_.empty()) moveHighlight(k.shift ? -1 : 1);
    return true;
}

std::string ImeCore::modeLanguage() const {
    switch (mode) {
    case InputMode::Hant: return "zh-Hant";
    case InputMode::Japanese: return "ja";
    case InputMode::English: return "en";
    case InputMode::Hans: return "zh";
    default: return inputModeTag(mode);   // ko ru vi th es fr de
    }
}

std::string ImeCore::favoriteFor(const std::string& own, bool reading) const {
    auto it = prefs.favorites.find(own);
    if (it != prefs.favorites.end() && !it->second.empty() && it->second != own) return it->second;
    // 0.7.7（用户：快捷键直接写在语言后面）：常用 = 键号最小、和这段字不是同一种语言的那个（hotkeyTargets 已按键排好：
    // Alt+1…9、别的键、没有键）。用户的情况：打中文 → 日文，打日文 → 中文，打英文 → 中文
    const bool zhOwn = own.rfind("zh", 0) == 0;
    for (const auto& c : prefs.hotkeyTargets)
        if (c != own && !(zhOwn && c.rfind("zh", 0) == 0)) {
            // 选中的外文译成中文时，用「选中外文译成」选的简体 / 繁体
            if (reading && c.rfind("zh", 0) == 0 && !prefs.meaningLanguage.empty()) return prefs.meaningLanguage;
            return c;
        }
    if (!zhOwn) return prefs.meaningLanguage.empty() ? std::string("zh") : prefs.meaningLanguage;
    return "";
}

std::vector<std::string> ImeCore::hotkeyList(const std::string& own, bool reading) const {
    std::vector<std::string> out;
    const std::string fav = favoriteFor(own, reading);
    if (!fav.empty()) out.push_back(fav);
    for (const auto& c : prefs.hotkeyTargets)
        if (c != own && c != fav) out.push_back(c);
    return out;
}

/// 候选条、按钮条上的「译成X」「回复对方（X）」按钮：点了 = 按这种语言的 翻译键（TSF 那层按 id 里的语言找键号）。
/// 15 分钟内选过 / 拷过对方的话：按钮写「回复对方」，语言用对方的；不然是「常用」（键号最小、不是这段字的语言）
PanelAction ImeCore::translateAction(const std::string& own) const {
    const std::string& p = prefs.partnerLanguage;
    const bool samePartner = p == own || (own.rfind("zh", 0) == 0 && p.rfind("zh", 0) == 0);
    const bool reply = prefs.replyFresh && !p.empty() && !samePartner;
    const std::string lang = reply ? p : favoriteFor(own, true);
    if (lang.empty()) return PanelAction();
    std::string key;
    for (size_t i = 0; i < prefs.hotkeyTargets.size() && i < prefs.hotkeyKeys.size(); i++)
        if (prefs.hotkeyTargets[i] == lang) { key = prefs.hotkeyKeys[i]; break; }
    return {"translate:" + lang, reply ? "回复对方（" + languageLabel(lang) + "）" : "译成" + languageLabel(lang), key};
}

/// 翻译快捷键 Alt+1…9（译成设置里勾的第几种语言，马上译）、润色快捷键 Alt+`（用上次的风格马上润色）。
/// 没在打字、也没有刚打的 / 选中的字：原样给程序。这个数字对应的就是这段字本身的语言：不译（没在打字时也原样给程序）
KeyResult ImeCore::hotkeyAction(const Key& k) {
    const bool had = composing();
    if (!had && !canReclaim()) return KeyResult::Pass;
    if (k.kind == Key::Polish) {
        if (!buffering()) reclaimRun();
        if (target_.empty()) holding_ = true;
        flushPinyin();
        if (trim(sentence_).empty()) {
            if (target_.empty()) endHolding();
            render();
            return KeyResult::Eaten;
        }
        // Alt+` 按设置里的说话风格润色（和 Mac 一样）；0.8.2 起这是唯一的润色入口（⇧Tab 的七种风格选单删了）
        const PolishStyleInfo* ws = &kWritingStyles[0];
        for (const auto& st : kWritingStyles)
            if (prefs.writingStyle == st.id) ws = &st;
        startPolishWith(std::string("w:") + ws->id, ws->label);
        return KeyResult::Eaten;
    }
    const size_t n = size_t(k.ch);
    std::string own;
    if (!had && reclaimSelection_) own = detectLanguage(reclaimText_);
    else if (had && !sourceLang_.empty()) own = sourceLang_;
    if (own.empty()) own = modeLanguage();
    // 0.7.7：键跟着语言走（TSF 把按的键换成第几个，hotkeyTargets 就是那张表）；n = 0 = 译成常用（双击 Ctrl）
    const std::string lang = n == 0 ? favoriteFor(own, true)
                           : n <= prefs.hotkeyTargets.size() ? prefs.hotkeyTargets[n - 1] : std::string();
    if (lang.empty() || lang == own) {
        if (!had) return KeyResult::Pass;
        if (!lang.empty()) emit(Op::Bubble, "已经是" + languageLabel(lang));   // 正在打字：吃掉这个键，告诉一声
        render();
        return KeyResult::Eaten;
    }
    if (target_.empty() && !holding_) reclaimRun();
    target_ = lang;
    flushPinyin();
    if (trim(sentence_).empty()) {
        target_.clear();
        endHolding();
        render();
        return KeyResult::Eaten;
    }
    startTranslation();
    return KeyResult::Eaten;
}

void ImeCore::startPolishWith(const std::string& requestStyle, const std::string& label) {
    std::string original = hasBeforePolish_ ? beforePolish_ : sentence_;
    std::string text = trim(original);
    if (text.empty()) { render(); return; }
    busy_ = true;
    busyText_ = "正在润色成「" + label + "」…";
    polishLabel_ = label;
    requestKind_ = "polish";
    pendingTranslation_ = original;   // 润色完记下原文，Esc 能改回
    Op op{Op::Request, text, "polish", requestStyle};
    op.id = ++requestId_;
    emit(op);
    render();
}

// MARK: - ` 表情包

bool ImeCore::makeStickers() {
    if (!composing() && reclaimSelection_ && canReclaim()) {
        // 选中的一段做表情包：字留在文档里，不拿回下划线
        std::string mood = trim(reclaimText_);
        std::string lang = !prefs.tabOrder.empty() ? prefs.tabOrder[0] : "en";
        reclaimText_.clear();
        reclaimSelection_ = false;
        Op op{Op::Request, mood, "sticker", lang};
        op.id = ++requestId_;
        emit(op);
        return true;
    }
    if (!buffering()) reclaimRun();
    if (target_.empty()) holding_ = true;
    flushPinyin();
    std::string mood = trim(sentence_);
    std::string lang = !target_.empty() ? target_ : (!prefs.tabOrder.empty() ? prefs.tabOrder[0] : "en");
    sentence_.clear();
    target_.clear();
    endHolding();
    render();
    if (!mood.empty()) {
        Op op{Op::Request, mood, "sticker", lang};
        op.id = ++requestId_;
        emit(op);
    }
    return true;
}

bool ImeCore::space() {
    if (wordMode() && !pinyin_.empty()) {   // 上屏高亮的（会纠正就是纠正）+ 空格
        int i = page_ * kPageSize + highlight_;
        wordFinish(i < int(candidates_.size()) ? candidates_[i].word : pinyin_, " ");
        return true;
    }
    // 日文：空格 = 变换（整句分成几段，←→ 换段改词，回车上屏）；已经用 ←→ 挑了别的候选就按挑的选
    if (jaMode() && !pinyin_.empty() && page_ == 0 && highlight_ == 0 && startConversion()) return true;
    if (!pinyin_.empty()) {
        if (candidates_.empty()) commitEverything(true);
        else pick(page_ * kPageSize + highlight_);
        return true;
    }
    if (buffering()) {
        sentence_ += jaMode() ? "　" : " ";
        render();
        return true;
    }
    // 日文：没在打字时空格是全角空格（微软日文、苹果日文的默认）
    if (jaMode() && !english && !plainField) {
        commit("　");
        return true;
    }
    return false;
}

bool ImeCore::backspace() {
    if (wordMode() && !pinyin_.empty()) {   // 退一个键（越南文退一个按键重新算，韩文退一个字母）
        if (!word_.keys.empty()) word_.keys.pop_back();
        wordUpdate();
        return true;
    }
    if (jaMode() && (!pinyin_.empty() || !picked_.empty())) {
        if (!picked_.empty()) {   // 已经选了前半段：退回到选词之前
            ja_ = jaGroup_;
            picked_.clear();
            jaSegments_.clear();
        } else {
            ja_.deleteBackward();
            jaRawOk_ = false;
        }
        pinyin_ = ja_.display();
        update();
        return true;
    }
    if (!pinyin_.empty() || !picked_.empty()) {
        if (!picked_.empty()) {   // 已经选了前半段：退回到选词之前
            pinyin_ = groupInput_;
            picked_.clear();
            groupInput_.clear();
        } else {
            pinyin_.pop_back();
        }
        update();
        return true;
    }
    if (buffering()) {
        if (sentence_.empty()) { target_.clear(); endHolding(); }
        else popLastChar(sentence_);
        render();
        return true;
    }
    return false;
}

bool ImeCore::escape() {
    if (!pinyin_.empty() || !picked_.empty()) {
        ja_ = RomajiState();
        jaSegments_.clear();
        pinyin_.clear();
        picked_.clear();
        groupInput_.clear();
        update();
        return true;
    }
    if (hasBeforePolish_) {   // 润色得不满意：改回原来打的
        sentence_ = beforePolish_;
        hasBeforePolish_ = false;
        polishedStyle_.clear();
        render();
        return true;
    }
    if (buffering()) {   // 不翻译了：已经打好的中文照常上屏
        target_.clear();
        endHolding();
        std::string s = sentence_;
        sentence_.clear();
        if (s.empty()) render(); else commit(s);
        return true;
    }
    return false;
}

void ImeCore::endHolding() {
    holding_ = false;
    polishedStyle_.clear();
    hasBeforePolish_ = false;
    beforePolish_.clear();
}

bool ImeCore::moveHighlight(int step) {
    if (pinyin_.empty()) return composing();
    int index = page_ * kPageSize + highlight_ + step;
    if (index < 0 || index >= int(candidates_.size())) return true;
    page_ = index / kPageSize;
    highlight_ = index % kPageSize;
    render();
    return true;
}

bool ImeCore::turnPage(int step) {
    if (pinyin_.empty()) return composing();
    int pages = std::max(1, (int(candidates_.size()) + kPageSize - 1) / kPageSize);
    int p = page_ + step;
    if (p < 0 || p >= pages) return true;
    page_ = p;
    highlight_ = 0;
    render();
    return true;
}

// MARK: - 字母原样

std::string ImeCore::rawLetters() const {
    if (jaMode()) return jaRawOk_ ? jaRaw_ : "";
    if (mode == InputMode::Hans || mode == InputMode::Hant) return rawPinyin();
    return "";
}

void ImeCore::finishLetters(const std::string& trailing) {
    std::string text;
    for (const auto& c : picked_) text += out(c.word);
    text += letters_;
    letters_.clear();
    picked_.clear();
    groupInput_.clear();
    if (buffering()) {
        sentence_ += text + trailing;
        render();
    } else {
        commit(text + trailing);
        render();
    }
}

bool ImeCore::lettersKey(const Key& k, KeyResult& result) {
    result = KeyResult::Eaten;
    switch (k.kind) {
    case Key::Char:
        if ((k.ch >= 'a' && k.ch <= 'z') || (k.ch >= 'A' && k.ch <= 'Z') || (k.ch >= '0' && k.ch <= '9') || k.ch == '-' || k.ch == '_' ||
            k.ch == '.' || k.ch == '@') {
            letters_ += toUtf8(k.ch);
            render();
            return true;
        }
        finishLetters("");
        return false;   // 别的字（标点）照常处理
    case Key::Backspace:
        popLastChar(letters_);
        render();
        return true;
    case Key::Enter:
        finishLetters("");
        return true;
    case Key::Space:
        if (buffering()) { finishLetters(" "); return true; }
        finishLetters("");
        result = KeyResult::PassAfter;   // 上屏后空格照常打出去（英文词后面的空格）
        passThrough(" ");
        return true;
    case Key::Escape:
        letters_.clear();
        render();
        return true;
    case Key::Tab:
    case Key::Translate:
    case Key::Polish:
        finishLetters("");
        return false;
    default:
        return true;
    }
}

// MARK: - 日文 F6–F10（照微软日文输入法）

namespace {
std::string halfKatakana(const std::string& kata) {
    static const char* full[] = {"ァ","ア","ィ","イ","ゥ","ウ","ェ","エ","ォ","オ","カ","ガ","キ","ギ","ク","グ","ケ","ゲ","コ","ゴ",
        "サ","ザ","シ","ジ","ス","ズ","セ","ゼ","ソ","ゾ","タ","ダ","チ","ヂ","ッ","ツ","ヅ","テ","デ","ト","ド",
        "ナ","ニ","ヌ","ネ","ノ","ハ","バ","パ","ヒ","ビ","ピ","フ","ブ","プ","ヘ","ベ","ペ","ホ","ボ","ポ",
        "マ","ミ","ム","メ","モ","ャ","ヤ","ュ","ユ","ョ","ヨ","ラ","リ","ル","レ","ロ","ヮ","ワ","ヲ","ン","ヴ","ー","、","。","「","」","・"};
    static const char* half[] = {"ｧ","ｱ","ｨ","ｲ","ｩ","ｳ","ｪ","ｴ","ｫ","ｵ","ｶ","ｶﾞ","ｷ","ｷﾞ","ｸ","ｸﾞ","ｹ","ｹﾞ","ｺ","ｺﾞ",
        "ｻ","ｻﾞ","ｼ","ｼﾞ","ｽ","ｽﾞ","ｾ","ｾﾞ","ｿ","ｿﾞ","ﾀ","ﾀﾞ","ﾁ","ﾁﾞ","ｯ","ﾂ","ﾂﾞ","ﾃ","ﾃﾞ","ﾄ","ﾄﾞ",
        "ﾅ","ﾆ","ﾇ","ﾈ","ﾉ","ﾊ","ﾊﾞ","ﾊﾟ","ﾋ","ﾋﾞ","ﾋﾟ","ﾌ","ﾌﾞ","ﾌﾟ","ﾍ","ﾍﾞ","ﾍﾟ","ﾎ","ﾎﾞ","ﾎﾟ",
        "ﾏ","ﾐ","ﾑ","ﾒ","ﾓ","ｬ","ﾔ","ｭ","ﾕ","ｮ","ﾖ","ﾗ","ﾘ","ﾙ","ﾚ","ﾛ","ﾜ","ﾜ","ｦ","ﾝ","ｳﾞ","ｰ","､","｡","｢","｣","･"};
    std::string out;
    size_t i = 0;
    while (i < kata.size()) {
        size_t len = 1;
        unsigned char c = (unsigned char)kata[i];
        if (c >= 0xF0) len = 4; else if (c >= 0xE0) len = 3; else if (c >= 0xC0) len = 2;
        std::string ch = kata.substr(i, len);
        bool done = false;
        for (size_t k = 0; k < sizeof(full) / sizeof(full[0]); k++)
            if (ch == full[k]) { out += half[k]; done = true; break; }
        if (!done) out += ch;
        i += len;
    }
    return out;
}
std::string fullWidth(const std::string& ascii) {
    std::string out;
    for (unsigned char c : ascii) {
        if (c > 0x20 && c < 0x7F) out += toUtf8(char32_t(c) + 0xFEE0);
        else if (c == ' ') out += "　";
        else out += char(c);
    }
    return out;
}
}  // namespace

bool ImeCore::jaForm(int f) {
    if (f < 6 || f > 10) return false;
    if (dry_) return true;
    const RomajiState src = converting() ? convFrom_ : ja_;
    std::vector<std::string> chars = src.reading();
    if (chars.empty()) return false;
    std::string hira;
    for (const auto& c : chars) hira += c;
    std::string raw = jaRawOk_ ? jaRaw_ : "";
    std::string lower = raw, upper = raw, cap = raw;
    for (auto& c : upper) if (c >= 'a' && c <= 'z') c = char(c - 32);
    if (!cap.empty() && cap[0] >= 'a' && cap[0] <= 'z') cap[0] = char(cap[0] - 32);
    std::vector<std::string> forms;
    switch (f) {
    case 6: forms = {hira}; break;
    case 7: forms = {toKatakana(hira)}; break;
    case 8: forms = {halfKatakana(toKatakana(hira))}; break;
    case 9: if (!raw.empty()) forms = {fullWidth(lower), fullWidth(upper), fullWidth(cap)}; break;
    case 10: if (!raw.empty()) forms = {lower, upper, cap}; break;
    }
    if (forms.empty()) return true;
    // 再按一次同一个键：小写 → 大写 → 首字母大写（F9、F10）
    size_t turn = 0;
    if (converting() && convSegs_.size() == 1) {
        auto it = std::find(forms.begin(), forms.end(), convText());
        if (it != forms.end()) turn = size_t(it - forms.begin() + 1) % forms.size();
    }
    // 变换成一段：回车上屏，Esc 回到假名
    ja_ = src;
    convFrom_ = src;
    convChars_ = chars;
    convSegs_.clear();
    ConvSeg seg;
    seg.start = 0;
    seg.length = int(chars.size());
    seg.cands = {forms[turn]};
    for (const auto& w : {hira, toKatakana(hira), halfKatakana(toKatakana(hira)), lower, fullWidth(lower)})
        if (!w.empty() && std::find(seg.cands.begin(), seg.cands.end(), w) == seg.cands.end()) seg.cands.push_back(w);
    convSegs_.push_back(seg);
    convFocus_ = 0;
    convResized_ = false;
    render();
    return true;
}

// MARK: - 日文变换（文节）

namespace {
std::string joinChars(const std::vector<std::string>& v, int from, int count) {
    std::string s;
    for (int i = from; i < from + count && i < int(v.size()); i++) s += v[i];
    return s;
}
}  // namespace

std::string ImeCore::convText() const {
    std::string t;
    for (const auto& seg : convSegs_)
        if (!seg.cands.empty()) t += seg.cands[seg.choice];
    return t;
}

void ImeCore::convFill(ConvSeg& seg, const std::string& best) {
    std::vector<std::string> r(convChars_.begin() + seg.start, convChars_.begin() + seg.start + seg.length);
    const std::string reading = joinChars(convChars_, seg.start, seg.length);
    const JapaneseMemory* mem = jaMemory && engine_.options.learn ? jaMemory : nullptr;
    std::vector<std::string> list;
    if (mem) list = mem->exactly(reading);   // 这个读音以前选过的写法排最前
    if (!best.empty()) list.push_back(best);
    std::vector<std::string> more;
    if (japanese) more = japanese->segmentCandidates(r, mem);
    else more = {reading, toKatakana(reading)};
    // 系统自带的日文转换（微软日文输入法）：自己词库没有的词也能出，排第 2 个
    if (systemJapanese && r.size() >= 2) {
        std::string sys = systemJapanese(reading);
        if (!sys.empty() && sys != reading) more.insert(more.begin() + std::min<size_t>(1, more.size()), sys);
    }
    list.insert(list.end(), more.begin(), more.end());
    seg.cands.clear();
    std::set<std::string> seen;
    for (auto& w : list)
        if (!w.empty() && seen.insert(w).second) seg.cands.push_back(std::move(w));
    if (seg.cands.empty()) seg.cands.push_back(reading);
    // 表情：第一个写法（或读音）有表情就放在第 2、3 个
    if (prefs.emoji) {
        std::vector<std::string> e = emojisFor(seg.cands[0]);
        if (e.empty()) e = emojisFor(reading);
        for (size_t i = 0; i < e.size(); i++)
            if (std::find(seg.cands.begin(), seg.cands.end(), e[i]) == seg.cands.end())
                seg.cands.insert(seg.cands.begin() + std::min<size_t>(1 + i, seg.cands.size()), e[i]);
    }
    seg.choice = 0;
}

bool ImeCore::startConversion() {
    if (!jaMode() || pinyin_.empty() || busy_) return false;
    std::vector<std::string> chars = ja_.reading();
    if (!ja_.tail.empty() && ja_.tail != "n")   // 还没凑成假名的字母原样
        for (char c : ja_.tail) chars.push_back(std::string(1, c));
    if (chars.empty()) return false;
    if (dry_) return true;
    convFrom_ = ja_;
    convChars_ = chars;
    convSegs_.clear();
    convFocus_ = 0;
    convResized_ = false;
    const int n = int(chars.size());
    const std::string whole = joinChars(chars, 0, n);
    const JapaneseMemory* mem = jaMemory && engine_.options.learn ? jaMemory : nullptr;
    // 整句以前选过的写法、读音整个对上的常用说法（こんにちわ → こんにちは）：整句一段
    std::string fixed;
    if (mem && !mem->exactly(whole).empty()) fixed = mem->exactly(whole)[0];
    else if (japanese)
        for (const auto& [r, w] : japanese->phraseMatches(whole, n, 3))
            if (r == whole) { fixed = w; break; }
    if (!fixed.empty()) {
        ConvSeg seg;
        seg.start = 0;
        seg.length = n;
        convFill(seg, fixed);
        convSegs_.push_back(std::move(seg));
    } else {
        std::vector<JapaneseEngine::Segment> segs;
        if (japanese) segs = japanese->segments(chars, mem);
        if (segs.empty()) segs.push_back({0, n, whole});
        for (const auto& x : segs) {
            ConvSeg seg;
            seg.start = x.start;
            seg.length = x.length;
            convFill(seg, x.surface);
            convSegs_.push_back(std::move(seg));
        }
    }
    page_ = highlight_ = 0;
    render();
    return true;
}

void ImeCore::convResegmentFrom(int index) {
    int from = index < 1 ? 0 : convSegs_[index - 1].start + convSegs_[index - 1].length;
    convSegs_.resize(std::max(0, index));
    const int n = int(convChars_.size());
    if (from >= n) return;
    std::vector<std::string> rest(convChars_.begin() + from, convChars_.end());
    const JapaneseMemory* mem = jaMemory && engine_.options.learn ? jaMemory : nullptr;
    std::vector<JapaneseEngine::Segment> segs;
    if (japanese) segs = japanese->segments(rest, mem);
    if (segs.empty()) segs.push_back({0, n - from, joinChars(convChars_, from, n - from)});
    for (const auto& x : segs) {
        ConvSeg seg;
        seg.start = from + x.start;
        seg.length = x.length;
        convFill(seg, x.surface);
        convSegs_.push_back(std::move(seg));
    }
}

bool ImeCore::focusSegment(int i) {
    if (!converting()) return false;
    convFocus_ = std::clamp(i, 0, int(convSegs_.size()) - 1);
    render();
    return true;
}

bool ImeCore::resizeSegment(int step) {
    if (!converting()) return false;
    if (dry_) return true;
    ConvSeg& seg = convSegs_[convFocus_];
    const int n = int(convChars_.size());
    int len = seg.length + step;
    if (len < 1 || seg.start + len > n) return true;
    seg.length = len;
    convFill(seg);
    seg.touched = true;
    convResized_ = true;
    convResegmentFrom(convFocus_ + 1);
    render();
    return true;
}

void ImeCore::endConversion(bool finish) {
    if (!converting()) return;
    const std::string text = convText();
    if (jaLearning()) {
        bool changed = convResized_, emoji = false;
        for (const auto& seg : convSegs_) {
            if (!seg.touched) continue;
            changed = true;
            if (isEmojiCandidate(seg.cands[seg.choice])) { emoji = true; continue; }   // 表情不记
            jaMemory->learn(joinChars(convChars_, seg.start, seg.length), seg.cands[seg.choice]);
        }
        // 改过的一句整句也记住：下次同样的读音一下就对
        if (changed && !emoji && convSegs_.size() >= 2) jaMemory->learn(joinChars(convChars_, 0, int(convChars_.size())), text);
    }
    if (picked_.empty()) { jaGroup_ = convFrom_; jaSegments_.clear(); }
    Candidate c;
    c.word = text;
    c.consumesAll = true;
    picked_.push_back(c);
    jaRawOk_ = false;
    ja_ = RomajiState();
    pinyin_.clear();
    display_.clear();
    candidates_.clear();
    convSegs_.clear();
    convChars_.clear();
    letters_.clear();
    rawIndex_ = -1;
    page_ = highlight_ = 0;
    if (finish) finishGroup();
}

void ImeCore::cancelConversion() {
    if (!converting()) return;
    ja_ = convFrom_;
    convSegs_.clear();
    convChars_.clear();
    pinyin_ = ja_.display();
    update();
}

bool ImeCore::conversionKey(const Key& k, KeyResult& result) {
    result = KeyResult::Eaten;
    if (dry_ && k.kind != Key::Char && k.kind != Key::Tab && k.kind != Key::Enter) return true;
    ConvSeg& seg = convSegs_[convFocus_];
    const int count = int(seg.cands.size());
    auto choose = [&](int i) {
        if (i < 0 || i >= count) return;
        if (i != seg.choice) seg.touched = true;
        seg.choice = i;
        render();
    };
    switch (k.kind) {
    case Key::Space:
    case Key::Down:
        choose((seg.choice + (k.shift ? count - 1 : 1)) % count);
        return true;
    case Key::Up:
        choose((seg.choice + count - 1) % count);
        return true;
    case Key::PageDown:
    case Key::PageUp: {
        int page = seg.choice / kPageSize + (k.kind == Key::PageDown ? 1 : -1);
        if (page >= 0 && page * kPageSize < count) choose(page * kPageSize);
        return true;
    }
    case Key::Left:
    case Key::Right:
        if (k.shift) return resizeSegment(k.kind == Key::Left ? -1 : 1);
        focusSegment(convFocus_ + (k.kind == Key::Left ? -1 : 1));
        return true;
    case Key::Enter:
        if (dry_) return true;
        endConversion(true);
        return true;
    case Key::Escape:
    case Key::Backspace:
        cancelConversion();
        return true;
    case Key::Char:
        if (k.ch >= '1' && k.ch <= '9') {
            choose(seg.choice / kPageSize * kPageSize + int(k.ch - '1'));
            return true;
        }
        if (k.ch == '[' || k.ch == ']' || k.ch == '=') {
            int page = seg.choice / kPageSize + (k.ch == '[' ? -1 : 1);
            if (page >= 0 && page * kPageSize < count) choose(page * kPageSize);
            return true;
        }
        // 接着打字：变换好的先上屏（和微软日文输入法一样）；标点、` 等交给平常的处理（会接着选完）
        if (dry_) return false;
        endConversion((k.ch >= 'a' && k.ch <= 'z') || (k.ch >= 'A' && k.ch <= 'Z'));
        return false;
    case Key::Tab:   // 0.8.12：Tab / ⇧Tab = 这段的下一个 / 上一个候选（Google、微软日文输入法），不再触发翻译
        choose((seg.choice + (k.shift ? count - 1 : 1)) % count);
        return true;
    case Key::Translate:
    case Key::Polish:
        if (!dry_) endConversion(false);
        return false;
    case Key::Function:
        jaForm(int(k.ch));
        return true;
    default:
        return true;
    }
}

// MARK: - 选词

void ImeCore::update() {
    if (wordMode()) {
        if (pinyin_.empty()) word_.keys.clear();
        wordUpdate();
        return;
    }
    page_ = 0;
    highlight_ = 0;
    if (pinyin_.empty()) {
        ja_ = RomajiState();
        candidates_.clear();
        tokens_.clear();
        display_.clear();
        if (!picked_.empty()) { finishGroup(); return; }
    } else if (jaMode()) {
        static const JapaneseEngine noDictionary;
        tokens_.clear();
        display_ = ja_.display();
        candidates_.clear();
        jaReadings_.clear();
        auto reading = ja_.reading();
        if (!reading.empty()) {
            const bool remember = jaMemory && engine_.options.learn;
            auto cands = (japanese ? *japanese : noDictionary).candidates(reading, 60, remember ? jaMemory : nullptr);
            const int n = int(reading.size());
            // 排序（和 Mac 一样）：第一个 = 读音完全一样时选过的 › 读音整个对上的常用说法（こんにちわ → こんにちは）› 引擎的第一个；
            // 接着是选过的更长的词、常用说法的整句推荐（ありが → ありがとうございます），最后是引擎的其他候选
            {
                std::string whole;
                for (const auto& r : reading) whole += r;
                std::vector<JapaneseEngine::Candidate> sys;
                std::vector<std::string> exact;
                std::vector<std::pair<std::string, std::string>> longer;
                if (systemJapanese && n >= 2) {
                    std::string s = systemJapanese(whole);
                    if (!s.empty() && s != whole) sys.push_back({s, n, ""});
                }
                if (remember) {
                    exact = jaMemory->exactly(whole);
                    longer = jaMemory->startingWith(whole);
                }
                if (japanese) cands = japanese->ranked(std::move(cands), whole, n, exact, longer, sys);
            }
            for (const auto& c : cands) {
                Candidate x;
                x.word = c.word;
                x.consumed = c.consumed;
                x.consumesAll = c.consumed >= n && (ja_.tail.empty() || ja_.tail == "n");
                candidates_.push_back(std::move(x));
                std::string r = c.fullReading;
                if (r.empty())
                    for (int i = 0; i < c.consumed && i < n; i++) r += reading[i];
                jaReadings_.push_back(r);
            }
        }
    } else {
        std::string context = picked_.empty() ? "" : picked_.back().word;
        Suggestion s = engine_.suggest(pinyin_, 80, context);
        tokens_ = std::move(s.tokens);
        display_ = std::move(s.display);
        candidates_ = std::move(s.candidates);
    }
    // 表情（照苹果、搜狗、微软拼音）：第一个候选有表情就放在第 2、3 个，和第一个吃掉一样多的字；空格还是第一个
    if (prefs.emoji && !pinyin_.empty() && !candidates_.empty() && (jaMode() || mode == InputMode::Hans || mode == InputMode::Hant)) {
        std::vector<std::string> e = emojisFor(candidates_[0].word);
        if (e.empty() && jaMode() && !jaReadings_.empty()) e = emojisFor(jaReadings_[0]);
        for (size_t i = 0; i < e.size(); i++) {
            Candidate c = candidates_[0];
            c.word = e[i];
            candidates_.insert(candidates_.begin() + 1 + i, c);
            if (jaMode()) jaReadings_.insert(jaReadings_.begin() + std::min<size_t>(1 + i, jaReadings_.size()), jaReadings_.empty() ? "" : jaReadings_[0]);
        }
    }
    // 打的字母原样也是一个候选（第一页最后一个）：型号、邮箱、英文词，点一下或按数字就原样上屏
    rawIndex_ = -1;
    if (!pinyin_.empty() && picked_.empty() && (jaMode() || mode == InputMode::Hans || mode == InputMode::Hant)) {
        std::string raw = rawLetters();
        bool letters = raw.size() >= 2;
        for (char c : raw) letters = letters && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '-' || c == '\'');
        bool dup = false;
        for (const auto& c : candidates_) dup = dup || c.word == raw;
        if (letters && !dup) {
            Candidate c;
            c.word = raw;
            c.consumesAll = true;
            c.consumed = jaMode() ? int(ja_.reading().size()) : int(tokens_.size());
            rawIndex_ = std::min<int>(kPageSize - 1, int(candidates_.size()));
            candidates_.insert(candidates_.begin() + rawIndex_, c);
            if (jaMode()) jaReadings_.insert(jaReadings_.begin() + std::min<size_t>(rawIndex_, jaReadings_.size()), "");
        }
    }
    render();
}

void ImeCore::pick(int index) {
    if (index < 0 || index >= int(candidates_.size())) return;
    Candidate c = candidates_[index];
    if (index == rawIndex_ && !wordMode()) {   // 字母原样：不学、不转换
        rawIndex_ = -1;
        ja_ = RomajiState();
        pinyin_.clear();
        candidates_.clear();
        tokens_.clear();
        display_.clear();
        picked_.push_back(c);
        finishGroup();
        return;
    }
    if (wordMode()) {   // 点、数字选的：这个词 + 空格（泰文不加）
        WordLang wl;
        wordLangOf(mode, wl);
        wordFinish(c.word, spacesBetweenWords(wl) ? " " : "");
        return;
    }
    if (jaMode()) {
        if (picked_.empty()) { jaGroup_ = ja_; jaSegments_.clear(); }
        std::string reading = index < int(jaReadings_.size()) ? jaReadings_[index] : "";
        jaRawOk_ = false;
        const bool emoji = isEmojiCandidate(c.word);   // 表情不记
        if (jaLearning() && !emoji) jaMemory->learn(reading, c.word);
        if (emoji) jaNoSentence_ = true;
        jaSegments_.push_back({reading, c.word});
        picked_.push_back(c);
        ja_.consume(c.consumed);
        if (ja_.empty()) {
            // 分几段转换的一句：整句也记住
            if (jaSegments_.size() >= 2 && jaLearning() && !jaNoSentence_) {
                std::string r, w;
                for (const auto& [sr, sw] : jaSegments_) { r += sr; w += sw; }
                jaMemory->learn(r, w);
            }
            jaSegments_.clear();
            jaNoSentence_ = false;
        }
        pinyin_ = ja_.display();
        update();
        return;
    }
    if (picked_.empty()) groupInput_ = pinyin_;
    if (!dry_ && !isEmojiCandidate(c.word)) engine_.learn(c);   // 表情不记（词、下一个词都不记）
    picked_.push_back(c);
    pinyin_ = c.consumesAll ? "" : engine_.remaining(pinyin_, c.consumed, tokens_);
    update();
}

/// 一段拼音选完：平常直接上屏，翻译状态加进整句
void ImeCore::finishGroup() {
    std::string word;
    for (const auto& c : picked_) word += out(c.word);
    bool hasEmoji = false;
    for (const auto& c : picked_) hasEmoji = hasEmoji || isEmojiCandidate(c.word);
    if (picked_.size() > 1 && !dry_ && !hasEmoji) engine_.learnPhrase(picked_);
    picked_.clear();
    groupInput_.clear();
    candidates_.clear();
    tokens_.clear();
    display_.clear();
    if (buffering()) {
        sentence_ += word;
        hasBeforePolish_ = false;   // 润色完又接着打：就用润色后的
        polishedStyle_.clear();
        render();
    } else {
        commit(word);
    }
}

/// 拼音还没选完时按第一个候选选完（打标点、回车翻译时）
void ImeCore::flushPinyin() {
    if (wordMode()) {   // 打标点、翻译时：高亮的（会纠正就纠正）上屏，不加空格
        if (!pinyin_.empty()) {
            int i = page_ * kPageSize + highlight_;
            wordFinish(i < int(candidates_.size()) ? candidates_[i].word : pinyin_, "");
        }
        return;
    }
    int guard = 0;
    while (!pinyin_.empty() && !candidates_.empty() && guard < 12) {
        pick(0);
        guard++;
    }
    if (!pinyin_.empty()) {   // 没有候选：字母原样
        Candidate raw;
        raw.word = rawPinyin();
        raw.consumesAll = true;
        ja_ = RomajiState();
        pinyin_.clear();
        picked_.push_back(raw);
        finishGroup();
    } else if (!picked_.empty()) {
        finishGroup();
    }
}

std::string ImeCore::rawPinyin() const {
    if (jaMode()) return ja_.committed();
    if (wordMode()) return pinyin_;
    std::string s;
    for (char c : pinyin_) if (c != '\'') s += c;
    return s;
}

std::string ImeCore::takeEverything(bool raw) {
    if (converting()) {
        if (raw) cancelConversion(); else endConversion(false);
    }
    if (!letters_.empty()) {
        Candidate c;
        c.word = letters_;
        c.consumesAll = true;
        picked_.push_back(c);
        letters_.clear();
    }
    std::string text = sentence_;
    for (const auto& c : picked_) text += out(c.word);
    if (raw || candidates_.empty()) {
        text += rawPinyin();
    } else if (!pinyin_.empty()) {
        const Candidate& first = candidates_.front();
        bool whole = jaMode() ? first.consumesAll : first.consumesAll || first.consumed >= int(tokens_.size());
        text += whole ? out(first.word) : rawPinyin();
    }
    if (deadKey_) text += toUtf8(deadKey_);   // 按了死键还没打字母：符号照显示的样子上屏
    reset();
    ops_.clear();
    return text;
}

void ImeCore::commitEverything(bool raw) {
    std::string text = takeEverything(raw);
    if (!text.empty()) commit(text);
}

void ImeCore::reset() {
    if (busy_) { busy_ = false; requestId_++; }
    busyText_.clear();
    partial_.clear();
    errorMessage_.clear();
    pinyin_.clear();
    ja_ = RomajiState();
    jaSegments_.clear();
    word_.keys.clear();
    deadKey_ = 0;
    literal_ = false;
    picked_.clear();
    convSegs_.clear();
    convChars_.clear();
    groupInput_.clear();
    candidates_.clear();
    tokens_.clear();
    display_.clear();
    page_ = highlight_ = 0;
    sentence_.clear();
    target_.clear();
    endHolding();
    render();
}

void ImeCore::commit(const std::string& text, bool partOfRun) {
    if (!text.empty()) {
        emit(Op::Commit, text);
        lastCommitted_ = lastChar(text);
        charBeforeCaret = 0;   // 刚上屏的才是光标前的字
    }
    if (partOfRun && !buffering()) {
        run_ += text;
        if (run_.size() > 1800) run_.clear();
    } else {
        run_.clear();
    }
    pinyin_.clear();
    word_.keys.clear();
    picked_.clear();
    groupInput_.clear();
    candidates_.clear();
    tokens_.clear();
    display_.clear();
    if (!buffering()) sentence_.clear();
    render();
}

// MARK: - 翻译

void ImeCore::startTranslation() {
    if (target_.empty()) return;
    std::string text = trim(sentence_);
    if (text.empty()) { render(); return; }
    busy_ = true;
    busyText_ = "正在译成" + languageLabel(target_) + "…";
    requestKind_ = "translate";
    pendingTranslation_ = text;
    Op op{Op::Request, text, "translate", target_};
    op.id = ++requestId_;
    emit(op);
    render();
}

void ImeCore::cancelRequest() {
    busy_ = false;
    busyText_.clear();
    partial_.clear();
    // 0.8.12：翻译途中按 Esc → 中文留在下划线里（回车上屏、再按 Esc 也上屏、再按快捷键重译）
    if (requestKind_ == "translate" && !target_.empty()) { target_.clear(); holding_ = true; }
    requestId_++;   // 之后回来的结果不要了
    render();
}

void ImeCore::onPartial(unsigned id, const std::string& text) {
    if (!busy_ || id != requestId_ || text == partial_) return;
    partial_ = text;
    render();
}

void ImeCore::onResult(unsigned id, bool ok, const std::string& text) {
    if (!busy_ || id != requestId_) return;
    busy_ = false;
    busyText_.clear();
    partial_.clear();
    if (requestKind_ == "translate") {
        if (!ok) {
            // 0.8.12：没有 Tab 预览了。字留在下划线里：回车上屏原文，或再按一次快捷键重试
            errorMessage_ = text + "。回车上屏原文，或再按一次快捷键";
            target_.clear();
            holding_ = true;
            render();
            return;
        }
        const std::string lang = target_;
        sentence_.clear();
        target_.clear();   // 一句发完就回到打字
        sourceLang_.clear();
        endHolding();
        commit(text, false);
        // 0.8.6：上屏后另找后台把译文翻回母语，浮条显示意思（原来的「已译成X」+ 原文卡片删了）
        emitMeaning(text, lang);
        return;
    }
    // 润色
    if (ok) {
        beforePolish_ = pendingTranslation_;
        hasBeforePolish_ = true;
        polishedStyle_ = polishLabel_;
        sentence_ = text;
    } else {
        errorMessage_ = text;
    }
    render();
}

/// 上屏的是外文（不是母语那一家）且开着「翻译后显示母语意思」：让 TSF 那层去翻回母语
void ImeCore::emitMeaning(const std::string& text, const std::string& lang) {
    if (!prefs.showMeaning || lang.empty() || trim(text).empty()) return;
    const std::string native = prefs.meaningLanguage.empty() ? std::string("zh") : prefs.meaningLanguage;
    const bool sameFamily = lang == native || (lang.rfind("zh", 0) == 0 && native.rfind("zh", 0) == 0);
    if (sameFamily) return;
    emit(Op{Op::Meaning, text, "", lang});
}

/// 润色出来的字是哪种语言：按文字判断；拉丁字母看现在打的语言（打英文就是英文），判断不了给空（不显示）
std::string ImeCore::polishedLanguage(const std::string& text) const {
    std::string d = detectLanguage(text);
    if (d != "latin") return d;
    std::string own = modeLanguage();
    if (own == "en" || own == "es" || own == "fr" || own == "de" || own == "pt" || own == "vi") return own;
    return "en";
}

// MARK: - 显示

void ImeCore::render() {
    std::string marked = sentence_;
    for (const auto& c : picked_) marked += out(c.word);
    marked += !letters_.empty() ? letters_ : converting() ? convText() : display_;
    if (deadKey_) marked += toUtf8(deadKey_);   // 葡萄牙文：按了死键，等下一个字母（像 Mac 显示 ´）
    emit(Op::Compose, marked);
    panel_ = PanelModel();
    if (!composing() && errorMessage_.empty()) return;
    if (deadKey_ && pinyin_.empty() && letters_.empty() && !buffering() && !busy_ && errorMessage_.empty()) return;   // 只有一个死键：不出候选条
    panel_.visible = true;
    panel_.pinyin = wordMode() ? "" : display_;   // 一个词一个词打的语言：第 1 个候选就是打的原样
    // 长句、语音拿回来的一段：候选条上方显示整段（对方 App 的输入框可能只有一行）
    size_t sentenceChars = 0;
    for (unsigned char c : sentence_) sentenceChars += (c & 0xC0) != 0x80;
    if (sentenceChars > 14 || (holding_ && !sentence_.empty())) panel_.sentence = sentence_;
    // 译文一边出一边显示：翻译显示在候选下面，润色直接换掉这段
    if (busy_ && !partial_.empty()) {
        if (requestKind_ == "translate") panel_.preview = partial_ + " …";
        else panel_.sentence = partial_;
    }
    // 正在译（翻译键）：15 分钟内选过 / 拷过对方的话，不管译成哪种都写成回复
    if (!target_.empty())
        panel_.chip = prefs.replyFresh && !prefs.partnerLanguage.empty() ? "回复对方 · " + languageLabel(target_) : "译成" + languageLabel(target_);
    else if (!polishedStyle_.empty()) panel_.chip = "已润色 · " + polishedStyle_;
    else if (holding_ && requestKind_ != "translate") panel_.chip = "润色";
    if (!letters_.empty()) {
        panel_.pinyin.clear();
        panel_.items.push_back(letters_);
        panel_.highlight = 0;
    } else if (converting()) {
        // 变换中：上面一行是分好的几段（能点），下面是正在改的那段的候选
        const ConvSeg& seg = convSegs_[convFocus_];
        panel_.pinyin.clear();
        for (const auto& x : convSegs_) panel_.segments.push_back(x.cands.empty() ? "" : x.cands[x.choice]);
        panel_.focusSegment = convFocus_;
        int page = seg.choice / kPageSize;
        for (int i = page * kPageSize; i < int(seg.cands.size()) && i < (page + 1) * kPageSize; i++) panel_.items.push_back(seg.cands[i]);
        panel_.highlight = seg.choice % kPageSize;
        panel_.page = page;
        panel_.pages = std::max(1, (int(seg.cands.size()) + kPageSize - 1) / kPageSize);
    } else {
        int start = page_ * kPageSize;
        for (int i = start; i < int(candidates_.size()) && i < start + kPageSize; i++)
            panel_.items.push_back(out(candidates_[i].word));
        if (!panel_.items.empty()) panel_.highlight = highlight_;
        panel_.page = page_;
        panel_.pages = std::max(1, (int(candidates_.size()) + kPageSize - 1) / kPageSize);
    }
    // 能点的按钮（快捷键写在按钮上，或鼠标停在按钮上时提示）
    if (!busy_) {
        bool noPinyin = pinyin_.empty() && picked_.empty();
        const PanelAction tr = translateAction(sourceLang_.empty() ? modeLanguage() : sourceLang_);
        if (holding_) {
            panel_.actions.push_back({"send", "上屏", "回车"});
            if (!tr.id.empty()) panel_.actions.push_back(tr);
            if (noPinyin && hasBeforePolish_) panel_.actions.push_back({"cancel", "改回原文", "Esc"});
        } else {
            if (!tr.id.empty()) panel_.actions.push_back(tr);
            panel_.actions.push_back({"polish", "润色", prefs.polishKeyText});
        }
    }
    fillModes(panel_);
    if (!busyText_.empty()) panel_.message = busyText_;
    if (!errorMessage_.empty()) {
        panel_.message = errorMessage_;
        panel_.isError = true;
    }
}

PanelModel ImeCore::idleBar() const {
    PanelModel m;
    if (english || composing() || busy_ || run_.empty() || !errorMessage_.empty()) return m;
    const PanelAction tr = translateAction(modeLanguage());
    if (tr.id.empty()) return m;
    m.visible = true;
    m.actions.push_back(tr);
    m.actions.push_back({"polish", "润色", prefs.polishKeyText});
    fillModes(m);
    return m;
}

PanelModel ImeCore::selectionBar(const std::string& selected) const {
    PanelModel m;
    if (english || composing() || busy_) return m;
    std::string lang = detectLanguage(selected);
    if (lang.empty()) return m;
    m.visible = true;
    // 选中回复：刚选过对方的话，选中的是自己打的回复要点（什么语言都行）→「回复对方（日文）」
    if (prefs.replyFresh && !prefs.partnerLanguage.empty() && ownReplyText(selected, lang)) {
        m.actions.push_back(translateAction(""));   // own 为空 = 一定是回复对方（对方的语言）
        m.actions.push_back({"polish", "润色", prefs.polishKeyText});
        fillModes(m);
        return m;
    }
    // 选中的外文不在这里出按钮（按 翻译键 就行；只读的地方后台程序在旁边弹译文）
    if (lang != "zh") return PanelModel();
    const PanelAction tr = translateAction("zh");
    if (!tr.id.empty()) m.actions.push_back(tr);
    m.actions.push_back({"polish", "润色", prefs.polishKeyText});
    fillModes(m);
    return m;
}

// MARK: - 俄 韩 越 泰 西 法 德 葡

/// 字母 → 加进正在打的词；数字选词（泰文除外）；标点：先上屏高亮的，再打标点（俄文、泰文按键位表）
bool ImeCore::wordChar(const Key& k, WordLang l, KeyResult& result) {
    const bool wasComposing = composing();
    const char32_t ch = k.ch;
    result = KeyResult::Eaten;
    if (k.click) {   // 鼠标点的候选
        deadKey_ = 0;
        if (!pinyin_.empty()) pick(page_ * kPageSize + int(ch - '1'));
        return true;
    }
    if (l == WordLang::Portuguese && deadKeyChar(k, l, result)) return true;
    // 葡萄牙文词中间的连字符（guarda-chuva、diga-me）
    if (l == WordLang::Portuguese && ch == '-' && !pinyin_.empty()) {
        word_.keys += ch;
        wordUpdate();
        return true;
    }
    char32_t mapped = physicalKey(l, ch, k.shift);
    if (!mapped && l == WordLang::English && ch == '\'' && !pinyin_.empty()) mapped = ch;   // don't、I'm：词中间的撇号
    // 拉丁字母的语言（英 西 法 德 葡）：只有空格才纠正拼错。数字、@ _ . / 这些照打的原样上屏，
    // 后面接着的字母也原样打（账号 tank123、邮箱 a.b@gmail.com、网址）——12-13 用户：输账号时联想把字改错了
    const bool latin = l == WordLang::English || l == WordLang::Spanish || l == WordLang::French || l == WordLang::German ||
                       l == WordLang::Portuguese;
    const bool accountMark = (ch >= '0' && ch <= '9') || (ch < 128 && std::string("@_./:\\#+=&%~-").find(char(ch)) != std::string::npos);
    if (latin && literal_ && pinyin_.empty() && !buffering() && mapped && isWordLetter(l, mapped)) {
        lastCommitted_ = ch;
        passThrough(toUtf8(ch));
        result = KeyResult::Pass;
        return true;
    }
    if (mapped && isWordLetter(l, mapped)) {
        if (pinyin_.empty()) word_.keys.clear();
        word_.lang = l;
        word_.keys += mapped;
        wordUpdate();
        return true;
    }
    if (!pinyin_.empty() && digitsPick(l) && !latin && ch >= '1' && ch <= '9') {
        pick(page_ * kPageSize + int(ch - '1'));
        return true;
    }
    if (latin && (ch == ',' || ch == '!' || ch == '?' || ch == ';')) {
        flushPinyin();   // 句子里的标点：和空格一样纠正（账号、邮箱、网址里没有这几个）
    } else if (latin) {
        if (!pinyin_.empty()) wordRaw();   // 点、数字、@ _ - /：打的词原样上屏，不纠正
        if (accountMark && !buffering()) literal_ = true;
    } else {
        flushPinyin();
    }
    const std::string out = toUtf8(mapped ? mapped : ch);
    if (buffering()) {
        hasBeforePolish_ = false;
        polishedStyle_.clear();
        sentence_ += out;
        render();
        return true;
    }
    if (mapped && mapped != ch) {   // 俄文键盘的 / 是句号这些：换成这种语言的字
        commit(out);
        return true;
    }
    lastCommitted_ = ch;
    passThrough(out);
    result = wasComposing ? KeyResult::PassAfter : KeyResult::Pass;
    return true;
}

/// 葡萄牙文的死键（Windows「美式键盘 - 国际」）：' ` ~ ^ " 先等下一个键。
/// 下一个是能组的字母 → 带符号的字母（' a = á，~ a = ã，' c = ç，⇧ 是大写）；组不成 → 符号 + 这个键（照常处理）
bool ImeCore::deadKeyChar(const Key& k, WordLang l, KeyResult& result) {
    const char32_t ch = k.ch;
    if (deadKey_) {
        const char32_t mark = deadKey_;
        deadKey_ = 0;
        if (char32_t c = deadKeyCompose(mark, ch)) {
            if (pinyin_.empty()) word_.keys.clear();
            word_.lang = l;
            word_.keys += c;
            wordUpdate();
            result = KeyResult::Eaten;
            return true;
        }
        placeDeadMark(mark);   // 这个键接着照常处理（又是死键就再等）
    }
    if (isDeadKey(ch)) {
        deadKey_ = ch;
        render();
        result = KeyResult::Eaten;
        return true;
    }
    return false;
}

void ImeCore::placeDeadMark(char32_t mark) {
    if (mark == '\'' && wordMode() && !pinyin_.empty()) {   // 词中间的撇号（d'água）：留在词里
        word_.keys += mark;
        wordUpdate();
        return;
    }
    flushPinyin();   // 和打标点一样：正在打的词先上屏（会纠正就纠正）
    const std::string s = toUtf8(mark);
    if (buffering()) {
        hasBeforePolish_ = false;
        polishedStyle_.clear();
        sentence_ += s;
        render();
        return;
    }
    commit(s);
}

void ImeCore::wordUpdate() {
    page_ = 0;
    highlight_ = 0;
    candidates_.clear();
    tokens_.clear();
    wordCorrection_.clear();
    wordHead_.clear();
    WordLang l;
    if (!wordLangOf(mode, l)) return;
    word_.lang = l;
    pinyin_ = fromU32(word_.text());
    display_ = pinyin_;
    if (!pinyin_.empty()) {
        const WordList* list = wordList ? wordList(l) : nullptr;
        static const std::map<std::string, int> none;
        const bool remember = wordMemory && engine_.options.learn;
        WordSuggestions s;
        if (list) s = suggestWords(pinyin_, *list, remember ? wordMemory->words(wordLangCode(l)) : none, spelling ? spelling(l) : nullptr);
        else s.items = {pinyin_};
        for (const auto& w : s.items) {
            Candidate c;
            c.word = w;
            c.consumesAll = true;
            candidates_.push_back(std::move(c));
        }
        wordCorrection_ = s.correction;
        if (s.replacing.size() <= pinyin_.size()) wordHead_ = pinyin_.substr(0, pinyin_.size() - s.replacing.size());
        // 会自动纠正时高亮纠正（空格就上屏它）
        if (!wordCorrection_.empty())
            for (int i = 0; i < int(candidates_.size()) && i < kPageSize; i++)
                if (candidates_[i].word == wordCorrection_) { highlight_ = i; break; }
    }
    render();
}

/// 句首：这句前面没有字，或者前面是 . ! ? 和换行（句首的大写不当专有名词记）
bool ImeCore::atSentenceStart() const {
    const std::string& before = buffering() ? sentence_ : run_;
    for (size_t i = before.size(); i > 0; i--) {
        char c = before[i - 1];
        if (c == ' ') continue;
        return c == '.' || c == '!' || c == '?' || c == '\n';
    }
    return true;
}

void ImeCore::wordRaw() {
    std::string text = pinyin_;
    if (buffering()) { wordFinish(text, ""); return; }
    pinyin_.clear();
    word_.keys.clear();
    candidates_.clear();
    display_.clear();
    wordCorrection_.clear();
    commit(text);
}

void ImeCore::wordFinish(const std::string& text, const std::string& trailing) {
    WordLang l;
    if (wordLangOf(mode, l) && !dry_ && wordMemory && engine_.options.learn) {
        std::string w = text.rfind(wordHead_, 0) == 0 ? text.substr(wordHead_.size()) : text;
        if (!w.empty()) wordMemory->learn(w, wordLangCode(l), atSentenceStart());
    }
    if (buffering()) {   // 翻译、润色状态：并进句子
        sentence_ += text + trailing;
        hasBeforePolish_ = false;
        polishedStyle_.clear();
        pinyin_.clear();
        word_.keys.clear();
        candidates_.clear();
        display_.clear();
        wordCorrection_.clear();
        render();
        return;
    }
    commit(text + trailing);
}

/// 中文标点
std::string ImeCore::punctuation(char32_t ch) {
    std::string same = toUtf8(ch);
    if (!prefs.chinesePunctuation) return same;
    // 数字、字母后面的点保持半角（3.14、example.com、v1.2），数字后面的逗号也是（1,000）：中文、日文都这样（搜狗、微软拼音的智能标点）
    {
        char32_t last = buffering() && !sentence_.empty() ? lastChar(sentence_) : (charBeforeCaret ? charBeforeCaret : lastCommitted_);
        bool digit = last >= '0' && last <= '9';
        bool letter = (last >= 'a' && last <= 'z') || (last >= 'A' && last <= 'Z');
        if ((ch == '.' && (digit || letter)) || (ch == ',' && digit)) return same;
    }
    if (jaMode()) {   // 日文标点
        switch (ch) {
        case ',': return "、";
        case '.': return "。";
        case '[': return "「";
        case ']': return "」";
        case '/': return "・";
        case '~': return "〜";
        case '?': return "？";
        case '!': return "！";
        default: return same;
        }
    }
    if (mode == InputMode::Hant) {   // 台湾、香港的引号
        if (ch == '"') { openQuote_ = !openQuote_; return openQuote_ ? "」" : "「"; }
        if (ch == '\'') { openSingle_ = !openSingle_; return openSingle_ ? "』" : "『"; }
    }
    switch (ch) {
    case ',': return "，";
    case '.': return "。";
    case '?': return "？";
    case '!': return "！";
    case ':': return "：";
    case ';': return "；";
    case '\\': return "、";
    case '(': return "（";
    case ')': return "）";
    case '[': return "【";
    case ']': return "】";
    case '<': return "《";
    case '>': return "》";
    case '^': return "……";
    case '_': return "——";
    case '$': return "￥";
    case '~': return "～";
    case '"': openQuote_ = !openQuote_; return openQuote_ ? "”" : "“";
    case '\'': openSingle_ = !openSingle_; return openSingle_ ? "’" : "‘";
    default: return same;
    }
}

}  // namespace typefly
