import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("Agent Desktop Isolation", .serialized)
struct AgentDesktopIsolationTests {
    private let virtualSnap = AgentScreenSnapshot(
        displayID: 99,
        bounds: CGRect(x: -1440, y: 0, width: 1440, height: 900),
        width: 1440,
        height: 900
    )

    @Test("Pointer fence clamps left-positioned virtual display back onto main display")
    func pointerFenceClampsLeftVirtualDisplay() {
        let userScreen = CGRect(x: 0, y: 0, width: 2560, height: 1080)
        // Inside main display -> free (nil)
        #expect(AgentScreenPointerFence.clampedPoint(
            cursor: CGPoint(x: 500, y: 400),
            virtualBounds: virtualSnap.bounds,
            userScreenBounds: [userScreen]
        ) == nil)
        // Inside left virtual display -> clamped to left edge inset 2pt of main display
        let clamped = AgentScreenPointerFence.clampedPoint(
            cursor: CGPoint(x: -200, y: 450),
            virtualBounds: virtualSnap.bounds,
            userScreenBounds: [userScreen]
        )
        #expect(clamped != nil)
        #expect(clamped!.x == 2)
        #expect(clamped!.y == 450)
    }

    @Test("Coordinate and keyboard frame guards protect main display strictly")
    func coordinateAndKeyboardGuards() {
        #expect(LiveMacGUIDriver.validateAgentScreenPoint(CGPoint(x: 500, y: 400), snapshot: virtualSnap) != nil)
        #expect(LiveMacGUIDriver.validateAgentScreenPoint(CGPoint(x: -700, y: 450), snapshot: virtualSnap) == nil)
        #expect(LiveMacGUIDriver.validateAgentScreenPoint(CGPoint(x: 500, y: 400), snapshot: nil) == nil)

        #expect(LiveMacGUIDriver.validateAgentScreenKeyboardFrame(CGRect(x: 100, y: 100, width: 800, height: 600), snapshot: virtualSnap) != nil)
        #expect(LiveMacGUIDriver.validateAgentScreenKeyboardFrame(nil, snapshot: virtualSnap) != nil)
        #expect(LiveMacGUIDriver.validateAgentScreenKeyboardFrame(CGRect(x: -1400, y: 40, width: 900, height: 700), snapshot: virtualSnap) == nil)
        #expect(LiveMacGUIDriver.validateAgentScreenKeyboardFrame(CGRect(x: 100, y: 100, width: 800, height: 600), snapshot: nil) == nil)
    }

    @Test("LiveMacGUIDriver refuses click, scroll, drag, and moveMouse on main display when Agent Desktop is active")
    func driverRefusesMainDisplayPointerActions() {
        AgentScreenManager.shared._setTestSnapshotForTesting(virtualSnap)
        defer { AgentScreenManager.shared._setTestSnapshotForTesting(nil) }

        let driver = LiveMacGUIDriver()

        let clickRes = driver.click(x: 500, y: 400, button: "left", clicks: 1)
        #expect(clickRes.isError)
        #expect(clickRes.message.contains("main display is protected"))

        let scrollRes = driver.scroll(x: 500, y: 400, dx: 0, dy: -50)
        #expect(scrollRes.isError)
        #expect(scrollRes.message.contains("main display is protected"))

        let dragRes = driver.drag(x1: -500, y1: 300, x2: 200, y2: 300)
        #expect(dragRes.isError)
        #expect(dragRes.message.contains("main display is protected"))

        let moveRes = driver.moveMouse(x: 500, y: 400)
        #expect(moveRes.isError)
        #expect(moveRes.message.contains("main display is protected"))
    }

    @Test("AgentScreenPreferences defaults isEnabled to true and respects explicit false")
    func preferencesDefaultEnabled() {
        let suiteName = "io.github.niko0xdev.freejump.tests.agent-screen-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AgentScreenPreferences(defaults: defaults)
        #expect(prefs.isEnabled == true)

        prefs.isEnabled = false
        #expect(prefs.isEnabled == false)

        prefs.isEnabled = true
        #expect(prefs.isEnabled == true)
    }
}
