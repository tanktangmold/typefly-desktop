// 「选过的词下次排第一」：和 iPhone / Mac 引擎同样的检查
#include <cstdio>
#include <string>

#include "../engine/PinyinEngine.h"

using namespace typefly;
static int failures = 0;

static std::string first(PinyinEngine& e, const std::string& in, int k = 0) {
    auto s = e.suggest(in);
    return int(s.candidates.size()) > k ? s.candidates[k].word : "";
}

static bool pick(PinyinEngine& e, const std::string& in, const std::string& w) {
    for (const auto& c : e.suggest(in, 300).candidates)
        if (c.word == w) { e.learn(c); return true; }
    return false;
}

static void check(const char* name, const std::string& got, const std::string& want) {
    bool ok = got == want;
    std::printf("%s %-32s got=[%s] want=[%s]\n", ok ? "ok  " : "FAIL", name, got.c_str(), want.c_str());
    if (!ok) failures++;
}

int main(int argc, char** argv) {
    PinyinEngine e;
    if (!e.load(argv[1], argv[2])) return 1;
    std::string shu0 = first(e, "shu"), s0 = first(e, "s"), shui0 = first(e, "shui");
    check("before: shui first is not 税务", shui0 == "税务" ? "税务" : "other", "other");
    check("pick 税务 from shuiwu", pick(e, "shuiwu", "税务") ? "yes" : "no", "yes");
    check("shui -> 税务 first", first(e, "shui"), "税务");
    check("sw -> 税务 first", first(e, "sw"), "税务");
    check("shuiw -> 税务 first", first(e, "shuiw"), "税务");
    check("shu unchanged", first(e, "shu"), shu0);
    check("s unchanged", first(e, "s"), s0);
    auto c = e.suggest("shui").candidates;
    check("shui 税务 consumes all", c.empty() ? "" : (c[0].consumesAll ? "yes" : "no"), "yes");
    check("pick 水 from shui", pick(e, "shui", "水") ? "yes" : "no", "yes");
    check("shui -> 水 first after", first(e, "shui"), "水");
    check("shui -> 税务 second", first(e, "shui", 1), "税务");
    // 分两段选：涉 + 税 → 涉税
    Candidate she, shui;
    for (const auto& x : e.suggest("she", 300).candidates) if (x.word == "涉") { she = x; break; }
    for (const auto& x : e.suggest("shui", 300).candidates) if (x.word == "税") { shui = x; break; }
    e.learn(she);
    e.learn(shui);
    e.learnPhrase({she, shui});
    check("sheshui -> 涉税", first(e, "sheshui"), "涉税");
    check("ss -> 涉税", first(e, "ss"), "涉税");
    // 存了再读：时间也在
    std::string saved = e.serializeLearned();
    PinyinEngine f;
    f.load(argv[1], argv[2]);
    f.setLearned(saved);
    // 涉税那步最后选的是「税」，所以现在 shui 是 税、水、税务
    check("shui -> 税 first (picked last)", first(e, "shui"), "税");
    for (int k = 0; k < 3; k++) check("reload keeps order", first(f, "shui", k), first(e, "shui", k));
    // 旧格式（没有时间）也能读
    PinyinEngine g;
    g.load(argv[1], argv[2]);
    std::string old;
    for (size_t p = 0; p < saved.size();) {
        size_t nl = saved.find('\n', p);
        std::string line = saved.substr(p, nl - p);
        old += line.substr(0, line.rfind('\t')) + "\n";
        p = nl + 1;
    }
    g.setLearned(old);
    check("old format: shui -> 税务 or 水 first", first(g, "shui") == "水" || first(g, "shui") == "税务" ? "ok" : first(g, "shui"), "ok");
    // 清除
    f.setLearned("");
    check("cleared: shui back to default", first(f, "shui"), shui0);
    std::printf("%d failures\n", failures);
    return failures ? 1 : 0;
}
