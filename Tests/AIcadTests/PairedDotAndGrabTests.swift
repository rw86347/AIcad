import XCTest
import simd
@testable import AIcad

final class PairedDotAndGrabTests: XCTestCase {

    // MARK: - 1. PinPoint Backwards-Compatible Codable + Label Suggestions + Same-Name Pairing

    func testPinPointDecodesLegacyJSONWithoutPartFields() throws {
        let json = """
        {
          "id": "FB4B9D1B-9C5E-414C-962B-EF9DF65469A0",
          "label": "bellhousing_bolt",
          "x": 149.37, "y": -106.41, "z": 194.04,
          "normalX": 0, "normalY": 0, "normalZ": 1,
          "createdAt": 0,
          "color": "red",
          "floating": false
        }
        """
        let pin = try JSONDecoder().decode(PinPoint.self, from: Data(json.utf8))
        XCTAssertEqual(pin.label, "bellhousing_bolt")
        XCTAssertNil(pin.partID)
        XCTAssertNil(pin.partName)
        XCTAssertEqual(pin.displayName, "red laser dot (bellhousing_bolt)")
    }

    func testSameNameDotsOnDifferentPartsDoNotOverwriteAndPairCleanly() {
        let pins = [
            PinPoint(label: "A", x: 10, y: 0, z: 0, color: "red", partID: "part:0", partName: "Transmission"),
            PinPoint(label: "B", x: 10, y: 50, z: 0, color: "blue", partID: "part:0", partName: "Transmission"),
            PinPoint(label: "C", x: 10, y: 0, z: 40, color: "green", partID: "part:0", partName: "Transmission"),
            PinPoint(label: "A", x: 100, y: 20, z: 5, color: "red", partID: "part:1", partName: "Bellhousing"),
            PinPoint(label: "B", x: 100, y: 70, z: 5, color: "blue", partID: "part:1", partName: "Bellhousing"),
            PinPoint(label: "C", x: 100, y: 20, z: 45, color: "green", partID: "part:1", partName: "Bellhousing")
        ]

        XCTAssertEqual(pins.count, 6)
        XCTAssertEqual(PairedDotAlignment.existingLabels(in: pins), ["A", "B", "C"])
        XCTAssertEqual(PairedDotAlignment.suggestedLabels(in: pins), ["A", "B", "C"])

        let pairs = PairedDotAlignment.findPairs(pins: pins, movingPartID: "part:1", fixedPartID: "part:0")
        XCTAssertEqual(pairs.count, 3)
        XCTAssertEqual(pairs.map(\.label), ["A", "B", "C"])
        XCTAssertEqual(pairs[0].sourcePin.partName, "Bellhousing")
        XCTAssertEqual(pairs[0].targetPin.partName, "Transmission")

        let parts = [
            ViewportPart(id: "part:0", name: "Transmission", assemblyIndex: 0, isOverlay: false),
            ViewportPart(id: "part:1", name: "Bellhousing", assemblyIndex: 1, isOverlay: false)
        ]
        let candidates = PairedDotAlignment.detectCandidates(pins: pins, parts: parts, preferredMovingPartID: "part:1")
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].movingPartID, "part:1")
        XCTAssertEqual(candidates[0].fixedPartID, "part:0")
        XCTAssertEqual(candidates[0].pairs.count, 3)
        XCTAssertFalse(candidates[0].suggestedMatchScale)
    }

    func testSuggestedLabelsIncludesExistingPlusABC() {
        let pins = [
            PinPoint(label: "top bolt", x: 0, y: 0, z: 0, color: "red", partID: "part:0", partName: "Flange")
        ]
        XCTAssertEqual(PairedDotAlignment.existingLabels(in: pins), ["top bolt"])
        XCTAssertEqual(PairedDotAlignment.suggestedLabels(in: pins), ["top bolt", "A", "B", "C"])
    }

    // MARK: - 2. Paired-Dot 1-Pair, 2-Pair, and 3+-Pair Kabsch / Umeyama Alignment Solver

    func testOnePairExactTranslation() {
        let src = [SIMD3<Double>(12, -4, 30)]
        let dst = [SIMD3<Double>(100, 25, -10)]
        let result = PairedDotAlignment.solve(source: src, target: dst, matchScale: true)
        XCTAssertNotNil(result)
        XCTAssertEqual(result!.pairCount, 1)
        XCTAssertEqual(result!.determinant, 1.0, accuracy: 1e-9)
        XCTAssertLessThan(result!.rmsErrorMm, 1e-9)
        let mapped = result!.matrix.apply(src[0])
        XCTAssertEqual(simd_length(mapped - dst[0]), 0, accuracy: 1e-9)
    }

    func testTwoPairAxisAlignmentRigidAndScaledAndAntiParallel() {
        // Scaled 2x + 90 deg rotation + translation
        let src = [SIMD3<Double>(0, 0, 0), SIMD3<Double>(10, 0, 0)]
        let dst = [SIMD3<Double>(5, 5, 5), SIMD3<Double>(5, 25, 5)]

        let scaled = PairedDotAlignment.solve(source: src, target: dst, matchScale: true)!
        XCTAssertEqual(scaled.scale, 2.0, accuracy: 1e-9)
        XCTAssertEqual(scaled.determinant, 1.0, accuracy: 1e-9)
        XCTAssertLessThan(scaled.rmsErrorMm, 1e-9)

        // Rigid (no scale) centers midpoint and aligns axis
        let rigid = PairedDotAlignment.solve(source: src, target: dst, matchScale: false)!
        XCTAssertEqual(rigid.scale, 1.0, accuracy: 1e-9)
        XCTAssertEqual(rigid.determinant, 1.0, accuracy: 1e-9)
        let mappedVec = rigid.matrix.apply(src[1]) - rigid.matrix.apply(src[0])
        XCTAssertEqual(simd_dot(simd_normalize(mappedVec), SIMD3(0, 1, 0)), 1.0, accuracy: 1e-9)

        // Anti-parallel 180-degree flip still yields det == +1 and exact fit
        let flipDst = [SIMD3<Double>(10, 0, 0), SIMD3<Double>(0, 0, 0)]
        let flipped = PairedDotAlignment.solve(source: src, target: flipDst, matchScale: false)!
        XCTAssertEqual(flipped.determinant, 1.0, accuracy: 1e-9)
        XCTAssertLessThan(flipped.rmsErrorMm, 1e-9)
    }

    func testThreePlusPairKabschRigidAndUmeyamaScaled() {
        let src: [SIMD3<Double>] = [
            SIMD3(10, 20, 30),
            SIMD3(60, 20, 30),
            SIMD3(10, 80, 30),
            SIMD3(25, 40, 95)
        ]
        let trueRot = Affine4.rotation(rx: 37, ry: -52, rz: 118)
        let trueTrans = Affine4.translation(-45, 130, 18)

        // Rigid test
        let trueRigid = trueTrans * trueRot
        let dstRigid = src.map { trueRigid.apply($0) }
        let solvedRigid = PairedDotAlignment.solve(source: src, target: dstRigid, matchScale: false)!
        XCTAssertEqual(solvedRigid.determinant, 1.0, accuracy: 1e-9)
        XCTAssertEqual(solvedRigid.scale, 1.0, accuracy: 1e-9)
        XCTAssertLessThan(solvedRigid.rmsErrorMm, 1e-6)
        XCTAssertLessThan(solvedRigid.maxErrorMm, 1e-6)

        // Similarity (scaled 1.75x) test
        let trueSim = trueTrans * trueRot * Affine4.scale(1.75)
        let dstSim = src.map { trueSim.apply($0) }
        let solvedSim = PairedDotAlignment.solve(source: src, target: dstSim, matchScale: true)!
        XCTAssertEqual(solvedSim.determinant, 1.0, accuracy: 1e-9)
        XCTAssertEqual(solvedSim.scale, 1.75, accuracy: 1e-6)
        XCTAssertLessThan(solvedSim.rmsErrorMm, 1e-6)
    }

    func testCoplanarThreeBoltHolesFlangeAlignment() {
        // 3 coplanar bolt holes on Z=0 flange, rotated 90 deg around Y (like an upright bellhousing rotated onto a horizontal shaft!)
        let src: [SIMD3<Double>] = [
            SIMD3(50, 0, 0),
            SIMD3(-25, 43.30127, 0),
            SIMD3(-25, -43.30127, 0)
        ]
        let trueTransform = Affine4.translation(200, -10, 150) * Affine4.rotation(rx: 15, ry: 90, rz: 30) * Affine4.scale(120.0)
        let dst = src.map { trueTransform.apply($0) }

        let solved = PairedDotAlignment.solve(source: src, target: dst, matchScale: true)!
        XCTAssertEqual(solved.determinant, 1.0, accuracy: 1e-9)
        XCTAssertEqual(solved.scale, 120.0, accuracy: 1e-4)
        XCTAssertLessThan(solved.rmsErrorMm, 1e-4)
    }

    func testKabschReflectionGuardNeverMirrors() {
        // Reflected (left-handed) target tetrahedron: det(R) MUST remain +1
        let src: [SIMD3<Double>] = [
            SIMD3(0, 0, 0),
            SIMD3(10, 0, 0),
            SIMD3(0, 10, 0),
            SIMD3(0, 0, 10)
        ]
        let mirrored: [SIMD3<Double>] = [
            SIMD3(0, 0, 0),
            SIMD3(-10, 0, 0),
            SIMD3(0, 10, 0),
            SIMD3(0, 0, 10)
        ]
        let solved = PairedDotAlignment.solve(source: src, target: mirrored, matchScale: false)!
        XCTAssertEqual(solved.determinant, 1.0, accuracy: 1e-9)
    }

    func testApplyPairedAlignmentThroughPartTransformCode() {
        let scad = """
        cube([40, 40, 40]);
        translate([100, 0, 0]) cylinder(h=30, r=15);
        """
        let src = [SIMD3<Double>(100, 0, 0), SIMD3<Double>(100, 0, 30), SIMD3<Double>(115, 0, 0)]
        let trueDelta = Affine4.translation(-60, 20, 10) * Affine4.rotation(rx: 0, ry: 90, rz: 0)
        let dst = src.map { trueDelta.apply($0) }
        let solved = PairedDotAlignment.solve(source: src, target: dst, matchScale: false)!
        XCTAssertLessThan(solved.rmsErrorMm, 1e-6)

        let updated = PartTransformCode.applying(delta: solved.matrix, toPartAt: 1, key: "part1", source: scad)
        XCTAssertNotNil(updated)
        XCTAssertTrue(updated!.contains("multmatrix("))
        XCTAssertTrue(updated!.contains("cube([40, 40, 40]);"))
    }

    // MARK: - 3. Grab-to-Drag Laser Dot & Grab-to-Transform Selected Part Math

    func testPinDragAxisLocks() {
        let origin = SIMD3<Double>(10, 20, 30)
        let delta = SIMD3<Double>(5, -8, 12)
        XCTAssertEqual(ViewportDragMath.pinDragPosition(origin: origin, rawDelta: delta, axisLock: .free), SIMD3(15, 12, 42))
        XCTAssertEqual(ViewportDragMath.pinDragPosition(origin: origin, rawDelta: delta, axisLock: .x), SIMD3(15, 20, 30))
        XCTAssertEqual(ViewportDragMath.pinDragPosition(origin: origin, rawDelta: delta, axisLock: .y), SIMD3(10, 12, 30))
        XCTAssertEqual(ViewportDragMath.pinDragPosition(origin: origin, rawDelta: delta, axisLock: .z), SIMD3(10, 20, 42))
    }

    func testPartGrabRotateSlideResizeAndBackgroundOrbitPassThrough() {
        let base = PartTransformOverride()

        // Rotate on Y
        let rotY = ViewportDragMath.applyPartGrab(base: base, mode: .rotate, axis: .y, screenDeltaX: 60, screenDeltaY: 0)
        XCTAssertEqual(rotY.ry, 30.0, accuracy: 1e-9)
        XCTAssertEqual(rotY.rx, 0.0, accuracy: 1e-9)

        // Rotate Free (2-axis trackball)
        let rotFree = ViewportDragMath.applyPartGrab(base: base, mode: .rotate, axis: .free, screenDeltaX: 40, screenDeltaY: -20)
        XCTAssertEqual(rotFree.rz, 20.0, accuracy: 1e-9)
        XCTAssertEqual(rotFree.rx, 10.0, accuracy: 1e-9)

        // Slide X locked
        let slideX = ViewportDragMath.applyPartGrab(base: base, mode: .slide, axis: .x, screenDeltaX: 0, screenDeltaY: 0, worldDelta: SIMD3(14, 9, -3))
        XCTAssertEqual(slideX.dx, 14.0, accuracy: 1e-9)
        XCTAssertEqual(slideX.dy, 0.0, accuracy: 1e-9)
        XCTAssertEqual(slideX.dz, 0.0, accuracy: 1e-9)

        // Resize grow
        let resized = ViewportDragMath.applyPartGrab(base: base, mode: .resize, axis: .z, screenDeltaX: 100, screenDeltaY: 0)
        XCTAssertGreaterThan(resized.scale, 1.5)

        // Pass-through checks: background click or non-selected part NEVER hijacks camera orbit!
        XCTAssertTrue(ViewportDragMath.shouldGrabSelectedPart(selectedPartID: "part:1", hitPartID: "part:1", isPinModeActive: false, isOverlayMoveMode: false))
        XCTAssertFalse(ViewportDragMath.shouldGrabSelectedPart(selectedPartID: "part:1", hitPartID: nil, isPinModeActive: false, isOverlayMoveMode: false))
        XCTAssertFalse(ViewportDragMath.shouldGrabSelectedPart(selectedPartID: "part:1", hitPartID: "part:0", isPinModeActive: false, isOverlayMoveMode: false))
        XCTAssertFalse(ViewportDragMath.shouldGrabSelectedPart(selectedPartID: "part:1", hitPartID: "part:1", isPinModeActive: true, isOverlayMoveMode: false))
        XCTAssertFalse(ViewportDragMath.shouldGrabSelectedPart(selectedPartID: "part:1", hitPartID: "part:1", isPinModeActive: false, isOverlayMoveMode: true))
    }

    // MARK: - 4. Right-Click Staging & Fine-Tune Modal State

    @MainActor
    func testRightClickStagingFineTuneNamingAndExistingPinEdit() async {
        let store = CADStore()
        // Place a first dot "A" on Transmission
        store.beginRightClickPin(
            openSCAD: SIMD3(10, 20, 30),
            normal: SIMD3(0, 0, 1),
            partID: "part:0",
            partName: "Transmission"
        )
        XCTAssertTrue(store.showPinFineTuneModal)
        XCTAssertNil(store.editingPinID)
        XCTAssertEqual(store.pendingPin?.label, "A")
        XCTAssertEqual(store.pendingPin?.partID, "part:0")
        XCTAssertEqual(store.pendingPin?.partName, "Transmission")

        // Fine-tune nudge +0.5 mm on X, -1.0 mm on Z
        store.nudgeActiveModalPin(dx: 0.5, dy: 0, dz: -1.0)
        XCTAssertEqual(store.pendingPin?.x ?? 0, 10.5, accuracy: 1e-9)
        XCTAssertEqual(store.pendingPin?.z ?? 0, 29.0, accuracy: 1e-9)

        // Rename to "top bolt" and color blue, then save
        store.updateActivePinLabel("top bolt")
        store.updateActivePinColor("blue")
        await store.savePinModal()

        XCTAssertFalse(store.showPinFineTuneModal)
        XCTAssertEqual(store.pins.count, 1)
        XCTAssertEqual(store.pins[0].label, "top bolt")
        XCTAssertEqual(store.pins[0].color, "blue")
        XCTAssertEqual(store.pins[0].partID, "part:0")

        // Right-click on Bellhousing -> smart default suggests unmatched existing label "top bolt" AND matches its color "blue"!
        store.beginRightClickPin(
            openSCAD: SIMD3(100, 20, 30),
            normal: SIMD3(0, 0, 1),
            partID: "part:1",
            partName: "Bellhousing"
        )
        XCTAssertEqual(store.pendingPin?.label, "top bolt")
        XCTAssertEqual(store.pendingPin?.color, "blue")
        await store.savePinModal()

        XCTAssertEqual(store.pins.count, 2)
        XCTAssertEqual(store.pairedAlignmentCandidates.count, 1)
        XCTAssertEqual(store.pairedAlignmentCandidates[0].pairs.count, 1)

        // Right-click an existing dot -> edits & moves & deletes cleanly
        let secondID = store.pins[1].id
        store.beginEditingExistingPin(id: secondID)
        XCTAssertTrue(store.showPinFineTuneModal)
        XCTAssertEqual(store.editingPinID, secondID)
        store.movePlacedPin(id: secondID, openSCAD: SIMD3(105, 22, 31), floating: true)
        XCTAssertEqual(store.pins[1].x, 105, accuracy: 1e-9)
        store.deleteEditingPin()
        XCTAssertEqual(store.pins.count, 1)
        XCTAssertFalse(store.showPinFineTuneModal)
    }

    // MARK: - 5. Cross-Tab Laser Dot Label Discovery

    @MainActor
    func testCrossTabPinLabelDiscoveryIncludesOtherTabsAndMatchesColor() {
        let store = CADStore()
        var tab1 = ProjectTab(name: "Transmission", slug: "transmission", scadCode: "cube(10);")
        tab1.pins = [
            PinPoint(label: "10-tooth spline tip", x: 346.4, y: -4.6, z: 156.1, color: "cyan"),
            PinPoint(label: "top bolt", x: 100, y: 40, z: 150, color: "yellow")
        ]
        let tab2 = ProjectTab(name: "Bellhousing", slug: "bellhousing", scadCode: "cylinder(h=10, r=5);")
        store.tabs = [tab1, tab2]
        store.activeTabID = tab2.id
        store.pins = [
            PinPoint(label: "rim hole", x: 12, y: 0, z: 0, color: "green", partID: "model", partName: "Bellhousing")
        ]

        let all = store.allTabPinLabels
        let otherTabs = all.filter { !$0.isCurrentTab }
        let thisTab = all.filter { $0.isCurrentTab }
        XCTAssertEqual(otherTabs.map(\.label), ["10-tooth spline tip", "top bolt"])
        XCTAssertEqual(otherTabs.map(\.tabName), ["Transmission", "Transmission"])
        XCTAssertEqual(thisTab.map(\.label), ["rim hole"])
        XCTAssertTrue(store.existingPinLabels.contains("10-tooth spline tip"))
        XCTAssertTrue(store.existingPinLabels.contains("top bolt"))

        // Staging a right-click dot on Bellhousing and picking "10-tooth spline tip" adopts its cyan color!
        store.beginRightClickPin(openSCAD: SIMD3(0, 0, 5), normal: SIMD3(0, 0, 1), partID: "model", partName: "Bellhousing")
        store.updateActivePinLabel("10-tooth spline tip", adoptExistingColor: true)
        XCTAssertEqual(store.pendingPin?.label, "10-tooth spline tip")
        XCTAssertEqual(store.pendingPin?.color, "cyan")
    }
}
