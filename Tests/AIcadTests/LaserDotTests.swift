
import XCTest
import Foundation
import SceneKit
@testable import AIcad

final class LaserDotTests: XCTestCase {
    func testDefaultAndColorCycle() {
        let pin = PinPoint(label: "Top rim", x: 0, y: 0, z: 10)
        XCTAssertEqual(pin.color, "red")
        XCTAssertEqual(LaserColor.all, ["red", "green", "blue", "yellow", "cyan", "magenta", "orange"])
        var pins: [PinPoint] = []
        var seen: [String] = []
        for _ in 0..<8 {
            let color = LaserColor.nextAutomatic(for: pins)
            seen.append(color)
            pins.append(PinPoint(label: color, x: 0, y: 0, z: 0, color: color))
        }
        XCTAssertEqual(seen, LaserColor.all + ["red"])
        XCTAssertEqual(LaserColor.normalize(" GREEN "), "green")
        XCTAssertFalse(LaserColor.isSupported("purple"))
        XCTAssertEqual(LaserColor.normalize(nil), "red")
    }

    func testColoredActionRequests() {
        let fence = String(repeating: String(UnicodeScalar(96)), count: 3)
        for color in LaserColor.all {
            let text = fence + "aicad-action\n{\"action\":\"request_pin\",\"label\":\"South side\",\"color\":\"\(color)\",\"prompt\":\"Click where south is.\"}\n" + fence
            let action = AIcadActionParser.parse(from: text).first
            XCTAssertEqual(action?.action, "request_pin")
            XCTAssertEqual(action?.color, color)
            XCTAssertEqual(action?.label, "South side")
        }
        let unspecified = fence + "aicad-action\n{\"action\":\"request_pin\"}\n" + fence
        XCTAssertEqual(LaserColor.normalize(AIcadActionParser.parse(from: unspecified).first?.color), "red")
    }

    func testLaserColorsPersistAndLegacyDefaultsToRed() throws {
        let date = Date(timeIntervalSince1970: 1_790_000_000)
        let pins = LaserColor.all.map {
            PinPoint(label: $0, x: 1, y: 2, z: 3, color: $0)
        }.map { pin -> PinPoint in
            var p = pin
            p.createdAt = date
            return p
        }
        let entry = HistoryEntry(summary: "Dots", scadCode: "cube(1);", pins: pins, importedAsset: nil, messageCount: 0)
        let context = AIcadSessionContext(model: "grok", scadFileName: "dots.scad", messages: [], history: [entry], historyIndex: 0, pins: pins)
        let data = try AIcadSessionContext.encoder().encode(context)
        let loaded = try AIcadSessionContext.decoder().decode(AIcadSessionContext.self, from: data)
        XCTAssertEqual(loaded.pins.map(\.color), LaserColor.all)
        XCTAssertEqual(loaded.history[0].pins.map(\.color), LaserColor.all)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: AIcadSessionContext.encoder().encode(pins[1])) as? [String: Any])
        legacy.removeValue(forKey: "color")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try AIcadSessionContext.decoder().decode(PinPoint.self, from: legacyData).color, "red")
    }

    @MainActor
    func testLaserDotRendersFlushOnSurface() throws {
        let mesh = STLMesh(
            triangles: [
                STLTriangle(normal: STLVector(x: 0, y: -1, z: 0), a: STLVector(x: -20, y: -5, z: 0), b: STLVector(x: 20, y: -5, z: 0), c: STLVector(x: 20, y: -5, z: 40)),
                STLTriangle(normal: STLVector(x: 0, y: -1, z: 0), a: STLVector(x: -20, y: -5, z: 0), b: STLVector(x: 20, y: -5, z: 40), c: STLVector(x: -20, y: -5, z: 40))
            ],
            bounds: STLBounds(minX: -20, minY: -5, minZ: 0, maxX: 20, maxY: -5, maxZ: 40),
            format: .binary
        )
        let pin = PinPoint(label: "South side", x: 0, y: -5, z: 20, normalX: 0, normalY: -1, normalZ: 0, color: "green")
        let node = LaserDotRenderer.makeNode(for: pin, placement: .from(bounds: mesh.bounds), modelRadius: 40, mesh: mesh)
        let core = try XCTUnwrap(node.childNode(withName: "laser-core", recursively: false))
        let halo = try XCTUnwrap(node.childNode(withName: "laser-halo", recursively: false))
        XCTAssertEqual(core.geometry?.firstMaterial?.lightingModel, .constant)
        XCTAssertEqual(core.geometry?.firstMaterial?.diffuse.contents as? NSColor, LaserColor.nsColor("green"))
        let source = try XCTUnwrap(halo.geometry?.sources(for: .vertex).first)
        XCTAssertGreaterThan(source.vectorCount, 0)
        let bounds = halo.boundingBox
        XCTAssertLessThan(abs(bounds.min.y), 0.2)
        XCTAssertLessThan(abs(bounds.max.y), 0.2)
        XCTAssertGreaterThan(bounds.max.x - bounds.min.x, 1)
    }
}
