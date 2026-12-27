import AppKit
import FreeJumpCore
import SwiftUI

/// Non-activating floating bottom bar shown when FreeJump pauses for a human step
/// (sign-in, 2FA, CAPTCHA, macOS TCC dialog, or Agent Screen exchange).
/// Never steals keyboard focus from the user's window (`nonactivatingPanel`) and
/// hides itself from agent screenshots (`sharingType = .none`).
@MainActor
final class HumanHandoffBarController {
    static let shared = HumanHandoffBarController()

    private var panel: NSPanel?
    private var activeRequestID: UUID?

    private init() {}

    func show(
        request: HandoffRequest,
        onDone: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        dismiss()
        activeRequestID = request.id

        let view = HumanHandoffBarView(
            request: request,
            onDone: { [weak self] in
                self?.dismiss()
                onDone()
            },
            onStop: { [weak self] in
                self?.dismiss()
                onStop()
            }
        )

        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        let width = max(320, min(560, fitting.width))
        let height = max(44, fitting.height)

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = hosting

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vis = screen.visibleFrame
            let x = vis.midX - width / 2.0
            let y = vis.minY + 18.0
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.orderFrontRegardless()
        self.panel = panel
    }

    func dismiss(ifMatches id: UUID? = nil) {
        if let id, activeRequestID != id { return }
        activeRequestID = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct HumanHandoffBarView: View {
    let request: HandoffRequest
    let onDone: () -> Void
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.orange)
                .frame(width: 9, height: 9)

            VStack(alignment: .leading, spacing: 1) {
                Text(request.appName.map { "Your turn in \($0)" } ?? "Your turn")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(request.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(FJTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            Button("Stop", action: onStop)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(FJTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(FJTheme.bgSurface))

            Button("Click when done", action: onDone)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7).fill(FJTheme.accentDefault))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(FJTheme.borderSubtle, lineWidth: 0.75)
                )
        )
    }
}
