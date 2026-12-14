#!/bin/bash
# 编译菜单栏 App（/Applications/UnLan.app）+ 命令行工具 unlan。
# 用法：./build.sh           只编译
#       ./build.sh --install 装到 /Applications，注册登录自启，并启动
set -euo pipefail

cd "$(dirname "$0")"

SUPPORT="$HOME/Library/Application Support/UnLan"
APP="/Applications/UnLan.app"
PLIST="$HOME/Library/LaunchAgents/com.unlan.agent.plist"
LOG_DIR="$HOME/Library/Logs/UnLan"
VERSION_NAME="$(sed -n 1p ../VERSION)"
VERSION_BUILD="$(sed -n 2p ../VERSION)"
TARGET="$(uname -m)-apple-macosx13.0"

rm -rf build
mkdir -p build/UnLan.app/Contents/MacOS build/UnLan.app/Contents/Resources "$SUPPORT" "$LOG_DIR"

echo "== 图标"
swift make-icon.swift build/icon >/dev/null
iconutil -c icns build/icon/AppIcon.iconset -o build/UnLan.app/Contents/Resources/AppIcon.icns

echo "== 编译菜单栏 App"
swiftc -O -swift-version 5 -parse-as-library -target "$TARGET" \
  src/core/*.swift src/app/*.swift \
  -o build/UnLan.app/Contents/MacOS/UnLan

echo "== 编译命令行 unlan"
swiftc -O -swift-version 5 -target "$TARGET" \
  src/core/*.swift src/cli/main.swift \
  -o build/unlan

echo "== 写 Info.plist"
sed -e "s/__VERSION__/$VERSION_NAME/" -e "s/__BUILD__/$VERSION_BUILD/" \
  Info.plist > build/UnLan.app/Contents/Info.plist
printf 'APPL????' > build/UnLan.app/Contents/PkgInfo

if [ "${1:-}" != "--install" ]; then
  echo "（加 --install 安装到 /Applications 并设成登录自启）"
  exit 0
fi

echo "== 退出旧版本"
launchctl bootout "gui/$(id -u)/com.unlan.agent" 2>/dev/null || true
pkill -f "UnLan.app/Contents/MacOS/UnLan" 2>/dev/null || true
pkill -f "UnLan/unlan serve" 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do
  pgrep -f "UnLan.app/Contents/MacOS/UnLan" >/dev/null || break
  sleep 0.5
done
pkill -9 -f "UnLan.app/Contents/MacOS/UnLan" 2>/dev/null || true
sleep 0.5

echo "== 安装到 $APP"
rm -rf "$APP"
ditto build/UnLan.app "$APP"
chmod +x "$APP/Contents/MacOS/UnLan"

# 用固定的本机自签身份签名：ad-hoc 每次重建 cdhash 都变，辅助功能授权会因此失效。
SIGN_ID="${UNLAN_SIGN_ID:-}"
if [ -z "$SIGN_ID" ]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n '1s/.*"\(.*\)"/\1/p')"
fi
if [ -n "$SIGN_ID" ]; then
  echo "== 签名身份：$SIGN_ID"
  codesign --force --sign "$SIGN_ID" --identifier com.unlan.mac "$APP" >/dev/null 2>&1 \
    || codesign --force --sign - --identifier com.unlan.mac "$APP" >/dev/null 2>&1 || true
else
  echo "== 没有可用的签名身份，退回 ad-hoc（每次重建都要重新授权辅助功能）"
  codesign --force --sign - --identifier com.unlan.mac "$APP" >/dev/null 2>&1 || true
fi
codesign --verify --deep --strict "$APP" >/dev/null 2>&1 && echo "   签名校验通过" || echo "   WARN: 签名校验没通过"
xattr -cr "$APP" 2>/dev/null || true

echo "== 命令行工具"
cp build/unlan "$SUPPORT/unlan"
chmod +x "$SUPPORT/unlan"
cp ../VERSION "$SUPPORT/VERSION"

if [ -d /opt/homebrew/bin ] && [ -w /opt/homebrew/bin ]; then
  ln -sf "$SUPPORT/unlan" /opt/homebrew/bin/unlan
fi

echo "== 注册登录自启"
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.unlan.agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP/Contents/MacOS/UnLan</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key><false/>
  </dict>
  <key>StandardOutPath</key><string>$LOG_DIR/agent.log</string>
  <key>StandardErrorPath</key><string>$LOG_DIR/agent.log</string>
</dict>
</plist>
PLISTEOF

launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl enable "gui/$(id -u)/com.unlan.agent"

# 启动（LaunchAgent 已经在 bootstrap 时拉起来了，这里只做确认）
for _ in 1 2 3 4 5 6 7 8; do
  lsof -nP -iTCP:47123 -sTCP:LISTEN >/dev/null 2>&1 && break
  sleep 0.5
done
if lsof -nP -iTCP:47123 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "== 服务已监听 tcp/47123"
else
  echo "== WARN: 还没监听，看看面板里的权限提示或 ~/Library/Logs/UnLan/app.log"
fi

cat <<TIP

已安装并启动。菜单栏右上角会出现一把开着的锁，点它就是面板。

第一次要做两件事（面板里都能点）：
  1. 配对码：抄给手机 App（也可以点「复制」）
  2. 缺「辅助功能」权限时点「去授权」，把 $APP 加进去并勾上
     （重签名或换路径后，可能要取消再重新勾一次）

日志：$LOG_DIR/agent.log
TIP
