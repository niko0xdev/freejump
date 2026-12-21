import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import IOKit.hid
import Speech

public enum MacPermissionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case accessibility
    case screenRecording
    case inputMonitoring
    case microphone
    case speechRecognition

    public var id: Self { self }

    public var isRequiredForCore: Bool {
        self == .accessibility
    }

    public var isRecommended: Bool {
        self == .screenRecording
    }

    public var requiresRelaunchAfterGrant: Bool {
        self == .screenRecording || self == .inputMonitoring
    }

    /// Granted through the system's own prompt rather than by dragging
    /// FreeJump into a list in System Settings.
    public var usesSystemPrompt: Bool {
        self == .microphone || self == .speechRecognition
    }

    public var settingsURLString: String {
        switch self {
        case .accessibility:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        case .screenRecording:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .inputMonitoring:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
        case .microphone:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition:
            return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        }
    }

    public var systemImage: String {
        switch self {
        case .accessibility: return "figure.roll"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .inputMonitoring: return "keyboard"
        case .microphone: return "mic"
        case .speechRecognition: return "waveform"
        }
    }
}

public enum MacPermissionState: String, Codable, Equatable, Sendable {
    case granted
    case denied
    case notDetermined
}

public enum MacPermissionActionState: Equatable, Sendable {
    case granted
    case needsRequest
    case needsRelaunchToApply
}

public struct MacPermissionStatus: Identifiable, Equatable, Sendable {
    public var id: MacPermissionKind { kind }
    public let kind: MacPermissionKind
    public let state: MacPermissionState

    public var settingsURLString: String { kind.settingsURLString }
    public var isGranted: Bool { state == .granted }

    public func actionState(wasRequestedInSession: Bool) -> MacPermissionActionState {
        if isGranted { return .granted }
        if wasRequestedInSession && kind.requiresRelaunchAfterGrant { return .needsRelaunchToApply }
        return .needsRequest
    }

    public init(kind: MacPermissionKind, state: MacPermissionState) {
        self.kind = kind
        self.state = state
    }
}

/// Checks and requests macOS Privacy & Security permissions needed by Skydive-style
/// computer-use companions. `status(for:)` and `allStatuses()` never prompt.
/// `request(_:)` MUST only be called from an explicit user button action.
public enum MacPermissionService {
    public static let accessibilityChangedNotificationName = Notification.Name("com.apple.accessibility.api")

    public static func allStatuses() -> [MacPermissionStatus] {
        MacPermissionKind.allCases.map { status(for: $0) }
    }

    public static func status(for kind: MacPermissionKind) -> MacPermissionStatus {
        let state: MacPermissionState
        switch kind {
        case .accessibility:
            state = AXIsProcessTrusted() ? .granted : .notDetermined

        case .screenRecording:
            state = CGPreflightScreenCaptureAccess() ? .granted : .notDetermined

        case .inputMonitoring:
            switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
            case kIOHIDAccessTypeGranted:
                state = .granted
            case kIOHIDAccessTypeDenied:
                state = .denied
            default:
                state = .notDetermined
            }

        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                state = .granted
            case .denied, .restricted:
                state = .denied
            case .notDetermined:
                state = .notDetermined
            @unknown default:
                state = .notDetermined
            }

        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized:
                state = .granted
            case .denied, .restricted:
                state = .denied
            case .notDetermined:
                state = .notDetermined
            @unknown default:
                state = .notDetermined
            }
        }
        return MacPermissionStatus(kind: kind, state: state)
    }

    @MainActor
    public static func request(_ kind: MacPermissionKind) async -> MacPermissionStatus {
        switch kind {
        case .accessibility:
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openSystemSettings(for: kind)

        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            openSystemSettings(for: kind)

        case .inputMonitoring:
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            openSystemSettings(for: kind)

        case .microphone:
            let current = AVCaptureDevice.authorizationStatus(for: .audio)
            if current == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else if current != .authorized {
                openSystemSettings(for: kind)
            }

        case .speechRecognition:
            let current = SFSpeechRecognizer.authorizationStatus()
            if current == .notDetermined {
                _ = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                    SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
                }
            } else if current != .authorized {
                openSystemSettings(for: kind)
            }
        }
        return status(for: kind)
    }

    public static func accessibilityPaneDisplayName(
        osVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) -> String {
        if osVersion.majorVersion > 27 || (osVersion.majorVersion == 27 && osVersion.minorVersion >= 3) {
            return "System & App Protection Override"
        }
        if osVersion.majorVersion == 27 && osVersion.minorVersion >= 2 {
            return "Device Control and Data Access"
        }
        return "Accessibility"
    }

    @MainActor
    public static func openSystemSettings(for kind: MacPermissionKind) {
        guard let url = URL(string: kind.settingsURLString) else { return }
        NSWorkspace.shared.open(url)
    }
}
