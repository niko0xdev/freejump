import CoreGraphics
import Foundation
import Testing
@testable import FreeJumpCore

@Suite("PermissionHelperPlacement")
struct PermissionHelperPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let panel = CGSize(width: 360, height: 64)

    @Test("Docks just below System Settings, centred under the content pane")
    func docksBelowWindow() {
        let settings = CGRect(x: 300, y: 300, width: 715, height: 500)
        let frame = PermissionHelperPlacement.frame(panelSize: panel, settingsWindow: settings, visibleFrame: screen)
        #expect(frame.maxY == settings.minY - 8)
        let paneMidX = settings.minX + 215 + (settings.width - 215) / 2
        #expect(abs(frame.midX - paneMidX) <= 1)
    }

    @Test("Overlaps the bottom of the window when there is no room below it")
    func overlapsWhenNoRoomBelow() {
        let settings = CGRect(x: 300, y: 20, width: 715, height: 800)
        let frame = PermissionHelperPlacement.frame(panelSize: panel, settingsWindow: settings, visibleFrame: screen)
        #expect(frame.minY == settings.minY + 16)
        #expect(settings.intersects(frame))
    }

    @Test("Stays on screen when the window hugs the right edge")
    func clampsToScreen() {
        let settings = CGRect(x: 1100, y: 300, width: 715, height: 500)
        let frame = PermissionHelperPlacement.frame(panelSize: panel, settingsWindow: settings, visibleFrame: screen)
        #expect(frame.maxX <= screen.maxX - 8)
    }

    @Test("Converts Core Graphics window bounds to Cocoa coordinates")
    func convertsCoordinates() {
        let cg = CGRect(x: 100, y: 50, width: 700, height: 500)
        let cocoa = PermissionHelperPlacement.cocoaRect(fromWindowBounds: cg, primaryScreenHeight: 900)
        #expect(cocoa == CGRect(x: 100, y: 350, width: 700, height: 500))
    }

    @Test("Picks the largest normal System Settings window and ignores other apps")
    func findsSettingsWindow() {
        func entry(_ owner: String, _ rect: CGRect, layer: Int = 0) -> [String: Any] {
            [
                kCGWindowOwnerName as String: owner,
                kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: rect.dictionaryRepresentation,
            ]
        }
        let list = [
            entry("Finder", CGRect(x: 0, y: 0, width: 1200, height: 800)),
            entry("System Settings", CGRect(x: 10, y: 10, width: 300, height: 240), layer: 25),
            entry("System Settings", CGRect(x: 200, y: 100, width: 715, height: 600)),
        ]
        #expect(SystemSettingsWindowLocator.settingsWindowBounds(in: list) == CGRect(x: 200, y: 100, width: 715, height: 600))
        #expect(SystemSettingsWindowLocator.settingsWindowBounds(in: [entry("Mail", CGRect(x: 0, y: 0, width: 800, height: 600))]) == nil)
    }
}
