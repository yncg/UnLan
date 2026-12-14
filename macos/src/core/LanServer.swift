import CryptoKit
import Foundation
import Network

/// 极简协议（每行一个 JSON）：
///   phone -> mac  {"v":1,"t":"hello"}
///   mac -> phone  {"v":1,"t":"chal","nonce":"<b64>","mac":"<uuid>","name":"<主机名>"}
///   phone -> mac  {"v":1,"t":"unlock","nonce":"<b64>","mac":"<uuid>","sig":"<b64 HMAC-SHA256>"}
///   mac -> phone  {"v":1,"t":"result","ok":true/false,"reason":"..."}
/// 签名内容：UNLAN-V1|<nonce>|<macId>，密钥是配对码里的 10 字节。
final class LanServer {
    struct Activity {
        let text: String
        let ok: Bool
        let date: Date
    }

    static let defaultPort: UInt16 = 47123
    static let bonjourType = "_unlan._tcp"

    /// 状态与活动都从这里出去；App 会转到主线程刷新界面。
    var onLog: ((String) -> Void)?
    var onActivity: ((Activity) -> Void)?
    var onListeningChanged: ((Bool) -> Void)?
    /// 监听被系统挂起（最常见：还没给「本地网络」权限）
    var onWaiting: ((String) -> Void)?

    let port: UInt16
    var dryRun: Bool

    private let unlocker: Unlocker
    private let secret: Data
    private let macId: String
    private let serviceName: String

    private let queue = DispatchQueue(label: "com.unlan.server")
    private let nonceLock = NSLock()
    private var liveNonces: [String: Date] = [:]
    private var failureTimes: [Date] = []
    private var lockedUntil: Date?
    private var listener: NWListener?
    private var running = false

    private let nonceTTL: TimeInterval = 20
    private let maxFailures = 3
    private let baseLockoutSeconds: TimeInterval = 60
    private let maxLockoutSeconds: TimeInterval = 600
    private var lockoutCount = 0

    init(port: UInt16 = LanServer.defaultPort, dryRun: Bool = false, unlocker: Unlocker = Unlocker()) {
        self.port = port
        self.dryRun = dryRun
        self.unlocker = unlocker
        self.secret = LocalStore.loadOrCreateSecret()
        self.macId = LocalStore.macId()
        self.serviceName = Host.current().localizedName ?? "Mac"
    }

    var displayName: String { serviceName }
    var identity: String { macId }

    // MARK: - 生命周期

    /// 只启动监听、不阻塞。GUI 用这个。
    func start() throws {
        guard !running else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "UnLan", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "端口号无效：\(port)"])
        }
        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: serviceName, type: Self.bonjourType)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.running = true
                self.emit("监听 tcp/\(self.port)，Bonjour \(Self.bonjourType)")
                self.onListeningChanged?(true)
                self.reportEnvironment()
            case .failed(let error):
                self.running = false
                self.emit("监听失败：\(error.localizedDescription)")
                self.onListeningChanged?(false)
            case .cancelled:
                self.running = false
                self.onListeningChanged?(false)
            case .waiting(let error):
                self.running = false
                self.emit("监听被挂起：\(error.localizedDescription)（多半是缺「本地网络」权限）")
                self.onWaiting?(error.localizedDescription)
                self.onListeningChanged?(false)
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            self.running = false
            self.emit("已停止监听")
            self.onListeningChanged?(false)
        }
    }

    /// CLI 用：启动后不返回。
    func run() throws {
        try start()
        dispatchMain()
    }

    private func reportEnvironment() {
        if !unlocker.isAccessibilityTrusted() {
            emit("提示：未获得「辅助功能」权限，解锁会被拒绝")
        }
        if PasswordStore.load() == nil {
            emit("提示：还没有保存登录密码，解锁会被拒绝")
        }
    }

    // MARK: - 连接处理

    private enum Stage { case awaitHello, awaitUnlock, finished }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()
        var stage: Stage = .awaitHello
        var issuedNonce: String?
        let openedAt = Date()
        let deadline = Date().addingTimeInterval(8)

        func send(_ object: [String: Any], close: Bool) {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
            var line = data
            line.append(0x0A)
            connection.send(content: line, completion: .contentProcessed { _ in
                if close { connection.cancel() }
            })
        }

        func fail(_ reason: String, close: Bool = true, note: String? = nil) {
            if let note { record(note, ok: false) }
            send(["v": 1, "t": "result", "ok": false, "reason": reason], close: close)
        }

        func handle(_ line: Data) {
            guard stage != .finished else { return }
            guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let type = object["t"] as? String else {
                fail("malformed")
                stage = .finished
                return
            }

            switch (stage, type) {
            case (.awaitHello, "hello"), (.awaitHello, "unlock"):
                let nonce = Self.randomNonce()
                nonceLock.lock()
                purgeExpiredNoncesLocked()
                liveNonces[nonce] = Date()
                nonceLock.unlock()
                issuedNonce = nonce
                stage = .awaitUnlock
                send(["v": 1, "t": "chal", "nonce": nonce, "mac": macId, "name": serviceName], close: false)

            case (.awaitUnlock, "unlock"):
                stage = .finished
                guard let nonce = object["nonce"] as? String,
                      let signature = object["sig"] as? String,
                      let mac = object["mac"] as? String else {
                    fail("malformed")
                    return
                }
                guard mac == macId, nonce == issuedNonce else {
                    noteFailure()
                    fail("bad_challenge", note: "握手对不上，已拒绝")
                    return
                }
                if let lockout = lockedUntil, lockout > Date() {
                    fail("rate_limited", note: "失败次数过多，暂时锁定")
                    return
                }
                guard consumeNonce(nonce) else {
                    noteFailure()
                    fail("nonce_expired_or_used", note: "挑战过期或重复使用")
                    return
                }
                guard verify(signature: signature, nonce: nonce) else {
                    noteFailure()
                    emit("解锁被拒：签名不匹配")
                    fail("bad_signature", note: "配对码不匹配")
                    return
                }
                do {
                    let outcome = try unlocker.unlock(dryRun: dryRun)
                    resetFailures()
                    let elapsed = Int(Date().timeIntervalSince(openedAt) * 1000)
                    emit("解锁成功（\(outcome)，连接到此共 \(elapsed) ms）")
                    record("已解锁这台 Mac", ok: true)
                    send(["v": 1, "t": "result", "ok": true, "reason": outcome], close: true)
                } catch let failure as UnlockFailure {
                    let elapsed = Int(Date().timeIntervalSince(openedAt) * 1000)
                    emit("解锁被拒：\(failure.reason)（\(elapsed) ms）")
                    fail(failure.reason, note: Self.describe(failure.reason))
                } catch {
                    emit("解锁出错：\(error.localizedDescription)")
                    fail("internal_error", note: "内部错误")
                }

            default:
                fail("unexpected_message")
                stage = .finished
            }
        }

        func readMore() {
            if Date() > deadline {
                connection.cancel()
                return
            }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    buffer.append(data)
                    if buffer.count > 8192 {
                        fail("too_large")
                        stage = .finished
                        return
                    }
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = buffer[buffer.startIndex..<newline]
                        buffer.removeSubrange(buffer.startIndex...newline)
                        if !line.isEmpty { handle(Data(line)) }
                        if stage == .finished { return }
                    }
                }
                if isComplete || error != nil {
                    connection.cancel()
                    return
                }
                readMore()
            }
        }

        readMore()
    }

    // MARK: - 校验

    private func verify(signature: String, nonce: String) -> Bool {
        guard let provided = Data(base64Encoded: signature) else { return false }
        let message = Data("UNLAN-V1|\(nonce)|\(macId)".utf8)
        let key = SymmetricKey(data: secret)
        let expected = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
        return constantTimeEquals(provided, expected)
    }

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    private func consumeNonce(_ nonce: String) -> Bool {
        nonceLock.lock()
        defer { nonceLock.unlock() }
        purgeExpiredNoncesLocked()
        guard let issued = liveNonces.removeValue(forKey: nonce) else { return false }
        return Date().timeIntervalSince(issued) <= nonceTTL
    }

    private func resetFailures() {
        nonceLock.lock()
        defer { nonceLock.unlock() }
        failureTimes.removeAll()
        lockoutCount = 0
        lockedUntil = nil
    }

    private func purgeExpiredNoncesLocked() {
        let cutoff = Date().addingTimeInterval(-nonceTTL)
        liveNonces = liveNonces.filter { $0.value > cutoff }
    }

    private func noteFailure() {
        nonceLock.lock()
        defer { nonceLock.unlock() }
        let cutoff = Date().addingTimeInterval(-maxLockoutSeconds)
        failureTimes = failureTimes.filter { $0 > cutoff }
        failureTimes.append(Date())
        if failureTimes.count >= maxFailures {
            lockoutCount += 1
            let seconds = min(baseLockoutSeconds * pow(2, Double(lockoutCount - 1)), maxLockoutSeconds)
            lockedUntil = Date().addingTimeInterval(seconds)
            failureTimes.removeAll()
            emit("失败次数过多，锁定 \(Int(seconds)) 秒")
        }
    }

    // MARK: - 输出

    private func emit(_ message: String) {
        log(message)
        onLog?(message)
    }

    private func record(_ text: String, ok: Bool) {
        onActivity?(Activity(text: text, ok: ok, date: Date()))
    }

    static func describe(_ reason: String) -> String {
        switch reason {
        case "mac_not_locked": return "屏幕没锁，什么也没做"
        case "accessibility_missing": return "缺少辅助功能权限"
        case "password_not_set": return "还没保存登录密码"
        case "secure_input_active": return "处于安全输入状态"
        case "keyboard_event_failed": return "键盘事件发送失败"
        case "bad_signature": return "配对码不匹配"
        case "bad_challenge": return "握手对不上"
        case "nonce_expired_or_used": return "挑战过期或重复使用"
        case "rate_limited": return "失败过多，暂时锁定"
        default: return reason
        }
    }
}

func log(_ message: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    let line = "[\(formatter.string(from: Date()))] \(message)"
    FileHandle.standardError.write(Data((line + "\n").utf8))
}
