import AppKit
import SwiftUI
import FreeJumpCore

/// Searchable, sanitized Action Audit Log sheet (opt-in, zero typed text or secrets).
struct AuditLogSheet: View {
    let onClose: () -> Void

    @State private var entries: [ActionAuditEntry] = []
    @State private var query: String = ""
    @State private var copiedStatus = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.string("audit.title"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(Localizer.string("audit.subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .buttonStyle(FJPrimaryButtonStyle())
            }

            HStack(spacing: 8) {
                TextField(Localizer.string("audit.search_placeholder"), text: $query)
                    .textFieldStyle(FJTextFieldStyle())
                    .onChange(of: query) { _, _ in
                        reload()
                    }
                Button(copiedStatus ? Localizer.string("action.copied") : Localizer.string("audit.export_json")) {
                    Task {
                        let json = await ActionAuditLog.shared.exportJSON()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(json, forType: .string)
                        copiedStatus = true
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedStatus = false
                    }
                }
                .buttonStyle(FJSecondaryButtonStyle())
                Button(Localizer.string("audit.clear"), role: .destructive) {
                    Task {
                        await ActionAuditLog.shared.clear()
                        reload()
                    }
                }
                .buttonStyle(FJSecondaryButtonStyle())
            }

            if entries.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 24))
                        .foregroundStyle(FJTheme.textTertiary)
                    Text(Localizer.string("audit.empty"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(entry.toolName)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            Text("· \(entry.appName)")
                                .font(.system(size: 12))
                                .foregroundStyle(FJTheme.textSecondary)
                            Spacer()
                            FJStatusBadge(
                                text: entry.outcome,
                                tone: entry.outcome == "verified" || entry.outcome == "ok" ? .success : .neutral,
                                showDot: false
                            )
                        }
                        Text("\(entry.executionPath) · \(entry.approvalDecision) · \(entry.timestampISO8601)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
        .frame(width: 600, height: 420)
        .background(FJTheme.bgSurface)
        .onAppear(perform: reload)
    }

    private func reload() {
        let q = query
        Task {
            entries = await ActionAuditLog.shared.fetch(query: q, limit: 200)
        }
    }
}

/// Review sheet shown after stopping "Show Me Once" workflow recording.
/// Converts sanitized semantic AX steps into a validated `AppSkillPack`.
struct WorkflowReviewSheet: View {
    let steps: [RecordedWorkflowStep]
    let onSaved: (AppSkillPack) -> Void
    let onClose: () -> Void

    @State private var workflowName: String = ""
    @State private var editableSteps: [RecordedWorkflowStep] = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(Localizer.string("workflow.review_title"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(Localizer.string("workflow.review_desc"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
            }

            TextField(Localizer.string("workflow.name_placeholder"), text: $workflowName)
                .textFieldStyle(FJTextFieldStyle())

            if editableSteps.isEmpty {
                Text(Localizer.string("workflow.empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(FJTheme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List($editableSteps) { $step in
                    HStack(spacing: 8) {
                        Text(step.actionKind.rawValue)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(FJTheme.accentDefault)
                            .frame(width: 72, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.appName) · \(step.targetRole)")
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textTertiary)
                            TextField("Label", text: $step.targetLabel)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                        }
                        if let param = step.parameterName {
                            Text(param)
                                .font(.system(size: 11, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(FJTheme.bgHover, in: Capsule())
                        }
                    }
                }
                .frame(minHeight: 160, maxHeight: 240)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.statusError)
            }

            HStack {
                Spacer()
                Button(Localizer.string("action.cancel"), action: onClose)
                    .buttonStyle(FJSecondaryButtonStyle())
                Button(Localizer.string("workflow.save_skill_btn")) {
                    let cleanName = workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanName.isEmpty else {
                        errorMessage = Localizer.string("workflow.name_required")
                        return
                    }
                    let pack = WorkflowToSkillPackConverter.convert(name: cleanName, steps: editableSteps)
                    Task {
                        do {
                            _ = try await AppSkillPackStore.shared.savePack(pack)
                            onSaved(pack)
                            onClose()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(FJPrimaryButtonStyle())
                .disabled(editableSteps.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(FJTheme.bgSurface)
        .onAppear {
            editableSteps = steps
            if let first = steps.first {
                workflowName = "\(first.appName) workflow"
            }
        }
    }
}
