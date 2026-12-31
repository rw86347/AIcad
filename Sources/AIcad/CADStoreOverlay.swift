import Foundation
import AppKit
import SceneKit

extension CADStore {
    // MARK: - Pending laser dot (place, move, then Done)

    var isPinModeActive: Bool { pinPlacementMode || awaitingPin }

    /// Places or moves the live pending laser dot. Nothing is committed or sent until Done.
    func setPendingPin(
        openSCAD point: SIMD3<Double>,
        normal: SIMD3<Double>,
        label: String? = nil,
        color: String? = nil,
        partID: String? = nil,
        partName: String? = nil,
        floating: Bool? = nil
    ) {
        var flow = PendingPinFlow(pending: pendingPin)
        let chosen = LaserColor.normalize(color ?? pendingPin?.color ?? laserColor)
        let name = pendingPin?.label
            ?? (label?.isEmpty == false ? label : nil)
            ?? pendingPinLabel
            ?? "\(LaserColor.title(chosen)) \(pins.count + 1)"
        flow.placeOrMove(
            label: name, color: chosen,
            x: point.x, y: point.y, z: point.z,
            normalX: normal.x, normalY: normal.y, normalZ: normal.z,
            partID: partID, partName: partName
        )
        if let floating { flow.pending?.floating = floating }
        pendingPin = flow.pending
        pendingPinRevision += 1
        if let p = pendingPin {
            statusText = "Pending \(p.displayName) at \(p.coordinateText) — drag or click to move it, then click Done ✓ (Return)"
        }
    }

    /// Commits the pending laser dot and sends it to AI when AI asked for it (or when forced).
    func confirmPendingPin(sendToGrok forceSend: Bool? = nil) async {
        var flow = PendingPinFlow(pending: pendingPin)
        guard var pin = flow.confirm() else { return }
        let trimmed = pin.normalizedLabel
        if trimmed.isEmpty {
            pin.label = "\(LaserColor.title(pin.color)) \(pins.count + 1)"
        } else {
            pin.label = trimmed
        }
        prepareHistoryChange()
        pendingPin = nil
        pendingPinRevision += 1
        editingPinID = nil
        showPinFineTuneModal = false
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
        let partSuffix = pin.partBadgeText.map { " on \($0)" } ?? ""
        let text = "\(LaserColor.title(pin.color)) laser dot (\(pin.label))\(partSuffix) placed at OpenSCAD coordinates x = \(String(format: "%.2f", pin.x)) mm, y = \(String(format: "%.2f", pin.y)) mm, z = \(String(format: "%.2f", pin.z)) mm, surface normal \(pin.normalText)."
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
        showPinFineTuneModal = false
        editingPinID = nil
        statusText = "Pending laser dot removed. Click on the model to place it again."
    }

    // MARK: - Right-click Fine-Tune & Naming Modal + Label Picker + Dragging Placed Dots

    /// All laser-dot labels across ALL tabs in the project (other tabs first, then active tab).
    var allTabPinLabels: [PairedDotAlignment.TabPinLabel] {
        PairedDotAlignment.allTabLabels(
            activePins: pins,
            pending: pendingPin,
            activeTabID: activeTabID,
            activeTabName: activeTabName,
            tabs: tabs
        )
    }

    /// Combined pins across other tabs + active tab, used for cross-tab label suggestions and color matching.
    var allProjectPins: [PinPoint] {
        let otherPins = tabs.filter { $0.id != activeTabID }.flatMap(\.pins)
        return otherPins + pins
    }

    /// All unique labels currently in use across all tabs in the project, plus quick A/B/C suggestions.
    var suggestedPinLabels: [String] {
        PairedDotAlignment.suggestedLabels(in: allProjectPins, pending: pendingPin)
    }

    var existingPinLabels: [String] {
        PairedDotAlignment.existingLabels(in: allProjectPins, pending: pendingPin)
    }

    /// Detected part-to-part alignment candidates from shared dot labels.
    var pairedAlignmentCandidates: [PairedPartAlignmentCandidate] {
        PairedDotAlignment.detectCandidates(
            pins: pins,
            parts: viewportParts,
            preferredMovingPartID: selectedPartID
        )
    }

    /// The pin currently being edited in the Fine-Tune & Name modal (either an existing placed pin or pendingPin).
    var activeModalPin: PinPoint? {
        if let id = editingPinID, let existing = pins.first(where: { $0.id == id }) {
            return existing
        }
        return pendingPin
    }

    /// Right-click on a 3D surface: stage a pending dot at that exact point and open the Fine-Tune & Name modal.
    func beginRightClickPin(openSCAD point: SIMD3<Double>, normal: SIMD3<Double>, partID: String?, partName: String?) {
        editingPinID = nil
        rightClickMode = .pin
        drillDraft = DrillHoleDraft(point: point, normal: normal, partID: partID, partName: partName)
        drillPreviewRevision += 1
        pendingPin = nil
        pinPlacementMode = true
        if !awaitingPin {
            laserColor = manualLaserChoice ?? LaserColor.nextAutomatic(for: pins)
            pinPrompt = "Name and fine-tune your laser dot, then click Place Dot ✓."
        }
        // Smart default label: if another part already has a label that this part doesn't have yet, suggest it!
        let defaultLabel: String = {
            if let pid = partID {
                let usedOnThisPart = Set(pins.filter { $0.partID == pid }.map { $0.normalizedLabel.lowercased() })
                if let unmatched = existingPinLabels.first(where: { !usedOnThisPart.contains($0.lowercased()) }) {
                    return unmatched
                }
            }
            let usedAll = Set(existingPinLabels.map { $0.lowercased() })
            for quick in ["A", "B", "C", "D"] where !usedAll.contains(quick.lowercased()) {
                return quick
            }
            return "\(LaserColor.title(laserColor)) \(pins.count + 1)"
        }()
        // Match color of an existing dot with the same label so paired dots share a color visually.
        let matchedColor = allProjectPins.first(where: { $0.normalizedLabel.lowercased() == defaultLabel.lowercased() })?.color ?? laserColor
        laserColor = matchedColor
        pendingPinLabel = defaultLabel
        setPendingPin(
            openSCAD: point, normal: normal,
            label: defaultLabel, color: matchedColor,
            partID: partID, partName: partName,
            floating: false
        )
        showPinFineTuneModal = true
    }

    /// Right-click on an already-placed laser dot: open the Fine-Tune & Name modal for that dot.
    func beginEditingExistingPin(id: UUID) {
        guard pins.contains(where: { $0.id == id }) else { return }
        prepareHistoryChange()
        rightClickMode = .pin
        drillPreviewRevision += 1
        editingPinID = id
        showPinFineTuneModal = true
    }

    /// Closes the Fine-Tune & Name modal; if staging a new right-click dot, cancels the unstaged dot cleanly.
    func closePinFineTuneModal(discardPending: Bool = true) {
        let wasEditing = editingPinID != nil
        showPinFineTuneModal = false
        editingPinID = nil
        if !wasEditing && discardPending {
            cancelPinMode()
        }
    }

    /// Updates the label of the active modal/pending pin. When choosing an existing label from another part,
    /// optionally adopts that label's color so pairs visually match.
    func updateActivePinLabel(_ rawLabel: String, adoptExistingColor: Bool = false) {
        let label = rawLabel
        let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let adoptedColor = (adoptExistingColor && !trimmed.isEmpty)
            ? allProjectPins.first(where: { $0.normalizedLabel.lowercased() == trimmed.lowercased() })?.color
            : nil
        if let id = editingPinID, let idx = pins.firstIndex(where: { $0.id == id }) {
            pins[idx].label = label
            if let adoptedColor { pins[idx].color = adoptedColor }
            pinRevision += 1
        } else if var p = pendingPin {
            p.label = label
            if let adoptedColor {
                p.color = adoptedColor
                laserColor = adoptedColor
            }
            pendingPin = p
            pendingPinLabel = trimmed.isEmpty ? nil : trimmed
            pendingPinRevision += 1
        } else {
            pendingPinLabel = trimmed.isEmpty ? nil : trimmed
            if let adoptedColor { laserColor = adoptedColor }
        }
    }

    func updateActivePinColor(_ color: String) {
        let c = LaserColor.normalize(color)
        if let id = editingPinID, let idx = pins.firstIndex(where: { $0.id == id }) {
            pins[idx].color = c
            pinRevision += 1
        } else if var p = pendingPin {
            p.color = c
            laserColor = c
            pendingPin = p
            pendingPinRevision += 1
        } else {
            laserColor = c
        }
    }

    func updateActivePinCoordinates(x: Double, y: Double, z: Double, markFloating: Bool = true) {
        guard x.isFinite, y.isFinite, z.isFinite else { return }
        if let id = editingPinID, let idx = pins.firstIndex(where: { $0.id == id }) {
            pins[idx].x = x
            pins[idx].y = y
            pins[idx].z = z
            if markFloating { pins[idx].floating = true }
            pinRevision += 1
        } else if var p = pendingPin {
            p.x = x
            p.y = y
            p.z = z
            if markFloating { p.floating = true }
            pendingPin = p
            pendingPinRevision += 1
        }
        if var d = drillDraft, editingPinID == nil, let p = pendingPin {
            d.point = SIMD3(p.x, p.y, p.z)
            drillDraft = d
            drillPreviewRevision += 1
        }
    }

    func nudgeActiveModalPin(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        guard let p = activeModalPin else { return }
        updateActivePinCoordinates(x: p.x + dx, y: p.y + dy, z: p.z + dz, markFloating: true)
    }

    func savePinModal() async {
        if let id = editingPinID, let idx = pins.firstIndex(where: { $0.id == id }) {
            let trimmed = pins[idx].normalizedLabel
            if !trimmed.isEmpty { pins[idx].label = trimmed }
            pinRevision += 1
            let saved = pins[idx]
            pushHistory("Updated \(saved.displayName)")
            statusText = "Updated \(saved.displayName) at \(saved.coordinateText)"
            editingPinID = nil
            showPinFineTuneModal = false
        } else {
            await confirmPendingPin()
        }
    }

    func deleteEditingPin() {
        guard let id = editingPinID, let idx = pins.firstIndex(where: { $0.id == id }) else { return }
        prepareHistoryChange()
        let removed = pins.remove(at: idx)
        pinRevision += 1
        editingPinID = nil
        showPinFineTuneModal = false
        pushHistory("Deleted \(removed.displayName)")
        statusText = "Deleted \(removed.displayName)"
    }

    /// Live-moves an already-placed laser dot when grabbed with the mouse in the 3D viewport.
    func movePlacedPin(
        id: UUID,
        openSCAD point: SIMD3<Double>,
        normal: SIMD3<Double>? = nil,
        partID: String? = nil,
        partName: String? = nil,
        floating: Bool? = nil
    ) {
        guard let idx = pins.firstIndex(where: { $0.id == id }) else { return }
        if history.current == nil { prepareHistoryChange() }
        pins[idx].x = point.x
        pins[idx].y = point.y
        pins[idx].z = point.z
        if let normal {
            pins[idx].normalX = normal.x
            pins[idx].normalY = normal.y
            pins[idx].normalZ = normal.z
        }
        if let partID { pins[idx].partID = partID }
        if let partName { pins[idx].partName = partName }
        if let floating { pins[idx].floating = floating }
        pinRevision += 1
        statusText = "Moved \(pins[idx].displayName) to \(pins[idx].coordinateTextOneDecimal)"
    }

    func commitPlacedPinMove(id: UUID) {
        guard let pin = pins.first(where: { $0.id == id }) else { return }
        pushHistory("Moved \(pin.displayName)")
        statusText = "Moved \(pin.displayName) to \(pin.coordinateText)"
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
        prepareHistoryChange()
        historyOverlayMeshes[tab.id] = overlayMesh
        overlayMeshSource = overlayMesh
        overlay = state
        overlayRevision += 1
        overlayPrompt = prompt
        pushHistory("Overlaid \(tab.name)")
        scheduleOverlayContactAnalysis()
        statusText = "Overlaying \(tab.name) in \(state.color). Turn on Move Overlay (hand) to drag it, then Send Placement to AI."
        if ringBell { SoundNotifier.ring() }
        return true
    }

    func setOverlayColor(_ color: String) {
        guard var state = overlay else { return }
        prepareHistoryChange()
        state.color = OverlayColor.normalize(color)
        overlay = state
        overlayRevision += 1
        pushHistory("Changed overlay color")
    }

    func clearOverlay(recordHistory: Bool = true) {
        guard overlay != nil else { moveOverlayMode = false; return }
        if recordHistory { prepareHistoryChange() }
        if let previous = overlay, let mesh = overlayMeshSource {
            historyOverlayMeshes[previous.tabID] = mesh
        }
        overlay = nil
        overlayMeshSource = nil
        overlayPrompt = nil
        moveOverlayMode = false
        overlayRevision += 1
        overlayContact = nil
        overlayContactKey = nil
        if recordHistory { pushHistory("Cleared overlay") }
        statusText = "Overlay cleared"
    }

    func updateOverlay(_ change: (inout OverlayState) -> Void) {
        guard var state = overlay else { return }
        change(&state)
        if !(state.scale > 0.001) { state.scale = 0.001 }
        prepareHistoryChange()
        overlay = state
        overlayRevision += 1
        pushViewHistory("Moved overlay", coalescing: "overlay-\(state.tabID.uuidString)")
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
