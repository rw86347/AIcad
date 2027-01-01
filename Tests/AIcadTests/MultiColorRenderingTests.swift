import XCTest
import SceneKit
@testable import AIcad

final class MultiColorRenderingTests: XCTestCase {

    func testThreeMFBaseMaterialsAndColorGroupParsing() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
               xmlns:m="http://schemas.microsoft.com/3dmanufacturing/material/2015/02">
          <resources>
            <basematerials id="1">
              <base name="FR4 Green" displaycolor="#146B2E" />
              <base name="IC Black" displaycolor="#19191E" />
            </basematerials>
            <m:colorgroup id="2">
              <m:color color="#F2C638" />
              <m:color color="#3399FF80" />
            </m:colorgroup>
            <object id="10" type="model" pid="1" pindex="0">
              <mesh>
                <vertices>
                  <vertex x="0" y="0" z="0" />
                  <vertex x="10" y="0" z="0" />
                  <vertex x="10" y="10" z="0" />
                  <vertex x="0" y="10" z="0" />
                </vertices>
                <triangles>
                  <triangle v1="0" v2="1" v3="2" />
                  <triangle v1="0" v2="2" v3="3" pid="2" p1="0" />
                </triangles>
              </mesh>
            </object>
            <object id="11" type="model" pid="1" pindex="1">
              <mesh>
                <vertices>
                  <vertex x="0" y="0" z="1" />
                  <vertex x="4" y="0" z="1" />
                  <vertex x="4" y="4" z="1" />
                </vertices>
                <triangles>
                  <triangle v1="0" v2="1" v3="2" />
                </triangles>
              </mesh>
            </object>
            <object id="12" type="model">
              <components>
                <component objectid="10" />
                <component objectid="11" transform="1 0 0 0 1 0 0 0 1 5 5 0" />
              </components>
            </object>
          </resources>
          <build>
            <item objectid="12" />
          </build>
        </model>
        """

        let archive = ThreeMFParser.makeArchive(modelXML: xml)
        let mesh = try ThreeMFParser.parse(archive)

        XCTAssertEqual(mesh.format, .threeMF)
        XCTAssertEqual(mesh.triangleCount, 3)
        XCTAssertTrue(mesh.hasPerTriangleColors)

        // Check component transform shifted object 11 by (+5, +5, 0)
        XCTAssertEqual(mesh.bounds.maxX, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.maxZ, 1, accuracy: 0.001)

        let colors = try XCTUnwrap(mesh.triangleColors).compactMap { $0 }
        XCTAssertEqual(colors.count, 3)
        // Triangle 0: green from basematerials id=1 index=0 (#146B2E)
        XCTAssertGreaterThan(colors[0].g, colors[0].r)
        XCTAssertGreaterThan(colors[0].g, colors[0].b)
        // Triangle 1: gold from m:colorgroup id=2 index=0 (#F2C638)
        XCTAssertGreaterThan(colors[1].r, 0.85)
        XCTAssertGreaterThan(colors[1].g, 0.70)
        XCTAssertLessThan(colors[1].b, 0.30)
        // Triangle 2: dark charcoal from basematerials id=1 index=1 (#19191E)
        XCTAssertLessThan(colors[2].r, 0.15)
        XCTAssertLessThan(colors[2].g, 0.15)

        let geometry = STLParser.makeGeometry(from: mesh)
        XCTAssertEqual(geometry.elements.count, 3)
        XCTAssertEqual(geometry.materials.count, 3)
    }

    func testOFFParserPreservesRGBAndAlphaAndFanTriangulatesQuads() throws {
        let off = """
        OFF 8 2 0
        # Comment line
        0 0 0
        10 0 0
        10 10 0
        0 10 0
        0 0 2
        5 0 2
        5 5 2
        0 5 2
        4 0 1 2 3 25 122 56
        4 4 5 6 7 51 153 255 102
        """
        let mesh = try OFFParser.parse(off)
        XCTAssertEqual(mesh.format, .off)
        XCTAssertEqual(mesh.triangleCount, 4) // 2 quads -> 4 triangles
        XCTAssertTrue(mesh.hasPerTriangleColors)

        let colors = try XCTUnwrap(mesh.triangleColors).compactMap { $0 }
        XCTAssertEqual(colors.count, 4)
        XCTAssertEqual(colors[0].g, 122.0 / 255.0, accuracy: 0.005)
        XCTAssertEqual(colors[0].a, 1.0, accuracy: 0.005)
        XCTAssertEqual(colors[2].a, 102.0 / 255.0, accuracy: 0.005)

        let geometry = STLParser.makeGeometry(from: mesh)
        XCTAssertEqual(geometry.elements.count, 2)
        XCTAssertEqual(geometry.materials.count, 2)
        XCTAssertTrue(geometry.materials.contains(where: { $0.transparency < 0.5 }))
    }

    func testRealOpenSCADMultiColorModulePreservesGreenBlackAndGold() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else {
            throw XCTSkip("OpenSCAD not installed on test host")
        }
        let scad = """
        module mini_pcb() {
            color([0.08, 0.42, 0.18]) cube([20, 15, 1.6]);
            color([0.10, 0.10, 0.12]) translate([4, 4, 1.6]) cube([6, 6, 1.5]);
            color([0.95, 0.78, 0.22]) translate([12, 3, 1.6]) cube([5, 1.5, 0.2]);
        }
        mini_pcb();
        """
        let result = try await OpenSCADEngine.compile(scad: scad, binary: binary, timeout: 60)
        XCTAssertTrue(result.mesh.hasPerTriangleColors, "Multi-color module should preserve per-triangle colors")

        let uniqueColors = Set((result.mesh.triangleColors ?? []).compactMap { $0 })
        XCTAssertGreaterThanOrEqual(uniqueColors.count, 3, "Expected distinct green, black, and gold colors, got \(uniqueColors)")

        let hasGreen = uniqueColors.contains { $0.g > 0.35 && $0.g > $0.r * 2 && $0.g > $0.b * 1.5 }
        let hasBlack = uniqueColors.contains { max($0.r, max($0.g, $0.b)) < 0.20 }
        let hasGold = uniqueColors.contains { $0.r > 0.80 && $0.g > 0.65 && $0.b < 0.35 }
        XCTAssertTrue(hasGreen, "Expected green solder mask color")
        XCTAssertTrue(hasBlack, "Expected black IC color")
        XCTAssertTrue(hasGold, "Expected gold trace color")

        let geometry = STLParser.makeGeometry(from: result.mesh)
        XCTAssertEqual(geometry.materials.count, uniqueColors.count)
        XCTAssertEqual(geometry.elements.count, uniqueColors.count)
    }

    func testMonochromeModelUsesFastBinarySTLPath() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else {
            throw XCTSkip("OpenSCAD not installed on test host")
        }
        let scad = "cube([12, 8, 4]);"
        XCTAssertFalse(OpenSCADEngine.mayContainColors(source: scad, assetsDirectory: nil))
        let result = try await OpenSCADEngine.compile(scad: scad, binary: binary, timeout: 60)
        XCTAssertEqual(result.mesh.format, .binary)
        XCTAssertFalse(result.mesh.hasPerTriangleColors)
        let geometry = STLParser.makeGeometry(from: result.mesh)
        XCTAssertEqual(geometry.materials.count, 1)
    }

    func testRealOpticalSensorPCBRendersAllColorsFast() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else {
            throw XCTSkip("OpenSCAD not installed on test host")
        }
        let pcbURL = URL(fileURLWithPath: "/Users/rwilson/Documents/AIcad/split_flap_stepper/optical_sensor_pcb.scad")
        guard FileManager.default.fileExists(atPath: pcbURL.path) else {
            throw XCTSkip("optical_sensor_pcb.scad not present")
        }
        let scad = try String(contentsOf: pcbURL, encoding: .utf8)
        let assets = pcbURL.deletingLastPathComponent().appendingPathComponent("assets", isDirectory: true)
        let result = try await OpenSCADEngine.compile(scad: scad, binary: binary, timeout: 60, assetsDirectory: assets)

        XCTAssertTrue(result.mesh.hasPerTriangleColors)
        let uniqueColors = Set((result.mesh.triangleColors ?? []).compactMap { $0 })
        print("PCB_BENCHMARK: duration=\(String(format: "%.3f", result.duration))s triangles=\(result.mesh.triangleCount) distinctColors=\(uniqueColors.count)")
        XCTAssertGreaterThanOrEqual(uniqueColors.count, 5, "Expected populated PCB to preserve green, black, gold, silver, silkscreen colors")
        XCTAssertLessThan(result.duration, 10.0, "Multi-color PCB render should stay fast")

        let geometry = STLParser.makeGeometry(from: result.mesh)
        XCTAssertEqual(geometry.materials.count, uniqueColors.count)
    }
}
