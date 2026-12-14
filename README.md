# UnLan — 同一 WiFi 下点一下就解锁 Mac

当前版本：1.1（VERSION 文件为唯一来源，versionCode 2）

只有一个功能：**打开安卓 App，点「解锁」，Mac 亮起来并输入密码进入桌面。**

- 传输：局域网 TCP + Bonjour 自动发现（不用填 IP），不需要蓝牙。
- 认证：Mac 发一次性 32 字节 nonce（20 秒有效、用完即废），手机用配对码里的 10 字节密钥算 `HMAC-SHA256("UNLAN-V1|<nonce>|<macId>")`。明文配对码不上网。
- 只认锁屏：Mac 屏幕没锁时直接拒绝（不会把密码敲进前台应用）。
- 密码只在 Mac 的 Keychain 里，永不发送。

## 组成

```
macos/     unlan 守护进程（Swift，无第三方依赖）+ LaunchAgent 安装脚本
android/   安卓客户端（纯 Java + 原生控件，aapt2/javac/d8 直接打包，不用 Gradle）
scripts/   协议自检脚本
```

## 装 Mac 端

```bash
cd macos && ./build.sh --install
unlan code            # 抄下配对码
unlan set-password    # 存登录密码
```

然后把 `~/Library/Application Support/UnLan/unlan` 加到
**系统设置 → 隐私与安全性 → 辅助功能**（不给权限就只能连接、不能输入密码）。

## 装手机端

```bash
cd android && ./build.sh          # 产出 dist/unlan.apk
adb install -r ../dist/unlan.apk
```

打开 App：填一次配对码，Mac 地址由局域网自动发现（也可以手填 `192.168.0.126` 或 `192.168.0.126:47123`），
之后每次只要点那个大按钮。

## 命令

| 命令 | 作用 |
|---|---|
| `unlan serve [--dry-run] [--port N]` | 启动服务（LaunchAgent 已在跑，一般不用手敲） |
| `unlan code` | 显示当前配对码 |
| `unlan reset` | 换新配对码（手机要重填） |
| `unlan set-password` | 保存登录密码到 Keychain |
| `unlan unlock --dry-run` | 本地试一次，只检查不输入 |
| `unlan status` | 看权限、密码、锁屏状态 |
| `unlan version` | 显示版本号 |

## 协议

```
phone -> mac  {"v":1,"t":"hello"}
mac -> phone  {"v":1,"t":"chal","nonce":"<b64>","mac":"<uuid>","name":"<Bonjour 名>"}
phone -> mac  {"v":1,"t":"unlock","nonce":"<b64>","mac":"<uuid>","sig":"<b64 hmac>"}
mac -> phone  {"v":1,"t":"result","ok":true,"reason":"unlocked"}
```

拒绝原因：`bad_signature` `bad_challenge` `nonce_expired_or_used` `rate_limited`
`mac_not_locked` `accessibility_missing` `password_not_set` `secure_input_active`
`keyboard_event_failed`。连错 5 次锁 60 秒。

## 已知边界（别指望它做它没做的事）

1. **没有指纹门控。** 手机 App 一按就发，屏幕解锁的人就能用。要指纹得自己加 `BiometricPrompt`。
2. **近场判断只有「同一网段」**，不是蓝牙 RSSI。同一个 WiFi 里的人（含访客网络里的设备）都能试着连，唯一拦路的是配对码。
3. **macOS 睡眠时 Wi-Fi 断开**，这台机器叫不醒；休眠唤醒后 App 要重连。路由器开了 AP 隔离（客户端隔离）也一样连不上。
4. **配对码 80 位**，靠 HMAC 常数时间比较 + 5 次锁 60 秒防爆破，适合家里，不适合公共 WiFi。
5. **重建二进制后辅助功能权限可能要重给**（TCC 认路径 + 代码哈希）。

## 自检

```bash
python3 scripts/selftest.py
```

验证：正常签名放行、篡改签名拒绝、重放旧 nonce 拒绝、错误密钥拒绝。
