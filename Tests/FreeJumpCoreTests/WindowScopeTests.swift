import Foundation
import Testing
@testable import FreeJumpCore

final class MockWindowScopeDriver: WindowScopeDriver {
    var isTrusted = true
    var windows: [(token: UUID, identity: NativeWindowIdentity)] = []
    var validTokens: Set<UUID> = []
    var nodesByToken: [UUID: [RawAXElementEntry]] = [:]
    var pressCalls = 0
    var onPress: (() -> Void)?
    var discardedSnapshotHandles: [UUID] = []
    var insertCalls: [(UUID, UUID, String)] = []
    var setValueCalls: [(UUID, String)] = []
    var focusCalls = 0
    var nextPressOutcome: VerifiedActionOutcome = .verified(detail: "pressed")
    var nextSetValueOutcome: VerifiedActionOutcome = .verified(detail: "set")
    var nextFocusOutcome: VerifiedActionOutcome = .verified(detail: "focused")

    func availableWindows() -> [(token: UUID, identity: NativeWindowIdentity)] { windows }
    func isWindowValid(_ token: UUID, matching identity: NativeWindowIdentity) -> Bool {
        isTrusted && validTokens.contains(token)
    }
    func snapshotWindow(_ token: UUID, matching identity: NativeWindowIdentity, limits: AXSnapshotLimits) -> (nodes: [RawAXElementEntry], truncated: Bool)? {
        guard isWindowValid(token, matching: identity), let nodes = nodesByToken[token] else { return nil }
        return (nodes, nodes.count > limits.maxNodes)
    }
    func discardSnapshotHandles(_ handles: [UUID]) {
        discardedSnapshotHandles.append(contentsOf: handles)
    }
    func performPress(windowToken: UUID, elementHandle: UUID) -> VerifiedActionOutcome {
        pressCalls += 1
        onPress?()
        return nextPressOutcome
    }
    func performSetValue(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome {
        setValueCalls.append((elementHandle, text))
        return nextSetValueOutcome
    }
    func performInsertText(windowToken: UUID, elementHandle: UUID, text: String) -> VerifiedActionOutcome {
        insertCalls.append((windowToken, elementHandle, text))
        return .verified(detail: "inserted")
    }
    func performFocusWindow(windowToken: UUID, matching identity: NativeWindowIdentity) -> VerifiedActionOutcome {
        focusCalls += 1
        return nextFocusOutcome
    }
}

@Suite("WindowScope")
struct WindowScopeTests {
    @Test("Distinguishes two windows with identical titles and exposes no PIDs")
    func duplicateTitlesAndNoPIDs() throws {
        let driver = MockWindowScopeDriver()
        let t1 = UUID(), t2 = UUID()
        driver.windows = [
            (t1, NativeWindowIdentity(pid: 12345, launchDate: Date(timeIntervalSince1970: 100), appName: "TextEdit", title: "Untitled")),
            (t2, NativeWindowIdentity(pid: 12345, launchDate: Date(timeIntervalSince1970: 100), appName: "TextEdit", title: "Untitled"))
        ]
        driver.validTokens = [t1, t2]

        let manager = WindowScopeManager(driver: driver)
        let listed = manager.refreshAvailableWindows()
        #expect(listed.count == 2)
        #expect(listed[0].windowRef != listed[1].windowRef)
        #expect(listed[0].displayLabel != listed[1].displayLabel)

        let encoded = String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
        #expect(!encoded.contains("12345"))
        #expect(!encoded.contains("pid"))
    }

    @Test("Background insert dispatches only to the selected field without replacing its value")
    func scopedInsert() async throws {
        var parser = FastGUICommandParser()
        let parsed = parser.parseLine(#"insert_text "el_abcdefgh" "test""#)
        let command = try #require(parsed)
        #expect(command == .setScopedValue(elementRef: "el_abcdefgh", text: "test", insertAtSelection: true))

        let driver = MockWindowScopeDriver()
        let a = UUID(), b = UUID()
        let field = RawAXElementEntry(role: "AXTextArea", label: "Field A", value: "existing")
        let launch = Date()
        driver.windows = [
            (a, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "A")),
            (b, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "B"))
        ]
        driver.validTokens = [a, b]
        driver.nodesByToken = [a: [field], b: [RawAXElementEntry(role: "AXTextArea", label: "Field B", value: "other")]]
        let manager = WindowScopeManager(driver: driver)
        let ref = try #require(manager.ensureAutoScopeIfEmpty().first { $0.title == "A" }).windowRef
        let node = try #require(manager.readWindow(windowRef: ref).nodes.first)
        let executor = VerifiedActionExecutor(scope: manager, approvalGate: ApprovalGate(), generationProvider: { 1 },
                                              autoApproveSafeActionsProvider: { true })
        let args: [String: Any] = ["element_ref": node.elementRef, "text": "test", "insert_at_selection": true]
        let result = await executor.executeTool(name: "set_value", arguments: args)
        #expect(!result.0)
        #expect(driver.insertCalls.count == 1)
        #expect(driver.insertCalls.first?.0 == a)
        #expect(driver.insertCalls.first?.1 == field.localHandle)
        #expect(driver.setValueCalls.isEmpty)
        #expect(driver.focusCalls == 0)

        #expect(throws: MacToolContractError.invalidArguments) {
            try MacToolContractValidator.validate(toolName: "set_value", arguments: [
                "element_ref": node.elementRef, "text": "test", "insert_at_selection": 1
            ])
        }
    }

    @Test("Retires replaced and expired element handles without retiring another window")
    func retiresSnapshotHandles() throws {
        var now = Date()
        let driver = MockWindowScopeDriver()
        let a = UUID(), b = UUID()
        let aFirst = RawAXElementEntry(role: "AXButton", label: "Old", value: nil)
        let aNext = RawAXElementEntry(role: "AXButton", label: "New", value: nil)
        let bFirst = RawAXElementEntry(role: "AXButton", label: "Other", value: nil)
        let launch = now
        driver.windows = [
            (a, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "A")),
            (b, NativeWindowIdentity(pid: 42, launchDate: launch, appName: "Fixture", title: "B"))
        ]
        driver.validTokens = [a, b]
        driver.nodesByToken = [a: [aFirst], b: [bFirst]]
        let scope = WindowScopeManager(driver: driver, limits: AXSnapshotLimits(snapshotTTLSeconds: 5), nowProvider: { now })
        let windows = scope.ensureAutoScopeIfEmpty()
        let aRef = try #require(windows.first(where: { $0.title == "A" })).windowRef
        let bRef = try #require(windows.first(where: { $0.title == "B" })).windowRef
        _ = try scope.readWindow(windowRef: aRef)
        let other = try #require(scope.readWindow(windowRef: bRef).nodes.first).elementRef
        driver.nodesByToken[a] = [aNext]
        let latest = try #require(scope.readWindow(windowRef: aRef).nodes.first).elementRef
        #expect(driver.discardedSnapshotHandles == [aFirst.localHandle])
        _ = try scope.resolveElement(elementRef: other)
        now.addTimeInterval(6)
        #expect(throws: WindowScopeError.staleElementRef) { try scope.resolveElement(elementRef: latest) }
        #expect(driver.discardedSnapshotHandles == [aFirst.localHandle, aNext.localHandle])
        scope.clearScope()
        #expect(driver.discardedSnapshotHandles == [aFirst.localHandle, aNext.localHandle, bFirst.localHandle])
    }

    @Test("Refuses closed windows and revoked Accessibility permission")
    func closedAndRevokedTargetsRefused() {
        let driver = MockWindowScopeDriver()
        let t1 = UUID()
        driver.windows = [(t1, NativeWindowIdentity(pid: 42, launchDate: Date(), appName: "Fixture", title: "Main"))]
        driver.validTokens = [t1]
        driver.nodesByToken[t1] = [RawAXElementEntry(role: "AXButton", label: "Run", value: nil, actions: ["AXPress"])]

        let manager = WindowScopeManager(driver: driver)
        let listed = manager.refreshAvailableWindows()
        manager.setScopedWindows([listed[0].windowRef])
        #expect(manager.scopedWindows().count == 1)

        // Close window
        driver.validTokens.remove(t1)
        #expect(manager.scopedWindows().isEmpty)
        #expect(throws: WindowScopeError.self) {
            _ = try manager.readWindow(windowRef: listed[0].windowRef)
        }

        // Revoke permission
        driver.validTokens.insert(t1)
        driver.isTrusted = false
        #expect(manager.refreshAvailableWindows().isEmpty)
    }

    @Test("Excludes secure text field values and expires stale element refs")
    func secureFieldAndExpiringRefs() throws {
        var now = Date(timeIntervalSince1970: 1000)
        let driver = MockWindowScopeDriver()
        let t1 = UUID()
        driver.windows = [(t1, NativeWindowIdentity(pid: 99, launchDate: Date(), appName: "Fixture", title: "Auth"))]
        driver.validTokens = [t1]
        driver.nodesByToken[t1] = [
            RawAXElementEntry(role: "AXTextField", label: "User", value: "alice", isSettable: true),
            RawAXElementEntry(role: "AXTextField", subrole: "AXSecureTextField", label: "Password", value: "TOP-SECRET", isSecure: true, isSettable: true)
        ]

        let manager = WindowScopeManager(
            driver: driver,
            limits: AXSnapshotLimits(snapshotTTLSeconds: 5),
            nowProvider: { now }
        )
        let listed = manager.refreshAvailableWindows()
        manager.setScopedWindows([listed[0].windowRef])
        let snap = try manager.readWindow(windowRef: listed[0].windowRef)
        #expect(snap.nodes.count == 2)
        #expect(snap.nodes[0].value == "alice")
        #expect(snap.nodes[1].isSecure == true)
        #expect(snap.nodes[1].value == nil)
        #expect(throws: WindowScopeError.secureFieldForbidden) {
            _ = try manager.resolveElement(elementRef: snap.nodes[1].elementRef, requireNonSecure: true)
        }

        // Expire snapshot
        now = now.addingTimeInterval(10)
        #expect(throws: WindowScopeError.staleElementRef) {
            _ = try manager.resolveElement(elementRef: snap.nodes[0].elementRef)
        }
    }

    @Test("Never offers built-in blocked secure apps such as 1Password or Keychain Access")
    func blocksSecureApps() {
        let driver = MockWindowScopeDriver()
        let t1 = UUID(), t2 = UUID(), t3 = UUID()
        driver.windows = [
            (t1, NativeWindowIdentity(pid: 1, launchDate: Date(), appName: "1Password", title: "Vault", bundleIdentifier: "com.1password.1password")),
            (t2, NativeWindowIdentity(pid: 2, launchDate: Date(), appName: "Keychain Access", title: "Login", bundleIdentifier: "com.apple.keychainaccess")),
            (t3, NativeWindowIdentity(pid: 3, launchDate: Date(), appName: "Notes", title: "Groceries", bundleIdentifier: "com.apple.Notes"))
        ]
        driver.validTokens = [t1, t2, t3]
        let manager = WindowScopeManager(driver: driver)
        let listed = manager.refreshAvailableWindows()
        #expect(listed.count == 1)
        #expect(listed[0].appName == "Notes")
    }
}
