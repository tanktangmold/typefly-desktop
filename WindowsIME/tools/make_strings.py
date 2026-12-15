#!/usr/bin/env python3
"""生成 helper/strings.json：后台程序界面文字的四种语言表。
源文是 C# 里 L.T("…") / L.F("…") 的简体中文；译文先从 Mac 版的 Localizable.xcstrings 找（只读），
找不到的用 tools/strings_windows.json（Windows 自己的补充表）。两边都没有的列出来。"""
import itertools, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REPO = os.path.dirname(ROOT)
LANGS = ["zh-Hant", "en", "ja"]

def sources():
    out = set()
    pat = re.compile(r'L\.[TF]\(\s*"((?:[^"\\]|\\.)*)"')
    for d, _, files in os.walk(os.path.join(ROOT, "helper")):
        if "/bin" in d or "/obj" in d:
            continue
        for f in files:
            if f.endswith(".cs"):
                for m in pat.finditer(open(os.path.join(d, f), encoding="utf-8").read()):
                    out.add(json.loads('"' + m.group(1) + '"'))
    return out

def mac_table():
    table = {}
    for rel in ["Shared/Localizable.xcstrings", "MacIME/Localizable.xcstrings", "App/Localizable.xcstrings", "KeyboardUI/Localizable.xcstrings"]:
        p = os.path.join(REPO, rel)
        if not os.path.exists(p):
            continue
        for key, v in json.load(open(p, encoding="utf-8"))["strings"].items():
            locs = v.get("localizations", {})
            row = {}
            for lang in LANGS:
                unit = locs.get(lang, {}).get("stringUnit")
                if unit and unit.get("value"):
                    row[lang] = unit["value"]
            if row:
                table.setdefault(key, row)
    return table

FMT = re.compile(r"%(\d+\$)?(@|lld|ld|d|f|\.\d+f)")

def to_net(s):
    """%@ %lld %1$@ → {0} {1}"""
    i = itertools.count()
    def rep(m):
        return "{%d}" % (int(m.group(1)[:-1]) - 1 if m.group(1) else next(i))
    s = s.replace("{", "{{").replace("}", "}}")
    return FMT.sub(rep, s)

def candidates(zh):
    n = len(re.findall(r"\{\d+\}", zh))
    if n == 0:
        yield zh
        return
    for combo in itertools.product(["%@", "%lld"], repeat=n):
        it = iter(combo)
        yield re.sub(r"\{\d+\}", lambda m: next(it), zh)

def main():
    mac = mac_table()
    extra_path = os.path.join(ROOT, "tools", "strings_windows.json")
    extra = json.load(open(extra_path, encoding="utf-8")) if os.path.exists(extra_path) else {}
    out, missing = {}, []
    for zh in sorted(sources()):
        row = extra.get(zh)
        if row is None:
            for c in candidates(zh):
                if c in mac:
                    row = {k: to_net(v) for k, v in mac[c].items()}
                    break
        if row and all(row.get(l) for l in LANGS):
            out[zh] = row
        else:
            missing.append(zh)
    json.dump(out, open(os.path.join(ROOT, "helper", "strings.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1, sort_keys=True)
    print(f"strings.json: {len(out)} 条", file=sys.stderr)
    if missing:
        print("缺译文：", file=sys.stderr)
        for m in missing:
            print("  " + json.dumps(m, ensure_ascii=False), file=sys.stderr)
        sys.exit(1 if "--strict" in sys.argv else 0)

main()
