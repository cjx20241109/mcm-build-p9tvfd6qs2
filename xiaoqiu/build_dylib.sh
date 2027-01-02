#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TERM="$ROOT/terminus"
XQ="$ROOT/xiaoqiu"
OUT="$ROOT/out"

echo "=== Xcode / SDK (dylib path) ==="
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

mkdir -p "$OUT"

echo "=== Compile libXiaoQiu.dylib ==="
xcrun -sdk iphoneos clang -arch arm64e -dynamiclib -fobjc-arc -O2 -std=c++17 -stdlib=libc++ \
  -isysroot "$SDK" -miphoneos-version-min=17.0 \
  -I "$XQ" -I "$XQ/src" -I "$XQ/src/ImGui" \
  -I "$TERM/sources/krw" -I "$TERM/sources/kaslr" \
  -I "$TERM/third_party/libgrabkernel2/include" \
  -DNO_TROLL=1 \
  "$XQ/dylib_entry.mm" \
  "$XQ/src/ImGui/imgui.cpp" "$XQ/src/ImGui/imgui_draw.cpp" \
  "$XQ/src/ImGui/imgui_tables.cpp" "$XQ/src/ImGui/imgui_widgets.cpp" \
  "$XQ/src/ImGui/imgui_demo.cpp" "$XQ/src/ImGui/imgui_impl_metal.mm" \
  "$XQ/src/HUDRootViewController.mm" "$XQ/src/HideImGui.m" \
  "$TERM/sources/kaslr/kaslr_slide.c" "$TERM/sources/kaslr/leak.c" "$TERM/sources/kaslr/offsets.c" \
  "$TERM/sources/krw/krw.m" "$TERM/sources/krw/krw_ane_write.m" \
  "$TERM/sources/krw/krw_api.m" "$TERM/sources/krw/krw_bulk.m" \
  "$TERM/sources/krw/krw_socket.m" "$TERM/sources/krw/krw_util.m" \
  "$TERM/sources/krw/target.m" "$TERM/sources/krw/transport.m" \
  "$TERM/third_party/libgrabkernel2/src/grabkernel.m" \
  -framework Foundation -framework UIKit -framework Metal -framework MetalKit \
  -framework QuartzCore -framework IOKit -framework CoreGraphics -framework Security \
  -lcompression -lz \
  -o "$OUT/libXiaoQiu.dylib"

echo "=== Prepare Terminus base IPA ==="
curl -fL "https://github.com/Revealer-team/Terminus/releases/download/main-latest/Terminus.ipa" -o "$ROOT/terminus.ipa"
rm -rf "$OUT/ipa"
mkdir -p "$OUT/ipa"
unzip -q "$ROOT/terminus.ipa" -d "$OUT/ipa"
APP="$OUT/ipa/Payload/Terminus.app"
NEWAPP="$OUT/ipa/Payload/XiaoQiu.app"
mv "$APP" "$NEWAPP"
mv "$NEWAPP/Terminus" "$NEWAPP/XiaoQiu"

python3 - "$NEWAPP/Info.plist" <<'PY'
import plistlib, sys
p = sys.argv[1]
d = plistlib.load(open(p, 'rb'))
d['CFBundleDisplayName'] = '小秋'
d['CFBundleName'] = '小秋'
d['CFBundleExecutable'] = 'XiaoQiu'
d['CFBundleIdentifier'] = 'com.xiaoqiu.nativeesp'
plistlib.dump(d, open(p, 'wb'), fmt=plistlib.FMT_BINARY)
PY
cp "$XQ/AppIcon60x60@2x.png" "$NEWAPP/AppIcon60x60@2x.png"
cp "$XQ/AppIcon76x76@2x~ipad.png" "$NEWAPP/AppIcon76x76@2x~ipad.png"
cp "$OUT/libXiaoQiu.dylib" "$NEWAPP/Frameworks/libXiaoQiu.dylib" 2>/dev/null || { mkdir -p "$NEWAPP/Frameworks"; cp "$OUT/libXiaoQiu.dylib" "$NEWAPP/Frameworks/libXiaoQiu.dylib"; }

git clone --depth 1 https://github.com/Tyilo/insert_dylib.git "$ROOT/insert_dylib"
xcodebuild -project "$ROOT/insert_dylib/insert_dylib.xcodeproj" -scheme insert_dylib \
  -configuration Release -derivedDataPath "$ROOT/idbuild" >/dev/null
IDB="$ROOT/idbuild/Build/Products/Release"
"$IDB/insert_dylib" --weak @executable_path/Frameworks/libXiaoQiu.dylib \
  "$NEWAPP/XiaoQiu" "$NEWAPP/XiaoQiu.patched"
mv "$NEWAPP/XiaoQiu.patched" "$NEWAPP/XiaoQiu"
chmod +x "$NEWAPP/XiaoQiu"
otool -L "$NEWAPP/XiaoQiu" | grep XiaoQiu

ldid -S "$OUT/libXiaoQiu.dylib" || codesign -f -s - "$OUT/libXiaoQiu.dylib" || true
ldid -S "$NEWAPP/XiaoQiu" || codesign -f -s - "$NEWAPP/XiaoQiu" || true

cd "$OUT/ipa"
zip -qry "$ROOT/小秋-iOS27.ipa" Payload
ls -lh "$ROOT/小秋-iOS27.ipa"
