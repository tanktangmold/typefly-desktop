// 每种语言的合格线（tools/lang_checks/*.txt，三个平台同一份）在 Windows 的引擎上跑一遍。
// 规则照 tools/lang_check/main.swift。用法：tests/lang_check.sh [语言代码…] [-v]
//   lang_check <词库文件夹 KeyboardUI/Resources> <清单文件夹 tools/lang_checks> <hant_map.txt> [语言代码…] [-v]
// 和 Windows 上一样：俄 韩 越 泰 西 法 德 葡不用系统拼写检查（Windows 默认没装这些语言的）；
// 英文也一样用词表（words_en.txt）；Windows 上还有自带的英文拼写检查，这里没有（只会更严）
#include <algorithm>
#include <array>
#include <cstdio>
#include <fstream>
#include <map>
#include <sstream>
#include <string>
#include <vector>

#include "../engine/HantMap.h"
#include "../engine/JapaneseEngine.h"
#include "../engine/PinyinEngine.h"
#include "../engine/WordLanguages.h"

using namespace typefly;

static std::string read(const std::string& p) {
    std::ifstream f(p, std::ios::binary);
    std::stringstream s;
    s << f.rdbuf();
    return s.str();
}

static std::vector<std::string> split(const std::string& s, char sep) {
    std::vector<std::string> out;
    size_t a = 0;
    while (true) {
        size_t b = s.find(sep, a);
        out.push_back(s.substr(a, b == std::string::npos ? std::string::npos : b - a));
        if (b == std::string::npos) break;
        a = b + 1;
    }
    return out;
}

static std::vector<std::string> chars(const std::string& s) {
    std::vector<std::string> out;
    for (size_t i = 0; i < s.size();) {
        size_t n = 1;
        unsigned char c = s[i];
        if (c >= 0xF0) n = 4; else if (c >= 0xE0) n = 3; else if (c >= 0xC0) n = 2;
        out.push_back(s.substr(i, n));
        i += n;
    }
    return out;
}

static std::string lowerStr(const std::string& s) { return fromU32(uni::lower(toU32(s))); }

// MARK: - 其他语言的整体质量（<语言>-quality.txt），判分照 tools/lang_check/main.swift 的 otherQuality

/// 韩文音节拆回两班式按的字母（각 → ㄱㅏㄱ，닭 → ㄷㅏㄹㄱ），照 Swift 的 Hangul.jamoSequence
static std::u32string jamoSequence(const std::u32string& s) {
    static const std::u32string ini = U"ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ";
    static const std::u32string med = U"ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ";
    static const std::u32string fin = U" ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ";
    static const std::u32string vp = U"ㅗㅏㅘㅗㅐㅙㅗㅣㅚㅜㅓㅝㅜㅔㅞㅜㅣㅟㅡㅣㅢ";
    static const std::u32string fp = U"ㄱㅅㄳㄴㅈㄵㄴㅎㄶㄹㄱㄺㄹㅁㄻㄹㅂㄼㄹㅅㄽㄹㅌㄾㄹㅍㄿㄹㅎㅀㅂㅅㅄ";
    std::u32string out;
    for (char32_t u : s) {
        if (u < 0xAC00 || u > 0xD7A3) { out += u; continue; }
        int i = int(u - 0xAC00), l = i / (21 * 28), v = (i / 28) % 21, t = i % 28;
        out += ini[l];
        char32_t jung = med[v];
        bool split = false;
        for (size_t k = 0; k + 2 < vp.size(); k += 3) if (vp[k + 2] == jung) { out += vp[k]; out += vp[k + 1]; split = true; break; }
        if (!split) out += jung;
        if (t > 0) {
            char32_t jong = fin[t];
            bool sp = false;
            for (size_t k = 0; k + 2 < fp.size(); k += 3) if (fp[k + 2] == jong) { out += fp[k]; out += fp[k + 1]; sp = true; break; }
            if (!sp) out += jong;
        }
    }
    return out;
}

/// 越南文的字 → Telex 按键（照 Swift 的 telexKeys：声调键放最后）
static std::u32string telexKeys(const std::u32string& w) {
    std::u32string keys;
    char32_t tone = 0;
    for (char32_t ch : w) {
        std::u32string base;
        for (char32_t u : uni::nfd(std::u32string(1, ch))) {
            switch (u) {
            case 0x301: tone = 's'; break;
            case 0x300: tone = 'f'; break;
            case 0x309: tone = 'r'; break;
            case 0x303: tone = 'x'; break;
            case 0x323: tone = 'j'; break;
            default: base += u;
            }
        }
        // 再合回去（â ă ê ô ơ ư 是字母 + 符号）
        std::u32string b;
        for (char32_t u : base) {
            if (!b.empty()) if (char32_t c = uni::compose(b.back(), u)) { b.back() = c; continue; }
            b += u;
        }
        bool up = b.size() == 1 && uni::isUpper(b[0]);
        std::u32string lb = uni::lower(b), k;
        if (lb == U"â") k = U"aa"; else if (lb == U"ă") k = U"aw"; else if (lb == U"ê") k = U"ee"; else if (lb == U"ô") k = U"oo";
        else if (lb == U"ơ") k = U"ow"; else if (lb == U"ư") k = U"uw"; else if (lb == U"đ") k = U"dd"; else k = b;
        if (up && !k.empty()) k[0] = uni::upper(k[0]);
        keys += k;
    }
    if (tone) keys += tone;
    return keys;
}

/// 越南文比较：只比字母和声调（声调放哪个元音上有新旧两种写法）
static bool viSame(const std::u32string& a, const std::u32string& b) {
    auto split = [](const std::u32string& s) {
        std::u32string base, tones;
        for (char32_t u : uni::nfd(s)) {
            if (u == 0x301 || u == 0x300 || u == 0x309 || u == 0x303 || u == 0x323) tones += u; else base += u;
        }
        return std::make_pair(base, tones);
    };
    return split(a) == split(b);
}

static bool hiragana(char32_t u) { return u >= 0x3041 && u <= 0x309F; }

static std::string otherQuality(const std::string& code, const std::string& res, const std::string& checks, bool verbose,
                                JapaneseEngine& ja, bool& jaReady, std::string& jaDict, std::string& jaConn,
                                std::map<std::string, WordList*>& lists) {
    const std::string lang = code.substr(0, code.size() - 8);
    std::string text = read(checks + "/" + code + ".txt");
    if (text.empty()) return "";
    std::vector<int> floor;
    int top1 = 0, top5 = 0, fake = 0, total = 0;
    std::map<std::string, std::array<int, 4>> byKind;
    std::vector<std::string> order;
    WordLang wl = WordLang::English;
    bool isWord = false;
    for (WordLang x : kWordLangs) if (wordLangCode(x) == lang) { wl = x; isWord = true; }
    if (lang == "ja" && !jaReady) {
        jaDict = read(res + "/ja_dict.txt");
        jaConn = read(res + "/ja_conn.bin");
        ja.load(jaDict.data(), jaDict.size(), reinterpret_cast<const unsigned char*>(jaConn.data()), jaConn.size());
        ja.loadPhrases(read(res + "/ja_phrases.txt"));
        jaReady = true;
    }
    if (isWord && !lists.count(lang)) lists[lang] = new WordList(wl, read(res + "/words_" + lang + ".txt"));
    for (auto line : split(text, '\n')) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.rfind("# 底线", 0) == 0) {
            floor.clear();
            for (const auto& w : split(line, ' ')) if (!w.empty() && isdigit((unsigned char)w[0])) floor.push_back(atoi(w.c_str()));
        }
        if (line.empty() || line[0] == '#') continue;
        auto p = split(line, '\t');
        if (p.size() < 3) continue;
        const std::string kind = p[0], input = p[1], want = p[2];
        bool ok1 = false, ok5 = false, bad = false;
        std::vector<std::string> shown;
        if (lang == "ja") {
            auto r = chars(input);
            if (kind == "sentence") {
                auto segs = ja.segments(r);
                std::string out, joined;
                for (const auto& s : segs) { out += s.surface; joined += (joined.empty() ? "" : "|") + s.surface; }
                shown = {joined};
                ok1 = out == want; ok5 = ok1;
                // 虚幻：原文是平假名的一个假名（助词）被换成了汉字
                std::vector<std::tuple<int, int, std::u32string>> spans;
                int pos = 0;
                if (p.size() > 3)
                    for (const auto& u : split(p[3], ' ')) {
                        if (u.empty()) continue;
                        size_t c = u.find(':');
                        std::u32string o = toU32(u.substr(0, c));
                        int n = c == std::string::npos ? 0 : int(toU32(u.substr(c + 1)).size());
                        spans.push_back({pos, pos + n, o});
                        pos += n;
                    }
                for (const auto& s : segs) {
                    int a = s.start, b = s.start + s.length;
                    bool any = false, allHira = true;
                    for (const auto& [x, y, o] : spans) {
                        if (!(x < b && y > a)) continue;
                        any = true;
                        for (char32_t u : o) if (!hiragana(u)) allHira = false;
                    }
                    bool changed = false;
                    for (char32_t u : toU32(s.surface)) if (!hiragana(u) && u != 0x30FC) changed = true;
                    if (any && allHira && changed && s.length == 1) bad = true;
                }
            } else {
                int n = int(r.size());
                std::vector<std::string> c;
                for (const auto& x : ja.ranked(ja.candidates(r, 30), input, n)) if (x.consumed == n) c.push_back(x.word);
                for (size_t i = 0; i < c.size() && i < 5; i++) shown.push_back(c[i]);
                ok1 = !c.empty() && c[0] == want;
                ok5 = std::find(shown.begin(), shown.end(), want) != shown.end();
            }
        } else if (isWord) {
            std::string typed = input;
            if (kind == "compose" || kind == "order") {
                WordComposer comp;
                comp.lang = wl;
                std::u32string in = toU32(input);
                comp.keys = wl == WordLang::Korean ? jamoSequence(in) : wl == WordLang::Vietnamese ? telexKeys(in) : in;
                std::u32string t = comp.text();
                ok1 = wl == WordLang::Vietnamese ? viSame(t, toU32(want)) : t == toU32(want);
                ok5 = ok1; bad = !ok1;
                shown = {fromU32(t)};
            } else {
                std::map<std::string, int> none;
                WordSuggestions s = suggestWords(typed, *lists[lang], none, nullptr);
                std::string space = s.correction.empty() ? typed : s.correction;
                std::vector<std::string> rank;
                if (kind == "prefix") { for (const auto& x : s.items) if (x != typed) rank.push_back(x); }
                else { rank.push_back(space); for (const auto& x : s.items) if (x != space) rank.push_back(x); }
                for (size_t i = 0; i < rank.size() && i < 5; i++) shown.push_back(rank[i]);
                std::string lw = lowerStr(want);
                if (kind == "keep") {
                    ok1 = space == typed;
                    ok5 = std::find(shown.begin(), shown.end(), want) != shown.end();
                    bad = space != typed;
                } else {
                    ok1 = !rank.empty() && lowerStr(rank[0]) == lw;
                    for (const auto& x : shown) ok5 = ok5 || lowerStr(x) == lw;
                    // 只是给打的加上重音（hute → Hüte）不算乱改；改了字母、又不是要的词才算
                    auto f = [&](const std::string& x) { return foldWord(toU32(x), wl); };
                    bad = kind != "prefix" && f(space) != f(typed) && f(space) != f(want);
                }
            }
        } else continue;
        total++;
        if (ok1) top1++;
        if (ok5) top5++;
        if (bad) fake++;
        if (!byKind.count(kind)) { order.push_back(kind); byKind[kind] = {0, 0, 0, 0}; }
        auto& k = byKind[kind];
        k[0] += ok1; k[1] += ok5; k[2] += bad; k[3]++;
        if (verbose || bad || !ok1) {
            std::string l = code + " " + (bad ? "✗虚" : ok1 ? "✓" : ok5 ? "△" : "✗") + " [" + kind + "] " + input + " → " + want + " ";
            for (const auto& x : shown) l += " " + x;
            printf("%s\n", l.c_str());
        }
    }
    std::string kinds;
    for (const auto& k : order) {
        auto& v = byKind[k];
        kinds += (kinds.empty() ? "" : "，") + k + " " + std::to_string(v[0]) + "/" + std::to_string(v[1]) + "/" + std::to_string(v[2]) + "/" + std::to_string(v[3]);
    }
    // Windows 自己的底线（tests/quality_floor_win.txt）：Mac 的底线里有系统词典，数字不一样
    std::vector<int> win;
    for (const auto& l : split(read("quality_floor_win.txt"), '\n')) {
        auto w = split(l, ' ');
        if (w.size() >= 4 && w[0] == code) win = {atoi(w[1].c_str()), atoi(w[2].c_str()), atoi(w[3].c_str())};
    }
    bool worse = win.size() >= 3 && (top1 < win[0] || top5 < win[1] || fake > win[2]);
    std::string q = code + "  首选 " + std::to_string(top1) + "/" + std::to_string(total) + "  前5 " + std::to_string(top5) + "/" +
                    std::to_string(total) + "  虚幻 " + std::to_string(fake);
    if (win.size() >= 3)
        q += "（Windows 底线 " + std::to_string(win[0]) + " / " + std::to_string(win[1]) + " / " + std::to_string(win[2]) + (worse ? "，退步了 ✗" : "") + "）";
    if (floor.size() >= 3)
        q += "（Mac " + std::to_string(floor[0]) + " / " + std::to_string(floor[1]) + " / " + std::to_string(floor[2]) + "）";
    return q + "\n  （各类 首选/前5/虚幻/共：" + kinds + "）";
}

struct Check { std::string kind, input; std::vector<std::string> expected; size_t top; };

int main(int argc, char** argv) {
    if (argc < 4) { fprintf(stderr, "usage: lang_check <resources> <checks> <hant_map.txt> [langs] [-v]\n"); return 2; }
    std::string res = argv[1], checks = argv[2], hantPath = argv[3];
    bool verbose = false;
    std::vector<std::string> langs;
    for (int i = 4; i < argc; i++) {
        std::string a = argv[i];
        if (a == "-v") verbose = true; else langs.push_back(a);
    }
    if (langs.empty()) langs = {"zh", "zh-Hant", "ja", "en", "ru", "ko", "vi", "th", "es", "fr", "de", "pt", "zh-quality",
                                "ja-quality", "en-quality", "ru-quality", "ko-quality", "vi-quality", "th-quality",
                                "es-quality", "fr-quality", "de-quality", "pt-quality"};

    PinyinEngine pinyin;
    bool pinyinReady = false;
    HantMap hant;
    JapaneseEngine ja;
    std::string jaDict, jaConn;
    bool jaReady = false;
    std::map<std::string, WordList*> lists;

    int allPass = 0, allTotal = 0;
    std::vector<std::string> summary, qualityLines;
    for (const auto& code : langs) {
        // 中文整体质量（zh-quality.txt）：不要求全过，数首选、前 5 个里各有几条对；「# 底线 首选 N 前5 M」是上一版的数，低于它算退步
        if (code.size() > 8 && code.compare(code.size() - 8, 8, "-quality") == 0 && code != "zh-quality") {
            std::string q = otherQuality(code, res, checks, verbose, ja, jaReady, jaDict, jaConn, lists);
            if (!q.empty()) qualityLines.push_back(q);
            continue;
        }
        if (code.size() > 8 && code.compare(code.size() - 8, 8, "-quality") == 0) {
            if (!pinyinReady) { pinyin.load(res + "/pinyin_dict.txt", res + "/pinyin_bigram.txt"); pinyinReady = true; }
            int floor1 = 0, floor5 = 0, top1 = 0, top5 = 0, total = 0;
            std::vector<std::string> order;
            std::map<std::string, std::array<int, 3>> byKind;
            for (auto line : split(read(checks + "/" + code + ".txt"), '\n')) {
                if (!line.empty() && line.back() == '\r') line.pop_back();
                if (line.rfind("# 底线", 0) == 0) {
                    std::vector<int> nums;
                    for (const auto& w : split(line, ' ')) if (!w.empty() && isdigit((unsigned char)w[0])) nums.push_back(atoi(w.c_str()));
                    if (nums.size() >= 2) { floor1 = nums[0]; floor5 = nums[1]; }
                }
                if (line.empty() || line[0] == '#') continue;
                auto p = split(line, '\t');
                if (p.size() < 3) continue;
                auto expected = split(p[2], '|');
                Suggestion s = pinyin.suggest(p[1]);
                int r = -1;
                for (size_t i = 0; i < s.candidates.size() && i < 5 && r < 0; i++)
                    for (const auto& e : expected) if (e == s.candidates[i].word) { r = int(i); break; }
                total++;
                if (r == 0) top1++;
                if (r >= 0) top5++;
                if (!byKind.count(p[0])) order.push_back(p[0]);
                auto& k = byKind[p[0]];
                k[2]++; if (r == 0) k[0]++; if (r >= 0) k[1]++;
                if (verbose || r != 0) {
                    std::string l = code + " " + (r == 0 ? "✓" : r > 0 ? "△" : "✗") + " [" + p[0] + "] " + p[1] + " → " + p[2] + " ";
                    for (size_t i = 0; i < s.candidates.size() && i < 5; i++) l += " " + s.candidates[i].word;
                    printf("%s\n", l.c_str());
                }
            }
            std::string kinds;
            for (const auto& k : order) {
                auto& v = byKind[k];
                kinds += (kinds.empty() ? "" : "，") + k + " " + std::to_string(v[0]) + "/" + std::to_string(v[1]) + "/" + std::to_string(v[2]);
            }
            bool worse = top1 < floor1 || top5 < floor5;
            std::string q = code + "  首选 " + std::to_string(top1) + "/" + std::to_string(total) + "  前5 " + std::to_string(top5) + "/" + std::to_string(total);
            if (floor1 > 0) q += "（底线 " + std::to_string(floor1) + " / " + std::to_string(floor5) + (worse ? "，退步了 ✗" : "") + "）";
            qualityLines.push_back(q + "\n  （各类 首选/前5/共：" + kinds + "）");
            continue;
        }
        std::vector<Check> list;
        for (auto line : split(read(checks + "/" + code + ".txt"), '\n')) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            if (line.empty() || line[0] == '#') continue;
            auto p = split(line, '\t');
            if (p.size() < 3) continue;
            size_t top = p.size() > 3 ? size_t(std::max(1, atoi(p[3].c_str()))) : (p[0] == "everyday" ? 3 : 5);
            list.push_back({p[0], p[1], split(p[2], '|'), top});
        }
        if (list.empty()) { printf("%s：没有清单\n", code.c_str()); continue; }
        int pass = 0;
        std::map<std::string, std::pair<int, int>> byKind;
        std::vector<std::string> fails;
        for (const auto& c : list) {
            auto words = split(c.input, ' ');
            std::string typed = words.back();
            bool same = false;
            for (const auto& e : c.expected) same = same || lowerStr(e) == lowerStr(typed);
            std::vector<std::string> cands;
            bool kept = true;   // same 时：空格不会把它改掉
            if (code == "zh" || code == "zh-Hant") {
                if (!pinyinReady) {
                    pinyin.load(res + "/pinyin_dict.txt", res + "/pinyin_bigram.txt");
                    if (code == "zh-Hant" || std::find(langs.begin(), langs.end(), "zh-Hant") != langs.end()) hant.load(read(hantPath));
                    pinyinReady = true;
                }
                Suggestion s = pinyin.suggest(c.input);
                for (const auto& x : s.candidates)
                    if (x.consumed == int(s.tokens.size()) || x.consumesAll)
                        cands.push_back(code == "zh-Hant" ? hant.convert(x.word) : x.word);
            } else if (code == "ja") {
                if (!jaReady) {
                    jaDict = read(res + "/ja_dict.txt");
                    jaConn = read(res + "/ja_conn.bin");
                    ja.load(jaDict.data(), jaDict.size(), reinterpret_cast<const unsigned char*>(jaConn.data()), jaConn.size());
                    ja.loadPhrases(read(res + "/ja_phrases.txt"));
                    jaReady = true;
                }
                auto r = chars(c.input);
                int n = int(r.size());
                for (const auto& x : ja.ranked(ja.candidates(r, 30), c.input, n))
                    if (x.consumed == n) cands.push_back(x.word);
            } else {
                WordLang l;
                bool found = false;
                for (WordLang x : kWordLangs)
                    if (wordLangCode(x) == code) { l = x; found = true; }
                if (!found) continue;
                if (!lists.count(code)) lists[code] = new WordList(l, read(res + "/words_" + code + ".txt"));
                std::map<std::string, int> none;
                WordSuggestions s = suggestWords(typed, *lists[code], none, nullptr);
                if (same) {
                    kept = s.correction.empty() || lowerStr(s.correction) == lowerStr(typed);
                    if (kept) cands.push_back(typed);
                } else {
                    cands.assign(s.items.begin() + std::min<size_t>(1, s.items.size()), s.items.end());
                }
            }
            bool cjk = code == "zh" || code == "zh-Hant" || code == "ja";
            auto fold = [&](const std::string& s) { return cjk ? s : lowerStr(s); };
            int rank = -1;
            for (size_t i = 0; i < cands.size() && i < c.top && rank < 0; i++)
                for (const auto& e : c.expected)
                    if (fold(e) == fold(cands[i])) { rank = int(i); break; }
            bool ok = same ? kept && !cands.empty() : rank >= 0;
            if (ok) pass++;
            auto& k = byKind[c.kind];
            k.second++;
            if (ok) k.first++;
            std::string exp;
            for (size_t i = 0; i < c.expected.size(); i++) exp += (i ? "|" : "") + c.expected[i];
            std::string line = std::string(ok ? "✓" : "✗") + " [" + c.kind + "] " + c.input + " → " + exp + "  ";
            if (same) line += ok ? "不会被改" : "会被空格改掉";
            else {
                line += (rank >= 0 ? "#" + std::to_string(rank + 1) : std::string("—")) + "  ";
                for (size_t i = 0; i < cands.size() && i < 6; i++) line += (i ? " " : "") + cands[i];
            }
            if (!ok) fails.push_back(line);
            if (verbose) printf("%s %s\n", code.c_str(), line.c_str());
        }
        allPass += pass;
        allTotal += int(list.size());
        std::string kinds;
        for (const char* k : {"everyday", "name", "new", "phrase", "prefix", "typo"})
            if (byKind.count(k)) kinds += std::string(kinds.empty() ? "" : "，") + k + " " + std::to_string(byKind[k].first) + "/" + std::to_string(byKind[k].second);
        summary.push_back(code + "  " + std::to_string(pass) + "/" + std::to_string(list.size()) + "  （" + kinds + "）");
        if (!verbose) for (const auto& f : fails) printf("%s %s\n", code.c_str(), f.c_str());
    }
    printf("——\n");
    for (const auto& s : summary) printf("%s\n", s.c_str());
    printf("合计 %d/%d\n", allPass, allTotal);
    for (const auto& q : qualityLines) printf("%s\n", q.c_str());
}
