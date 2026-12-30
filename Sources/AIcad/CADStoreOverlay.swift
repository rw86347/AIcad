import Foundation
import AppKit
import SceneKit

extension CADStore {
    // MARK: - Pending laser dot (place, move, then Done)

    var isPinModeActive: Bool { pinPlacementMode || awaitingPin }

    /// Places or moves the live pending laser dot. Nothing is committed or sent until Done.
    func setPendingPin(openSCAD point: SIMD3<Double>, normal: SIMD3<Double>, label: String? = nil, color: String? = nil) {
        var flow = PendingPinFlow(pending: pendingPin)
        let chosen = LaserColor.normalize(color ?? pendingPin?.color ?? laserColor)
        let name = pendingPin?.label
            ?? (label?.isEmpty == false ? label : nil)
            ?? pendingPinLabel
            ?? "\(LaserColor.title(chosen)) \(pins.count + 1)"
        flow.placeOrMove(label: name, color: chosen, x: point.x, y: point.y, z: point.z, normalX: normal.x, normalY: normal.y, normalZ: normal.z)
        pendingPin = flow.pending
        pendingPinRevision += 1
        if let p = pendingPin {
            statusText = "Pending \(p.displayName) at \(p.coordinateText) — drag or click to move it, then click Done ✓ (Return)"
        }
    }

    /// Commits the pending laser dot and sends it to Grok when Grok asked for it (or when forced).
    func confirmPendingPin(sendToGrok forceSend: Bool? = nil) async {
        var flow = PendingPinFlow(pending: pendingPin)
        guard let pin = flow.confirm() else { return }
        pendingPin = nil
        pendingPinRevision += 1
        let wasAwaiting = awaitingPin
        let send = forceSend ?? wasAwaiting
        pins.append(pin)
        pinRevision += 1
        awaitingPin = false
        pinPlacementMode = false
        pinPrompt = nil
        pendingPinLabel = nil
        pinAxisLock = .free
        laserColor = manualLaserChoice ?? LaserColor.nextAutomatic(for: pins)
        pushHistory("Placed \(pin.displayName)")
        let text = "\(LaserColor.title(pin.color)) laser dot (\(pin.label)) placed at OpenSCAD coordinates x = \(String(format: "%.2f", pin.x)) mm, y = \(String(format: "%.2f", pin.y)) mm, z = \(String(format: "%.2f", pin.z)) mm, surface normal \(pin.normalText)."
        if send {
            messages.append(ChatMessage(role: .user, text: text + " Continue with the requested edit using this laser dot."))
            await askGrok()
        } else {
            messages.append(ChatMessage(role: .user, text: text))
            statusText = "Placed \(pin.displayName) at \(pin.coordinateText)"
        }
    }

    /// Discards the pending dot but stays in placement mode so the user can click again.
    func discardPendingPin() {
        pendingPin = nil
        pendingPinRevision += 1
        statusText = "Pending laser dot removed. Click on the model to place it again."
    }

    // MARK: - Overlay

    var overlayTabChoices: [ProjectTab] {
        tabs.filter { $0.id != activeTabID }
    }

    /// Mesh of another tab, rendering it if it is not cached yet.
    func meshForTab(_ id: UUID) async -> STLMesh? {
        flushActiveTab()
        if id == activeTabID { return mesh }
        if let runtime = tabRuntime[id], let cached = runtime.mesh {
            let usesParts = tabs.first(where: { $0.id == id })?.scadCode.contains("parts/") ?? false
            if !usesParts || runtime.renderedPartsRevision == partsRevision { return cached }
        }
        guard let tab = tabs.first(where: { $0.id == id }),
              !tab.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        writePartModules()
        guard let result = try? await OpenSCADEngine.compile(scad: tab.scadCode, binary: settings.resolvedOpenSCADPath, assetsDirectory: assetsDirectory) else {
            return tabRuntime[id]?.mesh
        }
        var runtime = tabRuntime[id] ?? TabRuntimeState()
        runtime.mesh = result.mesh
        runtime.stats = RenderStats(
            sizeX: Double(result.mesh.bounds.sizeX),
            sizeY: Double(result.mesh.bounds.sizeY),
            sizeZ: Double(result.mesh.bounds.sizeZ),
            triangleCount: result.mesh.triangleCount,
            duration: result.duration,
            format: result.mesh.format.rawValue,
            minX: Double(result.mesh.bounds.minX), minY: Double(result.mesh.bounds.minY), minZ: Double(result.mesh.bounds.minZ),
            maxX: Double(result.mesh.bounds.maxX), maxY: Double(result.mesh.bounds.maxY), maxZ: Double(result.mesh.bounds.maxZ)
        )
        runtime.renderedPartsRevision = partsRevision
        tabRuntime[id] = runtime
        scheduleFeatureAnalysis(tabID: id, mesh: result.mesh)
        if let i = tabs.firstIndex(where: { $0.id == id }), let st = runtime.stats {
            tabs[i].lastStats = RenderStatsSnapshot(st)
        }
        return result.mesh
    }

    @discardableResult
    func activateOverlay(
        tabKey: String,
        color: String? = nil,
        opacity: Double? = nil,
        translate: [Double]? = nil,
        rotate: [Double]? = nil,
        scale: Double? = nil,
        prompt: String? = nil,
        ringBell: Bool = false
    ) async -> Bool {
        guard let tab = findTab(tabKey) else {
            chatError = "No tab matches \"\(tabKey)\" to overlay."
            return false
        }
        guard tab.id != activeTabID else {
            chatError = "Cannot overlay the active tab \"\(tab.name)\" on itself. Switch to another tab first."
            return false
        }
        guard let overlayMesh = await meshForTab(tab.id) else {
            chatError = "Tab \"\(tab.name)\" has no rendered geometry to overlay."
            return false
        }
        var state = OverlayState(tabID: tab.id, tabName: tab.name, tabSlug: tab.slug)
        if let existing = overlay, existing.tabID == tab.id { state = existing }
        if let color { state.color = OverlayColor.normalize(color) }
        if let opacity { state.opacity = min(1, max(0.05, opacity)) }
        if let translate, translate.count >= 3 {
            state.translateX = translate[0]; state.translateY = translate[1]; state.translateZ = translate[2]
        }
        if let rotate, rotate.count >= 3 {
            state.rotateX = rotate[0]; state.rotateY = rotate[1]; state.rotateZ = rotate[2]
        }
        if let scale, scale > 0 { state.scale = scale }
        overlayMeshSource = overlayMesh
        overlay = state
        overlayRevision += 1
        overlayPrompt = prompt
        scheduleOverlayContactAnalysis()
        statusText = "Overlaying \(tab.name) in \(state.color). Turn on Move Overlay (hand) to drag it, then Send Placement to AI."
        if ringBell { SoundNotifier.ring() }
        return true
    }

    func setOverlayColor(_ color: String) {
        guard var state = overlay else { return }
        state.color = OverlayColor.normalize(color)
        overlay = state
        overlayRevision += 1
    }

    func clearOverlay() {
        guard overlay != nil else { moveOverlayMode = false; return }
        overlay = nil
        overlayMeshSource = nil
        overlayPrompt = nil
        moveOverlayMode = false
        overlayRevision += 1
        overlayContact = nil
        overlayContactKey = nil
        statusText = "Overlay cleared"
    }

    func updateOverlay(_ change: (inout OverlayState) -> Void) {
        guard var state = overlay else { return }
        change(&state)
        if !(state.scale > 0.001) { state.scale = 0.001 }
        overlay = state
        overlayRevision += 1
        scheduleOverlayContactAnalysis()
    }

    func nudgeOverlay(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        guard let current = overlay else { return }
        let d = current.clampedDelta(dx: dx, dy: dy, dz: dz)
        guard d.x.isFinite, d.y.isFinite, d.z.isFinite, d != .zero else { return }
        updateOverlay { s in
            s.applyNudge(dx: dx, dy: dy, dz: dz)
        }
    }

    func resetOverlayTransform() {
        updateOverlay { s in
            if !s.lockX { s.translateX = 0 }
            if !s.lockY { s.translateY = 0 }
            if !s.lockZ { s.translateZ = 0 }
            s.rotateX = 0; s.rotateY = 0; s.rotateZ = 0
            s.scale = 1
        }
    }

    /// Sends the exact overlay placement back to Grok.
    func sendOverlayPlacement(instruction: String? = nil, operation: String? = nil) async {
        guard let state = overlay else { return }
        guard !isSending else { return }
        var text = state.placementMessage(instruction: instruction, operation: operation)
        if let analysis = overlayMatingAnalysisText() {
            text += "\n\n" + analysis
        }
        messages.append(ChatMessage(role: .user, text: text))
        moveOverlayMode = false
        await askGrok()
    }

    /// Overlay description injected into Grok's context while an overlay is visible.
    func overlayContextText() -> String? {
        guard let state = overlay else { return nil }
        return """
        An overlay of tab "\(state.tabName)" (module \(state.tabSlug)()) is currently shown in translucent \(state.color) on top of tab "\(activeTabName)".
        Current overlay placement: \(state.callText)
        If the user refers to "this placement" or sends an overlay placement, use exactly that transform.
        To save a mating or combination, use create_tab for a separate Assembly tab. Do not overwrite the single-part source tabs.
        """ + (overlayMatingAnalysisText().map { "\n" + $0 } ?? "")
    }
}

// MARK: - Overlay geometry placement

enum OverlayGeometry {
    /// Transform that maps the overlay mesh's displayed geometry coordinates into the active
    /// viewport's displayed geometry coordinates, applying the overlay's OpenSCAD transform.
    static func sceneTransform(overlay overlayState: OverlayState, overlayMesh: STLMesh, activePlacement: ModelCoordinates.Placement) -> SCNMatrix4 {
        let op = ModelCoordinates.Placement.from(bounds: overlayMesh.bounds)
        // overlay geometry -> overlay OpenSCAD coordinates
        var unshift = matrix_identity_double4x4
        unshift.columns.3 = SIMD4(op.cx, op.cy, op.minZ, 1)
        // active OpenSCAD coordinates -> active geometry
        var shift = matrix_identity_double4x4
        shift.columns.3 = SIMD4(-activePlacement.cx, -activePlacement.cy, -activePlacement.minZ, 1)
        let m = shift * overlayState.matrix * unshift
        func v(_ c: SIMD4<Double>) -> SCNVector4 { SCNVector4(c.x, c.y, c.z, c.w) }
        // SCNMatrix4 is row-major in field names (mIJ = row i, column j); simd columns are columns.
        return SCNMatrix4(
            m11: CGFloat(m.columns.0.x), m12: CGFloat(m.columns.0.y), m13: CGFloat(m.columns.0.z), m14: CGFloat(m.columns.0.w),
            m21: CGFloat(m.columns.1.x), m22: CGFloat(m.columns.1.y), m23: CGFloat(m.columns.1.z), m24: CGFloat(m.columns.1.w),
            m31: CGFloat(m.columns.2.x), m32: CGFloat(m.columns.2.y), m33: CGFloat(m.columns.2.z), m34: CGFloat(m.columns.2.w),
            m41: CGFloat(m.columns.3.x), m42: CGFloat(m.columns.3.y), m43: CGFloat(m.columns.3.z), m44: CGFloat(m.columns.3.w)
        )
    }

    static func material(color: String, opacity: Double) -> SCNMaterial {
        let c = OverlayColor.rgb(color)
        let material = SCNMaterial()
        material.diffuse.contents = NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1)
        material.emission.contents = NSColor(srgbRed: c.x * 0.25, green: c.y * 0.25, blue: c.z * 0.25, alpha: 1)
        material.specular.contents = NSColor(white: 0.3, alpha: 1)
        material.lightingModel = .blinn
        material.transparency = CGFloat(opacity)
        material.transparencyMode = .dualLayer
        material.isDoubleSided = true
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        return material
    }
}
