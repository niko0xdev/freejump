import Foundation
import Testing
@testable import FreeJumpCore

@Suite("LocalInstantCommandRouter")
struct LocalInstantCommandRouterTests {
    @Test("Recognises EN and VI explicit remember commands (global and per-app)")
    func explicitRememberMatches() {
        #expect(LocalInstantCommandRouter.matchMemoryCommand("remember that I prefer concise replies") == .remember(scope: .global, appName: nil, text: "I prefer concise replies"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("Please remember: reply in Vietnamese") == .remember(scope: .global, appName: nil, text: "reply in Vietnamese"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("remember for Slack that cmd+shift+m opens Activity") == .remember(scope: .app, appName: "Slack", text: "cmd+shift+m opens Activity"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("nhớ rằng tôi thích trả lời ngắn gọn") == .remember(scope: .global, appName: nil, text: "tôi thích trả lời ngắn gọn"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("hãy nhớ là dùng tiếng Việt") == .remember(scope: .global, appName: nil, text: "dùng tiếng Việt"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("ghi nhớ giúp tôi luôn kiểm tra Inbox trước") == .remember(scope: .global, appName: nil, text: "luôn kiểm tra Inbox trước"))
        #expect(LocalInstantCommandRouter.matchMemoryCommand("nhớ cho Slack rằng cmd+shift+m mở Activity") == .remember(scope: .app, appName: "Slack", text: "cmd+shift+m mở Activity"))
    }

    @Test("Recognises EN and VI forget-last commands")
    func forgetLastMatches() {
        #expect(LocalInstantCommandRouter.matchMemoryCommand("forget that") == .forgetLast)
        #expect(LocalInstantCommandRouter.matchMemoryCommand("undo remember") == .forgetLast)
        #expect(LocalInstantCommandRouter.matchMemoryCommand("quên đi") == .forgetLast)
        #expect(LocalInstantCommandRouter.matchMemoryCommand("quên cái vừa nhớ") == .forgetLast)
    }

    @Test("Rejects near-misses and questions so they reach the AI engine")
    func rejectsNearMisses() {
        let nearMisses = [
            "I remember meeting her yesterday",
            "Do you remember what I said?",
            "What do you remember about Slack?",
            "remember when we shipped v0.7?",
            "tôi nhớ hôm qua có họp",
            "bạn có nhớ mật khẩu wifi không?",
            "check slack xem có tin nhắn mới không"
        ]
        for s in nearMisses {
            #expect(LocalInstantCommandRouter.matchMemoryCommand(s) == nil, "Should NOT trigger on: \(s)")
        }
    }
}
