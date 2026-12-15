// 日文输入：罗马字 → 假名（Romaji），假名 → 汉字候选（JapaneseEngine）。照 KeyboardUI/JapaneseEngine.swift 移植。
// 词库来自 Mozc 开源词库（见 JA_DICT_LICENSE.txt）：ja_dict.txt 每行「读音\t写法\t代价\t左/右词性…」按字节排好序，
// ja_conn.bin 是词性之间的连接代价表。两个文件由调用方读进内存或映射，这里只读不拷贝。
#pragma once
#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace typefly {

/// 罗马字输入状态：已经转成的假名 + 还没凑成假名的字母
struct RomajiState {
    std::vector<std::string> kana;   // 每个元素一个假名（UTF-8）
    std::string tail;                // 还没凑成假名的字母
    bool tailFromNN = false;         // tail 里的 n 是「nn」的第二个 n

    bool empty() const { return kana.empty() && tail.empty(); }
    std::string kanaText() const;
    /// 查词用的读音：末尾单独的 n 当成 ん
    std::vector<std::string> reading() const;
    /// 下划线里显示的
    std::string display() const;
    /// 原样上屏（回车）
    std::string committed() const;
    void feed(char c);
    void deleteBackward();
    /// 去掉读音的前 k 个字（选了只覆盖前面一段的候选）
    void consume(int k);
    void appendKana(const std::string& s);

private:
    void resolve();
};

std::string toKatakana(const std::string& hiragana);

/// 选过的日文写法（照 KeyboardUI/WordMemory.swift 的 learnJapanese）：读音 → 写法 → 次数
class JapaneseMemory {
public:
    void learn(const std::string& reading, const std::string& word);
    /// 读音完全一样时选过的写法，常用的在前
    std::vector<std::string> exactly(const std::string& reading) const;
    /// 以这个读音开头、更长的读音选过的写法（あり → ありがとうございます）：(读音, 写法)
    std::vector<std::pair<std::string, std::string>> startingWith(const std::string& reading, size_t limit = 3) const;
    /// 词格用：从第 i 个字起配得上的（读音长度, 写法, 次数）
    struct Hit { int length; std::string word; int count; };
    std::vector<Hit> at(const std::vector<std::string>& chars, int i) const;
    bool empty() const { return ja_.empty(); }
    std::string serialize() const;
    void load(const std::string& text);
    /// 和别的程序存的合起来（同一个取次数多的）
    void merge(const std::string& text);
    std::function<void()> onChanged;

private:
    std::map<std::string, std::map<std::string, int>> ja_;
};

class JapaneseEngine {
public:
    struct Candidate {
        std::string word;
        int consumed = 0;          // 用掉了读音的前几个字
        std::string fullReading;   // 预测的更长的词（ありがと → ありがとう）的完整读音；记住选择时用它
    };

    /// dict / conn 要一直有效（映射的文件）
    bool load(const char* dict, size_t dictSize, const unsigned char* conn, size_t connSize);
    bool loaded() const { return dict_ && dictSize_ > 0; }
    /// 常用说法（ja_phrases.txt：读音<TAB>写法，越靠前越常用）：打出开头两个假名以上就推荐整句（ありが → ありがとうございます）
    void loadPhrases(const std::string& text);
    /// 读音以 reading 开头的说法（读音、写法），常用的在前，同一个写法只出一次
    std::vector<std::pair<std::string, std::string>> phraseMatches(const std::string& reading, int readingChars, size_t limit = 3) const;
    /// 读音（每个元素一个假名）的候选：整句、读音完全对上的词、预测、从开头起的词、平假名、片假名
    std::vector<Candidate> candidates(const std::vector<std::string>& reading, size_t limit = 60,
                                      const JapaneseMemory* learned = nullptr) const;
    /// 最终顺序（和 Swift JapaneseEngine.ranked 一样）：第一个 = 读音完全一样时选过的 › 读音整个对上的常用说法 › 引擎的第一个；
    /// 接着 extra（Windows 自带的微软日文整段转换）、选过的更长的词、常用说法的整句推荐，最后是引擎的其他候选
    std::vector<Candidate> ranked(std::vector<Candidate> cands, const std::string& reading, int n,
                                  const std::vector<std::string>& userExact = {},
                                  const std::vector<std::pair<std::string, std::string>>& userLonger = {},
                                  const std::vector<Candidate>& extra = {}) const;

    /// 变换（空格）：整句按文节分段（照微软、谷歌日文输入法）。每段 = 一个实词 + 后面跟着的助词、助动词、接尾词，
    /// 写法是整句最好的转换（Viterbi）里这一段的字
    struct Segment {
        int start = 0, length = 0;   // 读音里的位置（假名个数）
        std::string surface;
    };
    std::vector<Segment> segments(const std::vector<std::string>& reading, const JapaneseMemory* learned = nullptr) const;
    /// 一段读音的候选：最好的转换、同读音的别的写法（实词换掉、后面的助词不变：クコの → 枸杞の）、整段的词、平假名、片假名
    std::vector<std::string> segmentCandidates(const std::vector<std::string>& reading, const JapaneseMemory* learned = nullptr,
                                               size_t limit = 45) const;

private:
    std::vector<std::pair<std::string, std::string>> phrases_;
    struct Node {
        int start, end;
        std::string surface;
        int32_t cost;
        uint16_t lid, rid;
    };
    const char* dict_ = nullptr;
    size_t dictSize_ = 0;
    const unsigned char* conn_ = nullptr;
    size_t idCount_ = 0;
    static constexpr uint16_t kUnknownId = 1851;
    static constexpr int kMaxWordLength = 16;
    static constexpr size_t kNodesPerSpan = 10;

    // 行用行首的字节位置表示：直接在映射的文件上按字节二分（不建 84 万行的行首表，和 Swift 版一样）
    void lattice(const std::vector<std::string>& chars, const JapaneseMemory* learned,
                 std::vector<std::vector<Node>>& starting, std::vector<Node>& firstWords) const;
    std::vector<Node> bestPath(const std::vector<std::vector<Node>>& starting, int n) const;
    /// 这个词跟在前一个词后面、不单独成一段（助词、助动词、接尾词、标点…）
    static bool attaches(const Node& prev, const Node& node);
    int compare(size_t line, const std::string& key, bool prefixOnly) const;
    size_t lowerBound(const std::string& key) const;   // 第一个 ≥ key 的行（没有就是 dictSize_）
    size_t nextLine(size_t line) const;
    struct Entry { std::string surface; int32_t cost; uint16_t lid, rid; };
    std::string entries(size_t line, std::vector<Entry>& out) const;
    int32_t connection(uint16_t rid, uint16_t lid) const;
};

}  // namespace typefly
