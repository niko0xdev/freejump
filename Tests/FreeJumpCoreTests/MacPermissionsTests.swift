import Foundation
import Testing
@testable import FreeJumpCore

@Suite("MacPermissions")
struct MacPermissionsTests {
    @Test("Covers all four Skydive/Freefall macOS permission kinds with valid Settings URLs")
    func permissionDefinitionsAndURLs() {
        let kinds = MacPermissionKind.allCases
        #expect(kinds == [.accessibility, .screenRecording, .inputMonitoring, .microphone, .speechRecognition])
        #expect(MacPermissionKind.speechRecognition.usesSystemPrompt && MacPermissionKind.microphone.usesSystemPrompt)
        #expect(!MacPermissionKind.accessibility.usesSystemPrompt)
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

    @Test("Action state distinguishes granted, request, and relaunch-to-apply")
    func actionStateTransitions() {
        #expect(MacPermissionStatus(kind: .screenRecording, state: .granted).actionState(wasRequestedInSession: false) == .granted)
        #expect(MacPermissionStatus(kind: .screenRecording, state: .granted).actionState(wasRequestedInSession: true) == .granted)
        #expect(MacPermissionStatus(kind: .screenRecording, state: .notDetermined).actionState(wasRequestedInSession: false) == .needsRequest)
        #expect(MacPermissionStatus(kind: .screenRecording, state: .notDetermined).actionState(wasRequestedInSession: true) == .needsRelaunchToApply)
        #expect(MacPermissionStatus(kind: .screenRecording, state: .denied).actionState(wasRequestedInSession: true) == .needsRelaunchToApply)

        #expect(MacPermissionStatus(kind: .inputMonitoring, state: .notDetermined).actionState(wasRequestedInSession: false) == .needsRequest)
        #expect(MacPermissionStatus(kind: .inputMonitoring, state: .notDetermined).actionState(wasRequestedInSession: true) == .needsRelaunchToApply)
        #expect(MacPermissionStatus(kind: .inputMonitoring, state: .denied).actionState(wasRequestedInSession: true) == .needsRelaunchToApply)

        #expect(MacPermissionStatus(kind: .accessibility, state: .notDetermined).actionState(wasRequestedInSession: true) == .needsRequest)
        #expect(MacPermissionStatus(kind: .accessibility, state: .denied).actionState(wasRequestedInSession: true) == .needsRequest)
        #expect(MacPermissionStatus(kind: .microphone, state: .notDetermined).actionState(wasRequestedInSession: true) == .needsRequest)
        #expect(MacPermissionStatus(kind: .microphone, state: .denied).actionState(wasRequestedInSession: true) == .needsRequest)
    }

    @Test("Accessibility pane display name handles macOS 27.2 rename")
    func accessibilityPaneDisplayName() {
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)) == "Accessibility")
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0)) == "Accessibility")
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 1, patchVersion: 0)) == "Accessibility")
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 0)) == "Device Control and Data Access")
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)) == "System & App Protection Override")
        #expect(MacPermissionService.accessibilityPaneDisplayName(osVersion: OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)) == "System & App Protection Override")
    }

    @Test("Distributed accessibility notification constant matches macOS API")
    func accessibilityNotificationConstant() {
        #expect(MacPermissionService.accessibilityChangedNotificationName.rawValue == "com.apple.accessibility.api")
    }
}
