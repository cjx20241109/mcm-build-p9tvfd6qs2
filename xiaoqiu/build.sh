#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TERM="$ROOT/terminus"
XQ="$ROOT/xiaoqiu"
OUT="$ROOT/out"

echo "=== Xcode / SDK ==="
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"

mkdir -p "$OUT/Payload/XiaoQiu.app"

echo "=== Compile XiaoQiu (arm64e, iOS 27) ==="
xcrun -sdk iphoneos clang -arch arm64e -fobjc-arc -O2 -std=c++17 -stdlib=libc++ \
  -isysroot "$SDK" -miphoneos-version-min=27.0 \
  -I "$XQ/src" -I "$XQ/src/ImGui" \
  -I "$TERM/sources/krw" -I "$TERM/sources/kaslr" \
  -I "$TERM/third_party/libgrabkernel2/include" \
  -DNO_TROLL=1 \
  "$XQ/main.mm" \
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
  -o "$OUT/Payload/XiaoQiu.app/XiaoQiu"

echo "=== Bundle resources ==="
cp "$XQ/Info.plist" "$OUT/Payload/XiaoQiu.app/Info.plist"
cp "$XQ/AppIcon60x60@2x.png" "$OUT/Payload/XiaoQiu.app/AppIcon60x60@2x.png"
cp "$XQ/AppIcon76x76@2x~ipad.png" "$OUT/Payload/XiaoQiu.app/AppIcon76x76@2x~ipad.png"
cp "$TERM"/resources/*.hwx "$OUT/Payload/XiaoQiu.app/"
echo 'APPL????' > "$OUT/Payload/XiaoQiu.app/PkgInfo"

echo "=== Ad-hoc sign ==="
if command -v ldid >/dev/null 2>&1; then
  ldid -S "$OUT/Payload/XiaoQiu.app/XiaoQiu"
else
  codesign -f -s - --entitlements /dev/null "$OUT/Payload/XiaoQiu.app/XiaoQiu" || true
fi

echo "=== Package IPA ==="
cd "$OUT"
zip -qry "$ROOT/小秋-iOS27.ipa" Payload
ls -lh "$ROOT/小秋-iOS27.ipa"
