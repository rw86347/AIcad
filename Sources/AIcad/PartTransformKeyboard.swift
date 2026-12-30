import AppKit

extension AIcadSCNView {
    /// Keyboard move / rotate / resize for the selected part.
    /// Priority: laser dot > overlay > selected part (callers only reach here when the first two did not consume the key).
    func handlePartTransformKey(_ event: NSEvent) -> NSEvent? {
        guard let store, store.selectedPartID != nil,
              let window, event.window === window,
              !isHiddenOrHasHiddenAncestor else { return event }
        if let keyWindow = NSApp.keyWindow, keyWindow !== window { return event }
        if window.attachedSheet != nil || NSApp.modalWindow != nil { return event }
        if OverlayKeyboard.isEditingText(NSApp.keyWindow?.firstResponder) ||
            OverlayKeyboard.isEditingText(window.firstResponder) { return event }

        let flags = event.modifierFlags
        let shift = flags.contains(.shift)
        let option = flags.contains(.option)
        let command = flags.contains(.command)
        let control = flags.contains(.control)
        let code = event.keyCode
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        let arrows: Set<UInt16> = [OverlayKeyboard.left, OverlayKeyboard.right, OverlayKeyboard.up, OverlayKeyboard.down, OverlayKeyboard.pageUp, OverlayKeyboard.pageDown]
        let route = KeyboardRouter.target(
            laserDotActive: store.pendingPin != nil && store.isPinModeActive,
            overlayPresent: store.overlay != nil,
            partSelected: store.selectedPartID != nil
        )

        // Letter / symbol shortcuts never use Command (so ⌘Z, ⌘S, ⌘R menu shortcuts keep working).
        if !command && !control {
            switch chars {
            case "m": store.setPartTransformMode(.slide); return nil
            case "r": store.setPartTransformMode(.rotate); return nil
            case "s": store.setPartTransformMode(.resize); return nil
            case "x": store.setPartTransformAxis(.x); return nil
            case "y": store.setPartTransformAxis(.y); return nil
            case "z": store.setPartTransformAxis(.z); return nil
            case "f":
                if store.partTransformMode == .slide { store.setPartTransformAxis(.free) }
                return nil
            default: break
            }
            if code == 53, !store.isPinModeActive { // Escape (laser-dot mode handles its own Escape)
                if !store.selectedPartTransform.isIdentity {
                    store.resetSelectedPartTransform()
                } else {
                    store.selectViewportPart(id: nil)
                }
                return nil
            }
        }

        guard route == .selectedPart else { return event }
        if command && chars == "z" { return event }

        switch store.partTransformMode {
        case .slide:
            let step = PartTransformMath.slideStep(shift: shift, option: option, command: command, control: control)
            switch code {
            case OverlayKeyboard.left: store.slideSelectedPart(sign: -1, naturalAxis: .x, step: step)
            case OverlayKeyboard.right: store.slideSelectedPart(sign: 1, naturalAxis: .x, step: step)
            case OverlayKeyboard.up: store.slideSelectedPart(sign: 1, naturalAxis: .y, step: step)
            case OverlayKeyboard.down: store.slideSelectedPart(sign: -1, naturalAxis: .y, step: step)
            case OverlayKeyboard.pageUp: store.slideSelectedPart(sign: 1, naturalAxis: .z, step: step)
            case OverlayKeyboard.pageDown: store.slideSelectedPart(sign: -1, naturalAxis: .z, step: step)
            default: return event
            }
            return nil
        case .rotate:
            let step = PartTransformMath.rotateStep(shift: shift, option: option, command: command, control: control)
            if chars == "[" { store.rotateSelectedPart(degrees: -90); return nil }
            if chars == "]" { store.rotateSelectedPart(degrees: 90); return nil }
            switch code {
            case OverlayKeyboard.left, OverlayKeyboard.down: store.rotateSelectedPart(degrees: -step)
            case OverlayKeyboard.right, OverlayKeyboard.up: store.rotateSelectedPart(degrees: step)
            default: return event
            }
            return nil
        case .resize:
            if arrows.contains(code) || chars == "+" || chars == "=" || chars == "-" || chars == "_" {
                let grow: Bool
                if code == OverlayKeyboard.up || code == OverlayKeyboard.right || chars == "+" || chars == "=" {
                    grow = true
                } else {
                    grow = false
                }
                store.resizeSelectedPart(factor: PartTransformMath.resizeFactor(grow: grow, shift: shift, option: option, command: command, control: control))
                return nil
            }
            return event
        }
    }
}
