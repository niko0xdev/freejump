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
    let onPermissionDecision: (String, Bool) -> Void
    @State private var tail = TranscriptTailPolicy()
    private let coordinate = "freejump-transcript-viewport"
    private let tailID = "freejump-transcript-tail"

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(items) { item in
                            TranscriptItemCard(
                                item: item,
                                agentName: agentName,
                                onPermissionDecision: onPermissionDecision
                            )
                        }
                        Color.clear.frame(height: 1).accessibilityHidden(true).id(tailID)
                    }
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
                        .buttonStyle(.borderedProminent)
                        .padding(8)
                    }
                }
            }
        }
    }
}

private struct TranscriptItemCard: View {
    let item: TranscriptItem
    let agentName: String
    let onPermissionDecision: (String, Bool) -> Void
    @State private var showThinking = false

    var body: some View {
        switch item.kind {
        case .user(let text):
            VStack(alignment: .leading, spacing: 4) {
                Text(Localizer.string("label.you")).font(.caption.bold())
                Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .combine)

        case .assistant(let text, let thinking, let isIncomplete, let receipt):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(agentName).font(.caption.bold())
                    if isIncomplete {
                        Text(Localizer.string("label.incomplete"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.2), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                if !thinking.isEmpty {
                    DisclosureGroup(Localizer.string("label.thinking"), isExpanded: $showThinking) {
                        Text(thinking)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption)
                }
                Text(text.isEmpty ? Localizer.string("label.waiting") : text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let receipt {
                    Text(receipt).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))

        case .toolCall(let call):
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text("\(Localizer.string("label.tool_call")): \(call.name)")
                        .font(.caption.weight(.semibold))
                }
                if !call.inputSummary.isEmpty {
                    Text(call.inputSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityElement(children: .combine)

        case .toolResult(let result):
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: result.isError ? "xmark.circle" : "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(result.isError ? Color.red : Color.green)
                        .accessibilityHidden(true)
                    Text("\(Localizer.string("label.tool_result"))\(result.name.map { ": \($0)" } ?? "")")
                        .font(.caption.weight(.semibold))
                }
                if !result.outputSummary.isEmpty {
                    Text(result.outputSummary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityElement(children: .combine)

        case .permissionRequest(let request, let decision):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised")
                        .foregroundStyle(.orange).accessibilityHidden(true)
                    Text("\(Localizer.string("label.permission_request")): \(request.toolName)")
                        .font(.caption.weight(.semibold))
                }
                if !request.summary.isEmpty {
                    Text(request.summary)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                }
                if let decision {
                    Text(decision == .allowedOnce ? Localizer.string("action.allow_once") : Localizer.string("action.deny"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(decision == .allowedOnce ? Color.green : Color.secondary)
                } else {
                    HStack {
                        Button(Localizer.string("action.deny")) {
                            onPermissionDecision(request.requestID, false)
                        }
                        .keyboardShortcut(.cancelAction)
                        Button(Localizer.string("action.allow_once")) {
                            onPermissionDecision(request.requestID, true)
                        }
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)

        case .diagnostic(let message):
            Text(message)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .padding(.horizontal, 4)
        }
    }
}
