import XCTest
import simd
@testable import AIcad

final class HoleVerificationTests: XCTestCase {

    private func renderSCAD(_ scad: String) async throws -> STLMesh {
        try await FitTestSuiteTests.compileSCAD(scad)
    }

    private func partInput(name: String, scad: String, transform: simd_double4x4 = matrix_identity_double4x4) async throws -> FitTestPartInput {
        let mesh = try await renderSCAD(scad)
        return FitTestPartInput(name: name, mesh: mesh, transform: transform, localFeatures: nil)
    }

    func testDaylightPassesAlignedAndFailsShiftedBlindAndClipped() async throws {
        let partASCAD = """
        $fn = 48;
        difference() {
            translate([0, 0, -6]) cylinder(d = 60, h = 6);
            translate([0, 0, -7]) cylinder(d = 30, h = 8);
            for (a = [0, 90, 180, 270])
                rotate([0, 0, a]) translate([22, 0, -7]) cylinder(d = 5.3, h = 8);
        }
        """
        let partBSCAD = """
        $fn = 48;
        difference() {
            translate([0, 0, 10]) cylinder(d = 60, h = 6);
            translate([0, 0, 9]) cylinder(d = 30, h = 8);
            for (a = [45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, 9]) cylinder(d = 5.3, h = 8);
        }
        """
        let alignedPlateSCAD = """
        $fn = 48;
        difference() {
            cylinder(d = 64, h = 10);
            translate([0, 0, -1]) cylinder(d = 30, h = 12);
            for (a = [0, 90, 180, 270, 45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, -1]) cylinder(d = 5.3, h = 12);
        }
        """
        // Shifted hole on a=0 by 2.0 mm in X -> light rays must fail on that hole.
        let shiftedPlateSCAD = """
        $fn = 48;
        difference() {
            cylinder(d = 64, h = 10);
            translate([0, 0, -1]) cylinder(d = 30, h = 12);
            translate([24, 0, -1]) cylinder(d = 5.3, h = 12);
            for (a = [90, 180, 270, 45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, -1]) cylinder(d = 5.3, h = 12);
        }
        """
        // Blind pocket on a=0 (stops at z=6 instead of going through to z=10).
        let blindPlateSCAD = """
        $fn = 48;
        difference() {
            cylinder(d = 64, h = 10);
            translate([0, 0, -1]) cylinder(d = 30, h = 12);
            translate([22, 0, -1]) cylinder(d = 5.3, h = 7);
            for (a = [90, 180, 270, 45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, -1]) cylinder(d = 5.3, h = 12);
        }
        """
        // Through-bolt plate where Part B has a solid rib covering a=0's far exit.
        let partBWithRibSCAD = """
        $fn = 48;
        union() {
            difference() {
                translate([0, 0, 10]) cylinder(d = 60, h = 6);
                translate([0, 0, 9]) cylinder(d = 30, h = 8);
                for (a = [45, 135, 225, 315])
                    rotate([0, 0, a]) translate([22, 0, 9]) cylinder(d = 5.3, h = 8);
            }
            // Overhanging rib blocking the exit at (22, 0, 10.5)
            translate([20, -3, 10.2]) cube([5, 6, 3]);
        }
        """

        let partA = try await partInput(name: "PartA", scad: partASCAD)
        let partB = try await partInput(name: "PartB", scad: partBSCAD)
        let alignedPlate = try await partInput(name: "Plate", scad: alignedPlateSCAD)
        let shiftedPlate = try await partInput(name: "Plate", scad: shiftedPlateSCAD)
        let blindPlate = try await partInput(name: "Plate", scad: blindPlateSCAD)
        let partBRib = try await partInput(name: "PartB", scad: partBWithRibSCAD)

        // 1. Aligned through-holes -> 100% pass (note PartB is solid at a=0 so make PartB also open or use tapped plate;
        // here PartB is solid at (22,0), so test a tapped plate for clean pass!)
        let alignedTappedPlateSCAD = """
        $fn = 48;
        difference() {
            cylinder(d = 64, h = 10);
            translate([0, 0, -1]) cylinder(d = 30, h = 12);
            for (a = [0, 90, 180, 270, 45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, -1]) cylinder(d = 4.2, h = 12);
        }
        """
        let alignedTapped = try await partInput(name: "Plate", scad: alignedTappedPlateSCAD)
        let ctxPass = HoleVerificationEngine.detectHoles(plate: alignedTapped, partA: partA, partB: partB)
        XCTAssertEqual(ctxPass.holes.count, 8)
        let repPass = HoleVerificationEngine.verify(context: ctxPass, process: .wireEDM)
        XCTAssertTrue(repPass.overallPass, "Expected all 8 aligned tapped holes to pass: \(repPass.summaryLine)")
        XCTAssertTrue(repPass.results.allSatisfy { $0.daylight.plateThroughPercent == 100.0 && $0.bolt.passed })

        // 2. Shifted hole -> must fail daylight
        let ctxShift = HoleVerificationEngine.detectHoles(plate: shiftedPlate, partA: partA, partB: partB)
        let repShift = HoleVerificationEngine.verify(context: ctxShift, process: .wireEDM)
        XCTAssertFalse(repShift.overallPass)
        XCTAssertTrue(repShift.results.contains { !$0.daylight.passed && $0.daylight.plateThroughPercent < 100.0 })

        // 3. Blind hole -> must fail daylight (plate blocks through-rays)
        let ctxBlind = HoleVerificationEngine.detectHoles(plate: blindPlate, partA: partA, partB: partB)
        let repBlind = HoleVerificationEngine.verify(context: ctxBlind, process: .wireEDM)
        XCTAssertFalse(repBlind.overallPass)
        XCTAssertTrue(repBlind.results.contains { !$0.daylight.passed && $0.daylight.blockedBy == "Plate" })

        // 4. Through-bolt exit blocked by opposing rib -> must fail daylight & bolt
        let ctxRib = HoleVerificationEngine.detectHoles(plate: alignedPlate, partA: partA, partB: partBRib)
        let repRib = HoleVerificationEngine.verify(context: ctxRib, process: .wireEDM)
        XCTAssertFalse(repRib.overallPass)
        XCTAssertTrue(repRib.results.contains { !$0.daylight.passed && $0.daylight.blockedBy == "PartB" })
    }

    func testBoltInsertionFailsWhenOverhangingRibBlocksSlideInPath() async throws {
        // Part A has a shelf/rib 8 mm behind the mounting ear directly over hole (22, 0),
        // blocking the bolt head from sliding in along the insertion axis!
        let partABlockedSCAD = """
        $fn = 48;
        union() {
            difference() {
                translate([0, 0, -6]) cylinder(d = 60, h = 6);
                translate([0, 0, -7]) cylinder(d = 30, h = 8);
                for (a = [0, 90, 180, 270])
                    rotate([0, 0, a]) translate([22, 0, -7]) cylinder(d = 5.3, h = 8);
            }
            // Blocking overhang at z = -15..-12 directly behind hole (22, 0)
            translate([17, -6, -15]) cube([10, 12, 3]);
        }
        """
        let partBSCAD = """
        $fn = 48;
        difference() {
            translate([0, 0, 10]) cylinder(d = 60, h = 6);
            translate([0, 0, 9]) cylinder(d = 30, h = 8);
            for (a = [45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, 9]) cylinder(d = 5.3, h = 8);
        }
        """
        let plateSCAD = """
        $fn = 48;
        difference() {
            cylinder(d = 64, h = 10);
            translate([0, 0, -1]) cylinder(d = 30, h = 12);
            for (a = [0, 90, 180, 270, 45, 135, 225, 315])
                rotate([0, 0, a]) translate([22, 0, -1]) cylinder(d = 4.2, h = 12);
        }
        """
        let partA = try await partInput(name: "PartA", scad: partABlockedSCAD)
        let partB = try await partInput(name: "PartB", scad: partBSCAD)
        let plate = try await partInput(name: "Plate", scad: plateSCAD)

        let ctx = HoleVerificationEngine.detectHoles(plate: plate, partA: partA, partB: partB)
        let rep = HoleVerificationEngine.verify(context: ctx, process: .wireEDM)
        let blockedBolt = rep.results.first { abs($0.hole.center2D.x - 22.0) < 1.0 && abs($0.hole.center2D.y) < 1.0 }
        XCTAssertNotNil(blockedBolt)
        XCTAssertFalse(blockedBolt!.bolt.passed, "Expected bolt insertion to fail due to overhanging rib")
        XCTAssertEqual(blockedBolt!.bolt.blockedBy, "PartA")
        XCTAssertNotNil(blockedBolt!.bolt.collisionPoint)
    }

    func testHoleWizardStateMachineAndActionParsing() {
        let frame = CADFitTestRunner.PlateFrame(
            axis: SIMD3(0, 0, 1), u: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0), wMin: 0, wMax: 10
        )
        let spec = FastenerSpec.match(holeDiameterMm: 5.3)
        let holes = (1...3).map { i in
            DetectedHole(
                index: i, partName: "Main", opposingPartName: "Trans", partSide: -1,
                center2D: SIMD2(Double(i) * 10, 0), center3D: SIMD3(Double(i) * 10, 0, 0),
                entryFaceW: 0, farFaceW: 10, plateThicknessMm: 10,
                insertionAxis: SIMD3(0, 0, 1), partHoleDiameterMm: 5.3,
                plateHoleDiameterMm: 4.2, fastener: spec, isTappedInPlate: true,
                label: "Main #\(i) · M5"
            )
        }
        let emptyBVH = MeshContactAnalyzer.BVH([])
        let ctx = HoleDetectionContext(
            plateName: "Plate", partAName: "Main", partBName: "Trans",
            frame: frame, plateTris: [], aTris: [], bTris: [],
            plateBVH: emptyBVH, aBVH: emptyBVH, bBVH: emptyBVH,
            sideA: -1, sideB: 1, holes: holes
        )

        var wiz = HoleWizardState(context: ctx)
        XCTAssertEqual(wiz.currentHole?.index, 1)
        _ = wiz.record(important: true)
        XCTAssertEqual(wiz.currentHole?.index, 2)
        _ = wiz.record(important: false)
        XCTAssertEqual(wiz.currentHole?.index, 3)
        wiz.markAllRemainingImportant()
        XCTAssertTrue(wiz.isComplete)
        XCTAssertEqual(wiz.confirmedHoles.map(\.index), [1, 3])

        // Parse verify_holes action
        let block = """
        ```aicad-action
        {"action":"verify_holes","holeIndices":[1,2,3],"process":"wire_edm"}
        ```
        """
        let parsed = AIcadActionParser.parse(from: block)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].action, "verify_holes")
        XCTAssertEqual(parsed[0].holeIndices, [1, 2, 3])
        XCTAssertEqual(parsed[0].process, "wire_edm")
    }
}

