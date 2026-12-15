#!/bin/zsh
# 每种语言的合格线在 Windows 引擎上跑（Mac 上编译运行，引擎代码和 Windows 版同一份）：tests/lang_check.sh [语言代码…] [-v]
set -e
cd "${0:A:h}"
ROOT=../..
OUT=${TMPDIR:-/tmp}/lang_check_win; mkdir -p $OUT
c++ -std=c++20 -O2 -I.. lang_check.cpp ../engine/*.cpp -o $OUT/lang_check
# 繁体词表和安装包里的一样，用 Mac 的 ICU 生成
[[ $OUT/hant_map.txt -nt $ROOT/KeyboardUI/Resources/pinyin_dict.txt && $OUT/hant_map.txt -nt ../tools/make_hant.swift ]] ||
  swift ../tools/make_hant.swift $ROOT/KeyboardUI/Resources/pinyin_dict.txt $OUT/hant_map.txt
$OUT/lang_check $ROOT/KeyboardUI/Resources $ROOT/tools/lang_checks $OUT/hant_map.txt "$@"
