#!/usr/bin/env python3
"""生成 engine/UnicodeTables.inc：新输入语言（俄 越 西 法 德）要用的大小写、拆音标、合音标表。
C++ 里没有 Foundation 的 lowercased / decomposedStringWithCanonicalMapping，只做这几种文字用得到的范围。"""
import os, unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ranges = [(0x41, 0x5A), (0x61, 0x7A), (0xC0, 0x24F), (0x370, 0x3FF), (0x400, 0x4FF), (0x1E00, 0x1EFF)]
cps = [c for a, b in ranges for c in range(a, b + 1)]
lower, upper, decomp = [], [], []
for c in cps:
    ch = chr(c)
    l, u = ch.lower(), ch.upper()
    if len(l) == 1 and l != ch: lower.append((c, ord(l)))
    if len(u) == 1 and u != ch: upper.append((c, ord(u)))
    d = unicodedata.normalize("NFD", ch)
    if d != ch: decomp.append((c, [ord(x) for x in d]))
# 合成：字母 + 一个附加符号 → 一个字（越南文 Telex 用）
compose = []
for c, d in decomp:
    if len(d) == 2: compose.append((d[0], d[1], c))
    # 叠了两个符号的（ệ = e + ̂ + ̣）：先合成前两个，再加第三个
    if len(d) == 3:
        for a, b in ((d[1], d[2]), (d[2], d[1])):   # ệ = ê + ̣ 也 = ẹ + ̂
            mid = unicodedata.normalize("NFC", chr(d[0]) + chr(a))
            if len(mid) == 1: compose.append((ord(mid), b, c))
out = ["// tools/make_unicode_tables.py 生成，不要手改", "#pragma once", "namespace typefly { namespace uni {"]
def pairs(name, rows):
    out.append(f"static const char32_t {name}[][2] = {{")
    out.append(",".join(f"{{0x{a:X},0x{b:X}}}" for a, b in sorted(rows)))
    out.append("};")
pairs("kLower", lower)
pairs("kUpper", upper)
out.append("static const char32_t kDecomp[][4] = {")
out.append(",".join("{0x%X,%s}" % (c, ",".join("0x%X" % x for x in (d + [0, 0, 0])[:3])) for c, d in sorted(decomp)))
out.append("};")
out.append("static const char32_t kCompose[][3] = {")
out.append(",".join("{0x%X,0x%X,0x%X}" % t for t in sorted(set(compose))))
out.append("};")
out.append("}}")
open(os.path.join(ROOT, "engine", "UnicodeTables.inc"), "w", encoding="utf-8").write("\n".join(out) + "\n")
print(len(lower), len(upper), len(decomp), len(compose))
