import AppKit
import CoreGraphics
import FreeJumpCore
import ScreenCaptureKit
import SwiftUI

/// Non-activating floating mini-preview of FreeJump's isolated Agent Desktop (`CGVirtualDisplay`).
/// Hidden from agent screenshots (`sharingType = .none`) and never steals focus from the user's window.
@MainActor
final class AgentDesktopPreviewController: NSObject, NSWindowDelegate {
    static let shared = AgentDesktopPreviewController()

    private var panel: NSPanel?
    private var previewState = AgentDesktopPreviewState()
    private var captureTask: Task<Void, Never>?
    private var onStopDesktop: (() -> Void)?
    private var isAgentBusy: Bool = false

    func setActiveTaskState(busy: Bool, statusText: String?) {
        isAgentBusy = busy
        let cleaned = statusText?.trimmingCharacters(in: .whitespacesAndNewlines)
        previewState.agentStatusLabel = (cleaned?.isEmpty == false) ? cleaned : nil
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func toggle(onStopDesktop: @escaping () -> Void) {
        if isVisible {
            close()
        } else {
            show(onStopDesktop: onStopDesktop)
        }
    }

    func show(onStopDesktop: @escaping () -> Void) {
        self.onStopDesktop = onStopDesktop
        if let panel {
            panel.orderFrontRegardless()
            startPolling()
            return
        }

        let view = AgentDesktopPreviewView(
            state: previewState,
            onBringHere: {
                Task {
                    if let top = AgentScreenManager.shared.topmostWindowOnAgentScreen() {
                        _ = await AgentScreenManager.shared.moveWindowToUserScreenForHandoff(pid: top.pid)
                    }
                }
            },
            onReturn: {
                Task {
                    for pid in AgentScreenManager.shared.handedOffPIDs() {
                        _ = await AgentScreenManager.shared.returnWindowToAgentScreen(pid: pid)
                    }
                }
            },
            onStop: { [weak self] in
                let callback = self?.onStopDesktop
                self?.close()
                callback?()
            }
        )

        let hosting = NSHostingView(rootView: view)
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 328),
            styleMask: [.nonactivatingPanel, .titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Agent Desktop Preview"
        panel.level = .floating
        panel.sharingType = .none
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 340, height: 240)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.contentView = hosting

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vis = screen.visibleFrame
            let x = vis.maxX - 496
            let y = vis.minY + 24
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.orderFrontRegardless()
        self.panel = panel
        startPolling()
    }

    func close() {
        captureTask?.cancel()
        captureTask = nil
        panel?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        captureTask?.cancel()
        captureTask = nil
    }

    private func startPolling() {
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await self.refreshFrame()
                let delayMS = self.isAgentBusy ? 220 : 850
                try? await Task.sleep(for: .milliseconds(delayMS))
            }
        }
    }

    private func refreshFrame() async {
        guard let snap = AgentScreenManager.shared.activeSnapshot() else {
            previewState.statusLabel = "Stopped"
            previewState.activeAppLabel = nil
            previewState.image = nil
            return
        }
        previewState.statusLabel = "Running \(snap.width)×\(snap.height)"
        if let top = AgentScreenManager.shared.topmostWindowOnAgentScreen() {
            previewState.activeAppLabel = top.windowTitle.isEmpty ? top.appName : "\(top.appName) — \(top.windowTitle)"
        } else {
            previewState.activeAppLabel = "Empty"
        }

        guard CGPreflightScreenCaptureAccess() else {
            previewState.hintMessage = "Grant Screen Recording to preview Agent Desktop."
            previewState.image = nil
            return
        }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == snap.displayID }) else {
                previewState.hintMessage = "Virtual display warming up..."
                return
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excludedApps = content.applications.filter { app in
                app.processID == ownPID || WindowScopeManager.isBlockedByPolicyOrDefault(
                    bundleIdentifier: app.bundleIdentifier,
                    appName: app.applicationName
                )
            }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let bounds = CGDisplayBounds(display.displayID)
            let logicalW = Double(bounds.width > 0 ? bounds.width : CGFloat(snap.width))
            let logicalH = Double(bounds.height > 0 ? bounds.height : CGFloat(snap.height))
            let scale = min(1.0, 960.0 / max(1.0, logicalW))

            let cfg = SCStreamConfiguration()
            cfg.width = max(1, Int((logicalW * scale).rounded()))
            cfg.height = max(1, Int((logicalH * scale).rounded()))
            cfg.showsCursor = true
            cfg.captureResolution = .nominal

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            previewState.hintMessage = nil
            previewState.image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        } catch {
            previewState.hintMessage = "Preview unavailable."
        }
    }
}

@MainActor
private final class AgentDesktopPreviewState: ObservableObject {
    @Published var image: NSImage?
    @Published var statusLabel: String = "Stopped"
    @Published var activeAppLabel: String?
    @Published var agentStatusLabel: String?
    @Published var hintMessage: String?
}

private struct AgentDesktopPreviewView: View {
    @ObservedObject var state: AgentDesktopPreviewState
    let onBringHere: () -> Void
    let onReturn: () -> Void
    let onStop: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.92)
                if let img = state.image {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    VStack(spacing: 6) {
                        Image(systemName: "display")
                            .font(.system(size: 26))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(state.hintMessage ?? state.statusLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Circle()
                    .fill(state.statusLabel.hasPrefix("Running") ? Color.green : Color.secondary)
                    .frame(width: 7, height: 7)
                Text(state.agentStatusLabel ?? state.activeAppLabel ?? state.statusLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(FJTheme.textPrimary)
                    .lineLimit(1)
                Spacer()
                Button("Bring Here", action: onBringHere)
                    .buttonStyle(FJSecondaryButtonStyle())
                    .controlSize(.small)
                Button("Return", action: onReturn)
                    .buttonStyle(FJSecondaryButtonStyle())
                    .controlSize(.small)
                Button("Stop Desktop", action: onStop)
                    .buttonStyle(FJSecondaryButtonStyle())
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(FJTheme.bgSurface)
        }
    }
}
