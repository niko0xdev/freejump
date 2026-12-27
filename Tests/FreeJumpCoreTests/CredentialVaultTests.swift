import Foundation
import Testing
@testable import FreeJumpCore

@Suite("CredentialVault")
struct CredentialVaultTests {
    @Test("Vault stores metadata only on disk and prompt block never exposes secret values")
    func zeroExposurePromptBlock() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fj-vault-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = InMemoryCredentialVaultStore()
        let vault = CredentialVault(indexURL: tmp, secretStore: store)

        let entry = try await vault.upsertEntry(
            id: "github",
            label: "GitHub",
            domainOrApp: "github.com",
            fieldValues: ["username": "octocat", "password": "SuperSecretPassword!99"]
        )
        #expect(entry.fields == ["password", "username"])

        // Disk index must never contain the secret value.
        let diskText = try String(contentsOf: tmp, encoding: .utf8)
        #expect(!diskText.contains("SuperSecretPassword!99"))
        #expect(!diskText.contains("octocat"))

        // Prompt block must contain metadata only.
        let prompt = await vault.promptBlock(matchingApp: "Google Chrome", url: "https://github.com/login")
        #expect(prompt != nil)
        #expect(prompt!.contains("github"))
        #expect(!prompt!.contains("SuperSecretPassword!99"))
        #expect(!prompt!.contains("octocat"))

        // Secret is readable via explicit API and redacted by VaultValueRedactor.
        let secret = await vault.readSecret(entryID: "github", field: "password")
        #expect(secret == "SuperSecretPassword!99")

        let redactor = VaultValueRedactor()
        redactor.record(secret: "SuperSecretPassword!99")
        #expect(redactor.redact("typed SuperSecretPassword!99 into box") == "typed [VAULT] into box")

        await vault.deleteEntry(id: "github")
        #expect(await vault.entry(id: "github") == nil)
    }

    @Test("vault_fill is always classified as sensitive requiring explicit approval")
    func vaultFillAlwaysSensitive() {
        let call = ValidatedMacToolCall.vaultFill(entryID: "github", field: "password", elementRef: nil, elementID: 12, submit: false)
        #expect(MacToolContractValidator.isSensitiveAction(call: call) == true)
        let cls = IrreversibleActionClassifier.classify(call: call)
        #expect(cls?.category == .accountOrSecurity)
    }

    @Test("PIN keypad matcher locates digit buttons including phone-letter labels")
    func pinKeypadMatching() {
        let els = [
            ActionableElement(id: 1, role: "AXButton", label: "1", centerX: 50, centerY: 50, width: 40, height: 40),
            ActionableElement(id: 2, role: "AXButton", label: "2 ABC", centerX: 100, centerY: 50, width: 40, height: 40),
            ActionableElement(id: 3, role: "AXButton", label: "3 DEF", centerX: 150, centerY: 50, width: 40, height: 40),
            ActionableElement(id: 4, role: "AXButton", label: "0 +", centerX: 100, centerY: 150, width: 40, height: 40)
        ]
        let snap = ActionableElementSnapshot(appName: "Test", windowTitle: "PIN", elements: els)
        let matched = CredentialVault.findPINKeyElements(for: "2013", in: snap)
        #expect(matched?.map(\.id) == [2, 4, 1, 3])
        #expect(CredentialVault.findPINKeyElements(for: "9999", in: snap) == nil)
    }

    @Test("FastGUICommandParser parses vault_fill commands")
    func parserVaultFill() {
        var parser = FastGUICommandParser()
        let cmds = parser.consume("vault_fill #12 \"github\" \"password\" submit\n")
        #expect(cmds == [.vaultFill(elementID: 12, entryID: "github", field: "password", submit: true)])
    }
}
