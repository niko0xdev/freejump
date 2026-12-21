import AppKit
import CoreGraphics
import FreeJumpCore
import SwiftUI

/// Adapter forwarding `AgentPresenceEvent`s into `@MainActor TargetOverlayController`.
struct TargetOverlayPresenceSink: AgentPresenceSink {
    func emit(_ event: AgentPresenceEvent) {
        Task { @MainActor in
            TargetOverlayController.shared.handle(event)
        }
    }
}

/// Click-through, screenshot-invisible (`sharingType = .none`) multi-display overlay controller.
/// Maintains one `OverlayPanel` per `NSScreen`, projects all coordinates through
/// `DisplayCoordinateMapper`, renders the virtual agent cursor, component/window highlights,
/// approval pulse, and Guide-mode annotations, and orders out all panels with zero idle work.
@MainActor
final class TargetOverlayController {
    static let shared = TargetOverlayController()
    static let showOutlineDefaultsKey = AgentPresencePreferences.legacyOutlineKey

    private final class OverlayPanel: NSPanel {
        let displayID: CGDirectDisplayID

        init(screen: NSScreen, displayID: CGDirectDisplayID) {
            self.displayID = displayID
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
    private final class ScreenOverlayState: ObservableObject {
        struct LocalHighlight: Identifiable, Equatable {
            let id: UInt64
            let rect: CGRect
            let phase: AgentPresencePhase
            let label: String
            let labelOrigin: CGPoint
            let colorIndex: Int?
        }

        struct LocalCursor: Equatable {
            let point: CGPoint
            let trail: [CGPoint]
            let phase: AgentPresencePhase
            let chipText: String
            let rippleID: UInt64?
            let dimmed: Bool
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

        @Published var screenSize: CGSize
        @Published var highlights: [LocalHighlight] = []
        @Published var cursor: LocalCursor?
        @Published var reduceMotion: Bool = false
        @Published var increaseContrast: Bool = false
        @Published var boxes: [GuideBox] = []
        @Published var arrows: [GuideArrow] = []
        @Published var steps: [GuideStep] = []
        @Published var labels: [GuideLabel] = []

        init(screenSize: CGSize) {
            self.screenSize = screenSize
        }

        var hasContent: Bool {
            !highlights.isEmpty || cursor != nil || !boxes.isEmpty || !arrows.isEmpty || !steps.isEmpty || !labels.isEmpty
        }

        func clearPresence() {
            highlights.removeAll()
            cursor = nil
        }

        func clearGuide() {
            boxes.removeAll()
            arrows.removeAll()
            steps.removeAll()
            labels.removeAll()
        }
    }

    // Stored in global Quartz coordinates so annotations survive display moves/reconnects.
    private enum StoredGuideAnnotation {
        case box(x: Double, y: Double, width: Double, height: Double, label: String?)
        case arrow(x1: Double, y1: Double, x2: Double, y2: Double, label: String?)
        case step(number: Int, x: Double, y: Double, label: String?)
        case label(x: Double, y: Double, text: String)
    }

    private struct AgentPointerShape: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.88, y: rect.minY + rect.height * 0.42))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.48, y: rect.minY + rect.height * 0.56))
            p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.30, y: rect.maxY))
            p.closeSubpath()
            return p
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
            let angle = atan2(to.y - ctrl.y, to.x - ctrl.x)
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

    private struct HighlightFrameView: View {
        let highlight: ScreenOverlayState.LocalHighlight
        let reduceMotion: Bool
        let increaseContrast: Bool

        @State private var pulseHigh = false
        @State private var sweepProgress: CGFloat = -0.35
        @State private var shakeOffset: CGFloat = 0

        private static let workerPalette: [Color] = [
            Color(red: 0.878, green: 0.706, blue: 0.353),
            Color(red: 0.22, green: 0.74, blue: 0.97),
            Color(red: 0.34, green: 0.80, blue: 0.56),
            Color(red: 0.78, green: 0.52, blue: 0.96),
        ]

        private var accentColor: Color {
            if let idx = highlight.colorIndex, highlight.phase != .awaitingApproval && highlight.phase != .failed {
                return Self.workerPalette[abs(idx) % Self.workerPalette.count]
            }
            switch highlight.phase {
            case .awaitingApproval:
                return Color(red: 0.96, green: 0.62, blue: 0.04) // Amber
            case .failed:
                return Color(red: 0.94, green: 0.27, blue: 0.27) // Red
            case .looking:
                return Color(red: 0.22, green: 0.74, blue: 0.97) // Sky
            case .acting, .done, .thinking:
                return Color(red: 0.878, green: 0.706, blue: 0.353) // Gold accent
            }
        }

        private var lineWidth: CGFloat {
            let base: CGFloat = highlight.phase == .awaitingApproval ? 3.0 : 2.5
            return increaseContrast ? base + 1.5 : base
        }

        private var pillBackground: Color {
            increaseContrast ? Color.black.opacity(0.95) : Color.black.opacity(0.82)
        }

        var body: some View {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accentColor.opacity(highlight.phase == .looking ? 0.06 : 0.09))
                    .overlay {
                        if highlight.phase == .looking && !reduceMotion {
                            GeometryReader { geo in
                                LinearGradient(
                                    colors: [.clear, accentColor.opacity(0.28), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: max(36, geo.size.width * 0.35))
                                .offset(x: geo.size.width * sweepProgress)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(accentColor, lineWidth: lineWidth)
                    )
                    .shadow(color: accentColor.opacity(increaseContrast ? 0.65 : 0.4), radius: highlight.phase == .awaitingApproval ? (pulseHigh ? 12 : 4) : 6)
                    .opacity(highlight.phase == .awaitingApproval && !reduceMotion ? (pulseHigh ? 1.0 : 0.52) : 1.0)
                    .frame(width: max(12, highlight.rect.width), height: max(12, highlight.rect.height))
                    .position(x: highlight.rect.midX + shakeOffset, y: highlight.rect.midY)

                if !highlight.label.isEmpty {
                    Text(verbatim: highlight.label)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(pillBackground, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                increaseContrast ? Color.white.opacity(0.9) : accentColor.opacity(0.75),
                                lineWidth: increaseContrast ? 1.5 : 1
                            )
                        )
                        .offset(x: highlight.labelOrigin.x + shakeOffset, y: highlight.labelOrigin.y)
                }
            }
            .id("\(highlight.id)-\(highlight.phase.rawValue)")
            .onAppear {
                if highlight.phase == .awaitingApproval && !reduceMotion {
                    withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                        pulseHigh = true
                    }
                } else if highlight.phase == .looking && !reduceMotion {
                    sweepProgress = -0.35
                    withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                        sweepProgress = 1.15
                    }
                } else if highlight.phase == .failed && !reduceMotion {
                    Task { @MainActor in
                        let offsets: [CGFloat] = [-6, 6, -4, 4, 0]
                        for off in offsets {
                            withAnimation(.linear(duration: 0.04)) {
                                shakeOffset = off
                            }
                            try? await Task.sleep(for: .milliseconds(45))
                        }
                    }
                }
            }
        }
    }

    private struct VirtualCursorView: View {
        let cursor: ScreenOverlayState.LocalCursor
        let reduceMotion: Bool
        let increaseContrast: Bool

        @State private var rippleExpanded = false

        private var accentColor: Color {
            switch cursor.phase {
            case .awaitingApproval:
                return Color(red: 0.96, green: 0.62, blue: 0.04)
            case .failed:
                return Color(red: 0.94, green: 0.27, blue: 0.27)
            case .looking:
                return Color(red: 0.22, green: 0.74, blue: 0.97)
            case .acting, .done, .thinking:
                return Color(red: 0.878, green: 0.706, blue: 0.353)
            }
        }

        var body: some View {
            ZStack(alignment: .topLeading) {
                if !reduceMotion {
                    ForEach(Array(cursor.trail.enumerated()), id: \.offset) { idx, pt in
                        let fraction = Double(idx + 1) / Double(max(1, cursor.trail.count + 1))
                        Circle()
                            .fill(accentColor.opacity(0.28 * fraction))
                            .frame(width: 6 + CGFloat(fraction) * 4, height: 6 + CGFloat(fraction) * 4)
                            .position(pt)
                    }
                }

                if let rippleID = cursor.rippleID, !reduceMotion {
                    Circle()
                        .stroke(accentColor, lineWidth: 2.5)
                        .frame(width: rippleExpanded ? 54 : 18, height: rippleExpanded ? 54 : 18)
                        .opacity(rippleExpanded ? 0.0 : 0.95)
                        .position(cursor.point)
                        .id(rippleID)
                        .onAppear {
                            rippleExpanded = false
                            withAnimation(.easeOut(duration: 0.45)) {
                                rippleExpanded = true
                            }
                        }
                }

                HStack(alignment: .top, spacing: 2) {
                    AgentPointerShape()
                        .fill(accentColor)
                        .overlay(
                            AgentPointerShape()
                                .stroke(increaseContrast ? Color.white : Color.black.opacity(0.8), lineWidth: increaseContrast ? 2 : 1.4)
                        )
                        .frame(width: 18, height: 22)
                        .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)

                    Text(verbatim: cursor.chipText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(increaseContrast ? Color.black.opacity(0.96) : Color.black.opacity(0.82), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                increaseContrast ? Color.white.opacity(0.9) : accentColor.opacity(0.75),
                                lineWidth: increaseContrast ? 1.5 : 1
                            )
                        )
                        .offset(x: 2, y: 12)
                }
                .opacity(cursor.dimmed ? 0.55 : 1.0)
                .offset(x: cursor.point.x, y: cursor.point.y)
                .animation(
                    reduceMotion
                        ? .easeInOut(duration: 0.12)
                        : .easeInOut(duration: UserDefaultsActionSpeedPreferences.shared.speed.cursorGlideSeconds),
                    value: cursor.point
                )
            }
            .allowsHitTesting(false)
        }
    }

    private struct ScreenOverlayView: View {
        @ObservedObject var state: ScreenOverlayState

        private let gold = Color(red: 0.878, green: 0.706, blue: 0.353)

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.clear

                ForEach(state.boxes) { box in
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(gold, lineWidth: state.increaseContrast ? 3.5 : 2.5)
                            .background(gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            .shadow(color: gold.opacity(0.45), radius: 8)
                            .frame(width: max(14, box.rect.width), height: max(14, box.rect.height))
                            .position(x: box.rect.midX, y: box.rect.midY)
                        if let label = box.label, !label.isEmpty {
                            Text(verbatim: label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(state.increaseContrast ? 0.95 : 0.84), in: Capsule())
                                .overlay(Capsule().stroke(gold.opacity(0.75), lineWidth: 1))
                                .position(
                                    x: max(56, min(box.rect.midX, state.screenSize.width - 56)),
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
                            Text(verbatim: label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.84), in: Capsule())
                                .position(
                                    x: max(56, min((arrow.from.x + arrow.to.x) / 2, state.screenSize.width - 56)),
                                    y: max(20, min((arrow.from.y + arrow.to.y) / 2 - 18, state.screenSize.height - 20))
                                )
                        }
                    }
                }

                ForEach(state.steps) { step in
                    HStack(spacing: 6) {
                        Text(verbatim: "\(step.number)")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 24, height: 24)
                            .background(gold, in: Circle())
                            .shadow(color: gold.opacity(0.55), radius: 6)
                        if let label = step.label, !label.isEmpty {
                            Text(verbatim: label)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.84), in: Capsule())
                        }
                    }
                    .position(
                        x: max(54, min(step.point.x, state.screenSize.width - 80)),
                        y: max(22, min(step.point.y, state.screenSize.height - 22))
                    )
                }

                ForEach(state.labels) { tag in
                    Text(verbatim: tag.text)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.84), in: Capsule())
                        .overlay(Capsule().stroke(gold.opacity(0.5), lineWidth: 1))
                        .position(
                            x: max(60, min(tag.point.x, state.screenSize.width - 60)),
                            y: max(22, min(tag.point.y, state.screenSize.height - 22))
                        )
                }

                ForEach(state.highlights) { highlight in
                    HighlightFrameView(
                        highlight: highlight,
                        reduceMotion: state.reduceMotion,
                        increaseContrast: state.increaseContrast
                    )
                }

                if let cursor = state.cursor {
                    VirtualCursorView(
                        cursor: cursor,
                        reduceMotion: state.reduceMotion,
                        increaseContrast: state.increaseContrast
                    )
                }
            }
            .frame(width: state.screenSize.width, height: state.screenSize.height, alignment: .topLeading)
            .allowsHitTesting(false)
        }
    }

    private let preferences = AgentPresencePreferences.shared
    private var panelsByDisplayID: [CGDirectDisplayID: (panel: OverlayPanel, state: ScreenOverlayState)] = [:]
    private var screenObserver: NSObjectProtocol?
    private var accessibilityObserver: NSObjectProtocol?
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?

    private var fence = AgentPresenceGenerationFence()
    private var highlightTracker = MultiAgentHighlightTracker(maxSimultaneousHighlights: 3)
    private var activeEvent: AgentPresenceEvent?
    private var lastCursorQuartzPoint: AgentPresencePoint?
    private var cursorTrailQuartzPoints: [AgentPresencePoint] = []
    private var lastMouseEventPoint: CGPoint?
    private var userTookOverPointer = false
    private var guideAnnotations: [StoredGuideAnnotation] = []
    private var clearPresenceTask: Task<Void, Never>?
    private var guideDismissTask: Task<Void, Never>?

    private init() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildPanels()
            }
        }
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadSettings()
            }
        }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let accessibilityObserver { NotificationCenter.default.removeObserver(accessibilityObserver) }
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
    }

    func reloadSettings() {
        let mode = preferences.mode
        if mode == .off {
            clearPresenceTask?.cancel()
            activeEvent = nil
            stopPointerTakeoverMonitors()
            for entry in panelsByDisplayID.values {
                entry.state.clearPresence()
            }
            orderOutEmptyPanels()
            return
        }
        if mode != .cursorAndHighlight {
            stopPointerTakeoverMonitors()
        }
        reprojectAll()
    }

    func clearImmediately() {
        clearPresenceTask?.cancel()
        clearPresenceTask = nil
        guideDismissTask?.cancel()
        guideDismissTask = nil
        activeEvent = nil
        highlightTracker.clearAll()
        userTookOverPointer = false
        cursorTrailQuartzPoints.removeAll()
        guideAnnotations.removeAll()
        stopPointerTakeoverMonitors()
        for entry in panelsByDisplayID.values {
            entry.state.clearPresence()
            entry.state.clearGuide()
            entry.panel.orderOut(nil)
        }
    }

    func showAction(quartzPoint: (Double, Double)?, label: String) {
        let pt = quartzPoint.map { AgentPresencePoint(x: $0.0, y: $0.1) }
        handle(AgentPresenceEvent(
            generation: max(1, fence.highestGeneration),
            phase: .acting,
            point: pt,
            label: PresenceLabelSanitiser.sanitizeRaw(label),
            backend: .local
        ))
    }

    func handle(_ event: AgentPresenceEvent) {
        guard fence.shouldAccept(event) else { return }

        let mode = preferences.mode
        guard mode != .off else {
            clearPresenceStateOnly()
            return
        }

        clearPresenceTask?.cancel()
        clearPresenceTask = nil

        if event.phase == .acting {
            userTookOverPointer = false
        }

        if let pt = event.point, pt.isFinite {
            if let prev = lastCursorQuartzPoint, prev != pt {
                cursorTrailQuartzPoints.append(prev)
                if cursorTrailQuartzPoints.count > 3 {
                    cursorTrailQuartzPoints.removeFirst(cursorTrailQuartzPoints.count - 3)
                }
            }
            lastCursorQuartzPoint = pt
        } else if let rect = event.targetRect, rect.isValid {
            if let prev = lastCursorQuartzPoint, prev != rect.center {
                cursorTrailQuartzPoints.append(prev)
                if cursorTrailQuartzPoints.count > 3 {
                    cursorTrailQuartzPoints.removeFirst(cursorTrailQuartzPoints.count - 3)
                }
            }
            lastCursorQuartzPoint = rect.center
        }

        activeEvent = event
        highlightTracker.ingest(event)
        syncPanels()
        reprojectAll()

        switch event.phase {
        case .thinking, .looking, .acting, .awaitingApproval:
            if mode == .cursorAndHighlight {
                startPointerTakeoverMonitorsIfNeeded()
            } else {
                stopPointerTakeoverMonitors()
            }

        case .done, .failed:
            stopPointerTakeoverMonitors()
            // Clear overlay well within 1 second on normal completion or failure.
            let delayMS: Int = (event.phase == .failed) ? 650 : 450
            clearPresenceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMS))
                guard !Task.isCancelled, let self else { return }
                self.clearPresenceStateOnly()
            }
        }
    }

    func apply(_ command: OverlayAnnotationCommand) {
        if case .clear = command {
            clearImmediately()
            return
        }
        guard preferences.mode != .off else { return }

        switch command {
        case .actionPulse(let x, let y, let label):
            let pt = (x != nil && y != nil) ? AgentPresencePoint(x: x!, y: y!) : nil
            handle(AgentPresenceEvent(
                generation: max(1, fence.highestGeneration),
                phase: .acting,
                point: pt,
                label: PresenceLabelSanitiser.sanitizeRaw(label),
                backend: .fastGUI
            ))
            return

        case .box(let x, let y, let w, let h, let label):
            let safe = label.map { PresenceLabelSanitiser.sanitizeRaw($0) }
            guideAnnotations.append(.box(x: x, y: y, width: w, height: h, label: safe))
            if guideAnnotations.count > 18 { guideAnnotations.removeFirst() }

        case .arrow(let x1, let y1, let x2, let y2, let label):
            let safe = label.map { PresenceLabelSanitiser.sanitizeRaw($0) }
            guideAnnotations.append(.arrow(x1: x1, y1: y1, x2: x2, y2: y2, label: safe))
            if guideAnnotations.count > 18 { guideAnnotations.removeFirst() }

        case .step(let number, let x, let y, let label):
            let safe = label.map { PresenceLabelSanitiser.sanitizeRaw($0) }
            guideAnnotations.append(.step(number: number, x: x, y: y, label: safe))
            if guideAnnotations.count > 24 { guideAnnotations.removeFirst() }

        case .label(let x, let y, let text):
            guideAnnotations.append(.label(x: x, y: y, text: PresenceLabelSanitiser.sanitizeRaw(text)))
            if guideAnnotations.count > 18 { guideAnnotations.removeFirst() }

        case .clear:
            return
        }

        syncPanels()
        reprojectAll()
        scheduleGuideDismiss()
    }

    private func clearPresenceStateOnly() {
        clearPresenceTask?.cancel()
        clearPresenceTask = nil
        activeEvent = nil
        highlightTracker.clearAll()
        userTookOverPointer = false
        cursorTrailQuartzPoints.removeAll()
        stopPointerTakeoverMonitors()
        for entry in panelsByDisplayID.values {
            entry.state.clearPresence()
        }
        orderOutEmptyPanels()
    }

    private func scheduleGuideDismiss() {
        guideDismissTask?.cancel()
        guideDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self else { return }
            self.guideAnnotations.removeAll()
            for entry in self.panelsByDisplayID.values {
                entry.state.clearGuide()
            }
            self.orderOutEmptyPanels()
        }
    }

    private func startPointerTakeoverMonitorsIfNeeded() {
        guard globalPointerMonitor == nil && localPointerMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown]
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handlePointerEvent(event)
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handlePointerEvent(event)
            return event
        }
    }

    private func stopPointerTakeoverMonitors() {
        if let globalPointerMonitor {
            NSEvent.removeMonitor(globalPointerMonitor)
            self.globalPointerMonitor = nil
        }
        if let localPointerMonitor {
            NSEvent.removeMonitor(localPointerMonitor)
            self.localPointerMonitor = nil
        }
        lastMouseEventPoint = nil
    }

    private func handlePointerEvent(_ event: NSEvent) {
        let loc = NSEvent.mouseLocation
        let dist: Double
        if let prev = lastMouseEventPoint {
            dist = hypot(Double(loc.x - prev.x), Double(loc.y - prev.y))
        } else {
            dist = 0
        }
        lastMouseEventPoint = loc

        let isDown = (event.type == .leftMouseDown || event.type == .rightMouseDown)
        let injected = InjectedInputTracker.isInjected(event.cgEvent)
        let posting = InjectedInputTracker.shared.isPosting
        if PointerTakeoverClassifier.isUserPointerTakeover(
            isMouseDown: isDown,
            isInjectedEvent: injected,
            isTrackerPosting: posting,
            movementDistance: dist
        ) {
            if !userTookOverPointer {
                userTookOverPointer = true
                reprojectAll()
            }
        }
    }

    private func currentDisplays() -> [(display: DisplayDescriptor, screen: NSScreen)] {
        var result: [(DisplayDescriptor, NSScreen)] = []
        let primaryID = CGMainDisplayID()
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                continue
            }
            let id = CGDirectDisplayID(num.uint32Value)
            let b = CGDisplayBounds(id)
            let rect = AgentPresenceRect(x: Double(b.origin.x), y: Double(b.origin.y), width: Double(b.size.width), height: Double(b.size.height))
            guard rect.isValid else { continue }
            let desc = DisplayDescriptor(
                id: id,
                quartzBounds: rect,
                scaleFactor: Double(screen.backingScaleFactor),
                isPrimary: id == primaryID
            )
            result.append((desc, screen))
        }
        return result
    }

    private func syncPanels() {
        let activeScreens = currentDisplays()
        let activeIDs = Set(activeScreens.map(\.display.id))

        for (id, entry) in panelsByDisplayID where !activeIDs.contains(id) {
            entry.panel.orderOut(nil)
            panelsByDisplayID.removeValue(forKey: id)
        }

        for item in activeScreens {
            let id = item.display.id
            if let existing = panelsByDisplayID[id] {
                if existing.panel.frame != item.screen.frame {
                    existing.panel.setFrame(item.screen.frame, display: false)
                    existing.state.screenSize = item.screen.frame.size
                }
            } else {
                let panel = OverlayPanel(screen: item.screen, displayID: id)
                let state = ScreenOverlayState(screenSize: item.screen.frame.size)
                panel.contentViewController = NSHostingController(rootView: ScreenOverlayView(state: state))
                panelsByDisplayID[id] = (panel, state)
            }
        }
    }

    private func rebuildPanels() {
        syncPanels()
        reprojectAll()
    }

    private func reprojectAll() {
        let activeScreens = currentDisplays()
        let descriptors = activeScreens.map(\.display)
        let mode = preferences.mode
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        for entry in panelsByDisplayID.values {
            entry.state.reduceMotion = reduceMotion
            entry.state.increaseContrast = increaseContrast
            entry.state.clearPresence()
            entry.state.clearGuide()
        }

        guard mode != .off, !descriptors.isEmpty else {
            orderOutEmptyPanels()
            return
        }

        // 1. Project Guide annotations stored in global Quartz coordinates.
        for ann in guideAnnotations {
            switch ann {
            case .box(let x, let y, let w, let h, let label):
                let qRect = AgentPresenceRect(x: x, y: y, width: w, height: h)
                for mapped in DisplayCoordinateMapper.mapRect(qRect, displays: descriptors) {
                    guard let st = panelsByDisplayID[mapped.displayID]?.state else { continue }
                    let r = mapped.localRect
                    st.boxes.append(ScreenOverlayState.GuideBox(
                        rect: CGRect(x: r.x, y: r.y, width: r.width, height: r.height),
                        label: label
                    ))
                }
            case .arrow(let x1, let y1, let x2, let y2, let label):
                let p1 = AgentPresencePoint(x: x1, y: y1)
                let p2 = AgentPresencePoint(x: x2, y: y2)
                if let m1 = DisplayCoordinateMapper.mapPoint(p1, displays: descriptors),
                   let desc = descriptors.first(where: { $0.id == m1.displayID }),
                   let st = panelsByDisplayID[m1.displayID]?.state {
                    let localEnd = CGPoint(x: p2.x - desc.quartzBounds.x, y: p2.y - desc.quartzBounds.y)
                    st.arrows.append(ScreenOverlayState.GuideArrow(
                        from: CGPoint(x: m1.localPoint.x, y: m1.localPoint.y),
                        to: localEnd,
                        label: label
                    ))
                }
            case .step(let number, let x, let y, let label):
                if let m = DisplayCoordinateMapper.mapPoint(AgentPresencePoint(x: x, y: y), displays: descriptors),
                   let st = panelsByDisplayID[m.displayID]?.state {
                    st.steps.append(ScreenOverlayState.GuideStep(
                        number: number,
                        point: CGPoint(x: m.localPoint.x, y: m.localPoint.y),
                        label: label
                    ))
                }
            case .label(let x, let y, let text):
                if let m = DisplayCoordinateMapper.mapPoint(AgentPresencePoint(x: x, y: y), displays: descriptors),
                   let st = panelsByDisplayID[m.displayID]?.state {
                    st.labels.append(ScreenOverlayState.GuideLabel(
                        point: CGPoint(x: m.localPoint.x, y: m.localPoint.y),
                        text: text
                    ))
                }
            }
        }

        // 2. Project active presence highlights (capped at 3) & virtual cursor (lease holder only).
        for event in highlightTracker.visibleHighlights() {
            if let rect = event.targetRect, rect.isValid {
                let displayLabel: String
                if let wName = event.workerName, !wName.isEmpty {
                    displayLabel = PresenceLabelSanitiser.sanitizeRaw("\(wName) · \(event.label)")
                } else {
                    displayLabel = event.label
                }
                for mapped in DisplayCoordinateMapper.mapRect(rect, displays: descriptors) {
                    guard let entry = panelsByDisplayID[mapped.displayID] else { continue }
                    let r = mapped.localRect
                    let approxWidth = max(68.0, min(280.0, Double(displayLabel.count) * 7.2 + 22.0))
                    let placement = DisplayCoordinateMapper.clampLabel(
                        for: r,
                        labelSize: (width: approxWidth, height: 24.0),
                        displaySize: (width: Double(entry.state.screenSize.width), height: Double(entry.state.screenSize.height))
                    )
                    entry.state.highlights.append(ScreenOverlayState.LocalHighlight(
                        id: event.sequence,
                        rect: CGRect(x: r.x, y: r.y, width: r.width, height: r.height),
                        phase: event.phase,
                        label: displayLabel,
                        labelOrigin: CGPoint(x: placement.origin.x, y: placement.origin.y),
                        colorIndex: event.workerColorIndex
                    ))
                }
            }
        }

        if let event = highlightTracker.pointerEvent() ?? activeEvent, event.holdsForegroundLease {
            // Virtual agent cursor (only in `.cursorAndHighlight` mode and not hidden by human pointer takeover).
            if mode == .cursorAndHighlight && !userTookOverPointer {
                let targetQuartzPoint: AgentPresencePoint?
                if let pt = event.point, pt.isFinite {
                    targetQuartzPoint = pt
                } else if let rect = event.targetRect, rect.isValid {
                    targetQuartzPoint = rect.center
                } else if let last = lastCursorQuartzPoint {
                    targetQuartzPoint = last
                } else if event.phase == .thinking,
                          let primary = descriptors.first(where: { $0.isPrimary }) ?? descriptors.first {
                    targetQuartzPoint = AgentPresencePoint(
                        x: primary.quartzBounds.x + primary.quartzBounds.width / 2.0,
                        y: primary.quartzBounds.y + primary.quartzBounds.height - 130.0
                    )
                } else {
                    targetQuartzPoint = nil
                }

                if let qpt = targetQuartzPoint,
                   let mapped = DisplayCoordinateMapper.mapPoint(qpt, displays: descriptors),
                   let desc = descriptors.first(where: { $0.id == mapped.displayID }),
                   let entry = panelsByDisplayID[mapped.displayID] {
                    let localTrail: [CGPoint] = cursorTrailQuartzPoints.compactMap { tpt in
                        guard desc.quartzBounds.contains(tpt) else { return nil }
                        return CGPoint(x: tpt.x - desc.quartzBounds.x, y: tpt.y - desc.quartzBounds.y)
                    }
                    let isClickLike = (event.phase == .acting) && (
                        event.toolKind == MacToolName.click.rawValue
                        || event.toolKind == MacToolName.press.rawValue
                        || event.toolKind == "element_press"
                    )
                    let chip = "FreeJump · \(event.backend.displayName)"
                    entry.state.cursor = ScreenOverlayState.LocalCursor(
                        point: CGPoint(x: mapped.localPoint.x, y: mapped.localPoint.y),
                        trail: localTrail,
                        phase: event.phase,
                        chipText: chip,
                        rippleID: isClickLike ? event.sequence : nil,
                        dimmed: (event.phase == .thinking)
                    )
                }
            }
        }

        orderOutEmptyPanels()
    }

    private func orderOutEmptyPanels() {
        for entry in panelsByDisplayID.values {
            if entry.state.hasContent {
                entry.panel.orderFrontRegardless()
            } else {
                entry.panel.orderOut(nil)
            }
        }
    }
}
