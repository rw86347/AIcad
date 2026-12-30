import XCTest
import Foundation
import simd
@testable import AIcad

final class FitTestSuiteTests: XCTestCase {
    static let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/motor_trans")

    static func loadNormalized(_ name: String, shift: SIMD3<Double>) throws -> STLMesh {
        let mesh = try STLParser.parse(Data(contentsOf: examples.appendingPathComponent(name)))
        var m = mesh
        func s(_ v: STLVector) -> STLVector {
            STLVector(x: v.x + Float(shift.x), y: v.y + Float(shift.y), z: v.z + Float(shift.z))
        }
        m.triangles = mesh.triangles.map { t in
            var u = t; u.a = s(t.a); u.b = s(t.b); u.c = s(t.c); return u
        }
        m.bounds = STLParser.bounds(of: m.triangles)
        return m
    }

    static func compileSCAD(_ scad: String) async throws -> STLMesh {
        let binary = "/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD"
        let res = try await OpenSCADEngine.compile(scad: scad, binary: binary, assetsDirectory: nil)
        return res.mesh
    }

    static func goodAdapterPlateSCAD(
        outerDiameter: Double = 90.0,
        motorHoleDia: Double = 4.2,
        transHoleDia: Double = 2.5,
        motorShiftX: Double = 0.0,
        includeTransHoles: Bool = true
    ) -> String {
        let transBlock = includeTransHoles ? """
            for (p = [[0, 33], [31.3849, 10.1976], [-31.3849, 10.1976], [-19.3969, -26.6976], [19.3969, -26.6976]]) {
                translate([p[0], p[1], -1]) cylinder(d = \(transHoleDia), h = t + 2);
            }
        """ : ""
        return """
        $fn = 64;
        t = 9.525;
        difference() {
            cylinder(d = \(outerDiameter), h = t);
            translate([0, 0, -1]) cylinder(d = 38.4, h = t + 2);
            for (p = [[-23.57, -23.57], [-23.57, 23.57], [23.57, -23.57], [23.57, 23.57]]) {
                translate([p[0] + \(motorShiftX), p[1], -1]) cylinder(d = \(motorHoleDia), h = t + 2);
            }
            \(transBlock)
        }
        """
    }

    static func motorPlacement(dx: Double = 0, dzOffset: Double = 0) -> MeshPlacement {
        MeshPlacement(translate: SIMD3(dx, -28.6, -17.0 + dzOffset), rotateDeg: SIMD3(-90, 0, 0))
    }

    static func transPlacement(clockDeg: Double = 0) -> MeshPlacement {
        MeshPlacement(translate: SIMD3(0, 0, 9.525), rotateDeg: SIMD3(0, 0, clockDeg))
    }

    func testDatumBCenteringGateFailsWhenOffCenterAndPassesAtZero() async throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))
        let plateMesh = try await Self.compileSCAD(Self.goodAdapterPlateSCAD())

        // 1. Off-center by 1.5 mm -> Datum B MUST fail as blocking failure
        let offReport = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: plateMesh),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement(dx: 1.5)),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertFalse(offReport.datumBPass, offReport.contextText())
        XCTAssertTrue(offReport.blockingCenteringFailure)
        XCTAssertFalse(offReport.overallPass)

        // 2. Centered at 0.00 mm, flush flange, tapped M5 (4.2) & M3 (2.5) -> ALL PASS
        let passReport = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: plateMesh),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement(dx: 0)),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertTrue(passReport.datumAPass, passReport.contextText())
        XCTAssertTrue(passReport.datumBPass, passReport.contextText())
        // The previously "good" plate is caught by the new 3D opposing-mesh check: the transmission
        // ears clip Main's M5 hole openings on the far side, and Main's flange covers two transmission holes.
        XCTAssertFalse(passReport.datumCPass, passReport.contextText())
        XCTAssertFalse(passReport.overallPass, passReport.contextText())
        let clipped = passReport.assertions.filter { $0.id.hasPrefix("opposing_mesh_opening_") && $0.status == .fail }
        XCTAssertFalse(clipped.isEmpty, passReport.contextText())
        XCTAssertFalse(passReport.blockingCenteringFailure)
    }

    func testDatumACatchesShaftTipInsteadOfFlange() async throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))
        let plateMesh = try await Self.compileSCAD(Self.goodAdapterPlateSCAD())

        // Shift motor -20.6 mm along Z so the shaft tip touches Z=0 while the flange floats at Z=-20.6
        let report = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: plateMesh),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement(dzOffset: -20.6)),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertFalse(report.datumAPass, report.contextText())
        XCTAssertFalse(report.overallPass)
        let flushA = report.assertions.first { $0.id == "datum_a_flange_flush_a" }
        XCTAssertEqual(flushA?.status, .fail)
    }

    func testVirtualBoltDropCatchesMissingShiftedAndCollidingNut() async throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))

        // 1. Missing transmission holes
        let missingPlate = try await Self.compileSCAD(Self.goodAdapterPlateSCAD(includeTransHoles: false))
        let missingRep = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: missingPlate),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement()),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertFalse(missingRep.datumCPass)
        XCTAssertGreaterThanOrEqual(missingRep.failCount, 5)

        // 2. Motor holes shifted by 0.5 mm
        let shiftedPlate = try await Self.compileSCAD(Self.goodAdapterPlateSCAD(motorShiftX: 0.5))
        let shiftedRep = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: shiftedPlate),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement()),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertFalse(shiftedRep.datumCPass)

        // 3. Clearance M3 through-holes (3.4 mm) -> bottom M3 nuts collide with NEMA-23 motor flange
        let clearancePlate = try await Self.compileSCAD(Self.goodAdapterPlateSCAD(motorHoleDia: 5.5, transHoleDia: 3.4))
        let nutRep = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: clearancePlate),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement()),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        XCTAssertFalse(nutRep.datumCPass, nutRep.contextText())
        XCTAssertTrue(nutRep.assertions.contains { $0.status == .fail && ($0.remediation?.contains("TAPPED") == true || $0.id == "datum_c_hole_web") })
    }

    func testClockingOptimizerFindsCollisionFreeRotation() {
        let rA = 66.666 / 2.0
        let ptsA = [45.0, 135.0, 225.0, 315.0].map { a in
            SIMD2(rA * cos(a * .pi / 180.0), rA * sin(a * .pi / 180.0))
        }
        let rB = 66.0 / 2.0
        let ptsB = [45.0, 117.0, 189.0, 261.0, 333.0].map { a in
            SIMD2(rB * cos(a * .pi / 180.0), rB * sin(a * .pi / 180.0))
        }
        let rec = CADFitTestRunner.optimizeClocking(ptsA: ptsA, ptsB: ptsB, center: SIMD2(0, 0))
        XCTAssertLessThan(rec.currentMinCenterDistMm, 0.5)
        XCTAssertGreaterThan(rec.optimalMinCenterDistMm, 5.1)
        XCTAssertGreaterThan(rec.improvementMm, 4.5)
    }

    func testEdgeDistanceFailVsPass() async throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))

        // 72 mm OD -> holes at R=33.33 mm have only ~2.67 mm edge distance (< 1.5 * 4.2 = 6.3 mm) -> FAIL
        let narrowPlate = try await Self.compileSCAD(Self.goodAdapterPlateSCAD(outerDiameter: 72.0))
        let narrowRep = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: narrowPlate),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement()),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        let edgeFail = narrowRep.assertions.first { $0.id == "datum_c_edge_distance" }
        XCTAssertEqual(edgeFail?.status, .fail, narrowRep.contextText())

        // 90 mm OD -> ~11.67 mm edge distance (>= 6.3 mm) -> PASS
        let widePlate = try await Self.compileSCAD(Self.goodAdapterPlateSCAD(outerDiameter: 90.0))
        let wideRep = CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: widePlate),
            partA: FitTestPartInput(name: "Main", mesh: motor, placement: Self.motorPlacement()),
            partB: FitTestPartInput(name: "Transmission", mesh: trans, placement: Self.transPlacement())
        )
        let edgePass = wideRep.assertions.first { $0.id == "datum_c_edge_distance" }
        XCTAssertEqual(edgePass?.status, .pass, wideRep.contextText())
    }

    func testAssemblySCADParserAndRunFitTestAction() {
        let scad = """
        use <parts/main.scad>;
        use <parts/adapter_plate.scad>;
        use <parts/transmission.scad>;
        plate_t = 3 / 8 * 25.4;
        color("SteelBlue") translate([0, -28.6, -17]) rotate([-90, 0, 0]) main();
        color("Silver") adapter_plate();
        color("Orange") translate([0, 0, plate_t]) rotate([0, 0, 18]) transmission();
        """
        let parts = AssemblySCADParser.parse(scadCode: scad)
        XCTAssertEqual(parts.count, 3)
        let trans = parts.first { $0.slug == "transmission" }
        XCTAssertNotNil(trans)
        XCTAssertEqual(trans!.transform.columns.3.z, 9.525, accuracy: 1e-4)

        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let reply = "Running fit test.\n\(tick)aicad-action\n{\"action\":\"run_fit_test\",\"plate\":\"Adapter Plate\"}\n\(tick)"
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0].action, "run_fit_test")
        XCTAssertEqual(actions[0].plate, "Adapter Plate")
    }
}

