#!/bin/zsh
# 在 Mac 上把 C++ 拼音引擎和 Swift 版（KeyboardUI/PinyinEngine.swift，只读）跑同一份输入，逐行对比
set -e
cd "${0:A:h}"
ROOT=../..
OUT=${TMPDIR:-/tmp}/typefly-engine-test
mkdir -p $OUT
DICT=$ROOT/KeyboardUI/Resources/pinyin_dict.txt
BIGRAM=$ROOT/KeyboardUI/Resources/pinyin_bigram.txt
clang++ -std=c++17 -O2 -Wall -Wextra -o $OUT/engine_test engine_test.cpp ../engine/PinyinEngine.cpp
swiftc -O -o $OUT/swift_engine swift/stub.swift swift/main.swift $ROOT/KeyboardUI/PinyinEngine.swift
$OUT/swift_engine $DICT $BIGRAM ${1:-inputs.txt} > $OUT/swift.txt
$OUT/engine_test $DICT $BIGRAM ${1:-inputs.txt} > $OUT/cpp.txt
if diff -u $OUT/swift.txt $OUT/cpp.txt > $OUT/diff.txt; then
  echo "same: $(grep -c '^==' $OUT/cpp.txt) inputs"
else
  echo "DIFFERENT (see $OUT/diff.txt)"; head -60 $OUT/diff.txt; exit 1
fi
