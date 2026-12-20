import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MacPermissions")
struct MacPermissionsTests {
    @Test("Covers all four Skydive/Freefall macOS permission kinds with valid Settings URLs")
    func permissionDefinitionsAndURLs() {
        let kinds = MacPermissionKind.allCases
        #expect(kinds == [.accessibility, .screenRecording, .inputMonitoring, .microphone])
        #expect(MacPermissionKind.accessibility.isRequiredForCore == true)
        #expect(MacPermissionKind.screenRecording.isRecommended == true)
        #expect(MacPermissionKind.screenRecording.requiresRelaunchAfterGrant == true)
        #expect(MacPermissionKind.inputMonitoring.requiresRelaunchAfterGrant == true)
        #expect(MacPermissionKind.microphone.isRequiredForCore == false)

        for kind in kinds {
            #expect(kind.settingsURLString.hasPrefix("x-apple.systempreferences:com.apple.preference.security?Privacy_"))
            #expect(URL(string: kind.settingsURLString) != nil)
        }
    }

    @Test("Non-prompting snapshot returns one status entry per permission kind")
    func nonPromptingSnapshot() {
        let statuses = MacPermissionService.allStatuses()
        #expect(statuses.count == MacPermissionKind.allCases.count)
        #expect(Set(statuses.map(\.kind)) == Set(MacPermissionKind.allCases))
    }
}
