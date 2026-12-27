import Darwin
import Foundation
import Security

/// Metadata-only entry for the Keychain-backed credential vault.
/// Secret values are NEVER stored in this struct or written to JSON on disk.
public struct CredentialVaultEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let domainOrApp: String
    public let fields: [String]
    public let createdAt: Date

    public init(
        id: String,
        label: String,
        domainOrApp: String,
        fields: [String],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.domainOrApp = domainOrApp
        self.fields = fields
        self.createdAt = createdAt
    }
}

public enum CredentialVaultError: Error, Equatable, Sendable {
    case invalidEntryID
    case invalidField
    case entryNotFound(String)
    case fieldNotFound(String)
    case keychainFailure(Int32)
}

/// Abstract secret storage backend (macOS Keychain in production, in-memory in tests).
public protocol CredentialSecretStore: Sendable {
    func write(secret: String, entryID: String, field: String) throws
    func read(entryID: String, field: String) -> String?
    func delete(entryID: String, field: String)
}

/// Production macOS Keychain secret store (`io.github.niko0xdev.freejump.vault`).
public struct KeychainCredentialVaultStore: CredentialSecretStore {
    public static let defaultService = "io.github.niko0xdev.freejump.vault"
    public let service: String

    public init(service: String = KeychainCredentialVaultStore.defaultService) {
        self.service = service
    }

    private func account(entryID: String, field: String) -> String {
        "\(entryID)::\(field)"
    }

    public func write(secret: String, entryID: String, field: String) throws {
        let acct = account(entryID: entryID, field: field)
        guard let data = secret.data(using: .utf8) else {
            throw CredentialVaultError.invalidField
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw CredentialVaultError.keychainFailure(status)
        }
    }

    public func read(entryID: String, field: String) -> String? {
        let acct = account(entryID: entryID, field: field)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var ref: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        guard status == errSecSuccess,
              let data = ref as? Data,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    public func delete(entryID: String, field: String) {
        let acct = account(entryID: entryID, field: field)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: acct
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Deterministic in-memory secret store for unit tests.
public final class InMemoryCredentialVaultStore: CredentialSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func write(secret: String, entryID: String, field: String) throws {
        lock.lock()
        storage["\(entryID)::\(field)"] = secret
        lock.unlock()
    }

    public func read(entryID: String, field: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage["\(entryID)::\(field)"]
    }

    public func delete(entryID: String, field: String) {
        lock.lock()
        storage.removeValue(forKey: "\(entryID)::\(field)")
        lock.unlock()
    }
}

/// Turn-scoped redactor ensuring filled vault values never echo back into LLM prompts,
/// observations, logs, or chat transcripts.
public final class VaultValueRedactor: @unchecked Sendable {
    public static let shared = VaultValueRedactor()
    public static let placeholder = "[VAULT]"

    private let lock = NSLock()
    private var secrets: [String] = []

    public init() {}

    public func record(secret: String) {
        guard secret.count >= 3 else { return }
        lock.lock()
        if !secrets.contains(secret) {
            secrets.append(secret)
            // Replace longer secrets first to avoid partial leftover fragments.
            secrets.sort { $0.count > $1.count }
        }
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        secrets.removeAll()
        lock.unlock()
    }

    public func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        lock.lock()
        let active = secrets
        lock.unlock()
        guard !active.isEmpty else { return text }
        var out = text
        for value in active {
            if out.contains(value) {
                out = out.replacingOccurrences(of: value, with: Self.placeholder)
            }
        }
        return out
    }
}

/// Zero-exposure Keychain-backed credential vault.
/// Stores ONLY metadata (`id`, `label`, `domainOrApp`, `fields`) in `vault-index.json` (`0600`).
/// Secret values reside solely in macOS Keychain and are never placed into model prompts.
public actor CredentialVault {
    public static let shared = CredentialVault()

    private let indexURL: URL
    private let secretStore: any CredentialSecretStore
    private var entries: [CredentialVaultEntry]

    public init(
        indexURL: URL? = nil,
        secretStore: any CredentialSecretStore = KeychainCredentialVaultStore()
    ) {
        let resolvedURL = indexURL ?? Self.defaultIndexURL()
        self.indexURL = resolvedURL
        self.secretStore = secretStore
        self.entries = Self.loadIndex(from: resolvedURL)
    }

    public static func defaultIndexURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("FreeJump/vault-index.json")
    }

    public static func isValidIdentifier(_ raw: String) -> Bool {
        raw.range(of: "^[a-zA-Z0-9._-]{1,64}$", options: .regularExpression) != nil
    }

    public func listEntries() -> [CredentialVaultEntry] {
        entries.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    public func entry(id: String) -> CredentialVaultEntry? {
        entries.first { $0.id.lowercased() == id.lowercased() }
    }

    public func entriesMatching(
        appName: String,
        windowTitle: String = "",
        url: String? = nil
    ) -> [CredentialVaultEntry] {
        let haystack = [appName, windowTitle, url ?? ""]
            .joined(separator: " ")
            .lowercased()
        let host = url.flatMap { URL(string: $0)?.host?.lowercased() }
        return listEntries().filter { entry in
            let target = entry.domainOrApp.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !target.isEmpty else { return false }
            if let host, host == target || host.hasSuffix("." + target) {
                return true
            }
            return haystack.contains(target) || entry.label.lowercased().contains(target)
        }
    }

    @discardableResult
    public func upsertEntry(
        id: String,
        label: String,
        domainOrApp: String,
        fieldValues: [String: String]
    ) throws -> CredentialVaultEntry {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidIdentifier(cleanID) else {
            throw CredentialVaultError.invalidEntryID
        }
        let cleanLabel = ElementTextHygiene.clean(label, maxLength: 80)
        let cleanDomain = ElementTextHygiene.clean(domainOrApp, maxLength: 120)
        var savedFields: [String] = []

        for (rawKey, value) in fieldValues {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isValidIdentifier(key), !value.isEmpty else {
                throw CredentialVaultError.invalidField
            }
            try secretStore.write(secret: value, entryID: cleanID, field: key)
            savedFields.append(key)
        }

        // Preserve any previously saved fields if caller updated only a subset.
        if let existing = entries.first(where: { $0.id.lowercased() == cleanID.lowercased() }) {
            for oldField in existing.fields where !savedFields.contains(oldField) {
                savedFields.append(oldField)
            }
        }
        savedFields.sort()

        let updated = CredentialVaultEntry(
            id: cleanID,
            label: cleanLabel.isEmpty ? cleanID : cleanLabel,
            domainOrApp: cleanDomain,
            fields: savedFields
        )
        entries.removeAll { $0.id.lowercased() == cleanID.lowercased() }
        entries.append(updated)
        saveIndex()
        return updated
    }

    public func deleteEntry(id: String) {
        guard let existing = entry(id: id) else { return }
        for field in existing.fields {
            secretStore.delete(entryID: existing.id, field: field)
        }
        entries.removeAll { $0.id.lowercased() == existing.id.lowercased() }
        saveIndex()
    }

    public func readSecret(entryID: String, field: String) -> String? {
        guard let existing = entry(id: entryID) else { return nil }
        let normalizedField = field.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard existing.fields.contains(normalizedField) else { return nil }
        return secretStore.read(entryID: existing.id, field: normalizedField)
    }

    /// Renders a metadata-only `<vault_entries>` prompt block containing ZERO secret values.
    public func promptBlock(
        matchingApp appName: String,
        windowTitle: String = "",
        url: String? = nil
    ) -> String? {
        let matched = entriesMatching(appName: appName, windowTitle: windowTitle, url: url)
        guard !matched.isEmpty else { return nil }
        let lines = matched.map { entry in
            "- entry_id=\"\(entry.id)\" label=\"\(entry.label)\" domain_or_app=\"\(entry.domainOrApp)\" fields=[\(entry.fields.joined(separator: ","))]"
        }
        return "<vault_entries>\nUse vault_fill #N \"<entry_id>\" \"<field>\" (or vault_fill \"<entry_id>\" \"<field>\" for PIN pads). Secret values are NEVER shown to you and require user confirmation:\n" + lines.joined(separator: "\n") + "\n</vault_entries>"
    }

    /// Matches PIN keypad digit buttons (e.g. `"2"`, `"2 ABC"`, `"0 +"`) in an element snapshot
    /// without logging or printing the digit values.
    public static func findPINKeyElements(
        for digits: String,
        in snapshot: ActionableElementSnapshot
    ) -> [ActionableElement]? {
        let clean = digits.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        let pattern = #"^\s*([0-9])(?:[\s,]+[A-Za-z+][A-Za-z+ ]{0,8})?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }

        var byDigit: [Character: ActionableElement] = [:]
        for el in snapshot.elements where el.role == "AXButton" || el.role == "AXKey" {
            let text = el.label
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  let digitRange = Range(match.range(at: 1), in: text),
                  let digitChar = text[digitRange].first else {
                continue
            }
            if byDigit[digitChar] == nil {
                byDigit[digitChar] = el
            }
        }

        var sequence: [ActionableElement] = []
        sequence.reserveCapacity(clean.count)
        for ch in clean {
            guard let el = byDigit[ch] else { return nil }
            sequence.append(el)
        }
        return sequence
    }

    private static func loadIndex(from url: URL) -> [CredentialVaultEntry] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([CredentialVaultEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveIndex() {
        let dir = indexURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: indexURL, options: .atomic)
        _ = chmod(indexURL.path, 0o600)
    }
}
