import AppKit
import SwiftUI
import FreeJumpCore

/// Own keyboard interception at the NSTextView boundary, after the input
/// manager has a chance to finish a marked (IME composition) string.
struct ChatComposer: NSViewRepresentable {
    @Binding var draft: String
    var compactSingleLine: Bool = false
    let onSend: () -> Void

    func makeCoordinator() -> Bridge { Bridge(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = !compactSingleLine
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let view = Editor(frame: scroll.contentView.bounds)
        view.isRichText = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = compactSingleLine ? NSSize(width: 6, height: 5) : NSSize(width: 10, height: 9)
        view.font = compactSingleLine ? .systemFont(ofSize: 13) : .preferredFont(forTextStyle: .body)
        view.drawsBackground = false
        view.setAccessibilityLabel(Localizer.string("accessibility.composer"))
        view.delegate = context.coordinator
        view.string = draft
        view.onSend = { [weak owner = context.coordinator] in owner?.parent.onSend() }
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = nsView.documentView as? Editor,
              view.string != draft, !view.hasMarkedText() else { return }
        view.string = draft
    }

    final class Bridge: NSObject, NSTextViewDelegate {
        var parent: ChatComposer
        init(_ parent: ChatComposer) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor, !editor.hasMarkedText() else { return }
            parent.draft = editor.string
        }
    }

    final class Editor: NSTextView {
        var onSend: (() -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, window.firstResponder === window || window.firstResponder == nil {
                window.makeFirstResponder(self)
            }
        }

        private var suppressSubmit = false
        private var newlineModifiers: NSEvent.ModifierFlags = []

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
