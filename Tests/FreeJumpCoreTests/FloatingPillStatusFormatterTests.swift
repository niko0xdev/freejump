import Foundation
import Testing
@testable import FreeJumpCore

@Suite("FloatingPillStatusFormatter")
struct FloatingPillStatusFormatterTests {
    @Test("Stopping state always shows stopping label")
    func stoppingOverridesTranscript() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Open Safari")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "Working on it", thinking: "", isIncomplete: false, receipt: nil))
        ]
        let line = FloatingPillStatusFormatter.runningLine(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: true
        )
        #expect(line == "Stopping…")
    }

    @Test("Multi-line streaming assistant text returns latest cleaned line")
    func latestAssistantLine() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Check repo")),
            TranscriptItem(
                turnID: turn,
                kind: .assistant(
                    text: "## Plan\n- Inspecting files\n> Checking   git\tstatus now\n\n",
                    thinking: "",
                    isIncomplete: false,
                    receipt: nil
                )
            )
        ]
        let line = FloatingPillStatusFormatter.runningLine(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        )
        #expect(line == "Checking git status now")
    }

    @Test("Newer tool call overrides earlier assistant text")
    func activeToolCallLine() {
        let turn = UUID()
        let transcript = [
            TranscriptItem(turnID: turn, kind: .user("Read notes")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "Let me look.", thinking: "", isIncomplete: false, receipt: nil)),
            TranscriptItem(turnID: turn, kind: .toolCall(ToolCallEvent(callID: "c1", name: "list_windows", inputSummary: "TextEdit"))),
            TranscriptItem(turnID: turn, kind: .toolCall(ToolCallEvent(callID: "c2", name: "read_tree", inputSummary: "")))
        ]
        let lineWithEmptySummary = FloatingPillStatusFormatter.runningLine(
            transcript: transcript,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        )
        #expect(lineWithEmptySummary == "read_tree")

        let withSummary = Array(transcript.dropLast())
        let lineWithSummary = FloatingPillStatusFormatter.runningLine(
            transcript: withSummary,
            fallbackStatus: "Working",
            stoppingLabel: "Stopping…",
            isStopping: false
        )
        #expect(lineWithSummary == "list_windows · TextEdit")
    }

    @Test("Falls back when only user prompt or blank assistant text is present")
    func fallbackStatus() {
        let turn = UUID()
        let onlyUser = [TranscriptItem(turnID: turn, kind: .user("Hi"))]
        #expect(FloatingPillStatusFormatter.runningLine(
            transcript: onlyUser,
            fallbackStatus: "Thinking…",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == "Thinking…")

        let blankAssistant = [
            TranscriptItem(turnID: turn, kind: .user("Hi")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "   \n-  \n", thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.runningLine(
            transcript: blankAssistant,
            fallbackStatus: "Thinking…",
            stoppingLabel: "Stopping…",
            isStopping: false
        ) == "Thinking…")
    }

    @Test("Completed summary extracts cleaned assistant text or diagnostic fallback")
    func completedSummary() {
        let turn = UUID()
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: []) == "")

        let withAssistant = [
            TranscriptItem(turnID: turn, kind: .user("Status?")),
            TranscriptItem(turnID: turn, kind: .assistant(text: "# Done\n- Updated **config**\n  successfully.", thinking: "", isIncomplete: false, receipt: nil))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: withAssistant) == "Done Updated **config** successfully.")

        let withDiagnostic = [
            TranscriptItem(turnID: turn, kind: .user("Run")),
            TranscriptItem(turnID: turn, kind: .diagnostic("Timed out after 30s"))
        ]
        #expect(FloatingPillStatusFormatter.latestCompletedSummary(transcript: withDiagnostic) == "Timed out after 30s")

        let longText = String(repeating: "word ", count: 80)
        let truncated = FloatingPillStatusFormatter.latestCompletedSummary(
            transcript: [
                TranscriptItem(turnID: turn, kind: .user("Long")),
                TranscriptItem(turnID: turn, kind: .assistant(text: longText, thinking: "", isIncomplete: false, receipt: nil))
            ],
            maxLength: 40
        )
        #expect(truncated.count <= 40)
        #expect(truncated.hasSuffix("…"))
    }
}
