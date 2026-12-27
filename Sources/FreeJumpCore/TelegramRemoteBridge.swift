import Foundation
import Security

public struct TelegramRemoteConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var ownerChatID: Int64?
    public var ownerUsername: String?
    public var botUsername: String?

    public init(
        isEnabled: Bool = false,
        ownerChatID: Int64? = nil,
        ownerUsername: String? = nil,
        botUsername: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.ownerChatID = ownerChatID
        self.ownerUsername = ownerUsername
        self.botUsername = botUsername
    }
}

public enum TelegramCommandDecision: Equatable, Sendable {
    case ignoredUnauthorized
    case pairSucceeded(chatID: Int64)
    case unpaired
    case statusRequested
    case stopRequested
    case busyRejected
    case runTask(prompt: String)
}

/// Keychain-only storage for the Telegram bot token (`io.github.niko0xdev.freejump.telegram`).
public final class TelegramRemotePreferences: @unchecked Sendable {
    public static let shared = TelegramRemotePreferences()
    public static let configKey = "io.github.niko0xdev.freejump.telegram.config"
    public static let keychainService = "io.github.niko0xdev.freejump.telegram"
    public static let tokenAccount = "bot_token"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var config: TelegramRemoteConfig {
        get {
            lock.lock(); defer { lock.unlock() }
            guard let data = defaults.data(forKey: Self.configKey),
                  let decoded = try? JSONDecoder().decode(TelegramRemoteConfig.self, from: data) else {
                return TelegramRemoteConfig()
            }
            return decoded
        }
        set {
            lock.lock(); defer { lock.unlock() }
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Self.configKey)
        }
    }

    public func saveBotToken(_ token: String) {
        let clean = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.tokenAccount
        ]
        SecItemDelete(query as CFDictionary)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return }
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    public func readBotToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &ref) == errSecSuccess,
              let data = ref as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    public func hasBotToken() -> Bool {
        readBotToken() != nil
    }

    public func clearBotToken() {
        saveBotToken("")
    }
}

/// Pure-Swift, fail-closed Telegram remote control bridge.
/// - Bot token lives strictly in macOS Keychain.
/// - Before pairing, ONLY `/pair <6-digit-code>` is accepted; everyone else is silently ignored.
/// - After pairing, ONLY the paired `ownerChatID` is obeyed.
/// - Rejects new tasks cleanly if FreeJump is already busy.
/// - Throttles outbound milestone updates to >= 2s and redacts all secrets before sending.
public actor TelegramRemoteBridge {
    public static let shared = TelegramRemoteBridge()

    private let preferences: TelegramRemotePreferences
    private let session: URLSession
    private var pairingCode: String?
    private var pollTask: Task<Void, Never>?
    private var lastUpdateID: Int64 = 0
    private var lastMilestoneSentAt: Date = .distantPast
    private let milestoneMinInterval: TimeInterval = 2.0

    private var onTask: (@Sendable (String, Int64) async -> Void)?
    private var onStop: (@Sendable () async -> Void)?
    private var isBusyProvider: (@Sendable () async -> Bool)?

    public init(
        preferences: TelegramRemotePreferences = .shared,
        session: URLSession? = nil
    ) {
        self.preferences = preferences
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 35.0
            cfg.timeoutIntervalForResource = 40.0
            self.session = URLSession(configuration: cfg)
        }
    }

    public static func generatePairingCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let number: UInt32
        if status == errSecSuccess {
            number = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        } else {
            number = UInt32.random(in: 0...999_999)
        }
        return String(format: "%06d", number % 1_000_000)
    }

    public func currentPairingCode() -> String? {
        pairingCode
    }

    @discardableResult
    public func rotatePairingCode() -> String {
        let code = Self.generatePairingCode()
        pairingCode = code
        return code
    }

    /// Strict fail-closed authorization check for incoming Telegram messages.
    public func authorizeIncoming(
        chatID: Int64,
        text: String,
        username: String? = nil,
        isBusy: Bool
    ) -> TelegramCommandDecision {
        var cfg = preferences.config
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .ignoredUnauthorized }

        // Case 1: No owner paired yet — accept ONLY exact `/pair <CODE>`.
        guard let ownerID = cfg.ownerChatID else {
            if let expected = pairingCode,
               trimmed == "/pair \(expected)" {
                cfg.ownerChatID = chatID
                cfg.ownerUsername = username
                preferences.config = cfg
                pairingCode = nil
                return .pairSucceeded(chatID: chatID)
            }
            return .ignoredUnauthorized
        }

        // Case 2: Owner already paired — ignore EVERY other chat ID.
        guard chatID == ownerID else {
            return .ignoredUnauthorized
        }

        let lower = trimmed.lowercased()
        if lower == "/status" {
            return .statusRequested
        }
        if lower == "/stop" {
            return .stopRequested
        }
        if lower == "/unpair" {
            cfg.ownerChatID = nil
            cfg.ownerUsername = nil
            preferences.config = cfg
            return .unpaired
        }
        if isBusy {
            return .busyRejected
        }
        return .runTask(prompt: trimmed)
    }

    public func disconnect() {
        stopPolling()
        var cfg = preferences.config
        cfg.ownerChatID = nil
        cfg.ownerUsername = nil
        cfg.isEnabled = false
        preferences.config = cfg
        pairingCode = nil
    }

    public func configureHandlers(
        isBusy: @escaping @Sendable () async -> Bool,
        onTask: @escaping @Sendable (String, Int64) async -> Void,
        onStop: @escaping @Sendable () async -> Void
    ) {
        self.isBusyProvider = isBusy
        self.onTask = onTask
        self.onStop = onStop
    }

    public func startPollingIfConfigured() {
        stopPolling()
        let cfg = preferences.config
        guard cfg.isEnabled, let token = preferences.readBotToken(), !token.isEmpty else {
            return
        }
        if cfg.ownerChatID == nil && pairingCode == nil {
            pairingCode = Self.generatePairingCode()
        }
        pollTask = Task { [weak self] in
            await self?.runPollLoop(token: token)
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func sendMilestone(chatID: Int64, text: String, force: Bool = false) async {
        let now = Date()
        if !force && now.timeIntervalSince(lastMilestoneSentAt) < milestoneMinInterval {
            return
        }
        lastMilestoneSentAt = now
        await sendReply(chatID: chatID, text: text)
    }

    public func sendReply(chatID: Int64, text: String) async {
        guard let token = preferences.readBotToken(), !token.isEmpty else { return }
        let safeText = String(SecretRedactor.redactPatterns(VaultValueRedactor.shared.redact(text)).prefix(3800))
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage"),
              url.scheme?.lowercased() == "https" else {
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["chat_id": chatID, "text": safeText]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: req)
    }

    private func runPollLoop(token: String) async {
        while !Task.isCancelled {
            guard var comps = URLComponents(string: "https://api.telegram.org/bot\(token)/getUpdates") else {
                break
            }
            comps.queryItems = [
                URLQueryItem(name: "timeout", value: "25"),
                URLQueryItem(name: "offset", value: String(lastUpdateID + 1))
            ]
            guard let url = comps.url, url.scheme?.lowercased() == "https" else { break }

            do {
                let (data, resp) = try await session.data(from: url)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let updates = json["result"] as? [[String: Any]] else {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    continue
                }
                for update in updates {
                    if let uid = update["update_id"] as? Int64 {
                        lastUpdateID = max(lastUpdateID, uid)
                    } else if let uid = update["update_id"] as? Int {
                        lastUpdateID = max(lastUpdateID, Int64(uid))
                    }
                    guard let message = update["message"] as? [String: Any],
                          let chat = message["chat"] as? [String: Any],
                          let rawChatID = (chat["id"] as? Int64) ?? (chat["id"] as? Int).map(Int64.init),
                          let text = message["text"] as? String else {
                        continue
                    }
                    let from = message["from"] as? [String: Any]
                    let username = from?["username"] as? String
                    let busy = await isBusyProvider?() ?? false
                    let decision = authorizeIncoming(chatID: rawChatID, text: text, username: username, isBusy: busy)
                    await handleDecision(decision, chatID: rawChatID)
                }
            } catch {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func handleDecision(_ decision: TelegramCommandDecision, chatID: Int64) async {
        switch decision {
        case .ignoredUnauthorized:
            break
        case .pairSucceeded:
            await sendReply(chatID: chatID, text: "Paired with FreeJump. Send a task anytime, /status to check, /stop to cancel, or /unpair to disconnect.")
        case .unpaired:
            await sendReply(chatID: chatID, text: "Unpaired from FreeJump.")
        case .statusRequested:
            let busy = await isBusyProvider?() ?? false
            await sendReply(chatID: chatID, text: busy ? "FreeJump is currently running a task." : "FreeJump is idle and ready.")
        case .stopRequested:
            await onStop?()
            await sendReply(chatID: chatID, text: "Stop signal sent to FreeJump.")
        case .busyRejected:
            await sendReply(chatID: chatID, text: "FreeJump is busy with another task. Please try again when it finishes.")
        case .runTask(let prompt):
            await sendReply(chatID: chatID, text: "Running task on FreeJump...")
            await onTask?(prompt, chatID)
        }
    }
}
