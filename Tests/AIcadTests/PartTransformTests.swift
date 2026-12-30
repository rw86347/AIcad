import XCTest
import simd
@testable import AIcad

final class PartTransformTests: XCTestCase {
    let assembly = """
    $fn = 64;
    use <parts/transmission.scad>;
    use <parts/bellhousing.scad>;
    color("orange") transmission();
    color("silver") translate([376.42, -4.64, 156.12]) rotate([0, 180, 0]) scale(120) bellhousing();
    """

    func testModesAxesAndSteps() {
        XCTAssertEqual(PartTransformMode.allCases.map(\.title), ["Slide", "Rotate", "Resize"])
        XCTAssertEqual(PartAxis.allCases.map(\.title), ["Free", "X", "Y", "Z"])
        XCTAssertEqual(PartTransformMath.slideStep(shift: false, option: false, command: false, control: false), 1.0)
        XCTAssertEqual(PartTransformMath.slideStep(shift: true, option: false, command: false, control: false), 5.0)
        XCTAssertEqual(PartTransformMath.slideStep(shift: false, option: true, command: false, control: false), 0.2)
        XCTAssertEqual(PartTransformMath.slideStep(shift: false, option: false, command: true, control: false), 0.1)
        XCTAssertEqual(PartTransformMath.slideStep(shift: true, option: false, command: false, control: true), 0.1)
        XCTAssertEqual(PartTransformMath.rotateStep(shift: false, option: false, command: false, control: false), 5)
        XCTAssertEqual(PartTransformMath.rotateStep(shift: true, option: false, command: false, control: false), 15)
        XCTAssertEqual(PartTransformMath.rotateStep(shift: false, option: true, command: false, control: false), 1)
        XCTAssertEqual(PartTransformMath.rotateStep(shift: false, option: false, command: true, control: false), 90)
        XCTAssertEqual(PartTransformMath.resizeFactor(grow: true, shift: false, option: false, command: false, control: false), 1.05, accuracy: 1e-12)
        XCTAssertEqual(PartTransformMath.resizeFactor(grow: true, shift: true, option: false, command: false, control: false), 1.10, accuracy: 1e-12)
        XCTAssertEqual(PartTransformMath.resizeFactor(grow: true, shift: false, option: true, command: false, control: false), 1.01, accuracy: 1e-12)
        XCTAssertEqual(PartTransformMath.resizeFactor(grow: true, shift: false, option: false, command: true, control: false), 1.005, accuracy: 1e-12)
        let shrink = PartTransformMath.resizeFactor(grow: false, shift: false, option: false, command: false, control: false)
        XCTAssertEqual(shrink * 1.05, 1, accuracy: 1e-12)
    }

    func testKeyboardPriority() {
        XCTAssertEqual(KeyboardRouter.target(laserDotActive: true, overlayPresent: true, partSelected: true), .laserDot)
        XCTAssertEqual(KeyboardRouter.target(laserDotActive: false, overlayPresent: true, partSelected: true), .overlay)
        XCTAssertEqual(KeyboardRouter.target(laserDotActive: false, overlayPresent: false, partSelected: true), .selectedPart)
        XCTAssertEqual(KeyboardRouter.target(laserDotActive: false, overlayPresent: false, partSelected: false), .none)
    }

    func testCenterPivotKeepsCenterAndRotatesInPlace() {
        let c = SIMD3<Double>(120, -30, 45)
        var t = PartTransformOverride()
        t.rz = 90
        let m = PartTransformMath.delta(t, center: c)
        let movedCenter = m.apply(c)
        XCTAssertEqual(movedCenter.x, c.x, accuracy: 1e-9)
        XCTAssertEqual(movedCenter.y, c.y, accuracy: 1e-9)
        XCTAssertEqual(movedCenter.z, c.z, accuracy: 1e-9)
        // Point 10 mm along +X from center goes to +Y.
        let p = m.apply(c + SIMD3(10, 0, 0))
        XCTAssertEqual(p.x, c.x, accuracy: 1e-9)
        XCTAssertEqual(p.y, c.y + 10, accuracy: 1e-9)

        var s = PartTransformOverride()
        s.scale = 2
        let sm = PartTransformMath.delta(s, center: c)
        let q = sm.apply(c + SIMD3(3, 4, 5))
        XCTAssertEqual(q.x, c.x + 6, accuracy: 1e-9)
        XCTAssertEqual(q.y, c.y + 8, accuracy: 1e-9)
        XCTAssertEqual(q.z, c.z + 10, accuracy: 1e-9)

        var d = PartTransformOverride()
        d.dx = 12; d.dz = -5
        let dm = PartTransformMath.delta(d, center: c)
        let r = dm.apply(SIMD3(1, 2, 3))
        XCTAssertEqual(r.x, 13, accuracy: 1e-9)
        XCTAssertEqual(r.y, 2, accuracy: 1e-9)
        XCTAssertEqual(r.z, -2, accuracy: 1e-9)
    }

    func testOpenSCADRotationOrderMatchesRzRyRx() {
        let m = Affine4.rotation(rx: 90, ry: 0, rz: 0)
        let p = m.apply(SIMD3(0, 1, 0))
        XCTAssertEqual(p.z, 1, accuracy: 1e-9)
        let my = Affine4.rotation(rx: 0, ry: 90, rz: 0)
        let q = my.apply(SIMD3(0, 0, 1))
        XCTAssertEqual(q.x, 1, accuracy: 1e-9)
    }

    func testPartSpansFindAssemblyParts() {
        let spans = PartTransformCode.partSpans(source: assembly)
        XCTAssertEqual(spans.spans.count, 2)
        let second = String(spans.chars[spans.spans[1].start..<spans.spans[1].end])
        XCTAssertTrue(second.contains("bellhousing()"))
        XCTAssertFalse(second.contains("transmission()"))
    }

    func testModuleCallAssemblyAndComments() {
        let src = """
        use <transmission.scad>;
        module assembly() {
            // transmission part
            color("orange") transmission();
            /* bell */
            color("silver") bellhousing();
        }
        assembly();
        """
        let spans = PartTransformCode.partSpans(source: src)
        XCTAssertEqual(spans.spans.count, 2)
        var t = PartTransformOverride(); t.dy = 3
        let delta = PartTransformMath.delta(t, center: SIMD3(0, 0, 0))
        let out = PartTransformCode.applying(delta: delta, toPartAt: 1, key: "bellhousing", source: src)!
        XCTAssertTrue(out.contains("// transmission part"))
        XCTAssertTrue(out.contains("aicad-part-transform:bellhousing"))
        XCTAssertEqual(PartTransformCode.partSpans(source: out).spans.count, 2)
    }

    func testWrapAndUpdateIsIdempotentAndComposable() {
        var t = PartTransformOverride(); t.dx = 10
        let c0 = SIMD3<Double>(5, 5, 5)
        let d1 = PartTransformMath.delta(t, center: c0)
        let once = PartTransformCode.applying(delta: d1, toPartAt: 1, key: "bellhousing", source: assembly)!
        XCTAssertEqual(once.components(separatedBy: "aicad-part-transform:bellhousing").count - 1, 1)
        XCTAssertTrue(once.contains("multmatrix("))
        XCTAssertTrue(once.contains("color(\"orange\") transmission();"))
        XCTAssertEqual(PartTransformCode.partSpans(source: once).spans.count, 2)

        // Second apply: rotate 90 about Z around the new center (old center + 10 in X).
        var r = PartTransformOverride(); r.rz = 90
        let c1 = c0 + SIMD3(10, 0, 0)
        let d2 = PartTransformMath.delta(r, center: c1)
        let twice = PartTransformCode.applying(delta: d2, toPartAt: 1, key: "bellhousing", source: once)!
        XCTAssertEqual(twice.components(separatedBy: "aicad-part-transform:bellhousing").count - 1, 1, "wrapper must be updated, not nested")
        XCTAssertEqual(twice.components(separatedBy: "multmatrix(").count - 1, 1)
        XCTAssertEqual(PartTransformCode.partSpans(source: twice).spans.count, 2)

        // Composed matrix stored in marker equals d2 * d1.
        let spans = PartTransformCode.partSpans(source: twice)
        let w = PartTransformCode.existingWrapper(at: spans.spans[1], c: spans.chars, blank: spans.blank)!
        let expected = d2 * d1
        for i in 0..<16 { XCTAssertEqual(w.matrix.m[i], expected.m[i], accuracy: 1e-9) }
        let inner = String(spans.chars[w.inner.start..<w.inner.end])
        XCTAssertTrue(inner.hasPrefix("color(\"silver\")"))
        XCTAssertTrue(inner.hasSuffix("bellhousing();"))

        // A point transformed by the composed matrix equals sequential application.
        let p = SIMD3<Double>(7, 9, 1)
        let seq = d2.apply(d1.apply(p))
        let comp = w.matrix.apply(p)
        XCTAssertEqual(seq.x, comp.x, accuracy: 1e-9)
        XCTAssertEqual(seq.y, comp.y, accuracy: 1e-9)
        XCTAssertEqual(seq.z, comp.z, accuracy: 1e-9)

        // Applying the inverse returns to the original statement (identity removes wrapper).
        // inverse of pure translation:
        var back = PartTransformOverride(); back.dx = -10
        let inv1 = PartTransformMath.delta(back, center: c1)
        var unrot = PartTransformOverride(); unrot.rz = -90
        let invRot = PartTransformMath.delta(unrot, center: c1)
        let inverse: Affine4 = inv1 * invRot
        let restored = PartTransformCode.applying(delta: inverse, toPartAt: 1, key: "bellhousing", source: twice)!
        XCTAssertFalse(restored.contains("aicad-part-transform"))
        XCTAssertEqual(restored.trimmingCharacters(in: .whitespacesAndNewlines), assembly.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testMultmatrixMatchesOpenSCADRender() throws {
        // Verify the emitted multmatrix produces the same geometry as the center-pivot formula.
        let candidates = ["/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD", "/opt/homebrew/bin/openscad", "/usr/local/bin/openscad"]
        guard let bin = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("OpenSCAD not installed")
        }
        let c = SIMD3<Double>(10, 0, 5)
        var t = PartTransformOverride()
        t.rz = 90; t.dx = 4; t.scale = 2
        let delta = PartTransformMath.delta(t, center: c)
        let base = "translate([5, -2, 0]) cube([10, 4, 10]);\n"
        guard let wrapped = PartTransformCode.applying(delta: delta, toPartAt: 0, key: "cube", source: base) else {
            return XCTFail("wrap failed")
        }
        let formula = "translate([\(c.x + t.dx), \(c.y), \(c.z)]) rotate([0, 0, 90]) scale(2) translate([\(-c.x), \(-c.y), \(-c.z)]) { \(base) }\n"
        func bounds(_ code: String) throws -> [Double] {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let inURL = dir.appendingPathComponent("a.scad")
            let outURL = dir.appendingPathComponent("a.stl")
            try code.write(to: inURL, atomically: true, encoding: .utf8)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["-o", outURL.path, inURL.path]
            p.standardError = Pipe(); p.standardOutput = Pipe()
            try p.run(); p.waitUntilExit()
            let mesh = try STLParser.parse(try Data(contentsOf: outURL))
            let b = mesh.bounds
            return [Double(b.minX), Double(b.minY), Double(b.minZ), Double(b.maxX), Double(b.maxY), Double(b.maxZ)]
        }
        let a = try bounds(wrapped)
        let f = try bounds(formula)
        for i in 0..<6 { XCTAssertEqual(a[i], f[i], accuracy: 1e-3, "bounds component \(i)") }
        // Expected: cube x 5..15, y -2..2, z 0..10 -> rotate 90 about Z around (10,0): x 8..12, y -5..5, z 0..10, then +4 X: x 12..16
        XCTAssertEqual(a[0], 10, accuracy: 1e-3)
        XCTAssertEqual(a[3], 18, accuracy: 1e-3)
        XCTAssertEqual(a[1], -10, accuracy: 1e-3)
        XCTAssertEqual(a[4], 10, accuracy: 1e-3)
    }

    @MainActor
    func testStoreSelectionModesVisibilityAndUndoSnapshot() async {
        let store = CADStore()
        store.partTransformMode = .slide
        store.setPartTransformMode(.rotate)
        XCTAssertEqual(store.partTransformMode, .rotate)
        XCTAssertEqual(store.partTransformAxis, .z, "rotate mode defaults to an axis, not Free")
        store.setPartTransformAxis(.x)
        XCTAssertEqual(store.partTransformAxis, .x)
        store.setPartTransformMode(.slide)
        store.setPartTransformAxis(.free)
        XCTAssertEqual(store.partTransformAxis, .free)

        store.hiddenPartIDs.insert("part:1")
        XCTAssertTrue(store.isPartHidden("part:1"))
        // Entering / leaving laser dot mode must not lose hidden state.
        store.pinPlacementMode = true
        XCTAssertTrue(store.isPartHidden("part:1"))
        store.pinPlacementMode = false
        XCTAssertTrue(store.isPartHidden("part:1"))
        store.showAllParts()
        XCTAssertFalse(store.isPartHidden("part:1"))
        let report = store.partTransformReport()
        XCTAssertEqual(report["mode"] as? String, "slide")
        XCTAssertNotNil(report["hiddenParts"])
    }
}
