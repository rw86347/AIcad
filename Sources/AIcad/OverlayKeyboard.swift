import AppKit
import simd

enum OverlayKeyboard {
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let down: UInt16 = 125
    static let up: UInt16 = 126
    static let pageUp: UInt16 = 116
    static let pageDown: UInt16 = 121

    /// Returns nil for keys that do not nudge the overlay.
    static func delta(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, overlay: OverlayState) -> SIMD3<Double>? {
        let step: Double
        if modifiers.contains(.control) || modifiers.contains(.command) {
            step = 0.1
        } else if modifiers.contains(.shift) {
            step = 5.0
        } else {
            step = 1.0
        }
        let verticalZ = modifiers.contains(.option) || overlay.usesZForVerticalMovement
        switch keyCode {
        case left: return overlay.clampedDelta(dx: -step)
        case right: return overlay.clampedDelta(dx: step)
        case up:
            return verticalZ ? overlay.clampedDelta(dz: step) : overlay.clampedDelta(dy: step)
        case down:
            return verticalZ ? overlay.clampedDelta(dz: -step) : overlay.clampedDelta(dy: -step)
        case pageUp: return overlay.clampedDelta(dz: step)
        case pageDown: return overlay.clampedDelta(dz: -step)
        default: return nil
        }
    }

    /// NSText covers NSTextView and the field editor used by NSTextField.
    @MainActor
    static func isEditingText(_ responder: NSResponder?) -> Bool {
        if responder is NSText { return true }
        if let field = responder as? NSTextField, field.isEditable { return true }
        return false
    }
}

extension AIcadSCNView {
    func installOverlayKeyMonitor() {
        guard window != nil, overlayKeyMonitor == nil else { return }
        overlayKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if self.store?.pendingPin != nil, self.store?.isPinModeActive == true {
                let result = self.handlePendingPinKey(event)
                if result == nil { return nil }
                // Laser dot did not use this key: allow mode/axis letters for a selected part, never arrows.
                return self.handlePartTransformKey(event)
            }
            let overlayResult = self.handleOverlayKey(event)
            if overlayResult == nil { return nil }
            return self.handlePartTransformKey(event)
        }
    }

    func removeOverlayKeyMonitor() {
        if let monitor = overlayKeyMonitor {
            NSEvent.removeMonitor(monitor)
            overlayKeyMonitor = nil
        }
    }

    func handleOverlayKey(_ event: NSEvent) -> NSEvent? {
        guard let store, let overlay = store.overlay,
              let window, event.window === window,
              !isHiddenOrHasHiddenAncestor else { return event }
        if let keyWindow = NSApp.keyWindow, keyWindow !== window { return event }
        if window.attachedSheet != nil || NSApp.modalWindow != nil { return event }
        if OverlayKeyboard.isEditingText(NSApp.keyWindow?.firstResponder) ||
            OverlayKeyboard.isEditingText(window.firstResponder) { return event }
        guard let d = OverlayKeyboard.delta(keyCode: event.keyCode, modifiers: event.modifierFlags, overlay: overlay) else {
            return event
        }
        // Consume locked-axis presses too, so AppKit does not beep.
        store.nudgeOverlay(dx: d.x, dy: d.y, dz: d.z)
        return nil
    }

    static func focusOverlayViewport() {
        guard let view = ViewportRegistry.shared.view as? AIcadSCNView else { return }
        view.window?.makeFirstResponder(view)
    }
}
