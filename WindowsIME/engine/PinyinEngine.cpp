// 从 KeyboardUI/PinyinEngine.swift 移植，算法和常数保持一致（排序用 stable_sort，和 Swift 的排序结果一致）。
#include "PinyinEngine.h"

#include <chrono>
#include <cstdio>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <limits>
#include <map>
#include <set>
#include <sstream>

namespace typefly {

namespace {

constexpr uint64_t kBitsPerSyl = 9;
constexpr int kMaxSyllables = 6;
constexpr float kFuzzyPenalty = 6.0f;   // 模糊音每个音节扣的分
constexpr float kEditPenalty = 3.0f;    // 纠错一处扣的分
constexpr float kShowMargin = 2.0f;     // 纠错结果至少要好多少才显示
constexpr float kFirstMargin = 5.0f;    // ……才排第一
constexpr float kRepeatPenalty = 1.0f;  // 多打一个重复的字母（jii、haoo）只算小错
constexpr float kParticlePenalty = 3.0f;   // 整句里语气词单字后面还有字时扣的分（「喷 ma ji」不出「吗」）；介词连词单字在句尾时也扣这么多
constexpr float kSegmentMargin = 1.0f;     // 另一种切法要好这么多才换（ge'nan / gen'an）
constexpr size_t kBeam = 12;            // 整句时每个位置保留几种「最后一个词」
const float kNegInf = -std::numeric_limits<float>::infinity();

/// 这几个是「呒、嗯、哼」的读音，但打字时几乎都是简拼，按前缀处理
bool isAbbrevOnly(const std::string& s) {
    return s == "m" || s == "n" || s == "ng" || s == "hm" || s == "hng";
}

bool readFile(const std::string& path, std::string& out) {
    std::ifstream f(path, std::ios::binary | std::ios::ate);   // 按文件大小一次读进来（不经过 stringstream 多拷一份）
    if (!f) return false;
    std::streamoff size = f.tellg();
    if (size < 0) return false;
    out.resize(size_t(size));
    f.seekg(0);
    return size == 0 || bool(f.read(&out[0], size));
}

/// a-z 字母（最多 6 个）打包成整数（每个 5 bit）
bool pack(const uint8_t* s, size_t n, uint32_t& k) {
    if (n > 6) return false;
    k = 0;
    for (size_t i = 0; i < n; i++) {
        if (s[i] < 97 || s[i] > 122) return false;
        k = k << 5 | uint32_t(s[i] - 96);
    }
    return true;
}

/// Swift 版用 Float16 存上下文分数：这里同样舍入成半精度，排序才会一样
float roundHalf(float f) {
    if (f == 0 || !std::isfinite(f)) return f;
    if (std::fabs(f) < 6.103515625e-05f) return std::nearbyint(f * 16777216.0f) / 16777216.0f;   // 半精度的次正规数
    uint32_t x;
    std::memcpy(&x, &f, 4);
    uint32_t rem = x & 0x1FFF;
    uint32_t base = x & ~0x1FFFu;
    if (rem > 0x1000 || (rem == 0x1000 && (base & 0x2000))) base += 0x2000;
    float r;
    std::memcpy(&r, &base, 4);
    return r;
}

bool hasPrefix(const std::string& s, const char* p) { return s.compare(0, std::strlen(p), p) == 0; }
bool hasSuffix(const std::string& s, const char* p) {
    size_t n = std::strlen(p);
    return s.size() >= n && s.compare(s.size() - n, n, p) == 0;
}

const std::map<uint8_t, std::string>& neighbors() {
    static const std::map<uint8_t, std::string> m = {
        {'q', "wa"}, {'w', "qes"}, {'e', "wrd"}, {'r', "etf"}, {'t', "ryg"}, {'y', "tuh"}, {'u', "yij"}, {'i', "uok"},
        {'o', "ipl"}, {'p', "ol"}, {'a', "qsz"}, {'s', "awdz"}, {'d', "sefx"}, {'f', "drgc"}, {'g', "fthv"},
        {'h', "gyjb"}, {'j', "hukn"}, {'k', "jilm"}, {'l', "kop"}, {'z', "asx"}, {'x', "zsdc"}, {'c', "xdfv"},
        {'v', "cfgb"}, {'b', "vghn"}, {'n', "bhjm"}, {'m', "njk"},
    };
    return m;
}

}  // namespace

size_t utf8Count(std::string_view s) {
    size_t n = 0;
    for (unsigned char c : s) if ((c & 0xC0) != 0x80) n++;
    return n;
}

// MARK: - 加载

bool PinyinEngine::load(const std::string& dictPath, const std::string& bigramPath) {
    std::string data;
    if (!readFile(dictPath, data)) return false;
    ownedDict_ = std::move(data);
    return load(ownedDict_.data(), ownedDict_.size(), bigramPath);
}

bool PinyinEngine::load(const char* dict, size_t dictSize, const std::string& bigramPath) {
    const uint8_t* b = reinterpret_cast<const uint8_t*>(dict);
    const size_t n = dictSize;
    if (n >= 0x80000000u) return false;

    std::vector<std::string> sylList;
    std::unordered_map<uint64_t, uint16_t> sylMap;   // 音节字母打包成整数 → 编号
    std::vector<Entry> list;
    list.reserve(size_t(std::count(dict, dict + n, '\n')) + 1);   // 一行一个词：一次分配好，不用边长边搬
    double total = 0;

    size_t i = 0;
    while (i < n) {
        size_t ws = i;
        while (i < n && b[i] != 9 && b[i] != 10) i++;
        size_t we = i;
        if (!(i < n && b[i] == 9)) { i++; continue; }
        i++;
        double freq = 0;
        while (i < n && b[i] >= 48 && b[i] <= 57) { freq = freq * 10 + double(b[i] - 48); i++; }
        if (!(i < n && b[i] == 9)) { while (i < n && b[i] != 10) i++; i++; continue; }
        i++;
        uint64_t key = 0;
        int count = 0;
        bool ok = true;
        while (i < n && b[i] != 10) {
            uint64_t packed = 0;
            size_t ss = i;
            while (i < n && b[i] != 32 && b[i] != 10) { packed = (packed << 8) | uint64_t(b[i]); i++; }
            if (i > ss) {
                uint16_t id;
                auto it = sylMap.find(packed);
                if (it != sylMap.end()) {
                    id = it->second;
                } else if (sylList.size() < 512) {
                    id = uint16_t(sylList.size());
                    sylList.emplace_back(reinterpret_cast<const char*>(b + ss), i - ss);
                    sylMap[packed] = id;
                } else { ok = false; id = 0; }
                if (count < kMaxSyllables) key |= uint64_t(id) << (kBitsPerSyl * uint64_t(count));
                else ok = false;
                count++;
            }
            if (i < n && b[i] == 32) i++;
        }
        i++;
        if (!ok || count == 0 || we <= ws || we - ws > 127) continue;
        list.push_back(Entry::make(key, count, we - ws, uint32_t(ws), float(std::log(std::max(freq, 1.0)))));
        total += freq;
    }
    list.shrink_to_fit();

    float lnTotal = float(std::log(std::max(total, 1.0)));
    std::vector<std::vector<int32_t>> first(sylList.size());
    for (size_t k = 0; k < list.size(); k++) {
        list[k].score -= lnTotal;
        first[list[k].key() & 0x1FF].push_back(int32_t(k));
    }
    std::unordered_map<std::string, uint16_t> sylStr;
    for (size_t id = 0; id < sylList.size(); id++) sylStr[sylList[id]] = uint16_t(id);

    // 所有音节的前缀集合（用于简拼、未打完的音节）
    std::unordered_map<std::string, SylSet> prefixes;
    for (size_t id = 0; id < sylList.size(); id++) {
        const std::string& s = sylList[id];
        for (size_t l = 1; l <= s.size(); l++) prefixes[s.substr(0, l)].insert(uint16_t(id));
    }
    std::unordered_set<uint32_t> full, pre;
    for (const auto& s : sylList) {
        uint32_t k;
        if (!isAbbrevOnly(s) && pack(reinterpret_cast<const uint8_t*>(s.data()), s.size(), k)) full.insert(k);
    }
    for (const auto& p : prefixes) {
        uint32_t k;
        if (pack(reinterpret_cast<const uint8_t*>(p.first.data()), p.first.size(), k)) pre.insert(k);
    }

    dict_ = dict;
    extraWords_.clear();
    loadBigram(list, bigramPath);
    syllables_ = std::move(sylList);
    sylID_ = std::move(sylStr);
    prefixSets_ = std::move(prefixes);
    fullPacked_ = std::move(full);
    prefixPacked_ = std::move(pre);
    entries_ = std::move(list);
    byFirst_ = std::move(first);
    rebuildLearnedKeys();
    // 语气词单字（吗呢吧…）：整句里后面还有字时扣分（词库里没有的词只能一个个字拼）
    // 介词、连词单字（把被与及…）后面总要接东西：在整句最后时扣分（「翻译我 ba」→ 吧，「多少 yu」→ 鱼）
    particleEntries_.clear();
    linkerEntries_.clear();
    static const char* particles[] = {"吗", "呢", "吧", "啊", "呀", "嘛", "哦", "啦", "呗", "咯", "哈"};
    static const char* linkers[] = {"把", "被", "与", "及", "而", "并", "且", "于", "从", "向", "以", "其", "之"};
    for (size_t k = 0; k < entries_.size(); k++) {
        if (entries_[k].count() != 1) continue;
        std::string_view w = word(entries_[k]);
        for (const char* p : particles) if (w == p) { particleEntries_.insert(int32_t(k)); break; }
        for (const char* p : linkers) if (w == p) { linkerEntries_.insert(int32_t(k)); break; }
    }
    loaded_ = true;
    restoreLearnedPhrases();
    return true;
}

void PinyinEngine::loadBigram(std::vector<Entry>& list, const std::string& path) {
    bigramData_.clear();
    if (path.empty() || !readFile(path, bigramData_)) return;
    const std::string& data = bigramData_;
    const uint8_t* b = reinterpret_cast<const uint8_t*>(data.data());
    const size_t n = data.size();
    std::unordered_map<std::string_view, int32_t> ids;
    std::vector<std::pair<uint64_t, float>> table;
    table.reserve(70000);
    std::unordered_map<std::string_view, float> spoken;   // 口语例句里的词频（ln）
    size_t i = 0;
    auto field = [&](size_t& st, size_t& en) -> bool {
        st = i;
        while (i < n && b[i] != 9 && b[i] != 10) i++;
        if (!(i < n && b[i] == 9)) return false;
        i++;
        en = i - 1;
        return true;
    };
    auto str = [&](size_t st, size_t en) { return std::string_view(reinterpret_cast<const char*>(b + st), en - st); };
    auto id = [&](size_t st, size_t en) -> int32_t {
        std::string_view k = str(st, en);
        auto it = ids.find(k);
        if (it != ids.end()) return it->second;
        int32_t v = int32_t(ids.size());
        ids[k] = v;
        return v;
    };
    while (i < n) {
        if (b[i] == 35) { while (i < n && b[i] != 10) i++; i++; continue; }   // # 注释
        size_t s1, e1, s2, e2;
        if (!field(s1, e1) || !field(s2, e2)) { while (i < n && b[i] != 10) i++; i++; continue; }
        bool neg = false;
        long v = 0;
        if (i < n && b[i] == 45) { neg = true; i++; }
        while (i < n && b[i] >= 48 && b[i] <= 57) { v = v * 10 + long(b[i] - 48); i++; }
        while (i < n && b[i] != 10) i++;
        i++;
        float value = float(neg ? -v : v) / 10;
        if (e1 - s1 == 1 && b[s1] == 64) {   // @
            spoken[str(s2, e2)] = value;
        } else {
            int32_t a = id(s1, e1);
            int32_t c = id(s2, e2);
            table.emplace_back(uint64_t(uint32_t(a)) << 32 | uint64_t(uint32_t(c)), roundHalf(value));
        }
    }
    std::stable_sort(table.begin(), table.end(), [](const auto& x, const auto& y) { return x.first < y.first; });
    bigramKeys_.resize(table.size());
    bigramValues_.resize(table.size());
    for (size_t k = 0; k < table.size(); k++) { bigramKeys_[k] = table[k].first; bigramValues_[k] = table[k].second; }
    entryWordID_.resize(list.size());
    for (size_t k = 0; k < list.size(); k++) {
        auto it = ids.find(word(list[k]));
        entryWordID_[k] = it == ids.end() ? -1 : it->second;
    }
    bigramIDs_ = std::move(ids);
    // 词频 = 词库词频和口语词频各占一部分；口语词频按各个读音在词库里的比例分
    float a = spokenWeight;
    if (a > 0) {
        // 词条下标 → 口语词频（没有的是 NaN）：只查一次表
        std::vector<const float*> sp(list.size(), nullptr);
        std::unordered_map<std::string_view, float> wordTotal;
        for (size_t k = 0; k < list.size(); k++) {
            auto it = spoken.find(word(list[k]));
            if (it == spoken.end()) continue;
            sp[k] = &it->second;
            wordTotal[it->first] += std::exp(list[k].score);
        }
        for (size_t k = 0; k < list.size(); k++) {
            Entry& e = list[k];
            float p = std::exp(e.score);
            float mixed = (1 - a) * p;
            if (sp[k]) {
                auto t = wordTotal.find(word(e));
                if (t != wordTotal.end() && t->second > 0) mixed += a * std::exp(*sp[k]) * p / t->second;
            }
            e.score = std::log(mixed);
        }
    }
}

float PinyinEngine::context(int32_t a, int32_t b) const {
    if (a < 0 || b < 0) return 0;
    uint64_t k = uint64_t(uint32_t(a)) << 32 | uint64_t(uint32_t(b));
    auto it = std::lower_bound(bigramKeys_.begin(), bigramKeys_.end(), k);
    return it != bigramKeys_.end() && *it == k ? bigramValues_[it - bigramKeys_.begin()] : 0;
}

int32_t PinyinEngine::contextID(const std::string& w) const {
    if (w.empty()) return -1;
    auto it = bigramIDs_.find(w);
    return it == bigramIDs_.end() ? -1 : it->second;
}

void PinyinEngine::rebuildLearnedKeys() {
    learnedSylKeys_.clear();
    for (const auto& kv : learned_) {
        size_t tab = kv.first.rfind('\t');
        if (tab != std::string::npos) learnedSylKeys_.insert(std::strtoull(kv.first.c_str() + tab + 1, nullptr, 10));
    }
}

// MARK: - 模糊音

std::vector<std::string> PinyinEngine::fuzzyForms(const std::string& s) const {
    std::vector<std::string> initials{""};
    std::string rest = s;
    auto split = [&](const char* p) {
        if (hasPrefix(s, p)) { rest = s.substr(std::strlen(p)); return true; }
        return false;
    };
    const Options& o = options;
    if (o.pingQiao && split("zh")) initials = {"zh", "z"};
    else if (o.pingQiao && split("ch")) initials = {"ch", "c"};
    else if (o.pingQiao && split("sh")) initials = {"sh", "s"};
    else if (o.pingQiao && split("z")) initials = {"z", "zh"};
    else if (o.pingQiao && split("c")) initials = {"c", "ch"};
    else if (o.pingQiao && split("s")) initials = {"s", "sh"};
    else if ((o.nl || o.rl) && split("l")) {
        initials = {"l"};
        if (o.nl) initials.push_back("n");
        if (o.rl) initials.push_back("r");
    }
    else if (o.nl && split("n")) initials = {"n", "l"};
    else if (o.hf && split("h")) initials = {"h", "f"};
    else if (o.hf && split("f")) initials = {"f", "h"};
    else if (o.rl && split("r")) initials = {"r", "l"};
    else initials = {""};

    std::vector<std::string> finals{rest};
    if (o.nasal) {
        if (hasSuffix(rest, "ang") || hasSuffix(rest, "eng") || hasSuffix(rest, "ing")) finals.push_back(rest.substr(0, rest.size() - 1));
        else if (hasSuffix(rest, "an") || hasSuffix(rest, "en") || hasSuffix(rest, "in")) finals.push_back(rest + "g");
    }
    std::vector<std::string> out;
    for (const auto& i : initials)
        for (const auto& f : finals) {
            std::string v = i + f;
            if (v != s) out.push_back(v);
        }
    return out;
}

Token PinyinEngine::makeToken(const std::string& piece) const {
    Token t;
    t.text = piece;
    auto id = sylID_.find(piece);
    t.isFull = id != sylID_.end() && !isAbbrevOnly(piece);
    if (t.isFull) t.allowed.insert(id->second);
    else if (auto p = prefixSets_.find(piece); p != prefixSets_.end()) t.allowed = p->second;
    for (const auto& v : fuzzyForms(piece)) {
        if (t.isFull) {
            if (auto f = sylID_.find(v); f != sylID_.end()) t.fuzzy.insert(f->second);
        } else if (auto p = prefixSets_.find(v); p != prefixSets_.end()) {
            t.fuzzy.formUnion(p->second);
        }
    }
    return t;
}

// MARK: - 拼音切分

std::vector<Token> PinyinEngine::tokenize(const std::string& input) const {
    std::vector<Token> tokens;
    size_t i = 0;
    while (i < input.size()) {
        size_t j = input.find('\'', i);
        if (j == std::string::npos) j = input.size();
        if (j > i) {
            std::vector<uint8_t> chunk(input.begin() + i, input.begin() + j);
            auto seg = segment(chunk);
            tokens.insert(tokens.end(), seg.begin(), seg.end());
        }
        i = j + 1;
    }
    return tokens;
}

std::vector<Token> PinyinEngine::segment(const std::vector<uint8_t>& s) const {
    std::vector<Token> tokens;
    size_t i = 0;
    for (int len : segmentLengths(s)) {
        tokens.push_back(makeToken(std::string(s.begin() + i, s.begin() + i + len)));
        i += len;
    }
    return tokens;
}

/// 切分：从后往前动态规划，完整音节代价 1，简拼 / 未打完的音节代价 1.6；同代价时优先让前面的音节更长
std::vector<int> PinyinEngine::segmentLengths(const std::vector<uint8_t>& s) const {
    int n = int(s.size());
    if (n == 0) return {};
    std::vector<double> cost(n + 1, std::numeric_limits<double>::infinity());
    std::vector<int> next(n + 1, -1);
    uint32_t keys[7] = {0};
    cost[n] = 0;
    for (int i = n - 1; i >= 0; i--) {
        int valid = 0;
        uint32_t k = 0;
        for (int len = 1; len <= std::min(6, n - i); len++) {
            uint8_t c = s[i + len - 1];
            if (c < 97 || c > 122) break;
            k = k << 5 | uint32_t(c - 96);
            keys[len] = k;
            valid = len;
        }
        for (int len = valid; len >= 1; len--) {
            double c;
            if (fullPacked_.count(keys[len])) c = 1;
            else if (prefixPacked_.count(keys[len])) c = 1.6;
            else continue;
            if (c + cost[i + len] < cost[i] - 1e-9) {
                cost[i] = c + cost[i + len];
                next[i] = i + len;
            }
        }
        if (next[i] == -1) {   // 无法识别的字母，单独成一个 token
            cost[i] = 5 + cost[i + 1];
            next[i] = i + 1;
        }
    }
    std::vector<int> lengths;
    for (int i = 0; i < n; i = next[i]) lengths.push_back(next[i] - i);
    return lengths;
}

std::string PinyinEngine::remaining(const std::string& input, int k, const std::vector<Token>& tokens) const {
    size_t letters = 0;
    for (int t = 0; t < k && t < int(tokens.size()); t++) letters += tokens[t].text.size();
    size_t idx = 0;
    while (idx < input.size()) {
        if (input[idx] == '\'') { idx++; continue; }
        if (letters == 0) break;
        letters--;
        idx++;
    }
    while (idx < input.size() && input[idx] == '\'') idx++;
    return input.substr(idx);
}

std::string PinyinEngine::display(const std::vector<Token>& tokens) const {
    std::string out;
    for (size_t i = 0; i < tokens.size(); i++) {
        if (i) out += '\'';
        out += tokens[i].text;
    }
    return out;
}

// MARK: - 匹配和打分

static inline uint16_t sylAt(uint64_t key, int i) { return uint16_t((key >> (kBitsPerSyl * uint64_t(i))) & 0x1FF); }

bool PinyinEngine::matchPenalty(const Entry& e, const std::vector<Token>& tokens, int start, float& penalty) const {
    int c = e.count();
    if (start + c > int(tokens.size())) return false;
    penalty = 0;
    for (int j = 0; j < c; j++) {
        uint16_t id = sylAt(e.key(), j);
        const Token& t = tokens[start + j];
        if (t.allowed.contains(id)) continue;
        if (t.fuzzy.contains(id)) { penalty += kFuzzyPenalty; continue; }
        return false;
    }
    return true;
}

static std::string learnKey(std::string_view w, uint64_t key) {
    return std::string(w) + "\t" + std::to_string(key);
}

float PinyinEngine::score(const Entry& e) const {
    float s = e.score;
    if (options.learn && learnedSylKeys_.count(e.key())) {
        auto it = learned_.find(learnKey(word(e), e.key()));
        if (it != learned_.end()) s += 1.5f * std::log(float(1 + it->second));
    }
    return s;
}

std::vector<std::vector<PinyinEngine::Match>> PinyinEngine::matchTable(const std::vector<Token>& tokens) const {
    int n = int(tokens.size());
    std::vector<std::vector<Match>> at(n);
    for (int i = 0; i < n; i++) {
        SylSet firstSet = tokens[i].allowed;
        firstSet.formUnion(tokens[i].fuzzy);
        for (size_t id = 0; id < byFirst_.size(); id++) {
            if (!firstSet.contains(uint16_t(id))) continue;
            for (int32_t idx : byFirst_[id]) {
                const Entry& e = entries_[idx];
                if (!(e.score > kNegInf)) continue;   // 清除后作废的学成词
                float p;
                if (matchPenalty(e, tokens, i, p)) at[i].emplace_back(idx, score(e) - p);
            }
        }
    }
    return at;
}

/// Viterbi：覆盖全部音节、总分最高的词序列。分数 = 各词词频分 + 相邻两个词的上下文加分；
/// 每个位置按「最后一个词」保留前几种（beam），before 是这次输入前刚上屏的词
bool PinyinEngine::bestPath(const std::vector<std::vector<Match>>& at, int n, int32_t before, Path& out) const {
    if (n <= 0) return false;
    struct State { float score; int32_t idx; int32_t wid; int from; int fromState; };
    std::vector<std::vector<State>> states(n + 1);
    states[0].push_back({0, -1, before, -1, -1});
    const float w = contextWeight;
    for (int i = 0; i < n; i++) {
        if (states[i].empty()) continue;
        if (states[i].size() > kBeam) {
            std::stable_sort(states[i].begin(), states[i].end(), [](const State& a, const State& b) { return a.score > b.score; });
            states[i].resize(kBeam);
        }
        const std::vector<State> cur = states[i];
        size_t bestK = 0;
        for (size_t k = 0; k < cur.size(); k++) if (cur[k].score > cur[bestK].score) bestK = k;
        for (const auto& m : at[i]) {
            int32_t idx = m.first;
            int j = i + entries_[idx].count();
            float sc = m.second;
            if (j == i + 1 && j < n && particleEntries_.count(idx)) sc -= kParticlePenalty;
            if (j == i + 1 && j == n && i > 0 && linkerEntries_.count(idx)) sc -= kParticlePenalty;
            int32_t wid = size_t(idx) < entryWordID_.size() ? entryWordID_[idx] : -1;
            float best = cur[bestK].score + w * context(cur[bestK].wid, wid);
            size_t from = bestK;
            if (wid >= 0) {
                for (size_t k = 0; k < cur.size(); k++) {
                    if (k == bestK || cur[k].wid < 0) continue;
                    float t = cur[k].score + w * context(cur[k].wid, wid);
                    if (t > best) { best = t; from = k; }
                }
            }
            states[j].push_back({best + sc - wordPenalty, idx, wid, i, int(from)});
        }
    }
    if (states[n].empty()) return false;
    size_t end = 0;
    for (size_t k = 1; k < states[n].size(); k++) if (states[n][end].score < states[n][k].score) end = k;
    out.score = states[n][end].score;
    out.words.clear();
    int pos = n, k = int(end);
    while (pos > 0) {
        const State& st = states[pos][k];
        out.words.push_back(st.idx);
        pos = st.from;
        k = st.fromState;
    }
    std::reverse(out.words.begin(), out.words.end());
    return true;
}

uint64_t PinyinEngine::sentenceKey(const std::vector<int32_t>& words, int n) const {
    if (n > kMaxSyllables) return 0;
    uint64_t key = 0;
    int pos = 0;
    for (int32_t idx : words) {
        const Entry& e = entries_[idx];
        for (int k = 0; k < e.count(); k++) {
            key |= uint64_t(sylAt(e.key(), k)) << (kBitsPerSyl * uint64_t(pos));
            pos++;
        }
    }
    return key;
}

std::string PinyinEngine::joinWords(const std::vector<int32_t>& words) const {
    std::string s;
    for (int32_t idx : words) s += word(entries_[idx]);
    return s;
}

// MARK: - 候选

Suggestion PinyinEngine::suggest(const std::string& input, int limit, const std::string& previous) {
    Suggestion out;
    out.tokens = tokenize(input);
    if (!loaded_ || out.tokens.empty()) { out.display = display(out.tokens); return out; }
    int n = int(out.tokens.size());
    auto at = matchTable(out.tokens);
    Path path;
    bool hasPath = bestPath(at, n, contextID(previous), path);
    // 切法有两种时（ge'nan / gen'an、fang'an / fan'gan）两种都算，整句更通顺的那种算数（原生输入法的做法）
    if (input.find('\'') == std::string::npos) {
        auto alts = boundaryAlternatives(out.tokens);
        for (size_t a = 0; a < alts.size() && a < 4; a++) {
            auto t = matchTable(alts[a]);
            Path p;
            if (bestPath(t, int(alts[a].size()), contextID(previous), p) && p.score > (hasPath ? path.score : kNegInf) + kSegmentMargin) {
                out.tokens = alts[a]; at = std::move(t); path = p; hasPath = true;
            }
        }
    }
    const auto& tokens = out.tokens;
    float pathScore = hasPath ? path.score : kNegInf;

    auto& result = out.candidates;
    std::unordered_set<std::string> seen;
    auto tag = [](const std::string& w, int consumed) { return w + "#" + std::to_string(consumed); };
    auto add = [&](const Candidate& c) {
        if (!seen.insert(tag(c.word, c.consumed)).second) return;
        result.push_back(c);
    };

    // 1. 整句
    if (hasPath && path.words.size() >= 2) {
        Candidate c;
        c.word = joinWords(path.words);
        c.consumed = n;
        c.key = sentenceKey(path.words, n);
        c.count = n;
        add(c);
    }

    // 2. 从第一个音节开始的词：先长后短，同长按得分
    std::vector<Match> fromStart = at[0];
    std::stable_sort(fromStart.begin(), fromStart.end(), [](const Match& a, const Match& b) { return a.second > b.second; });
    for (int len = std::min(n, kMaxSyllables); len >= 1; len--) {
        int cap = len == 1 ? 50 : 20;
        int taken = 0;
        for (const auto& m : fromStart) {
            const Entry& e = entries_[m.first];
            if (e.count() != len) continue;
            Candidate c;
            c.word = std::string(word(e));
            c.consumed = len;
            c.key = e.key();
            c.count = len;
            add(c);
            taken++;
            if (taken >= cap || int(result.size()) >= limit) break;
        }
        if (int(result.size()) >= limit) break;
    }

    // 3. 全是简拼时，zh / ch / sh 也可能是两个字的首字母（smsh = 什么时候）
    std::vector<Token> alt;
    Path altPath;
    if (splitInitials(tokens, alt) && bestPath(matchTable(alt), int(alt.size()), -1, altPath) &&
        altPath.score > pathScore - kShowMargin) {
        Candidate c;
        c.word = joinWords(altPath.words);
        c.consumed = n;
        c.key = sentenceKey(altPath.words, int(alt.size()));
        c.count = int(alt.size());
        c.consumesAll = true;
        if (seen.insert(tag(c.word, n)).second) {
            size_t at = altPath.score > pathScore ? 0 : std::min<size_t>(1, result.size());
            result.insert(result.begin() + at, c);
        }
    }

    // 4. 拼错纠正
    std::string shown = display(tokens);
    Fix fix;
    if (options.typo && input.find('\'') == std::string::npos &&
        correction(input, hasPath ? &path.score : nullptr, fix)) {
        Candidate c;
        c.word = joinWords(fix.words);
        c.consumed = n;
        c.key = sentenceKey(fix.words, int(fix.tokens.size()));
        c.count = int(fix.tokens.size());
        c.consumesAll = true;
        c.isCorrection = true;
        if (!seen.count(tag(c.word, n))) {
            // 多打了重复的字母：改了更通顺就排第一；其他错法要明显更通顺才排第一
            float margin = fix.penalty < kEditPenalty ? kShowMargin : kFirstMargin;
            bool first = !hasPath || fix.score > path.score + margin;
            if (first)   // 同一个词不重复出现（jii：喷码机* 和只用掉前三个音节的喷码机）
                result.erase(std::remove_if(result.begin(), result.end(),
                                            [&](const Candidate& r) { return r.word == c.word; }), result.end());
            result.insert(result.begin() + (first ? 0 : std::min<size_t>(1, result.size())), c);
            if (first) shown = input + " \xE2\x86\x92 " + display(fix.tokens);   // →；不排第一时拼音栏照打的显示
        }
    }
    // 5. 选过的词排最前
    auto mine = remembered(tokens, at[0]);
    if (!mine.empty()) {
        std::unordered_set<std::string> words;
        for (const auto& c : mine) words.insert(c.word);
        result.erase(std::remove_if(result.begin(), result.end(),
                                    [&](const Candidate& c) { return words.count(c.word) && (c.consumed == n || c.consumesAll); }),
                     result.end());
        result.insert(result.begin(), mine.begin(), mine.end());
    }
    out.display = shown;
    return out;
}

/// 选过的词排第一（用户：「我已经选择过的，下次再打这个词的时候，自动排在第一个」）：
///   - 打的拼音和这个词完全对得上（全拼、简拼都算，靠模糊音对上的不算）
///   - 打完一个完整音节、词还没打完时，以它开头、选过的更长的词也提到前面（shui → 税务），最多 3 个
/// 多个都选过时，最近一次选的在最前，同样新的按选的次数
std::vector<Candidate> PinyinEngine::remembered(const std::vector<Token>& tokens, const std::vector<Match>& start) const {
    struct Found { Candidate c; double at; int times; };
    std::vector<Found> found;
    const int n = int(tokens.size());
    if (!options.learn || learned_.empty() || n == 0) return {};
    // 只打了一个声母（s、w）还没定：不提前，免得每按一个字母第一个候选都在变
    if (n < 2 && !tokens[0].isFull) return {};
    auto when = [this](const std::string& tag) { auto it = learnedAt_.find(tag); return it == learnedAt_.end() ? 0.0 : it->second; };
    auto newer = [](const Found& a, const Found& b) { return a.at != b.at ? a.at > b.at : a.times > b.times; };
    std::unordered_set<std::string> seen;
    for (const auto& m : start) {
        const Entry& e = entries_[m.first];
        if (e.count() != n || !learnedSylKeys_.count(e.key())) continue;
        std::string tag = learnKey(word(e), e.key());
        auto it = learned_.find(tag);
        float penalty = 0;
        if (it == learned_.end() || !matchPenalty(e, tokens, 0, penalty) || penalty != 0 || !seen.insert(tag).second) continue;
        Candidate c;
        c.word = std::string(word(e));
        c.consumed = n;
        c.key = e.key();
        c.count = n;
        found.push_back({c, when(tag), it->second});
    }
    size_t letters = 0;
    for (const auto& t : tokens) letters += t.text.size();
    if (tokens[0].isFull && letters >= 2 && n < kMaxSyllables) {
        std::vector<Found> longer;
        for (const auto& kv : learned_) {
            if (seen.count(kv.first)) continue;
            size_t tab = kv.first.find('\t');
            if (tab == std::string::npos) continue;
            std::string w = kv.first.substr(0, tab);
            int count = int(utf8Count(w));
            if (count <= n || count > kMaxSyllables) continue;
            uint64_t key = std::strtoull(kv.first.c_str() + tab + 1, nullptr, 10);
            bool ok = true;
            for (int j = 0; j < n && ok; j++) ok = tokens[j].allowed.contains(sylAt(key, j));
            if (!ok) continue;
            Candidate c;
            c.word = w;
            c.consumed = n;
            c.key = key;
            c.count = count;
            c.consumesAll = true;
            longer.push_back({c, when(kv.first), kv.second});
        }
        std::sort(longer.begin(), longer.end(), newer);
        if (longer.size() > 3) longer.resize(3);
        found.insert(found.end(), longer.begin(), longer.end());
    }
    std::stable_sort(found.begin(), found.end(), newer);
    std::vector<Candidate> out;
    for (auto& f : found) out.push_back(std::move(f.c));
    return out;
}

/// 输入全是声母简拼、其中有 zh / ch / sh 时，把它们拆成两个声母的另一种切分
/// 另一种切法：相邻两个音节，前一个末尾的 n / g 挪给后一个，两边仍是完整音节（gen'an → ge'nan）
std::vector<std::vector<Token>> PinyinEngine::boundaryAlternatives(const std::vector<Token>& t) const {
    std::vector<std::vector<Token>> out;
    if (t.size() < 2) return out;
    auto full = [&](const std::string& s) { return sylID_.count(s) && !isAbbrevOnly(s); };
    for (size_t i = 0; i + 1 < t.size(); i++) {
        if (!t[i].isFull) continue;
        const std::string& a = t[i].text;
        char last = a.back();
        if (last != 'n' && last != 'g') continue;
        std::string a2 = a.substr(0, a.size() - 1), b2 = std::string(1, last) + t[i + 1].text;
        bool lastToken = i + 2 == t.size();
        if (!full(a2) || !(full(b2) || (lastToken && !t[i + 1].isFull && prefixSets_.count(b2)))) continue;
        auto alt = t;
        alt[i] = makeToken(a2);
        alt[i + 1] = makeToken(b2);
        out.push_back(std::move(alt));
    }
    return out;
}

bool PinyinEngine::splitInitials(const std::vector<Token>& tokens, std::vector<Token>& out) const {
    if (tokens.size() < 2) return false;
    bool hasZCS = false;
    for (const auto& t : tokens) {
        if (t.isFull || utf8Count(t.text) > 2) return false;
        if (t.text == "zh" || t.text == "ch" || t.text == "sh") hasZCS = true;
    }
    if (!hasZCS) return false;
    out.clear();
    for (const auto& t : tokens) {
        if (t.text == "zh" || t.text == "ch" || t.text == "sh") {
            out.push_back(makeToken(t.text.substr(0, 1)));
            out.push_back(makeToken("h"));
        } else {
            out.push_back(t);
        }
    }
    return true;
}

/// 找改一处（调换相邻字母、少打、多打、按到旁边的键）之后明显更通顺的整句
/// 找改一处之后明显更通顺的整句。只在有把握时改（原生输入法的做法）：
///   - 改出来的音节不能比打的多（jii 不能改成 ji'ni，凭空多出一个字）
///   - 改出来的要有词库里的词（两个字以上），不能只是几个单字
///   - 多打一个重复的字母（jii → ji）只扣 kRepeatPenalty，其他错法扣 kEditPenalty
bool PinyinEngine::correction(const std::string& input, const float* originalScore, Fix& out) const {
    std::vector<uint8_t> bytes(input.begin(), input.end());
    if (bytes.size() < 3 || bytes.size() > 32) return false;
    for (uint8_t c : bytes) if (c < 97 || c > 122) return false;
    size_t typed = 0;
    auto typedTokens = tokenize(input);
    bool clean = true;   // 打的拼音本来就能切成完整音节（nin'nian）：重复的字母是用户要的，不当成多打
    for (size_t t = 0; t < typedTokens.size(); t++) {
        if (!typedTokens[t].allowed.empty()) typed++; else clean = false;
        if (t + 1 < typedTokens.size() && !typedTokens[t].isFull) clean = false;
    }

    std::map<std::vector<uint8_t>, float> variants;
    auto consider = [&](const std::vector<uint8_t>& v, float p = kEditPenalty) {
        if (v == bytes) return;
        auto it = variants.find(v);
        if (it == variants.end()) variants[v] = p; else if (p < it->second) it->second = p;
    };
    size_t n = bytes.size();
    static const std::string insertable = "aeiouhgn";
    for (size_t i = 0; i < n; i++) {
        { auto d = bytes; d.erase(d.begin() + i); consider(d, i > 0 && bytes[i - 1] == bytes[i] ? kRepeatPenalty : kEditPenalty); }
        if (i + 1 < n) { auto t = bytes; std::swap(t[i], t[i + 1]); consider(t); }
        auto nb = neighbors().find(bytes[i]);
        if (nb != neighbors().end())
            for (char c : nb->second) { auto r = bytes; r[i] = uint8_t(c); consider(r); }
    }
    for (size_t i = 0; i <= n; i++)
        for (char c : insertable) { auto a = bytes; a.insert(a.begin() + i, uint8_t(c)); consider(a); }

    // 先只看切分：全部是完整音节（最后一个可以没打完）、音节最少的写法
    struct Variant { std::vector<uint8_t> v; size_t syllables; float penalty; };
    std::vector<Variant> pool;
    for (const auto& [v, p] : variants) {
        float penalty = clean ? std::max(p, kEditPenalty) : p;
        auto lens = segmentLengths(v);
        if (lens.empty()) continue;
        size_t i = 0;
        bool ok = true;
        for (size_t t = 0; t < lens.size(); t++) {
            uint32_t k;
            if (!pack(v.data() + i, lens[t], k) ||
                !(t == lens.size() - 1 ? prefixPacked_.count(k) : fullPacked_.count(k))) { ok = false; break; }
            i += lens[t];
        }
        if (ok && lens.size() <= typed) pool.push_back({v, lens.size(), penalty});
    }
    std::sort(pool.begin(), pool.end(), [](const Variant& a, const Variant& b) {
        return a.syllables != b.syllables ? a.syllables < b.syllables
             : a.penalty != b.penalty ? a.penalty < b.penalty : a.v < b.v;
    });
    bool found = false;
    for (size_t p = 0; p < pool.size() && p < 24; p++) {
        auto toks = segment(pool[p].v);
        Path path;
        if (!bestPath(matchTable(toks), int(toks.size()), -1, path)) continue;
        bool hasWord = false;
        for (int32_t w : path.words) if (entries_[w].count() >= 2) { hasWord = true; break; }
        if (!hasWord) continue;
        float s = path.score - pool[p].penalty;
        if (!found || s > out.score) { out.tokens = toks; out.words = path.words; out.score = s; out.penalty = pool[p].penalty; found = true; }
    }
    if (!found) return false;
    if (originalScore && out.score < *originalScore + kShowMargin) return false;
    return true;
}

// MARK: - 学习

int32_t PinyinEngine::findEntry(const std::string& w, uint64_t key) const {
    for (int32_t idx : byFirst_[key & 0x1FF]) {
        const Entry& e = entries_[idx];
        if (e.key() == key && word(e) == w) return idx;
    }
    return -1;
}

void PinyinEngine::addEntry(const std::string& w, uint64_t key, uint8_t count, float sc) {
    if (w.empty() || w.size() > 127) return;
    entries_.push_back(Entry::make(key, count, w.size(), 0x80000000u | uint32_t(extraWords_.size()), sc));
    extraWords_ += w;
    if (entryWordID_.size() == entries_.size() - 1) {
        auto it = bigramIDs_.find(w);
        entryWordID_.push_back(it == bigramIDs_.end() ? -1 : it->second);
    }
    byFirst_[key & 0x1FF].push_back(int32_t(entries_.size() - 1));
}

/// 记住用户选的词：常用的排到前面；整句（≤6 个音节）会学成新词
void PinyinEngine::learn(const Candidate& c) {
    if (!options.learn || c.key == 0 || !loaded_) return;
    std::string k = learnKey(c.word, c.key);
    int32_t existing = findEntry(c.word, c.key);
    if (existing >= 0 && entries_[existing].score == kNegInf) {   // 清除后作废的学成词，再选到时恢复
        entries_[existing].score = -12;
        learnedPhrases_.push_back(existing);
    }
    bool isNew = !learned_.count(k) && existing < 0;
    learned_[k] += 1;
    {   // 最后一次选的时间（同一秒里连着选也分得出先后）
        static double last = 0;
        double now = std::chrono::duration<double>(std::chrono::system_clock::now().time_since_epoch()).count();
        last = std::max(now, last + 1e-6);
        learnedAt_[k] = last;
    }
    learnedSylKeys_.insert(c.key);
    if (isNew && c.count >= 2 && int(utf8Count(c.word)) == c.count) {
        addEntry(c.word, c.key, uint8_t(c.count), -12);
        learnedPhrases_.push_back(int32_t(entries_.size() - 1));
    }
    if (learned_.size() > 3000) {   // 只保留最常用的
        std::vector<std::pair<std::string, int>> v(learned_.begin(), learned_.end());
        std::stable_sort(v.begin(), v.end(), [](const auto& a, const auto& b) { return a.second > b.second; });
        v.resize(2000);
        learned_ = std::unordered_map<std::string, int>(v.begin(), v.end());
        for (auto it = learnedAt_.begin(); it != learnedAt_.end();)
            it = learned_.count(it->first) ? std::next(it) : learnedAt_.erase(it);
        rebuildLearnedKeys();
    }
    if (onLearnedChanged) onLearnedChanged();
}

/// 一次输入里分几段选的字（ming'tian + jian → 明天 + 见）：整段也学成一个词
void PinyinEngine::learnPhrase(const std::vector<Candidate>& parts) {
    if (parts.size() < 2) return;
    int total = 0;
    for (const auto& p : parts) {
        if (p.isCorrection || p.key == 0) return;
        total += p.count;
    }
    if (total > kMaxSyllables) return;
    uint64_t key = 0, pos = 0;
    std::string w;
    for (const auto& p : parts) {
        key |= p.key << (kBitsPerSyl * pos);
        pos += uint64_t(p.count);
        w += p.word;
    }
    Candidate c;
    c.word = w;
    c.consumed = total;
    c.key = key;
    c.count = total;
    learn(c);
}

/// 把学过的整句加回词库
void PinyinEngine::restoreLearnedPhrases() {
    if (!loaded_) return;
    for (const auto& kv : learned_) {
        size_t tab = kv.first.find('\t');
        if (tab == std::string::npos) continue;
        std::string w = kv.first.substr(0, tab);
        uint64_t key = std::strtoull(kv.first.c_str() + tab + 1, nullptr, 10);
        if ((key & 0x1FF) >= byFirst_.size() || findEntry(w, key) >= 0) continue;
        size_t count = utf8Count(w);
        if (count < 2 || count > size_t(kMaxSyllables)) continue;
        addEntry(w, key, uint8_t(count), -12);
        learnedPhrases_.push_back(int32_t(entries_.size() - 1));
    }
}

std::string PinyinEngine::serializeLearned() const {
    std::string out;
    char at[32];
    for (const auto& kv : learned_) {
        auto it = learnedAt_.find(kv.first);
        std::snprintf(at, sizeof(at), "%.3f", it == learnedAt_.end() ? 0.0 : it->second);
        out += kv.first + "\t" + std::to_string(kv.second) + "\t" + at + "\n";
    }
    return out;
}

void PinyinEngine::mergeLearned(const std::string& text) {
    std::unordered_map<std::string, std::pair<int, double>> all;
    auto take = [&all](const std::string& t) {
        std::istringstream in(t);
        std::string line;
        while (std::getline(in, line)) {
            if (!line.empty() && line.back() == '\r') line.pop_back();
            size_t a = line.find('\t');
            size_t b = a == std::string::npos ? a : line.find('\t', a + 1);
            if (b == std::string::npos) continue;
            int n = std::atoi(line.c_str() + b + 1);
            if (n <= 0) continue;
            size_t c = line.find('\t', b + 1);
            double at = c == std::string::npos ? 0.0 : std::atof(line.c_str() + c + 1);
            auto& v = all[line.substr(0, b)];
            v.first = std::max(v.first, n);
            v.second = std::max(v.second, at);
        }
    };
    take(text);
    take(serializeLearned());
    std::string merged;
    char at[32];
    for (const auto& kv : all) {
        std::snprintf(at, sizeof(at), "%.3f", kv.second.second);
        merged += kv.first + "\t" + std::to_string(kv.second.first) + "\t" + at + "\n";
    }
    setLearned(merged);
}

void PinyinEngine::setLearned(const std::string& text) {
    for (int32_t idx : learnedPhrases_) if (size_t(idx) < entries_.size()) entries_[idx].score = kNegInf;
    learnedPhrases_.clear();
    learned_.clear();
    learnedAt_.clear();   // 清除记住的词时，最后选的时间一起清掉
    std::istringstream in(text);
    std::string line;
    while (std::getline(in, line)) {
        if (!line.empty() && line.back() == '\r') line.pop_back();
        size_t a = line.find('\t');
        size_t b = a == std::string::npos ? a : line.find('\t', a + 1);
        if (b == std::string::npos) continue;
        int n = std::atoi(line.c_str() + b + 1);
        if (n <= 0) continue;
        learned_[line.substr(0, b)] = n;
        size_t c = line.find('\t', b + 1);
        if (c != std::string::npos) learnedAt_[line.substr(0, b)] = std::atof(line.c_str() + c + 1);
    }
    rebuildLearnedKeys();
    // 作废的学成词如果还在这份里，恢复分数；没有的加回词库
    for (const auto& kv : learned_) {
        size_t tab = kv.first.find('\t');
        std::string w = kv.first.substr(0, tab);
        uint64_t key = std::strtoull(kv.first.c_str() + tab + 1, nullptr, 10);
        if ((key & 0x1FF) >= byFirst_.size()) continue;
        int32_t idx = findEntry(w, key);
        if (idx >= 0 && entries_[idx].score == kNegInf) {
            entries_[idx].score = -12;
            learnedPhrases_.push_back(idx);
        }
    }
    restoreLearnedPhrases();
}

}  // namespace typefly
