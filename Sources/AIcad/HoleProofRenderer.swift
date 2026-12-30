import Foundation
import AppKit
import SceneKit
import Metal
import simd

/// Renders Metal-GPU per-hole visual proof images (Light Test + 3D Virtual Bolt Test)
/// and drives live 3D highlighting during the Per-Hole Confirmation Wizard.
@MainActor
enum HoleProofRenderer {

    private static let wizardNodeName = "aicadHoleWizardHighlight"
    private static let proofOverlayName = "aicadHoleProofOverlay"
    private static let biasNodeName = "aicadCoplanarRenderBias"

    /// Render-only separation (mm) applied to the non-plate parts away from the plate faces,
    /// so coplanar mating faces never z-fight in extreme close-ups. Visual only.
    static let coplanarRenderBiasMm: Double = 0.015

    // MARK: - Coordinate Helpers (OpenSCAD -> zUpRoot local -> SceneKit world)

    private static func toZUpLocal(_ p: SIMD3<Double>, placement: ModelCoordinates.Placement) -> SCNVector3 {
        let local = ModelCoordinates.geometryLocal(fromOpenSCAD: p, placement: placement)
        return SCNVector3(local.x, local.y, local.z)
    }

    /// Builds an orientation quaternion in zUpRoot local space that aligns SceneKit's +Y axis (cylinder axis)
    /// with the given OpenSCAD unit direction `dir`.
    private static func alignYAxis(to dir: SIMD3<Double>) -> SCNQuaternion {
        let d = simd_normalize(dir)
        let up = SIMD3<Double>(0, 1, 0)
        let dot = simd_dot(up, d)
        if dot > 0.99999 {
            return SCNQuaternion(0, 0, 0, 1)
        }
        if dot < -0.99999 {
            return SCNQuaternion(1, 0, 0, 0) // 180 deg around X
        }
        let axis = simd_normalize(simd_cross(up, d))
        let angle = acos(max(-1.0, min(1.0, dot)))
        let half = angle * 0.5
        let s = sin(half)
        return SCNQuaternion(axis.x * s, axis.y * s, axis.z * s, cos(half))
    }

    /// Picks a stable unit vector perpendicular to `axis`.
    private static func perpVector(to axis: SIMD3<Double>) -> SIMD3<Double> {
        let a = simd_normalize(axis)
        let ref = abs(a.z) < 0.9 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(1, 0, 0)
        return simd_normalize(simd_cross(a, ref))
    }

    // MARK: - Live 3D Wizard Highlight & Camera Focus

    static func clearWizardHighlight() {
        guard let coordinator = ViewportRegistry.shared.coordinator else { return }
        coordinator.zUpRoot.childNode(withName: wizardNodeName, recursively: false)?.removeFromParentNode()
    }

    static func showWizardHighlight(
        for hole: DetectedHole,
        totalHoles: Int,
        placement: ModelCoordinates.Placement
    ) {
        guard let view = ViewportRegistry.shared.view,
              let coordinator = ViewportRegistry.shared.coordinator else { return }

        clearWizardHighlight()

        let group = SCNNode()
        group.name = wizardNodeName

        let centerLocal = toZUpLocal(hole.center3D, placement: placement)
        let axisOut = -simd_normalize(hole.insertionAxis) // Points out toward entry side
        let q = alignYAxis(to: axisOut)

        // Glowing pulsing ring around the hole mouth
        let ringR = max(2.2, hole.partHoleDiameterMm * 0.65)
        let torus = SCNTorus(ringRadius: CGFloat(ringR), pipeRadius: CGFloat(max(0.45, ringR * 0.14)))
        let ringMat = SCNMaterial()
        ringMat.diffuse.contents = NSColor(srgbRed: 0.05, green: 0.92, blue: 1.0, alpha: 1.0)
        ringMat.emission.contents = NSColor(srgbRed: 0.05, green: 0.85, blue: 1.0, alpha: 1.0)
        torus.materials = [ringMat]
        let ringNode = SCNNode(geometry: torus)
        ringNode.position = centerLocal
        ringNode.orientation = q
        let pulse = SCNAction.sequence([
            SCNAction.scale(to: 1.22, duration: 0.5),
            SCNAction.scale(to: 1.0, duration: 0.5)
        ])
        ringNode.runAction(SCNAction.repeatForever(pulse))
        group.addChildNode(ringNode)

        // Glowing entry-side laser pointer beam
        let beamLen: Double = 22.0
        let beam = SCNCylinder(radius: CGFloat(max(0.45, hole.partHoleDiameterMm * 0.18)), height: CGFloat(beamLen))
        let beamMat = SCNMaterial()
        beamMat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.86, blue: 0.1, alpha: 0.85)
        beamMat.emission.contents = NSColor(srgbRed: 1.0, green: 0.80, blue: 0.0, alpha: 0.9)
        beam.materials = [beamMat]
        let beamNode = SCNNode(geometry: beam)
        let beamCenterScad = hole.center3D + axisOut * (beamLen * 0.35)
        beamNode.position = toZUpLocal(beamCenterScad, placement: placement)
        beamNode.orientation = q
        group.addChildNode(beamNode)

        coordinator.zUpRoot.addChildNode(group)

        // Focus the viewport camera toward this hole from a clean 3/4 entry-side angle
        let targetWorld = coordinator.zUpRoot.convertPosition(centerLocal, to: nil)
        let perp1 = perpVector(to: axisOut)
        let perp2 = simd_normalize(simd_cross(axisOut, perp1))
        let camDirScad = simd_normalize(axisOut * 0.82 + perp1 * 0.42 + perp2 * 0.38)
        let dist = max(55.0, Double(coordinator.modelRadius) * 1.45)
        let camScad = hole.center3D + camDirScad * dist
        let camLocal = toZUpLocal(camScad, placement: placement)
        let camWorld = coordinator.zUpRoot.convertPosition(camLocal, to: nil)

        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0.35
        coordinator.cameraNode.position = camWorld
        coordinator.cameraNode.look(at: targetWorld)
        view.pointOfView = coordinator.cameraNode
        view.defaultCameraController.target = targetWorld
        SCNTransaction.commit()
    }

    // MARK: - Metal-GPU Proof Close-Ups + Contact Sheet

    struct RenderOutput {
        var results: [HoleVerificationResult]
        var contactSheetPath: String?
        var contactSheetPNG: Data?
        var outputDirectory: String
    }

    static func renderProofGallery(
        report: HoleVerificationReport,
        context: HoleDetectionContext,
        placement: ModelCoordinates.Placement
    ) -> RenderOutput? {
        guard let view = ViewportRegistry.shared.view,
              let scene = view.scene,
              let coordinator = ViewportRegistry.shared.coordinator,
              let device = view.device ?? MTLCreateSystemDefaultDevice() else {
            return nil
        }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AIcad-hole-proofs", isDirectory: true)
            .appendingPathComponent("run_\(Int(Date().timeIntervalSince1970))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Hide any active wizard highlight during offscreen proof renders
        let wizardNode = coordinator.zUpRoot.childNode(withName: wizardNodeName, recursively: false)
        let wizardWasHidden = wizardNode?.isHidden ?? false
        wizardNode?.isHidden = true
        defer { wizardNode?.isHidden = wizardWasHidden }

        let savedPOV = view.pointOfView
        let savedTransform = savedPOV?.transform

        // Temporarily split the displayed assembly into plate / part A / part B nodes and nudge
        // the two non-plate parts 0.015 mm outward along the plate normal (render-only).
        let restoreBias = applyCoplanarRenderBias(context: context, placement: placement, coordinator: coordinator)
        defer { restoreBias() }

        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene

        let panelW = 520
        let panelH = 420

        var updatedResults: [HoleVerificationResult] = []
        var panelPairs: [(HoleVerificationResult, NSImage, NSImage)] = []

        for var res in report.results {
            let idxStr = String(format: "%02d", res.hole.index)

            // 1. Light-Test Close-Up (Metal GPU)
            if let lightImg = renderLightPanel(
                res: res,
                context: context,
                placement: placement,
                coordinator: coordinator,
                scene: scene,
                renderer: renderer,
                width: panelW,
                height: panelH
            ) {
                let annotated = annotatePanel(
                    lightImg,
                    width: panelW,
                    height: panelH,
                    topLeft: "HOLE #\(res.hole.index) · LIGHT TEST",
                    badgeText: res.daylight.passed
                        ? String(format: "PASS %.0f%%", res.daylight.daylightPercent)
                        : String(format: "FAIL %.0f%%", res.daylight.daylightPercent),
                    passed: res.daylight.passed,
                    subtitle: "\(res.hole.label) · ⌀\(String(format: "%.1f", res.hole.plateHoleDiameterMm ?? res.hole.partHoleDiameterMm))mm"
                )
                let url = dir.appendingPathComponent("hole_\(idxStr)_light.png")
                if let png = ViewportSnapshot.exactPixelPNG(annotated, width: panelW, height: panelH) {
                    try? png.write(to: url)
                    res.lightImagePath = url.path
                }

                // 2. Bolt-Test Close-Up (Metal GPU)
                if let boltImg = renderBoltPanel(
                    res: res,
                    context: context,
                    placement: placement,
                    coordinator: coordinator,
                    scene: scene,
                    renderer: renderer,
                    width: panelW,
                    height: panelH
                ) {
                    let boltAnnotated = annotatePanel(
                        boltImg,
                        width: panelW,
                        height: panelH,
                        topLeft: "HOLE #\(res.hole.index) · 3D BOLT TEST",
                        badgeText: res.bolt.passed ? "PASS · \(res.hole.fastener.name)" : "FAIL · BLOCKED",
                        passed: res.bolt.passed,
                        subtitle: res.hole.isTappedInPlate ? "Tapped in plate · Seated" : "Through-bolt + nut"
                    )
                    let boltURL = dir.appendingPathComponent("hole_\(idxStr)_bolt.png")
                    if let bpng = ViewportSnapshot.exactPixelPNG(boltAnnotated, width: panelW, height: panelH) {
                        try? bpng.write(to: boltURL)
                        res.boltImagePath = boltURL.path
                    }
                    panelPairs.append((res, annotated, boltAnnotated))
                }
            }
            updatedResults.append(res)
        }

        // Restore live viewport camera
        view.pointOfView = savedPOV
        if let savedPOV, let savedTransform { savedPOV.transform = savedTransform }

        // Stitch contact sheet PNG
        var sheetPath: String? = nil
        var sheetPNG: Data? = nil
        if !panelPairs.isEmpty {
            let passCount = updatedResults.filter(\.passed).count
            let overallPass = passCount == updatedResults.count
            let title = overallPass ? "AIcad Hole Verification Proof — \(passCount)/\(updatedResults.count) Holes PASSED (Daylight Ray + 3D Bolt Insertion)" : "AIcad Hole Verification Proof — \(passCount)/\(updatedResults.count) Holes Passed (\(updatedResults.count - passCount) Failed)"
            if let stitched = stitchContactSheet(pairs: panelPairs, headerTitle: title, overallPass: overallPass) {
                let url = dir.appendingPathComponent("hole_proof_sheet.png")
                if (try? stitched.write(to: url)) != nil {
                    sheetPath = url.path
                    sheetPNG = stitched
                }
            }
        }

        return RenderOutput(
            results: updatedResults,
            contactSheetPath: sheetPath,
            contactSheetPNG: sheetPNG,
            outputDirectory: dir.path
        )
    }

    private static func renderLightPanel(
        res: HoleVerificationResult,
        context: HoleDetectionContext,
        placement: ModelCoordinates.Placement,
        coordinator: SceneKitContainer.Coordinator,
        scene: SCNScene,
        renderer: SCNRenderer,
        width: Int,
        height: Int
    ) -> NSImage? {
        let hole = res.hole
        let frame = context.frame
        let axisIn = simd_normalize(hole.insertionAxis) // Entry -> plate
        let axisOut = -axisIn                           // Plate -> entry

        let overlay = SCNNode()
        overlay.name = proofOverlayName

        let beamRadius = max(0.75, (hole.plateHoleDiameterMm ?? hole.partHoleDiameterMm) * 0.40)
        let beamLen = hole.plateThicknessMm + 28.0
        let beamCenterW = (hole.entryFaceW + hole.farFaceW) * 0.5 + Double(hole.partSide) * 2.0
        let beamCenterScad = frame.point(u: hole.center2D.x, v: hole.center2D.y, w: beamCenterW)

        let cyl = SCNCylinder(radius: CGFloat(beamRadius), height: CGFloat(beamLen))
        let mat = SCNMaterial()
        if res.daylight.passed {
            mat.diffuse.contents = NSColor(srgbRed: 0.08, green: 0.98, blue: 0.35, alpha: 0.78)
            mat.emission.contents = NSColor(srgbRed: 0.05, green: 0.85, blue: 0.28, alpha: 0.85)
        } else {
            mat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.14, blue: 0.14, alpha: 0.82)
            mat.emission.contents = NSColor(srgbRed: 0.95, green: 0.10, blue: 0.10, alpha: 0.90)
        }
        mat.transparencyMode = .aOne
        cyl.materials = [mat]

        let beamNode = SCNNode(geometry: cyl)
        beamNode.position = toZUpLocal(beamCenterScad, placement: placement)
        beamNode.orientation = alignYAxis(to: axisOut)
        overlay.addChildNode(beamNode)

        // Glowing halo ring on entry face
        let ring = SCNTorus(ringRadius: CGFloat(beamRadius * 1.45), pipeRadius: CGFloat(max(0.32, beamRadius * 0.18)))
        let ringMat = SCNMaterial()
        ringMat.diffuse.contents = res.daylight.passed
            ? NSColor(srgbRed: 0.2, green: 1.0, blue: 0.45, alpha: 1.0)
            : NSColor(srgbRed: 1.0, green: 0.2, blue: 0.2, alpha: 1.0)
        ringMat.emission.contents = ringMat.diffuse.contents
        ring.materials = [ringMat]
        let ringNode = SCNNode(geometry: ring)
        ringNode.position = toZUpLocal(frame.point(u: hole.center2D.x, v: hole.center2D.y, w: res.bolt.seatW), placement: placement)
        ringNode.orientation = alignYAxis(to: axisOut)
        overlay.addChildNode(ringNode)

        // Collision sphere if blocked
        if !res.daylight.passed, let bp = res.daylight.blockPoint {
            let sph = SCNSphere(radius: CGFloat(max(1.2, beamRadius * 0.7)))
            let sm = SCNMaterial()
            sm.diffuse.contents = NSColor.red
            sm.emission.contents = NSColor(srgbRed: 1, green: 0.1, blue: 0.1, alpha: 1)
            sph.materials = [sm]
            let sNode = SCNNode(geometry: sph)
            sNode.position = toZUpLocal(bp, placement: placement)
            overlay.addChildNode(sNode)
        }

        coordinator.zUpRoot.addChildNode(overlay)
        defer { overlay.removeFromParentNode() }

        // Position close-up camera nearly along hole axis, biased radially outward so the housing never blocks the view
        let focusScad = frame.point(u: hole.center2D.x, v: hole.center2D.y, w: res.bolt.seatW)
        let rawRad = frame.u * hole.center2D.x + frame.v * hole.center2D.y
        let radialOut = simd_length(rawRad) > 0.5 ? simd_normalize(rawRad) : perpVector(to: axisOut)
        let tangent = simd_normalize(simd_cross(axisOut, radialOut))
        let camDir = simd_normalize(axisOut * 0.86 + radialOut * 0.48 + tangent * 0.16)
        let dist = max(30.0, hole.partHoleDiameterMm * 6.2)
        let camScad = focusScad + camDir * dist

        return renderWithTempCamera(
            scene: scene,
            renderer: renderer,
            coordinator: coordinator,
            camScad: camScad,
            targetScad: focusScad,
            placement: placement,
            width: width,
            height: height
        )
    }

    private static func renderBoltPanel(
        res: HoleVerificationResult,
        context: HoleDetectionContext,
        placement: ModelCoordinates.Placement,
        coordinator: SceneKitContainer.Coordinator,
        scene: SCNScene,
        renderer: SCNRenderer,
        width: Int,
        height: Int
    ) -> NSImage? {
        let hole = res.hole
        let bolt = res.bolt
        let frame = context.frame
        let axisOut = -simd_normalize(hole.insertionAxis) // Plate -> entry side
        let q = alignYAxis(to: axisOut)

        let overlay = SCNNode()
        overlay.name = proofOverlayName

        // Bolt material (metallic green-silver on PASS, bright red on FAIL)
        let boltMat = SCNMaterial()
        boltMat.lightingModel = .physicallyBased
        if bolt.passed {
            boltMat.diffuse.contents = NSColor(srgbRed: 0.20, green: 0.92, blue: 0.44, alpha: 1.0)
            boltMat.metalness.contents = 0.55
            boltMat.roughness.contents = 0.30
            boltMat.emission.contents = NSColor(srgbRed: 0.04, green: 0.22, blue: 0.09, alpha: 1.0)
        } else {
            boltMat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.16, blue: 0.16, alpha: 1.0)
            boltMat.metalness.contents = 0.35
            boltMat.roughness.contents = 0.35
            boltMat.emission.contents = NSColor(srgbRed: 0.35, green: 0.04, blue: 0.04, alpha: 1.0)
        }

        // 1. Bolt shank (from tipW to seatW)
        let shankLen = max(3.0, abs(bolt.seatW - bolt.tipW))
        let shankMidW = (bolt.seatW + bolt.tipW) * 0.5
        let shankGeom = SCNCylinder(radius: CGFloat(bolt.shankDiameterMm * 0.5), height: CGFloat(shankLen))
        shankGeom.materials = [boltMat]
        let shankNode = SCNNode(geometry: shankGeom)
        shankNode.position = toZUpLocal(frame.point(u: hole.center2D.x, v: hole.center2D.y, w: shankMidW), placement: placement)
        shankNode.orientation = q
        overlay.addChildNode(shankNode)

        // 2. Socket Head Cap Screw (SHCS) head sitting on seatW
        let headMidW = bolt.seatW + Double(hole.partSide) * (bolt.headHeightMm * 0.5)
        let headGeom = SCNCylinder(radius: CGFloat(bolt.headDiameterMm * 0.5), height: CGFloat(bolt.headHeightMm))
        headGeom.materials = [boltMat]
        let headNode = SCNNode(geometry: headGeom)
        headNode.position = toZUpLocal(frame.point(u: hole.center2D.x, v: hole.center2D.y, w: headMidW), placement: placement)
        headNode.orientation = q
        overlay.addChildNode(headNode)

        // 3. Dark hex socket recess on top of SHCS head
        let hexMat = SCNMaterial()
        hexMat.diffuse.contents = NSColor(calibratedWhite: 0.08, alpha: 1.0)
        let hexGeom = SCNCylinder(radius: CGFloat(bolt.headDiameterMm * 0.28), height: CGFloat(0.4))
        hexGeom.radialSegmentCount = 6
        hexGeom.materials = [hexMat]
        let hexW = bolt.seatW + Double(hole.partSide) * (bolt.headHeightMm + 0.05)
        let hexNode = SCNNode(geometry: hexGeom)
        hexNode.position = toZUpLocal(frame.point(u: hole.center2D.x, v: hole.center2D.y, w: hexW), placement: placement)
        hexNode.orientation = q
        overlay.addChildNode(hexNode)

        // 4. Subtle translucent insertion path guide above bolt head
        let guideLen = 10.0
        let guideGeom = SCNCylinder(radius: CGFloat(bolt.shankDiameterMm * 0.14), height: CGFloat(guideLen))
        let guideMat = SCNMaterial()
        guideMat.diffuse.contents = bolt.passed
            ? NSColor(srgbRed: 0.25, green: 1.0, blue: 0.55, alpha: 0.45)
            : NSColor(srgbRed: 1.0, green: 0.25, blue: 0.25, alpha: 0.55)
        guideMat.emission.contents = guideMat.diffuse.contents
        guideGeom.materials = [guideMat]
        let guideW = bolt.seatW + Double(hole.partSide) * (bolt.headHeightMm + guideLen * 0.5 + 1.0)
        let guideNode = SCNNode(geometry: guideGeom)
        guideNode.position = toZUpLocal(frame.point(u: hole.center2D.x, v: hole.center2D.y, w: guideW), placement: placement)
        guideNode.orientation = q
        overlay.addChildNode(guideNode)

        // 5. Collision marker if FAIL
        if !bolt.passed, let cp = bolt.collisionPoint {
            let sph = SCNSphere(radius: CGFloat(max(1.2, bolt.shankDiameterMm * 0.35)))
            let sm = SCNMaterial()
            sm.diffuse.contents = NSColor.red
            sm.emission.contents = NSColor(srgbRed: 1, green: 0.1, blue: 0.1, alpha: 1)
            sph.materials = [sm]
            let sNode = SCNNode(geometry: sph)
            sNode.position = toZUpLocal(cp, placement: placement)
            overlay.addChildNode(sNode)
        }

        coordinator.zUpRoot.addChildNode(overlay)
        defer { overlay.removeFromParentNode() }

        // Angled 3/4 close-up from radially outside the assembly centered on the seated bolt head & flange
        let focusScad = frame.point(u: hole.center2D.x, v: hole.center2D.y, w: bolt.seatW + Double(hole.partSide) * (bolt.headHeightMm * 0.4))
        let rawRad = frame.u * hole.center2D.x + frame.v * hole.center2D.y
        let radialOut = simd_length(rawRad) > 0.5 ? simd_normalize(rawRad) : perpVector(to: axisOut)
        let tangent = simd_normalize(simd_cross(axisOut, radialOut))
        let camDir = simd_normalize(axisOut * 0.66 + radialOut * 0.66 + tangent * 0.35)
        let dist = max(32.0, bolt.headDiameterMm * 4.3)
        let camScad = focusScad + camDir * dist

        return renderWithTempCamera(
            scene: scene,
            renderer: renderer,
            coordinator: coordinator,
            camScad: camScad,
            targetScad: focusScad,
            placement: placement,
            width: width,
            height: height
        )
    }

    private static func renderWithTempCamera(
        scene: SCNScene,
        renderer: SCNRenderer,
        coordinator: SceneKitContainer.Coordinator,
        camScad: SIMD3<Double>,
        targetScad: SIMD3<Double>,
        placement: ModelCoordinates.Placement,
        width: Int,
        height: Int
    ) -> NSImage? {
        let camNode = SCNNode()
        let cam = SCNCamera()
        cam.fieldOfView = 38
        // Tight depth range around the close-up subject: depth precision scales with zNear,
        // so coplanar mating faces separated by the 0.015 mm render-only bias resolve cleanly.
        let camDist = simd_length(camScad - targetScad)
        cam.zNear = max(1.0, camDist * 0.25)
        cam.zFar = max(cam.zNear + 10.0, camDist * 4.0)
        cam.wantsHDR = false
        camNode.camera = cam

        let camWorld = coordinator.zUpRoot.convertPosition(toZUpLocal(camScad, placement: placement), to: nil)
        let targetWorld = coordinator.zUpRoot.convertPosition(toZUpLocal(targetScad, placement: placement), to: nil)
        camNode.position = camWorld
        camNode.look(at: targetWorld)

        scene.rootNode.addChildNode(camNode)
        defer { camNode.removeFromParentNode() }

        renderer.pointOfView = camNode
        return renderer.snapshot(atTime: 0, with: CGSize(width: width, height: height), antialiasingMode: .multisampling4X)
    }

    // MARK: - Annotation & Contact Sheet Stitching

    private static func annotatePanel(
        _ image: NSImage,
        width: Int,
        height: Int,
        topLeft: String,
        badgeText: String,
        passed: Bool,
        subtitle: String
    ) -> NSImage {
        let canvas = NSImage(size: NSSize(width: width, height: height))
        canvas.lockFocus()
        let full = NSRect(x: 0, y: 0, width: width, height: height)
        image.draw(in: full)

        // Top-left title pill
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 15),
            .foregroundColor: NSColor.white
        ]
        let titleStr = NSAttributedString(string: "  \(topLeft)  ", attributes: titleAttrs)
        let ts = titleStr.size()
        let titleBg = NSRect(x: 10, y: CGFloat(height) - ts.height - 14, width: ts.width, height: ts.height + 6)
        NSColor(calibratedWhite: 0.05, alpha: 0.78).setFill()
        NSBezierPath(roundedRect: titleBg, xRadius: 5, yRadius: 5).fill()
        titleStr.draw(at: NSPoint(x: titleBg.minX, y: titleBg.minY + 3))

        // Top-right PASS / FAIL badge
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 15),
            .foregroundColor: NSColor.white
        ]
        let badgeStr = NSAttributedString(string: "  \(badgeText)  ", attributes: badgeAttrs)
        let bs = badgeStr.size()
        let badgeBg = NSRect(x: CGFloat(width) - bs.width - 10, y: CGFloat(height) - bs.height - 14, width: bs.width, height: bs.height + 6)
        (passed
            ? NSColor(srgbRed: 0.09, green: 0.62, blue: 0.26, alpha: 0.92)
            : NSColor(srgbRed: 0.85, green: 0.14, blue: 0.14, alpha: 0.94)
        ).setFill()
        NSBezierPath(roundedRect: badgeBg, xRadius: 5, yRadius: 5).fill()
        badgeStr.draw(at: NSPoint(x: badgeBg.minX, y: badgeBg.minY + 3))

        // Bottom subtitle strip
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor(calibratedWhite: 0.92, alpha: 1.0)
        ]
        let subStr = NSAttributedString(string: "  \(subtitle)  ", attributes: subAttrs)
        let ss = subStr.size()
        let subBg = NSRect(x: 10, y: 10, width: ss.width, height: ss.height + 5)
        NSColor(calibratedWhite: 0.05, alpha: 0.72).setFill()
        NSBezierPath(roundedRect: subBg, xRadius: 4, yRadius: 4).fill()
        subStr.draw(at: NSPoint(x: subBg.minX, y: subBg.minY + 2))

        // Colored border
        (passed
            ? NSColor(srgbRed: 0.18, green: 0.82, blue: 0.38, alpha: 0.9)
            : NSColor(srgbRed: 0.95, green: 0.22, blue: 0.22, alpha: 0.95)
        ).setStroke()
        let border = NSBezierPath(rect: full.insetBy(dx: 1.5, dy: 1.5))
        border.lineWidth = 3
        border.stroke()

        canvas.unlockFocus()
        return canvas
    }

    private static func stitchContactSheet(
        pairs: [(HoleVerificationResult, NSImage, NSImage)],
        headerTitle: String,
        overallPass: Bool
    ) -> Data? {
        let count = pairs.count
        guard count > 0 else { return nil }

        let pairsPerRow: Int
        if count <= 4 {
            pairsPerRow = 1
        } else if count <= 10 {
            pairsPerRow = 3
        } else {
            pairsPerRow = 4
        }
        let rows = Int(ceil(Double(count) / Double(pairsPerRow)))
        let cellW = 400
        let cellH = 330
        let pairGap = 14
        let innerGap = 4
        let pad = 18
        let headerH = 68

        let pairW = cellW * 2 + innerGap
        let totalW = pad * 2 + pairsPerRow * pairW + (pairsPerRow - 1) * pairGap
        let totalH = headerH + pad * 2 + rows * cellH + (rows - 1) * pairGap

        let sheet = NSImage(size: NSSize(width: totalW, height: totalH))
        sheet.lockFocus()

        NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0).setFill()
        NSRect(x: 0, y: 0, width: totalW, height: totalH).fill()

        // Header bar
        let headerRect = NSRect(x: 0, y: totalH - headerH, width: totalW, height: headerH)
        (overallPass
            ? NSColor(srgbRed: 0.08, green: 0.30, blue: 0.16, alpha: 1.0)
            : NSColor(srgbRed: 0.38, green: 0.10, blue: 0.10, alpha: 1.0)
        ).setFill()
        headerRect.fill()

        let hAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 24),
            .foregroundColor: NSColor.white
        ]
        let hStr = NSAttributedString(string: headerTitle, attributes: hAttrs)
        let hs = hStr.size()
        hStr.draw(at: NSPoint(x: CGFloat(pad), y: CGFloat(totalH - headerH) + (CGFloat(headerH) - hs.height) * 0.5))

        for (i, item) in pairs.enumerated() {
            let r = i / pairsPerRow
            let c = i % pairsPerRow
            let x0 = pad + c * (pairW + pairGap)
            let yTop = totalH - headerH - pad - r * (cellH + pairGap)
            let y0 = yTop - cellH

            let lightRect = NSRect(x: x0, y: y0, width: cellW, height: cellH)
            let boltRect = NSRect(x: x0 + cellW + innerGap, y: y0, width: cellW, height: cellH)
            item.1.draw(in: lightRect)
            item.2.draw(in: boltRect)
        }

        sheet.unlockFocus()
        return ViewportSnapshot.exactPixelPNG(sheet, width: totalW, height: totalH)
    }

    // MARK: - Render-Only Coplanar Bias (visual SCNNodes only)

    enum PartRole { case plate, a, b }

    /// Classifies each displayed triangle as plate / part A / part B.
    /// Uses color groups when the assembly is colored (each color() group votes by its
    /// triangles that lie unambiguously on one part's surface), falling back to nearest surface.
    static func classifyTriangles(
        mesh: STLMesh,
        context: HoleDetectionContext
    ) -> [PartRole] {
        let tris = mesh.triangles
        func centroid(_ t: STLTriangle) -> SIMD3<Double> {
            SIMD3(
                Double(t.a.x + t.b.x + t.c.x) / 3,
                Double(t.a.y + t.b.y + t.c.y) / 3,
                Double(t.a.z + t.b.z + t.c.z) / 3
            )
        }
        let eps = 0.02
        var nearest: [PartRole] = []
        var unambiguous: [PartRole?] = []
        nearest.reserveCapacity(tris.count)
        unambiguous.reserveCapacity(tris.count)
        for t in tris {
            let c = centroid(t)
            let dp = MeshContactAnalyzer.distanceToSurface(c, context.plateBVH)
            let da = MeshContactAnalyzer.distanceToSurface(c, context.aBVH)
            let db = MeshContactAnalyzer.distanceToSurface(c, context.bBVH)
            let m = min(dp, da, db)
            let role: PartRole = (dp <= m + 1e-9) ? .plate : (da <= m + 1e-9 ? .a : .b)
            nearest.append(role)
            let onP = dp < eps, onA = da < eps, onB = db < eps
            let count = (onP ? 1 : 0) + (onA ? 1 : 0) + (onB ? 1 : 0)
            if count == 1 {
                unambiguous.append(onP ? .plate : (onA ? .a : .b))
            } else if count == 0 {
                unambiguous.append(role)
            } else {
                unambiguous.append(nil)
            }
        }

        guard let colors = mesh.triangleColors, colors.count == tris.count else { return nearest }
        var votes: [Int: [PartRole: Int]] = [:]
        var keys: [Int] = []
        var palette: [STLColor?] = []
        for (i, c) in colors.enumerated() {
            let k: Int
            if let idx = palette.firstIndex(where: { $0 == c }) { k = idx } else { palette.append(c); k = palette.count - 1 }
            keys.append(k)
            if let u = unambiguous[i] { votes[k, default: [:]][u, default: 0] += 1 }
        }
        guard palette.count >= 2 else { return nearest }
        var groupRole: [Int: PartRole] = [:]
        for (k, v) in votes {
            if let best = v.max(by: { $0.value < $1.value }) { groupRole[k] = best.key }
        }
        return (0..<tris.count).map { i in groupRole[keys[i]] ?? nearest[i] }
    }

    private static func submesh(_ mesh: STLMesh, indices: [Int]) -> STLMesh {
        var out = mesh
        out.triangles = indices.map { mesh.triangles[$0] }
        if let colors = mesh.triangleColors, colors.count == mesh.triangles.count {
            out.triangleColors = indices.map { colors[$0] }
        }
        out.bounds = mesh.bounds
        return out
    }

    /// Returns a closure that restores the original display. No-op if the split is not possible.
    private static func applyCoplanarRenderBias(
        context: HoleDetectionContext,
        placement: ModelCoordinates.Placement,
        coordinator: SceneKitContainer.Coordinator
    ) -> () -> Void {
        guard let mesh = coordinator.displayedMesh, !mesh.triangles.isEmpty,
              let original = coordinator.modelNode.childNodes.first(where: { $0.name == "model" }) else {
            return {}
        }
        let roles = classifyTriangles(mesh: mesh, context: context)
        var idx: [PartRole: [Int]] = [.plate: [], .a: [], .b: []]
        for (i, r) in roles.enumerated() { idx[r, default: []].append(i) }
        guard let plateIdx = idx[.plate], let aIdx = idx[.a], let bIdx = idx[.b],
              !plateIdx.isEmpty, !aIdx.isEmpty, !bIdx.isEmpty else {
            return {}
        }

        let group = SCNNode()
        group.name = biasNodeName
        let axis = simd_normalize(context.frame.axis)
        func add(_ indices: [Int], offset: SIMD3<Double>) {
            let geometry = STLParser.makeGeometry(from: submesh(mesh, indices: indices))
            let node = SCNNode(geometry: geometry)
            node.position = SCNVector3(offset.x, offset.y, offset.z)
            group.addChildNode(node)
        }
        add(plateIdx, offset: SIMD3<Double>(0, 0, 0))
        add(aIdx, offset: axis * Double(context.sideA) * coplanarRenderBiasMm)
        add(bIdx, offset: axis * Double(context.sideB) * coplanarRenderBiasMm)

        let wasHidden = original.isHidden
        original.isHidden = true
        // Multi-part assemblies draw each part as its own node; hide those while the bias split is shown.
        let partNodes = coordinator.modelNode.childNodes.filter { ($0.name ?? "").hasPrefix("part:") && !$0.isHidden }
        partNodes.forEach { $0.isHidden = true }
        coordinator.modelNode.addChildNode(group)
        return {
            group.removeFromParentNode()
            original.isHidden = wasHidden
            partNodes.forEach { $0.isHidden = false }
        }
    }
}

