import AppKit
import CoreGraphics
import FreeJumpCore
import SwiftUI

/// Click-through, screenshot-invisible (`sharingType = .none`) visual feedback & Guide-mode overlay
/// inspired by Skydive & FreeFall. Renders:
/// - Animated target rings + labels for actions (`actionPulse`),
/// - Glowing outline boxes (`box`),
/// - Curved Bezier arrows with arrowheads (`arrow`),
/// - Numbered step badges (`step`),
/// - Glass callout tags (`label`),
/// with accurate multi-display Quartz-to-screen mapping via `CGDisplayBounds`.
@MainActor
final class TargetOverlayController {
    static let shared = TargetOverlayController()
    static let showOutlineDefaultsKey = "io.github.niko0xdev.freejump.show-target-outline"

    private final class OverlayPanel: NSPanel {
        init(screen: NSScreen) {
            super.init(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            level = .screenSaver
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            ignoresMouseEvents = true
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            sharingType = .none
            setFrame(screen.frame, display: false)
        }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class OverlayState: ObservableObject {
        struct ActionPulse: Identifiable {
            let id = UUID()
            let point: CGPoint?
            let label: String
        }
        struct GuideBox: Identifiable {
            let id = UUID()
            let rect: CGRect
            let label: String?
        }
        struct GuideArrow: Identifiable {
            let id = UUID()
            let from: CGPoint
            let to: CGPoint
            let label: String?
        }
        struct GuideStep: Identifiable {
            let id = UUID()
            let number: Int
            let point: CGPoint
            let label: String?
        }
        struct GuideLabel: Identifiable {
            let id = UUID()
            let point: CGPoint
            let text: String
        }

        @Published var pulse: ActionPulse?
        @Published var boxes: [GuideBox] = []
        @Published var arrows: [GuideArrow] = []
        @Published var steps: [GuideStep] = []
        @Published var labels: [GuideLabel] = []

        var hasAnyGuideAnnotation: Bool {
            !boxes.isEmpty || !arrows.isEmpty || !steps.isEmpty || !labels.isEmpty
        }

        func clearGuide() {
            boxes.removeAll()
            arrows.removeAll()
            steps.removeAll()
            labels.removeAll()
        }
    }

    private struct CurvedArrowShape: Shape {
        let from: CGPoint
        let to: CGPoint

        func path(in rect: CGRect) -> Path {
            var p = Path()
            let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            let dx = to.x - from.x
            let dy = to.y - from.y
            let dist = max(1, hypot(dx, dy))
            let curveOffset = min(42, dist * 0.18)
            let nx = -dy / dist
            let ny = dx / dist
            let ctrl = CGPoint(x: mid.x + nx * curveOffset, y: mid.y + ny * curveOffset)
            p.move(to: from)
            p.addQuadCurve(to: to, control: ctrl)
            return p
        }
    }

    private struct ArrowHeadShape: Shape {
        let from: CGPoint
        let to: CGPoint

        func path(in rect: CGRect) -> Path {
            let mid = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            let dx = to.x - from.x
            let dy = to.y - from.y
            let dist = max(1, hypot(dx, dy))
            let curveOffset = min(42, dist * 0.18)
            let ctrl = CGPoint(x: mid.x + (-dy / dist) * curveOffset, y: mid.y + (dx / dist) * curveOffset)
            let tx = to.x - ctrl.x
            let ty = to.y - ctrl.y
            let angle = atan2(ty, tx)
            let headLen: CGFloat = 13
            let spread: CGFloat = 0.45

            var p = Path()
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x - headLen * cos(angle - spread), y: to.y - headLen * sin(angle - spread)))
            p.move(to: to)
            p.addLine(to: CGPoint(x: to.x - headLen * cos(angle + spread), y: to.y - headLen * sin(angle + spread)))
            return p
        }
    }

    private struct OverlayCanvasView: View {
        @ObservedObject var state: OverlayState
        let screenSize: CGSize
        @State private var expanded = false

        private let gold = Color(red: 0.878, green: 0.706, blue: 0.353)

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.clear

                ForEach(state.boxes) { box in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(gold, lineWidth: 2.5)
                            .background(gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .shadow(color: gold.opacity(0.45), radius: 8)
                            .frame(width: max(14, box.rect.width), height: max(14, box.rect.height))
                            .position(x: box.rect.midX, y: box.rect.midY)
                        if let label = box.label, !label.isEmpty {
                            Text(label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.84), in: Capsule())
                                .overlay(Capsule().stroke(gold.opacity(0.65), lineWidth: 1))
                                .position(
                                    x: max(56, min(box.rect.midX, screenSize.width - 56)),
                                    y: max(18, box.rect.minY - 16)
                                )
                        }
                    }
                }

                ForEach(state.arrows) { arrow in
                    ZStack {
                        CurvedArrowShape(from: arrow.from, to: arrow.to)
                            .stroke(gold, style: StrokeStyle(lineWidth: 2.8, lineCap: .round))
                            .shadow(color: gold.opacity(0.4), radius: 5)
                        ArrowHeadShape(from: arrow.from, to: arrow.to)
                            .stroke(gold, style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                        if let label = arrow.label, !label.isEmpty {
                            Text(label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.84), in: Capsule())
                                .position(
                                    x: max(56, min((arrow.from.x + arrow.to.x) / 2, screenSize.width - 56)),
                                    y: max(20, min((arrow.from.y + arrow.to.y) / 2 - 18, screenSize.height - 20))
                                )
                        }
                    }
                }

                ForEach(state.steps) { step in
                    HStack(spacing: 6) {
                        Text("\(step.number)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 24, height: 24)
                            .background(gold, in: Circle())
                            .shadow(color: gold.opacity(0.55), radius: 6)
                        if let label = step.label, !label.isEmpty {
                            Text(label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.84), in: Capsule())
                        }
                    }
                    .position(
                        x: max(54, min(step.point.x, screenSize.width - 80)),
                        y: max(22, min(step.point.y, screenSize.height - 22))
                    )
                }

                ForEach(state.labels) { tag in
                    Text(tag.text)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.82), in: Capsule())
                        .overlay(Capsule().stroke(gold.opacity(0.5), lineWidth: 1))
                        .position(
                            x: max(60, min(tag.point.x, screenSize.width - 60)),
                            y: max(22, min(tag.point.y, screenSize.height - 22))
                        )
                }

                if let pulse = state.pulse {
                    if let pt = pulse.point {
                        ZStack {
                            Circle()
                                .stroke(gold, lineWidth: 2.5)
                                .frame(width: expanded ? 56 : 22, height: expanded ? 56 : 22)
                                .opacity(expanded ? 0.0 : 0.95)
                            Circle()
                                .fill(gold.opacity(0.18))
                                .stroke(gold, lineWidth: 2)
                                .frame(width: 24, height: 24)
                            Text(pulse.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.78), in: Capsule())
                                .offset(y: 26)
                        }
                        .position(x: max(40, min(pt.x, screenSize.width - 40)), y: max(30, min(pt.y, screenSize.height - 40)))
                        .id(pulse.id)
                        .onAppear {
                            expanded = false
                            withAnimation(.easeOut(duration: 0.65)) {
                                expanded = true
                            }
                        }
                    } else {
                        Text(pulse.label)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.76), in: Capsule())
                            .position(x: screenSize.width / 2, y: 76)
                            .id(pulse.id)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    private var panel: OverlayPanel?
    private let state = OverlayState()
    private var pulseDismissTask: Task<Void, Never>?
    private var guideDismissTask: Task<Void, Never>?

    private var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: Self.showOutlineDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: Self.showOutlineDefaultsKey)
    }

    func showAction(quartzPoint: (Double, Double)?, label: String) {
        if let qpt = quartzPoint {
            apply(.actionPulse(x: qpt.0, y: qpt.1, label: label))
        } else {
            apply(.actionPulse(x: nil, y: nil, label: label))
        }
    }

    func apply(_ command: OverlayAnnotationCommand) {
        if case .clear = command {
            pulseDismissTask?.cancel()
            guideDismissTask?.cancel()
            state.pulse = nil
            state.clearGuide()
            panel?.orderOut(nil)
            return
        }
        guard isEnabled else { return }

        let anchorPoint: CGPoint?
        switch command {
        case .actionPulse(let x, let y, _):
            anchorPoint = (x != nil && y != nil) ? CGPoint(x: x!, y: y!) : nil
        case .box(let x, let y, let w, let h, _):
            anchorPoint = CGPoint(x: x + w / 2, y: y + h / 2)
        case .arrow(let x1, let y1, _, _, _):
            anchorPoint = CGPoint(x: x1, y: y1)
        case .step(_, let x, let y, _):
            anchorPoint = CGPoint(x: x, y: y)
        case .label(let x, let y, _):
            anchorPoint = CGPoint(x: x, y: y)
        case .clear:
            return
        }

        guard let target = resolveScreenAndBounds(forQuartzPoint: anchorPoint) else { return }
        ensurePanel(for: target.screen)

        func toLocal(_ qx: Double, _ qy: Double) -> CGPoint {
            CGPoint(x: qx - Double(target.quartzBounds.minX), y: qy - Double(target.quartzBounds.minY))
        }

        switch command {
        case .actionPulse(let x, let y, let label):
            let localPt = (x != nil && y != nil) ? toLocal(x!, y!) : nil
            state.pulse = OverlayState.ActionPulse(point: localPt, label: label)
            panel?.orderFrontRegardless()
            pulseDismissTask?.cancel()
            pulseDismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(850))
                guard !Task.isCancelled, let self else { return }
                self.state.pulse = nil
                if !self.state.hasAnyGuideAnnotation {
                    self.panel?.orderOut(nil)
                }
            }

        case .box(let x, let y, let w, let h, let label):
            let origin = toLocal(x, y)
            state.boxes.append(OverlayState.GuideBox(rect: CGRect(x: origin.x, y: origin.y, width: w, height: h), label: label))
            if state.boxes.count > 8 { state.boxes.removeFirst() }
            scheduleGuideDismiss()

        case .arrow(let x1, let y1, let x2, let y2, let label):
            state.arrows.append(OverlayState.GuideArrow(from: toLocal(x1, y1), to: toLocal(x2, y2), label: label))
            if state.arrows.count > 8 { state.arrows.removeFirst() }
            scheduleGuideDismiss()

        case .step(let number, let x, let y, let label):
            state.steps.append(OverlayState.GuideStep(number: number, point: toLocal(x, y), label: label))
            if state.steps.count > 12 { state.steps.removeFirst() }
            scheduleGuideDismiss()

        case .label(let x, let y, let text):
            state.labels.append(OverlayState.GuideLabel(point: toLocal(x, y), text: text))
            if state.labels.count > 8 { state.labels.removeFirst() }
            scheduleGuideDismiss()

        case .clear:
            break
        }
    }

    private func scheduleGuideDismiss() {
        panel?.orderFrontRegardless()
        guideDismissTask?.cancel()
        guideDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self else { return }
            self.state.clearGuide()
            if self.state.pulse == nil {
                self.panel?.orderOut(nil)
            }
        }
    }

    private func resolveScreenAndBounds(forQuartzPoint qpt: CGPoint?) -> (screen: NSScreen, quartzBounds: CGRect)? {
        if let qpt {
            for screen in NSScreen.screens {
                if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    let bounds = CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
                    if bounds.contains(qpt) {
                        return (screen, bounds)
                    }
                }
            }
        }
        guard let fallback = NSScreen.main ?? NSScreen.screens.first else { return nil }
        if let num = fallback.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
            return (fallback, CGDisplayBounds(CGDirectDisplayID(num.uint32Value)))
        }
        return (fallback, fallback.frame)
    }

    private func ensurePanel(for targetScreen: NSScreen) {
        if let existing = panel {
            if existing.frame != targetScreen.frame {
                existing.setFrame(targetScreen.frame, display: false)
                let root = OverlayCanvasView(state: state, screenSize: targetScreen.frame.size)
                existing.contentViewController = NSHostingController(rootView: root)
            }
        } else {
            let win = OverlayPanel(screen: targetScreen)
            let root = OverlayCanvasView(state: state, screenSize: targetScreen.frame.size)
            win.contentViewController = NSHostingController(rootView: root)
            panel = win
        }
    }
}
