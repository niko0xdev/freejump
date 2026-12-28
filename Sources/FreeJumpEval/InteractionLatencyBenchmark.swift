import AppKit
import FreeJumpCore

/// Exercises real fixture button actions with controlled AX observations and a
/// 4 FPS frame source. No system mouse events or provider calls are made.
@MainActor
enum InteractionLatencyBenchmark {
    private enum Scenario: String, CaseIterable { case staticUI, animatedNeighbour, oldImage }

    private struct Sample: Codable {
        let scenario: String
        let verifiedMs: Double
        let wrongClicks: Int
        let refreshes: Int
        let verified: Bool
    }

    private struct Summary: Encodable {
        let scenario: String
        let samples: Int
        let medianMs: Double
        let p95Ms: Double
        let wrongClicks: Int
        let refreshes: Int
        let verified: Int
    }

    @MainActor
    private final class Fixture: NSObject {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 190),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let button = NSButton()
        let wrongButton = NSButton()
        let result = NSTextField(labelWithString: "Ready")
        var wrongClicks = 0
        var effectAt: TimeInterval?
        var misplaced = false
        var delayMs = 40

        override init() {
            super.init()
            window.title = "FreeJump Interaction Benchmark"
            window.isReleasedWhenClosed = false
            window.center()
            button.title = "Apply"
            button.target = self
            button.action = #selector(apply)
            button.frame = NSRect(x: 24, y: 62, width: 120, height: 28)
            wrongButton.title = "Other action"
            wrongButton.target = self
            wrongButton.action = #selector(otherAction)
            wrongButton.frame = NSRect(x: 185, y: 62, width: 140, height: 28)
            result.frame = NSRect(x: 24, y: 112, width: 280, height: 24)
            window.contentView?.addSubview(button)
            window.contentView?.addSubview(wrongButton)
            window.contentView?.addSubview(result)
            window.orderFrontRegardless()
        }

        func reset(_ scenario: Scenario, sample: Int) {
            wrongClicks = 0
            effectAt = nil
            result.stringValue = "Ready"
            delayMs = 32 + (sample * 17) % 37
            misplaced = scenario == .oldImage
            button.frame.origin.x = misplaced ? 185 : 24
            wrongButton.frame.origin.x = misplaced ? 24 : 185
        }

        func click(useFreshPoint: Bool) {
            let target = misplaced && !useFreshPoint ? wrongButton : button
            target.sendAction(target.action, to: target.target)
        }

        func read(at now: TimeInterval) -> String {
            if let effectAt, now >= effectAt { result.stringValue = "Verified" }
            return result.stringValue
        }

        @objc private func apply() {
            effectAt = ProcessInfo.processInfo.systemUptime + Double(delayMs) / 1_000
        }

        @objc private func otherAction() {
            wrongClicks += 1
        }
    }

    static func run(pairs: Int) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let fixture = Fixture()
        defer { fixture.window.close() }

        var samples: [Sample] = []
        for index in 0..<pairs {
            for scenario in Scenario.allCases {
                fixture.reset(scenario, sample: index)
                samples.append(await measure(fixture, scenario: scenario, index: index))
            }
        }
        let report = Scenario.allCases.map { scenario in
            let batch = samples.filter { $0.scenario == scenario.rawValue }
            let times = batch.map(\.verifiedMs).sorted()
            return Summary(
                scenario: scenario.rawValue, samples: batch.count,
                medianMs: (times[(times.count - 1) / 2] + times[times.count / 2]) / 2,
                p95Ms: times[Int(ceil(0.95 * Double(times.count))) - 1],
                wrongClicks: batch.reduce(0) { $0 + $1.wrongClicks },
                refreshes: batch.reduce(0) { $0 + $1.refreshes },
                verified: batch.filter(\.verified).count
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    }

    private static func measure(_ fixture: Fixture, scenario: Scenario, index: Int) async -> Sample {
        let now = { ProcessInfo.processInfo.systemUptime }
        let start = now()
        let mapping = ScreenMapping(shotWidth: 640, shotHeight: 400, displayOriginX: 0, displayOriginY: 0,
                                    displayWidthPt: 640, displayHeightPt: 400)
        let ring = FrameRing()
        func frame(_ timestamp: TimeInterval, _ cells: Set<FrameCell> = [], spinner: Bool = false) -> StreamedScreenFrame {
            StreamedScreenFrame(seq: 0, capturedAt: timestamp, width: 640, height: 400, displayID: 1, mapping: mapping,
                                changed: !cells.isEmpty, diffScore: cells.isEmpty ? 0 : 10,
                                changedCells: cells, changedRect: nil, isSpinnerActive: spinner)
        }
        let reference = ring.push(frame(start - (scenario == .oldImage ? 2.5 : 0.25))).seq
        if scenario == .oldImage {
            ring.push(frame(start - 2.25, [FrameCell(col: 10, row: 10)]))
            for i in 1...9 { ring.push(frame(start - Double(9 - i) * 0.25)) }
        }
        var refreshes = 0
        if ring.isPointStale(globalX: 105, globalY: 105, since: reference) {
            refreshes += 1
            try? await Task.sleep(for: .milliseconds(35))
        }
        fixture.click(useFreshPoint: refreshes > 0)
        if fixture.wrongClicks > 0 {
            // The same verification deadline applies to a click whose result does not appear.
            try? await Task.sleep(for: .milliseconds(230))
            refreshes += 1
            try? await Task.sleep(for: .milliseconds(35))
            fixture.click(useFreshPoint: true)
        }
        let clickAt = now()
        let speed = ActionSpeed.fast
        let pollMs = WindowSettleTracker.pollMilliseconds(speed: speed)
        var tracker = WindowSettleTracker(bounds: CGRect(x: 20, y: 60, width: 330, height: 230),
                                           baselineSignature: "Ready", frameSeq: ring.newest()?.seq,
                                           minimumReadInterval: Double(pollMs) / 1_000)
        let evaluator = SmartSettleEvaluator(
            config: .init(quietWindowSeconds: Double(speed.scaledSettleMilliseconds(200)) / 1_000,
                          reactCapSeconds: Double(speed.scaledSettleMilliseconds(420)) / 1_000,
                          extraCapSeconds: Double(speed.scaledSettleMilliseconds(300)) / 1_000),
            baselineFrameChanges: 0, baselineAXSignature: "Ready", startedAt: clickAt
        )
        var nextFrame = clickAt + Double(5 + (index * 41) % 245) / 1_000
        var verified = false
        while now() - start < 2 {
            let current = now()
            if current >= nextFrame {
                let animated = scenario == .animatedNeighbour
                ring.push(frame(nextFrame, animated ? [FrameCell(col: 56, row: 20)] : [], spinner: animated))
                nextFrame += 0.25
            }
            let ax = fixture.read(at: current)
            let observation = tracker.observe(signature: ax, isBusy: false, now: current, ring: ring)
            if case .settled = evaluator.evaluate(observation), ax == "Verified" {
                verified = true
                break
            }
            try? await Task.sleep(for: .milliseconds(pollMs))
        }
        return Sample(scenario: scenario.rawValue, verifiedMs: (now() - start) * 1_000,
                      wrongClicks: fixture.wrongClicks, refreshes: refreshes, verified: verified)
    }
}
