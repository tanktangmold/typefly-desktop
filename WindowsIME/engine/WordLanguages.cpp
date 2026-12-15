#include "WordLanguages.h"

#include <algorithm>
#include <climits>
#include <cstdint>
#include <cstring>
#include <set>

#include "UnicodeTables.inc"

namespace typefly {

const char* wordLangCode(WordLang l) {
    switch (l) {
    case WordLang::Russian: return "ru";
    case WordLang::Korean: return "ko";
    case WordLang::Vietnamese: return "vi";
    case WordLang::Thai: return "th";
    case WordLang::Spanish: return "es";
    case WordLang::French: return "fr";
    case WordLang::Portuguese: return "pt";
    case WordLang::English: return "en";
    default: return "de";
    }
}

bool wordLangFromCode(const std::string& code, WordLang& out) {
    for (WordLang l : kWordLangs)
        if (code == wordLangCode(l)) { out = l; return true; }
    return false;
}

// MARK: - UTF-8 / UTF-32

std::u32string toU32(const std::string& s) {
    std::u32string out;
    for (size_t i = 0; i < s.size();) {
        unsigned char c = s[i];
        int n = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
        char32_t v = n == 1 ? c : n == 2 ? (c & 0x1F) : n == 3 ? (c & 0x0F) : (c & 0x07);
        for (int k = 1; k < n && i + k < s.size(); k++) v = (v << 6) | (s[i + k] & 0x3F);
        out += v;
        i += n;
    }
    return out;
}

std::string fromU32(const std::u32string& s) {
    std::string out;
    for (char32_t c : s) {
        if (c < 0x80) out += char(c);
        else if (c < 0x800) { out += char(0xC0 | (c >> 6)); out += char(0x80 | (c & 0x3F)); }
        else if (c < 0x10000) { out += char(0xE0 | (c >> 12)); out += char(0x80 | ((c >> 6) & 0x3F)); out += char(0x80 | (c & 0x3F)); }
        else { out += char(0xF0 | (c >> 18)); out += char(0x80 | ((c >> 12) & 0x3F)); out += char(0x80 | ((c >> 6) & 0x3F)); out += char(0x80 | (c & 0x3F)); }
    }
    return out;
}

namespace uni {

template <size_t N>
static char32_t lookup(const char32_t (&table)[N][2], char32_t c) {
    size_t lo = 0, hi = N;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (table[mid][0] < c) lo = mid + 1; else hi = mid;
    }
    return lo < N && table[lo][0] == c ? table[lo][1] : c;
}

char32_t lower(char32_t c) { return lookup(kLower, c); }
char32_t upper(char32_t c) { return lookup(kUpper, c); }

std::u32string lower(const std::u32string& s) {
    std::u32string o = s;
    for (auto& c : o) c = lower(c);
    return o;
}

std::u32string upper(const std::u32string& s) {
    std::u32string o = s;
    for (auto& c : o) c = upper(c);
    return o;
}

std::u32string nfd(const std::u32string& s) {
    std::u32string out;
    constexpr size_t N = sizeof(kDecomp) / sizeof(kDecomp[0]);
    for (char32_t c : s) {
        if (c >= 0xAC00 && c <= 0xD7A3) {   // 한글 음절 → 초성 중성 (종성)
            int i = int(c - 0xAC00);
            out += char32_t(0x1100 + i / (21 * 28));
            out += char32_t(0x1161 + (i / 28) % 21);
            if (i % 28) out += char32_t(0x11A7 + i % 28);
            continue;
        }
        size_t lo = 0, hi = N;
        while (lo < hi) {
            size_t mid = (lo + hi) / 2;
            if (kDecomp[mid][0] < c) lo = mid + 1; else hi = mid;
        }
        if (lo < N && kDecomp[lo][0] == c) {
            for (int k = 1; k < 4 && kDecomp[lo][k]; k++) out += kDecomp[lo][k];
        } else {
            out += c;
        }
    }
    return out;
}

char32_t compose(char32_t base, char32_t mark) {
    for (const auto& r : kCompose)
        if (r[0] == base && r[1] == mark) return r[2];
    return 0;
}

}  // namespace uni

// MARK: - 实体键盘

static char32_t russianPC(char32_t ch) {
    static const std::u32string lowerKeys = U"`qwertyuiop[]asdfghjkl;'zxcvbnm,.";
    static const std::u32string ru = U"ёйцукенгшщзхъфывапролджэячсмитьбю";
    static const std::u32string upperKeys = U"~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>";
    size_t i = lowerKeys.find(ch);
    if (i != std::u32string::npos) return ru[i];
    i = upperKeys.find(ch);
    if (i != std::u32string::npos) return uni::upper(ru[i]);
    // 不是字母的键：/ 是句号，⇧/ 是逗号，上档数字是俄文键盘的符号
    switch (ch) {
    case '/': return '.';
    case '?': return ',';
    case '@': return '"';
    case '#': return U'№';
    case '$': return ';';
    case '^': return ':';
    case '&': return '?';
    case '|': return '/';
    default: return 0;
    }
}

/// 泰文 Kedmanee（泰国标准键盘）。` 键留给表情包
static char32_t kedmanee(char32_t ch) {
    static const std::pair<std::u32string, std::u32string> rows[] = {
        {U"1234567890-=", U"ๅ/-ภถุึคตจขช"},
        {U"qwertyuiop[]\\", U"ๆไำพะัีรนยบลฃ"},
        {U"asdfghjkl;'", U"ฟหกดเ้่าสวง"},
        {U"zxcvbnm,./", U"ผปแอิืทมใฝ"},
        {U"!@#$%^&*()_+", U"+๑๒๓๔ู฿๕๖๗๘๙"},
        {U"QWERTYUIOP{}|", U"๐\"ฎฑธํ๊ณฯญฐ,ฅ"},
        {U"ASDFGHJKL:\"", U"ฤฆฏโฌ็๋ษศซ."},
        {U"ZXCVBNM<>?", U"()ฉฮฺ์?ฒฬฦ"},
    };
    for (const auto& [keys, th] : rows) {
        size_t i = keys.find(ch);
        if (i != std::u32string::npos && i < th.size()) return th[i];
    }
    return 0;
}

static bool asciiLetter(char32_t c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

char32_t physicalKey(WordLang l, char32_t ch, bool shift) {
    switch (l) {
    case WordLang::Russian: return russianPC(ch);
    case WordLang::Thai: return kedmanee(ch);
    case WordLang::Korean:
        if (!asciiLetter(ch)) return 0;
        return hangul::jamo(ch >= 'A' && ch <= 'Z' ? ch + 32 : ch, shift);
    default: return asciiLetter(ch) ? ch : 0;
    }
}

bool isWordLetter(WordLang l, char32_t c) {
    switch (l) {
    case WordLang::Russian: return c >= 0x400 && c <= 0x4FF;
    case WordLang::Thai: return c >= 0x0E01 && c <= 0x0E4E && c != 0x0E3F;
    default: return c != 0;
    }
}

// MARK: - 葡萄牙文：美式国际键盘的死键

bool isDeadKey(char32_t ch) { return ch == '\'' || ch == '`' || ch == '~' || ch == '^' || ch == '"'; }

char32_t deadKeyCompose(char32_t dead, char32_t letter) {
    // 和 Windows「美式键盘 - 国际」一样能组的字母（小写；大写照样）
    const char* letters;
    char32_t mark;
    switch (dead) {
    case '\'': letters = "aeiouyc"; mark = 0x301; break;
    case '`': letters = "aeiou"; mark = 0x300; break;
    case '~': letters = "aon"; mark = 0x303; break;
    case '^': letters = "aeiou"; mark = 0x302; break;
    case '"': letters = "aeiouy"; mark = 0x308; break;
    default: return 0;
    }
    const bool upper = letter >= 'A' && letter <= 'Z';
    const char32_t low = upper ? letter + 32 : letter;
    if (low == 0 || low > 0x7F || !std::strchr(letters, char(low))) return 0;
    if (dead == '"' && upper && low == 'y') return 0;   // 美式国际键盘没有 Ÿ
    char32_t c = low == 'c' ? U'ç' : uni::compose(low, mark);   // ' c = ç
    if (!c) return 0;
    return upper ? uni::upper(c) : c;
}

// MARK: - 越南文 Telex

namespace telex {

static char32_t base(char32_t c) {
    switch (c) {
    case U'â': case U'ă': return 'a';
    case U'Â': case U'Ă': return 'A';
    case U'ê': return 'e';
    case U'Ê': return 'E';
    case U'ô': case U'ơ': return 'o';
    case U'Ô': case U'Ơ': return 'O';
    case U'ư': return 'u';
    case U'Ư': return 'U';
    default: return c;
    }
}

static bool isVowel(char32_t c) {
    static const std::u32string v = U"aeiouyAEIOUY";
    return v.find(base(c)) != std::u32string::npos;
}

static bool same(char32_t a, char32_t b) { return uni::lower(a) == uni::lower(b); }
static char32_t keepCase(char32_t like, char32_t c) { return uni::isUpper(like) ? uni::upper(c) : c; }

static char32_t toneMark(char32_t lk) {
    switch (lk) {
    case 's': return 0x301;
    case 'f': return 0x300;
    case 'r': return 0x309;
    case 'x': return 0x303;
    case 'j': return 0x323;
    default: return 0;
    }
}

std::u32string apply(const std::u32string& keys) {
    std::u32string letters;
    char32_t tone = 0, toneKey = 0;
    auto hasVowel = [&] { return std::any_of(letters.begin(), letters.end(), isVowel); };
    auto lastVowelIndex = [&]() -> int {
        for (int i = int(letters.size()) - 1; i >= 0; i--)
            if (isVowel(letters[i])) return i;
        return -1;
    };
    for (char32_t k : keys) {
        char32_t lk = uni::lower(k);
        // 声调
        if (char32_t mark = toneMark(lk); mark && hasVowel()) {
            if (toneKey == lk) { tone = 0; toneKey = 0; letters += k; continue; }   // ss → s
            tone = mark;
            toneKey = lk;
            continue;
        }
        if (lk == 'z' && tone && hasVowel()) { tone = 0; toneKey = 0; continue; }
        // dd → đ
        if (lk == 'd') {
            int i = -1;
            for (int j = 0; j < int(letters.size()); j++)
                if (same(letters[j], 'd') || same(letters[j], U'đ')) { i = j; break; }
            if (i >= 0) {
                bool consonantAfter = false;
                for (size_t j = i + 1; j < letters.size(); j++)
                    if (!isVowel(letters[j])) consonantAfter = true;
                if (letters[i] == U'đ' || letters[i] == U'Đ') { letters[i] = keepCase(letters[i], 'd'); letters += k; }
                else if (i == int(letters.size()) - 1 || !consonantAfter) letters[i] = keepCase(letters[i], U'đ');
                else letters += k;
                continue;
            }
        }
        // aa ee oo → â ê ô
        if (lk == 'a' || lk == 'e' || lk == 'o') {
            int i = lastVowelIndex();
            if (i >= 0) {
                char32_t v = letters[i];
                char32_t hat = lk == 'a' ? U'â' : lk == 'e' ? U'ê' : U'ô';
                if (same(v, lk)) { letters[i] = keepCase(v, hat); continue; }
                if (same(v, hat)) { letters[i] = keepCase(v, lk); letters += k; continue; }
            }
        }
        // w：ă ơ ư，uo → ươ，没有元音时就是 ư
        if (lk == 'w') {
            int i = lastVowelIndex();
            if (i >= 0) {
                char32_t v = letters[i];
                if (same(v, 'o') && i > 0 && same(letters[i - 1], 'u')) {
                    letters[i - 1] = keepCase(letters[i - 1], U'ư');
                    letters[i] = keepCase(v, U'ơ');
                    continue;
                }
                bool done = true;
                switch (uni::lower(v)) {
                case 'a':
                    // ua + w = ưa（mưa、cửa）；qua + w 才是 quă（quăng）
                    if (i == int(letters.size()) - 1 && i > 0 && same(letters[i - 1], 'u') && !(i > 1 && same(letters[i - 2], 'q'))) {
                        letters[i - 1] = keepCase(letters[i - 1], U'ư');
                        break;
                    }
                    letters[i] = keepCase(v, U'ă');
                    break;
                case 'o': letters[i] = keepCase(v, U'ơ'); break;
                case 'u': letters[i] = keepCase(v, U'ư'); break;
                case U'ă': letters[i] = keepCase(v, 'a'); letters += k; break;
                case U'ơ':
                    if (i > 0 && same(letters[i - 1], U'ư')) letters[i - 1] = keepCase(letters[i - 1], 'u');
                    letters[i] = keepCase(v, 'o');
                    letters += k;
                    break;
                case U'ư': letters[i] = keepCase(v, 'u'); letters += k; break;
                default: done = false;
                }
                if (done) continue;
            }
            if (!letters.empty() && same(letters.back(), U'ư')) { letters.back() = keepCase(letters.back(), 'w'); continue; }
            letters += keepCase(k, U'ư');
            continue;
        }
        letters += k;
    }
    int at = tone ? toneIndex(letters) : -1;
    if (at < 0) return letters;
    if (char32_t c = uni::compose(letters[at], tone)) letters[at] = c;
    else letters.insert(letters.begin() + at + 1, tone);
    return letters;
}

int toneIndex(const std::u32string& letters) {
    std::vector<int> vowels;
    for (int i = 0; i < int(letters.size()); i++)
        if (isVowel(letters[i])) vowels.push_back(i);
    if (vowels.empty()) return -1;
    // qu、gi 的 u、i 算声母的一部分（quá、giá；只有 gi 时是 gì）
    if (vowels.size() > 1 && vowels[0] == 1) {
        std::u32string head = uni::lower(letters.substr(0, 2));
        if (head == U"qu" || head == U"gi") vowels.erase(vowels.begin());
    }
    std::vector<char32_t> low;
    for (int v : vowels) low.push_back(uni::lower(letters[v]));
    for (char32_t want : {U'ơ', U'ê'}) {   // ơ 先，没有再找 ê
        auto it = std::find(low.begin(), low.end(), want);
        if (it != low.end()) return vowels[it - low.begin()];
    }
    for (size_t i = 0; i < low.size(); i++)
        if (low[i] == U'â' || low[i] == U'ă' || low[i] == U'ô') return vowels[i];
    if (vowels.size() >= 3) return vowels[1];
    if (vowels.size() == 2) {
        bool endsWithVowel = vowels[1] == int(letters.size()) - 1;
        if (low[0] == U'ư') return vowels[0];
        return endsWithVowel ? vowels[0] : vowels[1];
    }
    return vowels[0];
}

}  // namespace telex

// MARK: - 韩文两班式

namespace hangul {

static const std::u32string kInitials = U"ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ";
static const std::u32string kMedials = U"ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ";
/// 收音（받침），第 0 个（空）是没有收音
static const std::u32string kFinals = U" ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ";

char32_t jamo(char32_t key, bool shift) {
    static const std::u32string keys = U"qwertyuiopasdfghjklzxcvbnm";
    static const std::u32string jamos = U"ㅂㅈㄷㄱㅅㅛㅕㅑㅐㅔㅁㄴㅇㄹㅎㅗㅓㅏㅣㅋㅌㅊㅍㅠㅜㅡ";
    if (shift) {
        switch (key) {
        case 'q': return U'ㅃ';
        case 'w': return U'ㅉ';
        case 'e': return U'ㄸ';
        case 'r': return U'ㄲ';
        case 't': return U'ㅆ';
        case 'o': return U'ㅒ';
        case 'p': return U'ㅖ';
        default: break;
        }
    }
    size_t i = keys.find(key);
    return i == std::u32string::npos ? 0 : jamos[i];
}

bool isVowel(char32_t c) { return kMedials.find(c) != std::u32string::npos; }
bool isInitial(char32_t c) { return kInitials.find(c) != std::u32string::npos; }
bool isFinal(char32_t c) { return c != ' ' && kFinals.find(c) != std::u32string::npos; }

static char32_t pair(const std::u32string& table, char32_t a, char32_t b) {
    for (size_t i = 0; i + 2 < table.size(); i += 3)
        if (table[i] == a && table[i + 1] == b) return table[i + 2];
    return 0;
}
static const std::u32string kVowelPairs = U"ㅗㅏㅘㅗㅐㅙㅗㅣㅚㅜㅓㅝㅜㅔㅞㅜㅣㅟㅡㅣㅢ";
static const std::u32string kFinalPairs = U"ㄱㅅㄳㄴㅈㄵㄴㅎㄶㄹㄱㄺㄹㅁㄻㄹㅂㄼㄹㅅㄽㄹㅌㄾㄹㅍㄿㄹㅎㅀㅂㅅㅄ";

static bool splitFinal(char32_t jong, char32_t& a, char32_t& b) {
    for (size_t i = 0; i + 2 < kFinalPairs.size(); i += 3)
        if (kFinalPairs[i + 2] == jong) { a = kFinalPairs[i]; b = kFinalPairs[i + 1]; return true; }
    return false;
}

struct Syllable {
    char32_t cho = 0, jung = 0, jong = 0;
    bool empty() const { return !cho && !jung; }
    std::u32string text() const {
        if (cho && jung) {
            size_t l = kInitials.find(cho), v = kMedials.find(jung), t = jong ? kFinals.find(jong) : 0;
            if (l == std::u32string::npos || v == std::u32string::npos || t == std::u32string::npos) return {};
            return std::u32string(1, char32_t(0xAC00 + (l * 21 + v) * 28 + t));
        }
        if (cho) return std::u32string(1, cho);
        if (jung) return std::u32string(1, jung);
        return {};
    }
};

/// 两班式组字：输入一个个字母，已经拼完的音节交出去，正在拼的那个留着
struct Composer {
    Syllable current;
    std::vector<Syllable> history;

    std::u32string start(Syllable s, std::u32string done) {
        current = s;
        history.clear();
        return done;
    }
    void update(Syllable s) {
        history.push_back(current);
        current = s;
    }
    std::u32string feed(char32_t j) { return isVowel(j) ? feedVowel(j) : feedConsonant(j); }

    std::u32string feedConsonant(char32_t c) {
        Syllable s = current;
        if (s.empty()) { update(Syllable{c, 0, 0}); return {}; }
        if (!s.cho || !s.jung) return start(Syllable{c, 0, 0}, current.text());
        if (s.jong) {
            if (char32_t p = pair(kFinalPairs, s.jong, c)) { s.jong = p; update(s); return {}; }
            return start(Syllable{c, 0, 0}, current.text());
        }
        if (isFinal(c)) { s.jong = c; update(s); return {}; }   // ㄸ ㅃ ㅉ 不能当收音
        return start(Syllable{c, 0, 0}, current.text());
    }

    std::u32string feedVowel(char32_t v) {
        Syllable s = current;
        if (s.empty()) { update(Syllable{0, v, 0}); return {}; }
        if (s.jong) {
            // 收音挪到下一个音节：각 + ㅏ → 가가；닭 + ㅏ → 달가
            Syllable next{0, v, 0};
            char32_t a, b;
            if (splitFinal(s.jong, a, b)) { s.jong = a; next.cho = b; }
            else { next.cho = s.jong; s.jong = 0; }
            std::u32string done = s.text();
            current = next;
            history = {Syllable{next.cho, 0, 0}};
            return done;
        }
        if (s.jung) {
            if (char32_t p = pair(kVowelPairs, s.jung, v)) { s.jung = p; update(s); return {}; }
            return start(Syllable{0, v, 0}, current.text());
        }
        s.jung = v;   // 只有初声：加上元音
        update(s);
        return {};
    }
};

std::u32string compose(const std::u32string& jamos) {
    Composer c;
    std::u32string done;
    for (char32_t j : jamos) {
        if (isVowel(j) || isInitial(j) || isFinal(j)) done += c.feed(j);
        else { done += c.current.text(); c = Composer(); done += j; }
    }
    return done + c.current.text();
}

}  // namespace hangul

std::u32string WordComposer::text() const {
    switch (lang) {
    case WordLang::Vietnamese: return telex::apply(keys);
    case WordLang::Korean: return hangul::compose(keys);
    case WordLang::Thai: return thaiOrder(keys);
    default: return keys;
    }
}

/// 泰文：声调符号（่ ้ ๊ ๋）先打、上下元音（ั ิ ี ึ ื ุ ู ฺ）后打时，换成标准顺序（辅音 + 元音 + 声调）。
/// 反过来的顺序在泰文里从来不对，屏幕上看着一样，却查不到词（和 Swift 的 WordComposer.thaiOrder 一样）
std::u32string thaiOrder(const std::u32string& s) {
    std::u32string u = s;
    for (size_t i = 0; i + 1 < u.size();) {
        char32_t a = u[i], b = u[i + 1];
        if (a >= 0x0E48 && a <= 0x0E4B && (b == 0x0E31 || (b >= 0x0E34 && b <= 0x0E3A))) { std::swap(u[i], u[i + 1]); i += 2; }
        else i++;
    }
    return u;
}

// MARK: - 查词

std::u32string foldWord(const std::u32string& w, WordLang l) {
    std::u32string low = uni::lower(w);
    switch (l) {
    case WordLang::Russian:
        // ё 当 е；ъ 当 ь（手机键盘、很多人打字不打 ъ：обьявление 也找得到 объявление）
        for (auto& c : low) {
            if (c == U'ё') c = U'е';
            else if (c == U'ъ') c = U'ь';
        }
        return low;
    case WordLang::Korean: return uni::nfd(low);
    case WordLang::Thai: return low;
    default: {
        std::u32string out;
        for (char32_t u : uni::nfd(low)) {
            if (u >= 0x300 && u <= 0x36F) continue;
            switch (u) {
            case U'đ': out += 'd'; break;
            case U'ß': out += U"ss"; break;
            case U'æ': out += U"ae"; break;
            case U'œ': out += U"oe"; break;
            default: out += u;
            }
        }
        return out;
    }
    }
}

std::vector<std::u32string> koreanAlternatives(const std::u32string& folded) {
    if (folded.empty()) return {folded};
    char32_t last = folded.back();
    if (last < 0x11A8 || last > 0x11C2) return {folded};
    // 收音（종성）→ 声母（초성）
    static const std::map<char32_t, std::u32string> finalToInitial = {
        {0x11A8, U"ᄀ"}, {0x11A9, U"ᄁ"}, {0x11AA, U"ᆨᄉ"}, {0x11AB, U"ᄂ"}, {0x11AC, U"ᆫᄌ"},
        {0x11AD, U"ᆫᄒ"}, {0x11AE, U"ᄃ"}, {0x11AF, U"ᄅ"}, {0x11B0, U"ᆯᄀ"}, {0x11B1, U"ᆯᄆ"},
        {0x11B2, U"ᆯᄇ"}, {0x11B3, U"ᆯᄉ"}, {0x11B4, U"ᆯᄐ"}, {0x11B5, U"ᆯᄑ"},
        {0x11B6, U"ᆯᄒ"}, {0x11B7, U"ᄆ"}, {0x11B8, U"ᄇ"}, {0x11B9, U"ᆸᄉ"}, {0x11BA, U"ᄉ"},
        {0x11BB, U"ᄊ"}, {0x11BC, U"ᄋ"}, {0x11BD, U"ᄌ"}, {0x11BE, U"ᄎ"}, {0x11BF, U"ᄏ"}, {0x11C0, U"ᄐ"},
        {0x11C1, U"ᄑ"}, {0x11C2, U"ᄒ"},
    };
    auto it = finalToInitial.find(last);
    if (it == finalToInitial.end()) return {folded};
    return {folded, folded.substr(0, folded.size() - 1) + it->second};
}

// MARK: - 纠错：挑哪个（照 Swift 的 WordSuggester.typoCost / pickCorrection，Mac 1.0.54）

/// 两个字母在键盘上挨着（美式 QWERTY；俄文按 ЙЦУКЕН 换回所在的键）
static char32_t keyOf(char32_t c) {
    char32_t l = uni::lower(c);
    if (l < 0x80) return l;
    static const std::u32string keys = U"`qwertyuiop[]asdfghjkl;'zxcvbnm,.";
    static const std::u32string ru = U"ёйцукенгшщзхъфывапролджэячсмитьбю";
    size_t i = ru.find(l);
    return i == std::u32string::npos ? 0 : keys[i];
}

bool keysAdjacent(char32_t x, char32_t y) {
    static const std::u32string rows[3] = {U"qwertyuiop[]", U"asdfghjkl;'", U"zxcvbnm,./"};
    char32_t kx = keyOf(x), ky = keyOf(y);
    if (!kx || !ky) return false;
    for (int r = 0; r < 3; r++) {
        size_t i = rows[r].find(kx);
        if (i == std::u32string::npos) continue;
        const std::u32string& row = rows[r];
        if (i > 0 && row[i - 1] == ky) return true;
        if (i + 1 < row.size() && row[i + 1] == ky) return true;
        // 上下两行：错开半个键，挨着的是同一列和右边一列（上一行）/ 左边一列和同一列（下一行）
        if (r > 0) for (size_t k : {i, i + 1}) if (k < rows[r - 1].size() && rows[r - 1][k] == ky) return true;
        if (r < 2) for (long k : {long(i) - 1, long(i)}) if (k >= 0 && size_t(k) < rows[r + 1].size() && rows[r + 1][size_t(k)] == ky) return true;
        return false;
    }
    return false;
}

/// 打错的代价（打的 → 词，都已经去掉重音、小写）：按到旁边的键 0.7、两个相邻字母打反 0.6、
/// 多打或漏打一个重复的字母（siick、slep）0.5，别的增删改 1
double typoCost(const std::u32string& a, const std::u32string& b) {
    const size_t n = a.size(), m = b.size();
    if (n == 0) return double(m);
    if (m == 0) return double(n);
    std::vector<std::vector<double>> d(n + 1, std::vector<double>(m + 1, 0));
    for (size_t i = 0; i <= n; i++) d[i][0] = double(i);
    for (size_t j = 0; j <= m; j++) d[0][j] = double(j);
    for (size_t i = 1; i <= n; i++) {
        for (size_t j = 1; j <= m; j++) {
            const double extra = (i >= 2 && a[i - 1] == a[i - 2]) || (j < m && a[i - 1] == b[j]) || (j >= 1 && a[i - 1] == b[j - 1]) ? 0.5 : 1;
            const double missing = (j >= 2 && b[j - 1] == b[j - 2]) || (j < m && b[j - 1] == b[j]) ? 0.5 : 1;
            const double sub = a[i - 1] == b[j - 1] ? 0 : (keysAdjacent(a[i - 1], b[j - 1]) ? 0.7 : 1);
            double v = std::min({d[i - 1][j] + extra, d[i][j - 1] + missing, d[i - 1][j - 1] + sub});
            if (i >= 2 && j >= 2 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] && a[i - 1] != a[i - 2]) v = std::min(v, d[i - 2][j - 2] + 0.6);
            d[i][j] = v;
        }
    }
    return d[n][m];
}

/// 词里有几个打的没有的重音字母
static int extraMarks(const std::u32string& w, const std::u32string& typed) {
    std::u32string t = uni::lower(typed);
    int n = 0;
    for (char32_t c : uni::lower(w))
        if (c >= 0x80 && t.find(c) == std::u32string::npos) n++;
    return n;
}

/// 从系统和词表给的猜测里挑空格要换成的那个：只差重音的最先；别的按手误代价最小的（一样小时按原来的顺序）。
/// 保守：首字母不一样的不换（除非是头两个字母打反），代价超过 maxCost 不换，
/// 另一个不同的词代价差不到 0.5、又不比它少见时也不换（只在候选里给），拿不准就保留用户打的
std::u32string pickCorrection(const std::u32string& typed, const std::vector<std::u32string>& candidates, double maxCost, WordLang lang,
                              const WordList& list) {
    const double ambiguity = 0.5;
    const std::u32string f = foldWord(typed, lang);
    if (f.size() < 2) return {};
    auto rankOf = [&](const std::u32string& w) { int r = list.rank(uni::lower(w)); return r < 0 ? INT_MAX : r; };
    // 同一个写法（只差重音）有几个时，用和打的最像的那个（Maarie → Marie，不是 Marié）
    std::map<std::u32string, std::u32string> byKey;
    for (const auto& c : candidates) {
        if (c.find(U' ') != std::u32string::npos) continue;
        std::u32string k = foldWord(c, lang);
        auto it = byKey.find(k);
        if (it == byKey.end()) byKey[k] = c;
        else if (extraMarks(c, typed) < extraMarks(it->second, typed)) it->second = c;
    }
    struct Option { double cost; std::u32string word, key; };
    std::vector<Option> all;
    std::set<std::u32string> seen;
    for (const auto& c0 : candidates) {
        if (c0.find(U' ') != std::u32string::npos) continue;
        std::u32string fc = foldWord(c0, lang);
        if (!seen.insert(fc).second) continue;
        const std::u32string& c = byKey[fc];
        if (fc == f && uni::lower(c) == uni::lower(typed)) continue;
        if (fc.empty()) continue;
        const bool swappedHead = fc.size() >= 2 && f[0] == fc[1] && f[1] == fc[0];
        if (fc[0] != f[0] && !swappedHead) continue;
        const double cost = fc == f ? 0 : typoCost(f, fc);
        if (cost > maxCost) continue;
        all.push_back({cost, c, fc});
    }
    if (all.empty()) return {};
    size_t best = 0;   // 代价最小的；一样小的按原来的顺序
    for (size_t i = 1; i < all.size(); i++) if (all[i].cost < all[best].cost) best = i;
    const int r = rankOf(all[best].word);
    if (all[best].cost > 0)
        for (const auto& o : all)
            if (o.key != all[best].key && o.cost < all[best].cost + ambiguity && rankOf(o.word) <= r) return {};
    return all[best].word;
}

/// 改几个字母能变成另一个词；两个挨着的字母打反了（teh → the）算一次
int editDistance(const std::u32string& a, const std::u32string& b) {
    if (a.empty()) return int(b.size());
    if (b.empty()) return int(a.size());
    std::vector<int> prev2(b.size() + 1), prev(b.size() + 1), cur(b.size() + 1);
    for (size_t j = 0; j <= b.size(); j++) prev[j] = int(j);
    for (size_t i = 1; i <= a.size(); i++) {
        cur[0] = int(i);
        for (size_t j = 1; j <= b.size(); j++) {
            cur[j] = std::min({prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)});
            if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) cur[j] = std::min(cur[j], prev2[j - 2] + 1);
        }
        std::swap(prev2, prev);
        std::swap(prev, cur);
    }
    return prev[b.size()];
}

// MARK: - 常用词表

WordList::WordList(WordLang l, const std::string& text) : language(l) {
    size_t pos = 0;
    while (pos < text.size()) {
        size_t nl = text.find('\n', pos);
        std::string line = text.substr(pos, nl == std::string::npos ? std::string::npos : nl - pos);
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (!line.empty()) words_.push_back(toU32(line));
        if (nl == std::string::npos) break;
        pos = nl + 1;
    }
    for (int i = 0; i < int(words_.size()); i++) {
        rankOf_.emplace(uni::lower(words_[i]), i);   // 已经有的不换（取最常用的名次）
        byFold_.push_back({foldWord(words_[i], l), i});
    }
    exactSorted_ = words_;
    std::sort(exactSorted_.begin(), exactSorted_.end());
    std::sort(byFold_.begin(), byFold_.end());
}

int WordList::rank(const std::u32string& w) const {
    auto it = rankOf_.find(uni::lower(w));
    return it == rankOf_.end() ? -1 : it->second;
}

bool WordList::contains(const std::u32string& w) const {
    auto has = [&](const std::u32string& x) { return std::binary_search(exactSorted_.begin(), exactSorted_.end(), x); };
    if (w.empty()) return false;
    if (has(w) || has(uni::lower(w))) return true;
    if (uni::isUpper(w[0])) {
        std::u32string x = w;
        x[0] = uni::lower(x[0]);
        return has(x);
    }
    return false;
}

size_t WordList::lowerBound(const std::u32string& key) const {
    return std::lower_bound(byFold_.begin(), byFold_.end(), key,
                            [](const std::pair<std::u32string, int>& a, const std::u32string& k) { return a.first < k; }) -
           byFold_.begin();
}

static bool hasPrefix(const std::u32string& s, const std::u32string& p) { return s.size() >= p.size() && s.compare(0, p.size(), p) == 0; }

std::vector<std::u32string> WordList::completions(const std::u32string& prefix, size_t limit) const {
    if (prefix.empty() || limit == 0) return {};
    std::vector<int> found;
    for (size_t i = lowerBound(prefix); i < byFold_.size() && hasPrefix(byFold_[i].first, prefix); i++) found.push_back(byFold_[i].second);
    if (found.size() > limit) {
        std::partial_sort(found.begin(), found.begin() + limit, found.end());
        found.resize(limit);
    } else {
        std::sort(found.begin(), found.end());
    }
    std::vector<std::u32string> out;
    for (int i : found) out.push_back(words_[i]);
    return out;
}

std::vector<std::u32string> WordList::nearby(const std::u32string& w, size_t limit) const {
    std::u32string f = foldWord(w, language);
    if (f.size() < 2) return {};
    int maxD = f.size() >= 6 ? 2 : 1;
    std::u32string start(1, f[0]);
    std::vector<std::pair<int, int>> found;   // (差几个, 名次)
    for (size_t i = lowerBound(start); i < byFold_.size() && hasPrefix(byFold_[i].first, start); i++) {
        const auto& k = byFold_[i].first;
        if (std::abs(int(k.size()) - int(f.size())) > maxD) continue;
        int d = editDistance(k, f);
        if (d > 0 && d <= maxD) found.push_back({d, byFold_[i].second});
    }
    std::sort(found.begin(), found.end());
    std::vector<std::u32string> out;
    for (size_t i = 0; i < found.size() && i < limit; i++) out.push_back(words_[found[i].second]);
    return out;
}

std::vector<std::u32string> WordList::sameLetters(const std::u32string& w, size_t limit) const {
    std::u32string f = foldWord(w, language);
    std::vector<std::u32string> out;
    for (const auto& c : completions(f, 40))
        if (foldWord(c, language) == f && out.size() < limit) out.push_back(c);
    return out;
}

// MARK: - 候选

static bool thaiDependent(char32_t u) {
    return (u >= 0x0E31 && u <= 0x0E3A) || (u >= 0x0E47 && u <= 0x0E4E) || u == 0x0E30 || u == 0x0E32 || u == 0x0E33 || u == 0x0E45;
}

static WordSuggestions suggestWord(const std::u32string& word, const std::u32string& head, const WordList& list,
                                   const std::map<std::string, int>& remembered, const SystemSpelling* sys, size_t limit) {
    const WordLang lang = list.language;
    const std::u32string folded = foldWord(word, lang);
    std::vector<std::u32string> prefixes = lang == WordLang::Korean ? koreanAlternatives(folded) : std::vector<std::u32string>{folded};
    // 德文没有变音键时写成 ae oe ue（schoen = schön）
    std::u32string umlautAlt = folded;
    if (lang == WordLang::German) {
        for (const auto& [from, to] : {std::pair<std::u32string, std::u32string>{U"ae", U"a"}, {U"oe", U"o"}, {U"ue", U"u"}}) {
            size_t p = 0;
            while ((p = umlautAlt.find(from, p)) != std::u32string::npos) { umlautAlt.replace(p, from.size(), to); p += to.size(); }
        }
    }
    if (umlautAlt != folded) prefixes.push_back(umlautAlt);
    const bool capital = hasCase(lang) && !word.empty() && uni::isUpper(word[0]);
    const bool allCaps = hasCase(lang) && word.size() > 1 && word == uni::upper(word) && word != uni::lower(word);
    auto matchCase = [&](const std::u32string& w) {
        if (allCaps) return uni::upper(w);
        if (capital && !w.empty()) { std::u32string x = w; x[0] = uni::upper(x[0]); return x; }
        return w;
    };
    auto rankOr = [&](const std::u32string& w, int fallback) { int r = list.rank(w); return r < 0 ? fallback : r; };

    // 1. 自己打过的：次数多的在前
    std::vector<std::pair<std::u32string, int>> mineCounts;
    for (const auto& [k, n] : remembered) {
        std::u32string fk = foldWord(toU32(k), lang);
        for (const auto& p : prefixes)
            if (hasPrefix(fk, p)) { mineCounts.push_back({toU32(k), n}); break; }
    }
    std::sort(mineCounts.begin(), mineCounts.end(), [](const auto& a, const auto& b) {
        return a.second != b.second ? a.second > b.second : a.first.size() < b.first.size();
    });
    // 2. 常用词表：常用的在前
    std::vector<std::u32string> fromList;
    for (const auto& p : prefixes) {
        auto c = list.completions(p, 24);
        fromList.insert(fromList.end(), c.begin(), c.end());
    }
    if (prefixes.size() > 1)
        std::stable_sort(fromList.begin(), fromList.end(), [&](const auto& a, const auto& b) { return rankOr(a, 1 << 30) < rankOr(b, 1 << 30); });
    // 3. 拼错了：词表里只差一两个字母的常用词、系统的猜测
    const std::string word8 = fromU32(word);
    bool known = remembered.count(word8) || remembered.count(fromU32(uni::lower(word))) || list.contains(word);
    // 英文词中间有大写的（WhatsApp、iPhone）是名字，带撇号的（don't、I'm，词表里没有）是缩写：都不纠正
    if (lang == WordLang::English) {
        if (word.find(U'\'') != std::u32string::npos) known = true;
        for (size_t i = 1; i < word.size() && !known; i++) known = uni::isUpper(word[i]);
    }
    // 葡萄牙文带连字符、撇号的（diga-me、guarda-chuva、d'água，词表里大多没有）：空格不自动改，候选照常出
    if (lang == WordLang::Portuguese && word.find_first_of(U"-'") != std::u32string::npos) known = true;
    // 没有这种语言的系统拼写检查时只看词表（near 也够用）
    const bool misspelled = !known && (!sys || !sys->misspelled || sys->misspelled(word8));
    std::vector<std::u32string> guesses;
    if (misspelled) {
        guesses = list.nearby(word);
        if (sys && sys->guesses) {
            std::vector<std::u32string> g;
            for (const auto& s : sys->guesses(word8)) {
                if (g.size() >= 6) break;
                g.push_back(toU32(s));
            }
            if (lang != WordLang::English)   // 英文照系统拼写检查自己的顺序（helo → hello，不是更常用的 help）
                std::stable_sort(g.begin(), g.end(), [&](const auto& a, const auto& b) { return rankOr(a, 900000) < rankOr(b, 900000); });
            // 英文：Windows 自带的英文拼写检查最准（recieve → receive），排在词表里只差一个字母的词前面
            guesses.insert(lang == WordLang::English ? guesses.begin() : guesses.end(), g.begin(), g.end());
        }
        guesses.erase(std::remove_if(guesses.begin(), guesses.end(), [](const auto& g) { return g.find(U' ') != std::u32string::npos; }),
                      guesses.end());
    }
    // 和打的字母一样、只差重音的词（cafe → café）排在补全前面
    std::vector<std::u32string> same;
    for (const auto& w : fromList)
        if (foldWord(w, lang) == folded) same.push_back(w);
    if (umlautAlt != folded) {
        std::vector<std::u32string> uml;
        for (const auto& w : fromList)
            if (foldWord(w, lang) == umlautAlt && w.find_first_of(U"äöüÄÖÜ") != std::u32string::npos) uml.push_back(w);
        same.insert(same.begin(), uml.begin(), uml.end());
    }
    // 空格自动换成的纠正：只差重音的（senor → señor），或者只差一处常见手误的词（превет → привет、hbalar → hablar）
    std::u32string correction;
    // 英文：和 Mac、iPhone 一样的常见打法（不打撇号、常见拼错：dont → don't、i → I、helo → hello）先看；自己打过的不换
    if (lang == WordLang::English && autocorrects(lang) && !remembered.count(word8)) {
        static const std::map<std::u32string, std::u32string> commonFixes = {
            {U"i", U"I"}, {U"im", U"I'm"}, {U"ive", U"I've"}, {U"id've", U"I'd've"},
            {U"dont", U"don't"}, {U"cant", U"can't"}, {U"wont", U"won't"}, {U"didnt", U"didn't"}, {U"doesnt", U"doesn't"},
            {U"isnt", U"isn't"}, {U"wasnt", U"wasn't"}, {U"arent", U"aren't"}, {U"werent", U"weren't"}, {U"havent", U"haven't"},
            {U"hasnt", U"hasn't"}, {U"hadnt", U"hadn't"}, {U"couldnt", U"couldn't"}, {U"shouldnt", U"shouldn't"}, {U"wouldnt", U"wouldn't"},
            {U"youre", U"you're"}, {U"theyre", U"they're"}, {U"thats", U"that's"}, {U"whats", U"what's"}, {U"theres", U"there's"},
            {U"hows", U"how's"}, {U"wheres", U"where's"}, {U"whos", U"who's"}, {U"youll", U"you'll"}, {U"youve", U"you've"}, {U"theyll", U"they'll"},
            {U"helo", U"hello"}, {U"wat", U"what"}, {U"wich", U"which"}, {U"alot", U"a lot"}, {U"thnk", U"think"}, {U"yuo", U"you"},
            {U"sory", U"sorry"}, {U"realy", U"really"}, {U"cna", U"can"}, {U"nad", U"and"}, {U"samle", U"sample"}, {U"metting", U"meeting"},
            {U"tahnks", U"thanks"}, {U"thansk", U"thanks"}, {U"pleae", U"please"}, {U"plz", U"please"},
        };
        auto it = commonFixes.find(uni::lower(word));
        if (it != commonFixes.end())
            correction = word == uni::lower(word) || it->second[0] == U'I' ? it->second : matchCase(it->second);
    }
    if (correction.empty() && autocorrects(lang) && misspelled && word.size() >= 2) {
        // 只差大小写的（德文名词 anfang → Anfang）至少 4 个字母，免得 dan 被换成人名 Dan
        for (const auto& s : same)
            if (uni::lower(s) != uni::lower(word) || word.size() >= 4) { correction = matchCase(s); break; }
        // 没有系统拼写检查时，词表里有（只是大小写不同，Dan）的词不按「差一两个字母」去换
        const bool haveChecker = sys && sys->misspelled;
        if (correction.empty() && word.size() >= 3 && (haveChecker || list.rank(word) < 0)) {
            // 0.8.7（照 Mac 1.0.54）：按手误代价挑（hbalar → hablar、lpan → plan），分不出是哪个就不换
            // 挑的范围比候选宽：词表里差一两个字母的多看几个，再加上头两个字母打反的（lpan → plan，同一个首字母里找不到）
            std::vector<std::u32string> pool = guesses;
            for (const auto& w : list.nearby(word, 12)) pool.push_back(w);
            if (folded.size() >= 2) {
                std::u32string swapped = folded;
                std::swap(swapped[0], swapped[1]);
                for (const auto& w : list.sameLetters(swapped, 2)) pool.push_back(w);
            }
            std::u32string g = pickCorrection(word, pool, word.size() >= 7 ? 2 : 1, lang, list);
            if (!g.empty()) correction = matchCase(g);
        }
    }
    std::vector<std::u32string> ordered;
    std::set<std::u32string> seen;
    auto add = [&](const std::u32string& w) {
        std::u32string m = remembered.count(fromU32(w)) && w != uni::lower(w) ? w : matchCase(w);
        if (m == word || !seen.insert(uni::lower(m)).second) return;
        ordered.push_back(m);
    };
    for (const auto& [w, n] : mineCounts) add(w);
    // 英文和 iPhone 一样候选只按常用程度排（纠正的词在里面就不挪到前面）
    if (!correction.empty() && lang != WordLang::English) add(correction);
    for (const auto& w : same) add(w);
    std::vector<std::u32string> rest = fromList;
    std::stable_sort(rest.begin(), rest.end(), [&](const auto& a, const auto& b) { return rankOr(a, 500000) < rankOr(b, 500000); });
    for (const auto& w : rest) add(w);
    for (const auto& w : guesses) add(w);

    WordSuggestions out;
    out.items.push_back(fromU32(head + word));
    for (size_t i = 0; i < ordered.size() && i < limit; i++) out.items.push_back(fromU32(head + ordered[i]));
    if (!correction.empty()) {
        std::string c = fromU32(head + correction);
        if (std::find(out.items.begin(), out.items.end(), c) == out.items.end()) out.items.insert(out.items.begin() + 1, c);
        out.correction = c;
    }
    out.replacing = fromU32(word);
    return out;
}

WordSuggestions suggestWords(const std::string& typed8, const WordList& list, const std::map<std::string, int>& remembered,
                             const SystemSpelling* sys, size_t limit) {
    if (typed8.empty()) return {};
    std::u32string typed = toU32(typed8);
    if (list.language != WordLang::Thai) return suggestWord(typed, U"", list, remembered, sys, limit);
    // 泰文词之间不空格：在打的这串字里找最后一个还没打完的词（最长的、词库里有以它开头的词的那段）
    for (size_t n = std::min<size_t>(typed.size(), 16); n >= 1; n--) {
        std::u32string tail = typed.substr(typed.size() - n);
        if (thaiDependent(tail[0])) continue;   // 开头是元音符号、声调符号的不算一个词的开头
        bool known = !list.completions(tail, 1).empty();
        if (!known)
            for (const auto& [k, c] : remembered)
                if (hasPrefix(toU32(k), tail)) { known = true; break; }
        if (known) return suggestWord(tail, typed.substr(0, typed.size() - n), list, remembered, sys, limit);
    }
    WordSuggestions out;
    out.items = {typed8};
    out.replacing = typed8;
    return out;
}

// MARK: - 自己打过的词

void WordMemory::learn(const std::string& word8, const std::string& lang, bool atSentenceStart) {
    std::u32string w = toU32(word8);
    if (w.empty() || w.size() > 30) return;
    std::u32string form = w;
    bool upperInside = std::any_of(w.begin() + 1, w.end(), uni::isUpper);
    if (!upperInside && !(uni::isUpper(w[0]) && !atSentenceStart)) form = uni::lower(w);   // Tokyo、iPhone 照原样
    auto& m = words_[lang];
    m[fromU32(form)]++;
    if (m.size() > 3000) {
        std::vector<std::pair<std::string, int>> all(m.begin(), m.end());
        std::sort(all.begin(), all.end(), [](const auto& a, const auto& b) { return a.second > b.second; });
        all.resize(2000);
        m = std::map<std::string, int>(all.begin(), all.end());
    }
    if (onChanged) onChanged();
}

const std::map<std::string, int>& WordMemory::words(const std::string& lang) const {
    static const std::map<std::string, int> none;
    auto it = words_.find(lang);
    return it == words_.end() ? none : it->second;
}

std::string WordMemory::serialize() const {
    std::string out;
    for (const auto& [lang, m] : words_)
        for (const auto& [w, n] : m) out += lang + "\t" + w + "\t" + std::to_string(n) + "\n";
    return out;
}

static void parseMemory(const std::string& text, const std::function<void(const std::string&, const std::string&, int)>& f) {
    size_t pos = 0;
    while (pos < text.size()) {
        size_t nl = text.find('\n', pos);
        std::string line = text.substr(pos, nl == std::string::npos ? std::string::npos : nl - pos);
        size_t a = line.find('\t'), b = a == std::string::npos ? a : line.find('\t', a + 1);
        if (b != std::string::npos) {
            int n = atoi(line.c_str() + b + 1);
            if (n > 0) f(line.substr(0, a), line.substr(a + 1, b - a - 1), n);
        }
        if (nl == std::string::npos) break;
        pos = nl + 1;
    }
}

void WordMemory::load(const std::string& text) {
    words_.clear();
    parseMemory(text, [this](const std::string& l, const std::string& w, int n) { words_[l][w] = n; });
}

void WordMemory::merge(const std::string& text) {
    parseMemory(text, [this](const std::string& l, const std::string& w, int n) {
        int& have = words_[l][w];
        have = std::max(have, n);
    });
}

}  // namespace typefly
