import Foundation
import Testing
@testable import FreeJumpCore

private final class CuaParityFakeWindowDriver: WindowScopeDriver, @unchecked Sendable {
    var isTrusted: Bool = true
    let token = UUID()
    let identity: NativeWindowIdentity
    var nodes: [RawAXElementEntry]

    init(pid: pid_t = 9001, appName: String = "TextEdit", title: String = "Doc A", nodes: [RawAXElementEntry]) {
        self.identity = NativeWindowIdentity(pid: pid, launchDate: Date(timeIntervalSince1970: 100), windowIndexFallback: 0, appName: appName, title: title, bundleIdentifier: "com.apple.TextEdit")
        self.nodes = nodes
    }

    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] { [(token, identity)] }
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool { token == self.token }
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        (nodes, false)
    }
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome { .verified(detail: "pressed") }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome { .verified(detail: "set") }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome { .verified(detail: "focused") }
}

private final class CuaParityFakeGUIDriver: MacGUIDriver, @unchecked Sendable {
    var isAccessibilityTrusted: Bool { true }
    var isScreenCaptureGranted: Bool { false }
    var invokedMenus: [(pid: pid_t, path: [String])] = []

    func frontmostAppInfo() -> (appName: String, bundleIdentifier: String?, windowTitle: String) { ("TextEdit", "com.apple.TextEdit", "Doc B") }
    func openApp(name: String) -> VerifiedActionOutcome { .verified(detail: "opened") }
    func openURL(_ url: URL, appName: String?) -> VerifiedActionOutcome { .verified(detail: "url") }
    func captureScreen(windowPID: pid_t?, maxWidth: Int) async -> Result<ScreenCaptureResult, MacGUIError> { .failure(.screenRecordingDenied) }
    func click(x: Double, y: Double, button: String, clicks: Int) -> VerifiedActionOutcome { .verified(detail: "click") }
    func typeText(_ text: String, submit: Bool) -> VerifiedActionOutcome { .verified(detail: "type") }
    func pressKey(combo: String) -> VerifiedActionOutcome { .verified(detail: "key") }
    func scroll(x: Double, y: Double, dx: Int, dy: Int) -> VerifiedActionOutcome { .verified(detail: "scroll") }
    func invokeMenu(pid: pid_t, menuPath: [String]) -> VerifiedActionOutcome {
        invokedMenus.append((pid, menuPath))
        return .verified(detail: "Invoked \(menuPath.joined(separator: " → "))")
    }
}

@Suite("CuaParityBackground")
struct CuaParityBackgroundTests {
    @Test("read_window supports query filtering and changes_only incremental diffs")
    func readWindowQueryAndDiff() throws {
        let btnSave = RawAXElementEntry(role: "AXButton", label: "Save Document", value: nil, isEnabled: true, isSecure: false, isSettable: false, actions: ["AXPress"], depth: 1)
        let fieldBody = RawAXElementEntry(role: "AXTextArea", label: "Body", value: "hello", isEnabled: true, isSecure: false, isSettable: true, actions: [], depth: 1)
        let driver = CuaParityFakeWindowDriver(nodes: [btnSave, fieldBody])
        let scope = WindowScopeManager(driver: driver)
        let ref = scope.refreshAvailableWindows()[0].windowRef
        scope.setScopedWindows([ref])

        let qRead = try scope.readWindowFiltered(windowRef: ref, query: "save", changesOnly: false)
        #expect(qRead.snapshot.nodes.count == 1)
        #expect(qRead.snapshot.nodes[0].label == "Save Document")
        #expect(qRead.totalNodes == 2)

        // Second read with no change reports unchanged.
        let baselineRef = try scope.readWindowFiltered(windowRef: ref, query: nil, changesOnly: false).snapshot.nodes[0].elementRef
        let sameRead = try scope.readWindowFiltered(windowRef: ref, query: nil, changesOnly: true)
        #expect(sameRead.unchanged == true)
        #expect(sameRead.snapshot.nodes.isEmpty)
        #expect(sameRead.sinceSnapshotID != nil)
        // Prior element_ref MUST remain valid after an unchanged diff check!
        #expect((try? scope.resolveElement(elementRef: baselineRef, requireNonSecure: false)) != nil)

        // Modify node value -> diff returns only changed node.
        driver.nodes = [
            btnSave,
            RawAXElementEntry(role: "AXTextArea", label: "Body", value: "updated text", isEnabled: true, isSecure: false, isSettable: true, actions: [], depth: 1)
        ]
        let diffRead = try scope.readWindowFiltered(windowRef: ref, query: nil, changesOnly: true)
        #expect(diffRead.unchanged == false)
        #expect(diffRead.snapshot.nodes.count == 1)
        #expect(diffRead.snapshot.nodes[0].value == "updated text")
        #expect(diffRead.removedCount == 1) // old signature removed, new added
    }

    @Test("invoke_menu validates paths, classifies destructive menus, and executes in background")
    func invokeMenuValidationAndExecution() async throws {
        // Destructive menu items require approval even in Auto mode.
        let quitCall = ValidatedMacToolCall.invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["TextEdit", "Quit TextEdit"])
        #expect(IrreversibleActionClassifier.classify(call: quitCall)?.category == .delete)
        let saveCall = ValidatedMacToolCall.invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["File", "Save"])
        #expect(IrreversibleActionClassifier.classify(call: saveCall) == nil)
        let formatPlainCall = ValidatedMacToolCall.invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["Format", "Make Plain Text"])
        #expect(IrreversibleActionClassifier.classify(call: formatPlainCall, elementLabel: "Make Plain Text") == nil)
        let formatDiskCall = ValidatedMacToolCall.invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["Format", "Format Disk"])
        #expect(IrreversibleActionClassifier.classify(call: formatDiskCall, elementLabel: "Format Disk") != nil)
        let deleteMenuCall = ValidatedMacToolCall.invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["File", "Delete..."])
        #expect(IrreversibleActionClassifier.classify(call: deleteMenuCall, elementLabel: "Delete...")?.category == .delete)

        #expect(throws: MacToolContractError.invalidArguments) {
            _ = try MacToolContractValidator.validate(toolName: "invoke_menu", arguments: ["window_ref": "win_abcd1234efgh", "menu_path": ["File"]])
        }

        let driver = CuaParityFakeWindowDriver(nodes: [])
        let scope = WindowScopeManager(driver: driver)
        let ref = scope.refreshAvailableWindows()[0].windowRef
        scope.setScopedWindows([ref])
        let gui = CuaParityFakeGUIDriver()
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: ApprovalGate(timeoutSeconds: 2),
            guiDriver: gui,
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )

        let res = await executor.executeTool(name: "invoke_menu", arguments: ["window_ref": ref, "menu_path": ["File", "Save"]])
        #expect(!res.isError)
        #expect(res.payload["execution_path"] as? String == "background_ax")
        #expect(gui.invokedMenus.count == 1)
        #expect(gui.invokedMenus[0].path == ["File", "Save"])
    }

    @Test("verify_state checks expect_contains, expect_not_contains, and expect_value")
    func verifyStatePostconditions() async throws {
        let fieldBody = RawAXElementEntry(role: "AXTextArea", label: "Editor", value: "ALPHA-MARK-123", isEnabled: true, isSecure: false, isSettable: true, actions: [], depth: 1)
        let driver = CuaParityFakeWindowDriver(nodes: [fieldBody])
        let scope = WindowScopeManager(driver: driver)
        let ref = scope.refreshAvailableWindows()[0].windowRef
        scope.setScopedWindows([ref])
        let executor = VerifiedActionExecutor(
            scope: scope,
            approvalGate: ApprovalGate(timeoutSeconds: 2),
            guiDriver: CuaParityFakeGUIDriver(),
            generationProvider: { 1 },
            autoApproveSafeActionsProvider: { true }
        )

        let ok = await executor.executeTool(name: "verify_state", arguments: [
            "window_ref": ref,
            "expect_contains": "ALPHA-MARK",
            "expect_not_contains": "ERROR",
            "expect_value": "ALPHA-MARK-123"
        ])
        #expect(!ok.isError)
        #expect(ok.payload["matched"] as? Bool == true)

        let miss = await executor.executeTool(name: "verify_state", arguments: [
            "window_ref": ref,
            "expect_contains": "MISSING-TOKEN"
        ])
        #expect(!miss.isError)
        #expect(miss.payload["matched"] as? Bool == false)
    }

    @Test("FastGUICommandParser parses invoke_menu and verify_state")
    func parserNewCommands() {
        var parser = FastGUICommandParser()
        let cmds = parser.consume("""
        invoke_menu "win_abcd1234efgh" "File" "Save"
        verify_state "win_abcd1234efgh" "Saved"
        """ + "\n")
        #expect(cmds == [
            .invokeMenu(windowRef: "win_abcd1234efgh", menuPath: ["File", "Save"]),
            .verifyState(windowRef: "win_abcd1234efgh", expectContains: "Saved")
        ])
    }
}
