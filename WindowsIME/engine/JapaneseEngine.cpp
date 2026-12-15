#include "JapaneseEngine.h"

#include <algorithm>
#include <climits>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <unordered_map>
#include <unordered_set>

namespace typefly {

namespace {

std::vector<std::string> splitUtf8(const std::string& s) {
    std::vector<std::string> out;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = s[i];
        size_t n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        out.push_back(s.substr(i, n));
        i += n;
    }
    return out;
}

const std::unordered_map<std::string, std::string>& table() {
    static const std::unordered_map<std::string, std::string> t = [] {
        std::unordered_map<std::string, std::string> m = {
            {"a", "あ"}, {"i", "い"}, {"u", "う"}, {"e", "え"}, {"o", "お"},
            {"ka", "か"}, {"ki", "き"}, {"ku", "く"}, {"ke", "け"}, {"ko", "こ"},
            {"ga", "が"}, {"gi", "ぎ"}, {"gu", "ぐ"}, {"ge", "げ"}, {"go", "ご"},
            {"sa", "さ"}, {"si", "し"}, {"shi", "し"}, {"su", "す"}, {"se", "せ"}, {"so", "そ"},
            {"za", "ざ"}, {"zi", "じ"}, {"ji", "じ"}, {"zu", "ず"}, {"ze", "ぜ"}, {"zo", "ぞ"},
            {"ta", "た"}, {"ti", "ち"}, {"chi", "ち"}, {"tu", "つ"}, {"tsu", "つ"}, {"te", "て"}, {"to", "と"},
            {"da", "だ"}, {"di", "ぢ"}, {"du", "づ"}, {"de", "で"}, {"do", "ど"},
            {"na", "な"}, {"ni", "に"}, {"nu", "ぬ"}, {"ne", "ね"}, {"no", "の"},
            {"ha", "は"}, {"hi", "ひ"}, {"hu", "ふ"}, {"fu", "ふ"}, {"he", "へ"}, {"ho", "ほ"},
            {"ba", "ば"}, {"bi", "び"}, {"bu", "ぶ"}, {"be", "べ"}, {"bo", "ぼ"},
            {"pa", "ぱ"}, {"pi", "ぴ"}, {"pu", "ぷ"}, {"pe", "ぺ"}, {"po", "ぽ"},
            {"ma", "ま"}, {"mi", "み"}, {"mu", "む"}, {"me", "め"}, {"mo", "も"},
            {"ya", "や"}, {"yu", "ゆ"}, {"yo", "よ"}, {"ye", "いぇ"},
            {"ra", "ら"}, {"ri", "り"}, {"ru", "る"}, {"re", "れ"}, {"ro", "ろ"},
            {"la", "ぁ"}, {"li", "ぃ"}, {"lu", "ぅ"}, {"le", "ぇ"}, {"lo", "ぉ"},
            {"xa", "ぁ"}, {"xi", "ぃ"}, {"xu", "ぅ"}, {"xe", "ぇ"}, {"xo", "ぉ"},
            {"wa", "わ"}, {"wi", "うぃ"}, {"we", "うぇ"}, {"wo", "を"}, {"nn", "ん"}, {"n'", "ん"}, {"xn", "ん"},
            {"va", "ゔぁ"}, {"vi", "ゔぃ"}, {"vu", "ゔ"}, {"ve", "ゔぇ"}, {"vo", "ゔぉ"},
            {"fa", "ふぁ"}, {"fi", "ふぃ"}, {"fe", "ふぇ"}, {"fo", "ふぉ"}, {"fyu", "ふゅ"},
            {"ltu", "っ"}, {"xtu", "っ"}, {"ltsu", "っ"}, {"lya", "ゃ"}, {"lyu", "ゅ"}, {"lyo", "ょ"},
            {"xya", "ゃ"}, {"xyu", "ゅ"}, {"xyo", "ょ"}, {"lwa", "ゎ"}, {"xwa", "ゎ"}, {"lka", "ゕ"}, {"lke", "ゖ"},
            {"sha", "しゃ"}, {"shu", "しゅ"}, {"she", "しぇ"}, {"sho", "しょ"},
            {"cha", "ちゃ"}, {"chu", "ちゅ"}, {"che", "ちぇ"}, {"cho", "ちょ"},
            {"ja", "じゃ"}, {"ju", "じゅ"}, {"je", "じぇ"}, {"jo", "じょ"},
            {"tsa", "つぁ"}, {"tsi", "つぃ"}, {"tse", "つぇ"}, {"tso", "つぉ"},
            {"thi", "てぃ"}, {"thu", "てゅ"}, {"dhi", "でぃ"}, {"dhu", "でゅ"}, {"twu", "とぅ"}, {"dwu", "どぅ"},
            {"wha", "うぁ"}, {"whi", "うぃ"}, {"whe", "うぇ"}, {"who", "うぉ"},
            {"kwa", "くぁ"}, {"gwa", "ぐぁ"}, {"qa", "くぁ"}, {"qi", "くぃ"}, {"qe", "くぇ"}, {"qo", "くぉ"},
            {"-", "ー"},
        };
        // 拗音：kya kyu kyo ……
        const std::pair<const char*, const char*> yoon[] = {
            {"k", "き"}, {"g", "ぎ"}, {"s", "し"}, {"z", "じ"}, {"t", "ち"}, {"c", "ち"}, {"d", "ぢ"}, {"n", "に"},
            {"h", "ひ"}, {"b", "び"}, {"p", "ぴ"}, {"m", "み"}, {"r", "り"}, {"j", "じ"}, {"f", "ふ"}, {"v", "ゔ"},
        };
        for (const auto& [c, k] : yoon) {
            std::string b = c, kk = k;
            m[b + "ya"] = kk + "ゃ";
            m[b + "yu"] = kk + "ゅ";
            m[b + "yo"] = kk + "ょ";
            m[b + "yi"] = kk + "ぃ";
            m[b + "ye"] = kk + "ぇ";
        }
        return m;
    }();
    return t;
}

const std::unordered_set<std::string>& prefixes() {
    static const std::unordered_set<std::string> p = [] {
        std::unordered_set<std::string> s;
        for (const auto& [k, v] : table())
            for (size_t i = 1; i < k.size(); i++) s.insert(k.substr(0, i));
        return s;
    }();
    return p;
}

bool isVowel(char c) { return c == 'a' || c == 'i' || c == 'u' || c == 'e' || c == 'o'; }

std::string join(const std::vector<std::string>& v) {
    std::string s;
    for (const auto& x : v) s += x;
    return s;
}

}  // namespace

// MARK: - 罗马字

std::string RomajiState::kanaText() const { return join(kana); }

std::vector<std::string> RomajiState::reading() const {
    std::vector<std::string> r = kana;
    if (tail == "n" && !tailFromNN) r.push_back("ん");
    return r;
}

std::string RomajiState::display() const { return kanaText() + (tailFromNN && tail == "n" ? "" : tail); }

std::string RomajiState::committed() const {
    if (tail == "n") return kanaText() + (tailFromNN ? "" : "ん");
    return kanaText() + tail;
}

void RomajiState::feed(char c) {
    char ch = c >= 'A' && c <= 'Z' ? char(c + 32) : c;
    if (tailFromNN && tail == "n" && !(isVowel(ch) || ch == 'y')) {
        tail.clear();
        tailFromNN = false;
    }
    tail += ch;
    resolve();
}

void RomajiState::resolve() {
    while (!tail.empty()) {
        if (tail == "nn") {
            kana.push_back("ん");
            tail = "n";
            tailFromNN = true;
            return;
        }
        auto it = table().find(tail);
        if (it != table().end()) {
            for (auto& k : splitUtf8(it->second)) kana.push_back(k);
            tail.clear();
            tailFromNN = false;
            return;
        }
        if (prefixes().count(tail)) return;
        if (tail.size() >= 2 && tail[0] == 'n' && !isVowel(tail[1]) && tail[1] != 'y') {
            kana.push_back("ん");   // n + 辅音：ん
        } else if (tail.size() >= 2 && tail[0] == tail[1] && !isVowel(tail[0])) {
            kana.push_back("っ");   // 双辅音：っ
        } else {
            kana.push_back(std::string(1, tail[0]));   // 拼不成假名的字母原样保留
        }
        tail.erase(0, 1);
        tailFromNN = false;
    }
}

void RomajiState::deleteBackward() {
    if (!tail.empty()) {
        tail.pop_back();
        if (tail.empty()) tailFromNN = false;
    } else if (!kana.empty()) {
        kana.pop_back();
    }
}

void RomajiState::consume(int k) {
    int kc = int(kana.size());
    if (k > kc) {
        tail.clear();
        tailFromNN = false;
    }
    if (k >= kc) kana.clear();
    else kana.erase(kana.begin(), kana.begin() + k);
}

void RomajiState::appendKana(const std::string& s) {
    if (tailFromNN && tail == "n") {
        tail.clear();
        tailFromNN = false;
    }
    for (char c : tail) kana.push_back(std::string(1, c));
    tail.clear();
    for (auto& k : splitUtf8(s)) kana.push_back(k);
}

std::string toKatakana(const std::string& s) {
    std::string out;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = s[i];
        size_t n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        if (n == 3) {
            uint32_t v = (uint32_t(c & 0x0F) << 12) | (uint32_t(s[i + 1] & 0x3F) << 6) | uint32_t(s[i + 2] & 0x3F);
            if (v >= 0x3041 && v <= 0x3096) {
                v += 0x60;
                out += char(0xE0 | (v >> 12));
                out += char(0x80 | ((v >> 6) & 0x3F));
                out += char(0x80 | (v & 0x3F));
                i += 3;
                continue;
            }
        }
        out += s.substr(i, n);
        i += n;
    }
    return out;
}

// MARK: - 选过的写法

void JapaneseMemory::learn(const std::string& reading, const std::string& word) {
    if (reading.empty() || word.empty() || splitUtf8(reading).size() > 32) return;
    ja_[reading][word] += 1;
    size_t total = 0;
    for (const auto& [r, m] : ja_) total += m.size();
    if (total > 3000) {   // 太多了：留常用的 2000 个
        struct E { std::string r, w; int n; };
        std::vector<E> all;
        for (const auto& [r, m] : ja_)
            for (const auto& [w, n] : m) all.push_back({r, w, n});
        std::stable_sort(all.begin(), all.end(), [](const E& a, const E& b) { return a.n > b.n; });
        all.resize(2000);
        ja_.clear();
        for (const auto& e : all) ja_[e.r][e.w] = e.n;
    }
    if (onChanged) onChanged();
}

std::vector<std::string> JapaneseMemory::exactly(const std::string& reading) const {
    std::vector<std::string> out;
    auto it = ja_.find(reading);
    if (it == ja_.end()) return out;
    std::vector<std::pair<std::string, int>> v(it->second.begin(), it->second.end());
    std::stable_sort(v.begin(), v.end(), [](const auto& a, const auto& b) { return a.second > b.second; });
    for (const auto& [w, n] : v) out.push_back(w);
    return out;
}

std::vector<std::pair<std::string, std::string>> JapaneseMemory::startingWith(const std::string& reading, size_t limit) const {
    std::vector<std::pair<std::string, std::string>> out;
    size_t rc = splitUtf8(reading).size();
    if (rc < 2) return out;
    struct F { std::string r, w; int n; size_t len; };
    std::vector<F> found;
    for (auto it = ja_.lower_bound(reading); it != ja_.end() && it->first.compare(0, reading.size(), reading) == 0; ++it) {
        if (it->first.size() == reading.size()) continue;
        size_t len = splitUtf8(it->first).size();
        for (const auto& [w, n] : it->second) found.push_back({it->first, w, n, len});
    }
    std::stable_sort(found.begin(), found.end(), [](const F& a, const F& b) { return a.n != b.n ? a.n > b.n : a.len < b.len; });
    for (const auto& f : found) {
        bool dup = false;
        for (const auto& o : out) dup = dup || o.second == f.w;
        if (dup) continue;
        out.push_back({f.r, f.w});
        if (out.size() >= limit) break;
    }
    return out;
}

std::vector<JapaneseMemory::Hit> JapaneseMemory::at(const std::vector<std::string>& chars, int i) const {
    std::vector<Hit> out;
    if (ja_.empty() || i >= int(chars.size())) return out;
    std::string key;
    for (int j = i; j < int(chars.size()) && j - i < 32; j++) {
        key += chars[j];
        auto it = ja_.lower_bound(key);
        if (it == ja_.end() || it->first.compare(0, key.size(), key) != 0) break;   // 没有以它开头的了
        if (it->first == key)
            for (const auto& [w, n] : it->second) out.push_back({j - i + 1, w, n});
    }
    return out;
}

std::string JapaneseMemory::serialize() const {
    std::string out;
    for (const auto& [r, m] : ja_)
        for (const auto& [w, n] : m) out += r + "\t" + w + "\t" + std::to_string(n) + "\n";
    return out;
}

static void parseMemory(const std::string& text, std::map<std::string, std::map<std::string, int>>& into, bool keepMax) {
    size_t p = 0;
    while (p < text.size()) {
        size_t nl = text.find('\n', p);
        if (nl == std::string::npos) nl = text.size();
        std::string line = text.substr(p, nl - p);
        p = nl + 1;
        if (!line.empty() && line.back() == '\r') line.pop_back();
        size_t a = line.find('\t');
        size_t b = a == std::string::npos ? a : line.find('\t', a + 1);
        if (b == std::string::npos) continue;
        int n = std::atoi(line.c_str() + b + 1);
        if (n <= 0 || a == 0 || b == a + 1) continue;
        int& slot = into[line.substr(0, a)][line.substr(a + 1, b - a - 1)];
        slot = keepMax ? std::max(slot, n) : n;
    }
}

void JapaneseMemory::load(const std::string& text) {
    ja_.clear();
    parseMemory(text, ja_, false);
}

void JapaneseMemory::merge(const std::string& text) { parseMemory(text, ja_, true); }

// MARK: - 词库

bool JapaneseEngine::load(const char* dict, size_t dictSize, const unsigned char* conn, size_t connSize) {
    if (!dict || !conn || connSize < 2) return false;
    size_t n = size_t(conn[0]) | (size_t(conn[1]) << 8);
    if (connSize < 2 + n * n || dictSize == 0) return false;
    dict_ = dict;
    dictSize_ = dictSize;
    conn_ = conn;
    idCount_ = n;
    return true;
}

int JapaneseEngine::compare(size_t line, const std::string& key, bool prefixOnly) const {
    size_t p = line;
    size_t k = 0;
    while (true) {
        unsigned char c = p < dictSize_ ? (unsigned char)dict_[p] : '\n';
        bool atEnd = c == '\t' || c == '\n';
        if (k == key.size()) {
            if (prefixOnly) return 0;
            return atEnd ? 0 : 1;
        }
        if (atEnd) return -1;
        unsigned char kc = (unsigned char)key[k];
        if (c != kc) return c < kc ? -1 : 1;
        p++;
        k++;
    }
}

size_t JapaneseEngine::nextLine(size_t line) const {
    const void* nl = std::memchr(dict_ + line, '\n', dictSize_ - line);
    return nl ? size_t(static_cast<const char*>(nl) - dict_) + 1 : dictSize_;
}

size_t JapaneseEngine::lowerBound(const std::string& key) const {
    size_t lo = 0, hi = dictSize_;   // lo、hi 都是行首
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        while (mid > lo && dict_[mid - 1] != '\n') mid--;   // 退到这一行的开头
        if (compare(mid, key, false) < 0) lo = nextLine(mid);
        else hi = mid;
    }
    return lo;
}

std::string JapaneseEngine::entries(size_t line, std::vector<Entry>& out) const {
    out.clear();
    std::vector<std::string> fields;
    size_t p = line, start = p;
    while (p <= dictSize_) {
        char c = p < dictSize_ ? dict_[p] : '\n';
        if (c == '\t' || c == '\n') {
            fields.emplace_back(dict_ + start, p - start);
            start = p + 1;
            if (c == '\n') break;
        }
        p++;
    }
    for (size_t i = 1; i + 2 < fields.size(); i += 3) {
        Entry e;
        e.surface = fields[i];
        e.cost = int32_t(std::atoi(fields[i + 1].c_str()));
        const std::string& ids = fields[i + 2];
        size_t slash = ids.find('/');
        e.lid = uint16_t(std::atoi(ids.substr(0, slash).c_str()));
        e.rid = slash == std::string::npos ? e.lid : uint16_t(std::atoi(ids.substr(slash + 1).c_str()));
        out.push_back(std::move(e));
    }
    return fields.empty() ? "" : fields[0];
}

int32_t JapaneseEngine::connection(uint16_t rid, uint16_t lid) const {
    if (rid >= idCount_ || lid >= idCount_) return 3000;
    return int32_t(conn_[2 + size_t(rid) * idCount_ + lid]) << 6;
}

// MARK: - 候选

void JapaneseEngine::lattice(const std::vector<std::string>& chars, const JapaneseMemory* learned,
                             std::vector<std::vector<Node>>& starting, std::vector<Node>& firstWords) const {
    // 1. 词格：每个起点能查到的词
    const int n = int(chars.size());
    starting.assign(n, {});
    firstWords.clear();
    std::vector<Entry> items;
    for (int i = 0; i < n; i++) {
        std::string key;
        for (int j = i; j < std::min(n, i + kMaxWordLength); j++) {
            key += chars[j];
            size_t lb = lowerBound(key);
            if (lb >= dictSize_ || compare(lb, key, true) != 0) break;
            if (compare(lb, key, false) != 0) continue;
            entries(lb, items);
            std::map<uint32_t, Node> perId;
            for (const auto& e : items) {
                Node node{i, j + 1, e.surface, e.cost, e.lid, e.rid};
                if (i == 0) firstWords.push_back(node);
                uint32_t k = uint32_t(e.lid) << 16 | e.rid;
                auto it = perId.find(k);
                if (it != perId.end() && it->second.cost <= e.cost) continue;
                perId[k] = node;
            }
            std::vector<Node> sorted;
            for (auto& [k, v] : perId) sorted.push_back(v);
            std::sort(sorted.begin(), sorted.end(), [](const Node& a, const Node& b) { return a.cost < b.cost; });
            if (sorted.size() > kNodesPerSpan) sorted.resize(kNodesPerSpan);
            starting[i].insert(starting[i].end(), sorted.begin(), sorted.end());
        }
        // 用户选过的词：代价调低，整句转换时也优先用（田中さん、いつもの言い方）。
        // 只用两个字以上的读音，免得选过一次「葉」以后句子里的「は」都变成葉
        if (learned) {
            for (const auto& h : learned->at(chars, i)) {
                if (h.length < 2) continue;
                int end = i + h.length;
                int32_t bonus = int32_t(1500 + 400 * std::min(h.count, 5));
                auto it = std::find_if(starting[i].begin(), starting[i].end(),
                                       [&](const Node& x) { return x.end == end && x.surface == h.word; });
                if (it != starting[i].end()) {
                    it->cost = std::max<int32_t>(0, it->cost - bonus);
                } else {
                    Node node{i, end, h.word, std::max<int32_t>(0, 6000 - bonus), kUnknownId, kUnknownId};
                    starting[i].push_back(node);
                    if (i == 0) firstWords.push_back(node);
                }
            }
        }
        // 查不到的字：当成未知的一般名词，保证整句总能拼出来
        starting[i].push_back(Node{i, i + 1, chars[i], 12000, kUnknownId, kUnknownId});
    }

}

std::vector<JapaneseEngine::Node> JapaneseEngine::bestPath(const std::vector<std::vector<Node>>& starting, int n) const {
    // 2. 整句：Viterbi（词本身的代价 + 前后词性的连接代价）
    std::vector<std::vector<int32_t>> bestCost(n);
    std::vector<std::vector<int>> back(n);
    std::vector<std::vector<std::pair<int, int>>> ending(n + 1);
    for (int i = 0; i < n; i++) {
        bestCost[i].assign(starting[i].size(), INT32_MAX);
        back[i].assign(starting[i].size(), -1);
        for (size_t k = 0; k < starting[i].size(); k++) {
            const Node& node = starting[i][k];
            int32_t best = INT32_MAX;
            int from = -1;
            if (i == 0) {
                best = connection(0, node.lid) + node.cost;
            } else {
                for (size_t e = 0; e < ending[i].size(); e++) {
                    auto [ps, pi] = ending[i][e];
                    int32_t pc = bestCost[ps][pi];
                    if (pc == INT32_MAX) continue;
                    int32_t c = pc + connection(starting[ps][pi].rid, node.lid) + node.cost;
                    if (c < best) { best = c; from = int(e); }
                }
            }
            bestCost[i][k] = best;
            back[i][k] = from;
            ending[node.end].push_back({i, int(k)});
        }
    }
    std::vector<Node> path;
    if (n == 0) return path;
    int32_t endBest = INT32_MAX;
    int endAt = -1;
    for (size_t e = 0; e < ending[n].size(); e++) {
        auto [ps, pi] = ending[n][e];
        int32_t pc = bestCost[ps][pi];
        if (pc == INT32_MAX) continue;
        int32_t c = pc + connection(starting[ps][pi].rid, 0);
        if (c < endBest) { endBest = c; endAt = int(e); }
    }
    int pos = n, e = endAt;
    while (e >= 0 && pos > 0) {
        auto [ps, pi] = ending[pos][e];
        path.push_back(starting[ps][pi]);
        e = back[ps][pi];
        pos = ps;
    }
    std::reverse(path.begin(), path.end());
    return path;

}


std::vector<JapaneseEngine::Candidate> JapaneseEngine::candidates(const std::vector<std::string>& chars, size_t limit,
                                                                  const JapaneseMemory* learned) const {
    const int n = int(chars.size());
    std::vector<Candidate> result;
    if (n == 0) return result;
    const std::string hira = join(chars);
    const std::string kata = toKatakana(hira);
    if (!loaded()) return {{hira, n, ""}, {kata, n, ""}};

    std::vector<std::vector<Node>> starting;
    std::vector<Node> firstWords;   // 从开头起的词
    std::vector<Entry> items;
    lattice(chars, learned, starting, firstWords);
    std::vector<std::string> sentence;
    for (const Node& node : bestPath(starting, n)) sentence.push_back(node.surface);

    std::set<std::string> seen;
    auto add = [&](const std::string& w, int consumed) {
        std::string tag = w + "#" + std::to_string(consumed);
        if (seen.count(tag)) return;
        seen.insert(tag);
        result.push_back({w, consumed, ""});
    };
    if (!sentence.empty()) add(join(sentence), n);

    // 3. 预测：以这个读音开头的更长的词（ありがと → ありがとう），每个读音取第一个写法，多 1 个假名代价加 800，取最便宜的 4 个
    struct Pred { std::string w; int32_t cost; std::string reading; };
    std::vector<Pred> pred;
    if (n >= 2) {
        size_t line = lowerBound(hira);
        int scanned = 0;
        while (line < dictSize_ && scanned < 4000 && compare(line, hira, true) == 0) {
            std::string r = entries(line, items);
            int rc = int(splitUtf8(r).size());
            if (rc > n && rc <= n + 6 && !items.empty()) pred.push_back({items[0].surface, items[0].cost + int32_t(800 * (rc - n)), r});
            line = nextLine(line);
            scanned++;
        }
        std::stable_sort(pred.begin(), pred.end(), [](const Pred& a, const Pred& b) { return a.cost < b.cost; });
        if (pred.size() > 4) pred.resize(4);
    }

    // 读音完全对上的词先排（最多 5 个），预测的更长的词排在它们后面；
    // 但前两个之后，比最好的预测冷门得多的同音词（罕见的姓、地名，代价高出 2000 以上）让预测先出
    std::stable_sort(firstWords.begin(), firstWords.end(), [](const Node& a, const Node& b) {
        return a.end != b.end ? a.end > b.end : a.cost < b.cost;
    });
    int exactCount = 0;
    for (const auto& node : firstWords) {
        if (node.end != n || result.size() >= 6) continue;
        if (exactCount >= 2 && !pred.empty() && node.cost > pred[0].cost + 2000) break;
        add(node.surface, n);
        exactCount++;
    }
    for (const auto& p : pred) {
        size_t before = result.size();
        add(p.w, n);
        if (result.size() > before) result.back().fullReading = p.reading;
    }

    // 4. 从开头起的词：先长后短，同长按代价
    std::map<int, int> perLength;
    for (const auto& node : firstWords) {
        if (result.size() >= limit) break;
        int taken = perLength[node.end];
        if (taken >= (node.end == 1 ? 40 : 20)) continue;
        size_t before = result.size();
        add(node.surface, node.end);
        if (result.size() > before) perLength[node.end] = taken + 1;
    }

    // 5. 平假名、片假名原样（排在前面几个之后）
    for (const std::string& w : {hira, kata}) {
        std::string tag = w + "#" + std::to_string(n);
        if (seen.count(tag)) continue;
        seen.insert(tag);
        size_t at = std::min(result.size(), size_t(w == hira ? 3 : 4));
        result.insert(result.begin() + long(at), Candidate{w, n, ""});
    }
    return result;
}

// MARK: - 变换：分文节

// 词性编号是 Mozc 的（src/data/dictionary_oss/id.def），按词库里每个编号下的词对出来的范围：
//   29–576 助动词、助词、动词的接尾（させる られる がる）；1936–2043 名词的接尾（さん 様 たち 的 円 回…）；
//   2380–2390、2477–2590 形容词的接尾、非自立（ったらしい がたい づらい にくい やすい ほしい）；2644–2658 标点（「（ 除外）；
//   2596–2642 接头词（お ご 再 超…）：后面的词跟它一段
bool JapaneseEngine::attaches(const Node& prev, const Node& node) {
    const int l = node.lid;
    if (l >= 29 && l <= 576) return true;
    if (l >= 1936 && l <= 2043) return true;
    if ((l >= 2380 && l <= 2390) || (l >= 2477 && l <= 2590)) return true;
    if (l >= 2644 && l <= 2658 && l != 2656) return true;
    if (prev.lid >= 2596 && prev.lid <= 2642) return true;
    // サ变名词 + する（発送 しました → 発送しました）：627–638 是「する」的各种形
    if (prev.rid == 1841 && l >= 627 && l <= 638) return true;
    // 〜て いる / しまう / ください：接续助词「て / で」后面的平假名词（补助动词）跟前面一段
    if (prev.rid == 348 || prev.rid == 349) {
        bool kana = !node.surface.empty();
        for (const auto& c : splitUtf8(node.surface)) kana = kana && c >= "ぁ" && c <= "ゖ" && c.size() == 3;
        if (kana) return true;
    }
    // 读音里打的「、。」
    if (node.surface == "、" || node.surface == "。" || node.surface == "，" || node.surface == "．") return true;
    return false;
}

std::vector<JapaneseEngine::Segment> JapaneseEngine::segments(const std::vector<std::string>& chars, const JapaneseMemory* learned) const {
    std::vector<Segment> out;
    const int n = int(chars.size());
    if (n == 0) return out;
    if (!loaded()) return {{0, n, join(chars)}};
    std::vector<std::vector<Node>> starting;
    std::vector<Node> firstWords;
    lattice(chars, learned, starting, firstWords);
    auto path = bestPath(starting, n);
    const Node* prev = nullptr;
    for (const auto& node : path) {
        if (out.empty() || !prev || !attaches(*prev, node)) out.push_back({node.start, 0, ""});
        out.back().length = node.end - out.back().start;
        out.back().surface += node.surface;
        prev = &node;
    }
    if (out.empty()) out.push_back({0, n, join(chars)});
    return out;
}

std::vector<std::string> JapaneseEngine::segmentCandidates(const std::vector<std::string>& chars, const JapaneseMemory* learned,
                                                           size_t limit) const {
    std::vector<std::string> out;
    const int n = int(chars.size());
    if (n == 0) return out;
    const std::string hira = join(chars);
    const std::string kata = toKatakana(hira);
    std::set<std::string> seen;
    auto add = [&](const std::string& w) {
        if (!w.empty() && out.size() < limit && seen.insert(w).second) out.push_back(w);
    };
    if (loaded()) {
        std::vector<std::vector<Node>> starting;
        std::vector<Node> firstWords;
        lattice(chars, learned, starting, firstWords);
        auto path = bestPath(starting, n);
        std::string best;
        for (const auto& node : path) best += node.surface;
        add(best);
        // 实词换成同读音的别的写法，后面的助词、助动词不变（クコの → 枸杞の、くこの）
        if (path.size() >= 2) {
            const Node& head = path[0];
            std::string tail;
            for (size_t i = 1; i < path.size(); i++) tail += path[i].surface;
            std::string headReading;
            for (int i = head.start; i < head.end; i++) headReading += chars[i];
            std::vector<Entry> items;
            size_t lb = lowerBound(headReading);
            std::vector<std::pair<int32_t, std::string>> alts;
            if (lb < dictSize_ && compare(lb, headReading, false) == 0) {
                entries(lb, items);
                for (const auto& e : items) alts.push_back({e.cost, e.surface});
            }
            std::stable_sort(alts.begin(), alts.end());
            size_t taken = 0;
            for (const auto& [c, w] : alts) {
                if (taken >= 12) break;
                size_t before = out.size();
                add(w + tail);
                if (out.size() > before) taken++;
            }
            add(headReading + tail);
            add(toKatakana(headReading) + tail);
        }
        // 整段读音对上的词（み → 実 身 見 味…），常用的在前
        std::vector<Entry> items;
        size_t lb = lowerBound(hira);
        if (lb < dictSize_ && compare(lb, hira, false) == 0) {
            entries(lb, items);
            std::vector<std::pair<int32_t, std::string>> words;
            for (const auto& e : items) words.push_back({e.cost, e.surface});
            std::stable_sort(words.begin(), words.end());
            size_t i = 0;
            for (const auto& [c, w] : words) {
                add(w);
                if (++i == 3) { add(hira); add(kata); }   // 平假名、片假名排在前几个之后
            }
        }
    }
    add(hira);
    add(kata);
    return out;
}

}  // namespace typefly

void typefly::JapaneseEngine::loadPhrases(const std::string& text) {
    phrases_.clear();
    size_t pos = 0;
    while (pos < text.size()) {
        size_t end = text.find('\n', pos);
        if (end == std::string::npos) end = text.size();
        std::string line = text.substr(pos, end - pos);
        pos = end + 1;
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (line.empty() || line[0] == '#') continue;
        size_t tab = line.find('\t');
        if (tab == std::string::npos || tab == 0 || tab + 1 >= line.size()) continue;
        phrases_.emplace_back(line.substr(0, tab), line.substr(tab + 1));
    }
}

std::vector<std::pair<std::string, std::string>> typefly::JapaneseEngine::phraseMatches(const std::string& reading, int readingChars,
                                                                                 size_t limit) const {
    std::vector<std::pair<std::string, std::string>> out;
    if (readingChars < 2 || reading.empty()) return out;
    for (const auto& p : phrases_) {
        if (p.first.compare(0, reading.size(), reading) != 0) continue;
        bool dup = false;
        for (const auto& o : out) dup = dup || o.second == p.second;
        if (dup) continue;
        out.push_back(p);
        if (out.size() == limit) break;
    }
    return out;
}

std::vector<typefly::JapaneseEngine::Candidate> typefly::JapaneseEngine::ranked(std::vector<Candidate> cands, const std::string& reading, int n,
                                                                               const std::vector<std::string>& userExact,
                                                                               const std::vector<std::pair<std::string, std::string>>& userLonger,
                                                                               const std::vector<Candidate>& extra) const {
    std::vector<Candidate> exact, longer, phrases, exactPhrase;
    for (const auto& w : userExact) exact.push_back({w, n, ""});
    for (const auto& [r, w] : userLonger) longer.push_back({w, n, r});
    for (const auto& [r, w] : phraseMatches(reading, n)) {
        phrases.push_back({w, n, r == reading ? "" : r});
        if (r == reading) exactPhrase.push_back({w, n, ""});
    }
    if (exact.empty() && longer.empty() && phrases.empty() && extra.empty()) return cands;
    std::vector<Candidate> head = !exact.empty() ? exact : !exactPhrase.empty() ? exactPhrase
                                  : std::vector<Candidate>(cands.begin(), cands.begin() + std::min<size_t>(1, cands.size()));
    std::vector<Candidate> out;
    std::set<std::string> seen;
    // 同一个写法只出一次（推荐的「ありがとう」和读音对上的「ありがとう」是一个）
    for (const std::vector<Candidate>* list : {static_cast<const std::vector<Candidate>*>(&head), &extra, static_cast<const std::vector<Candidate>*>(&longer), static_cast<const std::vector<Candidate>*>(&phrases), static_cast<const std::vector<Candidate>*>(&cands)})
        for (const auto& c : *list)
            if (seen.insert(c.consumed == n ? c.word : c.word + "#" + std::to_string(c.consumed)).second) out.push_back(c);
    return out;
}
