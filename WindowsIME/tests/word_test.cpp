// 新输入语言的引擎测试（照 new-input-languages-design.md 的用例）
#include <cstdio>
#include <fstream>
#include <sstream>
#include "../engine/WordLanguages.h"
using namespace typefly;
static int fails = 0;
static std::string dir;
static std::string read(const std::string& p) { std::ifstream f(p, std::ios::binary); std::stringstream s; s << f.rdbuf(); return s.str(); }
static std::string typeKeys(WordLang l, const std::string& keys) {
    WordComposer c; c.lang = l;
    for (char ch : keys) { char32_t k = physicalKey(l, (unsigned char)ch, ch >= 'A' && ch <= 'Z'); if (k) c.keys += k; }
    return fromU32(c.text());
}
static void eq(const char* what, const std::string& got, const std::string& want) {
    if (got != want) { fails++; printf("FAIL %s: got [%s] want [%s]\n", what, got.c_str(), want.c_str()); }
}
static std::string join(const std::vector<std::string>& v) { std::string s; for (auto& x : v) s += x + "|"; return s; }
static void has(const char* what, const WordSuggestions& s, const std::string& w, int at = -1) {
    auto it = std::find(s.items.begin(), s.items.end(), w);
    bool ok = it != s.items.end() && (at < 0 || it - s.items.begin() == at);
    if (!ok) { fails++; printf("FAIL %s: [%s] not at %d in %s\n", what, w.c_str(), at, join(s.items).c_str()); }
}
int main(int argc, char** argv) {
    dir = argc > 1 ? argv[1] : "../../KeyboardUI/Resources";
    std::map<WordLang, WordList*> lists;
    for (WordLang l : kWordLangs) lists[l] = new WordList(l, read(dir + "/words_" + wordLangCode(l) + ".txt"));
    std::map<std::string, int> none;
    auto sug = [&](WordLang l, const std::string& w) { return suggestWords(w, *lists[l], none, nullptr); };
    eq("ru ghbdtn", typeKeys(WordLang::Russian, "ghbdtn"), "привет");
    eq("ru cgfcb,j", typeKeys(WordLang::Russian, "cgfcb,j"), "спасибо");
    eq("ru correction", sug(WordLang::Russian, "превет").correction, "привет");
    has("ru спас", sug(WordLang::Russian, "спас"), "спасибо", 1);
    eq("ru обьявление", sug(WordLang::Russian, "обьявление").correction, "объявление");
    has("ru еще", sug(WordLang::Russian, "еще"), "ещё");
    eq("ko", typeKeys(WordLang::Korean, "dkssudgktpdy"), "안녕하세요");
    has("ko 안녀", sug(WordLang::Korean, "안녀"), "안녕");
    has("ko 안녀2", sug(WordLang::Korean, "안녀"), "안녕하세요");
    has("ko 안", sug(WordLang::Korean, "안"), "아니");
    eq("vi vieejt", typeKeys(WordLang::Vietnamese, "vieejt"), "việt");
    eq("vi nguwowfi", typeKeys(WordLang::Vietnamese, "nguwowfi"), "người");
    eq("vi muaw", typeKeys(WordLang::Vietnamese, "muaw"), "mưa");
    eq("vi quawng", typeKeys(WordLang::Vietnamese, "quawng"), "quăng");
    eq("vi hoaf", typeKeys(WordLang::Vietnamese, "hoaf"), "hòa");
    eq("vi quas", typeKeys(WordLang::Vietnamese, "quas"), "quá");
    eq("vi gif", typeKeys(WordLang::Vietnamese, "gif"), "gì");
    eq("vi dd", typeKeys(WordLang::Vietnamese, "ddi"), "đi");
    eq("vi aaa", typeKeys(WordLang::Vietnamese, "aaa"), "aa");
    eq("vi Vieejt", typeKeys(WordLang::Vietnamese, "Vieejt"), "Việt");
    has("vi viet", sug(WordLang::Vietnamese, "viet"), "viết");
    has("vi viet2", sug(WordLang::Vietnamese, "viet"), "Việt");   // 词表并进人名后是大写的 Việt
    eq("th", typeKeys(WordLang::Thai, "l;ylfu"), "สวัสดี");
    has("th ขอบ", sug(WordLang::Thai, "ขอบ"), "ขอบคุณ", 3);   // 前面可能是 ขอบคุณครับ / ค่ะ
    has("th head", sug(WordLang::Thai, "สวัสดีขอบ"), "สวัสดีขอบคุณ", 3);
    eq("es senor", sug(WordLang::Spanish, "senor").correction, "señor");
    has("es manana", sug(WordLang::Spanish, "manana"), "mañana");
    eq("fr ca", sug(WordLang::French, "ca").correction, "ça");
    has("fr ecole", sug(WordLang::French, "ecole"), "école");
    has("fr cafe", sug(WordLang::French, "cafe"), "café");
    eq("de schoen", sug(WordLang::German, "schoen").correction, "schön");
    eq("de anfang", sug(WordLang::German, "anfang").correction, "Anfang");
    eq("de strasse", sug(WordLang::German, "strasse").correction, "Straße");
    eq("de dan", sug(WordLang::German, "dan").correction, "");
    eq("de Schoen", sug(WordLang::German, "Schoen").correction, "Schön");
    // 葡萄牙文
    eq("pt code", wordLangCode(WordLang::Portuguese), "pt");
    { WordLang l; eq("pt from code", wordLangFromCode("pt", l) && l == WordLang::Portuguese ? "yes" : "no", "yes"); }
    eq("pt list loaded", lists[WordLang::Portuguese]->size() > 30000 ? "yes" : "no", "yes");
    eq("pt nao", sug(WordLang::Portuguese, "nao").correction, "não");
    eq("pt voce", sug(WordLang::Portuguese, "voce").correction, "você");
    eq("pt cotacao", sug(WordLang::Portuguese, "cotacao").correction, "cotação");
    eq("pt Nao", sug(WordLang::Portuguese, "Nao").correction, "Não");
    has("pt obrigad", sug(WordLang::Portuguese, "obrigad"), "obrigado");
    eq("pt fold", fromU32(foldWord(toU32("Informação"), WordLang::Portuguese)), "informacao");
    eq("pt diga-me kept", sug(WordLang::Portuguese, "diga-me").correction, "");
    eq("pt d'água kept", sug(WordLang::Portuguese, "d'água").correction, "");
    eq("pt letter key", typeKeys(WordLang::Portuguese, "Ola"), "Ola");
    // 死键（Windows 美式国际键盘）
    auto dk = [](char32_t d, char32_t c) { char32_t r = deadKeyCompose(d, c); return r ? fromU32(std::u32string(1, r)) : std::string("-"); };
    eq("dead keys", std::string() + (isDeadKey('\'') ? "'" : "") + (isDeadKey('`') ? "`" : "") + (isDeadKey('~') ? "~" : "") +
                        (isDeadKey('^') ? "^" : "") + (isDeadKey('"') ? "\"" : "") + (isDeadKey('-') ? "-" : "") + (isDeadKey('a') ? "a" : ""),
       "'`~^\"");
    std::string acute, grave, tilde, circ, uml;
    for (char c : std::string("aeiouyc")) acute += dk('\'', c);
    for (char c : std::string("aeiou")) grave += dk('`', c);
    for (char c : std::string("aon")) tilde += dk('~', c);
    for (char c : std::string("aeiou")) circ += dk('^', c);
    for (char c : std::string("aeiouy")) uml += dk('"', c);
    eq("dead '", acute, "áéíóúýç");
    eq("dead `", grave, "àèìòù");
    eq("dead ~", tilde, "ãõñ");
    eq("dead ^", circ, "âêîôû");
    eq("dead \"", uml, "äëïöüÿ");
    eq("dead caps", dk('\'', 'A') + dk('~', 'A') + dk('\'', 'C') + dk('^', 'E') + dk('~', 'O') + dk('`', 'A') + dk('"', 'U'), "ÁÃÇÊÕÀÜ");
    eq("dead no combo", dk('\'', 't') + dk('~', 'e') + dk('^', 'c') + dk('`', 'n') + dk('\'', '1') + dk('\'', ' ') + dk('"', 'Y') + dk('a', 'a'),
       "--------");
    // 记住的词排第一、不被纠正
    std::map<std::string, int> mine{{"превед", 3}};
    eq("ru remembered", suggestWords("превед", *lists[WordLang::Russian], mine, nullptr).correction, "");
    has("ru remembered first", suggestWords("прев", *lists[WordLang::Russian], mine, nullptr), "превед", 1);
    WordMemory m; m.learn("Hola", "es", true); m.learn("Madrid", "es", false);
    eq("memory lower", std::to_string(m.words("es").count("hola")), "1");
    eq("memory name", std::to_string(m.words("es").count("Madrid")), "1");
    WordMemory m2; m2.load(m.serialize()); eq("memory roundtrip", std::to_string(m2.words("es").size()), "2");
    printf("%d failures\n", fails);
    return fails ? 1 : 0;
}
