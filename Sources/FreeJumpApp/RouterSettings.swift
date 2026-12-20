import Foundation
import Security
import SwiftUI
import FreeJumpCore

struct SavedRouter: Codable, Equatable {
    var executablePath = "/opt/homebrew/bin/claude"
    var baseURL = ""
    var model = ""
    var auth = "bearer"

    static let localAccount = "router-token"
    static let keychainService = "dev.freejump.router"
    static let preferencesKey = "dev.freejump.router-profile"
    static let profileDecodeError = "Không thể đọc cấu hình router."

    var profile: RouterProfile? {
        guard let u = URLComponents(string: baseURL), u.scheme?.lowercased() == "https",
              let host = u.host, !host.isEmpty, u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil, let url = u.url,
              !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              executablePath.hasPrefix("/") else { return nil }
        return RouterProfile(executablePath: executablePath, baseURL: url, model: model,
                             authMode: auth == "apiKey" ? .apiKey : .bearer)
    }

    static func load() -> SavedRouter {
        guard let data = UserDefaults.standard.data(forKey: preferencesKey),
              let p = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return p
    }

    func save(secret: String) throws {
        guard profile != nil else { throw CredentialError.invalidProfile }
        let old = Self.load()
        let credentialScopeChanged = old.baseURL != baseURL || old.auth != auth
        if !secret.isEmpty {
            try RouterCredential.write(secret, credentialScope: credentialScope)
        } else if credentialScopeChanged || (try? RouterCredential.read(credentialScope: credentialScope)) == nil {
            throw CredentialError.missingToken
        }
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: Self.preferencesKey)
        if credentialScopeChanged { RouterCredential.remove(credentialScope: old.credentialScope) }
    }

    var credentialScope: String { "\(auth)|\(baseURL)" }
}

enum CredentialError: LocalizedError {
    case invalidProfile, missingToken, keychain

    var errorDescription: String? {
        switch self {
        case .invalidProfile: return "Nhập URL HTTPS, model và đường dẫn tuyệt đối đến Claude Code."
        case .missingToken: return "Nhập token dành riêng cho router này."
        case .keychain: return "Không thể truy cập token trong macOS Keychain."
        }
    }
}

enum RouterCredential {
    private static func query(_ scope: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: SavedRouter.keychainService,
         kSecAttrAccount as String: scope]
    }

    static func read(credentialScope: String) throws -> String {
        var query = query(credentialScope)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status != errSecItemNotFound else { throw CredentialError.missingToken }
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw CredentialError.keychain
        }
        return text
    }

    static func write(_ secret: String, credentialScope: String) throws {
        guard !secret.isEmpty, !secret.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw CredentialError.missingToken }
        let q = query(credentialScope)
        let value = [kSecValueData as String: Data(secret.utf8)]
        let status = SecItemUpdate(q as CFDictionary, value as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound,
              SecItemAdd(q.merging(value) { _, new in new } as CFDictionary, nil) == errSecSuccess
        else { throw CredentialError.keychain }
    }

    static func remove(credentialScope: String) {
        _ = SecItemDelete(query(credentialScope) as CFDictionary)
    }
}

struct RouterSettings: View {
    @State var profile: SavedRouter
    @State private var secret = ""
    @State private var error: String?
    let onSaved: (SavedRouter) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Kết nối Claude Code").font(.title2.bold())
            Text("Tin nhắn đi qua router bạn chọn. Không gửi token trong chat.").foregroundStyle(.secondary)
            Form {
                TextField("Claude CLI", text: $profile.executablePath)
                TextField("URL HTTPS", text: $profile.baseURL, prompt: Text("https://router.example"))
                TextField("Model", text: $profile.model)
                Picker("Kiểu token", selection: $profile.auth) {
                    Text("Bearer").tag("bearer")
                    Text("x-api-key").tag("apiKey")
                }
                SecureField("Token router", text: $secret)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Hủy", action: onClose)
                Button("Lưu cấu hình") {
                    do {
                        try profile.save(secret: secret)
                        secret = ""
                        onSaved(profile)
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 530)
    }
}
