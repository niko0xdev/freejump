import AppKit
import SwiftUI
import FreeJumpCore

/// Own keyboard interception at the NSTextView boundary, after the input
/// manager has a chance to finish a marked (IME composition) string.
/// Supports automatic word-wrapping, dynamic vertical growth/shrink, and
/// drag-to-move when empty inside the compact floating pill.
struct ChatComposer: NSViewRepresentable {
    @Binding var draft: String
    var compactSingleLine: Bool = false
    var minHeight: CGFloat = 22
    var maxHeight: CGFloat = 128
    var onHeightChange: ((CGFloat) -> Void)? = nil
    let onSend: () -> Void

    func makeCoordinator() -> Bridge { Bridge(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        let view = Editor(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(
            width: max(120, scroll.contentSize.width),
            height: .greatestFiniteMagnitude
        )
        view.textContainer?.lineBreakMode = .byWordWrapping
        view.textContainerInset = compactSingleLine ? NSSize(width: 4, height: 3) : NSSize(width: 10, height: 5)
        view.font = compactSingleLine ? .systemFont(ofSize: 13) : .systemFont(ofSize: 13.5)
        view.textColor = .labelColor
        view.insertionPointColor = NSColor(FJTheme.accentDefault)
        view.drawsBackground = false
        view.setAccessibilityLabel(Localizer.string("accessibility.composer"))
        view.delegate = context.coordinator
        view.string = draft
        view.compactPillMode = compactSingleLine
        view.minMeasuredHeight = minHeight
        view.maxMeasuredHeight = maxHeight
        view.onSend = { [weak owner = context.coordinator] in owner?.parent.onSend() }
        view.onHeightChange = { [weak owner = context.coordinator] height in
            owner?.parent.onHeightChange?(height)
        }
        scroll.documentView = view
        DispatchQueue.main.async { [weak view] in
            view?.recalculateHeight()
        }
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = nsView.documentView as? Editor else { return }
        let metricsChanged = view.compactPillMode != compactSingleLine
            || abs(view.minMeasuredHeight - minHeight) >= 0.5
            || abs(view.maxMeasuredHeight - maxHeight) >= 0.5
        view.compactPillMode = compactSingleLine
        view.minMeasuredHeight = minHeight
        view.maxMeasuredHeight = maxHeight
        view.textContainerInset = compactSingleLine ? NSSize(width: 4, height: 3) : NSSize(width: 10, height: 5)
        view.font = compactSingleLine ? .systemFont(ofSize: 13) : .systemFont(ofSize: 13.5)
        view.insertionPointColor = NSColor(FJTheme.accentDefault)
        view.onHeightChange = { [weak owner = context.coordinator] height in
            owner?.parent.onHeightChange?(height)
        }
        if view.string != draft, !view.hasMarkedText() {
            view.string = draft
            DispatchQueue.main.async { [weak view] in
                view?.recalculateHeight()
            }
        } else if metricsChanged {
            DispatchQueue.main.async { [weak view] in
                view?.recalculateHeight()
            }
        }
    }

    final class Bridge: NSObject, NSTextViewDelegate {
        var parent: ChatComposer
        init(_ parent: ChatComposer) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor else { return }
            if !editor.hasMarkedText() {
                parent.draft = editor.string
            }
            editor.recalculateHeight()
        }
    }

    final class Editor: NSTextView {
        var onSend: (() -> Void)?
        var onHeightChange: ((CGFloat) -> Void)?
        var compactPillMode: Bool = false
        var minMeasuredHeight: CGFloat = 22
        var maxMeasuredHeight: CGFloat = 128
        private var lastReportedHeight: CGFloat = 0
        private var suppressSubmit = false
        private var newlineModifiers: NSEvent.ModifierFlags = []
        private var dragCandidateEvent: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
            true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, window.firstResponder === window || window.firstResponder == nil {
                window.makeFirstResponder(self)
            }
            DispatchQueue.main.async { [weak self] in
                self?.recalculateHeight()
            }
        }

        override func setFrameSize(_ newSize: NSSize) {
            let widthChanged = abs(frame.width - newSize.width) >= 0.5
            super.setFrameSize(newSize)
            if widthChanged {
                DispatchQueue.main.async { [weak self] in
                    self?.recalculateHeight()
                }
            }
        }

        func recalculateHeight() {
            guard let textContainer,
                  let layoutManager,
                  onHeightChange != nil else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let rawHeight = ceil(used.height + textContainerInset.height * 2)
            let clamped = max(minMeasuredHeight, min(rawHeight, maxMeasuredHeight))
            if let scroll = enclosingScrollView {
                let needsScroll = rawHeight > maxMeasuredHeight + 1
                if scroll.hasVerticalScroller != needsScroll {
                    scroll.hasVerticalScroller = needsScroll
                }
            }
            if abs(clamped - lastReportedHeight) >= 0.5 {
                lastReportedHeight = clamped
                let callback = onHeightChange
                DispatchQueue.main.async {
                    callback?(clamped)
                }
            }
        }

        override func mouseDown(with event: NSEvent) {
            if compactPillMode && string.isEmpty {
                dragCandidateEvent = event
            } else {
                dragCandidateEvent = nil
            }
            super.mouseDown(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            if let down = dragCandidateEvent, string.isEmpty {
                let p0 = convert(down.locationInWindow, from: nil)
                let p1 = convert(event.locationInWindow, from: nil)
                if hypot(p1.x - p0.x, p1.y - p0.y) >= 4 {
                    dragCandidateEvent = nil
                    window?.performDrag(with: down)
                    return
                }
            }
            super.mouseDragged(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            dragCandidateEvent = nil
            super.mouseUp(with: event)
        }

        override func keyDown(with event: NSEvent) {
            suppressSubmit = hasMarkedText()
            defer { suppressSubmit = false }
            newlineModifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            defer { newlineModifiers = [] }
            super.keyDown(with: event)
        }

        override func doCommand(by selector: Selector) {
            if ComposerSubmitPolicy.sendsForReturn(
                isInsertNewline: selector == #selector(insertNewline(_:)),
                isKeyDown: NSApp.currentEvent?.type == .keyDown,
                hadMarkedText: suppressSubmit, hasMarkedText: hasMarkedText(),
                hasLineBreakModifier: !newlineModifiers.intersection([.shift, .option, .control]).isEmpty
            ) {
                if let bridge = delegate as? Bridge { bridge.parent.draft = string }
                onSend?()
                return
            }
            super.doCommand(by: selector)
        }
    }
}
