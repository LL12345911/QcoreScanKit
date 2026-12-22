#!/bin/bash
# 在 iOS 模拟器中验证扫描页「多码手动选择」流程（无需相机）：候选框生成、候选回调去重、
# 坐标映射、点选回调、取消与状态清理。脚本会构建 QCoreScanner 模拟器框架并编译运行 Scripts/manual_multi_code_harness.m。
# 用法：bash Scripts/run_manual_multi_code_harness.sh [模拟器 UDID]（缺省时自动选择第一台已启动或可用的 iPhone）
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID="${1:-$(xcrun simctl list devices available | grep -m1 -E 'iPhone' | sed -E 's/.*\(([0-9A-F-]+)\).*/\1/')}"
BUILD="${BUILD_DIR:-/tmp/qcore-manual-multi-code}"
xcodebuild -project "$ROOT/QcoreScanKit.xcodeproj" -scheme QCoreScanner -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$BUILD" build > "$BUILD.log" 2>&1 || { tail -20 "$BUILD.log"; exit 1; }
FW="$BUILD/Build/Products/Debug-iphonesimulator"
xcrun simctl boot "$UDID" > /dev/null 2>&1 || true
clang -fobjc-arc -fmodules -target arm64-apple-ios15.0-simulator \
  -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" -F "$FW" \
  -framework Foundation -framework UIKit -framework QCoreScanner -Xlinker -rpath -Xlinker "$FW" \
  "$ROOT/Scripts/manual_multi_code_harness.m" -o "$BUILD/harness"
xcrun simctl spawn "$UDID" "$BUILD/harness"
