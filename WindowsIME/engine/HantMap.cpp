#include "HantMap.h"

#include <vector>

namespace typefly {

static size_t charLen(unsigned char c) { return c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4; }

bool HantMap::load(const std::string& text) {
    map_.clear();
    maxChars_ = 1;
    size_t p = 0;
    while (p < text.size()) {
        size_t nl = text.find('\n', p);
        if (nl == std::string::npos) nl = text.size();
        size_t tab = text.find('\t', p);
        if (tab != std::string::npos && tab < nl) {
            std::string a = text.substr(p, tab - p), b = text.substr(tab + 1, nl - tab - 1);
            if (!b.empty() && b.back() == '\r') b.pop_back();
            size_t chars = 0;
            for (size_t i = 0; i < a.size(); i += charLen((unsigned char)a[i])) chars++;
            if (chars > maxChars_) maxChars_ = chars;
            map_[a] = b;
        }
        p = nl + 1;
    }
    return !map_.empty();
}

std::string HantMap::convert(const std::string& s) const {
    if (map_.empty()) return s;
    // 每个字的开头
    std::vector<size_t> starts;
    for (size_t i = 0; i < s.size(); i += charLen((unsigned char)s[i])) starts.push_back(i);
    starts.push_back(s.size());
    std::string out;
    size_t n = starts.size() - 1;
    for (size_t i = 0; i < n;) {
        bool hit = false;
        for (size_t len = std::min(maxChars_, n - i); len >= 1; len--) {
            auto it = map_.find(s.substr(starts[i], starts[i + len] - starts[i]));
            if (it != map_.end()) {
                out += it->second;
                i += len;
                hit = true;
                break;
            }
            // 多字的词没配上，但它的字可能整个都不用转（皇后 这种词在表里）：接着试短一点的
        }
        if (!hit) {
            out += s.substr(starts[i], starts[i + 1] - starts[i]);
            i++;
        }
    }
    return out;
}

}  // namespace typefly
