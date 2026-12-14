#!/bin/sh
# build-native-app.sh — 编译原生 DSH App 可执行文件（arm64 / iPhoneOS16.5 SDK）。
#
# 两条编译路径：
#   1) macOS/Xcode：clang -arch arm64 + xcrun SDK（CI macos-15 走这条，可编 Swift）。
#   2) Linux 沙箱：clang --target=arm64-apple-ios + ld64.lld-18 + syslibroot
#      （本仓库已在本地验证：可编全部 OC 源码，Swift/ActivityKit 仍需 CI）。
#
# 无 Apple 证书：产出 Mach-O 后用 ldid -S 伪签（rootless 越狱标准做法）。
# Info.plist 用 -sectcreate 内嵌，让系统把它当真正的 App 加载。
set -e
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
APPB=$(CDPATH= cd -- "$HERE/.." && pwd)
REPO=$(CDPATH= cd -- "$APPB/.." && pwd)
OUT=${1:-"$HERE/DSHNativeApp"}
PLIST="$APPB/payload/var/jb/Applications/DSH.app/Info.plist"

SDK="${IOS_SDK:-}"
if [ -z "$SDK" ] && command -v xcrun >/dev/null 2>&1; then
    SDK=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)
fi
if [ -z "$SDK" ] && [ -d /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs ]; then
    SDK=$(ls -d /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS*.sdk 2>/dev/null | tail -1)
fi
if [ -z "$SDK" ] && [ -d /opt/theos/sdks ]; then
    SDK=$(ls -d /opt/theos/sdks/iPhoneOS*.sdk 2>/dev/null | sort -V | tail -1)
fi
if [ -z "$SDK" ] || [ ! -d "$SDK" ]; then
    echo "FATAL: 未找到 iPhoneOS SDK；设 IOS_SDK=... 或走 GitHub Actions macos-15" >&2
    exit 2
fi

CC="${CC:-}"
if [ -z "$CC" ]; then CC=$(command -v clang || true); fi
command -v "$CC" >/dev/null 2>&1 || { echo "缺少 clang" >&2; exit 1; }

# 源文件清单（P0+）：入口 / 网络 / 领域 / UI。新增文件只需往这里加。
SRCS="
  $HERE/main.m
  $HERE/DSHAppDelegate.m
  $HERE/DSHTransport.m
  $HERE/DSHRpcClient.m
  $HERE/DSHStreamClient.m
  $HERE/DSHModels.m
  $HERE/DSHSessionStore.m
  $HERE/DSHSessionListVC.m
  $HERE/DSHChatVC.m
  $HERE/DSHCellFactory.m
  $HERE/DSHPluginsVC.m
  $HERE/DSHImportVC.m
  $HERE/DSHAppGroupStore.m
  $HERE/DSHSettingsVC.m
  $HERE/DSHGecko.m
"
# 保留旧文件编译（设置页网页入口依赖 DSHWebVC 的 token/port 逻辑；RootVC 备用）。
# 若某文件缺失则跳过，保证渐进开发期脚本仍可跑。
SRCS_ALL=""
for s in $SRCS; do [ -f "$s" ] && SRCS_ALL="$SRCS_ALL $s"; done
for s in "$HERE/DSHWebVC.m" "$HERE/DSHRootVC.m"; do
  [ -f "$s" ] && SRCS_ALL="$SRCS_ALL $s"
done

FRAMEWORKS="-framework UIKit -framework Foundation -framework WebKit -framework SafariServices -framework QuartzCore -framework CoreGraphics -framework UniformTypeIdentifiers -framework AVFoundation"

echo "==> SDK: $SDK"
# 判定 Linux：clang 默认 target 含 linux，或 -arch 不被接受。
if "$CC" -dumpmachine 2>/dev/null | grep -qi linux; then
  # ---------- Linux cross-compile 路径 ----------
  echo "==> 模式: Linux cross-compile (--target=arm64-apple-ios + ld64.lld-18)"
  OBJS=""
  i=0
  for s in $SRCS_ALL; do
    o="$HERE/.build-obj-$(basename "$s" .m)-$i.o"
    "$CC" --target=arm64-apple-ios15.0 -isysroot "$SDK" \
          -fobjc-arc -O2 -fblocks -Wall -I"$HERE" -c "$s" -o "$o"
    OBJS="$OBJS $o"
    i=$((i+1))
  done
  LD="${LD64:-/usr/bin/ld64.lld-18}"
  command -v "$LD" >/dev/null 2>&1 || { echo "缺少 ld64.lld-18" >&2; exit 1; }
  "$LD" -arch arm64 -platform_version ios 15.0 16.5 -o "$OUT" $OBJS \
        -syslibroot "$SDK" \
        -F "$SDK/System/Library/Frameworks" \
        $FRAMEWORKS -lobjc -lSystem
  rm -f $OBJS
else
  # ---------- macOS/Xcode 路径 ----------
  echo "==> 模式: macOS Xcode (-arch arm64)"
  "$CC" -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
        -fobjc-arc -O2 -fmodules -fblocks -Wall -I"$HERE" \
        $SRCS_ALL -o "$OUT" \
        $FRAMEWORKS \
        -Wl,-no_uuid \
        -Wl,-sectcreate,__TEXT,__info_plist,"$PLIST"
fi

if command -v ldid >/dev/null 2>&1; then
    ldid -S "$OUT" || echo "warn: ldid 签名失败（CI 可忽略）" >&2
else
    echo "warn: 无 ldid，产物未伪签名（需在设备上 ldid -S）" >&2
fi
lipo -info "$OUT" 2>/dev/null || file "$OUT"
ls -l "$OUT"
sha256sum "$OUT"
echo "==> done: $OUT"
