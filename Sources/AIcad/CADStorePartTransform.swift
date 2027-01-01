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
        if partTransformMode == .resize && axis == .free { return }
        partTransformAxis = axis
        partTransformRevision += 1
    }

    func updateSelectedPartTransform(_ change: (inout PartTransformOverride) -> Void) {
        guard let id = selectedPartID else { return }
        var t = partTransform(for: id)
        change(&t)
        t.scale = min(1000, max(0.001, t.scale))
        guard t != partTransform(for: id) else { return }
        prepareHistoryChange()
        partTransforms[id] = t
        partTransformRevision += 1
        pushViewHistory("Transformed part", coalescing: "transform-\(id)")
    }

    func updatePartTransformFromDrag(partID: String, updated: PartTransformOverride) {
        guard partTransform(for: partID) != updated else { return }
        prepareHistoryChange()
        partTransforms[partID] = updated
        partTransformRevision += 1
        pushViewHistory("Dragged part", coalescing: "drag-\(partID)")
    }

    func rerenderAndRecordManualEdit() async {
        let owner = activeTabID
        let code = project.scadCode
        await renderCurrent()
        guard owner == activeTabID, code == project.scadCode else { return }
        recordManualEditIfNeeded()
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
        guard let id = selectedPartID, partTransforms[id] != nil else { return }
        prepareHistoryChange()
        partTransforms.removeValue(forKey: id)
        partTransformRevision += 1
        pushHistory("Reset part transform")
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
        let name = selectedViewportPart?.name ?? "part"
        return await applyAffineTransform(delta, toPartID: id, actionName: "Before moving \(name)", partDisplayName: name)
    }

    /// Applies an arbitrary Affine4 delta to a viewport part in OpenSCAD code (undoable) and re-renders.
    @discardableResult
    func applyAffineTransform(_ delta: Affine4, toPartID id: String, actionName: String, partDisplayName: String) async -> Bool {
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

        // Transform any placed pins belonging to this part so they stay glued to the moved geometry.
        func transformPartPins() {
            var changed = false
            for i in pins.indices where pins[i].partID == id {
                let p = delta.apply(SIMD3(pins[i].x, pins[i].y, pins[i].z))
                pins[i].x = p.x
                pins[i].y = p.y
                pins[i].z = p.z
                changed = true
            }
            if changed { pinRevision += 1 }
        }

        // Case 1: the parts live in the active tab's own source.
        let source = project.scadCode
        let local = PartTransformCode.partSpans(source: source).spans
        let lookupTab = activeTabID
        let lookupSession = projectSession
        let externalModule = index == nil ? nil : await externalModuleInBackground(source: source, partsDirectory: partsDir)
        guard project.scadCode == source, activeTabID == lookupTab, projectSession == lookupSession else {
            statusText = "The model changed before the transform could be applied"
            return false
        }
        if (index == nil) || (index! < local.count && local.count >= 2) || (index != nil && externalModule == nil && index! < local.count) {
            guard let updated = PartTransformCode.applying(delta: delta, toPartAt: index, key: key, source: source) else {
                statusText = "Could not find this part in the OpenSCAD code"
                return false
            }
            prepareHistoryChange()
            project.scadCode = updated
            project.isDirty = true
            transformPartPins()
            partTransforms.removeValue(forKey: id)
            partTransformRevision += 1
            pushHistory("Transformed \(partDisplayName)")
            flushActiveTab()
            await renderCurrent()
            statusText = "Applied transform to \(partDisplayName) in the OpenSCAD code (⌘Z to undo)"
            return true
        }

        // Case 2: the active tab only calls a module from parts/<slug>.scad that belongs to another tab.
        if let ext = externalModule {
            let slug = (ext.url.lastPathComponent as NSString).deletingPathExtension
            if let tabIndex = tabs.firstIndex(where: { $0.slug == slug }), let index {
                let tabSource = tabs[tabIndex].scadCode
                guard let updatedTab = PartTransformCode.applying(delta: delta, toPartAt: index, key: key, source: tabSource) else {
                    statusText = "Could not find this part in tab \"\(tabs[tabIndex].name)\""
                    return false
                }
                let targetID = tabs[tabIndex].id
                if targetID != activeTabID {
                    prepareHistoryChange()
                    transformPartPins()
                    partTransforms.removeValue(forKey: id)
                    partTransformRevision += 1
                    commitLinkedHistory("Transformed \(partDisplayName)", tabID: targetID, before: tabSource, after: updatedTab)
                } else {
                    prepareHistoryChange()
                    project.scadCode = updatedTab
                    transformPartPins()
                    partTransforms.removeValue(forKey: id)
                    partTransformRevision += 1
                    pushHistory("Transformed \(partDisplayName)")
                }
                partsRevision += 1
                writePartModules()
                await renderCurrent()
                statusText = "Applied transform to \(partDisplayName)"
                return true
            }
        }
        statusText = "Could not find this part in the OpenSCAD code"
        return false
    }

    /// Solves and applies 1-click paired laser-dot alignment, moving movingPartID onto fixedPartID.
    @discardableResult
    func applyPairedDotAlignment(movingPartID: String, fixedPartID: String, matchScale: Bool) async -> PairedAlignmentResult? {
        let pairs = PairedDotAlignment.findPairs(pins: pins, movingPartID: movingPartID, fixedPartID: fixedPartID)
        guard !pairs.isEmpty else {
            statusText = "No matching laser-dot labels found between those two parts."
            return nil
        }
        let src = pairs.map { SIMD3($0.sourcePin.x, $0.sourcePin.y, $0.sourcePin.z) }
        let dst = pairs.map { SIMD3($0.targetPin.x, $0.targetPin.y, $0.targetPin.z) }
        guard let result = PairedDotAlignment.solve(source: src, target: dst, matchScale: matchScale) else {
            statusText = "Could not solve alignment from paired dots."
            return nil
        }
        let movingName = viewportParts.first(where: { $0.id == movingPartID })?.name ?? pairs.first?.sourcePin.partName ?? movingPartID
        let fixedName = viewportParts.first(where: { $0.id == fixedPartID })?.name ?? pairs.first?.targetPin.partName ?? fixedPartID
        let ok = await applyAffineTransform(
            result.matrix,
            toPartID: movingPartID,
            actionName: "Before aligning \(movingName) to \(fixedName) (\(pairs.count) pairs)",
            partDisplayName: movingName
        )
        if ok {
            let scaleNote = matchScale && pairs.count >= 2 ? String(format: ", scale %.3f×", result.scale) : ""
            statusText = String(format: "Aligned %@ → %@ (%d pair%@, RMS %.2f mm%@) — ⌘Z to undo", movingName, fixedName, pairs.count, pairs.count == 1 ? "" : "s", result.rmsErrorMm, scaleNote)
        }
        return ok ? result : nil
    }

    // MARK: - Visibility

    func isPartHidden(_ id: String) -> Bool { hiddenPartIDs.contains(id) }

    var anyPartHidden: Bool {
        viewportParts.contains { hiddenPartIDs.contains($0.id) }
    }

    func setPartHidden(id: String, hidden: Bool) {
        guard hiddenPartIDs.contains(id) != hidden else { return }
        prepareHistoryChange()
        if hidden { hiddenPartIDs.insert(id) } else { hiddenPartIDs.remove(id) }
        partOpacityRevision += 1
        pushHistory(hidden ? "Hid part" : "Showed part")
    }

    func togglePartHidden(id: String) {
        setPartHidden(id: id, hidden: !isPartHidden(id))
    }

    func showAllParts() {
        guard !hiddenPartIDs.isEmpty else { return }
        prepareHistoryChange()
        hiddenPartIDs.removeAll()
        partOpacityRevision += 1
        pushHistory("Showed all parts")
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
