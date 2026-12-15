// 拼音、日文、英文以外的输入语言：俄 韩 越 泰 西 法 德 葡。照 KeyboardUI/WordLanguages.swift、Hangul.swift 移植（规则以那两个文件为准）。
// 一个词一个词地打：正在打的词在下划线里，下面出候选（第 1 个是原样），空格上屏。
// 词库 = 常用词表（words_<语言>.txt，常用的在前）+ 系统拼写检查（Windows ISpellChecker，有就用）+ 自己打过的词（排最前、不被纠正）。
#pragma once
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace typefly {

// English 排最后（各种按语言编号的表都是这个顺序）：英文模式也有候选（words_en.txt + Windows 自带的英文拼写检查）
enum class WordLang { Russian, Korean, Vietnamese, Thai, Spanish, French, German, Portuguese, English };
constexpr int kWordLangCount = 9;
constexpr WordLang kWordLangs[] = {WordLang::Russian, WordLang::Korean, WordLang::Vietnamese, WordLang::Thai,
                                   WordLang::Spanish, WordLang::French, WordLang::German, WordLang::Portuguese,
                                   WordLang::English};
const char* wordLangCode(WordLang l);   // ru ko vi th es fr de pt en
bool wordLangFromCode(const std::string& code, WordLang& out);
/// 拼错时空格自动换成纠正（越南文、韩文、泰文只出候选不自动换）
inline bool autocorrects(WordLang l) {
    return l == WordLang::Russian || l == WordLang::Spanish || l == WordLang::French || l == WordLang::German || l == WordLang::Portuguese ||
           l == WordLang::English;
}
/// 词和词之间有空格（泰文没有）
inline bool spacesBetweenWords(WordLang l) { return l != WordLang::Thai; }
/// 数字键选候选（泰文键盘上数字键是泰文字母）
inline bool digitsPick(WordLang l) { return l != WordLang::Thai; }
inline bool hasCase(WordLang l) { return l != WordLang::Korean && l != WordLang::Thai; }

/// 美式键盘上按出的字符（ch 已经是按了 Shift 的样子）→ 这种语言的字；0 = 不是这种语言的键（数字、标点照原来的处理）。
/// 越南文、西法德葡返回字母本身，韩文返回字母（자모）
char32_t physicalKey(WordLang l, char32_t ch, bool shift);
/// 键位表给出的字是不是词的一部分（俄文 / → . 、泰文 ฿ 这些是标点）
bool isWordLetter(WordLang l, char32_t c);

/// 葡萄牙文：照 Windows「美式键盘 - 国际」（United States-International）的死键。
/// ' ` ~ ^ " 是死键（ch 已经是按了 Shift 的样子）；不是死键给 false
bool isDeadKey(char32_t ch);
/// 死键 + 下一个键 → 带符号的字母：' a = á，` a = à，~ a = ã，^ a = â，" u = ü，' c = ç（大写也一样）；组不成给 0
char32_t deadKeyCompose(char32_t dead, char32_t letter);

std::u32string toU32(const std::string& utf8);
std::string fromU32(const std::u32string& s);
namespace uni {
char32_t lower(char32_t c);
char32_t upper(char32_t c);
inline bool isUpper(char32_t c) { return lower(c) != c; }
std::u32string lower(const std::u32string& s);
std::u32string upper(const std::u32string& s);
/// 规范分解（é → e + ́，한 → ᄒ ᅡ ᆫ），只做这几种文字
std::u32string nfd(const std::u32string& s);
/// 字母 + 一个附加符号 → 一个字；没有就 0
char32_t compose(char32_t base, char32_t mark);
}

/// 越南文 Telex：aa â, aw ă, ee ê, oo ô, ow ơ, uw / w ư, uow ươ, dd đ；s f r x j 声调，z 去掉；同一键连按两下取消
namespace telex {
std::u32string apply(const std::u32string& keys);
int toneIndex(const std::u32string& letters);   // -1 = 没有元音
}

/// 韩文两班式
namespace hangul {
char32_t jamo(char32_t key, bool shift);   // 小写字母 → 자모；0 = 不是字母键
bool isVowel(char32_t c);
bool isInitial(char32_t c);
bool isFinal(char32_t c);
/// 一串字母拼成音节（打到一半的音节也显示）
std::u32string compose(const std::u32string& jamos);
}

/// 正在打的一个词：按一个键加一个（韩文是字母，越南文是 Telex 按键），退格退一个键，text 是显示的样子
struct WordComposer {
    WordLang lang = WordLang::Spanish;
    std::u32string keys;
    bool empty() const { return keys.empty(); }
    std::u32string text() const;
};

/// 查词用的写法：小写，西法德葡越去掉重音、声调符号（cafe 找得到 café），俄文 ё 当 е，韩文拆成字母
std::u32string foldWord(const std::u32string& w, WordLang l);
/// 韩文：最后一个字母是收音时，也可能是下一个音节的声母（안 → 아니）
std::vector<std::u32string> koreanAlternatives(const std::u32string& folded);
int editDistance(const std::u32string& a, const std::u32string& b);
/// 泰文：声调先打、上下元音后打时对调成标准顺序
std::u32string thaiOrder(const std::u32string& s);
/// 两个字母在键盘上挨着（QWERTY；俄文按 ЙЦУКЕН 的键）
bool keysAdjacent(char32_t x, char32_t y);
/// 打错的代价：旁边的键 0.7、相邻打反 0.6、多打漏打重复字母 0.5、别的 1（照 Swift 的 WordSuggester.typoCost）
double typoCost(const std::u32string& typed, const std::u32string& word);
class WordList;
/// 空格要换成哪个（照 Swift 的 WordSuggester.pickCorrection）；空 = 不换
std::u32string pickCorrection(const std::u32string& typed, const std::vector<std::u32string>& candidates, double maxCost, WordLang lang,
                              const WordList& list);

/// words_<语言>.txt：一行一个词，最常用的在前。读进来以后不再改
class WordList {
public:
    WordList(WordLang l, const std::string& text);
    WordLang language;
    size_t size() const { return words_.size(); }
    int rank(const std::u32string& w) const;   // 小写的名次（越小越常用），没有给 -1
    bool contains(const std::u32string& w) const;
    std::vector<std::u32string> completions(const std::u32string& foldedPrefix, size_t limit) const;
    std::vector<std::u32string> nearby(const std::u32string& w, size_t limit = 4) const;
    std::vector<std::u32string> sameLetters(const std::u32string& w, size_t limit = 6) const;

private:
    std::vector<std::u32string> words_;
    std::map<std::u32string, int> rankOf_;
    std::vector<std::u32string> exactSorted_;
    std::vector<std::pair<std::u32string, int>> byFold_;
    size_t lowerBound(const std::u32string& key) const;
};

/// 系统拼写检查（Windows ISpellChecker）；这种语言没有就不给
struct SystemSpelling {
    std::function<bool(const std::string&)> misspelled;
    std::function<std::vector<std::string>(const std::string&)> guesses;
};

struct WordSuggestions {
    std::vector<std::string> items;   // 第 1 个是打的原样
    std::string correction;           // 空格上屏时换成它（就在 items 里）；空 = 不换
    std::string replacing;            // 候选换掉的是哪一段（泰文只换最后一个词）
};

/// remembered：自己打过的这种语言的词和次数。sys 可以是空
WordSuggestions suggestWords(const std::string& typed, const WordList& list, const std::map<std::string, int>& remembered,
                             const SystemSpelling* sys, size_t limit = 18);

/// 自己打过的词（按语言分开记，次数多的排前、不被纠正）
class WordMemory {
public:
    /// 和英文一样：句首的大写不算，句中的大写当专有名词保留。每种语言最多记 2000 个常用的
    void learn(const std::string& word, const std::string& lang, bool atSentenceStart);
    const std::map<std::string, int>& words(const std::string& lang) const;
    std::string serialize() const;
    void load(const std::string& text);
    void merge(const std::string& text);
    std::function<void()> onChanged;

private:
    std::map<std::string, std::map<std::string, int>> words_;
};

}  // namespace typefly
