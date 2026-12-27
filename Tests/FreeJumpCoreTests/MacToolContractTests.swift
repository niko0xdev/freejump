import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MacToolContract")
struct MacToolContractTests {
    @Test("Accepts valid calls for all 22 contract tools and pins ToolResourceClass")
    func acceptsValidCalls() throws {
        #expect(try MacToolContractValidator.validate(toolName: "list_scoped_windows", arguments: [:]) == .listScopedWindows)
        #expect(try MacToolContractValidator.validate(toolName: "read_window", arguments: ["window_ref": "win_abcd1234efgh"]) == .readWindow(windowRef: "win_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "focus_window", arguments: ["window_ref": "win_abcd1234efgh"]) == .focusWindow(windowRef: "win_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "press", arguments: ["element_ref": "el_abcd1234efgh"]) == .press(elementRef: "el_abcd1234efgh"))
        #expect(try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": "Hello"]) == .setValue(elementRef: "el_abcd1234efgh", text: "Hello"))
        #expect(try MacToolContractValidator.validate(toolName: "open_app", arguments: ["app_name": "Google Chrome"]) == .openApp(appName: "Google Chrome"))
        #expect(try MacToolContractValidator.validate(toolName: "open_url", arguments: ["url": "https://www.google.com/search?q=BTC", "app_name": "Google Chrome"]) == .openURL(url: "https://www.google.com/search?q=BTC", appName: "Google Chrome"))
        #expect(try MacToolContractValidator.validate(toolName: "capture_screen", arguments: ["max_width": 1280]) == .captureScreen(windowRef: nil, maxWidth: 1280, previousFrameHash: nil))
        #expect(try MacToolContractValidator.validate(toolName: "capture_screen", arguments: ["previous_frame_hash": "ABCDEF0123456789"]) == .captureScreen(windowRef: nil, maxWidth: 1280, previousFrameHash: "abcdef0123456789"))
        #expect(try MacToolContractValidator.validate(toolName: "click", arguments: ["x": 120.5, "y": 300, "button": "left", "clicks": 2]) == .click(x: 120.5, y: 300, button: "left", clicks: 2))
        #expect(try MacToolContractValidator.validate(toolName: "type_text", arguments: ["text": "BTC price", "submit": true]) == .typeText(text: "BTC price", submit: true))
        #expect(try MacToolContractValidator.validate(toolName: "paste_text", arguments: ["text": "Xin chào\nThế giới", "submit": false]) == .pasteText(text: "Xin chào\nThế giới", submit: false))
        #expect(try MacToolContractValidator.validate(toolName: "press_key", arguments: ["combo": "Command+L"]) == .pressKey(combo: "cmd+l"))
        #expect(try MacToolContractValidator.validate(toolName: "scroll", arguments: ["x": 500, "y": 400, "dx": 0, "dy": 360]) == .scroll(x: 500, y: 400, dx: 0, dy: 360))
        #expect(try MacToolContractValidator.validate(toolName: "drag", arguments: ["x1": 100, "y1": 200, "x2": 300, "y2": 400]) == .drag(x1: 100, y1: 200, x2: 300, y2: 400))
        #expect(try MacToolContractValidator.validate(toolName: "move_mouse", arguments: ["x": 250, "y": 150]) == .moveMouse(x: 250, y: 150))
        #expect(try MacToolContractValidator.validate(toolName: "memory_recall", arguments: ["query": "slack shortcut", "app": "Slack"]) == .memoryRecall(query: "slack shortcut", app: "Slack"))
        #expect(try MacToolContractValidator.validate(toolName: "memory_remember", arguments: ["scope": "app", "kind": "tip", "text": "Use cmd+k", "app": "Slack"]) == .memoryRemember(scope: "app", kind: "tip", text: "Use cmd+k", app: "Slack"))
        let samplePlan = #"{"subtasks":[{"id":"s1","title":"Check","instruction":"Read Slack","resourceClass":"background_read","assignedApps":["Slack"],"dependencies":[],"maxSteps":3,"timeoutSeconds":20,"backendHint":"fast_gui"}]}"#
        #expect(try MacToolContractValidator.validate(toolName: "spawn_subtask", arguments: ["plan_json": samplePlan]) == .spawnSubtask(planJSON: samplePlan))
        #expect(try MacToolContractValidator.validate(toolName: "run_shortcut", arguments: ["name": "Morning Check", "input": "ping"]) == .runShortcut(name: "Morning Check", input: "ping"))
        #expect(try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["template_id": "mail_unread_count"]) == .runAppleScript(templateID: "mail_unread_count", path: nil))
        #expect(try MacToolContractValidator.validate(toolName: "safari_read", arguments: ["action": "list_tabs"]) == .safariRead(action: "list_tabs", tabHandle: nil))
        #expect(try MacToolContractValidator.validate(toolName: "safari_navigate", arguments: ["action": "navigate_to_url", "url": "https://example.com"]) == .safariNavigate(action: "navigate_to_url", url: "https://example.com", tabHandle: nil))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_read", arguments: ["port": 9222]) == .chromiumRead(port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_navigate", arguments: ["url": "https://example.com"]) == .chromiumNavigate(url: "https://example.com", port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_webmcp", arguments: ["action": "list"]) == .chromiumWebMCP(action: "list", toolName: nil, argumentsJSON: nil, port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "vault_fill", arguments: ["entry_id": "github", "field": "password", "element_id": 12]) == .vaultFill(entryID: "github", field: "password", elementRef: nil, elementID: 12, submit: false))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_tabs", arguments: ["action": "list"]) == .chromiumTabs(action: "list", url: nil, tabID: nil, port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_act", arguments: ["action": "click", "x": 100, "y": 200]) == .chromiumAct(action: "click", x: 100, y: 200, text: nil, key: nil, acceptDialog: nil, port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "chromium_scrape", arguments: ["mode": "records", "offset": 0]) == .chromiumScrape(mode: "records", offset: 0, maxChars: 6000, port: 9222, host: "127.0.0.1"))
        #expect(try MacToolContractValidator.validate(toolName: "web_search", arguments: ["query": "swift testing", "max_results": 5]) == .webSearch(query: "swift testing", maxResults: 5))
        #expect(try MacToolContractValidator.validate(toolName: "mobile_control", arguments: ["platform": "android", "action": "list_devices"]) == .mobileControl(platform: "android", action: "list_devices", deviceID: nil, target: nil, x: nil, y: nil, x2: nil, y2: nil, text: nil))
        #expect(try MacToolContractValidator.validate(toolName: "invoke_menu", arguments: ["window_ref": "win_abcd1234efgh", "menu_path": ["File", "Save"]]) == .invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["File", "Save"]))
        #expect(try MacToolContractValidator.validate(toolName: "verify_state", arguments: ["window_ref": "win_abcd1234efgh", "expect_contains": "Saved"]) == .verifyState(windowRef: "win_abcd1234efgh", elementRef: nil, expectContains: "Saved", expectNotContains: nil, expectValue: nil))
        #expect(MacToolName.allCases.count == 33)

        let expectedClasses: [MacToolName: ToolResourceClass] = [
            .memoryRecall: .compute,
            .memoryRemember: .compute,
            .spawnSubtask: .compute,
            .runShortcut: .compute,
            .webSearch: .compute,
            .listScopedWindows: .backgroundRead,
            .readWindow: .backgroundRead,
            .captureScreen: .backgroundRead,
            .safariRead: .backgroundRead,
            .chromiumRead: .backgroundRead,
            .chromiumScrape: .backgroundRead,
            .verifyState: .backgroundRead,
            .press: .backgroundWrite,
            .setValue: .backgroundWrite,
            .runAppleScript: .backgroundWrite,
            .safariNavigate: .backgroundWrite,
            .chromiumNavigate: .backgroundWrite,
            .chromiumWebMCP: .backgroundWrite,
            .chromiumTabs: .backgroundWrite,
            .chromiumAct: .backgroundWrite,
            .mobileControl: .backgroundWrite,
            .invokeMenu: .backgroundWrite,
            .focusWindow: .foreground,
            .openApp: .foreground,
            .openURL: .foreground,
            .click: .foreground,
            .typeText: .foreground,
            .pasteText: .foreground,
            .pressKey: .foreground,
            .scroll: .foreground,
            .drag: .foreground,
            .moveMouse: .foreground,
            .vaultFill: .foreground,
        ]
        #expect(Set(expectedClasses.keys) == Set(MacToolName.allCases))
        for (tool, cls) in expectedClasses {
            #expect(tool.resourceClass == cls)
        }
        let defs = MacToolContractValidator.toolDefinitions()
        #expect(defs.count == 33)
        #expect(defs.allSatisfy { ($0["resource_class"] as? String)?.isEmpty == false })
    }

    @Test("Rejects unknown tools, extra fields, bad refs, bad URLs, bad keys, bidi overrides, and control chars")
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
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["script": "do shell script \"id\""])
        }
        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["template_id": "raw_script"])
        }
        #expect(throws: MacToolContractError.missingRequiredField) {
            _ = try MacToolContractValidator.validate(toolName: "run_applescript", arguments: ["template_id": "finder_open_path"])
        }
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "run_shortcut", arguments: ["name": "Test", "shell": "ls"])
        }
        #expect(throws: MacToolContractError.missingRequiredField) {
            _ = try MacToolContractValidator.validate(toolName: "safari_navigate", arguments: ["action": "navigate_to_url"])
        }
        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "safari_read", arguments: ["action": "evaluate_javascript"])
        }
        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "capture_screen", arguments: ["previous_frame_hash": "not-hex!"])
        }
        #expect(throws: MacToolContractError.forbiddenCharacters) {
            _ = try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": "a\u{0007}b"])
        }
        #expect(throws: MacToolContractError.textTooLong) {
            _ = try MacToolContractValidator.validate(toolName: "set_value", arguments: ["element_ref": "el_abcd1234efgh", "text": String(repeating: "x", count: 5000)])
        }
        #expect(throws: MacToolContractError.invalidURL) {
            _ = try MacToolContractValidator.validate(toolName: "open_url", arguments: ["url": "file:///etc/passwd"])
        }
        #expect(throws: MacToolContractError.invalidURL) {
            _ = try MacToolContractValidator.validate(toolName: "open_url", arguments: ["url": "javascript:alert(1)"])
        }
        #expect(throws: MacToolContractError.invalidURL) {
            _ = try MacToolContractValidator.validate(toolName: "open_url", arguments: ["url": "https://user:pass@example.com"])
        }
        #expect(throws: MacToolContractError.invalidKeyCombo) {
            _ = try MacToolContractValidator.validate(toolName: "press_key", arguments: ["combo": "cmd+nonexistent"])
        }
        #expect(throws: MacToolContractError.outOfBounds) {
            _ = try MacToolContractValidator.validate(toolName: "click", arguments: ["x": -10, "y": 50])
        }
        #expect(throws: MacToolContractError.outOfBounds) {
            _ = try MacToolContractValidator.validate(toolName: "scroll", arguments: ["x": 100, "y": 100, "dx": 0, "dy": 5000])
        }
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "memory_recall", arguments: ["query": "hi", "extra": true])
        }
        #expect(throws: MacToolContractError.unexpectedField) {
            _ = try MacToolContractValidator.validate(toolName: "memory_remember", arguments: ["scope": "app", "kind": "tip", "text": "ok", "force": true])
        }
        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "memory_remember", arguments: ["scope": "workspace", "kind": "fact", "text": "ok"])
        }
        #expect(throws: MacToolContractError.textTooLong) {
            _ = try MacToolContractValidator.validate(toolName: "memory_remember", arguments: ["scope": "global", "kind": "fact", "text": String(repeating: "a", count: 141)])
        }
    }

    @Test("Classifies sensitive vs safe GUI actions accurately")
    func sensitivityClassifier() {
        #expect(MacToolContractValidator.isSensitiveAction(call: .openApp(appName: "Google Chrome")) == false)
        #expect(MacToolContractValidator.isSensitiveAction(call: .openURL(url: "https://google.com", appName: "Google Chrome")) == false)
        #expect(MacToolContractValidator.isSensitiveAction(call: .pressKey(combo: "cmd+l")) == false)
        #expect(MacToolContractValidator.isSensitiveAction(call: .pressKey(combo: "cmd+q")) == true)
        #expect(MacToolContractValidator.isSensitiveAction(call: .pressKey(combo: "shift+delete")) == true)
        #expect(MacToolContractValidator.isSensitiveAction(call: .press(elementRef: "el_abcd1234"), elementLabel: "Delete Account") == true)
        #expect(MacToolContractValidator.isSensitiveAction(call: .press(elementRef: "el_abcd1234"), elementLabel: "Thanh toán ngay") == true)
        #expect(MacToolContractValidator.isSensitiveAction(call: .press(elementRef: "el_abcd1234"), elementLabel: "Search") == false)
        #expect(MacToolContractValidator.isSensitiveAction(call: .memoryRemember(scope: "global", kind: "fact", text: "concise", app: nil)) == true)
        #expect(MacToolContractValidator.isSensitiveAction(call: .memoryRemember(scope: "app", kind: "tip", text: "cmd+k", app: "Slack")) == false)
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
