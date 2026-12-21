import Foundation

public enum SystemInterruptionKind: String, Codable, Equatable, Sendable {
    case securityAuth = "security_auth"
    case tccPermission = "tcc_permission"
    case softwareUpdate = "software_update"
    case crashReport = "crash_report"
    case systemDialog = "system_dialog"
    case notificationModal = "notification_modal"

    public var warningTag: String {
        "[SYSTEM_INTERRUPTION: \(rawValue)]"
    }
}

public struct SystemInterruption: Equatable, Sendable {
    public let kind: SystemInterruptionKind
    public let appName: String
    public let windowTitle: String

    public init(kind: SystemInterruptionKind, appName: String, windowTitle: String) {
        self.kind = kind
        self.appName = appName
        self.windowTitle = windowTitle
    }

    public var observationBanner: String {
        let safeTitle = ElementTextHygiene.clean(windowTitle).prefix(80)
        return "\(kind.warningTag) Unexpected system modal in \(appName)\(safeTitle.isEmpty ? "" : " (\(safeTitle))"). Pause mutating actions and ask the user to resolve it first."
    }
}

/// Detects unexpected macOS system modals (TCC prompts, SecurityAgent, Crash Reporter,
/// Software Update, low-battery/system dialogs) so the planner pauses instead of clicking blindly.
public enum SystemInterruptionDetector {
    private static let authBundles: Set<String> = [
        "com.apple.securityagent",
        "com.apple.localauthentication.uiagent",
        "com.apple.coreservicesuiagent",
        "com.apple.coreservices.uiagent"
    ]

    private static let crashBundles: Set<String> = [
        "com.apple.problemreporter",
        "com.apple.reportcrash"
    ]

    private static let updateBundles: Set<String> = [
        "com.apple.softwareupdatenotificationmanager",
        "com.apple.softwareupdate"
    ]

    public static func detect(
        appName: String,
        bundleIdentifier: String?,
        windowTitle: String,
        windowRole: String? = nil,
        windowSubrole: String? = nil
    ) -> SystemInterruption? {
        let bid = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let lowerTitle = windowTitle.lowercased()
        let lowerApp = appName.lowercased()

        if authBundles.contains(bid) || lowerApp.contains("securityagent") || lowerApp.contains("localauthentication") {
            return SystemInterruption(kind: .securityAuth, appName: appName, windowTitle: windowTitle)
        }
        if crashBundles.contains(bid) || lowerApp == "problem reporter" || lowerTitle.contains("quit unexpectedly") {
            return SystemInterruption(kind: .crashReport, appName: appName, windowTitle: windowTitle)
        }
        if updateBundles.contains(bid) || lowerTitle.contains("software update") {
            return SystemInterruption(kind: .softwareUpdate, appName: appName, windowTitle: windowTitle)
        }
        if bid == "com.apple.usernotificationcenter" {
            if lowerTitle.contains("would like to") || lowerTitle.contains("access") || lowerTitle.contains("permission") {
                return SystemInterruption(kind: .tccPermission, appName: appName, windowTitle: windowTitle)
            }
            return SystemInterruption(kind: .notificationModal, appName: appName, windowTitle: windowTitle)
        }
        if windowSubrole == "AXSystemDialog" || (windowRole == "AXSheet" && (lowerTitle.contains("permission") || lowerTitle.contains("password"))) {
            return SystemInterruption(kind: .systemDialog, appName: appName, windowTitle: windowTitle)
        }
        return nil
    }
}
