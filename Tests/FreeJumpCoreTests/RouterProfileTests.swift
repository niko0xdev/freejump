import Foundation
import Testing
@testable import FreeJumpCore

@Suite("RouterProfile")
struct RouterProfileTests {
    @Test("Allows HTTPS and loopback HTTP, rejects unsafe URLs")
    func urlValidation() {
        let valid: [String] = [
            "https://router.example.com",
            "https://router.example.com:8443/v1",
            "http://127.0.0.1:8080",
            "http://localhost:11434/v1",
            "http://[::1]:9000",
            "HTTP://LOCALHOST:3000"
        ]
        for raw in valid {
            let profile = RouterProfileV2(
                name: "Test",
                protocolKind: .openAIChatCompletions,
                baseURLString: raw,
                model: "gpt-4.1",
                authMode: .none
            )
            #expect((try? profile.validatedURL()) != nil, "Expected valid URL: \(raw)")
        }

        let invalid: [(String, RouterProfileValidationError)] = [
            ("", .invalidURL),
            ("ftp://router.example.com", .unsupportedScheme),
            ("file:///tmp/router", .unsupportedScheme),
            ("http://router.example.com", .nonLoopbackHTTP),
            ("http://192.168.1.10:8080", .nonLoopbackHTTP),
            ("http://127.0.0.2:8080", .nonLoopbackHTTP),
            ("https://user:pass@router.example.com", .userInfoForbidden),
            ("https://user@router.example.com", .userInfoForbidden),
            ("https://router.example.com?key=abc", .queryForbidden),
            ("https://router.example.com?", .queryForbidden),
            ("https://router.example.com#frag", .fragmentForbidden),
            ("https://router.example.com#", .fragmentForbidden),
            ("https://", .missingHost)
        ]
        for (raw, expected) in invalid {
            let profile = RouterProfileV2(
                name: "Test",
                protocolKind: .openAIChatCompletions,
                baseURLString: raw,
                model: "gpt-4.1",
                authMode: .none
            )
            do {
                _ = try profile.validatedURL()
                Issue.record("Expected error \(expected) for URL \(raw)")
            } catch let error as RouterProfileValidationError {
                #expect(error == expected, "URL \(raw): got \(error), expected \(expected)")
            } catch {
                Issue.record("Unexpected error \(error) for URL \(raw)")
            }
        }
    }

    @Test("Validates auth mode and secret combinations")
    func secretValidation() {
        let base = RouterProfileV2(
            name: "Local",
            protocolKind: .openAIChatCompletions,
            baseURLString: "http://127.0.0.1:8080",
            model: "local-model",
            authMode: .none
        )
        #expect((try? base.validate(secret: "")) != nil)
        #expect(throws: RouterProfileValidationError.unexpectedSecret) {
            try base.validate(secret: "should-not-be-here")
        }

        var bearer = base
        bearer.authMode = .bearer
        #expect(throws: RouterProfileValidationError.missingSecret) {
            try bearer.validate(secret: "")
        }
        #expect(throws: RouterProfileValidationError.invalidSecretCharacters) {
            try bearer.validate(secret: "bad secret with space")
        }
        #expect(throws: RouterProfileValidationError.secretTooLong) {
            try bearer.validate(secret: String(repeating: "a", count: 4097))
        }
        #expect((try? bearer.validate(secret: "sk-valid-token_123")) != nil)
    }

    @Test("Protocol compatibility matrix enforces adapter support")
    func compatibilityMatrix() {
        let anthropic = RouterProfileV2(
            name: "Claude Router",
            protocolKind: .anthropicMessages,
            baseURLString: "https://router.example.com",
            model: "claude-sonnet-4-6",
            authMode: .apiKey
        )
        #expect((try? anthropic.validate(secret: "k", for: .claudeCode)) != nil)
        #expect(throws: RouterProfileValidationError.incompatibleProtocol) {
            try anthropic.validate(secret: "k", for: .codex)
        }
        #expect((try? anthropic.validate(secret: "k", for: .openCode)) != nil)
        #expect((try? anthropic.validate(secret: "k", for: .pi)) != nil)

        var responses = anthropic
        responses.protocolKind = .openAIResponses
        #expect(throws: RouterProfileValidationError.incompatibleProtocol) {
            try responses.validate(secret: "k", for: .claudeCode)
        }
        #expect((try? responses.validate(secret: "k", for: .codex)) != nil)
    }

    @Test("Exported diagnostics never contain secrets or prompts")
    func redactedDiagnostics() {
        let secret = "sk-super-secret-value-999"
        let profile = RouterProfileV2(
            name: "Prod Router",
            protocolKind: .anthropicMessages,
            baseURLString: "https://router.example.com",
            model: "claude-sonnet-4-6",
            authMode: .bearer
        )
        let exported = RouterProfileV2.exportDiagnosticsJSON(
            profiles: [profile],
            accessibilityTrusted: false
        )
        #expect(!exported.contains(secret))
        #expect(exported.contains("router.example.com"))
        #expect(exported.contains("redacted"))

        var redactor = SecretRedactor(secret: secret)
        let first = redactor.ingest("hello sk-super-")
        let second = redactor.ingest("secret-value-999 world")
        let rest = redactor.flush()
        let combined = first + second + rest
        #expect(!combined.contains(secret))
        #expect(combined == "hello [REDACTED] world")
    }

    @Test("Legacy router profile migrates cleanly to v0.4 defaults key")
    func legacyMigration() {
        let suiteName = "freejump-migration-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacy: [String: String] = [
            "executablePath": "/opt/homebrew/bin/claude",
            "baseURL": "https://legacy.example.com",
            "model": "claude-sonnet-4-6",
            "auth": "apiKey"
        ]
        defaults.set(try! JSONEncoder().encode(legacy), forKey: RouterProfileStore.legacyProfileDefaultsKey)

        let migrated = RouterProfileStore.loadProfiles(defaults: defaults, credentials: nil, migrateLegacy: true)
        #expect(migrated.count == 1)
        #expect(migrated[0].baseURLString == "https://legacy.example.com")
        #expect(migrated[0].authMode == .apiKey)
        #expect(migrated[0].protocolKind == .anthropicMessages)
        #expect(defaults.bool(forKey: RouterProfileStore.migrationFlagKey))
    }

    @Test("CLI default profile validates for all agents with no URL, model, or secret")
    func cliDefaultValidatesEveryAgent() {
        let profile = RouterProfileV2.cliDefault(permissionMode: .ask)
        #expect(profile.isCLIDefault == true)
        for kind in AgentKind.allCases {
            #expect((try? profile.validate(secret: "", for: kind)) != nil, "Expected cliDefault valid for \(kind)")
        }
    }
}
