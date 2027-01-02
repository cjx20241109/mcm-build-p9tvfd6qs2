#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XQ="$ROOT/xiaoqiu"
TERM="$ROOT/terminus"
OUT="$ROOT/out"
SDK="/tmp/iPhoneOS27.2.sdk"

echo "=== [1/5] toolchain ==="
clang --version | head -2
python3 -c "import lief; print('LIEF', lief.__version__)"
mkdir -p "$OUT"

echo "=== [2/5] iOS 27.2 SDK ==="
if [ ! -d "$SDK/System/Library/Frameworks" ]; then
  curl -fL --retry 3 "https://github.com/xybp888/iOS-SDKs/releases/download/iOS27.2-SDKs/iPhoneOS27.2.sdk.zip" -o /tmp/sdk.zip
  rm -rf /tmp/sdkroot
  unzip -q /tmp/sdk.zip -d /tmp/sdkroot
  SDK=$(find /tmp/sdkroot -maxdepth 4 -type d -name "iPhoneOS27.2.sdk" | head -1)
fi
echo "SDK=$SDK"
echo "tbd count: $(find "$SDK" -name '*.tbd' | wc -l)"
echo "UIKit: $(find "$SDK/System/Library/Frameworks/UIKit.framework" -maxdepth 1 -type f | head -5)"

echo "=== [3/5] Terminus sources ==="
if [ ! -d "$TERM/sources/krw" ]; then
  git clone --depth 1 https://github.com/Revealer-team/Terminus.git "$TERM"
fi

echo "=== [4/5] compile libXiaoQiu.dylib ==="
SRCS=(
  "$XQ/dylib_entry.mm"
  "$XQ/src/ImGui/imgui.cpp"
  "$XQ/src/ImGui/imgui_draw.cpp"
  "$XQ/src/ImGui/imgui_tables.cpp"
  "$XQ/src/ImGui/imgui_widgets.cpp"
  "$XQ/src/ImGui/imgui_demo.cpp"
  "$XQ/src/ImGui/imgui_impl_metal.mm"
  "$XQ/src/HUDRootViewController.mm"
  "$XQ/src/HideImGui.m"
  "$TERM/sources/kaslr/kaslr_slide.c"
  "$TERM/sources/kaslr/leak.c"
  "$TERM/sources/kaslr/offsets.c"
  "$TERM/sources/krw/krw.m"
  "$TERM/sources/krw/krw_ane_write.m"
  "$TERM/sources/krw/krw_api.m"
  "$TERM/sources/krw/krw_bulk.m"
  "$TERM/sources/krw/krw_socket.m"
  "$TERM/sources/krw/krw_util.m"
  "$TERM/sources/krw/target.m"
  "$TERM/sources/krw/transport.m"
  "$TERM/third_party/libgrabkernel2/src/grabkernel.m"
)
OBJS=()
mkdir -p "$OUT/obj"
i=0
for s in "${SRCS[@]}"; do
  o="$OUT/obj/$(printf '%02d' $i)_$(basename "$s").o"
  echo "  cc $(basename "$s")"
  CXXFLAGS=""
  case "$s" in *.mm|*.cpp) CXXFLAGS="-std=c++17 -stdlib=libc++";; esac
  clang -target arm64e-apple-ios17.0 -isysroot "$SDK" \
    -fobjc-arc -fobjc-runtime=ios-17.0 -O2 $CXXFLAGS \
    -DNO_TROLL=1 \
    -I "$XQ" -I "$XQ/src" -I "$XQ/src/ImGui" \
    -I "$TERM/sources/krw" -I "$TERM/sources/kaslr" \
    -I "$TERM/third_party/libgrabkernel2/include" \
    -c "$s" -o "$o"
  OBJS+=("$o")
  i=$((i+1))
done

echo "=== link dylib ==="
clang -target arm64e-apple-ios17.0 -isysroot "$SDK" \
  -fuse-ld=lld -dynamiclib -Wl,-install_name,@executable_path/Frameworks/libXiaoQiu.dylib \
  -L "$SDK/usr/lib" -F "$SDK/System/Library/Frameworks" \
  -framework Foundation -framework UIKit -framework Metal -framework MetalKit \
  -framework QuartzCore -framework IOKit -framework CoreGraphics -framework Security \
  -lcompression -lz \
  "${OBJS[@]}" -o "$OUT/libXiaoQiu.dylib"
file "$OUT/libXiaoQiu.dylib"
ls -lh "$OUT/libXiaoQiu.dylib"

echo "=== [5/5] pack IPA ==="
python3 "$XQ/pack_ipa.py" "$ROOT" "$OUT/libXiaoQiu.dylib" "$ROOT/小秋-iOS27.ipa"
ls -lh "$ROOT/小秋-iOS27.ipa"
