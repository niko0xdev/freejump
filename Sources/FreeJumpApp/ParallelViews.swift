import SwiftUI
import FreeJumpCore

/// Renders a validated SubtaskPlan for user review: approve, remove subtasks, or reject.
struct SubtaskPlanCard: View {
    let plan: SubtaskPlan
    let windowLabel: (String) -> String?
    let onApprove: (SubtaskPlan) -> Void
    let onReject: () -> Void
    @State private var removedIDs: Set<String> = []

    private var activeSubtasks: [SubtaskSpec] {
        plan.subtasks.filter { !removedIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "square.split.2x2")
                    .foregroundStyle(FJTheme.accentDefault)
                Text(Localizer.string("parallel.plan.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Spacer()
                if plan.isReadOnly {
                    FJStatusBadge(text: Localizer.string("parallel.plan.read_only"), tone: .success)
                } else {
                    FJStatusBadge(text: Localizer.string("parallel.plan.requires_approval"), tone: .warning)
                }
            }

            ForEach(activeSubtasks) { sub in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: sub.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(FJTheme.textPrimary)
                            Text(verbatim: sub.resourceClass.rawValue)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                        if let ref = sub.assignedWindowRef {
                            Text(verbatim: windowLabel(ref) ?? ref)
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textSecondary)
                        } else if !sub.assignedApps.isEmpty {
                            Text(verbatim: sub.assignedApps.joined(separator: ", "))
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                    }
                    Spacer()
                    if activeSubtasks.count > 1 {
                        Button {
                            removedIDs.insert(sub.id)
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Localizer.format("parallel.plan.remove_a11y", sub.title))
                    }
                }
                .padding(.vertical, 3)
            }

            HStack(spacing: 8) {
                Spacer()
                Button(Localizer.string("parallel.plan.reject"), action: onReject)
                    .buttonStyle(FJSecondaryButtonStyle())
                Button(Localizer.string("parallel.plan.approve")) {
                    let filtered = SubtaskPlan(
                        planID: plan.planID,
                        subtasks: activeSubtasks,
                        failurePolicy: plan.failurePolicy,
                        maxParallelWorkers: plan.maxParallelWorkers
                    )
                    onApprove(filtered)
                }
                .buttonStyle(FJPrimaryButtonStyle())
            }
        }
        .padding(12)
        .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                .strokeBorder(FJTheme.accentDefault.opacity(0.45), lineWidth: 0.75)
        )
    }
}

/// Expanded-chat worker list with elapsed time, last status, and per-worker Cancel.
struct WorkerListView: View {
    let workers: [WorkerSnapshot]
    let onCancelWorker: (String) -> Void
    @State private var expandedIDs: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Localizer.format("parallel.workers.heading", workers.count))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(FJTheme.textSecondary)

            ForEach(workers) { worker in
                let tint = FJTheme.workerPalette[abs(worker.colorIndex) % FJTheme.workerPalette.count]
                let elapsed = max(0, (worker.endedAt ?? Date()).timeIntervalSince(worker.startedAt))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(verbatim: worker.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(FJTheme.textPrimary)
                                if !worker.assignedApps.isEmpty {
                                    Text(verbatim: worker.assignedApps.joined(separator: ", "))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(FJTheme.textTertiary)
                                }
                            }
                            Text(verbatim: "\(worker.lastStatus) · \(String(format: "%.1fs", elapsed))")
                                .font(.system(size: 11))
                                .foregroundStyle(FJTheme.textSecondary)
                        }
                        Spacer()
                        FJStatusBadge(
                            text: worker.state.rawValue,
                            tone: badgeTone(worker.state)
                        )
                        if !worker.state.isTerminal {
                            Button(Localizer.string("action.stop")) {
                                onCancelWorker(worker.id)
                            }
                            .buttonStyle(FJSecondaryButtonStyle())
                            .accessibilityLabel(Localizer.format("parallel.workers.cancel_a11y", worker.title))
                        }
                    }

                    if !worker.transcript.isEmpty {
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedIDs.contains(worker.id) },
                            set: { if $0 { expandedIDs.insert(worker.id) } else { expandedIDs.remove(worker.id) } }
                        )) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(worker.transcript.suffix(6)) { item in
                                    if case .assistant(let txt, _, _, _) = item.kind, !txt.isEmpty {
                                        Text(verbatim: txt)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(FJTheme.textSecondary)
                                    } else if case .toolCall(let call) = item.kind {
                                        Text(verbatim: "\(call.name): \(call.inputSummary)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(FJTheme.textTertiary)
                                    }
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Text(Localizer.string("parallel.workers.details"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(FJTheme.textTertiary)
                        }
                    }
                }
                .padding(10)
                .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                        .strokeBorder(tint.opacity(0.35), lineWidth: FJTheme.hairline)
                )
            }
        }
    }

    private func badgeTone(_ state: WorkerLifecycleState) -> StatusBadgeTone {
        switch state {
        case .completed: return .success
        case .failed, .timedOut: return .error
        case .waitingForApproval: return .warning
        case .running, .queued: return .live
        case .cancelled: return .neutral
        }
    }
}
