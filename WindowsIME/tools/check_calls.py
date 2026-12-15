#!/usr/bin/env python3
"""检查还没去掉符号的 DLL：不能有跳到 DLL 外面的直接调用。

这种调用是没链接进来的弱符号。比如接口放在匿名命名空间里时，GCC 把虚函数调用换成 __cxa_pure_virtual，
静态链接时它是空的，一执行就跳到无效地址，闪退的是用输入法的那个程序（0.6.5 让 Claude、终端闪退）。

libstdc++ 的事务内存克隆（transaction clone for …、_txnal_*）也调用没链接的弱符号 _ITM_*，
但只有用 GCC 事务内存时才会执行，我们不用，所以不算。

用法：check_calls.py <objdump> <dll>（DLL 要带符号，build.sh 检查完才去符号）
"""
import re
import subprocess
import sys

objdump, dll = sys.argv[1:3]
head = subprocess.run([objdump, "-p", dll], capture_output=True, text=True, check=True).stdout
base = int(re.search(r"ImageBase\s+([0-9a-f]+)", head).group(1), 16)
size = int(re.search(r"SizeOfImage\s+([0-9a-f]+)", head).group(1), 16)
dis = subprocess.run([objdump, "-d", "-C", dll], capture_output=True, text=True, check=True).stdout

IGNORED = ("transaction clone for ", "_txnal_")
bad, ignored, func, code = [], 0, "?", False
for line in dis.splitlines():
    m = re.match(r"^Disassembly of section (\S+):", line)
    if m:   # 只看代码段（.gcc_except_table 之类也会被反汇编，里面是数据）
        code = m.group(1).startswith(".text")
        continue
    if not code:
        continue
    m = re.match(r"^[0-9a-f]+ <(.*)>:$", line)
    if m:
        func = m.group(1)
        continue
    if func.startswith(".gcc_except_table"):   # 32 位把异常表（数据）合并进了 .text
        continue
    m = re.search(r"\scall\s+(?:0x)?([0-9a-f]+)\b", line)
    if not m or "*" in line.split("call", 1)[1][:4]:
        continue
    target = int(m.group(1), 16)
    if base <= target < base + size:
        continue
    if func.startswith(IGNORED):
        ignored += 1
        continue
    bad.append(f"{func}: {line.strip()}")

if bad:
    print(f"error: {dll}: {len(bad)} call(s) outside the DLL (unlinked weak symbol, crashes the host app):")
    for b in bad[:10]:
        print("  " + b)
    sys.exit(1)
print(f"check_calls: {dll.split('/')[-1]} ok ({ignored} libstdc++ transactional-memory calls ignored)")
