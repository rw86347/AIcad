import SwiftUI
import SceneKit
import AppKit

struct Viewport3DView: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        VStack(spacing: 0) {
            if store.activeTabIsMockup {
                MockupConfirmationBanner()
                    .environmentObject(store)
            }
            viewportContent
        }
    }

    private var viewportContent: some View {
        Group {
            if let doc = store.activeDrawing2D {
                Drawing2DViewportView(doc: doc, pngData: store.activeDrawing2DPNG)
            } else {
                viewport3DBody
            }
        }
    }

    private var viewport3DBody: some View {
        ZStack(alignment: .topLeading) {
            SceneKitContainer(store: store)
                .background(Color(nsColor: NSColor(calibratedWhite: 0.12, alpha: 1)))

            if store.mesh == nil {
                VStack(spacing: 8) {
                    Image(systemName: "cube.transparent")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("3D preview")
                        .font(.title3.weight(.semibold))
                    Text("Describe a part in the chat, or open a .scad file.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            }

            hud
                .padding(12)

            PartOpacityHUD()
                .environmentObject(store)
                .padding(.leading, 16)
                .padding(.bottom, 56)
                .padding(.trailing, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            PartsVisibilityPanel()
                .environmentObject(store)
                .padding(.trailing, 12)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)

            LaserDotFineTuneModal()
                .environmentObject(store)
                .padding(.top, 16)
                .padding(.trailing, 192)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            VStack(spacing: 8) {
                if let overlay = store.overlay {
                    OverlayPlacementBar(overlay: overlay)
                }
                if let wizard = store.holeWizard, let hole = wizard.currentHole {
                    holeWizardBanner(wizard: wizard, hole: hole)
                }
                PairedDotAlignPill()
                    .environmentObject(store)
                if store.isPinModeActive {
                    pendingPinBanner
                }
                if store.isBusy {
                    ActivityPill(compact: false)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    await store.importModel(from: url)
                }
            }
            return true
        }
    }


    private func holeWizardBanner(wizard: HoleWizardState, hole: DetectedHole) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "scope")
                .foregroundStyle(.cyan)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hole #\(hole.index) of \(wizard.totalHoles) — \(hole.partName) ⌀\(String(format: "%.1f", hole.partHoleDiameterMm)) mm at (\(String(format: "%.2f", hole.center2D.x)), \(String(format: "%.2f", hole.center2D.y)))")
                    .font(.callout.weight(.semibold))
                Text("Is this an important hole? (\(hole.fastener.name) · \(hole.isTappedInPlate ? "tapped" : "through-bolt"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Yes") {
                Task { await store.answerHoleWizard(important: true) }
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
            .tint(.green)
            Button("No") {
                Task { await store.answerHoleWizard(important: false) }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Button("Yes to All") {
                Task { await store.answerHoleWizard(allImportant: true) }
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
            .help("Mark all remaining holes as important and run Light + Bolt tests")
            Button("Cancel") {
                store.cancelHoleWizard()
            }
            .controlSize(.small)
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.cyan.opacity(0.8), lineWidth: 2))
    }

    private var pendingPinBanner: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(LaserColor.swiftUI(store.pendingPin?.color ?? store.laserColor))
                    .frame(width: 13, height: 13)
                    .shadow(color: LaserColor.swiftUI(store.pendingPin?.color ?? store.laserColor), radius: 5)
                if let pending = store.pendingPin {
                    Text(pending.label)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(pending.coordinateTextOneDecimal)
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .foregroundStyle(.primary)
                    Divider().frame(height: 16)
                    HStack(spacing: 3) {
                        ForEach(PinAxisLock.allCases, id: \.self) { lock in
                            Button(lock.title) {
                                store.pinAxisLock = lock
                                AIcadSCNView.focusOverlayViewport()
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .tint(store.pinAxisLock == lock ? LaserColor.swiftUI(pending.color) : .secondary)
                        }
                    }
                    .help("Lock arrow-key nudging to Free (X/Y + PgUp/Dn Z), X, Y, or Z.")
                    Button("Tune…") {
                        store.editingPinID = nil
                        store.showPinFineTuneModal.toggle()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Open fine-tune & naming modal (or right-click anywhere on a part)")
                    Button("Done ✓") {
                        Task { await store.confirmPendingPin() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    Button("Cancel") { store.cancelPinMode() }
                        .controlSize(.small)
                } else {
                    Text("Place \(LaserColor.title(store.laserColor)) Laser Dot: \(store.pinPrompt ?? "Click or right-click on the 3D model.")")
                        .font(.callout.weight(.semibold))
                    Button("Cancel") { store.cancelPinMode() }
                        .controlSize(.small)
                }
            }
            LaserDotLabelStrip()
                .environmentObject(store)
            if store.pendingPin != nil {
                Text("Grab dot to drag · Arrows: nudge 1 mm (⇧ 5, ⌥ 0.2) · PgUp/PgDn: Z · Right-click to fine-tune")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(LaserColor.swiftUI(store.pendingPin?.color ?? store.laserColor), lineWidth: 2)
        )
    }

    private var hud: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    store.resetCamera()
                } label: {
                    Label("Reset View", systemImage: "arrow.counterclockwise")
                }
                Button {
                    store.wireframe.toggle()
                } label: {
                    Label(store.wireframe ? "Solid" : "Wireframe", systemImage: store.wireframe ? "cube.fill" : "cube")
                }
                Button {
                    store.exportSTL()
                } label: {
                    Label("Export STL", systemImage: "square.and.arrow.up")
                }
                .disabled(!store.canExport)
                Button {
                    store.beginManualPinMode()
                } label: {
                    Label("Laser Dot", systemImage: "smallcircle.filled.circle")
                }
                .tint(store.pinPlacementMode ? LaserColor.swiftUI(store.laserColor) : nil)
                .help("Place a laser dot on the model")
                LaserColorMenu()
                OverlayTabMenu()
                Button {
                    store.clearPins()
                } label: {
                    Label("Clear Dots", systemImage: "xmark.circle")
                }
                .disabled(store.pins.isEmpty)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let stats = store.stats {
                VStack(alignment: .leading, spacing: 2) {
                    Text(stats.dimensionsText)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                    Text("\(stats.triangleCount) triangles · \(stats.durationText) · \(stats.format) STL")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
            }


        }
    }
}

struct SceneKitContainer: NSViewRepresentable {
    @ObservedObject var store: CADStore

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SCNView {
        let view = AIcadSCNView()
        view.scene = context.coordinator.makeScene()
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = false
        view.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        context.coordinator.view = view
        view.store = store
        view.registerForDraggedTypes([.fileURL])
        context.coordinator.installCamera(in: view)
        ViewportRegistry.shared.view = view
        ViewportRegistry.shared.coordinator = context.coordinator
        return view
    }

    static func dismantleNSView(_ view: SCNView, coordinator: Coordinator) {
        (view as? AIcadSCNView)?.removeKeyMonitors()
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.geometryRevision != store.geometryRevision {
            coordinator.geometryRevision = store.geometryRevision
            coordinator.show(mesh: store.mesh)
            coordinator.applyPartAppearance(store: store)
            coordinator.applyPartTransforms(store: store)
            coordinator.pinRevision = -1
        }
        if coordinator.wireframe != store.wireframe {
            coordinator.wireframe = store.wireframe
            coordinator.applyWireframe()
        }
        if coordinator.pinRevision != store.pinRevision {
            coordinator.pinRevision = store.pinRevision
            coordinator.showPins(store.pins, pending: store.isDrillModeActive ? nil : store.pendingPin, placement: store.placement)
            coordinator.pendingPinRevision = store.pendingPinRevision
        }
        if coordinator.overlayRevision != store.overlayRevision || coordinator.overlayGeometryRevision != store.geometryRevision || coordinator.pinRevision == -1 {
            coordinator.overlayRevision = store.overlayRevision
            coordinator.overlayGeometryRevision = store.geometryRevision
            coordinator.showOverlay(store.overlay, mesh: store.overlayMeshSource, placement: store.placement)
            coordinator.applyPartAppearance(store: store)
        }
        if coordinator.pendingPinRevision != store.pendingPinRevision {
            coordinator.pendingPinRevision = store.pendingPinRevision
            coordinator.showPins(store.pins, pending: store.isDrillModeActive ? nil : store.pendingPin, placement: store.placement)
        }
        if let scn = view as? AIcadSCNView {
            scn.store = store
            // While Move Overlay is on, left-drag moves the overlay instead of orbiting.
            scn.allowsCameraControl = !(store.overlay != nil && store.moveOverlayMode)
        }
        if coordinator.partOpacityRevision != store.partOpacityRevision || coordinator.partSelectionID != store.selectedPartID {
            coordinator.partOpacityRevision = store.partOpacityRevision
            coordinator.partSelectionID = store.selectedPartID
            coordinator.applyPartAppearance(store: store)
        }
        if coordinator.partTransformRevision != store.partTransformRevision || coordinator.partTransformGeometry != store.geometryRevision {
            coordinator.partTransformRevision = store.partTransformRevision
            coordinator.partTransformGeometry = store.geometryRevision
            coordinator.applyPartTransforms(store: store)
        }
        if coordinator.drillPreviewRevision != store.drillPreviewRevision || coordinator.drillPreviewGeometry != store.geometryRevision {
            coordinator.drillPreviewRevision = store.drillPreviewRevision
            coordinator.drillPreviewGeometry = store.geometryRevision
            coordinator.showDrillPreview(store.drillPreviewCylinder, placement: store.placement)
            coordinator.showPins(store.pins, pending: store.isDrillModeActive ? nil : store.pendingPin, placement: store.placement)
        }
        if coordinator.collisionOverlayRevision != store.collisionOverlayRevision || coordinator.collisionOverlayGeometry != store.geometryRevision {
            coordinator.collisionOverlayRevision = store.collisionOverlayRevision
            coordinator.collisionOverlayGeometry = store.geometryRevision
            coordinator.showCollisionOverlay(
                store.lastAssemblyFitReport?.collisionBoxes ?? [],
                visible: store.showCollisionOverlay,
                placement: store.placement
            )
        }
        if coordinator.cameraResetToken != store.cameraResetToken {
            coordinator.cameraResetToken = store.cameraResetToken
            coordinator.frameModel(in: view)
        }
    }

    final class Coordinator {
        weak var view: SCNView?
        var geometryRevision = -1
        var cameraResetToken = -1
        var wireframe = false
        var pinRevision = -1
        let pinsNode = SCNNode()

        let scene = SCNScene()
        let zUpRoot = SCNNode()
        let modelNode = SCNNode()
        let cameraNode = SCNNode()
        var modelRadius: Float = 40

        func makeScene() -> SCNScene {
            scene.background.contents = NSColor(calibratedRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)

            // OpenSCAD is Z-up. Rotate so Z points up in SceneKit's Y-up world.
            zUpRoot.eulerAngles = SCNVector3(-CGFloat.pi / 2, 0, 0)
            scene.rootNode.addChildNode(zUpRoot)

            zUpRoot.addChildNode(makeGrid())
            zUpRoot.addChildNode(makeAxes())
            zUpRoot.addChildNode(modelNode)
            pinsNode.name = "pins"
            zUpRoot.addChildNode(pinsNode)

            addLights()
            return scene
        }

        func installCamera(in view: SCNView) {
            let camera = SCNCamera()
            camera.fieldOfView = 45
            camera.zNear = max(0.5, Double(modelRadius) * 0.02)
            camera.zFar = max(2000, Double(modelRadius) * 40)
            camera.wantsHDR = false
            cameraNode.camera = camera
            cameraNode.name = "aicadCamera"
            scene.rootNode.addChildNode(cameraNode)
            view.pointOfView = cameraNode
            frameModel(in: view)
        }

        private var originalMaterials: [String: [(diffuse: Any?, transparency: CGFloat)]] = [:]
        private var multiColorPartIDs: Set<String> = []

        func show(mesh: STLMesh?) {
            displayedMesh = mesh
            originalMaterials.removeAll()
            multiColorPartIDs.removeAll()
            modelNode.childNodes.forEach { $0.removeFromParentNode() }
            guard let mesh else {
                modelRadius = 40
                return
            }
            let geometry = STLParser.makeGeometry(from: mesh)
            geometry.materials = geometry.materials.map { ($0.copy() as? SCNMaterial) ?? $0 }
            let node = SCNNode(geometry: geometry)
            node.name = "model"
            modelNode.addChildNode(node)
            originalMaterials["model"] = geometry.materials.map { ($0.diffuse.contents, $0.transparency) }
            if mesh.hasPerTriangleColors || geometry.materials.count > 1 {
                multiColorPartIDs.insert("model")
            }
            // Multi-part assemblies: keep the combined node (hidden) for hit-testing and proof
            // rendering, and draw each logical part as its own named node with its own materials.
            let partCount = mesh.assemblyPartCount
            if partCount >= 2 {
                node.isHidden = true
                for index in 0..<partCount {
                    let sub = mesh.intactPartMesh(index)
                    guard !sub.triangles.isEmpty else { continue }
                    let fallback = PartPalette.defaults[index % PartPalette.defaults.count].rgb
                    var partColor = NSColor(calibratedRed: fallback[0], green: fallback[1], blue: fallback[2], alpha: 1)
                    if index < mesh.partColors.count, let c = mesh.partColors[index] {
                        partColor = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
                    }
                    let partGeometry = STLParser.makeGeometry(from: sub, color: partColor)
                    // Give every part independent material instances.
                    partGeometry.materials = partGeometry.materials.map { ($0.copy() as? SCNMaterial) ?? $0 }
                    let partNode = SCNNode(geometry: partGeometry)
                    let label = index < mesh.partNames.count ? mesh.partNames[index] : "Part \(index + 1)"
                    partNode.name = "part:\(index):\(label)"
                    let partID = "part:\(index)"
                    originalMaterials[partID] = partGeometry.materials.map { ($0.diffuse.contents, $0.transparency) }
                    if sub.hasPerTriangleColors || partGeometry.materials.count > 1 {
                        multiColorPartIDs.insert(partID)
                    }
                    modelNode.addChildNode(partNode)
                }
            }
            let sx = mesh.bounds.sizeX
            let sy = mesh.bounds.sizeY
            let sz = mesh.bounds.sizeZ
            modelRadius = max(10, sqrt(sx * sx + sy * sy + sz * sz) / 2)
            cameraNode.camera?.zNear = max(0.5, Double(modelRadius) * 0.02)
            cameraNode.camera?.zFar = max(2000, Double(modelRadius) * 40)
            applyWireframe()
        }


        var displayedMesh: STLMesh?

        var overlayRevision = -1
        var overlayGeometryRevision = -1
        var pendingPinRevision = -1
        let overlayNode = SCNNode()

        func showOverlay(_ overlay: OverlayState?, mesh: STLMesh?, placement: ModelCoordinates.Placement) {
            if overlayNode.parent == nil {
                overlayNode.name = "overlayRoot"
                zUpRoot.addChildNode(overlayNode)
            }
            overlayNode.childNodes.forEach { $0.removeFromParentNode() }
            guard let overlay, let mesh else { return }
            let geometry = STLParser.makeGeometry(from: mesh)
            geometry.materials = [OverlayGeometry.material(color: overlay.color, opacity: overlay.opacity)]
            let node = SCNNode(geometry: geometry)
            node.name = "overlay"
            node.renderingOrder = 10
            node.transform = OverlayGeometry.sceneTransform(overlay: overlay, overlayMesh: mesh, activePlacement: placement)
            overlayNode.addChildNode(node)
        }

        var drillPreviewRevision = -1
        var drillPreviewGeometry = -1
        var collisionOverlayRevision = -1
        var collisionOverlayGeometry = -1

        /// Renders detected 3D interference regions in bright translucent red when fit-test collision highlight is active.
        func showCollisionOverlay(_ boxes: [CollisionBox], visible: Bool, placement: ModelCoordinates.Placement) {
            zUpRoot.childNode(withName: "collisionOverlayNode", recursively: false)?.removeFromParentNode()
            guard visible, !boxes.isEmpty else { return }
            let root = SCNNode()
            root.name = "collisionOverlayNode"
            let mat = SCNMaterial()
            mat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.08, blue: 0.08, alpha: 1.0)
            mat.emission.contents = NSColor(srgbRed: 0.65, green: 0.04, blue: 0.04, alpha: 1.0)
            mat.lightingModel = .blinn
            mat.isDoubleSided = true
            mat.writesToDepthBuffer = false
            mat.readsFromDepthBuffer = false
            for box in boxes {
                let sz = box.size
                let geo = SCNBox(
                    width: CGFloat(max(sz.x, 0.35)),
                    height: CGFloat(max(sz.y, 0.35)),
                    length: CGFloat(max(sz.z, 0.35)),
                    chamferRadius: 0
                )
                geo.materials = [mat]
                let child = SCNNode(geometry: geo)
                let local = ModelCoordinates.geometryLocal(fromOpenSCAD: box.center, placement: placement)
                child.simdPosition = SIMD3<Float>(Float(local.x), Float(local.y), Float(local.z))
                child.opacity = 0.58
                child.renderingOrder = 60
                root.addChildNode(child)
            }
            zUpRoot.addChildNode(root)
        }

        /// Live translucent drill-bit preview while the right-click modal is in Drill a Hole mode.
        func showDrillPreview(_ cylinder: DrillHoleCode.Cylinder?, placement: ModelCoordinates.Placement) {
            zUpRoot.childNode(withName: "drillPreview", recursively: false)?.removeFromParentNode()
            guard let cylinder, cylinder.length > 0, cylinder.radius > 0 else { return }
            let geo = SCNCylinder(radius: CGFloat(cylinder.radius), height: CGFloat(cylinder.length))
            geo.radialSegmentCount = 64
            let mat = SCNMaterial()
            mat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.35, blue: 0.12, alpha: 1)
            mat.emission.contents = NSColor(srgbRed: 0.45, green: 0.12, blue: 0.02, alpha: 1)
            mat.lightingModel = .blinn
            mat.isDoubleSided = true
            mat.writesToDepthBuffer = false
            mat.readsFromDepthBuffer = false
            geo.materials = [mat]
            let node = SCNNode(geometry: geo)
            node.name = "drillPreview"
            node.opacity = 0.45
            node.renderingOrder = 50
            let mid = (cylinder.start + cylinder.end) / 2
            let local = ModelCoordinates.geometryLocal(fromOpenSCAD: mid, placement: placement)
            node.simdPosition = SIMD3<Float>(Float(local.x), Float(local.y), Float(local.z))
            // SCNCylinder is aligned with +Y; rotate +Y onto the drill direction.
            let d = cylinder.direction
            let from = SIMD3<Float>(0, 1, 0)
            let to = simd_normalize(SIMD3<Float>(Float(d.x), Float(d.y), Float(d.z)))
            let dot = simd_dot(from, to)
            if dot < -0.99999 {
                node.simdOrientation = simd_quatf(angle: .pi, axis: SIMD3<Float>(1, 0, 0))
            } else if dot < 0.99999 {
                node.simdOrientation = simd_quatf(from: from, to: to)
            }
            zUpRoot.addChildNode(node)
        }

        func showPins(_ pins: [PinPoint], pending: PinPoint? = nil, placement: ModelCoordinates.Placement) {
            pinsNode.childNodes.forEach { $0.removeFromParentNode() }
            if let pending {
                let node = LaserDotRenderer.makeNode(for: pending, placement: placement, modelRadius: modelRadius, mesh: displayedMesh)
                node.name = "pin:pending"
                // Pending dots pulse so it is clear they are not confirmed yet.
                let pulse = SCNAction.sequence([
                    SCNAction.scale(to: 1.35, duration: 0.55),
                    SCNAction.scale(to: 1.0, duration: 0.55)
                ])
                node.runAction(SCNAction.repeatForever(pulse))
                pinsNode.addChildNode(node)
            }
            for pin in pins {
                let node = LaserDotRenderer.makeNode(
                    for: pin,
                    placement: placement,
                    modelRadius: modelRadius,
                    mesh: displayedMesh
                )
                node.name = "pin:\(pin.id.uuidString)"
                pinsNode.addChildNode(node)
            }
        }

        var partOpacityRevision = -1
        var partSelectionID: String?

        var partTransformRevision = -1
        var partTransformGeometry = -1

        /// Applies pending per-part move/rotate/resize directly to SceneKit nodes (instant, no OpenSCAD render).
        @MainActor
        func applyPartTransforms(store: CADStore) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0
            SCNTransaction.disableActions = true
            for child in modelNode.childNodes {
                var id: String?
                if let name = child.name, name.hasPrefix("part:"),
                   let index = Int(name.dropFirst(5).prefix(while: { $0.isNumber })) {
                    id = "part:\(index)"
                } else if child.name == "model", mesh_isSinglePart() {
                    id = "model"
                }
                guard let id else { continue }
                if let d = store.partDeltaMatrix(for: id) {
                    // Geometry coords = OpenSCAD + O, O = (-cx, -cy, -minZ): conjugate the delta by that shift.
                    let pl = store.placement
                    let shift = Affine4.translation(-pl.cx, -pl.cy, -pl.minZ)
                    let unshift = Affine4.translation(pl.cx, pl.cy, pl.minZ)
                    child.simdTransform = (shift * d * unshift).simd
                } else {
                    child.simdTransform = matrix_identity_float4x4
                }
            }
            for child in overlayNode.childNodes where child.name == "overlay" {
                guard let overlay = store.overlay, let overlayMesh = store.overlayMeshSource else { continue }
                let base = OverlayGeometry.sceneTransform(overlay: overlay, overlayMesh: overlayMesh, activePlacement: store.placement)
                child.transform = base
                if let d = store.partDeltaMatrix(for: "overlay") {
                    let pl = store.placement
                    let shift = Affine4.translation(-pl.cx, -pl.cy, -pl.minZ)
                    let unshift = Affine4.translation(pl.cx, pl.cy, pl.minZ)
                    let g = (shift * d * unshift).simd
                    child.simdTransform = simd_mul(g, child.simdTransform)
                }
            }
            SCNTransaction.commit()
            view?.setNeedsDisplay(view?.bounds ?? .zero)
        }

        /// Applies per-part opacity, depth-buffer behavior, and the selection highlight.
        @MainActor
        func applyPartAppearance(store: CADStore) {
            let parts = store.viewportParts
            func apply(_ node: SCNNode, id: String) {
                let alpha = store.partOpacity(for: id)
                let selected = store.selectedPartID == id
                node.opacity = CGFloat(alpha)
                let transparent = alpha < 0.99
                node.renderingOrder = transparent ? 10 : 0
                let hasCustomColor = store.partCustomColors[id] != nil
                let isMultiColor = multiColorPartIDs.contains(id)
                let recolor = hasCustomColor || (id.hasPrefix("part:") && !isMultiColor)
                let rgb = store.partColorRGB(for: id)
                let originals = originalMaterials[id]
                let materials = node.geometry?.materials ?? []
                for (matIndex, material) in materials.enumerated() {
                    let baseTransparency: CGFloat = (originals != nil && matIndex < originals!.count)
                        ? originals![matIndex].transparency
                        : 1
                    if recolor {
                        material.diffuse.contents = NSColor(calibratedRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
                    } else if let originals, matIndex < originals.count {
                        material.diffuse.contents = originals[matIndex].diffuse
                    }
                    material.transparency = baseTransparency
                    let matTransparent = transparent || baseTransparency < 0.99
                    material.writesToDepthBuffer = !matTransparent
                    material.readsFromDepthBuffer = true
                    material.blendMode = .alpha
                    material.transparencyMode = .dualLayer
                    material.isDoubleSided = matTransparent
                    if selected {
                        material.emission.contents = NSColor(calibratedRed: 0.25, green: 0.75, blue: 1.0, alpha: 1)
                        material.emission.intensity = 0.35
                    } else if id != "overlay" {
                        material.emission.contents = NSColor.black
                        material.emission.intensity = 1
                    }
                }
            }
            for child in modelNode.childNodes {
                if let name = child.name, name.hasPrefix("part:"),
                   let index = Int(name.dropFirst(5).prefix(while: { $0.isNumber })) {
                    apply(child, id: "part:\(index)")
                    // Hidden parts disappear visually and from hit-testing (ignoreHiddenNodes).
                    child.isHidden = store.isPartHidden("part:\(index)")
                } else if child.name == "model", mesh_isSinglePart() {
                    apply(child, id: "model")
                    child.isHidden = store.isPartHidden("model")
                }
            }
            for child in overlayNode.childNodes where child.name == "overlay" {
                apply(child, id: "overlay")
                child.isHidden = store.isPartHidden("overlay")
            }
            _ = parts
            view?.setNeedsDisplay(view?.bounds ?? .zero)
        }

        private func mesh_isSinglePart() -> Bool {
            (displayedMesh?.assemblyPartCount ?? 0) < 2
        }

        func applyWireframe() {
            modelNode.enumerateChildNodes { node, _ in
                node.geometry?.materials.forEach { material in
                    material.fillMode = self.wireframe ? .lines : .fill
                }
            }
        }

        func frameModel(in view: SCNView) {
            let radius = CGFloat(modelRadius)
            let distance = max(80, radius * 3.2)
            // Look from front-right and above, in SceneKit coordinates (Y up).
            let height = CGFloat(meshCenterHeight())
            cameraNode.position = SCNVector3(distance * 0.75, distance * 0.55 + height, distance * 0.85)
            cameraNode.look(at: SCNVector3(0, height, 0))
            view.pointOfView = cameraNode
            view.defaultCameraController.target = SCNVector3(0, height, 0)
        }

        /// Height of the model's vertical center, in SceneKit Y (OpenSCAD Z).
        var modelCenterHeight: Float { meshCenterHeight() }

        private func meshCenterHeight() -> Float {
            // Model rests on Z=0, and Z maps to SceneKit Y.
            guard let geometry = modelNode.childNodes.first?.geometry else { return 0 }
            let (minVec, maxVec) = geometry.boundingBox
            return Float((minVec.z + maxVec.z) / 2)
        }

        private func addLights() {
            let ambient = SCNNode()
            ambient.light = SCNLight()
            ambient.light?.type = .ambient
            ambient.light?.intensity = 350
            ambient.light?.color = NSColor(calibratedWhite: 0.85, alpha: 1)
            scene.rootNode.addChildNode(ambient)

            let key = SCNNode()
            key.light = SCNLight()
            key.light?.type = .directional
            key.light?.intensity = 900
            key.light?.castsShadow = false
            key.eulerAngles = SCNVector3(-0.9, 0.6, 0)
            scene.rootNode.addChildNode(key)

            let fill = SCNNode()
            fill.light = SCNLight()
            fill.light?.type = .omni
            fill.light?.intensity = 450
            fill.position = SCNVector3(-120, 80, 140)
            scene.rootNode.addChildNode(fill)

            let rim = SCNNode()
            rim.light = SCNLight()
            rim.light?.type = .directional
            rim.light?.intensity = 350
            rim.eulerAngles = SCNVector3(-0.3, -2.2, 0)
            scene.rootNode.addChildNode(rim)
        }

        private func makeGrid() -> SCNNode {
            let root = SCNNode()
            root.name = "grid"
            let extent: Float = 150
            let minor: Float = 10
            let major: Float = 50

            var minorVerts: [SCNVector3] = []
            var majorVerts: [SCNVector3] = []

            var x = -extent
            while x <= extent + 0.01 {
                let isMajor = abs(x.truncatingRemainder(dividingBy: major)) < 0.01
                let a = SCNVector3(x, -extent, 0)
                let b = SCNVector3(x, extent, 0)
                if isMajor {
                    majorVerts.append(contentsOf: [a, b])
                } else if abs(x.truncatingRemainder(dividingBy: minor)) < 0.01 {
                    minorVerts.append(contentsOf: [a, b])
                }
                x += minor
            }
            var y = -extent
            while y <= extent + 0.01 {
                let isMajor = abs(y.truncatingRemainder(dividingBy: major)) < 0.01
                let a = SCNVector3(-extent, y, 0)
                let b = SCNVector3(extent, y, 0)
                if isMajor {
                    majorVerts.append(contentsOf: [a, b])
                } else if abs(y.truncatingRemainder(dividingBy: minor)) < 0.01 {
                    minorVerts.append(contentsOf: [a, b])
                }
                y += minor
            }

            root.addChildNode(lineNode(minorVerts, color: NSColor(calibratedWhite: 0.32, alpha: 1)))
            root.addChildNode(lineNode(majorVerts, color: NSColor(calibratedWhite: 0.48, alpha: 1)))
            return root
        }

        private func makeAxes() -> SCNNode {
            let root = SCNNode()
            root.name = "axes"
            let length: Float = 60
            root.addChildNode(lineNode([SCNVector3(0, 0, 0.05), SCNVector3(length, 0, 0.05)], color: .systemRed))
            root.addChildNode(lineNode([SCNVector3(0, 0, 0.05), SCNVector3(0, length, 0.05)], color: .systemGreen))
            root.addChildNode(lineNode([SCNVector3(0, 0, 0.05), SCNVector3(0, 0, length)], color: .systemBlue))
            root.addChildNode(axisLabel("X", color: .systemRed, position: SCNVector3(length + 4, 0, 0)))
            root.addChildNode(axisLabel("Y", color: .systemGreen, position: SCNVector3(0, length + 4, 0)))
            root.addChildNode(axisLabel("Z", color: .systemBlue, position: SCNVector3(0, 0, length + 4)))
            return root
        }

        private func axisLabel(_ text: String, color: NSColor, position: SCNVector3) -> SCNNode {
            let label = SCNText(string: text, extrusionDepth: 0.2)
            label.font = NSFont.systemFont(ofSize: 8, weight: .semibold)
            label.flatness = 0.2
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            label.materials = [material]
            let node = SCNNode(geometry: label)
            node.position = position
            node.scale = SCNVector3(0.8, 0.8, 0.8)
            // Keep labels readable: billboard toward camera.
            let billboard = SCNBillboardConstraint()
            billboard.freeAxes = .all
            node.constraints = [billboard]
            return node
        }

        private func lineNode(_ vertices: [SCNVector3], color: NSColor) -> SCNNode {
            guard !vertices.isEmpty else { return SCNNode() }
            let source = SCNGeometrySource(vertices: vertices)
            var indices: [Int32] = Array(0..<Int32(vertices.count))
            let data = Data(bytes: &indices, count: indices.count * MemoryLayout<Int32>.size)
            let element = SCNGeometryElement(
                data: data,
                primitiveType: .line,
                primitiveCount: vertices.count / 2,
                bytesPerIndex: MemoryLayout<Int32>.size
            )
            let geometry = SCNGeometry(sources: [source], elements: [element])
            let material = SCNMaterial()
            material.diffuse.contents = color
            material.lightingModel = .constant
            material.isDoubleSided = true
            geometry.materials = [material]
            return SCNNode(geometry: geometry)
        }
    }
}


/// SCNView that turns a click into an OpenSCAD pin, and accepts dropped model files.
final class AIcadSCNView: SCNView {
    weak var store: CADStore?
    private var downPoint: NSPoint?
    private var rightDownPoint: NSPoint?
    /// True while a left-drag is sliding the pending laser dot across the surface.
    private var draggingPendingPin = false
    private var draggingOverlay = false
    private var draggingFloatingPin = false
    private var floatingDragOrigin = SIMD3<Double>(repeating: 0)
    private var floatingDragStartHit = SIMD3<Double>(repeating: 0)
    private var floatingDragNormal = SIMD3<Double>(0, 0, 1)
    // Grab-to-drag laser dot state (pending or placed)
    var grabbedPinTarget: PinHitTarget?
    var pinGrabOrigin = SIMD3<Double>(repeating: 0)
    var pinGrabStartHit = SIMD3<Double>(repeating: 0)
    var pinGrabPlaneNormal = SIMD3<Double>(0, 0, 1)
    var pinGrabWasFloating = false
    var pinGrabMoved = false
    // Grab-to-rotate / slide / resize selected part state
    var grabbedPartID: String?
    var partGrabStartPoint: NSPoint = .zero
    var partGrabStartTransform = PartTransformOverride()
    var partGrabPlanePoint = SIMD3<Double>(repeating: 0)
    var partGrabPlaneNormal = SIMD3<Double>(0, 0, 1)
    var partGrabStartHit = SIMD3<Double>(repeating: 0)
    var partGrabMoved = false
    var overlayDragLast: NSPoint?
    var overlayDragVertical = false
    var overlayDragPlanePoint: SIMD3<Double>?
    var overlayDragPlaneNormal = SIMD3<Double>(0, 1, 0)
    var overlayDragLastHit: SIMD3<Double>?
    private var keyMonitor: Any?
    var overlayKeyMonitor: Any?

    override var acceptsFirstResponder: Bool { true }

    func removeKeyMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        removeOverlayKeyMonitor()
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let overlayKeyMonitor { NSEvent.removeMonitor(overlayKeyMonitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installOverlayKeyMonitor()
        } else {
            removeOverlayKeyMonitor()
        }
        if window != nil, keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let store = self.store, event.window === self.window else { return event }
                // Don't steal keys while the user is typing in the chat or another text field.
                if self.window?.firstResponder is NSTextView || self.window?.firstResponder is NSText { return event }
                if event.keyCode == 36 || event.keyCode == 76 { // Return / keypad Enter
                    if store.pendingPin != nil {
                        Task { @MainActor in await store.confirmPendingPin() }
                        return nil
                    }
                } else if event.keyCode == 53 { // Escape
                    if store.isReviewingGrokPin {
                        store.cancelPinMode()
                        return nil
                    }
                    if store.pendingPin != nil {
                        store.discardPendingPin()
                        return nil
                    }
                    if store.isPinModeActive {
                        store.cancelPinMode()
                        return nil
                    }
                }
                return event
            }
        } else if window == nil, let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        UndoCommandRouter.shared.refresh()
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        draggingPendingPin = false
        draggingOverlay = false
        draggingFloatingPin = false
        grabbedPinTarget = nil
        grabbedPartID = nil

        if let store, store.overlay != nil, store.moveOverlayMode {
            window?.makeFirstResponder(self)
            draggingOverlay = true
            beginOverlayDrag(at: p, event: event, store: store)
            return
        }

        // 1. Grab any laser dot (pending or placed) directly with the mouse.
        if let store, let pinTarget = pinHit(at: p) {
            if beginPinGrab(target: pinTarget, at: p, store: store) {
                return
            }
        }

        // 2. Pin placement mode: floating reticle or sliding pending dot on surface.
        if let store, store.isPinModeActive, let pending = store.pendingPin, pending.floating {
            if shouldGrabFloatingPin(at: p, pin: pending, store: store) {
                if beginPinGrab(target: .pending, at: p, store: store) {
                    return
                }
            }
            super.mouseDown(with: event)
            return
        }
        if let store, store.isPinModeActive, store.pendingPin != nil {
            if modelHit(at: p, store: store) != nil {
                draggingPendingPin = true
                return
            }
        }

        // 3. Grab selected part directly to Rotate / Slide / Resize on the GPU
        // (clicking background or a different part still passes through to SceneKit camera orbit!).
        if let store {
            let hitPart = visiblePartID(at: p, store: store)
            if ViewportDragMath.shouldGrabSelectedPart(
                selectedPartID: store.selectedPartID,
                hitPartID: hitPart,
                isPinModeActive: store.isPinModeActive,
                isOverlayMoveMode: store.overlay != nil && store.moveOverlayMode
            ), let partID = store.selectedPartID {
                beginPartGrab(partID: partID, at: p, store: store)
                return
            }
        }

        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if draggingOverlay, let store {
            continueOverlayDrag(at: p, store: store)
            return
        }
        if grabbedPinTarget != nil, let store {
            continuePinGrab(at: p, store: store)
            return
        }
        if grabbedPartID != nil, let store {
            continuePartGrab(at: p, store: store)
            return
        }
        if draggingPendingPin, let store {
            if let hit = modelHitWithPart(at: p, store: store) {
                store.setPendingPin(openSCAD: hit.point, normal: hit.normal, partID: hit.partID, partName: hit.partName, floating: false)
            }
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        let up = convert(event.locationInWindow, from: nil)
        if grabbedPinTarget != nil, let store {
            endPinGrab(store: store)
            downPoint = nil
            return
        }
        if grabbedPartID != nil {
            endPartGrab()
            downPoint = nil
            return
        }
        if store?.historyGestureActive == true {
            store?.historyGestureActive = false
            store?.breakHistoryCoalescing()
        }
        let wasSpecial = draggingOverlay || draggingPendingPin || draggingFloatingPin
        draggingOverlay = false
        draggingPendingPin = false
        draggingFloatingPin = false
        if wasSpecial {
            downPoint = nil
            return
        }
        super.mouseUp(with: event)
        defer { downPoint = nil }
        guard let downPoint, hypot(up.x - downPoint.x, up.y - downPoint.y) < 4 else { return }
        guard let store else { return }
        if !store.isPinModeActive {
            // Plain click: select the clicked assembly / overlay part for the Part Appearance & Transform HUD.
            if !(store.overlay != nil && store.moveOverlayMode) {
                selectPart(at: up, store: store)
            }
            return
        }
        // A simple click on a floating dot leaves it in place; other clicks move it
        // within the camera-facing plane and keep it floating in open space.
        if let pending = store.pendingPin, pending.floating {
            if shouldGrabFloatingPin(at: up, pin: pending, store: store) {
                let origin = SIMD3<Double>(pending.x, pending.y, pending.z)
                let center = viewPoint(forOpenSCAD: origin, store: store)
                guard hypot(up.x - center.x, up.y - center.y) > 12 else { return }
                let r = openSCADRay(at: up, store: store)
                let cameraRay = openSCADRay(at: center, store: store)
                if let hit = FloatingPinGeometry.intersection(origin: r.origin, direction: r.direction, planePoint: origin, planeNormal: cameraRay.direction) {
                    store.setPendingPin(openSCAD: hit, normal: SIMD3<Double>(pending.normalX, pending.normalY, pending.normalZ))
                }
            }
            return
        }
        guard let hit = modelHitWithPart(at: up, store: store) else { return }
        store.setPendingPin(openSCAD: hit.point, normal: hit.normal, partID: hit.partID, partName: hit.partName, floating: false)
    }

    override func rightMouseDown(with event: NSEvent) {
        rightDownPoint = convert(event.locationInWindow, from: nil)
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        let up = convert(event.locationInWindow, from: nil)
        let down = rightDownPoint
        rightDownPoint = nil
        super.rightMouseUp(with: event)
        guard let down, let store else { return }
        handleRightClickUp(at: up, downPoint: down, store: store)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL],
              let url = urls.first else { return false }
        let ext = url.pathExtension.lowercased()
        guard CADStore.importableExtensions.contains(ext) else { return false }
        Task { @MainActor in
            await store?.importModel(from: url)
        }
        return true
    }
}
