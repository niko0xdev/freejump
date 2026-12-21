import SwiftUI
import FreeJumpCore

private struct TranscriptFrame: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

struct ChatTranscript: View {
    let items: [TranscriptItem]
    let agentName: String
    let workspaceName: String
    let permissionModeName: String
    let onPermissionDecision: (String, Bool) -> Void
    var onUndoMemory: ((UUID, String) -> Void)? = nil
    @State private var tail = TranscriptTailPolicy()
    private let coordinate = "freejump-transcript-viewport"
    private let tailID = "freejump-transcript-tail"

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(items) { item in
                            TranscriptItemCard(
                                item: item,
                                agentName: agentName,
                                workspaceName: workspaceName,
                                permissionModeName: permissionModeName,
                                onPermissionDecision: onPermissionDecision,
                                onUndoMemory: onUndoMemory
                            )
                            .transition(.opacity.combined(with: .offset(y: 6)))
                        }
                        Color.clear.frame(height: 1).accessibilityHidden(true).id(tailID)
                    }
                    .padding(.vertical, 6)
                    .animation(FJMotion.snappy, value: items.count)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(
                                key: TranscriptFrame.self,
                                value: geometry.frame(in: .named(coordinate))
                            )
                        }
                    }
                }
                .coordinateSpace(name: coordinate)
                .onPreferenceChange(TranscriptFrame.self) { frame in
                    guard let frame else { return }
                    tail.update(contentTop: frame.minY, bottomGap: frame.maxY - viewport.size.height)
                }
                .onChange(of: items.last) { _, _ in
                    guard tail.followsTail else { return }
                    DispatchQueue.main.async {
                        if tail.followsTail { proxy.scrollTo(tailID, anchor: .bottom) }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !tail.followsTail {
                        Button(Localizer.string("action.jump_to_tail")) {
                            tail.jumpToTail()
                            proxy.scrollTo(tailID, anchor: .bottom)
                        }
                        .buttonStyle(FJPrimaryButtonStyle())
                        .padding(10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(FJMotion.snappy, value: tail.followsTail)
            }
        }
    }
}

private struct TranscriptItemCard: View {
    let item: TranscriptItem
    let agentName: String
    let workspaceName: String
    let permissionModeName: String
    let onPermissionDecision: (String, Bool) -> Void
    var onUndoMemory: ((UUID, String) -> Void)? = nil
    @State private var showThinking = false

    var body: some View {
        switch item.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 40)
                Text(text)
                    .font(.system(size: 13.5))
                    .foregroundStyle(FJTheme.accentOn)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(FJTheme.accentDefault, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .accessibilityElement(children: .combine)

        case .assistant(let text, let thinking, let isIncomplete, let receipt):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    FreeJumpBrandMark(size: 16)
                    Text(agentName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    if isIncomplete {
                        FJStatusBadge(text: Localizer.string("label.incomplete"), tone: .warning)
                    }
                }
                if !thinking.isEmpty {
                    DisclosureGroup(isExpanded: $showThinking) {
                        Text(thinking)
                            .font(.system(size: 12))
                            .foregroundStyle(FJTheme.textSecondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } label: {
                        Text(Localizer.string("label.thinking"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(FJTheme.textTertiary)
                    }
                }
                if text.isEmpty {
                    Text(Localizer.string("label.waiting"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(FJTheme.textTertiary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    MarkdownText(markdown: text, fontSize: 13.5, inline: false, textColor: FJTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let receipt {
                    Text(receipt)
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textTertiary)
                }
            }
            .padding(13)
            .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
            )

        case .toolCall(let call):
            FJStepTimelineRow(
                state: .running,
                title: "\(Localizer.string("label.tool_call")): \(call.name)",
                meta: call.inputSummary.isEmpty ? nil : String(call.inputSummary.prefix(48))
            )
            .accessibilityElement(children: .combine)

        case .toolResult(let result):
            FJStepTimelineRow(
                state: result.isError ? .error : .done,
                title: result.name ?? Localizer.string("label.tool_result"),
                meta: result.isError ? "error" : "verified"
            )
            .accessibilityElement(children: .combine)

        case .permissionRequest(let request, let decision):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(FJTheme.statusWarning)
                        .accessibilityHidden(true)
                    Text(Localizer.format("permission.agent_wants", agentName, request.toolName))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                }
                if !request.summary.isEmpty {
                    Text(request.summary)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(FJTheme.textPrimary)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(FJTheme.bgInput, in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                                .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
                        )
                }
                Text(Localizer.format("permission.context_line", workspaceName, permissionModeName))
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textSecondary)

                if let decision {
                    FJStatusBadge(
                        text: decision == .allowedOnce ? Localizer.string("action.allow_once") : Localizer.string("action.deny"),
                        tone: decision == .allowedOnce ? .success : .neutral
                    )
                } else {
                    HStack(spacing: 8) {
                        Button(Localizer.string("action.deny")) {
                            onPermissionDecision(request.requestID, false)
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        Button(Localizer.string("action.allow_once")) {
                            onPermissionDecision(request.requestID, true)
                        }
                        .buttonStyle(FJPrimaryButtonStyle())
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(FJTheme.statusWarningBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(FJTheme.statusWarning.opacity(0.45), lineWidth: 0.75)
            )
            .accessibilityElement(children: .contain)

        case .memoryConfirmation(let entryID, let message, let isError, let undone):
            HStack(spacing: 10) {
                Image(systemName: isError ? "exclamationmark.triangle.fill" : (undone ? "arrow.uturn.backward.circle" : "checkmark.circle.fill"))
                    .font(.system(size: 13))
                    .foregroundStyle(isError ? FJTheme.statusWarning : (undone ? FJTheme.textTertiary : FJTheme.statusSuccess))
                    .accessibilityHidden(true)
                Text(undone ? Localizer.string("memory.status.undone") : message)
                    .font(.system(size: 12.5))
                    .foregroundStyle(FJTheme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let entryID, !isError, !undone, let onUndoMemory {
                    Button(Localizer.string("action.undo")) {
                        onUndoMemory(item.id, entryID)
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                    .accessibilityLabel(Localizer.string("action.undo"))
                }
            }
            .padding(11)
            .background(isError ? FJTheme.statusWarningBg.opacity(0.6) : FJTheme.bgBody.opacity(0.75), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
            )
            .accessibilityElement(children: .contain)

        case .diagnostic(let message):
            Text(message)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(FJTheme.textTertiary)
                .lineLimit(1)
                .padding(.horizontal, 8)
        }
    }
}
