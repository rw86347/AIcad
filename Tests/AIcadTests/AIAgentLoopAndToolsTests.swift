import XCTest
import CryptoKit
@testable import AIcad

final class AIAgentLoopAndToolsTests: XCTestCase {

    // MARK: - Synthetic Mesh Builders

    private func makeMesh(triangles: [STLTriangle]) -> STLMesh {
        var minX = Float.infinity, minY = Float.infinity, minZ = Float.infinity
        var maxX = -Float.infinity, maxY = -Float.infinity, maxZ = -Float.infinity
        for t in triangles {
            for v in [t.a, t.b, t.c] {
                minX = min(minX, v.x); maxX = max(maxX, v.x)
                minY = min(minY, v.y); maxY = max(maxY, v.y)
                minZ = min(minZ, v.z); maxZ = max(maxZ, v.z)
            }
        }
        return STLMesh(
            triangles: triangles,
            bounds: STLBounds(minX: minX, minY: minY, minZ: minZ, maxX: maxX, maxY: maxY, maxZ: maxZ),
            format: .binary
        )
    }

    private func tri(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ c: (Double, Double, Double)) -> STLTriangle {
        let va = STLVector(x: Float(a.0), y: Float(a.1), z: Float(a.2))
        let vb = STLVector(x: Float(b.0), y: Float(b.1), z: Float(b.2))
        let vc = STLVector(x: Float(c.0), y: Float(c.1), z: Float(c.2))
        return STLTriangle(normal: STLVector(x: 0, y: 0, z: 1), a: va, b: vb, c: vc)
    }

    /// Hollow cylindrical bellhousing along +Z: outer radius rOut, inner bore radius rIn, Z in [z0, z1].
    private func makeHollowCylinderZ(rOut: Double, rIn: Double, z0: Double, z1: Double, segments: Int = 48) -> [STLTriangle] {
        var tris: [STLTriangle] = []
        for i in 0..<segments {
            let a0 = 2.0 * Double.pi * Double(i) / Double(segments)
            let a1 = 2.0 * Double.pi * Double(i + 1) / Double(segments)
            let c0 = cos(a0), s0 = sin(a0)
            let c1 = cos(a1), s1 = sin(a1)

            // Outer wall
            let o00 = (rOut * c0, rOut * s0, z0)
            let o10 = (rOut * c1, rOut * s1, z0)
            let o01 = (rOut * c0, rOut * s0, z1)
            let o11 = (rOut * c1, rOut * s1, z1)
            tris.append(tri(o00, o10, o11))
            tris.append(tri(o00, o11, o01))

            // Inner wall (reversed winding)
            let i00 = (rIn * c0, rIn * s0, z0)
            let i10 = (rIn * c1, rIn * s1, z0)
            let i01 = (rIn * c0, rIn * s0, z1)
            let i11 = (rIn * c1, rIn * s1, z1)
            tris.append(tri(i00, i11, i10))
            tris.append(tri(i00, i01, i11))

            // Top & bottom annular rings
            tris.append(tri(o01, o11, i11))
            tris.append(tri(o01, i11, i01))
            tris.append(tri(o00, i10, o10))
            tris.append(tri(o00, i00, i10))
        }
        return tris
    }

    /// Solid cylinder along +X: radius r, X in [x0, x1].
    private func makeSolidCylinderX(r: Double, x0: Double, x1: Double, segments: Int = 36) -> [STLTriangle] {
        var tris: [STLTriangle] = []
        let c0 = (x0, 0.0, 0.0)
        let c1 = (x1, 0.0, 0.0)
        for i in 0..<segments {
            let a0 = 2.0 * Double.pi * Double(i) / Double(segments)
            let a1 = 2.0 * Double.pi * Double(i + 1) / Double(segments)
            let p00 = (x0, r * cos(a0), r * sin(a0))
            let p10 = (x0, r * cos(a1), r * sin(a1))
            let p01 = (x1, r * cos(a0), r * sin(a0))
            let p11 = (x1, r * cos(a1), r * sin(a1))
            tris.append(tri(p00, p01, p11))
            tris.append(tri(p00, p11, p10))
            tris.append(tri(c0, p10, p00))
            tris.append(tri(c1, p01, p11))
        }
        return tris
    }

    // MARK: - 1. measure_part Tests

    func testMeasurePartDetectsOpenBoreAlongZ() {
        let tris = makeHollowCylinderZ(rOut: 75.0, rIn: 55.0, z0: 0.0, z1: 120.0, segments: 64)
        let mesh = makeMesh(triangles: tris)

        let report = GeometryInspector.measurePart(mesh: mesh, axisName: "auto", tabName: "Bellhousing")
        XCTAssertEqual(report.primaryAxis, "Z")
        XCTAssertEqual(report.slices.count, 8)
        XCTAssertEqual(report.extents[0], 150.0, accuracy: 0.5)
        XCTAssertEqual(report.extents[1], 150.0, accuracy: 0.5)
        XCTAssertEqual(report.extents[2], 120.0, accuracy: 0.5)

        let plusZ = report.faces.first { $0.face == "+Z" }
        XCTAssertNotNil(plusZ)
        XCTAssertEqual(plusZ?.classification, "open_bore")
        XCTAssertEqual(plusZ?.outerDiameterApprox ?? 0, 150.0, accuracy: 3.0)
        XCTAssertEqual(plusZ?.innerBoreDiameter ?? 0, 110.0, accuracy: 3.0)
        XCTAssertTrue(report.hints.contains { $0.contains("Open bore faces +Z") })
        XCTAssertTrue(report.aiContextText.contains("open_bore"))

        // Custom stations
        let custom = GeometryInspector.measurePart(mesh: mesh, axisName: "z", stations: [20.0, 60.0, 100.0])
        XCTAssertEqual(custom.slices.count, 3)
        XCTAssertEqual(custom.slices[1].station, 60.0, accuracy: 0.01)
        XCTAssertEqual(custom.slices[1].innerBoreDiameter ?? 0, 110.0, accuracy: 3.0)
    }

    func testMeasurePartDetectsProtrudingShaftAlongX() {
        // Large transmission body X[0..120], Ø120 mm + protruding shaft X[120..190], Ø28 mm
        var tris = makeSolidCylinderX(r: 60.0, x0: 0.0, x1: 120.0, segments: 48)
        tris.append(contentsOf: makeSolidCylinderX(r: 14.0, x0: 120.0, x1: 190.0, segments: 36))
        let mesh = makeMesh(triangles: tris)

        let report = GeometryInspector.measurePart(mesh: mesh, axisName: "auto", tabName: "Transmission")
        let plusX = report.faces.first { $0.face == "+X" }
        XCTAssertNotNil(plusX)
        XCTAssertEqual(plusX?.classification, "protruding_shaft")
        XCTAssertEqual(plusX?.planeCoordinate ?? 0, 190.0, accuracy: 0.5)
        XCTAssertEqual(plusX?.outerDiameterApprox ?? 0, 28.0, accuracy: 2.0)
        XCTAssertTrue(report.hints.contains { $0.contains("Protruding shaft faces +X") })
    }

    // MARK: - 2. run_geometry_script Safety & Read-Only STL Tests

    func testGeometryScriptRejectsDangerousCode() {
        let unsafeSamples = [
            "import subprocess\nprint(1)",
            "from socket import socket",
            "import urllib.request",
            "import shutil\nshutil.rmtree('/tmp/x')",
            "import os\nos.system('echo hi')",
            "import os\nos.remove('/tmp/x')",
            "open('evil.txt', 'w').write('x')",
            "from pathlib import Path\nPath('x').write_text('hi')",
            "eval('1+1')",
            "__import__('os')"
        ]
        for sample in unsafeSamples {
            let reason = GeometryScriptRunner.validateReadOnlyPython(sample)
            XCTAssertNotNil(reason, "Expected rejection for: \(sample)")
            let res = GeometryScriptRunner.run(code: sample, activeSTLPath: nil, assetsDirectory: nil)
            XCTAssertFalse(res.ok)
            XCTAssertNotNil(res.rejectedReason)
        }
    }

    func testGeometryScriptRuntimeReadOnlyBlocksIndirectOpenWrite() {
        let code = """
        mode = 'w'
        f = open('/tmp/aicad_should_never_write.txt', mode)
        f.write('nope')
        """
        let res = GeometryScriptRunner.run(code: code, activeSTLPath: nil, assetsDirectory: nil)
        XCTAssertFalse(res.ok)
        XCTAssertTrue(res.stderr.contains("PermissionError") || res.stderr.contains("Read-only"))
    }

    func testGeometryScriptReadsTemporaryBinarySTLAccurately() throws {
        let tris = makeSolidCylinderX(r: 15.0, x0: 10.0, x1: 70.0, segments: 24)
        let mesh = makeMesh(triangles: tris)
        guard let url = GeometryScriptRunner.writeTemporaryBinarySTL(mesh: mesh) else {
            XCTFail("Failed to write temporary binary STL")
            return
        }
        defer { try? FileManager.default.removeItem(at: url) }

        let script = """
        m = read_stl()
        print(json.dumps({
            'count': m['count'],
            'sizeX': round(m['bounds']['size'][0], 2),
            'sizeY': round(m['bounds']['size'][1], 2),
            'sizeZ': round(m['bounds']['size'][2], 2),
        }))
        """
        let res = GeometryScriptRunner.run(code: script, activeSTLPath: url.path, assetsDirectory: nil)
        XCTAssertTrue(res.ok, "Script failed: \(res.stderr)")
        XCTAssertFalse(res.timedOut)
        XCTAssertNil(res.rejectedReason)

        let data = try XCTUnwrap(res.stdout.data(using: .utf8))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["count"] as? Int, tris.count)
        XCTAssertEqual((json["sizeX"] as? Double) ?? 0, 60.0, accuracy: 0.2)
        XCTAssertEqual((json["sizeY"] as? Double) ?? 0, 30.0, accuracy: 0.5)
        XCTAssertEqual((json["sizeZ"] as? Double) ?? 0, 30.0, accuracy: 0.5)
    }

    // MARK: - 3. Action Parser Tests

    func testActionParserHandlesMeasurePartAndGeometryScript() {
        let reply = """
        Let me measure the bellhousing first.
        ```aicad-action
        {"action": "measure_part", "axis": "z", "stations": [10, 50.5, 110], "tab": "Bellhousing"}
        ```
        ```aicad-action
        {"action": "run_geometry_script", "code": "m = read_stl()\nprint(m['count'])"}
        ```
        """
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.count, 2)

        XCTAssertEqual(actions[0].action, "measure_part")
        XCTAssertEqual(actions[0].axis, "z")
        XCTAssertEqual(actions[0].stations ?? [], [10.0, 50.5, 110.0])
        XCTAssertEqual(actions[0].tab, "Bellhousing")
        XCTAssertTrue(actions[0].isInspectionToolAction)

        XCTAssertEqual(actions[1].action, "run_geometry_script")
        XCTAssertEqual(actions[1].code, "m = read_stl()\nprint(m['count'])")
        XCTAssertTrue(actions[1].isInspectionToolAction)
    }

    // MARK: - 4. Interruptible AI & Token Cancellation Safety

    @MainActor
    func testStopAIInvalidatesRunTokenAndResetsState() {
        let store = CADStore()
        let tokenA = UUID()
        store.aiRunToken = tokenA
        store.isSending = true
        store.activeStage = "Step 2/6 · Measuring geometry…"
        store.liveReasoning = "thinking..."
        store.liveReply = "partial..."
        store.activeAITask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }

        XCTAssertTrue(store.askingGrok)
        XCTAssertFalse(store.isRunStale(tokenA))

        store.stopAI(appendNote: true)

        XCTAssertFalse(store.isSending)
        XCTAssertFalse(store.askingGrok)
        XCTAssertTrue(store.activeStage.isEmpty)
        XCTAssertTrue(store.liveReasoning.isEmpty)
        XCTAssertTrue(store.liveReply.isEmpty)
        XCTAssertNil(store.activeAITask)
        XCTAssertNotEqual(store.aiRunToken, tokenA)
        XCTAssertTrue(store.isRunStale(tokenA))
        XCTAssertEqual(store.statusText, "AI stopped")
        XCTAssertEqual(store.messages.last?.text, "AI stopped.")
    }

    @MainActor
    func testAppendExternalAssistantMessageFormatsSender() {
        let store = CADStore()
        let beforeCount = store.messages.count
        store.appendExternalAssistantMessage(text: "Bellhousing flange verified at Z=0.", sender: "Grok Bot")
        XCTAssertEqual(store.messages.count, beforeCount + 1)
        XCTAssertEqual(store.messages.last?.role, .assistant)
        XCTAssertEqual(store.messages.last?.text, "**Grok Bot:**\nBellhousing flange verified at Z=0.")
    }

    // MARK: - 5. GrokBotBridge HMAC-SHA256 Signature Format

    func testGrokBotBridgeHMACSignatureFormatAndPayload() throws {
        let syntheticSecret = "test_synthetic_webhook_secret_12345"
        let timestamp = 1700000000
        let built = try GrokBotBridge.buildPayloadJSON(
            projectPath: "/tmp/example/demo.scad",
            projectName: "demo",
            activeTab: "Assembly",
            tabNames: ["Main", "Assembly"],
            prompt: "Check spline clearance",
            scadCode: "cube(10);",
            pins: [["label": "A", "color": "red", "x": 1.0, "y": 2.0, "z": 3.0]],
            recentMessages: [["role": "user", "text": "hello"]]
        )

        let header = GrokBotBridge.signatureHeader(for: built.string, secret: syntheticSecret, timestamp: timestamp)
        XCTAssertTrue(header.hasPrefix("t=1700000000,v1="))
        let hexPart = String(header.dropFirst("t=1700000000,v1=".count))
        XCTAssertEqual(hexPart.count, 64)
        XCTAssertTrue(hexPart.allSatisfy { "0123456789abcdef".contains($0) })

        // Verify exact match against independent CryptoKit HMAC-SHA256
        let expectedMAC = HMAC<SHA256>.authenticationCode(
            for: Data("\(timestamp).\(built.string)".utf8),
            using: SymmetricKey(data: Data(syntheticSecret.utf8))
        )
        let expectedHex = expectedMAC.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hexPart, expectedHex)

        // Verify JSON keys
        let decoded = try XCTUnwrap(try JSONSerialization.jsonObject(with: built.data) as? [String: Any])
        XCTAssertEqual(decoded["source"] as? String, "AIcad")
        XCTAssertEqual(decoded["projectName"] as? String, "demo")
        XCTAssertEqual(decoded["activeTab"] as? String, "Assembly")
        XCTAssertEqual(decoded["prompt"] as? String, "Check spline clearance")
    }
}
