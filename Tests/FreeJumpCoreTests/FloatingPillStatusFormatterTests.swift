import Foundation
import Testing
@testable import FreeJumpCore

@Suite("FloatingPillStatusFormatter")
struct FloatingPillStatusFormatterTests {
    @Test("Stopping state always shows stopping label as status")
    func stoppingOverridesTranscript() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Open Safari")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "Working on it", thinking: "", isIncomplete: false, receipt: nil))
        ]
        let status = FloatingPillStatusFormatter.runningStatus(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: true
        )
        #expect(status == FloatingPillRunningStatus(kind: .status, text: "Stopping…"))
        #expect(FloatingPillStatusFormatter.runningLine(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: true
        ) == "Stopping…")
    }

    @Test("Multi-line streaming assistant text preserves inline Markdown on latest line")
    func latestAssistantLinePreservesInlineMarkdown() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Check repo")),
            TranscriptItem(
                turnID: turn,
                kind: .assistant(
                    text: "## Plan\n- Inspecting files\n> Checking **git** `status`\tnow\n\n",
                    thinking: "",
                    isIncomplete: false,
                    receipt: nil
                )
            )
        ]
        let status = FloatingPillStatusFormatter.runningStatus(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        )
        #expect(status == FloatingPillRunningStatus(kind: .message, text: "Checking **git** `status` now"))

        let boldBullet = [
            TranscriptItem(turnID: turn, kind: .user("Check")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "**Important** update", thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.runningStatus(
            transcript: boldBullet,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == FloatingPillRunningStatus(kind: .message, text: "**Important** update"))
    }

    @Test("Newer tool call returns typed .tool status with summary")
    func activeToolCallLine() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Read notes")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "Let me look.", thinking: "", isIncomplete: false, receipt: nil)),
            TranscriptItem(turnID: turn, kind: .toolCall(ToolCallEvent(callID: "c1", name: "Bash", inputSummary: "npm test -- --watch=false"))),
            TranscriptItem(turnID: turn, kind: .toolCall(ToolCallEvent(callID: "c2", name: "read_tree", inputSummary: "")))
        ]
        #expect(FloatingPillStatusFormatter.runningStatus(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == FloatingPillRunningStatus(kind: .tool, text: "read_tree"))

        let withSummary = Array(transcript.dropLast())
        #expect(FloatingPillStatusFormatter.runningStatus(
            transcript: withSummary,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == FloatingPillRunningStatus(kind: .tool, text: "Bash · npm test -- --watch=false"))
    }

    @Test("Falls back when only user prompt or blank assistant text is present")
    func fallbackStatus() {
        let turn = UUID()
        let onlyUser = [TranscriptItem(turnID: turn, kind: .user("Hi"))]
        #expect(FloatingPillStatusFormatter.runningStatus(
            transcript: onlyUser,
            fallbackStatus: "Thinking…",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == FloatingPillRunningStatus(kind: .status, text: "Thinking…"))

        let blankAssistant = [
            TranscriptItem(turnID: turn, kind: .user("Hi")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "   \n-  \n```\n", thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.runningStatus(
            transcript: blankAssistant,
            fallbackStatus: "Thinking…",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == FloatingPillRunningStatus(kind: .status, text: "Thinking…"))
    }

    @Test("Completed markdown preserves multiline formatting and falls back to diagnostic")
    func completedMarkdown() {
        let turn = UUID()
        #expect(FloatingPillStatusFormatter.latestCompletedMarkdown(transcript: []) == "")

        let md = """
        # Done
        - Updated **config**
        ```sh
        npm test
        ```
        """
        let withAssistant = [
            TranscriptItem(turnID: turn, kind: .user("Status?")),
            TranscriptItem(turnID: turn, kind: .assistant(text: md, thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedMarkdown(transcript: withAssistant) == md)

        let withDiagnostic = [
            TranscriptItem(turnID: turn, kind: .user("Run")),
            TranscriptItem(turnID: turn, kind: .diagnostic("Timed out after 30s"))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedMarkdown(transcript: withDiagnostic) == "Timed out after 30s")

        let withReceiptOnly = [
            TranscriptItem(turnID: turn, kind: .user("Check")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "", thinking: "", isIncomplete: true, receipt: "Incomplete: API HTTP 500"))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedMarkdown(transcript: withReceiptOnly) == "Incomplete: API HTTP 500")
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: withReceiptOnly) == "Incomplete: API HTTP 500")

        let longText = String(repeating: "word ", count: 60)
        let truncated = FloatingPillStatusFormatter.latestCompletedMarkdown(
            transcript: [
                TranscriptItem(turnID: turn, kind: .user("Long")),
                TranscriptItem(turnID: turn, kind: .assistant(text: longText, thinking: "", isIncomplete: false, receipt: nil))
            ],
            maxLength: 40
        )
        #expect(truncated.count <= 40)
        #expect(truncated.hasSuffix("…"))
    }

    @Test("Completed summary extracts cleaned plain assistant text or diagnostic fallback")
    func completedSummary() {
        let turn = UUID()
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: []) == "")

        let withAssistant = [
            TranscriptItem(turnID: turn, kind: .user("Status?")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "# Done\n- Updated **config**\n  successfully.", thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: withAssistant) == "Done Updated **config** successfully.")
    }
}
