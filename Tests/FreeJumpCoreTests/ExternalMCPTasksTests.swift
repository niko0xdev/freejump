import Foundation
import Testing
@testable import FreeJumpCore

struct ExternalMCPTasksTests {
    @Test func scopedTaskContractRejectsPermissionOverrides() throws {
        let args = ["window_ref": "win_0123456789abcdef", "prompt": "Read the selected window"]
        let call = try ExternalMCPTaskCall.parse(ExternalMCPTaskCall.startName, arguments: args)
        #expect(call == .start(windowRef: "win_0123456789abcdef", prompt: "Read the selected window", mode: .readOnly))
        #expect(throws: MacToolContractError.self) {
            _ = try ExternalMCPTaskCall.parse(ExternalMCPTaskCall.startName,
                                              arguments: args.merging(["mode": "auto"]) { _, new in new })
        }
        let ask = try ExternalMCPTaskCall.parse(ExternalMCPTaskCall.startName,
                                                arguments: args.merging(["mode": "ask"]) { _, new in new })
        #expect(ask == .start(windowRef: "win_0123456789abcdef", prompt: "Read the selected window", mode: .ask))
        #expect(throws: MacToolContractError.self) {
            _ = try MacToolContractValidator.validate(toolName: ExternalMCPTaskCall.startName, arguments: args)
        }
    }

    @Test func cancellationIsScopedToTheRequestedTask() async {
        let registry = ExternalMCPTasks()
        let id = UUID()
        let unknown = UUID()
        #expect(await registry.start(id: id, operation: {
            try? await Task.sleep(for: .seconds(20))
            return .completed("late result")
        }))
        #expect(await registry.status(id) == .running)
        #expect(await registry.cancel(unknown) == nil)
        #expect(await !registry.start(id: unknown, operation: { .completed("") }))
        #expect(await registry.cancel(id) == .cancelling)
        for _ in 0..<100 {
            if await registry.status(id) == .cancelled { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await registry.status(id) == .cancelled)
    }
}
