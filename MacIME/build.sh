#!/bin/zsh
# 编译 Mac 版自由输入法（InputMethodKit），装到 ~/Library/Input Methods
# 拼音引擎、翻译直接用 iPhone 版的源文件（KeyboardUI / Shared），不复制
set -e
cd "${0:A:h}"
ROOT=..
OUT=build
APP=$OUT/Typefly.app
# 版本号在 VERSION 文件里。每次 --install 最后一位加一（装好才写回），
# 用户装好后在输入法菜单最下面、设置面板标题旁核对
# --release：发给别人的版本（release.sh 调用）：也加一位版本号，开 hardened runtime，输入法放进设置 App 里当安装包，不装到这台 Mac
VERSION=$(<VERSION)
if [[ "$1" == "--install" || "$1" == "--release" ]]; then
  v=(${(s:.:)VERSION})
  VERSION="${v[1]}.${v[2]}.$((v[3] + 1))"
fi
v=(${(s:.:)VERSION})
BUILD_NUMBER=$(( v[1] * 10000 + v[2] * 100 + v[3] ))
mkdir -p $OUT
# 先编「UIKit」兼容层（表情包代码用），再编输入法
mkdir -p $OUT/shim
swiftc -O -swift-version 5 -target arm64-apple-macos26.4 -parse-as-library -module-name UIKit \
  -emit-module -emit-module-path $OUT/shim/UIKit.swiftmodule -emit-library -static -o $OUT/libUIKit.a UIKitShim/UIKit.swift
SRC=(
  Sources/*.swift
  $ROOT/KeyboardUI/PinyinEngine.swift $ROOT/KeyboardUI/EmojiWords.swift
  $ROOT/KeyboardUI/JapaneseEngine.swift
  $ROOT/KeyboardUI/Hant.swift
  $ROOT/KeyboardUI/WordMemory.swift
  $ROOT/KeyboardUI/WordLanguages.swift
  $ROOT/KeyboardUI/EnglishWords.swift
  $ROOT/KeyboardUI/Hangul.swift
  $ROOT/Shared/Settings.swift   # 免费、试用、购买：电脑版用自己的 Sources/DesktopAccess.swift，不用手机版的 Shared/Access.swift
  $ROOT/Shared/AppleTranslation.swift
  $ROOT/Shared/Keychain.swift
  $ROOT/Shared/ChatGPT.swift
  $ROOT/Shared/Translator.swift
  $ROOT/Shared/WritingStyle.swift
  $ROOT/Shared/Stickers.swift
  $ROOT/Shared/SVGDrawing.swift
  $ROOT/Shared/MyPhotos.swift
  $ROOT/Shared/Credits.swift
)
swiftc -O -swift-version 5 -target arm64-apple-macos26.4 -module-name Typefly \
  -I $OUT/shim -L $OUT -lUIKit \
  -framework InputMethodKit -framework AppKit \
  "${SRC[@]}" -o $OUT/Typefly
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp $OUT/Typefly $APP/Contents/MacOS/
cp Info.plist $APP/Contents/
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD_NUMBER" $APP/Contents/Info.plist
cp $ROOT/KeyboardUI/Resources/pinyin_dict.txt $ROOT/KeyboardUI/Resources/pinyin_bigram.txt $ROOT/KeyboardUI/Resources/PINYIN_DICT_LICENSE.txt $APP/Contents/Resources/
# 日文输入的词库（Mozc + SudachiDict）和常用说法（ja_phrases.txt），和 iPhone、Windows 同一份
cp $ROOT/KeyboardUI/Resources/ja_dict.txt $ROOT/KeyboardUI/Resources/ja_conn.bin $ROOT/KeyboardUI/Resources/JA_DICT_LICENSE.txt $ROOT/KeyboardUI/Resources/ja_phrases.txt $APP/Contents/Resources/
# 俄 韩 越 泰 西 法 德葡的常用词表（和 iPhone 同一份，tools/make_word_lists.swift 生成），英文的 words_en.txt（EnglishWords）
cp $ROOT/KeyboardUI/Resources/words_*.txt $ROOT/KeyboardUI/Resources/WORDS_LICENSE.txt $APP/Contents/Resources/
cp -R Resources/ $APP/Contents/Resources/
# 界面文字：和 iPhone 共用 Shared/Localizable.xcstrings，Mac 才有的放在 MacIME/Localizable.xcstrings（同一个 key 以 Mac 的为准），
# 合并后编成各语言的 Localizable.strings。新加文字：代码里用 String(localized:) 或 SwiftUI 的 Text("…")，再把译文加进 Mac 的表
mkdir -p $OUT/l10n
python3 - $ROOT/Shared/Localizable.xcstrings Localizable.xcstrings $OUT/l10n/Localizable.xcstrings <<'PY'
import json, sys
shared, mac = (json.load(open(p, encoding="utf-8")) for p in sys.argv[1:3])
shared["strings"].update(mac["strings"])
json.dump(shared, open(sys.argv[3], "w", encoding="utf-8"), ensure_ascii=False)
PY
xcrun xcstringstool compile $OUT/l10n/Localizable.xcstrings --output-directory $APP/Contents/Resources >/dev/null
# App 图标：和 iPhone 版同一个 Icon Composer 文件（App/AppIcon.icon），图标改了才重新编译
if [[ ! -f $OUT/icon/Assets.car || -n "$(find $ROOT/App/AppIcon.icon -newer $OUT/icon/Assets.car)" ]]; then
  mkdir -p $OUT/icon
  xcrun actool $ROOT/App/AppIcon.icon --compile $OUT/icon --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist $OUT/icon/partial.plist >/dev/null
fi
cp $OUT/icon/Assets.car $OUT/icon/AppIcon.icns $APP/Contents/Resources/
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
# 1.0.90：屏幕录制、辅助功能这些权限跟着「签名要求」走。开发签名默认只认这一张证书，和 Developer ID 的正式版互不相认，
# 换装后系统设置里开关还开着、实际不给权限。这里改成认「同一个团队」，开发版拿到的权限换成正式版也有效
REQ=()
if [[ -n "$ID" ]]; then
  OU=$(security find-certificate -c "$ID" -p | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/{print $2; exit}')
  [[ -n "$OU" ]] && REQ=(-r "=designated => identifier \"com.tank.inputmethod.Typefly\" and anchor apple generic and certificate leaf[subject.OU] = \"$OU\"")
fi
if [[ "$1" == "--release" ]]; then
  # 发布：release.sh 再用 Developer ID 重签、公证；这里先带上 hardened runtime 和权限（麦克风）
  codesign --force --sign "$ID" --options runtime --entitlements Typefly.entitlements --timestamp=none $APP
else
  codesign --force --sign "${ID:--}" "${REQ[@]}" --timestamp=none $APP
fi
echo "built $APP ($VERSION)"
# 「自由输入法 Typefly 设置」：带图标的小 App，放 ~/Applications，启动台、Spotlight 找得到；点开叫输入法打开设置（SettingsApp/main.swift）
SAPP=$OUT/"Typefly Keyboard Settings.app"
rm -rf "$SAPP"
mkdir -p "$SAPP/Contents/MacOS" "$SAPP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos26.4 -framework AppKit -framework Carbon SettingsApp/main.swift -o "$SAPP/Contents/MacOS/TypeflySettings"
cp SettingsApp/Info.plist "$SAPP/Contents/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $BUILD_NUMBER" "$SAPP/Contents/Info.plist"
cp -R SettingsApp/Resources/ "$SAPP/Contents/Resources/"
cp $OUT/icon/Assets.car $OUT/icon/AppIcon.icns "$SAPP/Contents/Resources/"
if [[ "$1" == "--release" ]]; then
  # 安装包：设置 App 里带着输入法，点开时装进 ~/Library/Input Methods（SettingsApp/main.swift）
  mkdir -p "$SAPP/Contents/Library/InputMethods"
  ditto $APP "$SAPP/Contents/Library/InputMethods/Typefly.app"
  codesign --force --sign "$ID" --options runtime --timestamp=none "$SAPP"
  echo $VERSION > VERSION
  echo "release build $VERSION（还没公证：用 release.sh）"
else
  codesign --force --sign "${ID:--}" --timestamp=none "$SAPP"
fi
if [[ "$1" == "--install" ]]; then
  DEST="$HOME/Library/Input Methods/Typefly.app"
  pkill -x Typefly 2>/dev/null || true
  rm -rf "$DEST"
  ditto $APP "$DEST"
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Typefly Keyboard Settings.app"
  ditto "$SAPP" "$HOME/Applications/Typefly Keyboard Settings.app"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$HOME/Applications/Typefly Keyboard Settings.app" 2>/dev/null || true
  echo $VERSION > VERSION
  echo "installed $DEST — 版本 $VERSION（输入法菜单最下面、设置面板标题旁应显示这个号）"
fi
# 只留装好的那份登记在系统里：build、release 里的副本注销掉。副本多了，系统设置的权限列表里会出现好几个名字差不多的，开错一个就不生效（12-18）
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
find "$PWD/$OUT" "$PWD/release" -name "Typefly*.app" -prune 2>/dev/null | while read -r a; do $LSREG -u "$a" >/dev/null 2>&1 || true; done
