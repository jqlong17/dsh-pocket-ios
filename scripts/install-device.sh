#!/bin/bash
# 装机到真机：编译 → 用 devicectl 安装并启动。
#
# 为什么单独一个脚本：本仓库的构建需要在**没有外层 sandbox-exec 的终端**里跑
# （SwiftPM 解析包依赖时自己会调 sandbox-exec，嵌套会被系统拒绝：
#  sandbox_apply: Operation not permitted）。所以由人/AI 在自己终端执行它。
#
# 用法：
#   ./scripts/install-device.sh                 # 默认装机到 DSH_UDID 或第一台已配对真机
#   ./scripts/install-device.sh <UDID>
#   ./scripts/install-device.sh <UDID> --fresh  # 干净产物构建（改了 DSHKit 时必须）
#
# 环境变量：DSH_UDID 指定默认设备。
set -u

UDID="${1:-${DSH_UDID:-00008150-000970641A08401C}}"
FRESH="${2:-}"
BUNDLE_ID="com.ruska.dsh-pocket-ios"
DD="${DD_PATH:-/tmp/dd-device}"

if [ "$FRESH" = "--fresh" ]; then
  echo "== 干净产物：清掉 $DD =="
  rm -rf "$DD"
fi

echo "== 目标设备 $UDID =="
xcrun devicectl list devices 2>&1 | grep -m1 "$UDID" || {
  echo "找不到设备 ${UDID}（是否已解锁并信任这台电脑？）" >&2
  exit 1
}

echo "== 编译（Debug, iphoneos）=="
xcodebuild -project DSHPocket.xcodeproj -scheme DSHPocket -configuration Debug \
  -destination "platform=iOS,id=$UDID" \
  -derivedDataPath "$DD" \
  -allowProvisioningUpdates \
  build > /tmp/xcode-device.log 2>&1
BUILD_STATUS=$?
# 失败时只打印错误行，避免几百行构建日志淹没关键信息（2026-12-02：tail -20 把报错截掉了）。
if [ "$BUILD_STATUS" -ne 0 ]; then
  grep -E "error:|BUILD FAILED" /tmp/xcode-device.log | head -20
else
  tail -3 /tmp/xcode-device.log
fi
if [ "$BUILD_STATUS" -ne 0 ]; then
  echo "❌ 编译失败（exit ${BUILD_STATUS}）" >&2
  exit "$BUILD_STATUS"
fi

APP="$DD/Build/Products/Debug-iphoneos/DSHPocket.app"
if [ ! -d "$APP" ]; then
  echo "❌ 没找到产物 $APP" >&2
  exit 1
fi

echo "== 安装 =="
xcrun devicectl device install app --device "$UDID" "$APP" || exit 1

echo "== 启动 =="
xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE_ID" || exit 1

echo "✅ 已装机并启动：$BUNDLE_ID"
