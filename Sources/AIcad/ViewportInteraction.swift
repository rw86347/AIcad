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
        var local = hit.localCoordinates
        var normal = hit.localNormal
        // A part moved/rotated/resized live on the GPU: map the hit back through the node's transform
        // so the laser dot lands where the part is actually drawn.
        if let parent = hit.node.parent, !simd_equal(hit.node.simdTransform, matrix_identity_float4x4) {
            let lp = parent.convertPosition(local, from: hit.node)
            let ln = parent.convertVector(normal, from: hit.node)
            local = lp
            normal = ln
        }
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
        store.breakHistoryCoalescing()
        store.historyGestureActive = true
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

    func handlePendingPinKey(_ event: NSEvent) -> NSEvent? {
        guard let store, store.pendingPin != nil, store.isPinModeActive,
              let window, event.window === window,
              !isHiddenOrHasHiddenAncestor else { return event }
        if let keyWindow = NSApp.keyWindow, keyWindow !== window { return event }
        if window.attachedSheet != nil || NSApp.modalWindow != nil { return event }
        if OverlayKeyboard.isEditingText(NSApp.keyWindow?.firstResponder) ||
            OverlayKeyboard.isEditingText(window.firstResponder) { return event }

        guard let d = PinKeyboard.delta(keyCode: event.keyCode, modifiers: event.modifierFlags, axisLock: store.pinAxisLock) else {
            return event
        }
        store.nudgePendingPin(dx: d.x, dy: d.y, dz: d.z)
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


// MARK: - Laser-Dot Hit Testing, Grab-to-Drag, Grab-to-Transform Part, and Right-Click Placement

enum PinHitTarget: Equatable {
    case pending
    case placed(UUID)
}

extension AIcadSCNView {
    /// Hit-tests rendered laser dots (including their generous invisible hit-spheres).
    func pinHit(at point: NSPoint) -> PinHitTarget? {
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        for hit in hits {
            var current: SCNNode? = hit.node
            while let n = current {
                if let name = n.name {
                    if name == "pin:pending" || name == "pendingLaser" {
                        return .pending
                    }
                    if name.hasPrefix("pin:"),
                       let uuid = UUID(uuidString: String(name.dropFirst(4))) {
                        return .placed(uuid)
                    }
                }
                current = n.parent
            }
        }
        return nil
    }

    /// Hits the active model at a view point and returns OpenSCAD coordinates, normal, and owning ViewportPart ID/name.
    func modelHitWithPart(at point: NSPoint, store: CADStore) -> (point: SIMD3<Double>, normal: SIMD3<Double>, partID: String?, partName: String?)? {
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        guard let hit = hits.first(where: { AIcadSCNView.isModelNode($0.node) }) else { return nil }
        var local = hit.localCoordinates
        var normal = hit.localNormal
        if let parent = hit.node.parent, !simd_equal(hit.node.simdTransform, matrix_identity_float4x4) {
            local = parent.convertPosition(local, from: hit.node)
            normal = parent.convertVector(normal, from: hit.node)
        }
        let p = ModelCoordinates.openSCADPoint(
            fromGeometryLocal: SIMD3(Double(local.x), Double(local.y), Double(local.z)),
            placement: store.placement
        )
        let n = ModelCoordinates.openSCADNormal(fromGeometryLocal: SIMD3(Double(normal.x), Double(normal.y), Double(normal.z)))
        let pid = partID(for: hit.node, store: store)
        let pname = pid.flatMap { id in store.viewportParts.first(where: { $0.id == id })?.name }
        return (p, n, pid, pname)
    }

    /// Returns the ViewportPart.id directly under a view point (ignoring hidden nodes and laser dots).
    func visiblePartID(at point: NSPoint, store: CADStore) -> String? {
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        return hits.lazy.compactMap { self.partID(for: $0.node, store: store) }.first
    }

    /// Unit view direction from camera toward \`openSCADPoint\` in OpenSCAD coordinates.
    func openSCADViewDirection(toward openSCADPoint: SIMD3<Double>, store: CADStore) -> SIMD3<Double> {
        if let camera = pointOfView {
            let c = camera.presentation.worldPosition
            let camOpenSCAD = ModelCoordinates.openSCADPoint(
                fromSceneWorld: SIMD3<Double>(Double(c.x), Double(c.y), Double(c.z)),
                placement: store.placement
            )
            let d = openSCADPoint - camOpenSCAD
            if simd_length(d) > 1e-9 { return simd_normalize(d) }
        }
        return SIMD3(0, 0, -1)
    }

    // MARK: Grab-to-Drag Laser Dot

    func beginPinGrab(target: PinHitTarget, at point: NSPoint, store: CADStore) -> Bool {
        let pin: PinPoint?
        switch target {
        case .pending: pin = store.pendingPin
        case .placed(let id): pin = store.pins.first(where: { $0.id == id })
        }
        guard let pin else { return false }
        let origin = SIMD3<Double>(pin.x, pin.y, pin.z)
        let r = openSCADRay(at: point, store: store)
        let viewDir = openSCADViewDirection(toward: origin, store: store)
        let planeNormal = ViewportDragMath.axisDragPlaneNormal(axisLock: store.pinAxisLock, viewDirection: viewDir)
        let startHit = FloatingPinGeometry.intersection(origin: r.origin, direction: r.direction, planePoint: origin, planeNormal: planeNormal) ?? origin
        grabbedPinTarget = target
        pinGrabOrigin = origin
        pinGrabStartHit = startHit
        pinGrabPlaneNormal = planeNormal
        pinGrabWasFloating = pin.floating
        pinGrabMoved = false
        window?.makeFirstResponder(self)
        return true
    }

    func continuePinGrab(at point: NSPoint, store: CADStore) {
        guard let target = grabbedPinTarget else { return }
        pinGrabMoved = true
        let lock = store.pinAxisLock

        // Free lock + non-floating pin over a visible part surface: slide smoothly along the surface.
        if lock == .free && !pinGrabWasFloating, let hit = modelHitWithPart(at: point, store: store) {
            switch target {
            case .pending:
                store.setPendingPin(openSCAD: hit.point, normal: hit.normal, partID: hit.partID, partName: hit.partName, floating: false)
            case .placed(let id):
                store.movePlacedPin(id: id, openSCAD: hit.point, normal: hit.normal, partID: hit.partID, partName: hit.partName, floating: false)
            }
            return
        }

        // Axis-locked (X/Y/Z) OR floating / dragged into open space: project onto the drag plane & filter by lock.
        let r = openSCADRay(at: point, store: store)
        guard let hit = FloatingPinGeometry.intersection(
            origin: r.origin, direction: r.direction,
            planePoint: pinGrabOrigin, planeNormal: pinGrabPlaneNormal
        ) else { return }
        let moved = ViewportDragMath.pinDragPosition(origin: pinGrabOrigin, rawDelta: hit - pinGrabStartHit, axisLock: lock)
        switch target {
        case .pending:
            let n = store.pendingPin.map { SIMD3($0.normalX, $0.normalY, $0.normalZ) } ?? SIMD3(0, 0, 1)
            store.setPendingPin(openSCAD: moved, normal: n, floating: true)
        case .placed(let id):
            store.movePlacedPin(id: id, openSCAD: moved, floating: true)
        }
    }

    func endPinGrab(store: CADStore) {
        defer {
            grabbedPinTarget = nil
            pinGrabMoved = false
        }
        guard pinGrabMoved, case .placed(let id) = grabbedPinTarget else { return }
        store.commitPlacedPinMove(id: id)
    }

    // MARK: Grab-to-Rotate / Slide / Resize Selected Part

    func beginPartGrab(partID: String, at point: NSPoint, store: CADStore) {
        store.breakHistoryCoalescing()
        store.historyGestureActive = true
        grabbedPartID = partID
        partGrabStartPoint = point
        partGrabStartTransform = store.partTransform(for: partID)
        partGrabMoved = false

        let center = store.partCenter(for: partID)
        let r = openSCADRay(at: point, store: store)
        let viewDir = openSCADViewDirection(toward: center, store: store)
        let pinLock: PinAxisLock = {
            switch store.partTransformAxis {
            case .free: return .free
            case .x: return .x
            case .y: return .y
            case .z: return .z
            }
        }()
        let planeNormal = ViewportDragMath.axisDragPlaneNormal(axisLock: pinLock, viewDirection: viewDir)
        partGrabPlanePoint = center
        partGrabPlaneNormal = planeNormal
        partGrabStartHit = FloatingPinGeometry.intersection(origin: r.origin, direction: r.direction, planePoint: center, planeNormal: planeNormal) ?? center
        window?.makeFirstResponder(self)
    }

    func continuePartGrab(at point: NSPoint, store: CADStore) {
        guard let partID = grabbedPartID, store.selectedPartID == partID else { return }
        let dx = Double(point.x - partGrabStartPoint.x)
        let dy = Double(point.y - partGrabStartPoint.y)
        if hypot(dx, dy) > 2 { partGrabMoved = true }

        var worldDelta = SIMD3<Double>.zero
        if store.partTransformMode == .slide {
            let r = openSCADRay(at: point, store: store)
            if let hit = FloatingPinGeometry.intersection(
                origin: r.origin, direction: r.direction,
                planePoint: partGrabPlanePoint, planeNormal: partGrabPlaneNormal
            ) {
                worldDelta = hit - partGrabStartHit
            }
        }
        let updated = ViewportDragMath.applyPartGrab(
            base: partGrabStartTransform,
            mode: store.partTransformMode,
            axis: store.partTransformAxis,
            screenDeltaX: dx,
            screenDeltaY: dy,
            worldDelta: worldDelta
        )
        store.updatePartTransformFromDrag(partID: partID, updated: updated)
    }

    func endPartGrab() {
        store?.historyGestureActive = false
        store?.breakHistoryCoalescing()
        grabbedPartID = nil
        partGrabMoved = false
    }

    // MARK: Right-Click Laser Dot Placement & Editing

    func handleRightClickUp(at point: NSPoint, downPoint: NSPoint, store: CADStore) {
        // Ignore right-drags so right-drag camera navigation stays intact.
        guard hypot(point.x - downPoint.x, point.y - downPoint.y) < 4 else { return }
        // 1. Right-click on an existing or pending laser dot -> open Fine-Tune & Name modal for it.
        if let hit = pinHit(at: point) {
            switch hit {
            case .placed(let id):
                store.beginEditingExistingPin(id: id)
            case .pending:
                store.showPinFineTuneModal = true
            }
            return
        }
        // 2. Right-click on a visible 3D part surface -> stage a new laser dot and open the modal.
        if let surface = modelHitWithPart(at: point, store: store) {
            store.beginRightClickPin(
                openSCAD: surface.point,
                normal: surface.normal,
                partID: surface.partID,
                partName: surface.partName
            )
        }
    }
}
