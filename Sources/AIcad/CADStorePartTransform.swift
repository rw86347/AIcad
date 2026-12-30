import Foundation
import simd
import SceneKit

extension CADStore {
    /// Bounding-box center (OpenSCAD mm) of a viewport part in the currently rendered mesh.
    func partCenter(for id: String) -> SIMD3<Double> {
        func center(_ tris: [STLTriangle]) -> SIMD3<Double>? {
            guard !tris.isEmpty else { return nil }
            var lo = SIMD3<Double>(repeating: .infinity)
            var hi = SIMD3<Double>(repeating: -.infinity)
            for t in tris {
                for v in [t.a, t.b, t.c] {
                    let p = SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
            return (lo + hi) / 2
        }
        if id.hasPrefix("part:"), let index = Int(id.dropFirst(5)), let mesh {
            if index < mesh.partMeshes.count, let c = center(mesh.partMeshes[index].triangles) { return c }
            if let tags = mesh.triangleParts {
                let tris = mesh.triangles.enumerated().filter { $0.offset < tags.count && tags[$0.offset] == index }.map { $0.element }
                if let c = center(tris) { return c }
            }
        }
        if id == "overlay", let overlayMeshSource, let c = center(overlayMeshSource.triangles) {
            // Overlay has its own placement transform; pivot around its transformed center.
            if let overlay {
                let t = overlay.matrix * SIMD4<Double>(c.x, c.y, c.z, 1)
                return SIMD3(t.x, t.y, t.z)
            }
            return c
        }
        if let mesh, let c = center(mesh.triangles) { return c }
        return .zero
    }

    func partTransform(for id: String) -> PartTransformOverride {
        partTransforms[id] ?? PartTransformOverride()
    }

    var selectedPartTransform: PartTransformOverride {
        guard let id = selectedPartID else { return PartTransformOverride() }
        return partTransform(for: id)
    }

    var hasPendingPartTransforms: Bool {
        partTransforms.values.contains { !$0.isIdentity }
    }

    func setPartTransformMode(_ mode: PartTransformMode) {
        partTransformMode = mode
        if mode != .slide && partTransformAxis == .free { partTransformAxis = .z }
        partTransformRevision += 1
    }

    func setPartTransformAxis(_ axis: PartAxis) {
        if partTransformMode != .slide && axis == .free { return }
        partTransformAxis = axis
        partTransformRevision += 1
    }

    func updateSelectedPartTransform(_ change: (inout PartTransformOverride) -> Void) {
        guard let id = selectedPartID else { return }
        var t = partTransform(for: id)
        change(&t)
        t.scale = min(1000, max(0.001, t.scale))
        partTransforms[id] = t
        partTransformRevision += 1
    }

    /// Slides the selected part. direction: -1 / +1 from an arrow key; axisHint is the arrow's natural axis.
    func slideSelectedPart(sign: Double, naturalAxis: PartAxis, step: Double) {
        let axis = partTransformAxis == .free ? naturalAxis : partTransformAxis
        updateSelectedPartTransform { t in
            switch axis {
            case .x: t.dx += sign * step
            case .y: t.dy += sign * step
            case .z, .free: t.dz += sign * step
            }
        }
    }

    func rotateSelectedPart(degrees: Double) {
        let axis = partTransformAxis == .free ? PartAxis.z : partTransformAxis
        updateSelectedPartTransform { t in
            switch axis {
            case .x: t.rx += degrees
            case .y: t.ry += degrees
            case .z, .free: t.rz += degrees
            }
        }
    }

    func resizeSelectedPart(factor: Double) {
        updateSelectedPartTransform { t in t.scale *= factor }
    }

    func resetSelectedPartTransform() {
        guard let id = selectedPartID else { return }
        partTransforms.removeValue(forKey: id)
        partTransformRevision += 1
    }

    /// SceneKit/OpenSCAD delta matrix for a part's pending transform.
    func partDeltaMatrix(for id: String) -> Affine4? {
        guard let t = partTransforms[id], !t.isIdentity else { return nil }
        return PartTransformMath.delta(t, center: partCenter(for: id))
    }

    // MARK: - Apply to code

    /// Writes the pending transform of the selected part into the OpenSCAD code (undoable) and re-renders.
    @discardableResult
    func applySelectedPartTransform() async -> Bool {
        guard let id = selectedPartID else { return false }
        let t = partTransform(for: id)
        guard !t.isIdentity else { return false }
        let delta = PartTransformMath.delta(t, center: partCenter(for: id))
        let partsDir = projectDirectory.appendingPathComponent("parts", isDirectory: true)

        if id == "overlay" {
            statusText = "Overlay placement is adjusted with the overlay controls; select an assembly part to write a transform into the code."
            return false
        }

        let index: Int? = id.hasPrefix("part:") ? Int(id.dropFirst(5)) : nil
        let key: String = {
            if let index, let mesh, index < mesh.partKeys.count { return mesh.partKeys[index] }
            return activeTab?.slug ?? "model"
        }()

        // Case 1: the parts live in the active tab's own source.
        let source = project.scadCode
        let local = PartTransformCode.partSpans(source: source).spans
        if (index == nil) || (index! < local.count && local.count >= 2) || (index != nil && PartTransformCode.externalModuleFile(source: source, partsDirectory: partsDir) == nil && index! < local.count) {
            guard let updated = PartTransformCode.applying(delta: delta, toPartAt: index, key: key, source: source) else {
                statusText = "Could not find this part in the OpenSCAD code"
                return false
            }
            pushHistory("Before moving \(selectedViewportPart?.name ?? "part")")
            project.scadCode = updated
            project.isDirty = true
            flushActiveTab()
            await renderCurrent()
            partTransforms.removeValue(forKey: id)
            partTransformRevision += 1
            statusText = "Applied transform to \(selectedViewportPart?.name ?? "part") in the OpenSCAD code (⌘Z to undo)"
            return true
        }

        // Case 2: the active tab only calls a module from parts/<slug>.scad that belongs to another tab.
        if let ext = PartTransformCode.externalModuleFile(source: source, partsDirectory: partsDir) {
            let slug = (ext.url.lastPathComponent as NSString).deletingPathExtension
            if let tabIndex = tabs.firstIndex(where: { $0.slug == slug }), let index {
                let tabSource = tabs[tabIndex].scadCode
                // The module body in parts file mirrors the tab code; wrap the matching statement in the tab code.
                guard let updatedTab = PartTransformCode.applying(delta: delta, toPartAt: index, key: key, source: tabSource) else {
                    statusText = "Could not find this part in tab \"\(tabs[tabIndex].name)\""
                    return false
                }
                tabs[tabIndex].scadCode = updatedTab
                partsRevision += 1
                writePartModules()
                await renderCurrent()
                partTransforms.removeValue(forKey: id)
                partTransformRevision += 1
                statusText = "Applied transform to \(selectedViewportPart?.name ?? "part") in tab \"\(tabs[tabIndex].name)\""
                return true
            }
        }
        statusText = "Could not find this part in the OpenSCAD code"
        return false
    }

    // MARK: - Visibility

    func isPartHidden(_ id: String) -> Bool { hiddenPartIDs.contains(id) }

    var anyPartHidden: Bool {
        viewportParts.contains { hiddenPartIDs.contains($0.id) }
    }

    func setPartHidden(id: String, hidden: Bool) {
        if hidden { hiddenPartIDs.insert(id) } else { hiddenPartIDs.remove(id) }
        partOpacityRevision += 1
    }

    func togglePartHidden(id: String) {
        setPartHidden(id: id, hidden: !isPartHidden(id))
    }

    func showAllParts() {
        hiddenPartIDs.removeAll()
        partOpacityRevision += 1
    }

    func partTransformReport() -> [String: Any] {
        let parts = viewportParts
        let sel = selectedPartID
        let t = selectedPartTransform
        return [
            "ok": true,
            "activeTab": activeTabName,
            "selectedPart": selectedViewportPart?.name ?? NSNull(),
            "selectedPartID": sel ?? NSNull(),
            "mode": partTransformMode.rawValue,
            "axis": partTransformAxis.rawValue,
            "transform": [
                "dx": t.dx, "dy": t.dy, "dz": t.dz,
                "rx": t.rx, "ry": t.ry, "rz": t.rz,
                "scale": t.scale,
                "pending": !t.isIdentity
            ],
            "pivotCenter": sel.map { c -> [Double] in let p = partCenter(for: c); return [p.x, p.y, p.z] } ?? NSNull(),
            "pinModeActive": isPinModeActive,
            "parts": parts.map { p -> [String: Any] in
                let pt = partTransform(for: p.id)
                return [
                    "id": p.id,
                    "name": p.name,
                    "selected": p.id == sel,
                    "hidden": hiddenPartIDs.contains(p.id),
                    "pendingTransform": ["dx": pt.dx, "dy": pt.dy, "dz": pt.dz, "rx": pt.rx, "ry": pt.ry, "rz": pt.rz, "scale": pt.scale]
                ]
            },
            "hiddenParts": parts.filter { hiddenPartIDs.contains($0.id) }.map(\.name)
        ]
    }
}
