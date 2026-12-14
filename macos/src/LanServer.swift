import CryptoKit
import Foundation
import Network

/// 极简协议（每行一个 JSON）：
///   phone -> mac  {"v":1,"t":"hello"}
///   mac -> phone  {"v":1,"t":"chal","nonce":"<b64>","mac":"<uuid>","name":"<主机名>"}
///   phone -> mac  {"v":1,"t":"unlock","nonce":"<b64>","mac":"<uuid>","sig":"<b64 HMAC-SHA256>"}
///   mac -> phone  {"v":1,"t":"result","ok":true/false,"reason":"..."}
/// 签名内容：FINGOLAN-V1|<nonce>|<macId>，密钥是配对码里的 10 字节。
final class LanServer {
    private let port: UInt16
    private let unlocker: Unlocker
    private let dryRun: Bool
    private let secret: Data
    private let macId: String
    private let serviceName: String

    private let queue = DispatchQueue(label: "com.fingolan.server")
    private let nonceLock = NSLock()
    private var liveNonces: [String: Date] = [:]
    private var failureTimes: [Date] = []
    private var lockedUntil: Date?
    private var listener: NWListener?

    private let nonceTTL: TimeInterval = 20
    private let maxFailures = 5
    private let lockoutSeconds: TimeInterval = 60

    init(port: UInt16, dryRun: Bool, unlocker: Unlocker = Unlocker()) {
        self.port = port
        self.dryRun = dryRun
        self.unlocker = unlocker
        self.secret = LocalStore.loadOrCreateSecret()
        self.macId = LocalStore.macId()
        self.serviceName = Host.current().localizedName ?? "Mac"
    }

    func run() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "FingoLAN", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "invalid port \(port)"])
        }
        let listener = try NWListener(using: params, on: nwPort)
        listener.service = NWListener.Service(name: serviceName, type: "_fingolan._tcp")
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                log("listening on tcp/\(self.port) as \"\(self.serviceName)\" (Bonjour _fingolan._tcp)")
                log("macId=\(self.macId) dryRun=\(self.dryRun)")
                if !self.unlocker.isAccessibilityTrusted() {
                    log("WARN: 还没有辅助功能权限，解锁会失败（系统设置 > 隐私与安全性 > 辅助功能 里加上本程序）")
                }
                if PasswordStore.load() == nil {
                    log("WARN: 还没设置登录密码，先执行 fingo-lan set-password")
                }
            case .failed(let error):
                log("listener failed: \(error)")
                exit(1)
            default:
                break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
        dispatchMain()
    }

    // MARK: - 连接处理

    private enum Stage { case awaitHello, awaitUnlock, finished }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        var buffer = Data()
        var stage: Stage = .awaitHello
        var issuedNonce: String?
        let deadline = Date().addingTimeInterval(8)

        func send(_ object: [String: Any], close: Bool) {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
            var line = data
            line.append(0x0A)
            connection.send(content: line, completion: .contentProcessed { _ in
                if close { connection.cancel() }
            })
        }

        func fail(_ reason: String, close: Bool = true) {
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
                    fail("bad_challenge")
                    return
                }
                if let lockout = lockedUntil, lockout > Date() {
                    fail("rate_limited")
                    return
                }
                guard consumeNonce(nonce) else {
                    noteFailure()
                    fail("nonce_expired_or_used")
                    return
                }
                guard verify(signature: signature, nonce: nonce) else {
                    noteFailure()
                    log("unlock refused: bad signature")
                    fail("bad_signature")
                    return
                }
                do {
                    let outcome = try unlocker.unlock(dryRun: dryRun)
                    log("unlock ok (\(outcome))")
                    send(["v": 1, "t": "result", "ok": true, "reason": outcome], close: true)
                } catch let failure as UnlockFailure {
                    log("unlock refused: \(failure.reason)")
                    fail(failure.reason)
                } catch {
                    log("unlock error: \(error)")
                    fail("internal_error")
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
        let message = Data("FINGOLAN-V1|\(nonce)|\(macId)".utf8)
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

    private func purgeExpiredNoncesLocked() {
        let cutoff = Date().addingTimeInterval(-nonceTTL)
        liveNonces = liveNonces.filter { $0.value > cutoff }
    }

    private func noteFailure() {
        nonceLock.lock()
        defer { nonceLock.unlock() }
        let cutoff = Date().addingTimeInterval(-lockoutSeconds)
        failureTimes = failureTimes.filter { $0 > cutoff }
        failureTimes.append(Date())
        if failureTimes.count >= maxFailures {
            lockedUntil = Date().addingTimeInterval(lockoutSeconds)
            failureTimes.removeAll()
            log("too many failures, locked for \(Int(lockoutSeconds))s")
        }
    }
}

func log(_ message: String) {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    let line = "[\(formatter.string(from: Date()))] \(message)"
    FileHandle.standardError.write(Data((line + "\n").utf8))
}
