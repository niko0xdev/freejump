import AppKit
import SwiftUI
import FreeJumpCore

struct DoctorView: View {
    let registry: AgentRegistry
    let profiles: [RouterProfileV2]
    let credentials: any RouterCredentialStore
    let accessibilityTrusted: Bool
    let onClose: () -> Void

    @State private var report: DoctorReport?
    @State private var reachabilityResults: [UUID: String] = [:]
    @State private var checkingProfileID: UUID?
    @State private var copiedNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("label.doctor_title")).font(.title2.bold())
                    Text(Localizer.string("label.doctor_subtitle")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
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
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let report {
                        ForEach(report.allChecks) { check in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: iconName(for: check.status))
                                    .foregroundStyle(color(for: check.status))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(check.title).font(.headline)
                                    Text(check.detail).font(.caption).foregroundStyle(.secondary)
                                    if let hint = check.remediationHint {
                                        Text(hint).font(.caption).foregroundStyle(.orange)
                                    }
                                }
                                Spacer()
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityElement(children: .combine)
                        }
                    } else {
                        ProgressView()
                    }

                    if !profiles.isEmpty {
                        Divider()
                        Text(Localizer.string("label.doctor_cost_note"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(profiles) { profile in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name).font(.headline)
                                    Text("\(profile.protocolKind.displayName) · \(profile.model)")
                                        .font(.caption).foregroundStyle(.secondary)
                                    if let result = reachabilityResults[profile.id] {
                                        Text(result).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(Localizer.string("action.check_reachability")) {
                                    checkReachability(for: profile)
                                }
                                .disabled(checkingProfileID == profile.id)
                            }
                            .padding(8)
                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .frame(maxHeight: 360)

            HStack {
                if copiedNotice {
                    Text("Copied redacted diagnostics.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 560)
        .task {
            report = await DoctorChecker.inspect(registry: registry, accessibilityTrusted: accessibilityTrusted)
        }
    }

    private func checkReachability(for profile: RouterProfileV2) {
        checkingProfileID = profile.id
        let secret: String
        if profile.authMode.requiresSecret {
            secret = (try? credentials.read(profileID: profile.id)) ?? ""
        } else {
            secret = ""
        }
        Task {
            let result = await DoctorChecker.checkRouterReachability(profile: profile, secret: secret)
            switch result {
            case .reachable(let code, let latency):
                reachabilityResults[profile.id] = "Reachable (HTTP \(code), \(latency) ms)"
            case .refused(let code, let hint):
                reachabilityResults[profile.id] = "HTTP \(code): \(hint)"
            case .unreachable(let hint):
                reachabilityResults[profile.id] = hint
            }
            checkingProfileID = nil
        }
    }

    private func iconName(for status: DoctorCheckStatus) -> String {
        switch status {
        case .ok: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failing: return "xmark.octagon.fill"
        }
    }

    private func color(for status: DoctorCheckStatus) -> Color {
        switch status {
        case .ok: return .green
        case .warning: return .orange
        case .failing: return .red
        }
    }
}
