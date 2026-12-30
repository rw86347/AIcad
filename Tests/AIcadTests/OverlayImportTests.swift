import XCTest
import Foundation
import simd
import AppKit
@testable import AIcad

final class OverlayImportTests: XCTestCase {
    // A unit cube from (0,0,0) to (10,20,30) with one quad face split... use quads and triangles.
    static let cubeVerts: [[Float]] = [
        [0, 0, 0], [10, 0, 0], [10, 20, 0], [0, 20, 0],
        [0, 0, 30], [10, 0, 30], [10, 20, 30], [0, 20, 30]
    ]
    static let cubeQuads: [[Int]] = [
        [0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]
    ]

    static func asciiPLY() -> Data {
        var s = "ply\nformat ascii 1.0\ncomment test\nelement vertex 8\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nelement face 6\nproperty list uchar int vertex_indices\nend_header\n"
        for v in cubeVerts { s += "\(v[0]) \(v[1]) \(v[2]) 255\n" }
        for q in cubeQuads { s += "4 \(q[0]) \(q[1]) \(q[2]) \(q[3])\n" }
        return Data(s.utf8)
    }

    static func binaryPLY(bigEndian: Bool = false) -> Data {
        var d = Data("ply\nformat binary_\(bigEndian ? "big" : "little")_endian 1.0\nelement vertex 8\nproperty float x\nproperty float y\nproperty float z\nelement face 6\nproperty list uchar int vertex_indices\nend_header\n".utf8)
        func appendFloat(_ f: Float) {
            var bits = f.bitPattern
            if bigEndian { bits = bits.bigEndian }
            withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
        }
        func appendInt(_ i: Int32) {
            var v = bigEndian ? i.bigEndian : i.littleEndian
            withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
        }
        for v in cubeVerts { for c in v { appendFloat(c) } }
        for q in cubeQuads {
            d.append(4)
            for i in q { appendInt(Int32(i)) }
        }
        return d
    }

    func testASCIIPLYToBinarySTL() throws {
        let stl = try PLYConverter.binarySTL(fromPLY: Self.asciiPLY())
        let mesh = try STLParser.parse(stl)
        XCTAssertEqual(mesh.format, .binary)
        XCTAssertEqual(mesh.triangleCount, 12)
        XCTAssertEqual(mesh.bounds.sizeX, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeY, 20, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeZ, 30, accuracy: 0.001)
    }

    func testBinaryPLYToBinarySTL() throws {
        for big in [false, true] {
            let stl = try PLYConverter.binarySTL(fromPLY: Self.binaryPLY(bigEndian: big))
            let mesh = try STLParser.parse(stl)
            XCTAssertEqual(mesh.format, .binary)
            XCTAssertEqual(mesh.triangleCount, 12)
            XCTAssertEqual(mesh.bounds.maxZ, 30, accuracy: 0.001)
            XCTAssertEqual(mesh.bounds.minX, 0, accuracy: 0.001)
        }
    }

    /// Minimal GLB: one triangle, positions + uint16 indices.
    static func triangleGLB(translate: [Float]? = nil) -> Data {
        var bin = Data()
        for f: Float in [0, 0, 0, 10, 0, 0, 0, 5, 0] {
            var bits = f.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { bin.append(contentsOf: $0) }
        }
        for i: UInt16 in [0, 1, 2] {
            var v = i.littleEndian
            withUnsafeBytes(of: &v) { bin.append(contentsOf: $0) }
        }
        var node = ""
        if let t = translate {
            node = ",\"nodes\":[{\"mesh\":0,\"translation\":[\(t[0]),\(t[1]),\(t[2])]}],\"scenes\":[{\"nodes\":[0]}],\"scene\":0"
        }
        let json = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":\(bin.count)}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36},{\"buffer\":0,\"byteOffset\":36,\"byteLength\":6}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]\(node)}"
        var jsonData = Data(json.utf8)
        while jsonData.count % 4 != 0 { jsonData.append(0x20) }
        while bin.count % 4 != 0 { bin.append(0) }
        var out = Data("glTF".utf8)
        func u32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { out.append(contentsOf: $0) } }
        u32(2)
        u32(UInt32(12 + 8 + jsonData.count + 8 + bin.count))
        u32(UInt32(jsonData.count)); u32(0x4E4F534A); out.append(jsonData)
        u32(UInt32(bin.count)); u32(0x004E4942); out.append(bin)
        _ = json
        return out
    }

    func testGLBToBinarySTL() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aicad_test_\(UUID().uuidString).glb")
        try Self.triangleGLB().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let stl = try GLTFConverter.binarySTL(fromGLTF: url)
        let mesh = try STLParser.parse(stl)
        XCTAssertEqual(mesh.format, .binary)
        XCTAssertEqual(mesh.triangleCount, 1)
        XCTAssertEqual(mesh.bounds.sizeX, 10, accuracy: 0.001)
        XCTAssertEqual(mesh.bounds.sizeY, 5, accuracy: 0.001)

        let url2 = FileManager.default.temporaryDirectory.appendingPathComponent("aicad_test_\(UUID().uuidString).glb")
        try Self.triangleGLB(translate: [100, 0, 7]).write(to: url2)
        defer { try? FileManager.default.removeItem(at: url2) }
        let moved = try STLParser.parse(try GLTFConverter.binarySTL(fromGLTF: url2))
        XCTAssertEqual(moved.bounds.minX, 100, accuracy: 0.001)
        XCTAssertEqual(moved.bounds.minZ, 7, accuracy: 0.001)
    }

    func testOverlayActionParsingAndTransformString() throws {
        let fence = String(repeating: "\u{60}", count: 3)
        let reply = "Let me show the Cat on the Cow.\n\(fence)aicad-action\n{\"action\": \"overlay_tab\", \"tab\": \"cat\", \"color\": \"orange\", \"translate\": [0, 0, 10], \"rotate\": [0, 0, 0], \"scale\": 0.5, \"prompt\": \"Drag the orange Cat into position.\"}\n\(fence)"
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.count, 1)
        let a = try XCTUnwrap(actions.first)
        XCTAssertEqual(a.action, "overlay_tab")
        XCTAssertEqual(a.tab, "cat")
        XCTAssertEqual(a.color, "orange")
        XCTAssertEqual(a.translate, [0, 0, 10])
        XCTAssertEqual(a.rotate, [0, 0, 0])
        XCTAssertEqual(a.scale, 0.5)
        XCTAssertEqual(a.prompt, "Drag the orange Cat into position.")

        var state = OverlayState(tabID: UUID(), tabName: "Cat", tabSlug: "cat")
        XCTAssertEqual(state.color, "orange")
        XCTAssertEqual(state.opacity, 0.68, accuracy: 0.0001)
        state.translateX = -8; state.translateY = 12; state.translateZ = 8; state.scale = 0.42
        XCTAssertEqual(state.transformText, "translate([-8.00, 12.00, 8.00]) rotate([0.0, 0.0, 0.0]) scale(0.42)")
        XCTAssertEqual(state.callText, "translate([-8.00, 12.00, 8.00]) rotate([0.0, 0.0, 0.0]) scale(0.42) cat();")
        let message = state.placementMessage(operation: "subtract")
        XCTAssertTrue(message.hasPrefix("Overlay placement for tab \"Cat\" (use <parts/cat.scad>; cat();): translate([-8.00, 12.00, 8.00])"))
        XCTAssertTrue(message.contains("Subtract"))

        // Matrix: scale 2, rotate 90 about Z maps (1, 0, 0) -> (0, 2, 0), then translate.
        state.scale = 2; state.rotateZ = 90; state.translateX = 1; state.translateY = 2; state.translateZ = 3
        let p = simd_mul(state.matrix, SIMD4<Double>(1, 0, 0, 1))
        XCTAssertEqual(p.x, 1, accuracy: 1e-9)
        XCTAssertEqual(p.y, 4, accuracy: 1e-9)
        XCTAssertEqual(p.z, 3, accuracy: 1e-9)
    }

    func testPendingLaserDotPlaceMoveConfirm() {
        var flow = PendingPinFlow()
        XCTAssertNil(flow.pending)
        flow.placeOrMove(label: "Top rim", color: "red", x: 1, y: 2, z: 3, normalX: 0, normalY: 0, normalZ: 1)
        XCTAssertEqual(flow.pending?.x, 1)
        let id = flow.pending?.id
        flow.placeOrMove(label: "ignored", color: "red", x: 4, y: 5, z: 6, normalX: 0, normalY: -1, normalZ: 0)
        XCTAssertEqual(flow.pending?.id, id, "moving keeps the same pending dot")
        XCTAssertEqual(flow.pending?.label, "Top rim")
        XCTAssertEqual(flow.pending?.x, 4)
        XCTAssertEqual(flow.pending?.normalY, -1)
        let confirmed = flow.confirm()
        XCTAssertEqual(confirmed?.z, 6)
        XCTAssertNil(flow.pending)
        XCTAssertNil(flow.confirm())

        flow.placeOrMove(label: "A", color: "green", x: 0, y: 0, z: 0, normalX: 0, normalY: 0, normalZ: 1)
        flow.cancel()
        XCTAssertNil(flow.pending)
    }

    func testStatsSnapshotBoundsText() {
        let stats = RenderStats(sizeX: 10, sizeY: 20, sizeZ: 30, triangleCount: 12, duration: 0, format: "binary",
                                minX: -5, minY: -20, minZ: 0, maxX: 5, maxY: 0, maxZ: 30)
        let snap = RenderStatsSnapshot(stats)
        XCTAssertEqual(snap.boundsText, "X: [-5.00, 5.00], Y: [-20.00, 0.00], Z: [0.00, 30.00]")
    }
}

extension OverlayImportTests {
    private func lockedOverlay(_ x: Bool, _ y: Bool, _ z: Bool) -> OverlayState {
        OverlayState(tabID: UUID(), tabName: "Motor", tabSlug: "motor", lockX: x, lockY: y, lockZ: z)
    }

    private func assertDelta(_ actual: SIMD3<Double>?, _ x: Double, _ y: Double, _ z: Double,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard let actual else {
            XCTFail("Expected a movement delta", file: file, line: line)
            return
        }
        XCTAssertEqual(actual.x, x, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(actual.y, y, accuracy: 1e-9, file: file, line: line)
        XCTAssertEqual(actual.z, z, accuracy: 1e-9, file: file, line: line)
    }

    @MainActor
    func testAxisLockClampingForDragAndNudge() {
        let previous = CADStore.shared
        defer { CADStore.shared = previous }
        let store = CADStore()
        let view = AIcadSCNView()

        // All eight combinations cover unlocked, one axis, two axes, and all three axes.
        for mask in 0..<8 {
            let x = (mask & 1) != 0
            let y = (mask & 2) != 0
            let z = (mask & 4) != 0
            store.overlay = lockedOverlay(x, y, z)
            let expected = SIMD3<Double>(x ? 0 : 10, y ? 0 : 5, z ? 0 : 2)
            assertDelta(store.overlay?.clampedDelta(dx: 10, dy: 5, dz: 2), expected.x, expected.y, expected.z)

            view.applyOverlayDrag(dx: 10, dy: 5, dz: 2, store: store)
            assertDelta(store.overlay.map { SIMD3($0.translateX, $0.translateY, $0.translateZ) },
                        expected.x, expected.y, expected.z)

            store.nudgeOverlay(dx: 10, dy: 5, dz: 2)
            assertDelta(store.overlay.map { SIMD3($0.translateX, $0.translateY, $0.translateZ) },
                        expected.x * 2, expected.y * 2, expected.z * 2)

            store.nudgeOverlay(dx: -20, dy: -10, dz: -4)
            assertDelta(store.overlay.map { SIMD3($0.translateX, $0.translateY, $0.translateZ) }, 0, 0, 0)
        }
        XCTAssertTrue(lockedOverlay(true, true, false).usesZForVerticalMovement)
        XCTAssertFalse(lockedOverlay(true, true, true).usesZForVerticalMovement)
        XCTAssertFalse(lockedOverlay(true, false, false).usesZForVerticalMovement)

        let status = IPCRouter.overlayObject(lockedOverlay(true, false, true))
        XCTAssertEqual(status["lockX"] as? Bool, true)
        XCTAssertEqual(status["lockY"] as? Bool, false)
        XCTAssertEqual(status["lockZ"] as? Bool, true)
    }

    func testArrowKeyDeltaComputation() {
        let o = lockedOverlay(false, false, false)
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], _ state: OverlayState? = nil) -> SIMD3<Double>? {
            OverlayKeyboard.delta(keyCode: code, modifiers: flags, overlay: state ?? o)
        }
        assertDelta(key(123), -1, 0, 0)
        assertDelta(key(124), 1, 0, 0)
        assertDelta(key(126), 0, 1, 0)
        assertDelta(key(125), 0, -1, 0)
        assertDelta(key(116), 0, 0, 1)
        assertDelta(key(121), 0, 0, -1)

        assertDelta(key(124, [.shift, .numericPad, .function]), 5, 0, 0)
        assertDelta(key(125, .shift), 0, -5, 0)
        assertDelta(key(123, .control), -0.1, 0, 0)
        assertDelta(key(126, .command), 0, 0.1, 0)
        assertDelta(key(116, [.control, .shift]), 0, 0, 0.1)

        assertDelta(key(126, .option), 0, 0, 1)
        assertDelta(key(125, .option), 0, 0, -1)
        assertDelta(key(126, [.option, .shift]), 0, 0, 5)
        assertDelta(key(125, [.option, .control]), 0, 0, -0.1)
        assertDelta(key(124, .option), 1, 0, 0)

        let xy = lockedOverlay(true, true, false)
        assertDelta(key(126, [], xy), 0, 0, 1)
        assertDelta(key(125, [], xy), 0, 0, -1)
        assertDelta(key(126, .shift, xy), 0, 0, 5)
        assertDelta(key(123, [], xy), 0, 0, 0)

        let onlyX = lockedOverlay(true, false, false)
        assertDelta(key(124, [], onlyX), 0, 0, 0)
        assertDelta(key(126, [], onlyX), 0, 1, 0)

        let z = lockedOverlay(false, false, true)
        assertDelta(key(126, .option, z), 0, 0, 0)
        assertDelta(key(116, [], z), 0, 0, 0)
        assertDelta(key(121, [], z), 0, 0, 0)

        let all = lockedOverlay(true, true, true)
        for code: UInt16 in [123, 124, 125, 126, 116, 121] {
            assertDelta(key(code, [], all), 0, 0, 0)
        }
        XCTAssertNil(key(0))
    }

    func testOverlayStateBackwardCompatibleDecoding() throws {
        let id = UUID()
        let legacy = """
        {
          "tabID": "\(id.uuidString)", "tabName": "Cat", "tabSlug": "cat",
          "color": "green", "opacity": 0.5,
          "translateX": 1, "translateY": 2, "translateZ": 3,
          "rotateX": 0, "rotateY": 0, "rotateZ": 90, "scale": 2
        }
        """
        let state = try JSONDecoder().decode(OverlayState.self, from: Data(legacy.utf8))
        XCTAssertEqual(state.tabID, id)
        XCTAssertEqual(state.tabName, "Cat")
        XCTAssertEqual(state.color, "green")
        XCTAssertEqual(state.translateZ, 3)
        XCTAssertEqual(state.rotateZ, 90)
        XCTAssertEqual(state.scale, 2)
        XCTAssertFalse(state.lockX)
        XCTAssertFalse(state.lockY)
        XCTAssertFalse(state.lockZ)

        var locked = state
        locked.lockX = true
        locked.lockZ = true
        let decoded = try JSONDecoder().decode(OverlayState.self, from: JSONEncoder().encode(locked))
        XCTAssertEqual(decoded, locked)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(legacy.utf8)) as? [String: Any])
        object["lockY"] = NSNull()
        object["lockX"] = true
        let partial = try JSONDecoder().decode(OverlayState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(partial.lockX)
        XCTAssertFalse(partial.lockY)
        XCTAssertFalse(partial.lockZ)
    }

    @MainActor
    func testOverlayKeyboardLeavesTextEditingAlone() {
        XCTAssertTrue(OverlayKeyboard.isEditingText(NSTextView()))
        XCTAssertTrue(OverlayKeyboard.isEditingText(NSTextField()))
        XCTAssertFalse(OverlayKeyboard.isEditingText(NSView()))
        XCTAssertFalse(OverlayKeyboard.isEditingText(nil))
    }
}
