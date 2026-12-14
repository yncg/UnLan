# UnLan — 同一 WiFi 下点一下就解锁 Mac

仓库：<https://github.com/yncg/UnLan>（公共）

当前版本：1.9（VERSION 文件为唯一来源，versionCode 10）

只有一个功能：**打开安卓 App，点「解锁」，Mac 亮起来并输入密码进入桌面。**

- 传输：局域网 TCP + Bonjour 自动发现（不用填 IP），不需要蓝牙。
- 认证：**配对码是 2 位数字**（00–99），Mac 发一次性 32 字节 nonce（20 秒有效、用完即废），手机用这两位数字当密钥算 `HMAC-SHA256("UNLAN-V1|<nonce>|<macId>")`。配对码本身不上网。
- 只认锁屏：Mac 屏幕没锁时直接拒绝（不会把密码敲进前台应用）；锁屏时可正常输入。
  （登录窗口本身就是「安全输入」域，所以 `IsSecureEventInputEnabled()` 在锁屏时必然为 true——不能拿它当拒绝条件，1.3 及以前就是这里错了。）
- 密码只在 Mac 的 Keychain 里，永不发送。

## 组成

```
macos/     Swift 菜单栏 App（UnLan.app）+ 同一套核心的 unlan 命令行
android/   安卓客户端（纯 Java + 原生控件，aapt2/javac/d8 直接打包，不用 Gradle）
scripts/   协议自检脚本
```

## 电脑端怎么用

装好后 **菜单栏右侧有个开着的锁**（暂停时变成打了斜杠的锁）。点它弹出面板：

| 面板里 | 作用 |
|---|---|
| 右上角开关 | 暂停/启用解锁服务（关掉就不再监听） |
| 配对码（两位数字）/ 复制 / 换一个 | 抄到手机 App 里；换一个后手机要重填 |
| 登录密码 设置/更换 | 存进 Keychain（本机、不随 iCloud 同步） |
| 辅助功能 去授权 | 直接打开系统设置的辅助功能页 |
| 最近活动 | 每次成功/被拒都有一行，带时间 |
| 退出 | 真正退出（不会被自动拉起） |

图标状态：正在监听 = 开锁，暂停 = 带斜杠的锁。登录时自动启动（LaunchAgent `com.unlan.agent`）。

## 解锁要多久（1.9 起）

| 场景 | 耗时 |
|---|---|
| 屏幕醒着、只是锁了 | 协议验证 1 ms，输入密码 0.1–0.2 s，基本是「一点就开」 |
| 显示器已睡 | 叫醒 0.35 s + 输入，约 0.6 s 看到桌面 |
| Mac 整机睡眠 | 连不上，Wi-Fi 已断 |

1.3 及以前每次解锁都至少卡 **2.9 秒**：`wakeDisplay()` 跑 `caffeinate -u -t 2` 之后还 `waitUntilExit()`，
等于站在那儿等 2 秒定时器，再额外睡 0.9 秒。现在改成不等待、且显示器没睡就完全跳过叫醒；
另外关掉了 App Nap（无窗口的菜单栏 App 会被系统降频），日志里每次解锁都带「连接到此共 X ms」。

## 装 Mac 端

```bash
cd macos && ./build.sh --install
```

装到 `/Applications/UnLan.app`，注册登录自启并立即启动；菜单栏出现图标。
然后在面板里：抄配对码 → 点「去授权」把 `UnLan.app` 加进
**系统设置 → 隐私与安全性 → 辅助功能**（不给权限就只能连接、不能输入密码）。

命令行工具仍在（`unlan`），面板能做的事都能用命令做，方便脚本化：

| 命令 | 作用 |
|---|---|
| `unlan code` / `unlan reset` | 显示 / 更换配对码 |
| `unlan set-password` / `unlan clear-password` | 存 / 删登录密码 |
| `unlan status` / `unlan version` | 看状态 / 版本 |
| `unlan unlock --dry-run` | 本地试一次，只检查不输入 |
| `unlan serve [--dry-run] [--port N]` | 前台跑服务（调试用，和面板同时开会抢端口） |

## 装手机端

```bash
cd android && ./build.sh          # 产出 dist/unlan.apk
adb install -r ../dist/unlan.apk
```

打开 App：填一次配对码，Mac 地址由局域网自动发现（也可以手填 `192.168.0.126` 或 `192.168.0.126:47123`），
之后每次只要点那个大按钮。

## 协议

```
phone -> mac  {"v":1,"t":"hello"}
mac -> phone  {"v":1,"t":"chal","nonce":"<b64>","mac":"<uuid>","name":"<Bonjour 名>"}
phone -> mac  {"v":1,"t":"unlock","nonce":"<b64>","mac":"<uuid>","sig":"<b64 hmac>"}
mac -> phone  {"v":1,"t":"result","ok":true,"reason":"unlocked"}
```

拒绝原因：`bad_signature` `bad_challenge` `nonce_expired_or_used` `rate_limited`
`mac_not_locked` `accessibility_missing` `password_not_set` `secure_input_active`
`keyboard_event_failed`。连错 3 次开始锁定，时间 60 秒起、逐次翻倍、最长 10 分钟，解锁成功即清零。

## 已知边界（别指望它做它没做的事）

1. **没有指纹门控。** 手机 App 一按就发，屏幕解锁的人就能用。要指纹得自己加 `BiometricPrompt`。
2. **近场判断只有「同一网段」**，不是蓝牙 RSSI。同一个 WiFi 里的人（含访客网络里的设备）都能试着连，唯一拦路的是配对码。
3. **macOS 整机睡眠时 Wi-Fi 断开**，叫不醒；显示器睡眠是能叫醒的（0.35 s）。路由器开了 AP 隔离（客户端隔离）一律连不上。
4. **配对码只有 2 位数字（100 种）**，这是图省事换来的。防爆破只靠「3 次失败锁定、逐次翻倍」（60s→120s→240s→…→600s，成功即清零），一个耐心的局域网攻击者几十分钟能扫完一遍，而且锁定期间你自己也用不了。只在自家可信 WiFi 用，公司/公共 WiFi 别开。
5. **签名方式决定辅助功能授权能不能留住。** `macos/build.sh` 会优先用本机第一个 codesigning 身份签名（当前是 `ygscrcpy Local Signing`），指定证书不变，重建后授权继续有效；找不到身份才退回 ad-hoc，那种情况下每次重建都要重新勾一次。清掉旧记录：`tccutil reset Accessibility com.unlan.mac`。
7. **App 必须由 LaunchServices 拉起**（登录项执行 `open -a /Applications/UnLan.app`），因为 TCC 认的是这个 App 身份，直接从二进制启动可能出现「开关打开了但仍显示未授权」。
6. **只有一个实例**：App 内部用文件锁防重复启动，菜单栏不会挂两把锁。

## 自检

```bash
python3 scripts/selftest.py
```

验证：正常签名放行、篡改签名拒绝、重放旧 nonce 拒绝、错误密钥拒绝。
