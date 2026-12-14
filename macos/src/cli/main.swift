import Darwin
import Foundation

let defaultPort: UInt16 = 47123

func usage() {
    let text = """
    unlan — 局域网一键解锁 Mac

    用法:
      unlan serve [--dry-run] [--port N]   启动服务（Bonjour 广播 _unlan._tcp）
      unlan code                            显示配对码（没有就生成）
      unlan reset                           换一个新配对码（手机要重新填）
      unlan set-password [--password X]     把登录密码存进 Keychain（不给 --password 就从 stdin 读）
      unlan clear-password                  删除已存的密码
      unlan unlock [--dry-run]              不走网络，本地直接试一次解锁
      unlan status                          查看当前状态
      unlan version                         显示版本号
    """
    print(text)
}

func readPassword() -> String? {
    if let flagIndex = CommandLine.arguments.firstIndex(of: "--password"),
       flagIndex + 1 < CommandLine.arguments.count {
        return CommandLine.arguments[flagIndex + 1]
    }
    if isatty(STDIN_FILENO) == 0 {
        return readLine()
    }
    guard let raw = getpass("登录密码（输入时不回显）: ") else { return nil }
    return String(cString: raw)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "serve"
let dryRun = arguments.contains("--dry-run")
let port: UInt16 = {
    if let index = arguments.firstIndex(of: "--port"), index + 1 < arguments.count,
       let value = UInt16(arguments[index + 1]) {
        return value
    }
    return defaultPort
}()

switch command {
case "serve":
    let server = LanServer(port: port, dryRun: dryRun)
    do {
        try server.run()
    } catch {
        log("failed to start: \(error)")
        exit(1)
    }

case "code":
    let secret = LocalStore.loadOrCreateSecret()
    print(PairCode.encode(secret))
    print("把这串配对码填进手机 App（只填一次）。")

case "reset":
    let secret = LocalStore.rotateSecret()
    print(PairCode.encode(secret))
    print("旧配对码已失效，手机端要重新填。")

case "set-password":
    guard let password = readPassword(), !password.isEmpty else {
        log("没有读到密码")
        exit(1)
    }
    do {
        try PasswordStore.save(password)
        log("已保存到 Keychain（AfterFirstUnlock，锁屏时也能读）")
    } catch {
        log("保存失败: \(error.localizedDescription)")
        exit(1)
    }

case "clear-password":
    PasswordStore.delete()
    log("已删除保存的密码")

case "unlock":
    let unlocker = Unlocker()
    do {
        let result = try unlocker.unlock(dryRun: dryRun)
        log("unlock: \(result)")
    } catch let failure as UnlockFailure {
        log("unlock refused: \(failure.reason)")
        exit(2)
    } catch {
        log("unlock error: \(error)")
        exit(2)
    }

case "status":
    let hasSecret = LocalStore.loadSecret() != nil
    print("macId:            \(LocalStore.macId())")
    print("配对码:           \(hasSecret ? PairCode.encode(LocalStore.loadSecret()!) : "未生成")")
    print("密码已存:         \(PasswordStore.load() != nil)")
    print("辅助功能权限:     \(Unlocker().isAccessibilityTrusted())")
    print("屏幕已锁:         \(Unlocker().isScreenLocked())")
    print("监听端口:         \(port)")

case "version":
    let versionFile = Paths.supportDir.appendingPathComponent("VERSION")
    let installed = (try? String(contentsOf: versionFile, encoding: .utf8))?
        .split(separator: "\n").first.map(String.init) ?? "dev"
    print("UnLan \(installed)")

case "-h", "--help", "help":
    usage()

default:
    usage()
    exit(1)
}
