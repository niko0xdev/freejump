import AppKit
import SwiftUI
import FreeJumpCore

/// Doctor · First run view matching Figma `07 · Doctor · First run`.
struct DoctorView: View {
    let registry: AgentRegistry
    let profiles: [RouterProfileV2]
    let credentials: any RouterCredentialStore
    let accessibilityTrusted: Bool
    let onClose: () -> Void

    @State private var report: DoctorReport?
    @State private var reachabilityResults: [UUID: (ok: Bool, text: String)] = [:]
    @State private var checkingProfileID: UUID?
    @State private var copiedNotice = false

    private var attentionChecks: [DoctorCheckItem] {
        guard let report else { return [] }
        return report.allChecks.filter { $0.status != .ok }
    }

    private var readyNames: String {
        guard let report else { return "" }
        var names = report.agents.filter { $0.status == .available }.map(\.kind.displayName)
        names.append(contentsOf: profiles.map(\.name))
        return names.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                FreeJumpBrandMark(size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        attentionChecks.isEmpty
                            ? Localizer.string("doctor.all_ready_title")
                            : Localizer.format("doctor.attention_title", attentionChecks.count)
                    )
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("doctor.subtitle_local"))
                        .font(.system(size: 12))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let report {
                        ForEach(attentionChecks) { check in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Image(systemName: check.status == .failing ? "xmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(check.status == .failing ? FJTheme.statusError : FJTheme.statusLive)
                                        .accessibilityHidden(true)
                                    Text(check.title)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(FJTheme.textPrimary)
                                    Spacer()
                                    if check.id == "permission-accessibility" {
                                        Button(Localizer.string("action.open_settings")) {
                                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                                NSWorkspace.shared.open(url)
                                            }
                                        }
                                        .buttonStyle(FJSecondaryButtonStyle())
                                    }
                                }
                                Text(check.remediationHint ?? check.detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(FJTheme.textSecondary)
                            }
                            .padding(12)
                            .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                                    .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
                            )
                        }

                        if !readyNames.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(FJTheme.statusSuccess)
                                    .accessibilityHidden(true)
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
                            .padding(12)
                            .background(FJTheme.statusSuccessBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
                        }

                        if !profiles.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Localizer.string("label.doctor_cost_note"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(FJTheme.textTertiary)
                                ForEach(profiles) { profile in
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(profile.name)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundStyle(FJTheme.textPrimary)
                                            Text("\(profile.protocolKind.displayName) · \(profile.model)")
                                                .font(.system(size: 11))
                                                .foregroundStyle(FJTheme.textSecondary)
                                            if let res = reachabilityResults[profile.id] {
                                                Text(res.text)
                                                    .font(.system(size: 11, weight: .medium))
                                                    .foregroundStyle(res.ok ? FJTheme.statusSuccess : FJTheme.statusError)
                                            }
                                        }
                                        Spacer()
                                        Button(Localizer.string("action.check_reachability")) {
                                            checkReachability(for: profile)
                                        }
                                        .buttonStyle(FJSecondaryButtonStyle())
                                        .disabled(checkingProfileID == profile.id)
                                    }
                                    .padding(10)
                                    .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                            .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
                                    )
                                }
                            }
                        }

                        // Keep full check summary accessible even if all ready
                        if report.agents.isEmpty {
                            EmptyView()
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            .frame(maxHeight: 340)

            HStack {
                Button(Localizer.string("action.copy_diagnostics")) {
                    let json = RouterProfileV2.exportDiagnosticsJSON(
                        profiles: profiles,
                        agents: report?.agents ?? [],
                        accessibilityTrusted: accessibilityTrusted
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
        .frame(width: 440)
        .background(FJTheme.bgPopover)
        .task {
            report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: accessibilityTrusted)
        }
    }

    private func checkReachability(for profile: RouterProfileV2) {
        checkingProfileID = profile.id
        let secret = profile.authMode.requiresSecret ? ((try? credentials.read(profileID: profile.id)) ?? "") : ""
        Task {
            let result = await DoctorChecker.checkRouterReachability(profile: profile, secret: secret)
            switch result {
            case .reachable(_, let latency):
                reachabilityResults[profile.id] = (true, Localizer.format("doctor.connected_ms", latency))
            case .refused(let code, let hint):
                reachabilityResults[profile.id] = (false, "HTTP \(code): \(hint)")
            case .unreachable(let hint):
                reachabilityResults[profile.id] = (false, hint)
            }
            checkingProfileID = nil
        }
    }
}
