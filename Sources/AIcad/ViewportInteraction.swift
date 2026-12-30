import AppKit
import SceneKit
import simd

extension AIcadSCNView {
    // MARK: - Hit testing

    /// True for the combined model node or any per-part assembly node (not the overlay or laser dots).
    static func isModelNode(_ node: SCNNode) -> Bool {
        guard let name = node.name else { return false }
        return name == "model" || name.hasPrefix("part:")
    }

    /// Hits the active model at a view point and returns OpenSCAD coordinates and normal.
    func modelHit(at point: NSPoint, store: CADStore) -> (point: SIMD3<Double>, normal: SIMD3<Double>)? {
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        guard let hit = hits.first(where: { AIcadSCNView.isModelNode($0.node) }) else { return nil }
        let local = hit.localCoordinates
        let normal = hit.localNormal
        let p = ModelCoordinates.openSCADPoint(
            fromGeometryLocal: SIMD3(Double(local.x), Double(local.y), Double(local.z)),
            placement: store.placement
        )
        let n = ModelCoordinates.openSCADNormal(fromGeometryLocal: SIMD3(Double(normal.x), Double(normal.y), Double(normal.z)))
        return (p, n)
    }

    /// Projects an OpenSCAD point to view coordinates.
    func viewPoint(forOpenSCAD p: SIMD3<Double>, store: CADStore) -> NSPoint {
        let g = ModelCoordinates.geometryLocal(fromOpenSCAD: p, placement: store.placement)
        let w = ModelCoordinates.sceneWorld(fromGeometryLocal: g)
        let projected = projectPoint(SCNVector3(w.x, w.y, w.z))
        return NSPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
    }

    /// World-space ray through a view point.
    func ray(at point: NSPoint) -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        let a = unprojectPoint(SCNVector3(point.x, point.y, 0))
        let b = unprojectPoint(SCNVector3(point.x, point.y, 1))
        let o = SIMD3<Double>(Double(a.x), Double(a.y), Double(a.z))
        var d = SIMD3<Double>(Double(b.x - a.x), Double(b.y - a.y), Double(b.z - a.z))
        let len = simd_length(d)
        if len > 0 { d /= len }
        return (o, d)
    }

    /// Intersects the ray through a view point with a plane (scene world coordinates).
    func planeHit(at point: NSPoint, planePoint: SIMD3<Double>, planeNormal: SIMD3<Double>) -> SIMD3<Double>? {
        let r = ray(at: point)
        let denom = simd_dot(r.direction, planeNormal)
        guard abs(denom) > 1e-6 else { return nil }
        let t = simd_dot(planePoint - r.origin, planeNormal) / denom
        guard t > 0 else { return nil }
        return r.origin + r.direction * t
    }

    // MARK: - Overlay dragging

    /// Reference point of the overlay in scene-world coordinates (its transformed bounding-box center).
    func overlayReferenceWorld(store: CADStore) -> SIMD3<Double>? {
        guard let overlay = store.overlay, let mesh = store.overlayMeshSource else { return nil }
        let b = mesh.bounds
        let center = SIMD4<Double>(Double(b.minX + b.maxX) / 2, Double(b.minY + b.maxY) / 2, Double(b.minZ + b.maxZ) / 2, 1)
        let t = overlay.matrix * center
        let g = ModelCoordinates.geometryLocal(fromOpenSCAD: SIMD3(t.x, t.y, t.z), placement: store.placement)
        return ModelCoordinates.sceneWorld(fromGeometryLocal: g)
    }

    func beginOverlayDrag(at point: NSPoint, event: NSEvent, store: CADStore) {
        overlayDragLast = point
        overlayDragVertical = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift)
            || (store.overlay?.usesZForVerticalMovement ?? false)
        guard let ref = overlayReferenceWorld(store: store) else { overlayDragPlanePoint = nil; return }
        overlayDragPlanePoint = ref
        if overlayDragVertical {
            // Vertical plane that contains the world up axis and faces the camera.
            var toCamera = SIMD3<Double>(0, 0, 1)
            if let pov = pointOfView {
                let c = pov.presentation.worldPosition
                toCamera = SIMD3(Double(c.x) - ref.x, 0, Double(c.z) - ref.z)
                if simd_length(toCamera) < 1e-6 { toCamera = SIMD3(0, 0, 1) }
            }
            overlayDragPlaneNormal = simd_normalize(toCamera)
            overlayDragLastHit = planeHit(at: point, planePoint: ref, planeNormal: overlayDragPlaneNormal)
        } else {
            // Horizontal plane (OpenSCAD XY == SceneKit XZ, normal = world Y).
            overlayDragPlaneNormal = SIMD3(0, 1, 0)
            overlayDragLastHit = planeHit(at: point, planePoint: ref, planeNormal: overlayDragPlaneNormal)
        }
    }

    func continueOverlayDrag(at point: NSPoint, store: CADStore) {
        defer { overlayDragLast = point }
        guard let ref = overlayDragPlanePoint else { return }
        if overlayDragVertical {
            if let hit = planeHit(at: point, planePoint: ref, planeNormal: overlayDragPlaneNormal), let last = overlayDragLastHit {
                let dz = hit.y - last.y // SceneKit Y == OpenSCAD Z
                overlayDragLastHit = hit
                applyOverlayDrag(dx: 0, dy: 0, dz: dz, store: store)
            } else if let last = overlayDragLast {
                // Fallback: vertical pixels scaled by distance.
                let dy = Double(point.y - last.y)
                let dist = cameraDistance(to: ref)
                applyOverlayDrag(dx: 0, dy: 0, dz: dy * dist * 0.0015, store: store)
            }
        } else {
            guard let hit = planeHit(at: point, planePoint: ref, planeNormal: overlayDragPlaneNormal) else { return }
            guard let last = overlayDragLastHit else { overlayDragLastHit = hit; return }
            let dx = hit.x - last.x          // SceneKit X == OpenSCAD X
            let dy = -(hit.z - last.z)       // SceneKit -Z == OpenSCAD Y
            overlayDragLastHit = hit
            applyOverlayDrag(dx: dx, dy: dy, dz: 0, store: store)
        }
    }

    func applyOverlayDrag(dx: Double, dy: Double, dz: Double, store: CADStore) {
        guard let overlay = store.overlay else { return }
        let d = overlay.clampedDelta(dx: dx, dy: dy, dz: dz)
        store.nudgeOverlay(dx: d.x, dy: d.y, dz: d.z)
    }

    func cameraDistance(to p: SIMD3<Double>) -> Double {
        guard let pov = pointOfView else { return 200 }
        let c = pov.presentation.worldPosition
        return max(10, simd_length(SIMD3(Double(c.x) - p.x, Double(c.y) - p.y, Double(c.z) - p.z)))
    }
}


enum FloatingPinGeometry {
    static func intersection(origin: SIMD3<Double>, direction: SIMD3<Double>, planePoint: SIMD3<Double>, planeNormal: SIMD3<Double>) -> SIMD3<Double>? {
        let denominator = simd_dot(direction, planeNormal)
        guard abs(denominator) > 1e-9 else { return nil }
        let t = simd_dot(planePoint - origin, planeNormal) / denominator
        guard t.isFinite, t >= 0 else { return nil }
        return origin + direction * t
    }
}

extension AIcadSCNView {
    func openSCADRay(at point: NSPoint, store: CADStore) -> (origin: SIMD3<Double>, direction: SIMD3<Double>) {
        let r = ray(at: point)
        return (
            ModelCoordinates.openSCADPoint(fromSceneWorld: r.origin, placement: store.placement),
            ModelCoordinates.geometryLocal(fromSceneWorld: r.direction)
        )
    }

    /// Allows grabbing the reticle or clicking through the open space of a bore.
    /// Dragging outside the model and reticle still orbits the camera.
    func shouldGrabFloatingPin(at point: NSPoint, pin: PinPoint, store: CADStore) -> Bool {
        let origin = SIMD3<Double>(pin.x, pin.y, pin.z)
        let center = viewPoint(forOpenSCAD: origin, store: store)
        var radius: Float = 40
        if let mesh = store.mesh {
            let b = mesh.bounds
            radius = max(10, sqrt(b.sizeX * b.sizeX + b.sizeY * b.sizeY + b.sizeZ * b.sizeZ) / 2)
        }
        let length = Double(LaserDotRenderer.crosshairLength(modelRadius: radius))
        var screenRadius: CGFloat = 45
        for axis in [SIMD3<Double>(1, 0, 0), SIMD3<Double>(0, 1, 0), SIMD3<Double>(0, 0, 1)] {
            let end = viewPoint(forOpenSCAD: origin + axis * length, store: store)
            let d = hypot(end.x - center.x, end.y - center.y)
            if d.isFinite { screenRadius = max(screenRadius, d * 1.2) }
        }
        if hypot(point.x - center.x, point.y - center.y) <= screenRadius { return true }
        if modelHit(at: point, store: store) != nil { return true }
        if let mesh = store.mesh {
            let b = mesh.bounds
            var corners: [NSPoint] = []
            for x in [b.minX, b.maxX] {
                for y in [b.minY, b.maxY] {
                    for z in [b.minZ, b.maxZ] {
                        corners.append(viewPoint(forOpenSCAD: SIMD3<Double>(Double(x), Double(y), Double(z)), store: store))
                    }
                }
            }
            let xs = corners.map { $0.x }, ys = corners.map { $0.y }
            if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() {
                return point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
            }
        }
        return false
    }

    func handleFloatingPinKey(_ event: NSEvent) -> NSEvent? {
        guard let store, let pending = store.pendingPin, pending.floating, store.isPinModeActive,
              let window, event.window === window,
              !isHiddenOrHasHiddenAncestor else { return event }
        if let keyWindow = NSApp.keyWindow, keyWindow !== window { return event }
        if window.attachedSheet != nil || NSApp.modalWindow != nil { return event }
        if OverlayKeyboard.isEditingText(NSApp.keyWindow?.firstResponder) ||
            OverlayKeyboard.isEditingText(window.firstResponder) { return event }

        let modifiers = event.modifierFlags
        let step: Double
        if modifiers.contains(.control) || modifiers.contains(.command) {
            step = 0.1
        } else if modifiers.contains(.shift) {
            step = 5
        } else {
            step = 1
        }
        switch event.keyCode {
        case OverlayKeyboard.left: store.nudgePendingFloatingPin(dx: -step)
        case OverlayKeyboard.right: store.nudgePendingFloatingPin(dx: step)
        case OverlayKeyboard.up:
            if modifiers.contains(.option) { store.nudgePendingFloatingPin(dz: step) }
            else { store.nudgePendingFloatingPin(dy: step) }
        case OverlayKeyboard.down:
            if modifiers.contains(.option) { store.nudgePendingFloatingPin(dz: -step) }
            else { store.nudgePendingFloatingPin(dy: -step) }
        case OverlayKeyboard.pageUp: store.nudgePendingFloatingPin(dz: step)
        case OverlayKeyboard.pageDown: store.nudgePendingFloatingPin(dz: -step)
        default: return event
        }
        return nil
    }
}


extension AIcadSCNView {
    /// Selects the part under a click, or deselects when the click lands on empty background.
    func selectPart(at point: NSPoint, store: CADStore) {
        guard store.hasMultipleViewportParts || store.selectedPartID != nil else {
            // Single-part views still allow selecting the one part so its opacity can be changed.
            if store.viewportParts.isEmpty { return }
            let hits = hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue, .ignoreHiddenNodes: true])
            if let id = hits.lazy.compactMap({ self.partID(for: $0.node, store: store) }).first {
                store.selectViewportPart(id: id)
            } else {
                store.selectViewportPart(id: nil)
            }
            return
        }
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        let id = hits.lazy.compactMap({ self.partID(for: $0.node, store: store) }).first
        store.selectViewportPart(id: id)
    }

    /// Maps a hit node to a `ViewportPart.id`.
    func partID(for node: SCNNode, store: CADStore) -> String? {
        var current: SCNNode? = node
        while let n = current {
            if let name = n.name {
                if name == "overlay" { return "overlay" }
                if name.hasPrefix("part:"),
                   let index = Int(name.dropFirst(5).prefix(while: { $0.isNumber })) {
                    return "part:\(index)"
                }
                if name == "model" {
                    return (store.mesh?.assemblyPartCount ?? 0) >= 2 ? nil : "model"
                }
            }
            current = n.parent
        }
        return nil
    }
}
