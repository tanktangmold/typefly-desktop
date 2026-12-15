#pragma once
#include <string>
#include <vector>

namespace typefly {

/// 打字时候选里的表情（和苹果、搜狗、微软拼音一样：打「哈哈」候选里有 😄）。
/// 表和 Mac 版 MacIME/Sources/EmojiWords.swift 一样：中文简体词、日文写法 → 表情
std::vector<std::string> emojisFor(const std::string& word);   // 最多两个
bool isEmojiCandidate(const std::string& s);                    // 是表里的表情（选了不记进词库）

}  // namespace typefly
