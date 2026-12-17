#!/bin/zsh
# 在 Mac 上交叉编译 Windows 版自由输入法（mingw-w64：brew install mingw-w64），打成安装包 zip
#   ./build.sh          编译 64 位和 32 位输入法 DLL 和后台程序 Typefly.exe（~/.dotnet/dotnet），放到 build/Typefly-Windows-<版本>/，再压成 zip
set -e
cd "${0:A:h}"
VERSION=0.9.12
export LC_ALL=en_US.UTF-8   # 没有 UTF-8 环境时 makensis 读不了中文脚本（Bad text encoding）
IFS=. read MAJ MIN PAT <<< "$VERSION"
ROOT=..
OUT=build
PKG=$OUT/Typefly-Windows-$VERSION
rm -rf $PKG
mkdir -p $OUT/obj $PKG/files/core

SRC=(engine/PinyinEngine.cpp engine/JapaneseEngine.cpp engine/WordLanguages.cpp engine/HantMap.cpp engine/EmojiWords.cpp core/ImeCore.cpp tsf/Globals.cpp tsf/Helper.cpp tsf/Dll.cpp tsf/Register.cpp tsf/TextService.cpp
     tsf/CandidateWindow.cpp tsf/LangBarButton.cpp)
FLAGS=(-std=c++17 -O2 -DTYPEFLY_VERSION=\"$VERSION\" -DUNICODE -D_UNICODE -DWINVER=0x0A00 -D_WIN32_WINNT=0x0A00 -Wall -Wno-unknown-pragmas -Wno-delete-non-virtual-dtor
       -shared -static -static-libgcc -static-libstdc++)   # 不加 -s：先带符号检查（tools/check_calls.py），再去符号
LIBS=(-lole32 -loleaut32 -luuid -luser32 -lgdi32 -ladvapi32 -lversion -lcomctl32)

# 两部分（0.5.3 起）：
#   外壳 TypeflyIME64/32.dll：注册给 Windows 的就是它，装在 C:\Program Files\Typefly，几乎不变
#   输入法 TypeflyCore64/32.dll 和词库：装在 C:\Program Files\Typefly\<版本>\，外壳载入；装了新版时外壳在开着的程序里直接换
build() {   # $1 = 工具链前缀，$2 = 位数，$3 = 额外参数
  local pre=$1 bits=$2
  $pre-windres -DVER_MAJOR=$MAJ -DVER_MINOR=$MIN -DVER_PATCH=$PAT -DVER_STRING=\\\"$VERSION\\\" \
    tsf/Typefly.rc -O coff -o $OUT/obj/res-$pre.o
  $pre-g++ "${FLAGS[@]}" ${=3} "${SRC[@]}" $OUT/obj/res-$pre.o tsf/TypeflyCore.def "${LIBS[@]}" -o $PKG/files/core/TypeflyCore$bits.dll
  $pre-g++ "${FLAGS[@]}" ${=3} loader/Loader.cpp $OUT/obj/res-$pre.o tsf/Typefly.def -lole32 -loleaut32 -luuid -luser32 -ladvapi32 -o $PKG/files/TypeflyIME$bits.dll
  # DLL 里不能有跳到 DLL 外面的直接调用（见 tools/check_calls.py；0.6.5 因此让 Claude、终端闪退）
  for dll in $PKG/files/core/TypeflyCore$bits.dll $PKG/files/TypeflyIME$bits.dll; do
    python3 tools/check_calls.py $pre-objdump $dll
    $pre-strip $dll
  done
}
build x86_64-w64-mingw32 64 ""
build i686-w64-mingw32 32 "-Wl,--kill-at"

# 后台程序：界面文字表 → 发布成一个独立 exe
python3 tools/make_strings.py --strict
DOTNET=${DOTNET:-$HOME/.dotnet/dotnet}
$DOTNET publish helper/Typefly.csproj -c Release -nologo -v q -p:Version=$VERSION -o $OUT/obj/helper
cp $OUT/obj/helper/Typefly.exe $PKG/files/
# 0.9.0 按住说话的本机识别（tools/build_asr.sh 编好的 whisper.cpp）：AVX2 一份、老 CPU 一份；模型不放进安装包（设置里下载）
cp asr/bin/typefly_asr.dll asr/bin/typefly_asr_sse.dll $PKG/files/
cp asr/bin/WHISPER_LICENSE.txt $PKG/files/core/

cp $ROOT/KeyboardUI/Resources/pinyin_dict.txt $ROOT/KeyboardUI/Resources/pinyin_bigram.txt \
   $ROOT/KeyboardUI/Resources/PINYIN_DICT_LICENSE.txt $ROOT/KeyboardUI/Resources/ja_dict.txt $ROOT/KeyboardUI/Resources/ja_conn.bin $ROOT/KeyboardUI/Resources/JA_DICT_LICENSE.txt $PKG/files/core/
# 繁体词表：用 Mac 的 ICU（和 iPhone 键盘一样的转换）从拼音词库生成
cp $ROOT/KeyboardUI/Resources/ja_phrases.txt $PKG/files/core/
# 俄 韩 越 泰 西 法 德 葡 英的常用词表（和 iPhone、Mac 共用）和它们的许可
cp $ROOT/KeyboardUI/Resources/words_{ru,ko,vi,th,es,fr,de,pt,en}.txt $ROOT/KeyboardUI/Resources/WORDS_LICENSE.txt $PKG/files/core/
swift tools/make_hant.swift $ROOT/KeyboardUI/Resources/pinyin_dict.txt $PKG/files/core/hant_map.txt
cp installer/install.ps1 installer/uninstall.ps1 $PKG/files/
perl -pi -e "s/\@VERSION\@/$VERSION/g" $PKG/files/install.ps1   # 装好后显示版本号
cp installer/安装.cmd installer/卸载.cmd installer/使用说明.txt $PKG/
mkdir -p $PKG/诊断
cp installer/诊断-开.cmd installer/诊断-关.cmd $PKG/诊断/
# Windows 的记事本和 cmd 需要 CRLF 换行
for f in $PKG/安装.cmd $PKG/卸载.cmd $PKG/诊断/*.cmd $PKG/使用说明.txt $PKG/files/install.ps1 $PKG/files/uninstall.ps1; do
  perl -pi -e 's/\r?\n/\r\n/' "$f"
done
for f in $PKG/files/install.ps1 $PKG/files/uninstall.ps1 $PKG/使用说明.txt; do
  # 只能有一个 BOM：源文件自己带着时先去掉再加。到 0.9.11 为止 install.ps1 有两个，PowerShell 就不认 param，
  # 安装程序传的 -Installer 丢了，装完在看不见的窗口里等人按回车
  perl -0777 -pi -e 's/^(?:\xEF\xBB\xBF)+//' "$f"
  printf '\xEF\xBB\xBF' | cat - "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  [[ "$(head -c 6 "$f" | xxd -p)" != efbbbfefbbbf* ]] || { echo "两个 BOM：$f"; exit 1; }
done
# 用 Python 打 zip：中文文件名带 UTF-8 标记，Windows 解压不会乱码
python3 - $OUT Typefly-Windows-$VERSION <<'PY'
import os, sys, zipfile
out, name = sys.argv[1:3]
with zipfile.ZipFile(os.path.join(out, name + ".zip"), "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(os.path.join(out, name)):
        for f in sorted(files):
            full = os.path.join(root, f)
            z.write(full, os.path.relpath(full, out))
PY
echo "built $OUT/Typefly-Windows-$VERSION.zip"
# 0.9.11（用户 12-16：「封装成安装包，避免被强行修改」）：发给别人的是一个安装程序 exe（installer/Typefly.nsi，brew install makensis）
SETUP=$OUT/Typefly-Windows-$VERSION-Setup.exe
makensis -V2 -DVERSION=$VERSION "-DPKG=$PWD/$PKG" "-DOUTFILE=$PWD/$SETUP" "-DICON=$PWD/helper/Typefly.ico" installer/Typefly.nsi
(cd $OUT && shasum -a 256 Typefly-Windows-$VERSION-Setup.exe > Typefly-Windows-$VERSION-Setup.exe.sha256)
echo "built $SETUP"
