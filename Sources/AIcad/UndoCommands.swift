import SwiftUI
import AppKit

final class UndoEditorMarkerView: NSView {
    enum Kind { case chat, code, main }
    var kind: Kind = .chat
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct UndoEditorMarker: NSViewRepresentable {
    var kind: UndoEditorMarkerView.Kind

    func makeNSView(context: Context) -> UndoEditorMarkerView {
        let view = UndoEditorMarkerView()
        view.kind = kind
        return view
    }

    func updateNSView(_ view: UndoEditorMarkerView, context: Context) {
        view.kind = kind
    }
}

/// Routes Edit > Undo/Redo and ⌘Z / ⇧⌘Z between text editing and project history.
@MainActor
final class UndoCommandRouter: ObservableObject {
    static let shared = UndoCommandRouter()

    enum Route { case text, project }

    private var sequence = 0
    private var projectSequence = 0
    private weak var lastTextView: NSTextView?
    private var lastTextSequence = 0
    private var submittedChat = false
    private var lastUndoRoute: Route?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    @Published private(set) var revision = 0

    private init() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSText.didChangeNotification,
            NSControl.textDidChangeNotification,
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSWindow.didBecomeKeyNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if note.name == NSText.didChangeNotification, let text = note.object as? NSTextView {
                        if self.editorKind(for: text) != .code {
                            self.noteTextChange(text)
                        }
                    } else if note.name == NSControl.textDidChangeNotification,
                              let field = note.object as? NSTextField,
                              let text = field.currentEditor() as? NSTextView {
                        self.noteTextChange(text)
                    }
                    self.refresh()
                }
            }
            observers.append(token)
        }
    }

    func refresh() {
        revision &+= 1
    }

    func noteProjectChange() {
        sequence += 1
        projectSequence = sequence
        lastUndoRoute = nil
    }

    func noteTextChange(_ text: NSTextView) {
        sequence += 1
        lastTextView = text
        lastTextSequence = sequence
        submittedChat = false
        lastUndoRoute = nil
    }

    func chatWasSent() {
        submittedChat = true
        lastUndoRoute = nil
        refresh()
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event, store: CADStore.shared)
        }
    }

    func handleKeyEvent(_ event: NSEvent, store: CADStore?) -> NSEvent? {
        guard event.type == .keyDown, let store else { return event }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard modifiers == .command || modifiers == [.command, .shift] else { return event }
        guard (event.charactersIgnoringModifiers ?? "").lowercased() == "z" else { return event }
        let window = event.window ?? NSApp.keyWindow
        if let text = window?.firstResponder as? NSTextView, text.hasMarkedText() {
            return event
        }
        if window is NSSavePanel || window is NSOpenPanel { return event }
        _ = perform(redo: modifiers.contains(.shift), store: store, window: window)
        return nil
    }

    private func findMarkers(_ view: NSView, into result: inout [UndoEditorMarkerView]) {
        if let marker = view as? UndoEditorMarkerView { result.append(marker) }
        for child in view.subviews { findMarkers(child, into: &result) }
    }

    func editorKind(for text: NSTextView) -> UndoEditorMarkerView.Kind? {
        guard let window = text.window, let root = window.contentView else { return nil }
        var markers: [UndoEditorMarkerView] = []
        findMarkers(root, into: &markers)
        let editor: NSView = text.enclosingScrollView ?? text
        let center = editor.convert(NSPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: nil)
        for marker in markers where marker.kind != .main && !marker.isHiddenOrHasHiddenAncestor {
            let point = marker.convert(center, from: nil)
            if marker.bounds.insetBy(dx: -8, dy: -8).contains(point) {
                return marker.kind
            }
        }
        return nil
    }

    private func focusedText(in window: NSWindow?) -> (text: NSTextView?, manager: UndoManager?)? {
        guard let responder = window?.firstResponder else { return nil }
        if let text = responder as? NSTextView {
            guard text.isEditable else { return nil }
            return (text, text.undoManager)
        }
        if let field = responder as? NSTextField, field.isEditable {
            let editor = field.currentEditor() as? NSTextView
            return (editor, editor?.undoManager ?? field.undoManager)
        }
        return nil
    }

    private func isSecondaryWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if window is NSSavePanel || window is NSOpenPanel { return true }
        let id = window.identifier?.rawValue.lowercased() ?? ""
        if id.contains("settings") || id.contains("preferences") { return true }
        return window.title == "Settings" || window.title.hasSuffix(" Settings") || window.title == "Preferences"
    }

    private func textCan(_ manager: UndoManager?, redo: Bool) -> Bool {
        redo ? (manager?.canRedo ?? false) : (manager?.canUndo ?? false)
    }

    func canPerform(redo: Bool, store: CADStore, window explicitWindow: NSWindow? = nil) -> Bool {
        route(redo: redo, store: store, window: explicitWindow ?? currentWindow()) != nil
    }

    private func currentWindow() -> NSWindow? {
        NSApp?.keyWindow ?? ViewportRegistry.shared.view?.window
    }

    private func route(redo: Bool, store: CADStore, window: NSWindow?) -> Route? {
        let secondary = isSecondaryWindow(window)
        let projectAvailable = !secondary && (redo ? store.canRedo : store.canUndo)
        guard let focused = focusedText(in: window) else {
            return projectAvailable ? .project : nil
        }
        let kind = focused.text.flatMap { editorKind(for: $0) }
        // OpenSCAD typing is part of project history, so undo and redo keep code and 3D together.
        if kind == .code {
            return projectAvailable ? .project : nil
        }
        var available = textCan(focused.manager, redo: redo)
        if kind == .chat && submittedChat {
            available = false
        }
        if secondary { return available ? .text : nil }
        if available {
            if lastUndoRoute == .text { return .text }
            if lastUndoRoute == .project && projectAvailable { return .project }
            if lastTextView === focused.text && lastTextSequence > projectSequence { return .text }
            if !projectAvailable { return .text }
            // Native text undo may exist without a tracked notification (for example before launch completed).
            if lastTextView == nil && projectSequence == 0 { return .text }
        }
        return projectAvailable ? .project : nil
    }

    @discardableResult
    func perform(redo: Bool, store: CADStore, window explicitWindow: NSWindow? = nil) -> Route? {
        let window = explicitWindow ?? currentWindow()
        guard let selected = route(redo: redo, store: store, window: window) else { return nil }
        switch selected {
        case .text:
            guard let manager = focusedText(in: window)?.manager else { return nil }
            if redo { manager.redo() } else { manager.undo() }
        case .project:
            if redo { store.redo() } else { store.undo() }
        }
        lastUndoRoute = selected
        refresh()
        return selected
    }

    func title(redo: Bool, store: CADStore) -> String {
        let base = redo ? "Redo" : "Undo"
        if route(redo: redo, store: store, window: currentWindow()) == .text {
            return base + " Typing"
        }
        return base
    }
}

struct UndoMenuCommands: View {
    @ObservedObject var store: CADStore
    @ObservedObject var router: UndoCommandRouter

    var body: some View {
        Button(router.title(redo: false, store: store)) {
            router.perform(redo: false, store: store)
        }
        .keyboardShortcut("z", modifiers: .command)
        .disabled(!router.canPerform(redo: false, store: store))

        Button(router.title(redo: true, store: store)) {
            router.perform(redo: true, store: store)
        }
        .keyboardShortcut("z", modifiers: [.command, .shift])
        .disabled(!router.canPerform(redo: true, store: store))
    }
}
