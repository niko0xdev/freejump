import SwiftUI
import FreeJumpCore

private struct TranscriptFrame: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

struct ChatTranscript: View {
    let bubbles: [Bubble]
    @State private var tail = TranscriptTailPolicy()
    private let coordinate = "freejump-transcript-viewport"
    private let tailID = "freejump-transcript-tail"

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(bubbles) { bubble in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(bubble.user ? "Bạn" : "FreeJump").font(.caption.bold())
                                Text(bubble.text.isEmpty ? "Đang chờ…" : bubble.text)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                if let receipt = bubble.receipt {
                                    Text(receipt).font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                        Color.clear.frame(height: 1).accessibilityHidden(true).id(tailID)
                    }
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: TranscriptFrame.self,
                                                   value: geometry.frame(in: .named(coordinate)))
                        }
                    }
                }
                .coordinateSpace(name: coordinate)
                .onPreferenceChange(TranscriptFrame.self) { frame in
                    guard let frame else { return }
                    tail.update(contentTop: frame.minY, bottomGap: frame.maxY - viewport.size.height)
                }
                .onChange(of: bubbles.last) { _, _ in
                    guard tail.followsTail else { return }
                    DispatchQueue.main.async {
                        if tail.followsTail { proxy.scrollTo(tailID, anchor: .bottom) }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !tail.followsTail {
                        Button("Xuống tin cuối") {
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
