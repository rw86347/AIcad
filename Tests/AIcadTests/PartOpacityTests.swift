import XCTest
@testable import AIcad

@MainActor
final class PartOpacityTests: XCTestCase {
    private let assemblySource = """
    $fn = 64;
    use <parts/main.scad>;
    use <parts/transmission.scad>;
    use <parts/adapter_plate.scad>;
    thickness = 9.525;
    clocking = 0;
    color("SlateBlue") translate([0, -28.60, -17.00]) rotate([-90, 0, 0]) main();
    color("LightGray") adapter_plate();
    color("Orange") translate([0, 0, thickness]) rotate([0, 0, clocking]) transmission();
    """

    func testDiscoversAssemblyPartsWithNames() {
        let parts = AssemblyParts.discover(source: assemblySource, partsDirectory: nil)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts.map(\.key), ["main", "adapter_plate", "transmission"])
        XCTAssertEqual(parts.map(\.name), ["Main", "Adapter Plate", "Transmission"])
        let header = AssemblyParts.headerStatements(source: assemblySource, partsDirectory: nil)
        XCTAssertTrue(header.contains(where: { $0.contains("thickness = 9.525") }))
        XCTAssertTrue(header.contains(where: { $0.hasPrefix("use <parts/main.scad>") }))
    }

    func testDiscoversPartsInsideUnionAndModuleWrapper() {
        let unionSource = """
        union() {
            color("red") cube(10);
            color("blue") translate([20, 0, 0]) sphere(5);
        }
        """
        XCTAssertEqual(AssemblyParts.discover(source: unionSource, partsDirectory: nil).count, 2)

        let wrapped = """
        module assembly() {
            color("red") cube(10);
            translate([0, 0, 10]) cylinder(d = 4, h = 8);
        }
        assembly();
        """
        let parts = AssemblyParts.discover(source: wrapped, partsDirectory: nil)
        XCTAssertEqual(parts.count, 2)
    }

    func testSinglePartIsNotAnAssembly() {
        XCTAssertTrue(AssemblyParts.discover(source: "difference() { cube(10); sphere(3); }", partsDirectory: nil).isEmpty)
        XCTAssertTrue(AssemblyParts.discover(source: "cube(5);", partsDirectory: nil).isEmpty)
    }

    func testOpacityClamping() {
        XCTAssertEqual(PartOpacity.clamp(0.3), 0.3)
        XCTAssertEqual(PartOpacity.clamp(0.0), 0.05)
        XCTAssertEqual(PartOpacity.clamp(-2), 0.05)
        XCTAssertEqual(PartOpacity.clamp(1.5), 1.0)
        XCTAssertEqual(PartOpacity.clamp(.nan), 1.0)
        XCTAssertEqual(PartOpacity.normalizeInput(30), 0.3, accuracy: 1e-9)
        XCTAssertEqual(PartOpacity.normalizeInput(0.25), 0.25)
        XCTAssertEqual(PartOpacity.normalizeInput(1), 1.0)
        XCTAssertEqual(PartOpacity.normalizeInput(2), 0.05)
    }

    private func makeStore() -> CADStore {
        let store = CADStore()
        store.tabs = [
            ProjectTab(name: "Main", slug: "main"),
            ProjectTab(name: "Transmission", slug: "transmission"),
            ProjectTab(name: "Adapter Plate", slug: "adapter_plate"),
            ProjectTab(name: "Assembly", slug: "assembly")
        ]
        store.activeTabID = store.tabs[3].id
        var mesh = STLMesh(triangles: [], bounds: .zero, format: .binary)
        // Three triangles, one per part.
        func tri(_ x: Float) -> STLTriangle {
            STLTriangle(normal: STLVector(x: 0, y: 0, z: 1),
                        a: STLVector(x: x, y: 0, z: 0),
                        b: STLVector(x: x + 1, y: 0, z: 0),
                        c: STLVector(x: x, y: 1, z: 0))
        }
        mesh.triangles = [tri(0), tri(5), tri(10)]
        mesh.triangleParts = [0, 1, 2]
        mesh.partNames = ["Main", "Adapter Plate", "Transmission"]
        mesh.partKeys = ["main", "adapter_plate", "transmission"]
        store.mesh = mesh
        return store
    }

    func testViewportPartsUseTabNames() {
        let store = makeStore()
        let parts = store.viewportParts
        XCTAssertEqual(parts.map(\.name), ["Main", "Adapter Plate", "Transmission"])
        XCTAssertEqual(parts.map(\.id), ["part:0", "part:1", "part:2"])
        XCTAssertTrue(store.hasMultipleViewportParts)
        XCTAssertEqual(store.mesh?.submesh(part: 1).triangles.count, 1)
        XCTAssertEqual(store.mesh?.submesh(part: 1).bounds, store.mesh?.bounds)
    }

    func testPerPartOpacityStateSelectionAndReset() {
        let store = makeStore()
        XCTAssertNil(store.selectedPartID)
        store.selectViewportPart(id: "part:1")
        XCTAssertEqual(store.selectedViewportPart?.name, "Adapter Plate")

        XCTAssertEqual(store.setPartOpacity(id: "part:1", alpha: 0.28), 0.28)
        XCTAssertEqual(store.setPartOpacity(id: "part:2", alpha: 0.01), 0.05)
        XCTAssertEqual(store.partOpacity(for: "part:1"), 0.28)
        XCTAssertEqual(store.partOpacity(for: "part:0"), 1.0)
        XCTAssertEqual(store.partOpacity(for: "part:2"), 0.05)

        // Deselecting keeps chosen alphas.
        store.selectViewportPart(id: nil)
        XCTAssertNil(store.selectedPartID)
        XCTAssertEqual(store.partOpacity(for: "part:1"), 0.28)

        // Unknown part cannot be selected.
        store.selectViewportPart(id: "part:9")
        XCTAssertNil(store.selectedPartID)

        store.resetAllPartOpacities()
        for part in store.viewportParts {
            XCTAssertEqual(store.partOpacity(for: part.id), 1.0)
        }

        store.setPartOpacity(id: "part:0", alpha: 0.4)
        store.selectViewportPart(id: "part:0")
        store.resetPartOpacityForTabChange()
        XCTAssertEqual(store.partOpacity(for: "part:0"), 1.0)
        XCTAssertNil(store.selectedPartID)
    }

    func testPartMatching() {
        let store = makeStore()
        let parts = store.viewportParts
        let keys = store.mesh?.partKeys ?? []
        XCTAssertEqual(PartOpacity.match("Adapter Plate", in: parts, keys: keys)?.id, "part:1")
        XCTAssertEqual(PartOpacity.match("adapter_plate", in: parts, keys: keys)?.id, "part:1")
        XCTAssertEqual(PartOpacity.match("transmission", in: parts, keys: keys)?.id, "part:2")
        XCTAssertEqual(PartOpacity.match("3", in: parts, keys: keys)?.id, "part:2")
        XCTAssertNil(PartOpacity.match("gearbox", in: parts, keys: keys))
    }

    func testTriangleTaggingAssignsParts() {
        func tri(_ x: Float, _ y: Float) -> STLTriangle {
            STLTriangle(normal: STLVector(x: 0, y: 0, z: 1),
                        a: STLVector(x: x, y: y, z: 0),
                        b: STLVector(x: x + 1, y: y, z: 0),
                        c: STLVector(x: x, y: y + 1, z: 0))
        }
        let a = STLMesh(triangles: [tri(0, 0), tri(1, 0)], bounds: .zero, format: .binary)
        let b = STLMesh(triangles: [tri(10, 0)], bounds: .zero, format: .binary)
        var combined = STLMesh(triangles: [tri(10, 0), tri(0, 0), tri(1, 0)], bounds: .zero, format: .binary)
        AssemblyParts.tag(parts: [a, b], combined: &combined)
        XCTAssertEqual(combined.triangleParts, [1, 0, 0])
    }

    func testCompilesAssemblyIntoSeparateParts() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else { throw XCTSkip("OpenSCAD not installed") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-parts-\(UUID().uuidString)", isDirectory: true)
        let partsDir = dir.appendingPathComponent("parts", isDirectory: true)
        try FileManager.default.createDirectory(at: partsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "module main() { cylinder(d = 30, h = 40); }\n".write(to: partsDir.appendingPathComponent("main.scad"), atomically: true, encoding: .utf8)
        try "module adapter_plate() { difference() { cylinder(d = 50, h = 6); translate([0,0,-1]) cylinder(d = 20, h = 8); } }\n".write(to: partsDir.appendingPathComponent("adapter_plate.scad"), atomically: true, encoding: .utf8)
        try "module transmission() { cylinder(d = 44, h = 20); }\n".write(to: partsDir.appendingPathComponent("transmission.scad"), atomically: true, encoding: .utf8)
        let source = """
        $fn = 32;
        use <parts/main.scad>;
        use <parts/adapter_plate.scad>;
        use <parts/transmission.scad>;
        color("SlateBlue") main();
        color("LightGray") translate([0, 0, 40]) adapter_plate();
        color("Orange") translate([0, 0, 46]) transmission();
        """
        let result = try await OpenSCADEngine.compile(scad: source, binary: binary, assetsDirectory: dir.appendingPathComponent("assets"))
        XCTAssertEqual(result.mesh.partNames, ["Main", "Adapter Plate", "Transmission"])
        let tags = try XCTUnwrap(result.mesh.triangleParts)
        XCTAssertEqual(tags.count, result.mesh.triangles.count)
        for i in 0..<3 {
            XCTAssertTrue(tags.contains(i), "part \(i) should own some triangles")
            XCTAssertFalse(result.mesh.submesh(part: i).triangles.isEmpty)
        }
    }

    func testNewMockupTabIsAutoSelected() async throws {
        let store = CADStore()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-mock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        store.project.fileURL = dir.appendingPathComponent("project.scad")
        let origin = store.activeTabID
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let reply = tick + "aicad-action\n" + "{\"action\":\"create_mockup\",\"name\":\"Mockup Fit\",\"scad\":\"cube(3);\",\"select\":false}" + "\n" + tick
        await store.executeTabActions(in: reply, render: false, postMessage: false, originTabID: origin)
        let mock = try XCTUnwrap(store.tabs.first(where: { $0.name == "Mockup Fit" }))
        XCTAssertTrue(mock.isMockup)
        XCTAssertEqual(store.activeTabID, mock.id)
        XCTAssertTrue(store.activeTabIsMockup)
    }
}

extension PartOpacityTests {
    func testIntactPartMeshesKeepClosedTouchFaces() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else { throw XCTSkip("OpenSCAD not installed") }
        // Two boxes stacked face-to-face: the union deletes the shared contact faces.
        let source = """
        color("SteelBlue") cube([20, 20, 10]);
        color("Orange") translate([0, 0, 10]) cube([20, 20, 10]);
        """
        let result = try await OpenSCADEngine.compile(scad: source, binary: binary)
        XCTAssertEqual(result.mesh.partNames.count, 2)
        XCTAssertEqual(result.mesh.partMeshes.count, 2)
        for i in 0..<2 {
            let intact = result.mesh.intactPartMesh(i)
            XCTAssertEqual(intact.triangles.count, 12, "a closed box has 12 triangles")
            XCTAssertEqual(intact.bounds, result.mesh.bounds, "part meshes share the assembly placement")
            XCTAssertGreaterThanOrEqual(intact.triangles.count, result.mesh.submesh(part: i).triangles.count)
        }
        let taggedTotal = (0..<2).map { result.mesh.submesh(part: $0).triangles.count }.reduce(0, +)
        let intactTotal = (0..<2).map { result.mesh.intactPartMesh($0).triangles.count }.reduce(0, +)
        XCTAssertGreaterThan(intactTotal, taggedTotal, "union tagging loses the touching faces; intact part meshes keep them")
    }

    func testPerPartColorStateAndReset() {
        let store = CADStore()
        store.tabs = [ProjectTab(name: "Assembly", slug: "assembly")]
        store.activeTabID = store.tabs[0].id
        var mesh = STLMesh(triangles: [], bounds: .zero, format: .binary)
        mesh.partNames = ["Main", "Adapter Plate", "Transmission"]
        mesh.partKeys = ["main", "adapter_plate", "transmission"]
        mesh.partColors = [nil, STLColor(r: 0.8, g: 0.8, b: 0.8), nil]
        mesh.partMeshes = [mesh, mesh, mesh]
        store.mesh = mesh

        // Parts without color(...) get distinct defaults; declared colors are kept.
        let main = store.partColorRGB(for: "part:0")
        let trans = store.partColorRGB(for: "part:2")
        XCTAssertNotEqual(main, trans)
        XCTAssertEqual(store.partColorRGB(for: "part:1"), [0.8, 0.8, 0.8])

        store.setPartColor(id: "part:2", rgb: [0.1, 0.66, 0.42])
        XCTAssertEqual(store.partColorRGB(for: "part:2"), [0.1, 0.66, 0.42])
        store.setPartOpacity(id: "part:2", alpha: 0.3)

        store.resetAllPartOpacities()
        XCTAssertTrue(store.partCustomColors.isEmpty)
        XCTAssertEqual(store.partColorRGB(for: "part:2"), trans)
        XCTAssertEqual(store.partOpacity(for: "part:2"), 1.0)

        XCTAssertEqual(PartPalette.rgb(named: "Emerald"), [0.10, 0.66, 0.42])
        XCTAssertEqual(PartPalette.rgb(named: "#FF0000"), [1, 0, 0])
        XCTAssertEqual(PartPalette.hex([1, 0, 0]), "#FF0000")
    }

    func testBoltLoopPartsAreNamedAfterTheBoltModule() {
        let source = """
        module simple_bolt() { cylinder(d = 3, h = 10); }
        color("silver") cube(10);
        for (i = [0:3]) {
            ang = 45 + i * 90;
            translate([10 * cos(ang), 10 * sin(ang), 0]) simple_bolt();
        }
        """
        let parts = AssemblyParts.discover(source: source, partsDirectory: nil)
        XCTAssertEqual(parts.map(\.name), ["Part 1", "Simple Bolt"])
    }
}
