// 简体 → 繁体：hant_map.txt（tools/make_hant.swift 用 ICU 的 Hans-Hant 生成，和 iPhone 键盘一样）。
// 每行「简体\t繁体」：和简体不一样的单字，和逐字转会转错的词（皇后、干净）。按最长的词先配
#pragma once
#include <string>
#include <unordered_map>

namespace typefly {

class HantMap {
public:
    bool load(const std::string& text);
    bool loaded() const { return !map_.empty(); }
    std::string convert(const std::string& s) const;

private:
    std::unordered_map<std::string, std::string> map_;
    size_t maxChars_ = 1;
};

}  // namespace typefly
