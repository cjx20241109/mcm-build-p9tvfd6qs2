#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
XQ="$ROOT/xiaoqiu"
OUT="$ROOT/out_arm64e"
SDK="/tmp/iPhoneOS27.2.sdk"
OSS="/tmp/xq_oss"
MEM="$OSS/memrw"
OVL="$OSS/overlay"

echo "=== [1/5] toolchain ==="
clang --version | head -2
mkdir -p "$OUT/obj"

echo "=== [2/5] SDK ==="
if [ ! -f "$SDK/SDKSettings.plist" ]; then
  curl -fL --retry 3 "https://github.com/xybp888/iOS-SDKs/releases/download/iOS27.2-SDKs/iPhoneOS27.2.sdk.zip" -o /tmp/sdk.zip
  rm -rf /tmp/sdkroot
  unzip -q /tmp/sdk.zip -d /tmp/sdkroot
  SDK=$(find /tmp/sdkroot -maxdepth 4 -type d -name "iPhoneOS27.2.sdk" -not -path '*__MACOSX*' | head -1)
fi
echo "SDK=$SDK"
find "$SDK" -name '*.tbd' -exec sed -i 's/, arm64e\.x1-ios//g' {} +

echo "=== [3/5] open-source reference stacks (build deps only, not repackaged) ==="
if [ ! -d "$MEM/MemInspector" ]; then
  git clone --depth 1 https://github.com/ankitrawatgit/Terminus-External-Memory-RW-IOS.git "$MEM"
fi
if [ ! -d "$OVL/Overlay" ]; then
  git clone --depth 1 https://github.com/ankitrawatgit/Terminus-SpringBoard-Overlay.git "$OVL"
fi
# Ubuntu clang 拒绝文件作用域 ObjC 字面量初始化；nil 仅影响 Apple 开发者源认证
sed -i 's/NSArray \*hostsNeedingAuth = @\[.*\];/NSArray *hostsNeedingAuth = nil;/' "$MEM/terminus/third_party/libgrabkernel2/src/appledb.m"
ln -sf VM.h "$MEM/TaskRop/vm.h"

echo "=== [4/5] compile arm64e ==="
SRCS=(
  # 自有源码：ImGui 绘制与菜单、启动器
  "$XQ/main_arm64e.mm"
  "$XQ/src/ImGui/imgui.cpp"
  "$XQ/src/ImGui/imgui_draw.cpp"
  "$XQ/src/ImGui/imgui_tables.cpp"
  "$XQ/src/ImGui/imgui_widgets.cpp"
  "$XQ/src/ImGui/imgui_impl_metal.mm"
  # 开源内核会话 / RemoteCall / PAC / VMShmem / SpringBoard overlay（编译依赖）
  "$MEM/LogLine.c"
  "$MEM/LogTextView.m"
  "$MEM/kexploit/kernel_session.m"
  "$MEM/kexploit/krw.m"
  "$MEM/kexploit/ksafe.m"
  "$MEM/kexploit/kutils.m"
  "$MEM/kexploit/offsets.m"
  "$MEM/kexploit/persistence.m"
  "$MEM/kexploit/terminus_backend.m"
  "$MEM/kexploit/terminus_sbx.m"
  "$MEM/kexploit/vnode.m"
  "$MEM/terminus/sources/kaslr/kaslr_slide.c"
  "$MEM/terminus/sources/kaslr/kernel_layout.c"
  "$MEM/terminus/sources/kaslr/leak.c"
  "$MEM/terminus/sources/krw/duo_milestone.m"
  "$MEM/terminus/sources/krw/duo_worker_io.m"
  "$MEM/terminus/sources/krw/hwx_layout.m"
  "$MEM/terminus/sources/krw/krw.m"
  "$MEM/terminus/sources/krw/krw_ane_read.m"
  "$MEM/terminus/sources/krw/krw_ane_write.m"
  "$MEM/terminus/sources/krw/krw_api.m"
  "$MEM/terminus/sources/krw/krw_bulk.m"
  "$MEM/terminus/sources/krw/krw_private.m"
  "$MEM/terminus/sources/krw/krw_socket.m"
  "$MEM/terminus/sources/krw/krw_util.m"
  "$MEM/terminus/sources/krw/rc_layout.m"
  "$MEM/terminus/sources/krw/target.m"
  "$MEM/terminus/sources/krw/target_profile.m"
  "$MEM/terminus/sources/krw/transport.m"
  "$MEM/terminus/third_party/libgrabkernel2/src/appledb.m"
  "$MEM/terminus/third_party/libgrabkernel2/src/grabkernel.m"
  "$MEM/terminus/third_party/libgrabkernel2/src/utils.m"
  "$MEM/terminus/third_party/partial/src/partial.m"
  "$MEM/TaskRop/Exception.m"
  "$MEM/TaskRop/MigFilterBypassThread.m"
  "$MEM/TaskRop/PAC.m"
  "$MEM/TaskRop/RemoteCall.m"
  "$MEM/TaskRop/Thread.m"
  "$MEM/TaskRop/VM.m"
  "$MEM/MemInspector/CMIKeepAlive.m"
  "$MEM/MemInspector/CMIDylibEnumerator.m"
  "$MEM/MemInspector/CMITaskPort.m"
  "$MEM/MemInspector/CMIVMWrapper.m"
  "$OVL/Overlay/SBOOverlayController.m"
  "$OVL/Overlay/SBOResidentEngine.m"
)
OBJS=()
i=0
for s in "${SRCS[@]}"; do
  o="$OUT/obj/$(printf '%02d' $i)_$(basename "$s").o"
  echo "  cc $(basename "$s")"
  EXTRA=""
  case "$s" in *.mm|*.cpp) EXTRA="-std=c++17 -stdlib=libc++";; esac
  clang-22 -target arm64e-apple-ios17.0 -isysroot "$SDK" \
    -fobjc-arc -fobjc-runtime=ios-17.0 -O1 $EXTRA \
    -I "$XQ" -I "$XQ/src" -I "$XQ/src/ImGui" \
    -I "$MEM" -I "$MEM/kexploit" -I "$MEM/TaskRop" -I "$MEM/MemInspector" \
    -I "$MEM/terminus/sources/krw" -I "$MEM/terminus/sources/kaslr" \
    -I "$MEM/terminus/third_party/libgrabkernel2/include" \
    -I "$MEM/terminus/third_party/partial/include" \
    -I "$OVL/Overlay" \
    -c "$s" -o "$o"
  OBJS+=("$o")
  i=$((i+1))
done

echo "=== link XiaoQiu (arm64e) ==="
clang-22 -target arm64e-apple-ios17.0 -isysroot "$SDK" \
  -fuse-ld=lld -stdlib=libc++ -Wl,-undefined,dynamic_lookup -Wl,-platform_version,ios,17.0,27.2 \
  -L "$SDK/usr/lib" -F "$SDK/System/Library/Frameworks" \
  -framework Foundation -framework UIKit -framework Metal -framework MetalKit \
  -framework QuartzCore -framework IOKit -framework CoreGraphics -framework Security \
  -framework JavaScriptCore -framework AVFoundation \
  -lcompression -lz \
  "${OBJS[@]}" -o "$OUT/XiaoQiu"
file "$OUT/XiaoQiu"
ls -lh "$OUT/XiaoQiu"

echo "=== [5/5] pack IPA ==="
python3 "$XQ/pack_arm64e.py" "$ROOT" "$OUT/XiaoQiu" "$OSS" "$ROOT/小秋-iOS27-arm64e.ipa"
ls -lh "$ROOT/小秋-iOS27-arm64e.ipa"
