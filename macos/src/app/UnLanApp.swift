import AppKit
import Combine
import Network
import SwiftUI

/// 界面与守护进程之间的唯一状态源。
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var isEnabled = true {
        didSet { if isEnabled != oldValue { applyEnabledState() } }
    }
    @Published private(set) var isListening = false
    @Published private(set) var pairingCode = ""
    @Published private(set) var macId = ""
    @Published private(set) var hasPassword = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var screenLocked = false
    @Published private(set) var copied = false
    @Published private(set) var activities: [LanServer.Activity] = []
    @Published private(set) var lastError: String?
    @Published private(set) var localNetworkBlocked = false

    private var server: LanServer?
    private var ticker: Timer?
    private var prober: NWBrowser?
    private var bootstrapped = false
    private var logHandle: FileHandle?
    private var activityToken: NSObjectProtocol?

    var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private init() {}

    func bootstrap() {
        guard !bootstrapped else { return }
        bootstrapped = true
        // 不让 App Nap 把后台网络响应压成慢动作（无窗口的菜单栏 App 很容易被降频）
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .suddenTerminationDisabled],
            reason: "UnLan 需要在锁屏时立即响应手机的解锁请求"
        )
        reloadSecrets()
        refreshLocalState()
        startServer()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 800_000_000)
            self.pokeLocalNetworkPrompt()
            try? await Task.sleep(nanoseconds: 600_000_000)
            self.promptAccessibilityOnceIfNeeded()
        }
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshLocalState() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    // MARK: - 服务

    private func makeServer() -> LanServer {
        let server = LanServer()
        server.onLog = { [weak self] line in
            DispatchQueue.main.async { self?.appendLog(line) }
        }
        server.onListeningChanged = { [weak self] listening in
            DispatchQueue.main.async {
                self?.isListening = listening
                if listening { self?.localNetworkBlocked = false }
            }
        }
        server.onWaiting = { [weak self] _ in
            DispatchQueue.main.async {
                self?.localNetworkBlocked = true
            }
        }
        server.onActivity = { [weak self] activity in
            DispatchQueue.main.async {
                guard let self else { return }
                self.activities.insert(activity, at: 0)
                if self.activities.count > 6 { self.activities.removeLast(self.activities.count - 6) }
            }
        }
        return server
    }

    private func startServer() {
        if server == nil { server = makeServer() }
        guard let server else { return }
        do {
            try server.start()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
            isListening = false
        }
    }

    private func applyEnabledState() {
        if isEnabled {
            startServer()
        } else {
            server?.stop()
            isListening = false
        }
    }

    // MARK: - 配对码与密码

    /// App 由 LaunchServices 拉起，stderr 不会进日志文件，自己写一份。
    private func appendLog(_ line: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let text = "[\(formatter.string(from: Date()))] \(line)\n"
        guard let data = text.data(using: .utf8) else { return }
        if logHandle == nil {
            let url = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Logs/UnLan/app.log")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            logHandle = try? FileHandle(forWritingTo: url)
            logHandle?.seekToEndOfFile()
        }
        logHandle?.write(data)
    }

    func reloadSecrets() {
        let secret = LocalStore.loadOrCreateSecret()
        pairingCode = PairCode.encode(secret)
        macId = LocalStore.macId()
    }

    func rotateCode() {
        let secret = LocalStore.rotateSecret()
        pairingCode = PairCode.encode(secret)
        copied = false
    }

    func copyCode() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(pairingCode, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            self.copied = false
        }
    }

    @discardableResult
    func savePassword(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            lastError = "密码不能为空"
            return false
        }
        do {
            try PasswordStore.save(trimmed)
            hasPassword = true
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func clearPassword() {
        PasswordStore.delete()
        hasPassword = false
    }

    // MARK: - 系统状态

    func refreshLocalState() {
        hasPassword = PasswordStore.load() != nil
        let unlocker = Unlocker()
        accessibilityGranted = unlocker.isAccessibilityTrusted()
        screenLocked = unlocker.isScreenLocked()
    }

    func requestAccessibility() {
        _ = Unlocker().isAccessibilityTrusted(prompt: true)
        openAccessibilityPane()
    }

    /// 主动访问一次局域网服务，逼出系统的「本地网络」授权提示。
    private func pokeLocalNetworkPrompt() {
        let params = NWParameters.tcp
        let browser = NWBrowser(for: .bonjour(type: LanServer.bonjourType, domain: nil), using: params)
        browser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                if case .waiting = state { self?.localNetworkBlocked = true }
            }
        }
        browser.start(queue: .main)
        prober = browser
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            self.prober?.cancel()
            self.prober = nil
        }
    }

    func openLocalNetworkPane() {
        let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork")!
        NSWorkspace.shared.open(url)
    }

    /// 启动时若还没授权，主动弹一次，让系统把「这个签名的 App」记进列表。
    func promptAccessibilityOnceIfNeeded() {
        guard !Unlocker().isAccessibilityTrusted() else { return }
        _ = Unlocker().isAccessibilityTrusted(prompt: true)
        refreshLocalState()
    }

    func openAccessibilityPane() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }

    func quit() {
        server?.stop()
        NSApp.terminate(nil)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 同一时间只允许一个实例（否则菜单栏里会挂两把锁，端口也会打架）。
    private var lockFD: Int32 = -1

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let lockPath = Paths.supportDir.appendingPathComponent("app.lock").path
        lockFD = open(lockPath, O_CREAT | O_RDWR, 0o600)
        if lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            // 已有实例在跑：直接退，别用 NSApp.terminate（启动阶段可能退不干净，卡成僵尸）
            exit(0)
        }
        AppModel.shared.bootstrap()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct UnLanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.isListening ? "lock.open.fill" : "lock.slash.fill")
                .accessibilityLabel(model.isListening ? "UnLan 正在运行" : "UnLan 已暂停")
        }
        .menuBarExtraStyle(.window)
    }
}
