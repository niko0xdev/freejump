import Foundation
import Security

/// Manages opt-in standalone External MCP Server configuration for Cursor, Claude Desktop,
/// Codex, Windsurf, and other MCP clients.
///
/// Security invariants:
/// - **Off by default** (`enabled == false`).
/// - Stable Unix domain socket at `~/Library/Application Support/FreeJump/external-mcp.sock` (`0600`).
/// - Random 24-byte hex bearer token persisted in macOS Keychain (never in UserDefaults or logs).
/// - Every call routes through `VerifiedActionExecutor` + `ApprovalGate` with `"External MCP"` attribution.
public final class ExternalMCPPreferences: @unchecked Sendable {
    public static let shared = ExternalMCPPreferences()
    public static let enabledKey = "io.github.niko0xdev.freejump.external-mcp.enabled"
    public static let keychainService = "io.github.niko0xdev.freejump.external-mcp"
    public static let keychainAccount = "bearer-token"

    private let defaults: UserDefaults
    private let socketURLOverride: URL?
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, socketURLOverride: URL? = nil) {
        self.defaults = defaults
        self.socketURLOverride = socketURLOverride
    }

    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return defaults.bool(forKey: Self.enabledKey)
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.enabledKey)
        }
    }

    public var socketPath: String {
        if let socketURLOverride { return socketURLOverride.path }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = support.appendingPathComponent("FreeJump", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("external-mcp.sock").path
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public func readOrCreateToken() -> String {
        if let existing = readToken(), !existing.isEmpty {
            return existing
        }
        let fresh = Self.generateToken()
        writeToken(fresh)
        return fresh
    }

    @discardableResult
    public func rotateToken() -> String {
        let fresh = Self.generateToken()
        writeToken(fresh)
        return fresh
    }

    public func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8),
              !str.isEmpty else {
            return nil
        }
        return str
    }

    @discardableResult
    public func writeToken(_ token: String) -> Bool {
        let data = Data(token.utf8)
        let matchQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(matchQuery as CFDictionary)
        var addQuery = matchQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    /// Generates a JSON configuration snippet suitable for Cursor / Claude Desktop / Windsurf.
    public func clientConfigJSON(executablePath: String, token: String? = nil) -> String {
        let resolvedToken = token ?? readOrCreateToken()
        let obj: [String: Any] = [
            "mcpServers": [
                "freejump": [
                    "command": executablePath,
                    "args": ["--external"],
                    "env": [
                        "FREEJUMP_MCP_SOCKET": socketPath,
                        "FREEJUMP_MCP_TOKEN": resolvedToken
                    ]
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// Generates a TOML configuration snippet suitable for OpenAI Codex CLI.
    public func codexConfigTOML(executablePath: String, token: String? = nil) -> String {
        let resolvedToken = token ?? readOrCreateToken()
        return """
        [mcp_servers.freejump]
        command = "\(executablePath)"
        args = ["--external"]

        [mcp_servers.freejump.env]
        FREEJUMP_MCP_SOCKET = "\(socketPath)"
        FREEJUMP_MCP_TOKEN = "\(resolvedToken)"
        """
    }
}

/// Validates a `FreeJumpMCP --external` token file has strict `0600` POSIX permissions.
public enum ExternalMCPTokenFileValidator {
    public static func readSecureToken(atPath path: String) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let perms = attrs[.posixPermissions] as? NSNumber else {
            return nil
        }
        // Reject group/world readable or writable token files.
        guard (perms.intValue & 0o077) == 0 else {
            return nil
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              token.count >= 16 else {
            return nil
        }
        return token
    }
}
