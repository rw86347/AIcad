import XCTest
import simd
@testable import AIcad

final class DrillHoleTests: XCTestCase {
    let cube = """
    $fn = 64;
    use <lib.scad>;
    cube([40, 40, 10]);
    """

    func boxPoints(min: SIMD3<Double>, max: SIMD3<Double>) -> [SIMD3<Double>] {
        var pts: [SIMD3<Double>] = []
        for x in [min.x, max.x] { for y in [min.y, max.y] { for z in [min.z, max.z] { pts.append(SIMD3(x, y, z)) } } }
        return pts
    }

    // MARK: Modal modes

    @MainActor
    func testRightClickDefaultsToPinModeAndSwitchesToDrill() {
        let store = CADStore()
        store.beginRightClickPin(openSCAD: SIMD3(5, 6, 7), normal: SIMD3(0, 0, 1), partID: "model", partName: "Cube")
        XCTAssertTrue(store.showPinFineTuneModal)
        XCTAssertEqual(store.rightClickMode, .pin)
        XCTAssertFalse(store.isDrillModeActive)
        XCTAssertEqual(store.drillDraft?.diameter, 8.5)
        XCTAssertEqual(store.drillDraft?.through, true)
        XCTAssertEqual(store.drillDraft?.depth, 15.0)
        XCTAssertEqual(store.drillDraft?.axis, .normal)
        XCTAssertEqual(DrillHoleCode.Mode.allCases.map(\.title), ["Set Pin / Laser Dot", "Drill a Hole"])

        store.setRightClickMode(.drill)
        XCTAssertTrue(store.isDrillModeActive)
        XCTAssertNotNil(store.drillPreviewCylinder)
        XCTAssertEqual(store.drillDraft?.point, SIMD3(5, 6, 7))

        // Fine-tuning the center moves the preview.
        store.nudgeDrillCenter(dx: 1)
        XCTAssertEqual(store.pendingPin?.x, 6)
        XCTAssertEqual(store.drillDraft?.point.x, 6)

        store.setRightClickMode(.pin)
        XCTAssertFalse(store.isDrillModeActive)
        XCTAssertNil(store.drillPreviewCylinder)
        XCTAssertNotNil(store.pendingPin, "switching back to pin keeps the staged dot")

        store.closePinFineTuneModal(discardPending: true)
        XCTAssertFalse(store.showPinFineTuneModal)
        XCTAssertNil(store.drillPreviewCylinder)
    }

    @MainActor
    func testEditingExistingDotStaysInPinMode() {
        let store = CADStore()
        let pin = PinPoint(label: "A", x: 1, y: 2, z: 3, color: "red")
        store.pins = [pin]
        store.beginEditingExistingPin(id: pin.id)
        store.setRightClickMode(.drill)
        XCTAssertEqual(store.rightClickMode, .pin, "editing an existing dot never offers Drill a Hole")
        XCTAssertFalse(store.isDrillModeActive)
    }

    func testNearCardinalNormalSnapping() {
        let tilted = SIMD3<Double>(sin(2 * .pi / 180), 0, cos(2 * .pi / 180))
        XCTAssertEqual(DrillHoleCode.snapNormal(tilted), SIMD3(0, 0, 1))
        let tiltedX = SIMD3<Double>(-cos(1.5 * .pi / 180), 0, sin(1.5 * .pi / 180))
        XCTAssertEqual(DrillHoleCode.snapNormal(tiltedX), SIMD3(-1, 0, 0))
        let angled = simd_normalize(SIMD3<Double>(1, 0, 1))
        let s = DrillHoleCode.snapNormal(angled)
        XCTAssertEqual(s.x, angled.x, accuracy: 1e-9)
        XCTAssertEqual(s.z, angled.z, accuracy: 1e-9)
        // Cardinal axis choice points out of the clicked face.
        XCTAssertEqual(DrillHoleCode.outwardDirection(choice: .z, normal: SIMD3(0, 0, -1)), SIMD3(0, 0, -1))
        XCTAssertEqual(DrillHoleCode.outwardDirection(choice: .x, normal: SIMD3(0.9, 0.1, 0)), SIMD3(1, 0, 0))
    }

    // MARK: Through-hole overshoot

    func testThroughHoleExtendsPastBothEndsOnCardinalAxes() {
        let pts = boxPoints(min: SIMD3(0, 0, 0), max: SIMD3(40, 30, 10))
        let cases: [(SIMD3<Double>, SIMD3<Double>, Double, Double)] = [
            (SIMD3(20, 15, 10), SIMD3(0, 0, 1), 0, 10),
            (SIMD3(20, 15, 0), SIMD3(0, 0, -1), -10, 0),
            (SIMD3(0, 15, 5), SIMD3(-1, 0, 0), -40, 0),
            (SIMD3(40, 15, 5), SIMD3(1, 0, 0), 0, 40),
            (SIMD3(20, 0, 5), SIMD3(0, -1, 0), -30, 0),
            (SIMD3(20, 30, 5), SIMD3(0, 1, 0), 0, 30)
        ]
        for (center, normal, lo, hi) in cases {
            let out = DrillHoleCode.outwardDirection(choice: .normal, normal: normal)
            let c = DrillHoleCode.throughCylinder(center: center, outward: out, points: pts, diameter: 10)
            let a = simd_dot(c.start, out)
            let b = simd_dot(c.end, out)
            let cLo = min(a, b), cHi = max(a, b)
            XCTAssertLessThanOrEqual(cLo, lo - 4 + 1e-9, "cutter must pass 4 mm beyond one end for normal \(normal)")
            XCTAssertGreaterThanOrEqual(cHi, hi + 4 - 1e-9, "cutter must pass 4 mm beyond the other end for normal \(normal)")
            // Axis passes through the center.
            let axisPoint = center - c.start
            let along = simd_dot(axisPoint, c.direction)
            XCTAssertLessThan(simd_length(axisPoint - c.direction * along), 1e-9)
            XCTAssertEqual(c.radius, 5)
        }
    }

    func testThroughHoleOvershootOnAngledNormal() {
        let pts = boxPoints(min: SIMD3(-10, -10, -10), max: SIMD3(10, 10, 10))
        let n = simd_normalize(SIMD3<Double>(1, 1, 0.5))
        let c = DrillHoleCode.throughCylinder(center: SIMD3(3, 2, 1), outward: n, points: pts, diameter: 6)
        let range = DrillHoleCode.projectionRange(points: pts, dir: c.direction)!
        let a = simd_dot(c.start, c.direction), b = simd_dot(c.end, c.direction)
        XCTAssertEqual(min(a, b), range.min - 4, accuracy: 1e-9)
        XCTAssertEqual(max(a, b), range.max + 4, accuracy: 1e-9)
        // multmatrix maps +Z to the drill direction and origin to start.
        let m = DrillHoleCode.basis(aligningZTo: c.direction, origin: c.start)
        let z = m.apply(SIMD3(0, 0, 1)) - m.apply(SIMD3(0, 0, 0))
        XCTAssertLessThan(simd_length(z - c.direction), 1e-9)
        XCTAssertLessThan(simd_length(m.apply(.zero) - c.start), 1e-9)
    }

    func testBlindHoleEntryOvershootAndExactDepth() {
        let n = SIMD3<Double>(0, 0, 1)
        let p = SIMD3<Double>(4, 5, 10)
        let c = DrillHoleCode.blindCylinder(center: p, outward: n, diameter: 8.5, depth: 6)
        XCTAssertEqual(c.start.z, 12, accuracy: 1e-9, "starts 2 mm outside the entry face")
        XCTAssertEqual(c.end.z, 4, accuracy: 1e-9, "bottom stops exactly 6 mm below the surface")
        XCTAssertEqual(c.length, 8, accuracy: 1e-9)
        XCTAssertEqual(c.radius, 4.25, accuracy: 1e-9)
        let side = DrillHoleCode.blindCylinder(center: SIMD3(0, 3, 3), outward: SIMD3(-1, 0, 0), diameter: 4, depth: 5)
        XCTAssertEqual(side.start.x, -2, accuracy: 1e-9)
        XCTAssertEqual(side.end.x, 5, accuracy: 1e-9)
    }

    // MARK: Source editing

    func testMultipleHolesStayInOneDifferenceAndKeepHeaders() {
        let c1 = DrillHoleCode.throughCylinder(center: SIMD3(10, 10, 10), outward: SIMD3(0, 0, 1), points: boxPoints(min: .zero, max: SIMD3(40, 40, 10)), diameter: 8.5)
        guard let s1 = DrillHoleCode.drilling(cutter: c1, note: "h1", partIndex: nil, source: cube) else { return XCTFail("first drill failed") }
        let c2 = DrillHoleCode.throughCylinder(center: SIMD3(30, 30, 10), outward: SIMD3(0, 0, 1), points: boxPoints(min: .zero, max: SIMD3(40, 40, 10)), diameter: 6.5)
        guard let s2 = DrillHoleCode.drilling(cutter: c2, note: "h2", partIndex: nil, source: s1) else { return XCTFail("second drill failed") }
        XCTAssertTrue(s2.contains("$fn = 64;"))
        XCTAssertTrue(s2.contains("use <lib.scad>;"))
        XCTAssertEqual(s2.components(separatedBy: "difference()").count - 1, 1, "no nested difference pyramid:\n\(s2)")
        XCTAssertEqual(s2.components(separatedBy: "cylinder(h").count - 1, 2)
        XCTAssertLessThan(s2.range(of: "$fn = 64;")!.lowerBound, s2.range(of: "difference()")!.lowerBound)
        XCTAssertLessThan(s2.range(of: "use <lib.scad>;")!.lowerBound, s2.range(of: "difference()")!.lowerBound)
    }

    func testAssemblyPartDrillsOnlyThatPart() {
        let assembly = """
        $fn = 64;
        use <parts/transmission.scad>;
        use <parts/bellhousing.scad>;
        color("orange") transmission();
        color("silver") translate([100, 0, 0]) bellhousing();
        """
        let c = DrillHoleCode.throughCylinder(center: SIMD3(110, 0, 0), outward: SIMD3(1, 0, 0), points: boxPoints(min: SIMD3(100, -20, -20), max: SIMD3(140, 20, 20)), diameter: 5)
        guard let out = DrillHoleCode.drilling(cutter: c, note: "p", partIndex: 1, source: assembly) else { return XCTFail() }
        XCTAssertTrue(out.contains("color(\"orange\") transmission();"))
        guard let diff = out.range(of: "difference()"), let bell = out.range(of: "bellhousing();") else { return XCTFail(out) }
        XCTAssertLessThan(diff.lowerBound, bell.lowerBound)
        XCTAssertLessThan(out.range(of: "transmission();")!.lowerBound, diff.lowerBound)
    }

    func testTransformedPartGetsCutterInLocalFrame() {
        // Part scaled by 2 and translated by (10, 0, 0): world point (30, 0, 5) is local (10, 0, 2.5).
        let src = """
        $fn = 32;
        // aicad-part-transform:block matrix=2 0 0 10 0 2 0 0 0 0 2 0 0 0 0 1
        multmatrix([[2, 0, 0, 10], [0, 2, 0, 0], [0, 0, 2, 0], [0, 0, 0, 1]]) {
            cube([20, 20, 10]);
        }
        """
        let world = DrillHoleCode.Cylinder(start: SIMD3(30, 10, -4), direction: SIMD3(0, 0, 1), length: 28, radius: 4)
        guard let out = DrillHoleCode.drilling(cutter: world, note: "t", partIndex: nil, source: src) else { return XCTFail() }
                XCTAssertTrue(out.contains("r = 2"), "radius halved by the 2x scale:\n\(out)")
        XCTAssertTrue(out.contains(", 10], [-1, 0, 0, 5], [0, 0, 1, -2]"), "start mapped into local frame:\n\(out)")
        // The difference must sit inside the multmatrix wrapper.
        let mm = out.range(of: "multmatrix([[2")!.lowerBound
        let diff = out.range(of: "difference()")!.lowerBound
        XCTAssertLessThan(mm, diff)
        // Drilling again appends inside the same local difference.
        guard let out2 = DrillHoleCode.drilling(cutter: world, note: "t2", partIndex: nil, source: out) else { return XCTFail() }
        XCTAssertEqual(out2.components(separatedBy: "difference()").count - 1, 1, out2)
    }

    @MainActor
    func testUndoRestoresCodeAfterDrilling() async {
        let store = CADStore()
        store.project.scadCode = cube
        var d = DrillHoleDraft()
        d.point = SIMD3(20, 20, 10)
        d.normal = SIMD3(0, 0, 1)
        d.diameter = 10
        let ok = await store.drillHole(d)
        XCTAssertTrue(ok)
        XCTAssertTrue(store.project.scadCode.contains(DrillHoleCode.marker))
        XCTAssertTrue(store.statusText.contains("Drilled Ø10 mm through-hole"))
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, cube)
    }

    // MARK: Real OpenSCAD render

    private func rayHitsMesh(_ mesh: STLMesh, origin: SIMD3<Double>, dir: SIMD3<Double>) -> Bool {
        for t in mesh.triangles {
            let a = SIMD3<Double>(Double(t.a.x), Double(t.a.y), Double(t.a.z))
            let b = SIMD3<Double>(Double(t.b.x), Double(t.b.y), Double(t.b.z))
            let c = SIMD3<Double>(Double(t.c.x), Double(t.c.y), Double(t.c.z))
            let e1 = b - a, e2 = c - a
            let h = simd_cross(dir, e2)
            let det = simd_dot(e1, h)
            if abs(det) < 1e-12 { continue }
            let inv = 1 / det
            let s = origin - a
            let u = inv * simd_dot(s, h)
            if u < -1e-9 || u > 1 + 1e-9 { continue }
            let q = simd_cross(s, e1)
            let v = inv * simd_dot(dir, q)
            if v < -1e-9 || u + v > 1 + 1e-9 { continue }
            let tt = inv * simd_dot(e2, q)
            if tt > 1e-9 { return true }
        }
        return false
    }

    private func nearestHit(_ mesh: STLMesh, origin: SIMD3<Double>, dir: SIMD3<Double>) -> Double? {
        var best: Double? = nil
        for t in mesh.triangles {
            let a = SIMD3<Double>(Double(t.a.x), Double(t.a.y), Double(t.a.z))
            let b = SIMD3<Double>(Double(t.b.x), Double(t.b.y), Double(t.b.z))
            let c = SIMD3<Double>(Double(t.c.x), Double(t.c.y), Double(t.c.z))
            let e1 = b - a, e2 = c - a
            let h = simd_cross(dir, e2)
            let det = simd_dot(e1, h)
            if abs(det) < 1e-12 { continue }
            let inv = 1 / det
            let s = origin - a
            let u = inv * simd_dot(s, h)
            if u < -1e-9 || u > 1 + 1e-9 { continue }
            let q = simd_cross(s, e1)
            let v = inv * simd_dot(dir, q)
            if v < -1e-9 || u + v > 1 + 1e-9 { continue }
            let tt = inv * simd_dot(e2, q)
            if tt > 1e-9 && (best == nil || tt < best!) { best = tt }
        }
        return best
    }

    func testRealOpenSCADThroughHoleHasClearDaylight() async throws {
        let binary: String? = "/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD"
        let pts = boxPoints(min: .zero, max: SIMD3(40, 40, 10))
        let cutter = DrillHoleCode.throughCylinder(center: SIMD3(20, 20, 10), outward: SIMD3(0, 0, 1), points: pts, diameter: 10)
        guard let drilled = DrillHoleCode.drilling(cutter: cutter, note: "real", partIndex: nil, source: cube) else { return XCTFail() }
        let solid = try await OpenSCADEngine.compile(scad: cube, binary: binary, assetsDirectory: nil)
        let holed = try await OpenSCADEngine.compile(scad: drilled, binary: binary, assetsDirectory: nil)
        XCTAssertTrue(rayHitsMesh(solid.mesh, origin: SIMD3(20, 20, -5), dir: SIMD3(0, 0, 1)), "solid cube blocks the ray")
        XCTAssertFalse(rayHitsMesh(holed.mesh, origin: SIMD3(20, 20, -5), dir: SIMD3(0, 0, 1)), "through-hole must show clear daylight along its center\n\(drilled)")
        // Just outside the hole radius the material is still there.
        XCTAssertTrue(rayHitsMesh(holed.mesh, origin: SIMD3(26, 20, -5), dir: SIMD3(0, 0, 1)))
        XCTAssertGreaterThan(holed.mesh.triangleCount, solid.mesh.triangleCount)

        // Blind hole: 6 mm deep from the top, bottom remains closed.
        let blind = DrillHoleCode.blindCylinder(center: SIMD3(20, 20, 10), outward: SIMD3(0, 0, 1), diameter: 10, depth: 6)
        guard let blindSrc = DrillHoleCode.drilling(cutter: blind, note: "blind", partIndex: nil, source: cube) else { return XCTFail() }
        let blindMesh = try await OpenSCADEngine.compile(scad: blindSrc, binary: binary, assetsDirectory: nil)
        XCTAssertTrue(rayHitsMesh(blindMesh.mesh, origin: SIMD3(20, 20, -5), dir: SIMD3(0, 0, 1)), "blind hole keeps its floor")
        let floorHit = nearestHit(blindMesh.mesh, origin: SIMD3(20, 20, 15), dir: SIMD3(0, 0, -1))
        XCTAssertNotNil(floorHit)
        XCTAssertEqual((floorHit ?? 0) - 5, 6, accuracy: 0.05, "blind hole mouth is open and floor is exactly 6 mm below the top\n\(blindSrc)")
    }
}
