#!/bin/bash
# 编译 Mac 端；--install 会把二进制装到固定路径并注册 LaunchAgent（登录即启动）。
set -euo pipefail

cd "$(dirname "$0")"
SUPPORT="$HOME/Library/Application Support/FingoLAN"
INSTALLED="$SUPPORT/fingo-lan"
PLIST="$HOME/Library/LaunchAgents/com.fingolan.agent.plist"
LOG_DIR="$HOME/Library/Logs/FingoLAN"

mkdir -p build
echo "== 编译"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" src/*.swift -o build/fingo-lan
echo "   build/fingo-lan"

if [ "${1:-}" != "--install" ]; then
  echo "（加 --install 安装为登录自启服务）"
  exit 0
fi

echo "== 安装到固定路径（辅助功能权限认的是这个路径，别随便改）"
mkdir -p "$SUPPORT" "$LOG_DIR" "$(dirname "$PLIST")"
cp build/fingo-lan "$INSTALLED"
chmod +x "$INSTALLED"
xattr -dr com.apple.quarantine "$INSTALLED" 2>/dev/null || true

echo "== 注册 LaunchAgent"
cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.fingolan.agent</string>
  <key>ProgramArguments</key>
  <array>
    <string>$INSTALLED</string>
    <string>serve</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$LOG_DIR/agent.log</string>
  <key>StandardErrorPath</key><string>$LOG_DIR/agent.log</string>
</dict>
</plist>
PLISTEOF

launchctl bootout "gui/$(id -u)/com.fingolan.agent" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl enable "gui/$(id -u)/com.fingolan.agent"

LINK="/opt/homebrew/bin/fingo-lan"
if [ -d /opt/homebrew/bin ] && [ -w /opt/homebrew/bin ]; then
  ln -sf "$INSTALLED" "$LINK"
  echo "== 命令已可用：fingo-lan（${LINK}）"
else
  echo "== 命令在：$INSTALLED"
fi

cat <<TIP

接下来三步（只做一次）：
  1. fingo-lan code            记下配对码，填进手机 App
  2. fingo-lan set-password    存登录密码进 Keychain（锁屏时能读）
  3. 系统设置 > 隐私与安全性 > 辅助功能：把下面这个文件加进去并勾上
     $INSTALLED

日志：$LOG_DIR/agent.log
TIP
