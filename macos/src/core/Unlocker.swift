import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.pwr_mgt

enum UnlockFailure: Error {
    case screenNotLocked
    case accessibilityMissing
    case passwordNotSet
    case secureInputActive
    case eventFailed

    var reason: String {
        switch self {
        case .screenNotLocked: return "mac_not_locked"
        case .accessibilityMissing: return "accessibility_missing"
        case .passwordNotSet: return "password_not_set"
        case .secureInputActive: return "secure_input_active"
        case .eventFailed: return "keyboard_event_failed"
        }
    }
}

/// 锁屏打字解锁。只在屏幕确实已锁时输入，避免把密码敲进前台应用。
final class Unlocker {
    private let postWakeDelay: TimeInterval
    private let keystrokeDelay: TimeInterval

    init(postWakeDelay: TimeInterval = 0.35, keystrokeDelay: TimeInterval = 0.008) {
        self.postWakeDelay = postWakeDelay
        self.keystrokeDelay = keystrokeDelay
    }

    func isScreenLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// 仅供日志诊断：锁屏时本来就该是 true。
    func isSecureInputEnabled() -> Bool {
        IsSecureEventInputEnabled()
    }

    /// 显示器是否已经睡了（没睡就完全不用叫醒，省掉一整段等待）。
    func isDisplayAsleep() -> Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    /// 叫醒显示器。**不等进程退出**：caffeinate 自己会活 1 秒，
    /// 以前用 `-t 2` 再 waitUntilExit，等于每次解锁先罚站 2 秒。
    func wakeDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-u", "-t", "1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                // 叫不醒就算了，下面还会再确认一次锁屏状态
            }
        }
    }

    /// dryRun = true 时只做全部检查、不输入任何内容，用于联调。
    ///
    /// 注意：**不要**因为「安全输入」处于开启就拒绝。登录窗口的密码框本身就是安全输入域，
    /// 锁屏时 `IsSecureEventInputEnabled()` 必然为 true；我们唯一要输入的地方正好就是它。
    func unlock(dryRun: Bool) throws -> String {
        let wasLocked = isScreenLocked()
        if dryRun {
            return "dry-run(locked=\(wasLocked), accessibility=\(isAccessibilityTrusted()), password=\(PasswordStore.load() != nil))"
        }
        guard wasLocked else { throw UnlockFailure.screenNotLocked }
        guard isAccessibilityTrusted() else { throw UnlockFailure.accessibilityMissing }
        guard let password = PasswordStore.load(), !password.isEmpty else {
            throw UnlockFailure.passwordNotSet
        }

        if isDisplayAsleep() {
            wakeDisplay()
            if postWakeDelay > 0 { Thread.sleep(forTimeInterval: postWakeDelay) }
        }
        // 唤醒期间用户可能自己解锁了：再确认一次，否则密码会被当成键盘输入落到前台应用里。
        guard isScreenLocked() else { throw UnlockFailure.screenNotLocked }

        try typeAndSubmit(password)
        return "unlocked(secureInput=\(isSecureInputEnabled()))"
    }

    private func typeAndSubmit(_ password: String) throws {
        guard let source = CGEventSource(stateID: .hidSystemState) else {
            throw UnlockFailure.eventFailed
        }
        for unit in Array(password.utf16) {
            var char = unit
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                throw UnlockFailure.eventFailed
            }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            if keystrokeDelay > 0 { Thread.sleep(forTimeInterval: keystrokeDelay) }
        }
        let returnKey: CGKeyCode = 0x24
        guard let enterDown = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true),
              let enterUp = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false) else {
            throw UnlockFailure.eventFailed
        }
        enterDown.flags = []
        enterUp.flags = []
        enterDown.post(tap: .cghidEventTap)
        enterUp.post(tap: .cghidEventTap)
    }
}
