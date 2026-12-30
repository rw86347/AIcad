import XCTest
import Foundation
import simd
@testable import AIcad

final class OpposingMeshAndProcessTests: XCTestCase {
    /// Plate 80 mm dia, 8 mm thick, four Ø5.5 clearance holes at (±22, ±22) plus a Ø30 center bore.
    static func plateSCAD(blind: Bool = false, counterbore: Bool = false) -> String {
        let holeCut = blind
            ? "translate([p[0], p[1], t * 0.4]) cylinder(d = 5.5, h = t);"
            : "translate([p[0], p[1], -1]) cylinder(d = 5.5, h = t + 2);"
        let cb = counterbore ? "for (p = pts) translate([p[0], p[1], t - 3]) cylinder(d = 9.5, h = 4);" : ""
        return """
        $fn = 64;
        t = 8;
        pts = [[-22, -22], [22, -22], [22, 22], [-22, 22]];
        difference() {
            cylinder(d = 80, h = t);
            translate([0, 0, -1]) cylinder(d = 30, h = t + 2);
            for (p = pts) { \(holeCut) }
            \(cb)
        }
        """
    }

    /// Bottom part: flange with a central boss through the bore and four Ø5.5 holes.
    static let bottomSCAD = """
    $fn = 64;
    pts = [[-22, -22], [22, -22], [22, 22], [-22, 22]];
    difference() {
        union() {
            translate([0, 0, -6]) cylinder(d = 76, h = 6);
            cylinder(d = 28, h = 6);
        }
        translate([0, 0, -7]) cylinder(d = 12, h = 20);
        for (p = pts) translate([p[0], p[1], -7]) cylinder(d = 5.5, h = 9);
    }
    """

    /// Top part: flange with four holes; optional rib that reaches over the plate hole at (22, 22).
    static func topSCAD(rib: Bool) -> String {
        let ribBlock = rib ? "translate([22 - 9, 22 - 2, 0]) cube([8.0, 4, 3]);" : ""
        return """
        $fn = 64;
        pts = [[-22, -22], [22, -22], [22, 22], [-22, 22]];
        union() {
        \(ribBlock)
        difference() {
            union() {
                cylinder(d = 76, h = 6);
            }
            translate([0, 0, -1]) cylinder(d = 31, h = 8);
            for (p = pts) translate([p[0], p[1], -1]) cylinder(d = 5.5, h = 8);
        }
        }
        """
    }

    func runCase(blind: Bool = false, counterbore: Bool = false, rib: Bool, process: ManufacturingProcess = .auto) async throws -> FitTestReport {
        let plate = try await FitTestSuiteTests.compileSCAD(Self.plateSCAD(blind: blind, counterbore: counterbore))
        let bottom = try await FitTestSuiteTests.compileSCAD(Self.bottomSCAD)
        let top = try await FitTestSuiteTests.compileSCAD(Self.topSCAD(rib: rib))
        return CADFitTestRunner.run(
            plate: FitTestPartInput(name: "Adapter Plate", mesh: plate),
            partA: FitTestPartInput(name: "Bottom", mesh: bottom),
            partB: FitTestPartInput(name: "Top", mesh: top, placement: MeshPlacement(translate: SIMD3(0, 0, 8))),
            process: process
        )
    }

    func testOpposingRibClippingBoltHoleFailsAndClearPasses() async throws {
        let clear = try await runCase(rib: false)
        let clearOpenings = clear.assertions.filter { $0.id.hasPrefix("opposing_mesh_opening_") }
        XCTAssertFalse(clearOpenings.isEmpty, clear.contextText())
        XCTAssertTrue(clearOpenings.allSatisfy { $0.status == .pass }, clear.contextText())

        let clipped = try await runCase(rib: true)
        let clippedOpenings = clipped.assertions.filter { $0.id.hasPrefix("opposing_mesh_opening_") && $0.status == .fail }
        XCTAssertFalse(clippedOpenings.isEmpty, clipped.contextText())
        XCTAssertFalse(clipped.overallPass, clipped.contextText())
    }

    func testWireEDMGateRejectsBlindAndCounterboredHoles() async throws {
        let blind = try await runCase(blind: true, rib: false, process: .wireEDM)
        let blindGate = blind.assertions.first { $0.id == "manufacturing_process_gate" }
        XCTAssertEqual(blindGate?.status, .fail, blind.contextText())
        XCTAssertTrue(blindGate?.remediation?.contains("Wire-EDM requires 100% straight-through cuts") == true)
        XCTAssertFalse(blind.overallPass)

        let blindCNC = try await runCase(blind: true, rib: false, process: .cnc)
        XCTAssertEqual(blindCNC.assertions.first { $0.id == "manufacturing_process_gate" }?.status, .pass, blindCNC.contextText())

        let cb = try await runCase(counterbore: true, rib: false, process: .wireEDM)
        XCTAssertEqual(cb.assertions.first { $0.id == "manufacturing_process_gate" }?.status, .fail, cb.contextText())

        let through = try await runCase(rib: false, process: .wireEDM)
        XCTAssertEqual(through.assertions.first { $0.id == "manufacturing_process_gate" }?.status, .pass, through.contextText())

        XCTAssertEqual(ManufacturingProcess.resolve(.auto, context: "please make a wire-EDM plate"), .wireEDM)
        XCTAssertEqual(ManufacturingProcess.parse("wire-EDM"), .wireEDM)
    }

    func testCameraInspectActionParses() {
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let reply = "Inspecting.\n\(tick)aicad-action\n{\"action\":\"camera_inspect\",\"views\":[\"top\",\"bottom\",\"seam_closeup\",\"iso\"]}\n\(tick)"
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0].action, "camera_inspect")
        XCTAssertEqual(actions[0].views, ["top", "bottom", "seam_closeup", "iso"])

        let single = "\(tick)aicad-action\n{\"action\":\"camera_inspect\",\"view\":\"top\",\"zoom\":2}\n\(tick)"
        let a2 = AIcadActionParser.parse(from: single)
        XCTAssertEqual(a2.first?.view, "top")
        XCTAssertEqual(a2.first?.zoom, 2)

        let fit = "\(tick)aicad-action\n{\"action\":\"run_fit_test\",\"process\":\"wire_edm\"}\n\(tick)"
        XCTAssertEqual(AIcadActionParser.parse(from: fit).first?.process, "wire_edm")

        let views = ViewportSnapshot.parseViews(["view": "bottom", "zoom": 1.5])
        XCTAssertEqual(views.count, 1)
        XCTAssertEqual(views[0].name, "bottom")
        XCTAssertEqual(ViewportSnapshot.parseViews([:]).count, 4)
    }
}
