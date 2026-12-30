import XCTest
import AppKit
import simd
@testable import AIcad

final class SplineAndPinNudgeTests: XCTestCase {
    func testPinKeyboardStepSizesAndAxisLocks() throws {
        // Step sizes: default 1.0, Shift 5.0, Option 0.2, Cmd/Ctrl 0.1
        XCTAssertEqual(PinKeyboard.stepSize(modifiers: []), 1.0, accuracy: 1e-9)
        XCTAssertEqual(PinKeyboard.stepSize(modifiers: [.shift]), 5.0, accuracy: 1e-9)
        XCTAssertEqual(PinKeyboard.stepSize(modifiers: [.option]), 0.2, accuracy: 1e-9)
        XCTAssertEqual(PinKeyboard.stepSize(modifiers: [.command]), 0.1, accuracy: 1e-9)

        // Free mode
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.right, modifiers: [], axisLock: .free), SIMD3(1, 0, 0))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.left, modifiers: [.shift], axisLock: .free), SIMD3(-5, 0, 0))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.up, modifiers: [.option], axisLock: .free), SIMD3(0, 0.2, 0))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.pageUp, modifiers: [], axisLock: .free), SIMD3(0, 0, 1))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.pageDown, modifiers: [.shift], axisLock: .free), SIMD3(0, 0, -5))

        // X lock
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.up, modifiers: [], axisLock: .x), SIMD3(1, 0, 0))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.down, modifiers: [.option], axisLock: .x), SIMD3(-0.2, 0, 0))

        // Y lock
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.right, modifiers: [.shift], axisLock: .y), SIMD3(0, 5, 0))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.left, modifiers: [], axisLock: .y), SIMD3(0, -1, 0))

        // Z lock
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.up, modifiers: [.option], axisLock: .z), SIMD3(0, 0, 0.2))
        XCTAssertEqual(PinKeyboard.delta(keyCode: OverlayKeyboard.left, modifiers: [], axisLock: .z), SIMD3(0, 0, -1))

        // Non-arrow key returns nil
        XCTAssertNil(PinKeyboard.delta(keyCode: 0, modifiers: [], axisLock: .free))
    }

    @MainActor
    func testNudgeSurfacePinRespectsAxisLockAndDonePreservesExactCoordinates() async throws {
        let store = CADStore()
        store.pinPlacementMode = true
        store.setPendingPin(openSCAD: SIMD3(10.0, 20.0, 30.0), normal: SIMD3(0, 0, 1), label: "Spline tip", color: "red")
        XCTAssertEqual(store.pendingPin?.floating, false)

        // Nudge with X axis lock — Y and Z deltas must be filtered out
        store.pinAxisLock = .x
        store.nudgePendingPin(dx: 2.5, dy: 9.0, dz: -4.0)
        let afterX = try XCTUnwrap(store.pendingPin)
        XCTAssertEqual(afterX.x, 12.5, accuracy: 1e-6)
        XCTAssertEqual(afterX.y, 20.0, accuracy: 1e-6)
        XCTAssertEqual(afterX.z, 30.0, accuracy: 1e-6)
        XCTAssertTrue(afterX.floating, "Manually nudged pin must become floating so it never snaps back to a wall")

        // Switch to Z lock and nudge
        store.pinAxisLock = .z
        store.nudgePendingPin(dx: 5.0, dy: 5.0, dz: -0.2)
        let afterZ = try XCTUnwrap(store.pendingPin)
        XCTAssertEqual(afterZ.x, 12.5, accuracy: 1e-6)
        XCTAssertEqual(afterZ.y, 20.0, accuracy: 1e-6)
        XCTAssertEqual(afterZ.z, 29.8, accuracy: 1e-6)

        // Confirm with Done ✓ (sendToGrok: false) — must preserve exact nudged coordinates and reset lock
        await store.confirmPendingPin(sendToGrok: false)
        XCTAssertNil(store.pendingPin)
        XCTAssertEqual(store.pinAxisLock, .free)
        let committed = try XCTUnwrap(store.pins.last)
        XCTAssertEqual(committed.x, 12.5, accuracy: 1e-6)
        XCTAssertEqual(committed.y, 20.0, accuracy: 1e-6)
        XCTAssertEqual(committed.z, 29.8, accuracy: 1e-6)
        XCTAssertTrue(committed.floating)
    }

    func testParseFindSplineAction() throws {
        let fence = String(repeating: String(UnicodeScalar(96)), count: 3)
        let reply = fence + "aicad-action\n" + #"{"action":"find_spline","tab":"Transmission"}"# + "\n" + fence
        let action = try XCTUnwrap(AIcadActionParser.parse(from: reply).first)
        XCTAssertEqual(action.action, "find_spline")
        XCTAssertEqual(action.tab, "Transmission")
        XCTAssertTrue(action.descriptiveMessage().contains("CT-scanning"))
        XCTAssertTrue(CADStore.shouldAutoRunSplineScan(
            userPrompt: "find the center point of the spline from the transmission",
            assistantReply: "Scanning the transmission for the spline to locate its exact center point (tip)."
        ))
        XCTAssertFalse(CADStore.shouldAutoRunSplineScan(
            userPrompt: "make a coffee mug",
            assistantReply: "Scanning the options for you."
        ))
    }

    func testFindSplineOnRealFordT5TransmissionSTL() throws {
        let stlPath = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Examples/ev_pair_1/assets/transmission_t5_manual.stl")
            .path
        guard FileManager.default.fileExists(atPath: stlPath) else {
            throw XCTSkip("Ford T5 STL not found at \(stlPath)")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: stlPath))
        let mesh = try STLParser.parse(data)

        let t0 = Date()
        let result = SplineFinder.detect(in: mesh)
        let elapsed = Date().timeIntervalSince(t0)
        print(String(format: "T5 SplineFinder elapsed: %.2fs | %@", elapsed, result.summary))
        print("T5 tipCenter:", result.tipCenter, "start:", result.splineStartCenter ?? [], "end:", result.splineEndCenter ?? [])
        print("T5 bounds X:", mesh.bounds.minX, "..", mesh.bounds.maxX, "Y:", mesh.bounds.minY, "..", mesh.bounds.maxY, "Z:", mesh.bounds.minZ, "..", mesh.bounds.maxZ)

        XCTAssertTrue(result.found, "Should detect the Ford T5 input spline")
        XCTAssertEqual(result.kind, "maleSpline")
        XCTAssertEqual(result.toothCount, 10)
        XCTAssertEqual(result.axisName, "+X")
        XCTAssertEqual(result.majorDiameter, 28.2, accuracy: 1.5)
        XCTAssertEqual(result.minorDiameter, 20.3, accuracy: 1.5)
        XCTAssertEqual(result.tipCenter.count, 3)
        // Tip must lie right at the protruding +X shaft end (around X ~ 336..350 mm, Y ~ -4.5 mm, Z ~ 156.4 mm)
        XCTAssertGreaterThan(result.tipCenter[0], Double(mesh.bounds.maxX) - 18.0)
        XCTAssertLessThanOrEqual(result.tipCenter[0], Double(mesh.bounds.maxX) + 0.5)
        XCTAssertEqual(result.tipCenter[1], -4.5, accuracy: 1.5)
        XCTAssertEqual(result.tipCenter[2], 156.4, accuracy: 1.5)
        // Also verify ModelCoordinates maps tipCenter cleanly inside the geometry bounds
        let placement = ModelCoordinates.Placement.from(bounds: mesh.bounds)
        let local = ModelCoordinates.geometryLocal(
            fromOpenSCAD: SIMD3(result.tipCenter[0], result.tipCenter[1], result.tipCenter[2]),
            placement: placement
        )
        XCTAssertGreaterThan(local.x, Double(mesh.bounds.sizeX) * 0.44)
    }
}
