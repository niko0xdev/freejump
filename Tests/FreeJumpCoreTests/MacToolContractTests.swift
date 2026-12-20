import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MacToolContract")
struct MacToolContractTests {
    @Test("Accepts valid calls for all 5 contract tools")
    func acceptsValidCalls() throws {
        #expect(try MacToolContractValidator.validate(toolName: "list_scoped_windows", arguments: [:]) == .listScopedWindows)
        #expect(try MacToolContractValidator.validate(toolName: "read_window", arguments: ["window_ref": "win_abcd1234efgh"]) == .readWindow(windowRef: "win_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "focus_window", arguments: ["window_ref": "win_abcd1234efgh"]) == .focusWindow(windowRef: "win_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "press", arguments: ["element_ref": "el_abcd1234efgh"]) == .press(elementRef: "el_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": "Hello"]) == .setValue(elementRef: "el_abcd1234efgh", text: "Hello"))
    }

    @Test("Rejects unknown tools, extra fields, bad refs, bidi overrides, and control chars")
    func rejectsInvalidCalls() {
        #expect(throws: MacToolContractError.unknownTool) {
            _ = try MacToolContractValidator.validate(toolName: "click_at_xy", arguments: [:])
        }
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "list_scoped_windows", arguments: ["extra": 1])
        }
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "press", arguments: ["element_ref": "el_abcd1234efgh", "force": true])
        }
        #expect(throws: MacToolContractError.invalidRefFormat) {
            _ = try MacToolContractValidator.validate(toolName: "read_window", arguments: ["window_ref": "12345"])
        }
        #expect(throws: MacToolContractError.forbiddenCharacters) {
            _ = try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": "safe\u{202E}evil"])
        }
        #expect(throws: MacToolContractError.forbiddenCharacters) {
            _ = try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": "a\u{0007}b"])
        }
        #expect(throws: MacToolContractError.textTooLong) {
            _ = try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": String(repeating: "x", count: 5000)])
        }
    }

    @Test("Checked-in JSON schemas exist for every tool")
    func schemasExistInContractsDirectory() {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        for tool in MacToolName.allCases {
            let schemaURL = root.appendingPathComponent("contracts/\(tool.rawValue).schema.json")
            #expect(FileManager.default.fileExists(atPath: schemaURL.path), "Missing schema \(schemaURL.path)")
        }
    }
}
