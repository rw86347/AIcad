import XCTest
import Foundation
import simd
@testable import AIcad

final class MeshContactFeatureTests: XCTestCase {
    static let examples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Examples/motor_trans")

    static func loadNormalized(_ name: String, shift: SIMD3<Double>) throws -> STLMesh {
        let mesh = try STLParser.parse(Data(contentsOf: examples.appendingPathComponent(name)))
        var m = mesh
        func s(_ v: STLVector) -> STLVector { STLVector(x: v.x + Float(shift.x), y: v.y + Float(shift.y), z: v.z + Float(shift.z)) }
        m.triangles = mesh.triangles.map { t in var u = t; u.a = s(t.a); u.b = s(t.b); u.c = s(t.c); return u }
        m.bounds = STLParser.bounds(of: m.triangles)
        return m
    }

    static func box(min lo: SIMD3<Float>, max hi: SIMD3<Float>) -> STLMesh {
        let v: [SIMD3<Float>] = [
            SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z), SIMD3(hi.x, hi.y, lo.z), SIMD3(lo.x, hi.y, lo.z),
            SIMD3(lo.x, lo.y, hi.z), SIMD3(hi.x, lo.y, hi.z), SIMD3(hi.x, hi.y, hi.z), SIMD3(lo.x, hi.y, hi.z)
        ]
        let faces = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
        func vec(_ p: SIMD3<Float>) -> STLVector { STLVector(x: p.x, y: p.y, z: p.z) }
        let tris = faces.map { f in STLTriangle(normal: STLVector(x: 0, y: 0, z: 0), a: vec(v[f[0]]), b: vec(v[f[1]]), c: vec(v[f[2]])) }
        return STLMesh(triangles: tris, bounds: STLParser.bounds(of: tris), format: .binary)
    }

    func testSeparatedTouchingIntersecting() {
        let a = Self.box(min: SIMD3(0, 0, 0), max: SIMD3(10, 10, 10))
        let far = Self.box(min: SIMD3(0, 0, 19.52), max: SIMD3(10, 10, 29.52))
        let sep = MeshContactAnalyzer.analyze(meshA: a, meshB: far)
        XCTAssertEqual(sep.status, .separated)
        XCTAssertEqual(sep.minGapMm, 9.52, accuracy: 1e-3)
        XCTAssertEqual(sep.matingNormal.z, 1, accuracy: 1e-6)
        XCTAssertTrue(sep.summaryLine.contains("Separated by 9.52 mm along Z"), sep.summaryLine)

        let touch = Self.box(min: SIMD3(0, 0, 10), max: SIMD3(10, 10, 20))
        let t = MeshContactAnalyzer.analyze(meshA: a, meshB: touch)
        XCTAssertEqual(t.status, .touching, t.summaryLine)
        XCTAssertEqual(t.minGapMm, 0)
        XCTAssertEqual(t.contactCentroid.z, 10, accuracy: 1e-3)
        XCTAssertEqual(t.matingNormal.z, 1, accuracy: 1e-3)

        let near = Self.box(min: SIMD3(0, 0, 10.3), max: SIMD3(10, 10, 20))
        XCTAssertEqual(MeshContactAnalyzer.analyze(meshA: a, meshB: near).status, .touching)

        let overlap = Self.box(min: SIMD3(0, 0, 6.8), max: SIMD3(10, 10, 16.8))
        let o = MeshContactAnalyzer.analyze(meshA: a, meshB: overlap)
        XCTAssertEqual(o.status, .intersecting, o.summaryLine)
        XCTAssertEqual(o.penetrationDepthMm, 3.2, accuracy: 0.05)
        print("CONTACT separated:", sep.summaryLine)
        print("CONTACT touching:", t.summaryLine, t.contactMin, t.contactMax, t.closestPointA, t.closestPointB)
        print("CONTACT intersecting:", o.summaryLine)
    }

    func testRealMotorTransmissionContactAndContext() throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))
        // Rotate the transmission so its -Z mating face points toward the motor's -Y flange, then separate them along Y.
        let placement = MeshPlacement(translate: SIMD3(0, -40, 28.6), rotateDeg: SIMD3(90, 0, 0))
        let report = MeshContactAnalyzer.analyze(meshA: motor, meshB: trans, placementB: placement, nameA: "Main", nameB: "Transmission")
        print("REAL CONTACT:", report.summaryLine, "ms", report.computeMilliseconds, "normal", report.matingNormal)
        XCTAssertLessThan(report.computeMilliseconds, 15000)
        let motorFeatures = MeshFeatureAnalyzer.analyze(mesh: motor)
        let transFeatures = MeshFeatureAnalyzer.analyze(mesh: trans).transformed(by: placement)
        let text = report.contextText() + "\n" + motorFeatures.filtered(faceNormal: report.matingNormal).contextText(tabName: "Main") + "\n" + transFeatures.filtered(faceNormal: -report.matingNormal).contextText(tabName: "Transmission")
        print("CONTEXT:\n" + text)
        XCTAssertTrue(text.contains("Touch/Contact Report"))
        XCTAssertTrue(text.contains("hole diameter"))
        XCTAssertTrue(GrokService.systemPrompt.contains("Always use the exact measured Touch/Contact Report and Detected Holes/Bores from both tabs"))
    }

    func testPlacementTransformMovesPartB() {
        let a = Self.box(min: SIMD3(0, 0, 0), max: SIMD3(10, 10, 10))
        let b = Self.box(min: SIMD3(0, 0, 0), max: SIMD3(10, 10, 10))
        let r = MeshContactAnalyzer.analyze(meshA: a, meshB: b, placementB: MeshPlacement(translate: SIMD3(0, 15, 0)))
        XCTAssertEqual(r.status, .separated)
        XCTAssertEqual(r.minGapMm, 5, accuracy: 1e-3)
        XCTAssertEqual(r.matingNormal.y, 1, accuracy: 1e-6)
    }

    func testMotorFeatures() throws {
        let motor = try Self.loadNormalized("motor_nema23.stl", shift: SIMD3(-1172.1705, 83, -29.2238))
        let s = MeshFeatureAnalyzer.analyze(mesh: motor)
        print("MOTOR FEATURES\n" + s.contextText(tabName: "Main"))
        let holes = s.holes.filter { $0.faceNormal.y < -0.99 }
        XCTAssertEqual(holes.count, 4, "expected 4 motor mounting holes")
        for h in holes {
            XCTAssertEqual(h.diameterMm, 5.1, accuracy: 0.1)
            XCTAssertEqual(abs(h.center.x), 23.57, accuracy: 0.1)
            XCTAssertTrue(abs(h.center.z - 52.17) < 0.1 || abs(h.center.z - 5.03) < 0.1, "\(h.center)")
            XCTAssertEqual(h.center.y, -17.0, accuracy: 0.15)
        }
        XCTAssertTrue(s.bosses.contains { abs($0.diameterMm - 6.35) < 0.1 }, "shaft")
        XCTAssertTrue(s.bosses.contains { abs($0.diameterMm - 38.1) < 0.1 }, "pilot boss")
        XCTAssertTrue(s.boltCircles.contains { $0.holeCount == 4 && abs($0.pitchCircleDiameterMm - 66.67) < 0.2 })
    }

    func testTransmissionFeatures() throws {
        let trans = try Self.loadNormalized("transmission_planetary_housing.stl", shift: SIMD3(0, 0, 1.75))
        let s = MeshFeatureAnalyzer.analyze(mesh: trans)
        print("TRANSMISSION FEATURES\n" + s.contextText(tabName: "Transmission"))
        let holes = s.holes.filter { $0.faceNormal.z < -0.99 }
        XCTAssertEqual(holes.count, 5, "expected 5 mounting-ear holes on the bottom face")
        for h in holes { XCTAssertEqual(h.diameterMm, 3.25, accuracy: 0.1) }
        XCTAssertTrue(s.bores.contains { abs($0.diameterMm - 51.0) < 0.2 }, "central bore")
        XCTAssertTrue(s.boltCircles.contains { $0.holeCount == 5 && abs($0.pitchCircleDiameterMm - 66.0) < 0.3 })
        print("TRANSMISSION ms", s.computeMilliseconds)
    }
}
