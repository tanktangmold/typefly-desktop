#!/bin/zsh
# 发给别人的 Mac 安装包（用户 12-16：「封装成安装包，避免被强行修改」）
#   ./release.sh   → release/Typefly-Mac-<版本>.dmg 和 .sha256
# 1. build.sh --release：版本号加一，设置 App 里带上输入法（点开就安装），都开 hardened runtime
# 2. 用这台 Mac 上登录的 Xcode 账号（团队 XQQX5HZGFX）：Developer ID 签名（云端证书）→ 交给苹果公证 → 订上公证票据
# 3. 检查签名、公证、Gatekeeper，打成 dmg，算 SHA-256
# 不用在钥匙串里装 Developer ID 证书，也不用输密码；Xcode 没登录时第 2 步会失败。
set -e
cd "${0:A:h}"
TEAM=XQQX5HZGFX
./build.sh --release
VERSION=$(<VERSION)
APPNAME="Typefly Keyboard Settings.app"
OUT=release/$VERSION
rm -rf $OUT
mkdir -p $OUT/Typefly.xcarchive/Products/Applications
ditto "build/$APPNAME" "$OUT/Typefly.xcarchive/Products/Applications/$APPNAME"
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $2; exit}')
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "build/$APPNAME/Contents/Info.plist")
cat > $OUT/Typefly.xcarchive/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>ApplicationProperties</key><dict>
<key>ApplicationPath</key><string>Applications/$APPNAME</string>
<key>Architectures</key><array><string>arm64</string></array>
<key>CFBundleIdentifier</key><string>com.tank.TypeflyKeyboardSettings</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>SigningIdentity</key><string>$ID</string>
<key>Team</key><string>$TEAM</string>
</dict>
<key>ArchiveVersion</key><integer>2</integer>
<key>CreationDate</key><date>$(date -u +%Y-%m-%dT%H:%M:%SZ)</date>
<key>Name</key><string>Typefly-Mac-$VERSION</string>
<key>SchemeName</key><string>Typefly</string>
</dict></plist>
EOF
cat > $OUT/export.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>destination</key><string>upload</string>
<key>signingStyle</key><string>automatic</string>
<key>teamID</key><string>$TEAM</string>
</dict></plist>
EOF
echo "== Developer ID 签名、交给苹果公证"
xcodebuild -exportArchive -archivePath $OUT/Typefly.xcarchive -exportPath $OUT/upload -exportOptionsPlist $OUT/export.plist \
  -allowProvisioningUpdates 2>&1 | grep -E "error|Uploaded|EXPORT" || true
echo "== 等公证（一般 1～5 分钟）"
for i in {1..40}; do
  if xcodebuild -exportNotarizedApp -archivePath $OUT/Typefly.xcarchive -exportPath $OUT/notarized >$OUT/notarize.log 2>&1; then break; fi
  # 还在处理：接着等；别的错（公证没过、账号问题）：停下
  if ! grep -q "is processing and not ready" $OUT/notarize.log; then cat $OUT/notarize.log; exit 1; fi
  sleep 20
done
APP="$OUT/notarized/$APPNAME"
[[ -d "$APP" ]] || { echo "公证没完成"; cat $OUT/notarize.log; exit 1; }
echo "== 检查"
IME="$APP/Contents/Library/InputMethods/Typefly.app"
codesign --verify --deep --strict "$APP"
for a in "$APP" "$IME"; do
  codesign -dv --verbose=2 "$a" 2>&1 | grep -q "Authority=Developer ID Application" || { echo "不是 Developer ID：$a"; exit 1; }
  codesign -dv "$a" 2>&1 | grep -q "runtime" || { echo "没开 hardened runtime：$a"; exit 1; }
done
codesign -d --entitlements - "$IME" 2>/dev/null | grep -q "audio-input" || { echo "输入法少了麦克风权限"; exit 1; }
xcrun stapler validate "$APP"
spctl -a -vv -t exec "$APP" 2>&1 | grep -E "accepted|source="
echo "== 打成 dmg"
STAGE=$OUT/dmg
mkdir -p $STAGE
ditto "$APP" "$STAGE/$APPNAME"
DMG=release/Typefly-Mac-$VERSION.dmg
rm -f $DMG
hdiutil create -volname "Typefly $VERSION" -srcfolder $STAGE -fs HFS+ -format UDZO -ov $DMG >/dev/null
(cd release && shasum -a 256 Typefly-Mac-$VERSION.dmg > Typefly-Mac-$VERSION.dmg.sha256)
cat release/Typefly-Mac-$VERSION.dmg.sha256
find "$PWD/release" -name "Typefly*.app" -prune | while read -r a; do /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$a" >/dev/null 2>&1 || true; done   # 见 build.sh 最后
echo "done $DMG"
