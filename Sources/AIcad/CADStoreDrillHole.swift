import Foundation
import SceneKit
import simd

/// Live state of the right-click "Drill a Hole" form.
struct DrillHoleDraft: Equatable {
    var diameter: Double = 8.5
    var through: Bool = true
    var depth: Double = 15.0
    var axis: DrillHoleCode.AxisChoice = .normal
    /// Clicked surface point and outward normal (displayed OpenSCAD coordinates).
    var point: SIMD3<Double> = .zero
    var normal: SIMD3<Double> = SIMD3(0, 0, 1)
    var partID: String? = nil
    var partName: String? = nil
}

extension CADStore {
    /// True while the right-click modal is showing the Drill a Hole form.
    var isDrillModeActive: Bool {
        showPinFineTuneModal && editingPinID == nil && rightClickMode == .drill
    }

    func setRightClickMode(_ mode: DrillHoleCode.Mode) {
        guard editingPinID == nil else { return }
        rightClickMode = mode
        if mode == .drill {
            if var d = drillDraft, let p = pendingPin {
                d.point = SIMD3(p.x, p.y, p.z)
                drillDraft = d
            }
            statusText = "Drill a Hole: choose diameter, Through or Blind, and axis, then click Drill Hole ✓"
        } else {
            statusText = "Set Pin / Laser Dot: name and fine-tune your laser dot, then click Place Dot ✓"
        }
        drillPreviewRevision += 1
        pendingPinRevision += 1
    }

    func updateDrillDraft(_ change: (inout DrillHoleDraft) -> Void) {
        var d = drillDraft ?? DrillHoleDraft()
        change(&d)
        if !d.diameter.isFinite || d.diameter <= 0 { d.diameter = 0.1 }
        if !d.depth.isFinite || d.depth <= 0 { d.depth = 0.1 }
        drillDraft = d
        drillPreviewRevision += 1
    }

    /// Keeps the drill center in sync when the modal's X/Y/Z fields move the staged point.
    func syncDrillCenterFromPending() {
        guard var d = drillDraft, let p = pendingPin else { return }
        d.point = SIMD3(p.x, p.y, p.z)
        drillDraft = d
        drillPreviewRevision += 1
    }

    func nudgeDrillCenter(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        nudgeActiveModalPin(dx: dx, dy: dy, dz: dz)
        syncDrillCenterFromPending()
    }

    func setDrillCenter(x: Double, y: Double, z: Double) {
        updateActivePinCoordinates(x: x, y: y, z: z, markFloating: true)
        syncDrillCenterFromPending()
    }

    // MARK: - Geometry helpers

    private func drillPartIndex(_ partID: String?) -> Int? {
        guard let mesh, mesh.assemblyPartCount >= 2, let partID, partID.hasPrefix("part:") else { return nil }
        return Int(partID.dropFirst(5))
    }

    /// Pending (not yet applied) display transform of a part, if any.
    private func pendingDelta(for partID: String?) -> Affine4? {
        guard let partID else { return nil }
        return partDeltaMatrix(for: partID)
    }

    /// Vertices of the clicked part (code coordinates), optionally mapped through its pending display transform.
    func drillPartPoints(partID: String?, displayed: Bool) -> [SIMD3<Double>] {
        guard let mesh else { return [] }
        let source: STLMesh
        if let idx = drillPartIndex(partID) {
            source = mesh.intactPartMesh(idx)
        } else {
            source = mesh
        }
        var pts: [SIMD3<Double>] = []
        pts.reserveCapacity(source.triangles.count * 3)
        let delta = displayed ? pendingDelta(for: partID) : nil
        for t in source.triangles {
            for v in [t.a, t.b, t.c] {
                var p = SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
                if let delta { p = delta.apply(p) }
                pts.append(p)
            }
        }
        return pts
    }

    /// Builds the cutter in DISPLAYED coordinates from a draft.
    func drillCylinder(for d: DrillHoleDraft, displayed: Bool = true) -> DrillHoleCode.Cylinder {
        let outward = DrillHoleCode.outwardDirection(choice: d.axis, normal: d.normal)
        if d.through {
            let pts = drillPartPoints(partID: d.partID, displayed: displayed)
            return DrillHoleCode.throughCylinder(center: d.point, outward: outward, points: pts, diameter: d.diameter)
        }
        return DrillHoleCode.blindCylinder(center: d.point, outward: outward, diameter: d.diameter, depth: d.depth)
    }

    /// Preview cylinder for the SceneKit viewport (nil unless Drill a Hole mode is showing).
    var drillPreviewCylinder: DrillHoleCode.Cylinder? {
        guard isDrillModeActive, let d = drillDraft else { return nil }
        return drillCylinder(for: d, displayed: true)
    }

    // MARK: - Drill execution

    /// Drills the current modal draft into the active tab's OpenSCAD code (undoable) and re-renders.
    @discardableResult
    func drillHoleFromModal() async -> Bool {
        guard let d = drillDraft else { return false }
        var draft = d
        if let p = pendingPin { draft.point = SIMD3(p.x, p.y, p.z) }
        let ok = await drillHole(draft)
        if ok {
            showPinFineTuneModal = false
            rightClickMode = .pin
            drillDraft = nil
            cancelPinMode()
            drillPreviewRevision += 1
        }
        return ok
    }

    /// Drills a hole described by draft into the OpenSCAD code. pushHistory happens BEFORE editing.
    @discardableResult
    func drillHole(_ draft: DrillHoleDraft) async -> Bool {
        guard draft.diameter > 0, draft.diameter.isFinite else {
            statusText = "Hole diameter must be greater than 0"
            return false
        }
        if draft.partID == "overlay" {
            statusText = "The overlaid tab is only a visual reference; drill on a part of the active tab."
            return false
        }
        // Displayed cutter (what the user sees, including any pending un-applied part transform).
        let displayedCutter = drillCylinder(for: draft, displayed: true)
        // Map back into code coordinates if the clicked part has a pending transform.
        var codeCutter = displayedCutter
        if let delta = pendingDelta(for: draft.partID) {
            codeCutter = DrillHoleCode.localCylinder(displayedCutter, worldFromLocal: delta)
        }

        let partIndex = drillPartIndex(draft.partID)
        let center = draft.point
        let kind = draft.through ? "through-hole" : "blind hole (depth " + DrillHoleCode.fmt(draft.depth) + " mm)"
        let note = "Ø" + DrillHoleCode.fmt(draft.diameter) + " " + kind + " at (" + DrillHoleCode.fmt(center.x) + ", " + DrillHoleCode.fmt(center.y) + ", " + DrillHoleCode.fmt(center.z) + ")"

        let partsDir = projectDirectory.appendingPathComponent("parts", isDirectory: true)
        let source = project.scadCode
        let local = PartTransformCode.partSpans(source: source).spans
        let lookupTab = activeTabID
        let lookupSession = projectSession
        let external = await externalModuleInBackground(source: source, partsDirectory: partsDir)
        guard project.scadCode == source, activeTabID == lookupTab, projectSession == lookupSession else {
            statusText = "The model changed before the hole could be drilled"
            return false
        }
        var updated: String? = nil
        var targetExternalTab: Int? = nil
        if let partIndex, external != nil, !(partIndex < local.count && local.count >= 2) {
            // Parts live inside a module from parts/<slug>.scad that belongs to another tab.
            if let ext = external {
                let slug = (ext.url.lastPathComponent as NSString).deletingPathExtension
                if let tabIndex = tabs.firstIndex(where: { $0.slug == slug }) {
                    updated = DrillHoleCode.drilling(cutter: codeCutter, note: note, partIndex: partIndex, source: tabs[tabIndex].scadCode)
                    targetExternalTab = tabIndex
                }
            }
        } else {
            let idx: Int? = (partIndex != nil && local.count >= 2) ? partIndex : nil
            updated = DrillHoleCode.drilling(cutter: codeCutter, note: note, partIndex: idx, source: source)
        }
        guard let newSource = updated else {
            statusText = "Could not find this part in the OpenSCAD code to drill"
            return false
        }
        prepareHistoryChange()
        if let tabIndex = targetExternalTab {
            let targetID = tabs[tabIndex].id
            if targetID == activeTabID {
                project.scadCode = newSource
                pushHistory("Drilled \(note)")
            } else {
                commitLinkedHistory("Drilled \(note)", tabID: targetID, before: tabs[tabIndex].scadCode, after: newSource)
            }
            partsRevision += 1
            writePartModules()
        } else {
            project.scadCode = newSource
            pushHistory("Drilled \(note)")
        }
        project.isDirty = true
        flushActiveTab()
        await renderCurrent()
        let partSuffix = draft.partName.map { " in " + $0 } ?? ""
        statusText = "Drilled Ø" + DrillHoleCode.fmt(draft.diameter) + " mm " + kind + " at ("
            + String(format: "%.2f", center.x) + ", " + String(format: "%.2f", center.y) + ", " + String(format: "%.2f", center.z) + ")"
            + partSuffix + " (⌘Z to undo)"
        return true
    }
}
