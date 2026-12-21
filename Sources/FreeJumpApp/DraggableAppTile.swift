import AppKit
import SwiftUI

enum FreeJumpBundleLocator {
    /// Resolves the running `.app` bundle URL so drag-and-drop and Finder reveal
    /// always point at `FreeJump.app` (never a nested helper executable).
    static func appBundleURL() -> URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            return bundleURL
        }
        var current = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        for _ in 0..<5 {
            if current.pathExtension == "app" {
                return current
            }
            current.deleteLastPathComponent()
        }
        return bundleURL
    }

    static func revealInFinder() {
        let url = appBundleURL()
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func copyPath() {
        let url = appBundleURL()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    static func relaunch() {
        let url = appBundleURL()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.35; /usr/bin/open \"$1\"", "_", url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        } catch {
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
                DispatchQueue.main.async {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}

/// Real AppKit `NSDraggingSource` tile representing `FreeJump.app` as a file URL
/// (`NSURL`) so users can drag it directly into macOS System Settings → Privacy & Security.
struct DraggableAppTile: View {
    var title: String = FreeJumpBundleLocator.appBundleURL().lastPathComponent
    var subtitle: String = Localizer.string("perm_drag.subtitle")
    var compact: Bool = false

    var body: some View {
        ZStack {
            HStack(spacing: compact ? 10 : 12) {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: compact ? 32 : 44, height: compact ? 32 : 44)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: compact ? 12.5 : 13.5, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: compact ? 11 : 11.5))
                        .foregroundStyle(FJTheme.textSecondary)
                }

                Spacer()

                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, compact ? 12 : 14)
            .padding(.vertical, compact ? 9 : 12)
            .background(FJTheme.bgSurface, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous)
                    .strokeBorder(
                        FJTheme.borderEmphasized.opacity(0.8),
                        style: StrokeStyle(lineWidth: 1.25, dash: [5, 3])
                    )
            )

            // Invisible AppKit dragging overlay capturing mouseDragged and starting NSDraggingSession.
            DraggableAppDragOverlay(fileURL: FreeJumpBundleLocator.appBundleURL(), dragImage: appIcon)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(subtitle)")
    }

    private var appIcon: NSImage {
        let icon = NSWorkspace.shared.icon(forFile: FreeJumpBundleLocator.appBundleURL().path)
        icon.size = NSSize(width: 48, height: 48)
        return icon
    }
}

private struct DraggableAppDragOverlay: NSViewRepresentable {
    let fileURL: URL
    let dragImage: NSImage

    func makeNSView(context: Context) -> DragSourceView {
        let view = DragSourceView()
        view.fileURL = fileURL
        view.dragImage = dragImage
        return view
    }

    func updateNSView(_ nsView: DragSourceView, context: Context) {
        nsView.fileURL = fileURL
        nsView.dragImage = dragImage
    }

    final class DragSourceView: NSView, NSDraggingSource {
        var fileURL: URL?
        var dragImage: NSImage?
        private var dragStartPoint: NSPoint?
        private var cursorPushed = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            dragStartPoint = convert(event.locationInWindow, from: nil)
            if !cursorPushed {
                NSCursor.closedHand.push()
                cursorPushed = true
            }
        }

        override func mouseUp(with event: NSEvent) {
            popCursorIfNeeded()
            dragStartPoint = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let fileURL else { return }
            let current = convert(event.locationInWindow, from: nil)
            if let start = dragStartPoint, hypot(current.x - start.x, current.y - start.y) < 3 {
                return
            }

            let draggingItem = NSDraggingItem(pasteboardWriter: fileURL as NSURL)
            let image = (dragImage?.copy() as? NSImage) ?? NSWorkspace.shared.icon(forFile: fileURL.path)
            image.size = NSSize(width: 48, height: 48)
            let frame = NSRect(x: current.x - 24, y: current.y - 24, width: 48, height: 48)
            draggingItem.setDraggingFrame(frame, contents: image)

            dragStartPoint = nil
            beginDraggingSession(with: [draggingItem], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            popCursorIfNeeded()
        }

        private func popCursorIfNeeded() {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
    }
}

/// Just the `FreeJump.app` icon, draggable as a file URL. Used by the compact
/// drag-to-grant helper that docks under System Settings.
struct DraggableAppIcon: View {
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
            DraggableAppDragOverlay(fileURL: FreeJumpBundleLocator.appBundleURL(), dragImage: appIcon)
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(FreeJumpBundleLocator.appBundleURL().lastPathComponent)
        .accessibilityHint(Localizer.string("perm_drag.drag_hint"))
    }

    private var appIcon: NSImage {
        let icon = NSWorkspace.shared.icon(forFile: FreeJumpBundleLocator.appBundleURL().path)
        icon.size = NSSize(width: 48, height: 48)
        return icon
    }
}
