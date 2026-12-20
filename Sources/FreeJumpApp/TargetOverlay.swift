import AppKit
import SwiftUI

/// Click-through, screenshot-invisible (`sharingType = .none`) visual feedback overlay
/// inspired by Skydive & FreeFall. Shows an animated target ring + compact pill label
/// wherever FreeJump clicks, presses, drags, or scrolls (respecting `show-target-outline`).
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
            let point: CGPoint? // local AppKit coordinates within overlay window (origin top-left converted)
            let label: String
        }
        @Published var pulse: ActionPulse?
    }

    private struct OverlayCanvasView: View {
        @ObservedObject var state: OverlayState
        let screenSize: CGSize
        @State private var expanded = false

        var body: some View {
            ZStack(alignment: .topLeading) {
                Color.clear
                if let pulse = state.pulse {
                    if let pt = pulse.point {
                        ZStack {
                            Circle()
                                .stroke(Color(red: 0.878, green: 0.706, blue: 0.353), lineWidth: 2.5)
                                .frame(width: expanded ? 56 : 22, height: expanded ? 56 : 22)
                                .opacity(expanded ? 0.0 : 0.95)
                            Circle()
                                .fill(Color(red: 0.878, green: 0.706, blue: 0.353).opacity(0.18))
                                .stroke(Color(red: 0.878, green: 0.706, blue: 0.353), lineWidth: 2)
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
    private var dismissTask: Task<Void, Never>?

    private var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: Self.showOutlineDefaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: Self.showOutlineDefaultsKey)
    }

    func showAction(quartzPoint: (Double, Double)?, label: String) {
        guard isEnabled else { return }
        let targetScreen: NSScreen
        if let qpt = quartzPoint,
           let matched = NSScreen.screens.first(where: { screen in
               let f = screen.frame
               return qpt.0 >= Double(f.minX) && qpt.0 <= Double(f.maxX)
           }) {
            targetScreen = matched
        } else if let primary = NSScreen.main ?? NSScreen.screens.first {
            targetScreen = primary
        } else {
            return
        }

        if panel == nil {
            let win = OverlayPanel(screen: targetScreen)
            let root = OverlayCanvasView(state: state, screenSize: targetScreen.frame.size)
            win.contentViewController = NSHostingController(rootView: root)
            panel = win
        } else if let panel, panel.frame != targetScreen.frame {
            panel.setFrame(targetScreen.frame, display: false)
        }

        let localPt: CGPoint?
        if let qpt = quartzPoint {
            // SwiftUI ZStack in overlay window has origin top-left matching Quartz screen Y relative to screen top.
            localPt = CGPoint(x: qpt.0 - Double(targetScreen.frame.minX), y: qpt.1)
        } else {
            localPt = nil
        }

        state.pulse = OverlayState.ActionPulse(point: localPt, label: label)
        panel?.orderFrontRegardless()

        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            self?.state.pulse = nil
            self?.panel?.orderOut(nil)
        }
    }
}
