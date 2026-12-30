import XCTest
import Foundation
import SceneKit
import simd
@testable import AIcad

final class PlacePinTests: XCTestCase {
    private func fence(_ json: String) -> String {
        let fence = String(repeating: String(UnicodeScalar(96)), count: 3)
        return fence + "aicad-action\n" + json + "\n" + fence
    }

    private func point(_ x: Float, _ y: Float, _ z: Float) -> STLVector {
        STLVector(x: x, y: y, z: z)
    }

    private func box() -> STLMesh {
        var triangles: [STLTriangle] = []
        func face(_ a: STLVector, _ b: STLVector, _ c: STLVector, _ d: STLVector, _ n: STLVector) {
            triangles.append(STLTriangle(normal: n, a: a, b: b, c: c))
            triangles.append(STLTriangle(normal: n, a: a, b: c, c: d))
        }
        face(point(-10, -10, -10), point(10, -10, -10), point(10, 10, -10), point(-10, 10, -10), point(0, 0, -1))
        // The implementation uses each triangle's stored normal to orient its surface.
        face(point(-10, -10, 10), point(10, -10, 10), point(10, 10, 10), point(-10, 10, 10), point(0, 0, 1))
        face(point(-10, -10, -10), point(10, -10, -10), point(10, -10, 10), point(-10, -10, 10), point(0, -1, 0))
        face(point(-10, 10, -10), point(10, 10, -10), point(10, 10, 10), point(-10, 10, 10), point(0, 1, 0))
        face(point(-10, -10, -10), point(-10, 10, -10), point(-10, 10, 10), point(-10, -10, 10), point(-1, 0, 0))
        face(point(10, -10, -10), point(10, 10, -10), point(10, 10, 10), point(10, -10, 10), point(1, 0, 0))
        return STLMesh(triangles: triangles, bounds: STLBounds(minX: -10, minY: -10, minZ: -10, maxX: 10, maxY: 10, maxZ: 10), format: .binary)
    }

    func testParsePlacePinCoordinatesAndPositionArray() throws {
        let a = try XCTUnwrap(AIcadActionParser.parse(from: fence(
            #"{"action":"place_pin","label":"Motor center","color":"green","x":0,"y":-37.6,"z":28.6,"prompt":"Check this point."}"#
        )).first)
        XCTAssertEqual(a.action, "place_pin")
        XCTAssertEqual(a.label, "Motor center")
        XCTAssertEqual(a.color, "green")
        XCTAssertEqual(a.x, 0)
        XCTAssertEqual(a.y, -37.6)
        XCTAssertEqual(a.z, 28.6)
        XCTAssertNil(a.snap_to_surface)
        XCTAssertEqual(a.prompt, "Check this point.")

        let b = try XCTUnwrap(AIcadActionParser.parse(from: fence(
            #"{"action":"place_pin","label":"Bore center","position":[1.25,-2.5,3.75],"snap_to_surface":false}"#
        )).first)
        XCTAssertEqual(b.x, 1.25)
        XCTAssertEqual(b.y, -2.5)
        XCTAssertEqual(b.z, 3.75)
        XCTAssertEqual(b.snap_to_surface, false)
        XCTAssertEqual(LaserColor.normalize(b.color), "red")

        let invalid = try XCTUnwrap(AIcadActionParser.parse(from: fence(
            #"{"action":"place_pin","position":[1,2]}"#
        )).first)
        XCTAssertNil(invalid.pinCoordinates)
    }

    func testNearestSurfacePointSnapsInteriorAndExteriorPoints() throws {
        let mesh = box()
        let cases: [(STLVector, STLVector, STLVector)] = [
            (point(2, 3, 8), point(2, 3, 10), point(0, 0, 1)),
            (point(2, 3, 15), point(2, 3, 10), point(0, 0, 1)),
            (point(1, -8, 2), point(1, -10, 2), point(0, -1, 0)),
            (point(1, 14, 2), point(1, 10, 2), point(0, 1, 0)),
            (point(-12, 1, 2), point(-10, 1, 2), point(-1, 0, 0)),
            (point(9, 1, 2), point(10, 1, 2), point(1, 0, 0)),
            (point(1, 2, -13), point(1, 2, -10), point(0, 0, -1))
        ]
        for (target, expected, normal) in cases {
            let hit = try XCTUnwrap(mesh.nearestSurfacePoint(to: target))
            XCTAssertEqual(hit.point.x, expected.x, accuracy: 0.0001)
            XCTAssertEqual(hit.point.y, expected.y, accuracy: 0.0001)
            XCTAssertEqual(hit.point.z, expected.z, accuracy: 0.0001)
            XCTAssertEqual(hit.normal.x, normal.x, accuracy: 0.0001)
            XCTAssertEqual(hit.normal.y, normal.y, accuracy: 0.0001)
            XCTAssertEqual(hit.normal.z, normal.z, accuracy: 0.0001)
        }

        let corner = try XCTUnwrap(mesh.nearestSurfacePoint(to: point(13, 14, 15)))
        XCTAssertEqual(corner.point, point(10, 10, 10))

        var windingOnly = mesh
        windingOnly.triangles = [STLTriangle(normal: point(0, 0, 0), a: point(0, 0, 0), b: point(10, 0, 0), c: point(0, 10, 0))]
        let edge = try XCTUnwrap(windingOnly.nearestSurfacePoint(to: point(10, 10, 3)))
        XCTAssertEqual(edge.point.x, 5, accuracy: 0.0001)
        XCTAssertEqual(edge.point.y, 5, accuracy: 0.0001)
        XCTAssertEqual(edge.point.z, 0, accuracy: 0.0001)
        XCTAssertEqual(edge.normal, point(0, 0, 1))

        windingOnly.triangles = []
        XCTAssertNil(windingOnly.nearestSurfacePoint(to: point(0, 0, 0)))
    }

    func testEmptyAssistantReplyDescribesAction() {
        let placed = AIcadActionParser.displayText(from: fence(
            #"{"action":"place_pin","label":"Motor center","x":0,"y":-37.6,"z":28.6}"#
        ))
        XCTAssertEqual(placed, "I placed a red laser dot (Motor center) at (0.00, -37.60, 28.60) mm for you to review—drag it if needed, then click Done ✓.")

        let requested = AIcadActionParser.displayText(from: fence(
            #"{"action":"request_pin","prompt":"Click the edge you want to mark."}"#
        ))
        XCTAssertEqual(requested, "Click the edge you want to mark.")

        let overlay = AIcadActionParser.displayText(from: fence(
            #"{"action":"overlay_tab","tab":"Transmission","color":"orange","translate":[0,0,10]}"#
        ))
        XCTAssertTrue(overlay.contains("Transmission"))
        XCTAssertTrue(overlay.contains("orange"))
        for text in [placed, requested, overlay] {
            XCTAssertFalse(text.contains("(action requested)"))
        }
        XCTAssertEqual(AIcadActionParser.displayText(from: "Here is the point.\n" + fence(#"{"action":"place_pin","x":0,"y":0,"z":0}"#)), "Here is the point.")
    }

    @MainActor
    func testProposedPinsEnterPendingReviewAndPreserveFloatingCoordinates() throws {
        let previous = CADStore.shared
        let defaults = UserDefaults.standard
        let oldBell = defaults.object(forKey: SoundNotifier.defaultsKey)
        defaults.set(false, forKey: SoundNotifier.defaultsKey)
        defer {
            CADStore.shared = previous
            if let oldBell { defaults.set(oldBell, forKey: SoundNotifier.defaultsKey) }
            else { defaults.removeObject(forKey: SoundNotifier.defaultsKey) }
        }

        let store = CADStore()
        store.mesh = box()
        let surfaceText = fence(#"{"action":"place_pin","label":"Top center","color":"cyan","x":1,"y":2,"z":8}"#)
        XCTAssertTrue(store.assistantMessage(for: surfaceText).contains("(1.00, 2.00, 10.00) mm"))
        XCTAssertTrue(store.handleActions(in: surfaceText, appliedCode: false))
        let surface = try XCTUnwrap(store.pendingPin)
        XCTAssertEqual(surface.z, 10)
        XCTAssertEqual(surface.normalZ, 1)
        XCTAssertFalse(surface.floating)
        XCTAssertTrue(store.pinPlacementMode)
        XCTAssertEqual(store.laserColor, "cyan")
        XCTAssertTrue(store.pins.isEmpty)

        let floatingText = fence(#"{"action":"place_pin","label":"Bore center","position":[0.125,-0.25,9.875],"snap_to_surface":false}"#)
        XCTAssertTrue(store.handleActions(in: floatingText, appliedCode: false))
        let floating = try XCTUnwrap(store.pendingPin)
        XCTAssertEqual(floating.x, 0.125)
        XCTAssertEqual(floating.y, -0.25)
        XCTAssertEqual(floating.z, 9.875)
        XCTAssertTrue(floating.floating)
        XCTAssertTrue(store.pins.isEmpty)
        XCTAssertEqual(store.pinPrompt, "Grok placed a red laser dot (Bore center) — drag to adjust or click Done ✓")

        store.nudgePendingFloatingPin(dx: 1, dy: -2, dz: 3)
        let moved = try XCTUnwrap(store.pendingPin)
        XCTAssertEqual(moved.x, 1.125)
        XCTAssertEqual(moved.y, -2.25)
        XCTAssertEqual(moved.z, 12.875)
        XCTAssertTrue(moved.floating)

        let node = LaserDotRenderer.makeNode(for: moved, placement: store.placement, modelRadius: 40, mesh: store.mesh)
        let reticle = try XCTUnwrap(node.childNode(withName: "laser-floating-reticle", recursively: false))
        XCTAssertTrue(reticle.childNode(withName: "laser-core", recursively: true)?.geometry is SCNSphere)
        XCTAssertTrue(reticle.childNode(withName: "laser-halo", recursively: true)?.geometry is SCNSphere)
        for axis in ["x", "y", "z"] {
            XCTAssertNotNil(reticle.childNode(withName: "laser-crosshair-" + axis, recursively: true))
        }
        XCTAssertNotNil(reticle.childNode(withName: "laser-ring", recursively: true))

        let surfaceNode = LaserDotRenderer.makeNode(for: surface, placement: store.placement, modelRadius: 40, mesh: store.mesh)
        XCTAssertNil(surfaceNode.childNode(withName: "laser-floating-reticle", recursively: true))

        store.cancelPinMode()
        XCTAssertNil(store.pendingPin)
        XCTAssertFalse(store.pinPlacementMode)
        XCTAssertTrue(store.pins.isEmpty)
    }

    func testFloatingPinPersistenceAndLegacyDefault() throws {
        let pin = PinPoint(label: "Bore center", x: 0, y: 0, z: 5, floating: true)
        let data = try JSONEncoder().encode(pin)
        XCTAssertEqual(try JSONDecoder().decode(PinPoint.self, from: data), pin)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "floating")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        XCTAssertFalse(try JSONDecoder().decode(PinPoint.self, from: legacy).floating)
    }

    func testFloatingDragIntersectsCameraFacingPlane() throws {
        let hit = try XCTUnwrap(FloatingPinGeometry.intersection(
            origin: SIMD3<Double>(3, -20, 4),
            direction: SIMD3<Double>(0, 1, 0),
            planePoint: SIMD3<Double>(0, 2, 0),
            planeNormal: SIMD3<Double>(0, 1, 0)
        ))
        XCTAssertEqual(hit, SIMD3<Double>(3, 2, 4))
    }
}
