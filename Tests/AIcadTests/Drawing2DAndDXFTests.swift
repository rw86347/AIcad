import XCTest
import AppKit
@testable import AIcad

@MainActor
final class Drawing2DAndDXFTests: XCTestCase {
    private var directory: URL!
    private var store: CADStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-2d-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = CADStore()
        store.project.fileURL = directory.appendingPathComponent("project.scad")
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func adapterPlateSCAD() -> String {
        """
        $fn = 64;
        thickness = 9.525;
        difference() {
            cylinder(d = 85, h = thickness);
            translate([0, 0, -1]) cylinder(d = 38.5, h = thickness + 2);
            for (p = [[-23.57, -23.57], [23.57, -23.57], [23.57, 23.57], [-23.57, 23.57]]) {
                translate([p[0], p[1], -1]) cylinder(d = 4.2, h = thickness + 2);
            }
            for (p = [[0, 33.00], [31.38, 10.20], [-31.38, 10.20], [19.40, -26.70], [-19.40, -26.70]]) {
                translate([p[0], p[1], -1]) cylinder(d = 2.5, h = thickness + 2);
            }
        }
        """
    }

    private func compilePlate() async throws -> STLMesh {
        let binary = AppSettings.shared.resolvedOpenSCADPath
        let result = try await OpenSCADEngine.compile(scad: adapterPlateSCAD(), binary: binary, assetsDirectory: nil)
        return result.mesh
    }

    func testExtractOuterContourAndInnerHolesFromPlateSTL() async throws {
        let mesh = try await compilePlate()
        let doc = Drawing2DExtractor.extract(from: mesh, title: "Adapter Plate", sourceTabName: "Adapter Plate")
        XCTAssertEqual(doc.holes.count, 10, "Expected center bore + 4 M5 + 5 M3")
        XCTAssertEqual(doc.holes.filter { $0.kind == "bore" }.count, 1)
        let bore = try XCTUnwrap(doc.holes.first { $0.kind == "bore" })
        XCTAssertEqual(bore.diameterMm, 38.5, accuracy: 0.35)
        let m5 = doc.holes.filter { abs($0.diameterMm - 4.2) < 0.35 }
        let m3 = doc.holes.filter { abs($0.diameterMm - 2.5) < 0.35 }
        XCTAssertEqual(m5.count, 4)
        XCTAssertEqual(m3.count, 5)
        XCTAssertEqual(doc.thicknessMm, 9.525, accuracy: 0.05)
        XCTAssertEqual(doc.bounds.width, 85, accuracy: 0.6)
        XCTAssertNotNil(doc.outerCircle)
        XCTAssertFalse(doc.outerContour.isEmpty)
        for hole in doc.holes {
            XCTAssertTrue(hole.center.x.isFinite && hole.center.y.isFinite && hole.diameterMm.isFinite)
        }
    }

    func testWireEDMDXFIsValidAutoCADR2000() async throws {
        let mesh = try await compilePlate()
        let doc = Drawing2DExtractor.extract(from: mesh, title: "Adapter Plate", sourceTabName: "Adapter Plate")
        let dxf = WireEDMDXFWriter.write(doc)
        let summary = WireEDMDXFWriter.validate(dxf)
        XCTAssertTrue(summary.isValid, summary.errors.joined(separator: "; "))
        XCTAssertEqual(summary.acadVersion, "AC1015")
        XCTAssertEqual(summary.insUnits, 4)
        XCTAssertEqual(summary.measurement, 1)
        XCTAssertTrue(dxf.contains("AC1015"))
        XCTAssertTrue(dxf.contains("$INSUNITS"))
        XCTAssertTrue(dxf.contains("CUT_OUTER"))
        XCTAssertTrue(dxf.contains("CUT_INNER"))
        XCTAssertTrue(dxf.contains("CENTERLINES"))
        XCTAssertTrue(dxf.contains("DIMENSIONS"))
        XCTAssertTrue(dxf.contains("CIRCLE") || dxf.contains("LWPOLYLINE"))
        XCTAssertTrue(dxf.contains("EOF"))
        XCTAssertEqual(summary.innerCircleCount, 10)
        XCTAssertFalse(dxf.lowercased().contains("nan"))
        XCTAssertGreaterThan(summary.byteCount, 500)
    }

    func testGreenOnBlackDrawingPNG() async throws {
        let mesh = try await compilePlate()
        let doc = Drawing2DExtractor.extract(from: mesh, title: "Adapter Plate", sourceTabName: "Adapter Plate")
        let png = try XCTUnwrap(Drawing2DRenderer.renderPNG(doc, width: 1200, height: 840))
        XCTAssertGreaterThan(png.count, 1000)
        let image = try XCTUnwrap(NSBitmapImageRep(data: png))
        var black = 0
        var green = 0
        let step = 4
        for y in stride(from: 0, to: image.pixelsHigh, by: step) {
            for x in stride(from: 0, to: image.pixelsWide, by: step) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent < 0.05 && color.greenComponent < 0.05 && color.blueComponent < 0.05 {
                    black += 1
                }
                if color.greenComponent > 0.75 && color.redComponent < 0.35 && color.blueComponent < 0.35 {
                    green += 1
                }
            }
        }
        XCTAssertGreaterThan(black, 100, "Expected a black background")
        XCTAssertGreaterThan(green, 20, "Expected green cut contours")
    }

    func testParseCreate2DDrawingAndExportEDMDXFActions() throws {
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let reply = tick + "aicad-action\n" + """
        {"action":"create_2d_drawing","source_tab":"Adapter Plate","export_dxf":true}
        {"action":"export_edm_dxf","source_tab":"Adapter Plate","output_path":"adapter_plate_wire_edm.dxf"}
        """ + "\n" + tick
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.map(\.action), ["create_2d_drawing", "export_edm_dxf"])
        XCTAssertEqual(actions[0].sourceTab, "Adapter Plate")
        XCTAssertEqual(actions[0].exportDXF, true)
        XCTAssertEqual(actions[1].sourceTab, "Adapter Plate")
        XCTAssertEqual(actions[1].outputPath, "adapter_plate_wire_edm.dxf")
    }

    func testSelectTabSucceedsWhileAIIsThinkingAndKeepsOriginState() async throws {
        let origin = store.addTab(name: "Adapter Plate", select: true)
        store.project.scadCode = "cylinder(d=85, h=9.525);\n"
        store.messages = [ChatMessage(role: .user, text: "Create a 2D AutoCAD drawing of the Adapter Plate")]
        store.flushActiveTab()
        let other = store.addTab(name: "Transmission", select: false)
        store.isSending = true
        store.sendingTabID = origin.id

        let switched = await store.selectTab(id: other.id)
        XCTAssertTrue(switched)
        XCTAssertEqual(store.activeTabID, other.id)
        XCTAssertTrue(store.isSending)

        let originTab = try XCTUnwrap(store.tabs.first { $0.id == origin.id })
        XCTAssertTrue(originTab.scadCode.contains("cylinder"))
        XCTAssertEqual(originTab.messages.first?.text, "Create a 2D AutoCAD drawing of the Adapter Plate")

        store.appendMessage(ChatMessage(role: .assistant, text: "Created the 2D drawing."), to: origin.id)
        XCTAssertEqual(store.activeTabID, other.id)
        XCTAssertFalse(store.messages.contains { $0.text == "Created the 2D drawing." })
        let updatedOrigin = try XCTUnwrap(store.tabs.first { $0.id == origin.id })
        XCTAssertTrue(updatedOrigin.messages.contains { $0.text == "Created the 2D drawing." })
    }

    func testFitTestResolvesAssemblyWhen2DDrawingTabIsOpen() async throws {
        let main = try XCTUnwrap(store.tabs.first { $0.slug == "main" })
        _ = await store.selectTab(id: main.id)
        store.project.scadCode = "cube([20, 20, 8]);\n"
        store.flushActiveTab()
        let transmission = store.addTab(name: "Transmission", select: true)
        store.project.scadCode = "cube([18, 18, 6]);\n"
        store.flushActiveTab()
        let plate = store.addTab(name: "Adapter Plate", select: true)
        store.project.scadCode = adapterPlateSCAD()
        store.flushActiveTab()
        let assembly = store.addTab(name: "Assembly", select: true)
        store.project.scadCode = """
        use <parts/main.scad>;
        use <parts/transmission.scad>;
        use <parts/adapter_plate.scad>;
        main();
        adapter_plate();
        translate([0, 0, 9.525]) transmission();
        """
        store.flushActiveTab()
        let drawing = store.addTab(name: "2D Drawing", select: false)
        if let i = store.tabs.firstIndex(where: { $0.id == drawing.id }) {
            store.tabs[i].drawing2D = Drawing2DExtractor.fromJSONSpec(["width_mm": 85, "height_mm": 85, "thickness_mm": 9.525])
            store.tabs[i].scadCode = "// 2D drawing\n"
        }
        _ = main
        _ = transmission
        _ = plate

        let resolved = await store.resolveFitTestInputs(
            assemblyTabName: nil,
            plateTabName: nil,
            partATabName: nil,
            partBTabName: nil
        )
        XCTAssertNotNil(resolved, "A 2D Drawing tab must not prevent resolving the Assembly tab")
        XCTAssertEqual(resolved?.plate.name, "Adapter Plate")
        let names = Set([resolved?.partA.name, resolved?.partB.name].compactMap { $0 })
        XCTAssertEqual(names, Set(["Main", "Transmission"]))
        XCTAssertEqual(store.activeTabID, assembly.id)
    }
}
