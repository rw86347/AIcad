import Foundation
import simd
import AppKit
import UniformTypeIdentifiers

extension CADStore {
    static let importableExtensions: Set<String> = ["stl", "3mf", "off", "amf", "svg", "dxf", "obj", "ply", "usdz", "usd", "usda", "usdc", "glb", "gltf"]
    /// Formats converted to binary STL on import (scanner and interchange meshes).
    static let convertedExtensions: Set<String> = ["obj", "ply", "usdz", "usd", "usda", "usdc", "glb", "gltf"]

    // MARK: - Project directory and assets

    /// Folder that holds assets/ for the current project.
    var projectDirectory: URL {
        if let url = project.fileURL {
            return url.deletingLastPathComponent()
        }
        return untitledDirectory ?? ensureUntitledDirectory()
    }

    var assetsDirectory: URL {
        projectDirectory.appendingPathComponent("assets", isDirectory: true)
    }

    func ensureUntitledDirectory() -> URL {
        if let untitledDirectory { return untitledDirectory }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("AIcad", isDirectory: true)
            .appendingPathComponent("Untitled-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        untitledDirectory = dir
        return dir
    }

    /// Copies assets/ beside the saved .scad so relative import paths stay portable.
    func copyAssets(from source: URL? = nil, beside scadURL: URL) {
        let fm = FileManager.default
        let source = source ?? assetsDirectory
        let dest = scadURL.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        guard fm.fileExists(atPath: source.path) else { return }
        if source.standardizedFileURL == dest.standardizedFileURL { return }
        try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
        guard let items = try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) else { return }
        for item in items {
            let target = dest.appendingPathComponent(item.lastPathComponent)
            if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
            try? fm.copyItem(at: item, to: target)
        }
    }

    // MARK: - History

    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    var historyCount: Int { history.entries.count }
    var historyIndex: Int { history.index }

    func pushHistory(_ summary: String) {
        let entry = HistoryEntry(
            summary: summary,
            scadCode: project.scadCode,
            pins: pins,
            importedAsset: importedAsset,
            messageCount: messages.count
        )
        if let current = history.current,
           current.scadCode == entry.scadCode,
           current.pins == entry.pins,
           current.importedAsset == entry.importedAsset {
            return
        }
        history.push(entry)
        project.isDirty = true
    }

    func recordManualEditIfNeeded() {
        guard compileError == nil else { return }
        if history.current?.scadCode != project.scadCode {
            pushHistory("Manual code edit")
        }
    }

    func undo() {
        guard let entry = history.undo() else { return }
        restore(entry, label: "Undo")
    }

    func redo() {
        guard let entry = history.redo() else { return }
        restore(entry, label: "Redo")
    }

    func jumpToHistory(_ index: Int) {
        guard let entry = history.jump(to: index) else { return }
        restore(entry, label: "History")
    }

    private func restore(_ entry: HistoryEntry, label: String) {
        project.scadCode = entry.scadCode
        pins = entry.pins
        importedAsset = entry.importedAsset
        if entry.messageCount >= 0 && entry.messageCount <= messages.count {
            messages = Array(messages.prefix(entry.messageCount))
        }
        awaitingConfirmation = false
        awaitingPin = false
        pinPlacementMode = false
        pinPrompt = nil
        pendingPin = nil
        pendingPinRevision += 1
        pinRevision += 1
        project.isDirty = true
        statusText = "\(label): \(entry.summary)"
        Task { await renderCurrent() }
    }

    /// Undo the last AI edit and invite the user to say what to change.
    func undoAndAdjust() {
        awaitingConfirmation = false
        if canUndo { undo() }
        messages.append(ChatMessage(role: .assistant, text: "I undid that change. What should I adjust?"))
        statusText = "Undid the last change. Tell AI what to adjust."
        NotificationCenter.default.post(name: .aicadFocusChat, object: nil)
    }

    func confirmLooksGood() {
        awaitingConfirmation = false
        statusText = "Confirmed"
    }

    // MARK: - Import

    func importModelPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import 3D Model"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true
        var types = Self.importableExtensions.compactMap { UTType(filenameExtension: $0) }
        // Make sure every supported extension is selectable even if macOS has no declared UTType for it.
        for ext in Self.importableExtensions.sorted() {
            if let t = UTType(filenameExtension: ext, conformingTo: .data) ?? UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        panel.allowsOtherFileTypes = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await importModel(from: url) }
    }

    @discardableResult
    func importModel(from source: URL) async -> ImportedAssetInfo? {
        let ext = source.pathExtension.lowercased()
        guard Self.importableExtensions.contains(ext) else {
            chatError = "Unsupported model format: .\(ext). Use STL, 3MF, OFF, AMF, SVG, DXF, OBJ, PLY, USDZ, GLB, or glTF."
            return nil
        }
        beginStage("Importing \(source.lastPathComponent)…")
        isRendering = true
        defer {
            isRendering = false
            endActivity()
        }

        if project.fileURL == nil { _ = ensureUntitledDirectory() }
        let fm = FileManager.default
        let assets = assetsDirectory
        do {
            try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        } catch {
            chatError = "Could not create assets folder: \(error.localizedDescription)"
            return nil
        }

        let base = source.deletingPathExtension().lastPathComponent
        let safeBase = base.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "-" || ch == "_" ? ch : "_"
        }
        var storedName = String(safeBase)
        var meshData: Data?

        do {
            if Self.convertedExtensions.contains(ext) {
                switch ext {
                case "obj":
                    let text = try String(contentsOf: source, encoding: .utf8)
                    meshData = try OBJConverter.binarySTL(fromOBJ: text)
                case "ply":
                    meshData = try PLYConverter.binarySTL(fromPLY: try Data(contentsOf: source))
                case "glb", "gltf":
                    meshData = try GLTFConverter.binarySTL(fromGLTF: source)
                default:
                    meshData = try USDZConverter.binarySTL(fromUSD: source)
                }
                storedName += ".stl"
                let originalCopy = assets.appendingPathComponent(String(safeBase) + "." + ext)
                if source.standardizedFileURL != originalCopy.standardizedFileURL {
                    if fm.fileExists(atPath: originalCopy.path) { try? fm.removeItem(at: originalCopy) }
                    try? fm.copyItem(at: source, to: originalCopy)
                }
                try meshData!.write(to: assets.appendingPathComponent(storedName), options: .atomic)
            } else {
                storedName += "." + ext
                let dest = assets.appendingPathComponent(storedName)
                if source.standardizedFileURL != dest.standardizedFileURL {
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: source, to: dest)
                }
            }
        } catch {
            chatError = "Could not import \(source.lastPathComponent): \(error.localizedDescription)"
            return nil
        }

        let storedURL = assets.appendingPathComponent(storedName)
        var measured: STLMesh?
        if storedName.lowercased().hasSuffix(".stl") {
            measured = try? STLParser.parse(Data(contentsOf: storedURL))
        }
        if measured == nil {
            measured = await measureWithOpenSCAD(file: storedURL)
        }
        guard let measured else {
            chatError = "Could not measure \(source.lastPathComponent)."
            return nil
        }

        let b = measured.bounds
        let info = ImportedAssetInfo(
            fileName: storedName,
            originalName: source.lastPathComponent,
            originalFormat: ext,
            rawMinX: Double(b.minX),
            rawMinY: Double(b.minY),
            rawMinZ: Double(b.minZ),
            rawMaxX: Double(b.maxX),
            rawMaxY: Double(b.maxY),
            rawMaxZ: Double(b.maxZ),
            triangleCount: measured.triangleCount
        )
        importedAsset = info
        project.scadCode = info.starterSCAD()
        project.isDirty = true
        pins = []
        pinRevision += 1
        messages.append(ChatMessage(
            role: .assistant,
            text: "Imported \(source.lastPathComponent) (\(info.dimensionsText), \(info.triangleCount) triangles). It is centered on X/Y and rests on Z = 0. Normalized bounds: \(info.normalizedBoundsText). Tell me what to add or subtract."
        ))
        isRendering = false
        await renderCurrent()
        await makeContactSheet()
        pushHistory("Imported \(source.lastPathComponent)")
        statusText = "Imported \(source.lastPathComponent) — \(info.dimensionsText)"
        return info
    }

    /// Compiles import("<file>") to STL so non-STL formats can be measured.
    private func measureWithOpenSCAD(file: URL) async -> STLMesh? {
        let escaped = file.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let binary = settings.resolvedOpenSCADPath
        if let result = try? await OpenSCADEngine.compile(scad: "import(\"\(escaped)\", convexity = 10);", binary: binary) {
            return result.mesh
        }
        // 2D formats such as SVG and DXF need an extrusion before they can become an STL.
        if let result = try? await OpenSCADEngine.compile(scad: "linear_extrude(height = 1) import(\"\(escaped)\");", binary: binary) {
            return result.mesh
        }
        return nil
    }

    func makeContactSheet() async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        let views: [(String, String)] = [("Front", "front"), ("Side", "side"), ("Top", "top"), ("Isometric", "iso")]
        var images: [(String, NSImage)] = []
        for (label, angle) in views {
            var data = ViewportSnapshot.png(width: 480, height: 360, angle: angle, yaw: nil, pitch: nil)
            if data == nil {
                data = try? await OpenSCADEngine.renderPNG(
                    scad: project.scadCode,
                    binary: settings.resolvedOpenSCADPath,
                    width: 480,
                    height: 360,
                    angle: angle,
                    assetsDirectory: assetsDirectory
                )
            }
            if let data, let image = NSImage(data: data) {
                images.append((label, image))
            }
        }
        contactSheetPNG = ContactSheet.make(views: images)
    }

    /// Extra context sent to Grok: imported model, bounds, pins.
    func grokContextText() -> String? {
        var parts: [String] = []
        if let asset = importedAsset {
            parts.append("""
            An external model has been imported as the base object: \(asset.originalName).
            Size: \(asset.dimensionsText). Triangles: \(asset.triangleCount).
            Normalized bounds in the current model: \(asset.normalizedBoundsText).
            NEVER recreate this imported object. Keep module imported_part() and its import("assets/\(asset.fileName)") unchanged.
            Only add geometry to it inside union() and subtract geometry from it inside difference() or intersection().
            The attached contact sheet shows Front, Side, Top, and Isometric views of the imported object.
            """)
        }
        if !pins.isEmpty {
            let lines = pins.enumerated().map { _, pin in
                let partInfo = pin.partBadgeText.map { " on part \($0)" } ?? ""
                return "\(pin.displayName)\(partInfo): OpenSCAD position \(pin.coordinateText), " + (pin.floating ? "floating in open space (no surface normal)" : "surface normal \(pin.normalText)")
            }
            var block = "Laser dots placed by the user on the 3D model (OpenSCAD millimeters):\n" + lines.joined(separator: "\n")
            let candidates = pairedAlignmentCandidates
            if !candidates.isEmpty {
                let pairLines = candidates.map { c in
                    let labels = c.pairs.map(\.label).joined(separator: ", ")
                    return "  - \(c.movingPartName) <-> \(c.fixedPartName): \(c.pairs.count) matched pair(s) [\(labels)]"
                }
                block += "\nMatched laser-dot pairs across parts:\n" + pairLines.joined(separator: "\n")
            }
            parts.append(block)
        }
        if pendingPin != nil {
            parts.append("A laser dot is currently being positioned but has not been confirmed with Done yet; wait for the confirmed coordinates.")
        }
        parts.append(otherTabsContextText())
        if let featureText = featuresContextText() { parts.append(featureText) }
        if let overlayText = overlayContextText() { parts.append(overlayText) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    // MARK: - Pins

    var placement: ModelCoordinates.Placement {
        if let mesh { return ModelCoordinates.Placement.from(bounds: mesh.bounds) }
        return ModelCoordinates.Placement(cx: 0, cy: 0, minZ: 0)
    }

    func beginManualPinMode() {
        pinPlacementMode.toggle()
        pendingPin = nil
        pendingPinRevision += 1
        if pinPlacementMode {
            if !awaitingPin {
                laserColor = manualLaserChoice ?? LaserColor.nextAutomatic(for: pins)
                pinPrompt = "Click on the 3D model."
            }
        } else if !awaitingPin {
            pinPrompt = nil
        }
    }

    /// Selects a fixed manual color, or restores auto-cycling when nil.
    func selectLaserColor(_ color: String?) {
        guard !awaitingPin else { return }
        manualLaserChoice = color.map { LaserColor.normalize($0) }
        laserColor = manualLaserChoice ?? LaserColor.nextAutomatic(for: pins)
        if !pinPlacementMode {
            pinPlacementMode = true
            pinPrompt = "Click on the 3D model."
        }
    }

    func cancelPinMode() {
        let wasAwaiting = awaitingPin
        pendingPin = nil
        pendingPinRevision += 1
        awaitingPin = false
        pinPlacementMode = false
        pinPrompt = nil
        pendingPinLabel = nil
        pinAxisLock = .free
        showPinFineTuneModal = false
        editingPinID = nil
        rightClickMode = .pin
        drillDraft = nil
        drillPreviewRevision += 1
        if wasAwaiting {
            messages.append(ChatMessage(role: .user, text: "Laser dot placement cancelled."))
            statusText = "Laser dot placement cancelled"
        }
    }

    func clearPins() {
        guard !pins.isEmpty else { return }
        pins = []
        pinRevision += 1
        pushHistory("Cleared laser dots")
    }

    /// Places a pin given in OpenSCAD millimeters.
    @discardableResult
    func placePin(label: String?, x: Double, y: Double, z: Double, normalX: Double, normalY: Double, normalZ: Double, sendToGrok: Bool, color: String? = nil, floating: Bool = false, partID: String? = nil, partName: String? = nil) async -> PinPoint {
        let chosen = LaserColor.normalize(color ?? ((awaitingPin || pinPlacementMode) ? laserColor : "red"))
        let name = (label?.isEmpty == false ? label! : pendingPinLabel) ?? "\(LaserColor.title(chosen)) \(pins.count + 1)"
        let pin = PinPoint(label: name, x: x, y: y, z: z, normalX: normalX, normalY: normalY, normalZ: normalZ, color: chosen, floating: floating, partID: partID, partName: partName)
        pins.append(pin)
        pinRevision += 1
        let shouldSend = sendToGrok || awaitingPin
        awaitingPin = false
        pinPlacementMode = false
        pinPrompt = nil
        pendingPinLabel = nil
        laserColor = manualLaserChoice ?? LaserColor.nextAutomatic(for: pins)
        pushHistory("Placed \(pin.displayName)")
        let text = "\(LaserColor.title(pin.color)) laser dot (\(pin.label)) placed at OpenSCAD coordinates x = \(f2(pin.x)) mm, y = \(f2(pin.y)) mm, z = \(f2(pin.z)) mm, surface normal \(pin.normalText)."
        if shouldSend {
            messages.append(ChatMessage(role: .user, text: text + " Continue with the requested edit using this laser dot."))
            await askGrok()
        } else {
            messages.append(ChatMessage(role: .user, text: text))
            statusText = "Placed \(pin.displayName) at \(pin.coordinateText)"
        }
        return pin
    }

    /// Called by the viewport when the user clicks or drags on the model while in pin mode.
    /// Places a live pending laser dot (or moves it); it is only committed when the user clicks Done ✓ or presses Return.
    func handleViewportPin(openSCAD point: SIMD3<Double>, normal: SIMD3<Double>) {
        guard pinPlacementMode || awaitingPin else { return }
        setPendingPin(openSCAD: point, normal: normal)
    }

    private func f2(_ v: Double) -> String { String(format: "%.2f", v) }

    // MARK: - Laser dots proposed by Grok

    func resolvedProposedPin(for action: AIcadAction) -> PinPoint? {
        guard let values = action.pinCoordinates else { return nil }
        var point = SIMD3<Double>(values[0], values[1], values[2])
        var normal = SIMD3<Double>(0, 0, 1)
        let snap = action.snap_to_surface ?? true
        var floating = !snap
        if let mesh {
            let target = STLVector(x: Float(point.x), y: Float(point.y), z: Float(point.z))
            if let hit = mesh.nearestSurfacePoint(to: target) {
                let nearest = SIMD3<Double>(Double(hit.point.x), Double(hit.point.y), Double(hit.point.z))
                if snap {
                    point = nearest
                    normal = SIMD3<Double>(Double(hit.normal.x), Double(hit.normal.y), Double(hit.normal.z))
                } else if simd_length(nearest - point) > 0.5 {
                    floating = true
                }
            }
        } else if snap {
            floating = true
        }
        let color = LaserColor.normalize(action.color)
        let label = AIcadAction.cleaned(action.label) ?? "Proposed location"
        return PinPoint(
            label: label,
            x: point.x, y: point.y, z: point.z,
            normalX: normal.x, normalY: normal.y, normalZ: normal.z,
            color: color,
            floating: floating
        )
    }

    @discardableResult
    func placeProposedPin(_ action: AIcadAction) -> PinPoint? {
        guard let pin = resolvedProposedPin(for: action) else {
            statusText = "AI did not provide valid coordinates for a laser dot."
            return nil
        }
        pendingPin = pin
        pendingPinRevision += 1
        pinPlacementMode = true
        // Confirming a proposed dot saves it for this model without starting another AI request.
        awaitingPin = false
        awaitingConfirmation = false
        moveOverlayMode = false
        pendingPinLabel = pin.label
        laserColor = pin.color
        grokReviewPinID = pin.id
        pinPrompt = AIcadAction.cleaned(action.prompt)
            ?? "AI placed a \(pin.color) laser dot (\(pin.label)) — drag to adjust or click Done ✓"
        statusText = "Pending \(pin.displayName) at \(pin.coordinateText) — drag or click to move it, then click Done ✓ (Return)"
        if pin.floating {
            statusText = "Pending \(pin.displayName) in open space at \(pin.coordinateText) — drag or use arrow keys to adjust, then click Done ✓ (Return)"
        }
        SoundNotifier.ring()
        return pin
    }

    var isReviewingGrokPin: Bool {
        guard let pendingPin, let grokReviewPinID else { return false }
        return pendingPin.id == grokReviewPinID
    }

    /// Nudges ANY staged pending laser dot (surface or floating) in 3D space, respecting pinAxisLock.
    /// Once nudged manually, keeps exact 3D coordinates (floating = true) so Done never snaps back onto a wall.
    func nudgePendingPin(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        guard var pin = pendingPin, isPinModeActive else { return }
        let delta = pinAxisLock.filter(dx: dx, dy: dy, dz: dz)
        guard delta.x.isFinite, delta.y.isFinite, delta.z.isFinite else { return }
        pin.x += delta.x
        pin.y += delta.y
        pin.z += delta.z
        pin.floating = true
        pendingPin = pin
        pendingPinRevision += 1
        statusText = "Pending \(pin.displayName) at \(pin.coordinateTextOneDecimal) [\(pinAxisLock.title)] — arrows to nudge, Done ✓ to confirm"
    }

    /// Backwards-compatible alias for nudging a pending dot.
    func nudgePendingFloatingPin(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        nudgePendingPin(dx: dx, dy: dy, dz: dz)
    }

    func assistantMessage(for replyText: String, appliedCode: Bool = false, emptyFallback: String? = nil) -> String {
        let actions = AIcadActionParser.parse(from: replyText)
        let shown = AIcadActionParser.stripActions(from: replyText)
        if actions.isEmpty && shown.isEmpty, let emptyFallback { return emptyFallback }

        let proposed = actions.first(where: { $0.action == "place_pin" })
        let resolved = proposed.flatMap { resolvedProposedPin(for: $0) }
        var text = shown
        if shown.isEmpty {
            var visible = actions
            if proposed != nil {
                visible.removeAll { $0.action == "request_pin" }
            }
            if visible.isEmpty {
                text = AIcadActionParser.fallbackMessage(for: [], appliedCode: appliedCode)
            } else {
                var lines = visible.map { action -> String in
                    let tabName = action.action == "overlay_tab" ? action.tab.flatMap { findTab($0)?.name } : nil
                    return action.descriptiveMessage(
                        resolvedPin: action.action == "place_pin" ? resolved : nil,
                        overlayTabName: tabName
                    )
                }
                if appliedCode { lines.insert("I updated the model.", at: 0) }
                text = lines.joined(separator: "\n\n")
            }
        } else if let proposed {
            if resolved == nil {
                text += "\n\nI couldn't place the laser dot because I didn't provide valid coordinates."
            } else if let note = AIcadAction.cleaned(proposed.prompt),
                      !shown.localizedCaseInsensitiveContains(note) {
                text += "\n\n" + note
            }
        }
        return text
    }

    /// Interprets Grok actions after a reply. Returns true if the reply requested or placed a pin.
    @discardableResult
    func handleActions(in replyText: String, appliedCode: Bool) -> Bool {
        let actions = AIcadActionParser.parse(from: replyText)
        if let pin = actions.first(where: { $0.action == "place_pin" }) {
            return placeProposedPin(pin) != nil
        }
        if let pin = actions.first(where: { $0.action == "request_pin" }) {
            awaitingPin = true
            pinPlacementMode = true
            pendingPin = nil
            pendingPinRevision += 1
            pendingPinLabel = pin.label
            laserColor = LaserColor.normalize(pin.color)
            pinPrompt = pin.prompt ?? "Click on the 3D model."
            awaitingConfirmation = false
            statusText = "Waiting for a \(laserColor) laser dot: \(pinPrompt ?? "")"
            SoundNotifier.ring()
            return true
        }
        if actions.contains(where: { $0.action == "overlay_tab" }) {
            Task { await handleOverlayActions(in: replyText) }
            return false
        }
        if actions.contains(where: { $0.action == "ask_question" }) || (!appliedCode && actions.isEmpty) {
            awaitingConfirmation = false
            SoundNotifier.ring()
            return false
        }
        if appliedCode || actions.contains(where: { $0.action == "confirm_result" }) {
            awaitingConfirmation = true
            SoundNotifier.ring()
        }
        return false
    }

    func handleOverlayActions(in replyText: String) async {
        guard let action = AIcadActionParser.parse(from: replyText).first(where: { $0.action == "overlay_tab" }),
              let tab = action.tab else { return }
        await activateOverlay(
            tabKey: tab,
            color: action.color,
            opacity: action.opacity,
            translate: action.translate,
            rotate: action.rotate,
            scale: action.scale,
            prompt: action.prompt,
            ringBell: true
        )
    }
}

extension Notification.Name {
    static let aicadImport = Notification.Name("aicad.import")
    static let aicadUndo = Notification.Name("aicad.undo")
    static let aicadRedo = Notification.Name("aicad.redo")
    static let aicadFocusChat = Notification.Name("aicad.focusChat")
    static let aicadToggleCode = Notification.Name("aicad.toggleCode")
}
