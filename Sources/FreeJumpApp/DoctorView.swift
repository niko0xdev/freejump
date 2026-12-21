import AppKit
import SwiftUI
import FreeJumpCore

/// Doctor & Permissions readiness view covering all 4 Skydive/Freefall macOS
/// permissions and installed agent CLIs.
struct DoctorView: View {
    let registry: AgentRegistry
    @ObservedObject var model: ChatWindowModel
    var permissionSetup: PermissionSetupWindowController? = nil
    let onClose: () -> Void

    @State private var report: DoctorReport?
    @State private var copiedNotice = false

    private var missingPermissions: [MacPermissionStatus] {
        model.permissionStatuses.filter { !$0.isGranted }
    }

    private var missingAgents: [AgentDescriptor] {
        report?.agents.filter { $0.status != .available } ?? []
    }

    private var readyNames: String {
        var names = model.permissionStatuses.filter(\.isGranted).map { Localizer.string("mac_perm.\($0.kind.rawValue).title") }
        names += (report?.agents.filter { $0.status == .available }.map(\.kind.displayName) ?? [])
        return names.joined(separator: ", ")
    }

    private var shouldOfferRelaunch: Bool {
        model.permissionStatuses.contains { !$0.isGranted && ($0.kind.requiresRelaunchAfterGrant || model.requestedPermissions.contains($0.kind)) }
    }

    private func refreshReportIfNeeded(force: Bool = false) {
        model.refreshPermissions()
        let nowTrusted = model.windowScope.isTrusted
        let expectedAXStatus: DoctorCheckStatus = nowTrusted ? .ok : .warning
        if force || report?.accessibilityCheck.status != expectedAXStatus {
            Task {
                report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: nowTrusted)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                let count = missingPermissions.filter { $0.kind.isRequiredForCore || ($0.kind.isRecommended && model.isScreenRecordingNeeded) }.count
                    + missingAgents.filter { $0.kind != .pi }.count
                if count == 0 {
                    GlideMascotView(pose: .ready, size: 40)
                } else {
                    FreeJumpBrandMark(size: 32)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        count == 0
                            ? Localizer.string("doctor.all_ready_title")
                            : Localizer.format("doctor.attention_title", count)
                    )
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("doctor.subtitle_local"))
                        .font(.system(size: 12))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Button {
                    refreshReportIfNeeded(force: true)
                } label: {
                    Label(Localizer.string("action.recheck"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(FJSecondaryButtonStyle())

                if shouldOfferRelaunch {
                    Button(Localizer.string("perm_drag.relaunch")) {
                        FreeJumpBundleLocator.relaunch()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(model.permissionStatuses) { perm in
                        let wasRequested = model.requestedPermissions.contains(perm.kind)
                        let actionState = perm.actionState(wasRequestedInSession: wasRequested)
                        let badgeTone: StatusBadgeTone = {
                            if actionState == .needsRelaunchToApply { return .warning }
                            switch perm.state {
                            case .granted: return .success
                            case .denied: return .error
                            case .notDetermined: return perm.kind.isRequiredForCore ? .warning : .neutral
                            }
                        }()
                        let badgeText: String = {
                            if actionState == .needsRelaunchToApply {
                                return Localizer.string("perm_state.relaunch_required")
                            }
                            switch perm.state {
                            case .granted: return Localizer.string("perm_state.granted")
                            case .denied: return Localizer.string("perm_state.denied")
                            case .notDetermined: return Localizer.string("perm_state.not_granted")
                            }
                        }()

                        HStack(alignment: .center, spacing: 10) {
                            Image(systemName: perm.isGranted ? "checkmark.circle.fill" : (perm.kind.isRequiredForCore ? "exclamationmark.triangle.fill" : "circle"))
                                .font(.system(size: 13))
                                .foregroundStyle(perm.isGranted ? FJTheme.statusSuccess : (perm.kind.isRequiredForCore ? FJTheme.statusLive : FJTheme.textTertiary))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(Localizer.string("mac_perm.\(perm.kind.rawValue).title"))
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    FJStatusBadge(text: badgeText, tone: badgeTone, showDot: true)
                                }
                                Text(Localizer.string("mac_perm.\(perm.kind.rawValue).desc"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FJTheme.textSecondary)
                                if !perm.isGranted && perm.kind.requiresRelaunchAfterGrant {
                                    Text(Localizer.string("settings.mac.relaunch_note"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(FJTheme.textTertiary)
                                } else if !perm.isGranted && wasRequested {
                                    Text(Localizer.string("perm_state.stale_hint"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(FJTheme.textTertiary)
                                }
                            }
                            Spacer()
                            if actionState == .needsRelaunchToApply {
                                Button(Localizer.string("perm_drag.relaunch")) {
                                    FreeJumpBundleLocator.relaunch()
                                }
                                .buttonStyle(FJPrimaryButtonStyle())
                                Button(Localizer.string("action.open_settings")) {
                                    MacPermissionService.openSystemSettings(for: perm.kind)
                                }
                                .buttonStyle(FJSecondaryButtonStyle())
                            } else if !perm.isGranted {
                                Button(Localizer.string("action.request")) {
                                    if !perm.kind.usesSystemPrompt {
                                        permissionSetup?.show(kind: perm.kind, model: model)
                                    }
                                    Task { await model.requestPermission(perm.kind) }
                                }
                                .buttonStyle(FJPrimaryButtonStyle())
                            }
                        }
                        .padding(10)
                        .background(FJTheme.bgBody.opacity(0.55), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                                .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                        )
                    }

                    if let report {
                        ForEach(report.agentChecks.filter { $0.status != .ok }) { check in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Image(systemName: check.status == .failing ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(check.status == .failing ? FJTheme.statusError : FJTheme.statusLive)
                                    Text(check.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    Spacer()
                                }
                                Text(check.remediationHint ?? check.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FJTheme.textSecondary)
                            }
                            .padding(10)
                            .background(FJTheme.bgBody.opacity(0.55), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                                    .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                            )
                        }

                        if !readyNames.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(FJTheme.statusSuccess)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Localizer.string("status.ready"))
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    Text(readyNames)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(FJTheme.textSecondary)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(FJTheme.statusSuccessBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                }
            }
            .frame(maxHeight: 360)

            HStack {
                Button(Localizer.string("action.copy_diagnostics")) {
                    let json = RouterProfileV2.exportDiagnosticsJSON(
                        profiles: [],
                        agents: report?.agents ?? [],
                        accessibilityTrusted: model.windowScope.isTrusted
                    )
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(json, forType: .string)
                    copiedNotice = true
                }
                .buttonStyle(FJSecondaryButtonStyle())

                if copiedNotice {
                    Text(Localizer.string("doctor.copied"))
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textTertiary)
                }
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .buttonStyle(FJPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 480)
        .background(FJTheme.bgPopover)
        .task {
            model.refreshPermissions()
            var lastTrusted = model.windowScope.isTrusted
            report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: lastTrusted)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                model.refreshPermissions()
                let nowTrusted = model.windowScope.isTrusted
                if nowTrusted != lastTrusted {
                    lastTrusted = nowTrusted
                    report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: nowTrusted)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshReportIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshReportIfNeeded()
        }
    }
}
