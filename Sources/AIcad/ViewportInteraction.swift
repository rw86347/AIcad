import AppKit
import SceneKit
import simd

extension AIcadSCNView {
    // MARK: - Hit testing

    /// Hits the active model at a view point and returns OpenSCAD coordinates and normal.
    func modelHit(at point: NSPoint, store: CADStore) -> (point: SIMD3<Double>, normal: SIMD3<Double>)? {
        let hits = hitTest(point, options: [
            .searchMode: SCNHitTestSearchMode.all.rawValue,
            .ignoreHiddenNodes: true
        ])
        guard let hit = hits.first(where: { $0.node.name == "model" }) else { return nil }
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
