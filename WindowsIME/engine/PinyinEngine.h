// 拼音引擎：从 KeyboardUI/PinyinEngine.swift 移植（拼音切分、模糊音、拼错纠正、整句 / 词语候选、上下文、记住常用词）。
// 只用标准 C++17，不依赖 Windows，在 Mac 上也能编译测试（tests/compare_engine.sh 和 Swift 版逐条对比）。
// 字符串都是 UTF-8。九宫格和 iPhone 通讯录名字没移植（Windows 用不到）。
#pragma once
#include <array>
#include <cstdint>
#include <functional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

namespace typefly {

/// 512 位的音节集合（音节总数约 416）
struct SylSet {
    std::array<uint64_t, 8> bits{};
    void insert(uint16_t id) { bits[id >> 6] |= 1ull << (id & 63); }
    void formUnion(const SylSet& o) { for (int i = 0; i < 8; i++) bits[i] |= o.bits[i]; }
    bool contains(uint16_t id) const { return (bits[id >> 6] & (1ull << (id & 63))) != 0; }
    bool empty() const { for (auto b : bits) if (b) return false; return true; }
};

struct Token {
    std::string text;
    bool isFull = false;
    SylSet allowed;   // 精确匹配的音节
    SylSet fuzzy;     // 模糊音匹配的音节（打分时扣分）
};

struct Candidate {
    std::string word;
    int consumed = 0;        // 用掉了几个拼音音节（token）
    uint64_t key = 0;        // 音节编码，用于记住用户的选择
    int count = 0;
    bool consumesAll = false;   // 纠错候选：选中后整串拼音都用掉
    bool isCorrection = false;
};

/// 一次输入的结果
struct Suggestion {
    std::vector<Token> tokens;
    std::vector<Candidate> candidates;
    std::string display;     // 显示在拼音栏，如 ming'tian；纠错时为「mingtain → ming'tian」
};

/// 模糊音 / 纠错开关
struct Options {
    bool pingQiao = true;   // z=zh c=ch s=sh
    bool nasal = true;      // an=ang en=eng in=ing
    bool nl = true;         // n=l
    bool hf = false;        // h=f
    bool rl = false;        // r=l
    bool typo = true;       // 拼错自动纠正
    bool learn = true;      // 记住常用词（关掉后不记、也不按记住的排序）
};

class PinyinEngine {
public:
    Options options;
    float contextWeight = 0.8f;   // 上下文加分的权重（整句 = 词频分 + 权重 × PMI）
    float wordPenalty = 0;        // 整句里每多一个词扣的分
    float spokenWeight = 0.3f;    // 口语词频占的比例

    /// 读词库和上下文表（同步）。bigramPath 可以为空。
    bool load(const std::string& dictPath, const std::string& bigramPath);
    /// 词库已经在内存里（Windows：映射的文件）：词不复制，只记位置，所以 dict 要一直有效
    bool load(const char* dict, size_t dictSize, const std::string& bigramPath);
    bool isLoaded() const { return loaded_; }

    std::vector<Token> tokenize(const std::string& input) const;
    /// 输入去掉前 k 个音节后剩下的部分
    std::string remaining(const std::string& input, int k, const std::vector<Token>& tokens) const;
    std::string display(const std::vector<Token>& tokens) const;
    /// previous：这次输入前刚上屏的词（空 = 没有）
    Suggestion suggest(const std::string& input, int limit = 80, const std::string& previous = "");

    void learn(const Candidate& c);
    void learnPhrase(const std::vector<Candidate>& parts);

    /// 记住的词：每行「词<TAB>编码<TAB>次数<TAB>最后一次选的时间（秒）」（旧文件没有时间也能读）
    std::string serializeLearned() const;
    /// 换成另一份记住的词（启动时，或别的程序改了文件时）；之前学成的新词作废
    void setLearned(const std::string& text);
    /// 和别的程序存下的合起来（同一个词取次数多的、最后选的时间晚的）：几个程序同时开着，谁存都不丢别人记的
    void mergeLearned(const std::string& text);
    /// 学到新词后回调（由外面决定写到哪里）
    std::function<void()> onLearnedChanged;

private:
    /// 16 字节（和 Swift 版一样压紧：词库 43 万词，每个程序都装一份）
    struct Entry {
        uint64_t bits;     // 音节编码 54 位（每个音节 9 bit，最多 6 个）| 音节数 3 位 | 词的字节数 7 位
        uint32_t off;      // 词在词库文件里的位置；最高位 = 在 extraWords_ 里（后来学成的词）
        float score;       // ln(词频 / 总词频)
        uint64_t key() const { return bits & ((1ull << 54) - 1); }
        int count() const { return int((bits >> 54) & 7); }
        size_t len() const { return size_t(bits >> 57); }
        static Entry make(uint64_t key, int count, size_t len, uint32_t off, float score) {
            return Entry{key | (uint64_t(count) << 54) | (uint64_t(len) << 57), off, score};
        }
    };
    struct Path {
        float score;
        std::vector<int32_t> words;   // 词条下标
    };
    struct Fix {
        std::vector<Token> tokens;
        std::vector<int32_t> words;
        float score;
        float penalty = 0;   // 这一处错扣的分（多打重复字母扣得少）
    };
    using Match = std::pair<int32_t, float>;

    bool loaded_ = false;
    std::vector<std::string> syllables_;
    std::unordered_map<std::string, uint16_t> sylID_;
    std::unordered_map<std::string, SylSet> prefixSets_;
    std::unordered_set<uint32_t> fullPacked_, prefixPacked_;
    std::string ownedDict_;          // load(path) 读进来的词库（Windows 用映射的文件，不用这个）
    const char* dict_ = nullptr;     // 词库正文：词条的 off 指到这里
    std::string extraWords_;         // 后来学成的词（不在词库文件里）
    std::vector<Entry> entries_;
    std::vector<std::vector<int32_t>> byFirst_;
    std::unordered_map<std::string, int> learned_;   // "词\t编码" → 选择次数
    std::unordered_map<std::string, double> learnedAt_;   // "词\t编码" → 最后一次选的时间（最近选的排最前）
    std::unordered_set<uint64_t> learnedSylKeys_;
    std::vector<int32_t> learnedPhrases_;
    std::string bigramData_;   // 上下文表原文：bigramIDs_ 的词指到这里（查词不用一个个建 string）
    std::unordered_map<std::string_view, int32_t> bigramIDs_;
    std::vector<int32_t> entryWordID_;
    std::vector<uint64_t> bigramKeys_;
    std::vector<float> bigramValues_;
    std::unordered_set<int32_t> particleEntries_;   // 语气词单字的词条下标
    std::unordered_set<int32_t> linkerEntries_;     // 介词连词单字（把被与及…）的词条下标

    std::string_view word(const Entry& e) const {
        if (e.off & 0x80000000u) return std::string_view(extraWords_).substr(e.off & 0x7FFFFFFFu, e.len());
        return std::string_view(dict_ + e.off, e.len());
    }
    void loadBigram(std::vector<Entry>& list, const std::string& path);
    float context(int32_t a, int32_t b) const;
    int32_t contextID(const std::string& word) const;
    void rebuildLearnedKeys();
    std::vector<std::string> fuzzyForms(const std::string& s) const;
    Token makeToken(const std::string& piece) const;
    std::vector<Token> segment(const std::vector<uint8_t>& s) const;
    std::vector<int> segmentLengths(const std::vector<uint8_t>& s) const;
    bool matchPenalty(const Entry& e, const std::vector<Token>& tokens, int start, float& penalty) const;
    float score(const Entry& e) const;
    std::vector<std::vector<Match>> matchTable(const std::vector<Token>& tokens) const;
    bool bestPath(const std::vector<std::vector<Match>>& at, int n, int32_t before, Path& out) const;
    uint64_t sentenceKey(const std::vector<int32_t>& words, int n) const;
    std::string joinWords(const std::vector<int32_t>& words) const;
    std::vector<std::vector<Token>> boundaryAlternatives(const std::vector<Token>& t) const;
    bool splitInitials(const std::vector<Token>& tokens, std::vector<Token>& out) const;
    bool correction(const std::string& input, const float* originalScore, Fix& out) const;
    void addEntry(const std::string& w, uint64_t key, uint8_t count, float score);
    int32_t findEntry(const std::string& w, uint64_t key) const;
    void restoreLearnedPhrases();
    /// 选过的词排第一（规则和 KeyboardUI/PinyinEngine.swift 的 remembered() 一致）
    std::vector<Candidate> remembered(const std::vector<Token>& tokens, const std::vector<Match>& start) const;
};

/// UTF-8 字符数（中文一个字算一个）
size_t utf8Count(std::string_view s);

}  // namespace typefly
