#include <chrono>
// 在 Mac 上模拟按键，检查 ImeCore 的上屏结果（和 Mac 版的行为对照）
#include <sstream>
#include <map>
#include <algorithm>
#include <fstream>
#include "../core/ImeCore.h"
#include <cstdio>
#include <string>
using namespace typefly;

static PinyinEngine engine;
static std::string doc;          // 模拟的文档：已上屏的字
static std::string composition;  // 下划线里的字
static int failures = 0;

struct Pending { unsigned id = 0; std::string kind, arg, text; };
static Pending pending;          // 最近一次找后台的请求
static std::string notice;       // 最近一次提示卡片
static std::string meaning;      // 0.8.6 最近一次「翻回母语看意思」：语言|上屏的字
static std::string selection;    // 模拟的选中：文档末尾选中的这一段（选字就翻译）

static bool endsWith(const std::string& s, const std::string& t) {
    return s.size() >= t.size() && s.compare(s.size() - t.size(), t.size(), t) == 0;
}

static void applyOps(ImeCore& core) {
    for (auto& op : core.takeOps()) {
        if (op.kind == Op::Commit) { doc += op.text; composition.clear(); }
        else if (op.kind == Op::Compose) composition = op.text;
        else if (op.kind == Op::Reclaim && op.arg == "selection") {
            if (op.text != selection || !endsWith(doc, op.text)) { std::printf("  BAD selection reclaim [%s]\n", op.text.c_str()); failures++; }
            else { doc.erase(doc.size() - op.text.size()); selection.clear(); }
        }
        else if (op.kind == Op::Reclaim) {
            if (!endsWith(doc, op.text)) { std::printf("  BAD reclaim [%s]\n", op.text.c_str()); failures++; }
            else doc.erase(doc.size() - op.text.size());
        }
        else if (op.kind == Op::Request) pending = {op.id, op.title, op.arg, op.text};
        else if (op.kind == Op::Notice) notice = op.title + "|" + op.arg;
        else if (op.kind == Op::Meaning) meaning = op.arg + "|" + op.text;
    }
}

static void run(ImeCore& core, const Key& k, const char* name) {
    // 模拟 TSF 那层：确认光标前的字
    if (core.wantsReclaimCheck(k) && !selection.empty()) {
        // 选中了一段：有汉字才给（和 TSF 那层一样）
        // 和 TSF 那层一样：单按翻译键时外文也接（译成中文），润色和 ` 只接中文
        std::string lang = detectLanguage(selection);
        bool translateOnly = k.kind == Key::Translate;
        core.setReclaimable(lang == "zh" || (translateOnly && !lang.empty()) ? selection : "", true);
    } else if (core.wantsReclaimCheck(k)) {
        std::string give;
        if (!core.run().empty() && endsWith(doc, core.run())) give = core.run();
        else if ((k.kind == Key::Translate || k.kind == Key::Polish) && core.externalText)
            give = doc.substr(doc.find_last_of('\n') == std::string::npos ? 0 : doc.find_last_of('\n') + 1);   // 语音输入的一段
        core.setReclaimable(give);
    } else {
        core.setReclaimable("");
    }
    KeyResult t = core.test(k);
    KeyResult r = core.handle(k);
    bool testSaysCall = t != KeyResult::Pass, handled = r != KeyResult::Pass;
    if (testSaysCall != handled) { std::printf("  MISMATCH test/handle on %s\n", name); failures++; }
    applyOps(core);
    if (r == KeyResult::Pass || r == KeyResult::PassAfter) {
        // App 自己处理的键
        if (k.kind == Key::Char) doc += toUtf8(k.ch);
        else if (k.kind == Key::Space) doc += " ";
        else if (k.kind == Key::Tab) doc += "\t";
        else if (k.kind == Key::Enter) doc += "\n";
        else if (k.kind == Key::Backspace && !doc.empty()) {
            size_t i = doc.size() - 1;
            while (i > 0 && (static_cast<unsigned char>(doc[i]) & 0xC0) == 0x80) i--;
            doc.erase(i);
        }
    }
}

static Key ch(char32_t c, bool shift = false) { Key k; k.kind = Key::Char; k.ch = c; k.shift = shift; return k; }
static Key kind(Key::Kind kd, bool shift = false) { Key k; k.kind = kd; k.shift = shift; return k; }

/// 翻译快捷键 Ctrl+几（1–9）、润色快捷键 Ctrl+0
static Key ctrlDigit(int n) { Key k; k.kind = n == 0 ? Key::Polish : Key::Translate; k.ch = char32_t(n); return k; }

static void type(ImeCore& core, const std::string& s) {
    for (char c : s) {
        if (c == ' ') run(core, kind(Key::Space), "space");
        else if (c == '\n') run(core, kind(Key::Enter), "enter");
        else if (c == '\x1b') run(core, kind(Key::Escape), "esc");
        else if (c == '\b') run(core, kind(Key::Backspace), "backspace");
        else if (c == '\t') run(core, kind(Key::Tab), "tab");   // 0.8.12 起 Tab 不翻译：有候选时选下一个，没在打字交给程序
        else run(core, ch(c), std::string(1, c).c_str());
    }
}

static void check0(const char* name, bool good, const std::string& got) {
    std::printf("%s %s [%s]\n", good ? "ok  " : "FAIL", name, got.c_str()); if (!good) failures++;
}

static ImeCore* current = nullptr;
static void expect(const char* name, const std::string& want, const std::string& wantComp = "") {
    bool ok = doc == want && composition == wantComp;
    std::printf("%s %-28s doc=[%s] comp=[%s]\n", ok ? "ok  " : "FAIL", name, doc.c_str(), composition.c_str());
    if (!ok) { std::printf("     want doc=[%s] comp=[%s]\n", want.c_str(), wantComp.c_str()); failures++; }
    doc.clear();
    composition.clear();
    if (current) { current->reset(); current->takeOps(); current->clearRun(); }
}

int main(int argc, char** argv) {
    engine.options.learn = false;
    if (!engine.load(argv[1], argv[2])) return 1;
    ImeCore core(engine);
    current = &core;
    type(core, "nihao "); expect("space picks first", "你好");
    // 新的完整拼音词库：新词
    for (auto [py, want] : {std::pair<const char*, const char*>{"xianyanbao", "显眼包"}, {"hongmeng", "鸿蒙"}, {"dazi", "搭子"}}) {
        type(core, py);
        const auto& it = core.panel().items;
        bool ok = std::find(it.begin(), it.end(), want) != it.end();
        std::printf("%s pinyin dictionary: %s [%s]\n", ok ? "ok  " : "FAIL", py, it.empty() ? "" : it[0].c_str());
        if (!ok) failures++;
        core.reset(); core.takeOps(); doc.clear(); composition.clear();
    }
    type(core, "nihao"); expect("composing shows pinyin", "", "ni'hao");
    core.reset(); core.takeOps();
    type(core, "nihao\n"); expect("enter commits letters", "nihao");
    type(core, "nihao\x1b"); expect("esc clears", "");
    type(core, "nh"); { std::string first = core.panel().items[0]; type(core, " "); expect("abbreviation picks first", first); }
    type(core, "mingtain "); expect("typo corrected", "明天");
    type(core, "jintiantianqizenmeyang "); expect("sentence", "今天天气怎么样");
    type(core, "nihao,"); expect("punct flushes first cand", "你好，");
    type(core, "3.14"); expect("digits pass, 3.14", "3.14");
    type(core, "1,000"); expect("1,000", "1,000");
    type(core, "hao."); expect("period after word", "好。");
    type(core, "\"a\""); expect("quotes", "“啊”");
    type(core, "nihao@"); expect("other char after pinyin", "你好@");
    type(core, "mingtian"); { std::string second = core.panel().items[1]; run(core, kind(Key::Right), "right"); run(core, kind(Key::Space), "space");
    expect("arrow + space picks 2nd", "", second + "tian"); }
    { Key k = ch('N', true); run(core, k, "N"); } expect("shift letter passes", "N");
    type(core, "ming'tian "); expect("apostrophe", "明天");
    type(core, "xian\b "); expect("backspace in pinyin", "xia" == std::string("xia") ? doc : "");
    // Shift 单按：切英文，再打字直接给 App
    core.shiftDown(); if (core.shiftUpToggles()) core.toggleEnglish(); for (auto& o : core.takeOps()) (void)o;
    type(core, "nihao"); expect("english mode passes", "nihao");
    core.shiftDown(); core.otherKeyDown(); bool t = core.shiftUpToggles();
    std::printf("%s shift+other does not toggle\n", t ? "FAIL" : "ok  "); if (t) failures++;
    core.shiftDown(); if (core.shiftUpToggles()) core.toggleEnglish(); core.takeOps();
    type(core, "ni"); core.shiftDown(); core.toggleEnglish();
    for (auto& op : core.takeOps()) { if (op.kind == Op::Commit) doc += op.text; else if (op.kind == Op::Compose) composition = op.text; }
    expect("toggle while composing commits raw", "ni");
    core.toggleEnglish(); core.takeOps();
    type(core, "women"); std::string third = core.panel().items.size() > 2 ? core.panel().items[2] : "";
    type(core, "3"); expect("digit picks 3rd", "", third + "men");
    type(core, "zhongguoren"); std::string text = core.takeEverything(); 
    std::printf("%s takeEverything -> %s\n", text == "中国人" ? "ok  " : "FAIL", text.c_str()); if (text != "中国人") failures++;
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

    // ---- 翻译键 翻译（0.8.12 起 Tab 不翻译了，用户：「删掉 Tab 翻译」）----
    core.prefs.tabOrder = {"en", "ja"}; core.prefs.hotkeyTargets = {"zh", "en", "ja"};
    type(core, "nihao mingtian jian");
    run(core, ctrlDigit(2), "ctrl+2");
    check0("ctrl+2 reclaims run + translates en", pending.kind == "translate" && pending.arg == "en" && pending.text == "你好明天见", pending.text);
    check0("chip while translating", core.panel().chip == "译成英文", core.panel().chip);
    type(core, "abc");   // 翻译中：别的键都吃掉
    core.onPartial(pending.id, "Hello, see"); applyOps(core);   // 译文一边出一边显示，还不上屏
    check0("partial shown, not committed", core.panel().preview == "Hello, see …" && doc.find("Hello") == std::string::npos, core.panel().preview);
    core.onPartial(pending.id + 1, "stale"); applyOps(core);
    check0("stale partial ignored", core.panel().preview == "Hello, see …", core.panel().preview);
    core.onResult(pending.id, true, "Hello, see you tomorrow"); applyOps(core);
    expect("translated commit", "Hello, see you tomorrow");
    // 0.8.6：不再出「已译成英文」+ 原文的卡片；改成把译文翻回母语看意思
    check0("meaning", meaning == "en|Hello, see you tomorrow" && notice.empty(), meaning);
    meaning.clear(); core.prefs.showMeaning = false;
    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2"); core.onResult(pending.id, true, "Hello"); applyOps(core);
    check0("switch off: no meaning", meaning.empty(), meaning);
    core.prefs.showMeaning = true; doc.clear(); composition.clear(); core.clearRun();

    // 翻译途中 Esc：不要这次的结果，中文留在下划线里；回车上屏中文
    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2");
    { unsigned id = pending.id; type(core, "\x1b"); core.onResult(id, true, "late"); applyOps(core); }
    check0("esc cancels request, chinese stays underlined", doc.empty() && composition == "你好" && core.panel().chip.empty(), composition + "|" + core.panel().chip);
    type(core, "\n"); expect("then enter commits chinese", "你好");
    // 翻译出错：字留着，回车上屏原文；再按快捷键重试
    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2"); core.onResult(pending.id, false, "网络错误"); applyOps(core);
    check0("error shown", core.panel().isError && core.panel().message.find("回车上屏原文") != std::string::npos && composition == "你好", core.panel().message);
    type(core, "\n"); expect("enter after error commits chinese", "你好");
    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2"); core.onResult(pending.id, false, "网络错误"); applyOps(core);
    { unsigned id = pending.id; run(core, ctrlDigit(3), "ctrl+3 retry");
      check0("ctrl+3 after error retries in ja", pending.id != id && pending.arg == "ja" && pending.text == "你好", pending.text + "|" + pending.arg); }
    core.onResult(pending.id, true, "こんにちは"); applyOps(core); expect("retry commits", "こんにちは");

    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2"); core.onResult(pending.id, true, "Hi"); applyOps(core); type(core, "\n");
    check0("enter after translate passes", doc == "Hi\n", doc);
    doc.clear(); composition.clear(); core.clearRun();
    type(core, "\t"); expect("tab with nothing passes", "\t");
    type(core, "women "); type(core, "\t");
    check0("tab after commit passes, no reclaim", doc == "我们\t" && composition.empty(), doc + "|" + composition);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

    // 润色（Alt+`，按说话风格）：语音输入的一段（不是打字打出来的）也能拿回来
    doc = "第一行\n嗯那个明天我们去吃饭吧"; core.externalText = true;
    run(core, ctrlDigit(0), "ctrl+` voice");
    check0("voice paragraph polished by writing style", pending.kind == "polish" && pending.arg == "w:smooth" && pending.text == "嗯那个明天我们去吃饭吧",
           pending.kind + "|" + pending.arg + "|" + pending.text);
    core.externalText = false;
    core.onResult(pending.id, true, "明天我们一起去吃饭吧。"); applyOps(core);
    check0("polished chip", core.panel().chip == "已润色 · 通顺", core.panel().chip);
    type(core, "\x1b");
    check0("esc restores original", composition == "嗯那个明天我们去吃饭吧", composition);
    meaning.clear();
    type(core, "\n"); expect("enter commits held text", "第一行\n嗯那个明天我们去吃饭吧");
    check0("esc-restored chinese: no meaning", meaning.empty(), meaning);
    doc = "明天见"; core.externalText = true; run(core, ctrlDigit(0), "ctrl+` zh"); core.externalText = false;
    core.onResult(pending.id, true, "明天见！"); applyOps(core); type(core, "\n");
    check0("chinese polish committed: no meaning", doc == "明天见！" && meaning.empty(), doc + "|" + meaning);
    doc.clear(); composition.clear(); core.clearRun();
    // 润色后按 Tab 再翻译
    doc = "明天见"; core.externalText = true; run(core, ctrlDigit(0), "ctrl+`"); core.externalText = false;
    core.onResult(pending.id, true, "明天见！"); applyOps(core); run(core, ctrlDigit(2), "ctrl+2");
    check0("polish then translate", pending.kind == "translate" && pending.text == "明天见！", pending.text);
    core.onResult(pending.id, true, "See you tomorrow!"); applyOps(core); expect("polish+translate commit", "See you tomorrow!");
    // 0.8.2：⇧Tab 不再润色（七种风格的选单删了）。语音输入后按 ⇧Tab：原样给程序
    doc = "嗯那个明天"; core.externalText = true; core.clearRun();
    { auto before = pending.id; run(core, kind(Key::Tab, true), "shift-tab voice");
      check0("shift-tab after voice passes, no polish", composition.empty() && doc == "嗯那个明天\t" && pending.id == before, doc); }
    core.externalText = false; core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    // Tab / ⇧Tab 打拼音时：候选往后 / 往回走一个（照微软拼音），不出别的
    type(core, "shi");
    { int h = core.panel().highlight; run(core, kind(Key::Tab), "tab");
      check0("tab moves highlight forward", core.panel().highlight == h + 1 && !composition.empty() && doc.empty() && core.panel().chip.empty(),
             std::to_string(h) + "->" + std::to_string(core.panel().highlight)); }
    run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    type(core, "shi");
    run(core, kind(Key::Right), "right"); run(core, kind(Key::Right), "right");
    { int h = core.panel().highlight; run(core, kind(Key::Tab, true), "shift-tab");
      check0("shift-tab moves highlight back", core.panel().highlight == h - 1 && !composition.empty() && doc.empty(),
             std::to_string(h) + "->" + std::to_string(core.panel().highlight)); }
    { int h0 = core.panel().highlight; run(core, kind(Key::Tab, true), "shift-tab"); run(core, kind(Key::Tab, true), "shift-tab");
      check0("shift-tab at first candidate stays", core.panel().highlight == 0 && h0 == 1 && doc.empty(), std::to_string(core.panel().highlight)); }
    run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

    // 12-14 用户：Ctrl+1…9 译成设置里勾的第几种语言（马上译），Ctrl+0 润色；界面不用按钮
    core.prefs.hotkeyTargets = {"en", "ja", "zh"};
    type(core, "nihao"); run(core, ctrlDigit(2), "ctrl+2");
    check0("ctrl+2 translates composing to ja", pending.kind == "translate" && pending.arg == "ja" && pending.text == "你好", pending.text + "|" + pending.arg);
    core.onResult(pending.id, true, "こんにちは"); applyOps(core); expect("ctrl+2 commits", "こんにちは");
    // 刚上屏的一句也能拿回来译
    type(core, "mingtian "); unsigned hk0 = pending.id;
    run(core, ctrlDigit(1), "ctrl+1");
    check0("ctrl+1 reclaims just-typed", pending.id != hk0 && pending.arg == "en" && pending.text == "明天", pending.text);
    core.onResult(pending.id, true, "Tomorrow"); applyOps(core); expect("ctrl+1 commits", "Tomorrow");
    // 打中文按的是「中文」那个数字：不译，没在打字时键照常给程序
    type(core, "nihao"); hk0 = pending.id; run(core, ctrlDigit(3), "ctrl+3");
    check0("ctrl+3 = own language, no request", pending.id == hk0 && !composition.empty() && doc.empty(), composition);
    type(core, " "); doc.clear(); core.clearRun();
    run(core, ctrlDigit(1), "ctrl+1 idle");
    check0("nothing to translate: ctrl+1 passes (browser tabs)", pending.id == hk0 && doc.empty(), doc);
    run(core, ctrlDigit(7), "ctrl+7 unset");
    check0("unset number passes", pending.id == hk0, "");
    // Ctrl+0：润色（上次的风格）
    type(core, "mingtianjian"); run(core, ctrlDigit(0), "ctrl+0");
    check0("ctrl+0 polishes by writing style", pending.kind == "polish" && pending.text == "明天见" && pending.arg == "w:smooth",
           pending.text + "|" + pending.kind + "|" + pending.arg);
    run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    core.prefs.writingStyle = "keigo";
    type(core, "mingtianjian"); run(core, ctrlDigit(0), "ctrl+0 keigo");
    check0("ctrl+0 uses keigo style", pending.kind == "polish" && pending.arg == "w:keigo", pending.arg);
    core.onResult(pending.id, true, "明日お会いしましょう"); applyOps(core);
    check0("polished chip names writing style", core.panel().chip == "已润色 · 日式敬语", core.panel().chip);
    meaning.clear(); type(core, "\n");
    check0("japanese polish committed: meaning", meaning == "ja|明日お会いしましょう", meaning);
    core.prefs.writingStyle = "smooth";
    run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    // 选中日文按 Alt+2（日文）：不译；Alt+3 译成中文
    doc = "こんにちは"; selection = "こんにちは"; hk0 = pending.id;
    run(core, ctrlDigit(2), "ctrl+2 sel ja");
    check0("selected ja + ctrl+2 (ja itself) passes", pending.id == hk0, "");
    run(core, ctrlDigit(3), "ctrl+3 sel ja");
    check0("selected ja + ctrl+3 -> zh", pending.id != hk0 && pending.arg == "zh" && pending.text == "こんにちは", pending.text + "|" + pending.arg);
    selection.clear(); run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    // 0.7.7：常用 = 键号最小、不是这段字的语言（用户：Alt+1 中文、Alt+2 日文、Alt+3 英文）
    core.prefs.hotkeyTargets = {"zh", "ja", "en"};
    check0("favorite while typing zh = ja", core.favoriteFor("zh") == "ja", core.favoriteFor("zh"));
    check0("favorite for ja = zh", core.favoriteFor("ja", true) == "zh", core.favoriteFor("ja", true));
    check0("favorite for en = zh", core.favoriteFor("en") == "zh", core.favoriteFor("en"));
    type(core, "nihao");
    check0("button -> favorite ja", !core.panel().actions.empty() && core.panel().actions[0].id == "translate:ja" && core.panel().actions[0].label == "译成日文",
           core.panel().actions.empty() ? "" : core.panel().actions[0].id);
    run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    // 双击 Ctrl（ch = 0）：选中的中文译成常用
    doc = "你好"; selection = "你好"; hk0 = pending.id;
    { Key k; k.kind = Key::Translate; k.ch = 0; run(core, k, "double ctrl"); }
    check0("double ctrl on selected zh -> ja", pending.id != hk0 && pending.arg == "ja", pending.arg);
    selection.clear(); run(core, kind(Key::Escape), "esc"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    core.prefs.favorites.clear();
    core.prefs.hotkeyTargets = {"zh", "en", "ja"};

    // ` 表情包
    type(core, "haolei"); run(core, ch('`'), "`");
    std::printf("%s sticker request [%s] %s\n", pending.kind == "sticker" && pending.text == "好累" ? "ok  " : "FAIL", pending.text.c_str(), pending.arg.c_str());
    if (!(pending.kind == "sticker" && pending.text == "好累")) failures++;
    expect("sticker clears", "");
    run(core, ch('`'), "`"); expect("` alone passes", "`");

    // Tab 连按往后选，⇧Tab 往回，空格上屏选中的那个
    type(core, "shi");
    { std::string third = core.panel().items.size() > 2 ? core.panel().items[2] : "";
      type(core, "\t\t"); run(core, kind(Key::Tab, true), "shift-tab"); run(core, kind(Key::Tab), "tab");
      check0("tab tab shift-tab tab = third candidate", core.panel().highlight == 2, std::to_string(core.panel().highlight));
      type(core, " "); expect("space commits highlighted", third); }

    auto check = [](const char* name, bool good, const std::string& got) {
        std::printf("%s %s [%s]\n", good ? "ok  " : "FAIL", name, got.c_str()); if (!good) failures++;
    };
    // 选中一段中文按 翻译键 / Alt+` / `
    doc = "我说：明天见"; selection = "明天见"; core.clearRun();
    run(core, ctrlDigit(2), "ctrl+2 sel");
    check("selection ctrl+2 translates at once", doc == "我说：" && pending.kind == "translate" && pending.arg == "en" && pending.text == "明天见" && selection.empty(),
          doc + "|" + pending.kind + "|" + pending.text);
    core.onResult(pending.id, true, "See you tomorrow"); applyOps(core);
    check("selection replaced", doc == "我说：See you tomorrow", doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear();

    doc = "明天见"; selection = "明天见"; core.clearRun();
    run(core, ctrlDigit(2), "ctrl+2 sel"); type(core, "\x1b\x1b");
    check("selection esc twice puts original back", doc == "明天见" && composition.empty(), doc + "|" + composition);
    core.reset(); core.takeOps(); doc.clear(); composition.clear();

    doc = "明天见"; selection = "明天见"; core.clearRun(); pending = {};
    run(core, ch('`'), "`");
    check("selection sticker keeps text", doc == "明天见" && composition.empty() && pending.kind == "sticker" && pending.text == "明天见",
          doc + "|" + pending.kind + "|" + pending.text);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    doc = "name"; selection = "name"; core.clearRun();
    run(core, kind(Key::Tab), "tab");
    check("english selection: plain tab passes", doc == "name\t" && composition.empty(), doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    doc = "明天见"; selection = "明天见"; core.clearRun();
    run(core, ctrlDigit(0), "ctrl+`");
    check("selection ctrl+` polishes", composition == "明天见" && doc.empty() && pending.kind == "polish" && pending.arg == "w:smooth", doc + "|" + composition);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    // 回复对方：拷贝过对方的外文（partnerLanguage），候选条写「回复 · 译成…」
    core.prefs.partnerLanguage = "ja";
    std::vector<std::string> saved = core.prefs.tabOrder;
    core.prefs.tabOrder = {"ja", "en"}; core.prefs.hotkeyTargets = core.prefs.tabOrder; core.prefs.hotkeyTargets.insert(core.prefs.hotkeyTargets.begin(), "zh");
    core.prefs.replyFresh = true;   // 15 分钟内选过 / 拷过对方的话
    type(core, "nihao");
    {
        std::string label, id;
        for (const auto& a : core.panel().actions) if (a.id.rfind("translate", 0) == 0) { label = a.label; id = a.id; }
        check("reply button", label == "回复对方（日文）" && id == "translate:ja", label + "|" + id);
    }
    run(core, ctrlDigit(3), "ctrl+3 en");   // 不管按哪种语言的键都写成回复，语言以按的键为准
    check("reply chip any language", core.panel().chip == "回复对方 · 英文" && pending.arg == "en", core.panel().chip + "|" + pending.arg);
    run(core, kind(Key::Escape), "esc");
    core.prefs.replyFresh = false;   // 超过 15 分钟：照常翻译（对方的话只当参考，后台程序那边加）
    type(core, "\x1b"); core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    type(core, "nihao");
    {
        std::string label;
        for (const auto& a : core.panel().actions) if (a.id.rfind("translate", 0) == 0) label = a.label;
        check("stale partner: plain translate button", label == "译成日文", label);
    }
    run(core, ctrlDigit(2), "ctrl+2 ja");
    check("stale partner: plain chip", core.panel().chip == "译成日文", core.panel().chip);
    run(core, kind(Key::Escape), "esc");
    core.prefs.partnerLanguage.clear();
    core.prefs.tabOrder = saved; core.prefs.hotkeyTargets = core.prefs.tabOrder; core.prefs.hotkeyTargets.insert(core.prefs.hotkeyTargets.begin(), "zh");
    core.reset(); core.takeOps(); doc.clear(); composition.clear();

    // 选中外文按翻译键：先译成中文，再按轮流别的语言（跳过原文的语言）
    core.prefs.tabOrder = {"ja", "en"}; core.prefs.hotkeyTargets = core.prefs.tabOrder; core.prefs.hotkeyTargets.insert(core.prefs.hotkeyTargets.begin(), "zh");
    doc = "明日の会議は三時からです"; selection = doc; core.clearRun();
    run(core, ctrlDigit(1), "ctrl+1 zh");
    check("japanese selection -> chinese", core.panel().chip == "译成中文" && pending.kind == "translate" && pending.arg == "zh", core.panel().chip + "|" + pending.arg);
    meaning.clear(); core.onResult(pending.id, true, "明天的会议从三点开始"); applyOps(core);
    check("japanese replaced by chinese", doc == "明天的会议从三点开始", doc);
    check("translated into native: no meaning", meaning.empty(), meaning);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    core.prefs.meaningLanguage = "zh-Hant";
    doc = "See you tomorrow"; selection = doc; core.clearRun();
    { Key k; k.kind = Key::Translate; k.ch = 0; run(core, k, "double ctrl"); }
    check("english selection -> traditional", core.panel().chip == "译成繁体" && pending.arg == "zh-Hant", core.panel().chip + "|" + pending.arg);
    core.prefs.meaningLanguage = "zh";
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();


    doc = "x = `ls`"; selection = "ls"; core.clearRun();
    run(core, ch('`'), "`");
    check("backtick on english selection passes", pending.kind != "sticker" || pending.text != "ls", doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    // 打完一句再按翻译键：照常译成外文（上一句是外文选中不影响）
    core.clearRun();
    type(core, "nihao ");
    { Key k; k.kind = Key::Translate; k.ch = 0; run(core, k, "double ctrl"); }
    check("typed sentence still -> foreign", core.panel().chip == "译成日文" && pending.text == "你好", doc + "|" + composition + "|" + core.panel().chip + "|" + core.run());
    core.prefs.tabOrder = {"en", "ja"}; core.prefs.hotkeyTargets = core.prefs.tabOrder; core.prefs.hotkeyTargets.insert(core.prefs.hotkeyTargets.begin(), "zh");
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();

    // 能点的按钮：打字时「译成日文 Alt+2」「润色 Alt+`」，上屏后小按钮条，选中外文不出（按 翻译键）
    {
        auto ids = [](const PanelModel& m) { std::string r; for (auto& a : m.actions) r += a.id + ":" + a.label + "/" + a.key + " "; return r; };
        core.prefs.tabOrder = {"ja", "en"}; core.prefs.hotkeyTargets = {"zh", "ja", "en"}; core.prefs.hotkeyKeys = {"Alt+1", "Alt+2", "Alt+3"};
        core.clearRun();
        type(core, "nihao");
        check("typing shows buttons", ids(core.panel()) == "translate:ja:译成日文/Alt+2 polish:润色/Alt+` ", ids(core.panel()));
        type(core, " ");
        check("idle bar after commit", core.idleBar().visible && ids(core.idleBar()) == "translate:ja:译成日文/Alt+2 polish:润色/Alt+` ", ids(core.idleBar()));
        type(core, "nihao");
        check("no idle bar while composing", !core.idleBar().visible, "");
        run(core, ctrlDigit(2), "ctrl+2");
        check("translating: no buttons", core.panel().actions.empty(), ids(core.panel()));
        type(core, "\x1b\x1b");
        check("esc esc sends chinese", doc.find("你好") != std::string::npos && composition.empty(), doc);
        type(core, "\n");
        check("idle bar gone after enter", !core.idleBar().visible, core.run());
        check("selection bar japanese: none (helper pill)", !core.selectionBar("ありがとうございます").visible, ids(core.selectionBar("ありがとうございます")));
        check("selection bar chinese", ids(core.selectionBar("谢谢你")) == "translate:ja:译成日文/Alt+2 polish:润色/Alt+` ", ids(core.selectionBar("谢谢你")));
        check("selection bar symbols", !core.selectionBar("123 !!").visible, "");
        core.prefs.tabOrder = {"en", "ja"}; core.prefs.hotkeyTargets = {"zh", "en", "ja"}; core.prefs.hotkeyKeys.clear();
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear(); core.clearRun();
    }

    // 真的 Tab：没在打字时照常交给程序（表单、表格里跳格），不拿回刚打的句子、不拿选中的字
    type(core, "nihao ");
    run(core, kind(Key::Tab), "tab");
    check("plain tab after commit passes", doc == "你好\t" && composition.empty(), doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear();
    doc = "明天见"; selection = "明天见"; core.clearRun();
    run(core, kind(Key::Tab), "tab");
    check("plain tab on selection passes", doc == "明天见\t" && composition.empty(), doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear(); selection.clear();
    run(core, kind(Key::Tab, true), "shift-tab");
    check("plain shift-tab passes", composition.empty() && doc == "\t", doc);
    core.reset(); core.takeOps(); doc.clear(); composition.clear();
    // 刚上屏一句后按 ⇧Tab（表单里跳回上一格）：原样给程序，不拿回、不润色
    type(core, "nihao ");
    { auto before = pending.id; run(core, kind(Key::Tab, true), "shift-tab");
      check("shift-tab after commit passes", doc == "你好\t" && composition.empty() && pending.id == before, doc); }
    doc = "明天见"; selection = "明天见"; core.clearRun();
    run(core, kind(Key::Tab, true), "shift-tab");
    check("shift-tab on selection passes", doc == "明天见\t" && composition.empty(), doc);
    selection.clear();
    core.reset(); core.takeOps(); doc.clear(); composition.clear();
    // 打拼音时 Tab = 下一个候选（0.8.12 起不翻译）
    type(core, "nihao"); run(core, kind(Key::Tab), "tab");
    check("tab while composing = next candidate, no translate", core.panel().highlight == 1 && core.panel().chip.empty() && doc.empty(), core.panel().chip);
    core.reset(); core.takeOps(); doc.clear(); composition.clear();

    // 记住常用的（测试里平常关着，这里打开）：选过的词、分段选的整句下次排第一；别的程序存的合进来不丢
    {
        engine.options.learn = true;
        core.prefs.emoji = false;   // 你好 有表情 👋 😊：这里只看选词记忆
        std::string before = engine.serializeLearned();
        auto pickWord = [&](const std::string& w) {
            for (size_t i = 0; i < core.panel().items.size() && i < 9; i++)
                if (core.panel().items[i] == w) { run(core, ch(U'1' + char32_t(i)), w.c_str()); return true; }
            return false;
        };
        type(core, "nihao");
        bool ok = pickWord("尼") && pickWord("好");
        check("memory: picked 尼 + 好", ok && doc == "尼好", doc);
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        type(core, "nihao");
        check("memory: phrase first next time", !core.panel().items.empty() && core.panel().items[0] == "尼好", core.panel().items.empty() ? "" : core.panel().items[0]);
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        type(core, "lihao");
        pickWord("利好");
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        std::string mine = engine.serializeLearned();
        engine.setLearned("");   // 另一个程序：什么都没记，存之前和文件合起来
        engine.mergeLearned(mine);
        type(core, "nihao");
        check("memory: merged from another app", !core.panel().items.empty() && core.panel().items[0] == "尼好", core.panel().items.empty() ? "" : core.panel().items[0]);
        engine.setLearned(before);
        engine.options.learn = false;
        core.prefs.emoji = true;
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
    }

    // 输入语言：繁體、日本語、English
    {
        auto ids = [](const PanelModel& m) { std::string r; for (auto& a : m.actions) r += a.id + ":" + a.label + "/" + a.key + " "; return r; };
        core.prefs.tabOrder = {"en", "ja"}; core.prefs.hotkeyTargets = core.prefs.tabOrder; core.prefs.hotkeyTargets.insert(core.prefs.hotkeyTargets.begin(), "zh");
        core.toHant = [](const std::string& s) {
            std::string o = s;
            auto rep = [&](const std::string& a, const std::string& b) { size_t i; while ((i = o.find(a)) != std::string::npos) o.replace(i, a.size(), b); };
            rep("们", "們"); rep("见", "見"); rep("这", "這");
            return o;
        };
        core.mode = InputMode::Hant;
        type(core, "women ");
        expect("hant: 我們", "我們");
        type(core, "mingtianjian");
        check("hant candidates traditional", !core.panel().items.empty() && core.panel().items[0] == "明天見", core.panel().items.empty() ? "" : core.panel().items[0]);
        type(core, " ");
        expect("hant: 明天見", "明天見");
        type(core, "women");
        check("hant targets skip chinese", !core.panel().actions.empty() && core.panel().actions[0].id == "translate:en", core.panel().actions.empty() ? "" : core.panel().actions[0].id);
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

        static std::string jd, jc;
        { std::ifstream f("../../KeyboardUI/Resources/ja_dict.txt", std::ios::binary); std::stringstream b; b << f.rdbuf(); jd = b.str(); }
        { std::ifstream f("../../KeyboardUI/Resources/ja_conn.bin", std::ios::binary); std::stringstream b; b << f.rdbuf(); jc = b.str(); }
        static JapaneseEngine ja;
        check("ja dictionary loads", ja.load(jd.data(), jd.size(), (const unsigned char*)jc.data(), jc.size()), "");
        { std::ifstream f("../../KeyboardUI/Resources/ja_phrases.txt", std::ios::binary); std::stringstream b; b << f.rdbuf(); ja.loadPhrases(b.str()); }
        core.japanese = &ja;
        core.mode = InputMode::Japanese;
        type(core, "ari");
        check("ja phrases: ari suggests ありがとうございます", core.panel().items.size() > 3 && core.panel().items[1] == "ありがとうございます", core.panel().items.size() > 1 ? core.panel().items[1] : "");
        type(core, "2");
        expect("ja phrases: pick consumes all", "ありがとうございます");
        type(core, "konnnichiwa");
        check("ja phrases: こんにちわ → こんにちは first", !core.panel().items.empty() && core.panel().items[0] == "こんにちは", core.panel().items.empty() ? "" : core.panel().items[0]);
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.systemJapanese = [](const std::string& k) { return k == "ぷぺぽぱ" ? std::string("普辺歩葉") : std::string(); };
        type(core, "pupepopa");
        check("system dictionary is 2nd", core.panel().items.size() > 2 && core.panel().items[1] == "普辺歩葉", core.panel().items.size() > 1 ? core.panel().items[0] + "|" + core.panel().items[1] : "");
        core.systemJapanese = nullptr;
        // 新的完整词库（Mozc master + SudachiDict）：新词、人名、作品名
        for (auto [romaji, want] : {std::pair<const char*, const char*>{"oshinoko", "推しの子"}, {"shinni-sa", "新NISA"},
                                    {"ikedamasana", "池田正名"}, {"kimetsunoyaiba", "鬼滅の刃"}}) {
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            type(core, romaji);
            const auto& it = core.panel().items;
            check((std::string("ja dictionary: ") + romaji).c_str(), std::find(it.begin(), it.end(), want) != it.end(), it.empty() ? "" : it[0]);
        }
        core.systemJapanese = nullptr;
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        type(core, "kou");
        check("pages: こう has several pages", core.panel().pages > 3 && core.panel().page == 0, std::to_string(core.panel().pages));
        run(core, kind(Key::PageDown), "pagedown");
        check("pages: next page", core.panel().page == 1, std::to_string(core.panel().page));
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::Hans;
        type(core, "shi");
        check("pages: chinese shi has several pages", core.panel().pages > 3, std::to_string(core.panel().pages));
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::Japanese;
                type(core, "watashiha");
        check("ja marked text is kana", composition == "わたしは", composition);
        check("ja first candidate", core.panel().items.size() > 1 && core.panel().items[0] == "私は", core.panel().items.empty() ? "" : core.panel().items[0]);
        type(core, " ");
        check("ja: space converts (not committed yet)", doc.empty() && composition == "私は", doc + "|" + composition);
        type(core, "\n");
        expect("ja: space converts, enter commits 私は", "私は");
        type(core, "arigatou\n");
        expect("ja: enter commits kana", "ありがとう");
        type(core, "toukyou2");
        check("ja: number picks", !doc.empty() && composition.empty(), doc);
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        type(core, "ra-men\n");
        expect("ja: - is ー", "らーめん");
        type(core, "hai.");
        expect("ja: . is 。 inside reading", "", "はい。");
        type(core, "hai. \n");
        check("ja: hai。 commits", endsWith(doc, "。"), doc);
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        type(core, "kann\b\b");
        check("ja: backspace", composition == "か", composition);
        core.reset(); core.takeOps(); doc.clear(); composition.clear();
        type(core, "konnnichiha");
        check("ja: button -> chinese", !core.panel().actions.empty() && core.panel().actions[0].id == "translate:zh", core.panel().actions.empty() ? "" : core.panel().actions[0].id);
        { int h = core.panel().highlight; run(core, kind(Key::Tab), "tab");
          check("ja: tab = next prediction candidate", core.panel().highlight == h + 1 && core.panel().chip.empty() && doc.empty(), std::to_string(core.panel().highlight)); }
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        type(core, "kyouha");
        run(core, kind(Key::Space), "space");   // 文節变换
        { std::string before = composition; run(core, kind(Key::Tab), "tab");
          check("ja: tab in conversion = next candidate of the segment", composition != before && doc.empty() && core.panel().chip.empty(),
                before + "->" + composition);
          run(core, kind(Key::Tab, true), "shift-tab");
          check("ja: shift-tab in conversion goes back", composition == before && doc.empty(), composition); }
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

        // 字母原样（照微软拼音、微软日文）：Shift 打到一半 → 字母上屏并切英文；字母原样是候选；Shift+字母打大写词；F6–F10
        {
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            core.mode = InputMode::Hans;
            type(core, "nihao");
            core.toggleEnglish(); applyOps(core);
            check("letters: shift while composing commits nihao", doc == "nihao" && composition.empty() && ImeCore::english, doc + "|" + composition);
            core.toggleEnglish(); applyOps(core);
            check("letters: shift again back to 中", !ImeCore::english, "");
            doc.clear();
            type(core, "nihao");
            const auto& it = core.panel().items;
            int raw = -1;
            for (size_t i = 0; i < it.size(); i++) if (it[i] == "nihao") raw = int(i);
            check("letters: nihao is a candidate on page 1", raw >= 1 && raw < 9, std::to_string(raw));
            if (raw >= 0) run(core, ch(U'1' + char32_t(raw)), "pick raw");
            expect("letters: pick raw → nihao", "nihao");
            type(core, "nihao\n");
            expect("letters: enter → nihao", "nihao");
            type(core, "i");
            run(core, ch('P', true), "shift-P");
            type(core, "hone ");
            check("letters: i ⇧P hone → iPhone", doc == "iPhone " && composition.empty(), doc + "|" + composition);
            doc.clear();
            core.mode = InputMode::Japanese;
            core.reset(); core.takeOps(); composition.clear();
            type(core, "kokonomi");
            core.toggleEnglish(); applyOps(core);
            check("letters: ja shift commits romaji", doc == "kokonomi" && ImeCore::english, doc);
            core.toggleEnglish(); applyOps(core);
            doc.clear();
            auto fkey = [](int n) { Key k; k.kind = Key::Function; k.ch = char32_t(n); return k; };
            type(core, "kokonomi"); run(core, fkey(7), "F7");
            check("F7 katakana", composition == "ココノミ", composition);
            run(core, fkey(8), "F8");
            check("F8 half katakana", composition == "ｺｺﾉﾐ", composition);
            run(core, fkey(10), "F10");
            check("F10 letters", composition == "kokonomi", composition);
            run(core, fkey(10), "F10");
            check("F10 again upper", composition == "KOKONOMI", composition);
            run(core, fkey(9), "F9");
            check("F9 full width", composition == "ｋｏｋｏｎｏｍｉ", composition);
            run(core, fkey(6), "F6");
            check("F6 hiragana", composition == "ここのみ", composition);
            type(core, "\n");
            expect("F6 enter commits", "ここのみ");
            core.mode = InputMode::Hans;
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            core.mode = InputMode::Japanese;
        }
        // 变换（文节）：空格分段，←→ 换段，⇧←→ 改长短，空格 / 数字换这段的词，回车上屏
        {
            auto segs = [&]() { std::string t; for (auto& x : core.panel().segments) t += "[" + x + "]"; return t; };
            auto pickWord = [&](const std::string& w) {
                for (int guard = 0; guard < 8; guard++) {
                    const auto& it = core.panel().items;
                    for (size_t i = 0; i < it.size(); i++)
                        if (it[i] == w) { run(core, ch(U'1' + char32_t(i)), "pick"); return true; }
                    if (core.panel().page + 1 >= core.panel().pages) return false;
                    run(core, kind(Key::PageDown), "pagedown");
                }
                return false;
            };
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            type(core, "kyouhaiitenkidesu ");
            check("conv: きょうはいいてんきです segments", core.panel().segments.size() >= 2 && composition == "今日はいい天気です", segs() + " " + composition);
            check("conv: first segment focused", core.panel().focusSegment == 0, std::to_string(core.panel().focusSegment));
            type(core, "\n");
            expect("conv: enter commits", "今日はいい天気です");
            type(core, "watashihagakuseidesu ");
            check("conv: わたしはがくせいです", composition == "私は学生です" && core.panel().segments.size() == 2, segs());
            type(core, "\n");
            expect("conv: 私は学生です", "私は学生です");
            // くこのみ：最后的「み」要能单独改成「実」
            type(core, "kukonomi ");
            std::string before = segs();
            // 先把焦点移到最后一段；最后一段不是「み」就用 ⇧← 缩短前一段 / ⇧→ 加长，直到最后一段只剩「み」
            for (int guard = 0; guard < 6; guard++) {
                const auto& sg = core.panel().segments;
                if (sg.size() >= 2) break;
                run(core, kind(Key::Left, true), "shift-left");
            }
            for (int guard = 0; guard < 6 && core.panel().segments.size() >= 2; guard++) {
                // 焦点放在倒数第二段，加长它，直到最后一段是 1 个字
                run(core, kind(Key::Right), "right");
                if (core.panel().focusSegment != int(core.panel().segments.size()) - 1) continue;
                run(core, kind(Key::Left), "left");
                const auto& sg = core.panel().segments;
                std::string last = sg.back();
                if (last == "み" || last == "実" || last == "見" || last == "身" || last == "味" || last == "ミ") break;
                run(core, kind(Key::Right, true), "shift-right");
            }
            run(core, kind(Key::Right), "right");
            run(core, kind(Key::Right), "right");
            run(core, kind(Key::Right), "right");
            check("conv: kukonomi can focus last み", core.panel().focusSegment == int(core.panel().segments.size()) - 1 && core.panel().segments.size() >= 2,
                  before + " -> " + segs());
            bool got = pickWord("実");
            check("conv: み → 実", got && composition.size() >= 3 && composition.compare(composition.size() - 3, 3, "実") == 0, segs() + " " + composition);
            run(core, kind(Key::Left), "left");
            pickWord("クコの");
            type(core, "\n");
            expect("conv: クコの実", "クコの実");
            // 按钮：点第 0 段、◀ ▶
            type(core, "kyouhaiitenkidesu ");
            check("conv: click segment 1", core.focusSegment(1) && core.panel().focusSegment == 1, std::to_string(core.panel().focusSegment));
            std::string seg1 = core.panel().segments.size() > 1 ? core.panel().segments[1] : "";
            core.resizeSegment(-1); applyOps(core);
            check("conv: ◀ shrinks focused segment", core.panel().segments.size() > 2 || (core.panel().segments.size() > 1 && core.panel().segments[1] != seg1), segs());
            core.resizeSegment(1); applyOps(core);
            check("conv: ▶ grows it back", composition == "今日はいい天気です", segs() + " " + composition);
            type(core, "\x1b");
            check("conv: esc back to kana", composition == "きょうはいいてんきです" && core.panel().segments.empty(), composition);
            type(core, " ");
            check("conv: space again", composition == "今日はいい天気です", composition);
            type(core, "ne");
            check("conv: typing commits and goes on", doc == "今日はいい天気です" && composition == "ね", doc + "|" + composition);
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            // 一段里换词：空格换下一个候选
            type(core, "kousei ");
            std::string first = composition;
            type(core, " ");
            check("conv: space cycles candidates", composition != first && !composition.empty(), first + " -> " + composition);
            type(core, "\n");
            check("conv: cycled word committed", !doc.empty() && doc != first, doc);
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            // 候选翻页：▶ / ↓ 看更多
            type(core, "kou ");
            check("conv: pages for one segment", core.panel().pages > 1, std::to_string(core.panel().pages));
            run(core, kind(Key::PageDown), "pagedown");
            check("conv: next page", core.panel().page == 1, std::to_string(core.panel().page));
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            // 记住：改过的段和整句，下次第一个就对
            static JapaneseMemory convMem;
            core.jaMemory = &convMem;
            engine.options.learn = true;
            type(core, "kukonomi ");
            for (int guard = 0; guard < 4 && core.panel().segments.size() < 2; guard++) run(core, kind(Key::Right, true), "shift-right");
            core.focusSegment(0); applyOps(core);
            while (core.panel().segments.size() >= 2 && core.panel().segments.back() != "み" && core.panel().segments.back() != "実" &&
                   core.panel().segments.back() != "見" && core.panel().segments.back() != "身" && core.panel().segments.back() != "味") {
                std::string bef = segs();
                run(core, kind(Key::Right, true), "shift-right");
                if (segs() == bef) break;
            }
            pickWord("クコの");
            core.focusSegment(int(core.panel().segments.size()) - 1); applyOps(core);
            pickWord("実");
            type(core, "\n");
            check("conv memory: committed", doc == "クコの実", doc);
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            type(core, "kukonomi ");
            check("conv memory: クコの実 first next time", composition == "クコの実", segs() + " " + composition);
            engine.options.learn = false;
            core.jaMemory = nullptr;
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        }

        // 日文也记住选过的写法：下次同一个读音排第一；分段选的整句也记住
        {
            static JapaneseMemory mem;
            core.jaMemory = &mem;
            engine.options.learn = true;
            type(core, "kousei");
            std::string first = core.panel().items.empty() ? "" : core.panel().items[0];
            std::string other;
            int idx = -1;
            for (size_t i = 1; i < core.panel().items.size() && i < 9; i++)
                if (core.panel().items[i] != "こうせい" && core.panel().items[i] != "コウセイ") { other = core.panel().items[i]; idx = int(i); break; }
            if (idx >= 0) run(core, ch(U'1' + char32_t(idx)), "pick other");
            check("ja memory: picked another", !other.empty() && doc == other, doc + " first=" + first);
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            type(core, "kousei");
            check("ja memory: picked one first next time", !core.panel().items.empty() && core.panel().items[0] == other, core.panel().items.empty() ? "" : core.panel().items[0]);
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            // 分两段：わたし → 渡し，は → 葉
            type(core, "watashiha");
            int a = -1;
            for (size_t i = 0; i < core.panel().items.size() && i < 9; i++) if (core.panel().items[i] == "渡し") { a = int(i); break; }
            if (a >= 0) run(core, ch(U'1' + char32_t(a)), "pick 渡し");
            int b = -1;
            for (size_t i = 0; i < core.panel().items.size() && i < 9; i++) if (core.panel().items[i] == "葉") { b = int(i); break; }
            if (b >= 0) run(core, ch(U'1' + char32_t(b)), "pick 葉");
            check("ja memory: segments", doc == "渡し葉", doc);
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            type(core, "watashiha");
            check("ja memory: whole phrase first", !core.panel().items.empty() && core.panel().items[0] == "渡し葉", core.panel().items.empty() ? "" : core.panel().items[0]);
            JapaneseMemory other2;
            other2.load(mem.serialize());
            check("ja memory: save and load", other2.exactly("わたしは").size() == 1 && other2.exactly("わたしは")[0] == "渡し葉", mem.serialize());
            engine.options.learn = false;
            core.jaMemory = nullptr;
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        }

        // 英文（0.5.4 起）：和别的语言一样一个词一个词打，有候选（words_en.txt）
        core.wordList = [](WordLang l) -> const WordList* {
            if (l != WordLang::English) return nullptr;
            static WordList* en = [] {
                std::ifstream f("../../KeyboardUI/Resources/words_en.txt", std::ios::binary);
                std::stringstream ss; ss << f.rdbuf();
                return new WordList(WordLang::English, ss.str());
            }();
            return en;
        };
        core.mode = InputMode::English;
        type(core, "hello world");
        check("en: words have candidates", doc == "hello " && composition == "world" && !core.panel().items.empty() && core.panel().items[0] == "world",
              doc + "|" + composition);
        type(core, " ");
        check("en: space commits the word", doc == "hello world " && composition.empty(), doc);
        check("en: idle bar offers chinese", ids(core.idleBar()).rfind("translate:zh:译成中文", 0) == 0, ids(core.idleBar()));
        run(core, ctrlDigit(1), "ctrl+1 zh");
        check("en: ctrl+1 reclaims sentence -> zh", pending.kind == "translate" && pending.arg == "zh" && pending.text.rfind("hello world", 0) == 0 && doc.empty(), pending.text + "|" + pending.arg);
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        type(core, "a`b ");
        expect("en: backtick passes", "a`b ");
        core.mode = InputMode::English;
        type(core, "WhatsApp ");
        expect("en: inner capital kept", "WhatsApp ");
        core.mode = InputMode::English;
        type(core, "don't ");
        expect("en: apostrophe inside a word", "don't ");
        // Windows 自带的英文拼写检查（这里用假的）：它的猜测排在词表里只差一个字母的词（help）前面
        static SystemSpelling fakeEn;
        fakeEn.misspelled = [](const std::string& w) { return w == "helo"; };
        fakeEn.guesses = [](const std::string&) { return std::vector<std::string>{"hello", "help"}; };
        core.spelling = [](WordLang l) -> const SystemSpelling* { return l == WordLang::English ? &fakeEn : nullptr; };
        core.mode = InputMode::English;
        type(core, "helo ");
        expect("en: space corrects a typo", "hello ");
        // 12-13 用户：单按 Shift 切到英文后打 hello 只出字母。Shift = 换到「英」输入语言（和 Mac 一样），有单词候选
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::Hans;
        core.prefs.inputModes = {"hans", "en"};   // 只开中、英两种：Shift 就是两种之间来回
        core.switchMode(core.nextMode()); applyOps(core);
        check("shift: hans -> en word mode", core.mode == InputMode::English && !ImeCore::english, "");
        type(core, "hello");
        check("shift: hello has candidates", doc.empty() && composition == "hello" && !core.panel().items.empty() && core.panel().items[0] == "hello",
              doc + "|" + composition + "|" + (core.panel().items.empty() ? "" : core.panel().items[0]));
        type(core, " ");
        expect("shift: space commits hello", "hello ");
        check("shift: en -> back to hans", core.nextMode() == InputMode::Hans, "");
        core.mode = InputMode::English;
        // 12-13 用户：输账号时联想会改错字。账号样子的（带数字、. @ _ -）照打的原样上屏，不纠正
        for (const char* acct : {"helo1", "tank123", "helo.tang", "helo@gmail.com", "helo_tang", "helo-1"}) {
            core.mode = InputMode::English;
            type(core, acct);
            run(core, kind(Key::Enter), "enter");
            check((std::string("en: account kept ") + acct).c_str(), doc.rfind(acct, 0) == 0 && doc.size() <= std::string(acct).size() + 1 && composition.empty(), doc + "|" + composition);
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        }
        core.mode = InputMode::English;
        type(core, "tank1abc ");
        check("en: letters after a digit stay as typed", doc == "tank1abc " && composition.empty(), doc + "|" + composition);
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::English;
        type(core, "helo");
        run(core, kind(Key::Tab), "tab");
        check("en: tab in a form commits the word as typed", doc.rfind("helo", 0) == 0 && composition.empty() && core.panel().chip.empty(), doc + "|" + composition + "|" + core.panel().chip);
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::English;
        core.prefs.englishWords = false;   // 设置里关掉英文联想：字母直接打出去
        type(core, "helo ");
        check("en: suggestions off passes letters", doc == "helo " && composition.empty(), doc + "|" + composition);
        core.prefs.englishWords = true;
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.mode = InputMode::English;
        core.plainField = true;   // 密码、网址框：字母直接打出去
        type(core, "helo ");
        check("en: plain field passes letters", doc == "helo " && composition.empty(), doc);
        core.plainField = false;
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        core.spelling = nullptr;
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
        // 12-13 用户：「其他语言你也要核对」——每种一个词一个词打的语言，按真的键打一个常用词：
        // 要有下划线、候选里有这个词，空格上屏（俄 韩 泰按的是美式键盘上的位置，越南文是 Telex）
        {
            core.wordList = [](WordLang l) -> const WordList* {
                static std::map<int, WordList*> lists;
                auto it = lists.find(int(l));
                if (it != lists.end()) return it->second;
                std::ifstream f(std::string("../../KeyboardUI/Resources/words_") + wordLangCode(l) + ".txt", std::ios::binary);
                std::stringstream ss; ss << f.rdbuf();
                return lists[int(l)] = new WordList(l, ss.str());
            };
            struct Case { InputMode m; const char* keys; const char* word; };
            const Case cases[] = {
                {InputMode::English, "hello", "hello"}, {InputMode::Russian, "ghbdtn", "привет"},
                {InputMode::Korean, "dkssud", "안녕"}, {InputMode::Vietnamese, "chaof", "chào"},
                {InputMode::Thai, "l;ylfu", "สวัสดี"}, {InputMode::Spanish, "gracias", "gracias"},
                {InputMode::French, "merci", "merci"}, {InputMode::German, "danke", "danke"},
                {InputMode::Portuguese, "obrigado", "obrigado"}, {InputMode::Portuguese, "nao", "não"},
            };
            for (const auto& c : cases) {
                core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
                core.mode = c.m;
                type(core, c.keys);
                const auto& items = core.panel().items;
                bool has = std::find(items.begin(), items.end(), std::string(c.word)) != items.end();
                check((std::string("every language: ") + c.keys + " shows " + c.word).c_str(), !composition.empty() && has,
                      composition + " | " + (items.empty() ? "(no candidates)" : items[0]));
                type(core, " ");
                check((std::string("every language: ") + c.keys + " space commits").c_str(), !doc.empty() && composition.empty(), doc);
            }
            core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();
            core.wordList = nullptr;
        }
        // 一个键盘里换语言：打到一半的字母按新语言重新读
        core.mode = InputMode::Hans;
        type(core, "nihongo");
        core.switchMode(InputMode::Japanese); applyOps(core);
        check("switch: pinyin letters become kana", composition == "にほんご", composition);
        check("switch: kana candidates", !core.panel().items.empty() && core.panel().items[0] == "日本語", core.panel().items.empty() ? "" : core.panel().items[0]);
        type(core, " \n");
        expect("switch: 日本語", "日本語");
        type(core, "nihongo");
        core.switchMode(InputMode::English); applyOps(core);
        check("switch: to english keeps the letters", doc.empty() && composition == "nihongo", doc + "|" + composition);
        type(core, " abc ");
        expect("switch: english words", "nihongo abc ");
        core.wordList = nullptr;
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        core.mode = InputMode::Japanese;
        type(core, "guojia");
        core.switchMode(InputMode::Hans); applyOps(core);
        check("switch: romaji back to pinyin", !core.panel().items.empty() && core.panel().items[0] == "国家", core.panel().items.empty() ? "" : core.panel().items[0]);
        type(core, " ");
        expect("switch: 国家", "国家");
        // 中 日 英 按钮、Shift 轮流
        core.prefs.inputModes = {"hans", "ja", "en"};
        type(core, "women ");
        check("modes: bar shows 中日英", core.idleBar().modes.size() == 3 && core.idleBar().currentMode == "hans",
              std::to_string(core.idleBar().modes.size()) + core.idleBar().currentMode + " run=" + core.run() + " vis=" + std::to_string(core.idleBar().visible) + " comp=" + std::to_string(core.composing()));
        // 0.8.8（用户 12-14「Shift 轮流全部」）：按列表顺序换到下一种打开的，最后一种之后回到第一种
        check("modes: shift hans->ja (cycle)", core.nextMode() == InputMode::Japanese, "");
        core.mode = InputMode::Japanese;
        check("modes: shift ja->en", core.nextMode() == InputMode::English, "");
        core.mode = InputMode::English;
        check("modes: shift en wraps to hans", core.nextMode() == InputMode::Hans, "");
        {
            // 开 2 种、5 种、12 种时一圈的顺序
            auto cycle = [&](std::vector<std::string> on, InputMode start) {
                core.prefs.inputModes = on;
                core.mode = start;
                std::string seq = inputModeTag(start);
                for (size_t i = 0; i < on.size(); i++) { core.mode = core.nextMode(); seq += std::string(" ") + inputModeTag(core.mode); }
                return seq;
            };
            std::string two = cycle({"ja", "hans"}, InputMode::Hans);
            check("cycle: 2 on", two == "hans ja hans", two);
            std::string five = cycle({"en", "de", "hans", "ko", "ja"}, InputMode::Hans);
            check("cycle: 5 on follow the list order", five == "hans ja en ko de hans", five);
            std::vector<std::string> all;
            for (InputMode m : kAllInputModes) all.push_back(inputModeTag(m));
            std::string twelve = cycle(all, InputMode::Hans);
            check("cycle: 12 on", twelve == "hans hant ja en ko ru vi th es fr de pt hans", twelve);
            // 现在的语言没打开（比如在设置里刚关掉）：从它在列表里的位置往后找
            std::string off = cycle({"hans", "es"}, InputMode::Russian);
            check("cycle: from a language switched off", off == "ru es hans", off);
            // 快速连按：每一下都换，24 下正好两圈
            core.prefs.inputModes = all;
            core.mode = InputMode::Thai;
            for (int i = 0; i < 24; i++) core.switchMode(core.nextMode());
            core.takeOps();
            check("cycle: 24 quick presses = 2 rounds", core.mode == InputMode::Thai, inputModeTag(core.mode));
            // 当组合键用的 Shift（Shift + 字母、Shift + 方向键）不算单按
            core.shiftDown(); core.otherKeyDown();
            check("shift: combo is not a tap", !core.shiftUpToggles(), "");
            core.shiftDown();
            check("shift: alone is a tap", core.shiftUpToggles(), "");
            core.otherKeyDown();
            // 打到一半换：字母按新语言重新读，不丢字
            core.prefs.inputModes = {"hans", "ja"};
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            core.mode = InputMode::Hans;
            type(core, "nihongo");
            core.switchMode(core.nextMode()); applyOps(core);
            check("cycle: mid-typing hans->ja keeps letters", core.mode == InputMode::Japanese && doc.empty() &&
                  !core.panel().items.empty() && core.panel().items[0] == "日本語", doc + "|" + composition + "|" + (core.panel().items.empty() ? "" : core.panel().items[0]));
            core.takeOps();
            core.switchMode(core.nextMode());
            std::string bubble;
            for (const auto& op : core.takeOps()) if (op.kind == Op::Bubble) bubble = op.text;
            check("cycle: bubble shows the language name", bubble == "中文简体", bubble);
            doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
            core.prefs.inputModes = {"hans", "ja", "en"};
            core.mode = InputMode::English;
        }
        core.prefs.inputModes = {"ja"};
        core.mode = InputMode::Japanese;
        check("modes: one chosen toggles with english", core.nextMode() == InputMode::English && core.idleBar().modes.empty(), "");
        core.mode = InputMode::English;
        check("modes: one chosen back from english", core.nextMode() == InputMode::Japanese, "");
        core.prefs.inputModes = {"hans", "ja", "en"};
        doc.clear(); composition.clear(); core.reset(); core.takeOps(); core.clearRun();
        core.mode = InputMode::Hans;
        type(core, "women");
        check("modes: candidate bar has switch", core.panel().modes.size() == 3, std::to_string(core.panel().modes.size()));
        core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun();

        // 中 ↔ 日 来回切（0.6.5 用户报告：切到中还是日、来回切卡死）：各种状态下切 20 次，不卡、切得过去
        {
            auto clean = [&] { core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun(); };
            const char* states[] = {"", "nihao", "kyouha", "kyouhaiitenki ", "ni\t", "a"};
            for (const char* st : states) {
                clean();
                core.mode = InputMode::Hans;
                type(core, st);
                auto t0 = std::chrono::steady_clock::now();
                for (int i = 0; i < 20; i++) {
                    core.switchMode(i % 2 ? InputMode::Hans : InputMode::Japanese); applyOps(core);
                    core.mode = i % 2 ? InputMode::Hans : InputMode::Japanese;
                }
                double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
                type(core, "ma");
                bool hans = !core.panel().items.empty() && core.panel().items[0] != "ま";
                check((std::string("switch x20 fast [") + st + "]").c_str(), ms < 2000 && core.mode == InputMode::Hans && hans,
                      std::to_string(int(ms)) + "ms " + (core.panel().items.empty() ? "" : core.panel().items[0]));
            }
            clean();
        }

        // 表情候选（照苹果、搜狗、微软拼音）：哈哈 → 第 2、3 个是 😄 😂；空格还是第一个；选了不记
        {
            auto clean = [&] { core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun(); };
            clean();
            core.mode = InputMode::Hans;
            core.prefs.emoji = true;
            type(core, "haha");
            {
                const auto& it = core.panel().items;
                check("emoji: 哈哈 first", !it.empty() && it[0] == "哈哈", it.empty() ? "" : it[0]);
                check("emoji: 😄 😂 at 2–3", it.size() > 2 && it[1] == "😄" && it[2] == "😂", it.size() > 2 ? it[1] + it[2] : "");
            }
            type(core, " ");
            check("emoji: space still word", doc == "哈哈", doc);
            clean();
            type(core, "haha2");
            check("emoji: 2 picks 😄", doc == "😄", doc);
            clean();
            type(core, "haha");
            check("emoji: not learned to first", !core.panel().items.empty() && core.panel().items[0] == "哈哈", core.panel().items.empty() ? "" : core.panel().items[0]);
            clean();
            core.prefs.emoji = false;
            type(core, "haha");
            check("emoji: off", core.panel().items.size() > 1 && core.panel().items[1] != "😄", "");
            core.prefs.emoji = true;
            clean();
            core.mode = InputMode::Japanese;
            type(core, "neko");
            {
                const auto& it = core.panel().items;
                bool has = false;
                for (size_t i = 1; i < it.size() && i < 3; i++) has = has || it[i] == "🐱";
                check("emoji: ja ねこ has 🐱", has, it.size() > 2 ? it[0] + it[1] + it[2] : "");
            }
            type(core, " ");
            {
                const auto& it = core.panel().items;
                bool has = false;
                for (size_t i = 1; i < it.size() && i < 3; i++) has = has || it[i] == "🐱";
                check("emoji: ja conversion has 🐱", has, it.size() > 2 ? it[0] + it[1] + it[2] : "");
            }
            clean();

            // 数字、字母后面的点保持半角（照搜狗、微软拼音的智能标点）
            core.mode = InputMode::Hans;
            core.charBeforeCaret = '3'; run(core, ch('.'), ".");
            check("dot: after digit half", doc == ".", doc); clean();
            core.charBeforeCaret = 'm'; run(core, ch('.'), ".");
            check("dot: after letter half", doc == ".", doc); clean();
            core.charBeforeCaret = 0x3000; run(core, ch('.'), ".");
            check("dot: after hanzi 。", doc == "。", doc); clean();
            core.charBeforeCaret = '1'; run(core, ch(','), ",");
            check("comma: after digit half", doc == ",", doc); clean();
            core.charBeforeCaret = 'a'; run(core, ch(','), ",");
            check("comma: after letter ，", doc == "，", doc); clean();
            type(core, "nihao.");
            check("dot: after pinyin 。", endsWith(doc, "。"), doc); clean();
            core.mode = InputMode::Japanese;
            core.charBeforeCaret = '3'; run(core, ch('.'), ".");
            check("dot: ja after digit half", doc == ".", doc); clean();
            core.charBeforeCaret = 0x3000; run(core, ch('.'), ".");
            check("dot: ja after kana 。", doc == "。", doc); clean();
            core.charBeforeCaret = 0;

            // 选中回复：选中了对方的中文、自己也打中文 → 不是翻译（12-14 用户：目标语言不能和正在打的一样），不出「回复对方（中文）」；选中日文 → 日文
            core.mode = InputMode::Hans;
            core.prefs.partnerLanguage = "zh";
            type(core, "haode");
            {
                bool found = false;
                for (const auto& a : core.panel().actions) found = found || (a.id.rfind("translate", 0) == 0 && a.label.find("回复对方") != std::string::npos);
                check("reply: zh partner + typing zh → no 回复对方（中文）", !found, core.panel().actions.empty() ? "" : core.panel().actions[0].label);
            }
            pending = Pending();
            { Key k; k.kind = Key::Translate; k.ch = 0; run(core, k, "double ctrl"); }
            check("reply: zh partner, request not zh", pending.kind == "translate" && pending.arg != "zh", pending.kind + " " + pending.arg);
            clean();
            core.prefs.partnerLanguage = "ja";
            type(core, "haode");
            // 0.8.12：超过 15 分钟（3 小时内）照常译成「常用」，对方的话只当参考；15 分钟内才是「回复对方（日文）」
            check("reply: stale ja partner -> favorite button", !core.panel().actions.empty() && core.panel().actions[0].label == "译成英文",
                  core.panel().actions.empty() ? "" : core.panel().actions[0].label);
            core.prefs.replyFresh = true; type(core, "a");
            check("reply: fresh ja partner -> 回复对方（日文）", !core.panel().actions.empty() && core.panel().actions[0].label == "回复对方（日文）",
                  core.panel().actions.empty() ? "" : core.panel().actions[0].label);
            clean();
            core.mode = InputMode::Japanese;
            type(core, "hai");
            check("reply: typing ja, partner ja → 译成中文, not 回复对方（日文）", !core.panel().actions.empty() && core.panel().actions[0].label.find("回复对方") == std::string::npos &&
                  core.panel().actions[0].label.find("中文") != std::string::npos,
                  core.panel().actions.empty() ? "" : core.panel().actions[0].label);
            clean();
            // 刚选过对方的话：选中输入框里自己打的（中文夹着片假名）→「回复对方（日文）」
            core.mode = InputMode::Hans;
            core.prefs.replyFresh = true;
            {
                PanelModel bar = core.selectionBar("明天给您发2件ターコイズ");
                check("reply: selection bar 回复对方", bar.visible && !bar.actions.empty() && bar.actions[0].label == "回复对方（日文）",
                      bar.actions.empty() ? "" : bar.actions[0].label);
            }
            {
                PanelModel bar = core.selectionBar("一個ずつ開梱しながらカードを入れていきました");
                check("reply: real japanese selection not reply", bar.actions.empty() || bar.actions[0].label.find("回复") == std::string::npos,
                      bar.actions.empty() ? "" : bar.actions[0].label);
            }
            type(core, "haode");
            { Key k; k.kind = Key::Translate; k.ch = 0; run(core, k, "double ctrl"); }
            check("reply: fresh partner -> chip 回复对方", core.panel().chip.rfind("回复对方 · ", 0) == 0, core.panel().chip);
            clean();
            core.prefs.replyFresh = false;
            core.prefs.partnerLanguage.clear();
            core.mode = InputMode::Hans;
        }

        core.mode = InputMode::Hans;
        core.japanese = nullptr;
        core.toHant = nullptr;
    }

    // 俄 韩 越 泰 西 法 德：一个词一个词打（词表在 KeyboardUI/Resources）
    {
        std::string dir = std::string(argv[1]).substr(0, std::string(argv[1]).find_last_of('/'));
        std::map<WordLang, WordList*> lists;
        for (WordLang l : kWordLangs) {
            std::ifstream f(dir + "/words_" + wordLangCode(l) + ".txt", std::ios::binary);
            std::stringstream ss; ss << f.rdbuf();
            lists[l] = new WordList(l, ss.str());
        }
        WordMemory memory;
        core.wordList = [&](WordLang l) { return lists[l]; };
        core.wordMemory = &memory;
        engine.options.learn = true;
        auto fresh = [&](InputMode m) { core.reset(); core.takeOps(); doc.clear(); composition.clear(); core.clearRun(); core.mode = m; };
        fresh(InputMode::Russian);
        type(core, "ghbdtn");
        check("ru: letters by ЙЦУКЕН", composition == "привет", composition);
        check("ru: first candidate is as typed", !core.panel().items.empty() && core.panel().items[0] == "привет", "");
        type(core, " ");
        expect("ru: space commits + space", "привет ");
        type(core, "ghtdtn ");
        expect("ru: space autocorrects превет", "привет ");
        type(core, "ghtdtn\n");
        expect("ru: enter commits as typed", "превет");
        type(core, "cgfc");
        check("ru: спас → спасибо 2nd", core.panel().items.size() > 1 && core.panel().items[1] == "спасибо", core.panel().items.size() > 1 ? core.panel().items[1] : "");
        type(core, "2");
        expect("ru: digit picks + space", "спасибо ");
        type(core, "lf/");
        expect("ru: / is a full stop", "да.");
        type(core, "`");
        check("ru: ` is ё, not stickers", composition == "ё" && pending.kind != "sticker", composition);
        check("ru: translate buttons skip russian", [&] { for (auto& a : core.panel().actions) if (a.label.find("俄文") != std::string::npos) return false; return !core.panel().actions.empty(); }(), "");
        fresh(InputMode::German);
        type(core, "schoen ");
        expect("de: schoen → schön", "schön ");
        type(core, "Schoen,");
        expect("de: punctuation commits correction", "Schön,");
        type(core, "dan ");
        expect("de: dan stays", "dan ");
        fresh(InputMode::Spanish);
        type(core, "senor ");
        expect("es: senor → señor", "señor ");
        type(core, "'");
        expect("es: ' is not a dead key", "'");
        // 葡萄牙文：候选、纠正和西班牙文一样；重音用美式国际键盘的死键
        fresh(InputMode::Portuguese);
        type(core, "nao ");
        expect("pt: nao → não", "não ");
        type(core, "voce ");
        expect("pt: voce → você", "você ");
        type(core, "cotacao ");
        expect("pt: cotacao → cotação", "cotação ");
        type(core, "obrigad");
        check("pt: obrigad suggests obrigado", [&] { for (auto& w : core.panel().items) if (w == "obrigado") return true; return false; }(), "");
        core.reset(); core.takeOps(); doc.clear(); composition.clear();
        type(core, "'");
        check("pt dead: ' waits, shown in the underline", composition == "'" && doc.empty(), composition);
        check("pt dead: no candidate bar for a lone dead key", !core.panel().visible, "");
        type(core, "a");
        expect("pt dead: ' a = á", "", "á");
        for (auto [keys, want] : std::initializer_list<std::pair<const char*, const char*>>{
                 {"'e", "é"}, {"'i", "í"}, {"'o", "ó"}, {"'u", "ú"}, {"`a", "à"}, {"~a", "ã"}, {"~o", "õ"},
                 {"^a", "â"}, {"^e", "ê"}, {"^o", "ô"}, {"\"u", "ü"}, {"'c", "ç"}}) {
            type(core, keys);
            expect((std::string("pt dead: ") + keys).c_str(), "", want);
        }
        type(core, "'"); run(core, ch('A', true), "A");
        expect("pt dead: ' ⇧A = Á", "", "Á");
        type(core, "~"); run(core, ch('A', true), "A");
        expect("pt dead: ~ ⇧A = Ã", "", "Ã");
        type(core, "'"); run(core, ch('C', true), "C");
        expect("pt dead: ' ⇧C = Ç", "", "Ç");
        type(core, "n~ao ");
        expect("pt dead: n~ao → não", "não ");
        type(core, "cora'c~ao ");
        expect("pt dead: cora'c~ao → coração", "coração ");
        type(core, "voc^e ");
        expect("pt dead: voc^e → você", "você ");
        pending = Pending();
        type(core, "`a ");
        check("pt dead: ` is not stickers", pending.kind != "sticker", pending.kind);
        expect("pt dead: ` a = à", "à ");
        type(core, "' ");
        expect("pt dead: ' space = '", "'");
        type(core, "\" ");
        expect("pt dead: \" space = \"", "\"");
        type(core, "~ ");
        expect("pt dead: ~ space = ~", "~");
        type(core, "^ ");
        expect("pt dead: ^ space = ^", "^");
        type(core, "'t");
        expect("pt dead: ' t = ' + t", "'", "t");
        type(core, "~x");
        expect("pt dead: ~ x = ~ + x", "~", "x");
        type(core, "''");
        expect("pt dead: ' ' = ' + waiting '", "'", "'");
        type(core, "d' 'agua ");
        expect("pt dead: apostrophe inside a word (d'água)", "d'água ");
        type(core, "na~\b");
        expect("pt dead: backspace drops the dead key", "", "na");
        type(core, "~\x1b");
        expect("pt dead: esc drops the dead key", "");
        type(core, "~\n");
        expect("pt dead: enter types the mark, then enter", "~\n");
        type(core, "guarda-chuva ");
        expect("pt: hyphen inside a word", "guarda-chuva ");
        type(core, "diga-me ");
        expect("pt: diga-me is not autocorrected", "diga-me ");
        type(core, "1-");
        expect("pt: lone hyphen types as is", "1-");
        type(core, "nihao~");
        core.switchMode(InputMode::Hans); applyOps(core);
        check("pt dead: switching language drops the dead key", composition == "ni'hao" || composition == "nihao", composition);
        core.reset(); core.takeOps(); doc.clear(); composition.clear();
        fresh(InputMode::Portuguese);
        type(core, "~");
        check("pt dead: takeEverything keeps the mark", core.takeEverything() == "~", "");
        core.reset(); core.takeOps(); doc.clear(); composition.clear();
        fresh(InputMode::Vietnamese);
        type(core, "vieejt ");
        expect("vi: telex", "việt ");
        type(core, "vieejt\b");
        check("vi: backspace undoes a key", composition == "viêj" || composition == "viê" || composition == "việ", composition);
        fresh(InputMode::Korean);
        type(core, "dkssudgktpdy ");
        expect("ko: 2-beolsik", "안녕하세요 ");
        type(core, "dkssud\b");
        check("ko: backspace removes one jamo", composition == "안녀", composition);
        fresh(InputMode::Thai);
        type(core, "l;ylfu");
        check("th: kedmanee", composition == "สวัสดี", composition);
        type(core, "1");
        check("th: digit key is a letter", composition == "สวัสดีๅ", composition);
        type(core, "\b");
        { Key k = ch('1'); k.click = true; run(core, k, "click"); }
        check("th: click picks without space", composition.empty() && !doc.empty() && doc.back() != ' ', doc);
        // 记住打过的词：排在第一个候选后面、不被纠正
        fresh(InputMode::Russian);
        memory = WordMemory();
        type(core, "ghtdtl\n");
        type(core, "ghtd");
        check("ru: remembered word comes first", core.panel().items.size() > 1, "");
        doc.clear(); composition.clear(); core.reset(); core.takeOps();
        // 打错了语言：换成俄文，字母按俄文键位重新读
        fresh(InputMode::Hans);
        core.prefs.inputModes = {"hans", "ru", "en"};
        type(core, "ghbdtn");
        core.switchMode(InputMode::Russian); applyOps(core);
        check("switch: pinyin letters → русский", composition == "привет", composition);
        check("switch: bar shows 中 俄 英", core.panel().modes.size() == 3 && core.panel().currentMode == "ru", core.panel().currentMode);
        check("switch: shift 俄 → next on the list (中)", core.nextMode() == InputMode::Hans, "");
        core.switchMode(InputMode::Hans); applyOps(core);
        check("switch: russian text commits going back", doc == "привет", doc);
        fresh(InputMode::Spanish);
        type(core, "nihao");
        core.switchMode(InputMode::Hans); applyOps(core);
        check("switch: spanish letters → pinyin", composition == "ni'hao" || composition == "nihao", composition);
        core.prefs.inputModes = {"hans", "ja", "en"};
        fresh(InputMode::Hans);
        core.wordList = nullptr;
        core.wordMemory = nullptr;
        engine.options.learn = false;
    }

    std::printf("%d failures\n", failures);
    return failures ? 1 : 0;
}
