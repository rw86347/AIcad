import XCTest
import Foundation
@testable import AIcad

final class STLParserTests: XCTestCase {
    func testBinarySTL() throws {
        let data = makeBinaryCube(size: 20)
        let mesh = try STLParser.parse(data)
        XCTAssertEqual(mesh.format, .binary)
        XCTAssertEqual(mesh.triangleCount, 12)
        XCTAssertEqual(mesh.bounds.sizeX, 20, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeY, 20, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeZ, 20, accuracy: 0.001)
        let geometry = STLParser.makeGeometry(from: mesh)
        XCTAssertEqual(geometry.sources(for: .vertex).count, 1)
        XCTAssertEqual(geometry.sources(for: .normal).count, 1)
    }

    func testASCIISTL() throws {
        let ascii = """
        solid tetra
          facet normal 0 0 -1
            outer loop
              vertex 0 0 0
              vertex 10 0 0
              vertex 0 10 0
            endloop
          endfacet
          facet normal 0 -1 0
            outer loop
              vertex 0 0 0
              vertex 0 0 5
              vertex 10 0 0
            endloop
          endfacet
        endsolid tetra
        """
        let mesh = try STLParser.parse(Data(ascii.utf8))
        XCTAssertEqual(mesh.format, .ascii)
        XCTAssertEqual(mesh.triangleCount, 2)
        XCTAssertEqual(mesh.bounds.sizeX, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeY, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeZ, 5, accuracy: 0.001)
    }

    func testBinaryHeaderThatSaysSolid() throws {
        var data = makeBinaryCube(size: 8)
        let label = Array("solid binary".utf8)
        data.replaceSubrange(0..<label.count, with: label)
        let mesh = try STLParser.parse(data)
        XCTAssertEqual(mesh.format, .binary)
        XCTAssertEqual(mesh.triangleCount, 12)
    }

    private func makeBinaryCube(size: Float) -> Data {
        let s = size
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0, 0, -1), SIMD3(0, 0, 0), SIMD3(0, s, 0), SIMD3(s, s, 0)),
            (SIMD3(0, 0, -1), SIMD3(0, 0, 0), SIMD3(s, s, 0), SIMD3(s, 0, 0)),
            (SIMD3(0, 0, 1), SIMD3(0, 0, s), SIMD3(s, 0, s), SIMD3(s, s, s)),
            (SIMD3(0, 0, 1), SIMD3(0, 0, s), SIMD3(s, s, s), SIMD3(0, s, s)),
            (SIMD3(0, -1, 0), SIMD3(0, 0, 0), SIMD3(s, 0, 0), SIMD3(s, 0, s)),
            (SIMD3(0, -1, 0), SIMD3(0, 0, 0), SIMD3(s, 0, s), SIMD3(0, 0, s)),
            (SIMD3(0, 1, 0), SIMD3(0, s, 0), SIMD3(0, s, s), SIMD3(s, s, s)),
            (SIMD3(0, 1, 0), SIMD3(0, s, 0), SIMD3(s, s, s), SIMD3(s, s, 0)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 0), SIMD3(0, 0, s), SIMD3(0, s, s)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 0), SIMD3(0, s, s), SIMD3(0, s, 0)),
            (SIMD3(1, 0, 0), SIMD3(s, 0, 0), SIMD3(s, s, 0), SIMD3(s, s, s)),
            (SIMD3(1, 0, 0), SIMD3(s, 0, 0), SIMD3(s, s, s), SIMD3(s, 0, s)),
        ]
        var data = Data(count: 80)
        var count = UInt32(faces.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for face in faces {
            for v in [face.0, face.1, face.2, face.3] {
                for component in [v.x, v.y, v.z] {
                    var bits = component.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                }
            }
            var attr: UInt16 = 0
            withUnsafeBytes(of: &attr) { data.append(contentsOf: $0) }
        }
        return data
    }
}

final class GrokExtractionTests: XCTestCase {
    func testOpenscadFence() {
        let reply = """
        Here is a cube.
        ```openscad
        $fn = 64;
        cube([10, 10, 10]);
        ```
        """
        let code = GrokService.extractOpenSCAD(from: reply)
        XCTAssertEqual(code, "$fn = 64;\ncube([10, 10, 10]);")
    }

    func testScadFence() {
        let reply = """
        ```scad
        cylinder(h = 12, r = 4);
        ```
        """
        XCTAssertEqual(GrokService.extractOpenSCAD(from: reply), "cylinder(h = 12, r = 4);")
    }

    func testGenericFenceFallback() {
        let reply = """
        Updated model:
        ```
        $fn = 64;
        sphere(r = 8);
        ```
        """
        let code = GrokService.extractOpenSCAD(from: reply)
        XCTAssertEqual(code, "$fn = 64;\nsphere(r = 8);")
    }

    func testPrefersTaggedFenceOverGeneric() {
        let reply = """
        ```
        not the model
        ```
        ```openscad
        cube(3);
        ```
        """
        XCTAssertEqual(GrokService.extractOpenSCAD(from: reply), "cube(3);")
    }

    func testNoCodeReturnsNil() {
        XCTAssertNil(GrokService.extractOpenSCAD(from: "The wall thickness is already 2 mm."))
    }
}

final class SessionContextTests: XCTestCase {
    func testSidecarNaming() {
        let scad = URL(fileURLWithPath: "/tmp/parts/foo.scad")
        XCTAssertEqual(AIcadSessionContext.sidecarURL(for: scad).path, "/tmp/parts/foo.aicad.json")
        let sidecar = URL(fileURLWithPath: "/tmp/parts/foo.aicad.json")
        XCTAssertEqual(AIcadSessionContext.sidecarURL(for: sidecar).path, "/tmp/parts/foo.aicad.json")
        XCTAssertEqual(AIcadSessionContext.scadURL(forSidecar: sidecar).path, "/tmp/parts/foo.scad")
    }

    func testRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-ctx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let messages = [
            ChatMessage(role: .user, text: "Organic vase", date: Date(timeIntervalSince1970: 1_790_000_000)),
            ChatMessage(role: .assistant, text: "Here is the vase.", date: Date(timeIntervalSince1970: 1_790_000_010), appliedCode: true),
            ChatMessage(role: .user, text: "Visual review: Grok is inspecting the 3D render.", date: Date(timeIntervalSince1970: 1_790_000_020)),
            ChatMessage(role: .assistant, text: "Critique: banding. Improved.", date: Date(timeIntervalSince1970: 1_790_000_030), appliedCode: true)
        ]
        let context = AIcadSessionContext(
            savedAt: Date(timeIntervalSince1970: 1_790_000_040),
            model: "grok-4.20-0309-reasoning",
            scadFileName: "organic_test.scad",
            messages: messages,
            sizeX: 97.15,
            sizeY: 98.67,
            sizeZ: 140.1,
            triangleCount: 31662
        )
        let url = AIcadSessionContext.sidecarURL(for: dir.appendingPathComponent("organic_test.scad"))
        try context.write(to: url)
        XCTAssertEqual(url.lastPathComponent, "organic_test.aicad.json")

        let loaded = try AIcadSessionContext.read(from: url)
        XCTAssertEqual(loaded, context)
        XCTAssertEqual(loaded.messages.count, 4)
        XCTAssertEqual(loaded.messages[3].text, "Critique: banding. Improved.")
        XCTAssertEqual(loaded.triangleCount, 31662)
        XCTAssertEqual(loaded.version, 3)

        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("\n"), "sidecar should be pretty-printed")
    }
}

final class MilestoneTests: XCTestCase {
    func testActionParser() {
        let fence = "```"
        let text = """
        Please click the top.
        \(fence)aicad-action
        {"action": "request_pin", "label": "Top reference", "prompt": "Click on the 3D model where the top edge is."}
        \(fence)
        """
        let actions = AIcadActionParser.parse(from: text)
        XCTAssertEqual(actions.count, 1)
        XCTAssertEqual(actions[0].action, "request_pin")
        XCTAssertEqual(actions[0].label, "Top reference")
        XCTAssertEqual(actions[0].prompt, "Click on the 3D model where the top edge is.")
        let stripped = AIcadActionParser.stripActions(from: text)
        XCTAssertEqual(stripped, "Please click the top.")

        let question = "\(fence)aicad-action\n{\"action\":\"ask_question\"}\n\(fence)"
        XCTAssertEqual(AIcadActionParser.parse(from: question).first?.action, "ask_question")
        let confirm = "\(fence)aicad-action\n{\"action\":\"confirm_result\"}\n\(fence)"
        XCTAssertEqual(AIcadActionParser.parse(from: confirm).first?.action, "confirm_result")
    }

    func testOBJToBinarySTL() throws {
        let obj = """
        # quad
        v 0 0 0
        v 10 0 0
        v 10 20 0
        v 0 20 5
        f 1/1/1 2/2/2 3/3/3 4/4/4
        """
        let data = try OBJConverter.binarySTL(fromOBJ: obj)
        XCTAssertEqual(data.count, 84 + 2 * 50)
        let mesh = try STLParser.parse(data)
        XCTAssertEqual(mesh.triangleCount, 2)
        XCTAssertEqual(mesh.bounds.minX, 0, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.maxX, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.maxY, 20, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.maxZ, 5, accuracy: 0.001)

        let negative = """
        v 0 0 0
        v 1 0 0
        v 0 1 0
        f -3 -2 -1
        """
        let tri = try STLParser.parse(try OBJConverter.binarySTL(fromOBJ: negative))
        XCTAssertEqual(tri.triangleCount, 1)
    }

    func testInfiniteUndoAndV2RoundTrip() throws {
        var stack = HistoryStack()
        for i in 0..<25 {
            stack.push(HistoryEntry(summary: "Step \(i)", scadCode: "cube(\(i));", pins: [], importedAsset: nil, messageCount: i))
        }
        XCTAssertEqual(stack.entries.count, 25)
        XCTAssertEqual(stack.index, 24)
        for _ in 0..<24 {
            XCTAssertNotNil(stack.undo())
        }
        XCTAssertEqual(stack.index, 0)
        XCTAssertFalse(stack.canUndo)
        XCTAssertTrue(stack.canRedo)
        XCTAssertNil(stack.undo())

        // Branch from an earlier state drops only the redo future.
        _ = stack.jump(to: 10)
        stack.push(HistoryEntry(summary: "Branch", scadCode: "sphere(3);", pins: [], importedAsset: nil, messageCount: 11))
        XCTAssertEqual(stack.entries.count, 12)
        XCTAssertEqual(stack.current?.summary, "Branch")
        XCTAssertFalse(stack.canRedo)

        let pin = PinPoint(label: "Top", x: 0, y: -40, z: 143.13, normalX: 0, normalY: 0, normalZ: 1, color: "green")
        let asset = ImportedAssetInfo(
            fileName: "vase.stl", originalName: "vase.stl", originalFormat: "stl",
            rawMinX: -42.5, rawMinY: -42.5, rawMinZ: 0, rawMaxX: 42.5, rawMaxY: 42.5, rawMaxZ: 143.13,
            triangleCount: 39424
        )
        var saved = HistoryStack()
        for i in 0..<24 {
            saved.push(HistoryEntry(summary: "Edit \(i)", scadCode: "cube(\(i));", pins: i == 3 ? [pin] : [], importedAsset: i > 0 ? asset : nil, messageCount: i))
        }
        _ = saved.undo()
        _ = saved.undo()
        let context = AIcadSessionContext(
            model: "grok",
            scadFileName: "part.scad",
            messages: [ChatMessage(role: .user, text: "hello")],
            history: saved.entries,
            historyIndex: saved.index,
            pins: [pin],
            importedAsset: asset
        )
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("part.aicad.json")
        try context.write(to: url)
        let loaded = try AIcadSessionContext.read(from: url)
        XCTAssertEqual(loaded.version, 3)
        XCTAssertEqual(loaded.history.count, 24)
        XCTAssertEqual(loaded.historyIndex, 21)
        XCTAssertEqual(loaded.pins, [pin])
        XCTAssertEqual(loaded.importedAsset, asset)
        XCTAssertEqual(loaded.history[3].pins.first?.z ?? 0, 143.13, accuracy: 0.0001)
        var restored = HistoryStack()
        restored.entries = loaded.history
        restored.index = loaded.historyIndex
        XCTAssertTrue(restored.canUndo)
        XCTAssertTrue(restored.canRedo)
        XCTAssertEqual(restored.undo()?.summary, "Edit 20")
    }

    func testPinCoordinateRoundTrip() {
        // Vase 85 x 85 x 143.13, already centered, resting on Z = 0.
        let bounds = STLBounds(minX: -42.5, minY: -42.5, minZ: 0, maxX: 42.5, maxY: 42.5, maxZ: 143.13)
        let placement = ModelCoordinates.Placement.from(bounds: bounds)
        let top = SIMD3<Double>(0, -42.5, 143.13)
        let local = ModelCoordinates.geometryLocal(fromOpenSCAD: top, placement: placement)
        XCTAssertEqual(local.z, 143.13, accuracy: 0.0001)
        let back = ModelCoordinates.openSCADPoint(fromGeometryLocal: local, placement: placement)
        XCTAssertEqual(back.z, 143.13, accuracy: 0.0001)

        // Same point after the Z-up root rotation, as a world-space hit.
        let world = ModelCoordinates.sceneWorld(fromGeometryLocal: local)
        let fromWorld = ModelCoordinates.openSCADPoint(fromSceneWorld: world, placement: placement)
        XCTAssertEqual(fromWorld.x, top.x, accuracy: 0.0001)
        XCTAssertEqual(fromWorld.y, top.y, accuracy: 0.0001)
        XCTAssertEqual(fromWorld.z, 143.13, accuracy: 0.0001)

        // Off-center raw mesh: raw center is not the origin.
        let shifted = STLBounds(minX: 10, minY: 20, minZ: 5, maxX: 30, maxY: 60, maxZ: 50)
        let p2 = ModelCoordinates.Placement.from(bounds: shifted)
        XCTAssertEqual(p2.cx, 20, accuracy: 0.0001)
        XCTAssertEqual(p2.cy, 40, accuracy: 0.0001)
        let raw = SIMD3<Double>(30, 20, 50)
        let g = ModelCoordinates.geometryLocal(fromOpenSCAD: raw, placement: p2)
        XCTAssertEqual(g.x, 10, accuracy: 0.0001)
        XCTAssertEqual(g.y, -20, accuracy: 0.0001)
        XCTAssertEqual(g.z, 45, accuracy: 0.0001)
        let w = ModelCoordinates.sceneWorld(fromGeometryLocal: g)
        let recovered = ModelCoordinates.openSCADPoint(fromSceneWorld: w, placement: p2)
        XCTAssertEqual(recovered.x, 30, accuracy: 0.0001)
        XCTAssertEqual(recovered.y, 20, accuracy: 0.0001)
        XCTAssertEqual(recovered.z, 50, accuracy: 0.0001)

        let nWorld = ModelCoordinates.sceneWorld(fromGeometryLocal: SIMD3(0, -1, 0))
        let n = ModelCoordinates.openSCADNormal(fromSceneWorld: nWorld)
        XCTAssertEqual(n.y, -1, accuracy: 0.0001)
    }
}
