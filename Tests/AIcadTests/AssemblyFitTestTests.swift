import XCTest
import simd
@testable import AIcad

final class AssemblyFitTestTests: XCTestCase {

    // MARK: - Synthetic Closed Mesh Builders (Watertight Triangulated Solids along X axis)

    private func makeCylinderX(
        x0: Double,
        x1: Double,
        radius: Double,
        cy: Double = 0,
        cz: Double = 0,
        segments: Int = 48
    ) -> STLMesh {
        var tris: [STLTriangle] = []
        let twoPi = 2.0 * Double.pi
        for i in 0..<segments {
            let a0 = twoPi * Double(i) / Double(segments)
            let a1 = twoPi * Double((i + 1) % segments) / Double(segments)
            let p00 = v(x0, cy + radius * cos(a0), cz + radius * sin(a0))
            let p01 = v(x0, cy + radius * cos(a1), cz + radius * sin(a1))
            let p10 = v(x1, cy + radius * cos(a0), cz + radius * sin(a0))
            let p11 = v(x1, cy + radius * cos(a1), cz + radius * sin(a1))
            let c0 = v(x0, cy, cz)
            let c1 = v(x1, cy, cz)
            tris.append(tri(p00, p10, p11))
            tris.append(tri(p00, p11, p01))
            tris.append(tri(c0, p01, p00))
            tris.append(tri(c1, p10, p11))
        }
        return makeMesh(tris)
    }

    private func makeHollowTubeX(
        x0: Double,
        x1: Double,
        innerRadius: Double,
        outerRadius: Double,
        cy: Double = 0,
        cz: Double = 0,
        segments: Int = 48
    ) -> STLMesh {
        var tris: [STLTriangle] = []
        let twoPi = 2.0 * Double.pi
        for i in 0..<segments {
            let a0 = twoPi * Double(i) / Double(segments)
            let a1 = twoPi * Double((i + 1) % segments) / Double(segments)
            let o00 = v(x0, cy + outerRadius * cos(a0), cz + outerRadius * sin(a0))
            let o01 = v(x0, cy + outerRadius * cos(a1), cz + outerRadius * sin(a1))
            let o10 = v(x1, cy + outerRadius * cos(a0), cz + outerRadius * sin(a0))
            let o11 = v(x1, cy + outerRadius * cos(a1), cz + outerRadius * sin(a1))

            let i00 = v(x0, cy + innerRadius * cos(a0), cz + innerRadius * sin(a0))
            let i01 = v(x0, cy + innerRadius * cos(a1), cz + innerRadius * sin(a1))
            let i10 = v(x1, cy + innerRadius * cos(a0), cz + innerRadius * sin(a0))
            let i11 = v(x1, cy + innerRadius * cos(a1), cz + innerRadius * sin(a1))

            tris.append(tri(o00, o10, o11))
            tris.append(tri(o00, o11, o01))
            tris.append(tri(i00, i11, i10))
            tris.append(tri(i00, i01, i11))
            tris.append(tri(o00, o01, i01))
            tris.append(tri(o00, i01, i00))
            tris.append(tri(o10, i11, o11))
            tris.append(tri(o10, i10, i11))
        }
        return makeMesh(tris)
    }

    private func makeSplineShaftX(
        x0: Double,
        x1: Double,
        teeth: Int,
        majorR: Double,
        minorR: Double,
        cy: Double = 0,
        cz: Double = 0,
        angleOffsetDeg: Double = 0,
        dutyCycle: Double = 0.45,
        radialNoiseMm: Double = 0.0
    ) -> STLMesh {
        let samples = teeth * 16
        let twoPi = 2.0 * Double.pi
        let offsetRad = angleOffsetDeg * Double.pi / 180.0
        var ring: [(Double, Double)] = []
        for i in 0..<samples {
            let theta = twoPi * Double(i) / Double(samples)
            let pitch = twoPi / Double(teeth)
            let phase = ((theta - offsetRad).truncatingRemainder(dividingBy: pitch) + pitch)
                .truncatingRemainder(dividingBy: pitch) / pitch
            var r = (phase < dutyCycle) ? majorR : minorR
            if radialNoiseMm > 0 {
                r += sin(Double(i) * 1.7) * radialNoiseMm
            }
            ring.append((cy + r * cos(theta), cz + r * sin(theta)))
        }
        var tris: [STLTriangle] = []
        let c0 = v(x0, cy, cz)
        let c1 = v(x1, cy, cz)
        for i in 0..<samples {
            let n = (i + 1) % samples
            let p00 = v(x0, ring[i].0, ring[i].1)
            let p01 = v(x0, ring[n].0, ring[n].1)
            let p10 = v(x1, ring[i].0, ring[i].1)
            let p11 = v(x1, ring[n].0, ring[n].1)
            tris.append(tri(p00, p10, p11))
            tris.append(tri(p00, p11, p01))
            tris.append(tri(c0, p01, p00))
            tris.append(tri(c1, p10, p11))
        }
        return makeMesh(tris)
    }

    private func makeSplineCouplerX(
        x0: Double,
        x1: Double,
        teeth: Int,
        innerMajorR: Double,
        innerMinorR: Double,
        outerR: Double,
        cy: Double = 0,
        cz: Double = 0,
        angleOffsetDeg: Double = 0,
        dutyCycle: Double = 0.52
    ) -> STLMesh {
        let samples = teeth * 16
        let twoPi = 2.0 * Double.pi
        let offsetRad = angleOffsetDeg * Double.pi / 180.0
        var innerRing: [(Double, Double)] = []
        var outerRing: [(Double, Double)] = []
        for i in 0..<samples {
            let theta = twoPi * Double(i) / Double(samples)
            let pitch = twoPi / Double(teeth)
            let phase = ((theta - offsetRad).truncatingRemainder(dividingBy: pitch) + pitch)
                .truncatingRemainder(dividingBy: pitch) / pitch
            let ir = (phase < dutyCycle) ? innerMajorR : innerMinorR
            innerRing.append((cy + ir * cos(theta), cz + ir * sin(theta)))
            outerRing.append((cy + outerR * cos(theta), cz + outerR * sin(theta)))
        }
        var tris: [STLTriangle] = []
        for i in 0..<samples {
            let n = (i + 1) % samples
            let o00 = v(x0, outerRing[i].0, outerRing[i].1)
            let o01 = v(x0, outerRing[n].0, outerRing[n].1)
            let o10 = v(x1, outerRing[i].0, outerRing[i].1)
            let o11 = v(x1, outerRing[n].0, outerRing[n].1)
            let i00 = v(x0, innerRing[i].0, innerRing[i].1)
            let i01 = v(x0, innerRing[n].0, innerRing[n].1)
            let i10 = v(x1, innerRing[i].0, innerRing[i].1)
            let i11 = v(x1, innerRing[n].0, innerRing[n].1)

            tris.append(tri(o00, o10, o11))
            tris.append(tri(o00, o11, o01))
            tris.append(tri(i00, i11, i10))
            tris.append(tri(i00, i01, i11))
            tris.append(tri(o00, o01, i01))
            tris.append(tri(o00, i01, i00))
            tris.append(tri(o10, i11, o11))
            tris.append(tri(o10, i10, i11))
        }
        return makeMesh(tris)
    }

    private func v(_ x: Double, _ y: Double, _ z: Double) -> STLVector {
        STLVector(x: Float(x), y: Float(y), z: Float(z))
    }

    private func tri(_ a: STLVector, _ b: STLVector, _ c: STLVector) -> STLTriangle {
        STLTriangle(normal: STLVector(x: 0, y: 0, z: 1), a: a, b: b, c: c)
    }

    private func makeMesh(_ tris: [STLTriangle]) -> STLMesh {
        var minX: Float = .greatestFiniteMagnitude, minY: Float = .greatestFiniteMagnitude, minZ: Float = .greatestFiniteMagnitude
        var maxX: Float = -.greatestFiniteMagnitude, maxY: Float = -.greatestFiniteMagnitude, maxZ: Float = -.greatestFiniteMagnitude
        for t in tris {
            for p in [t.a, t.b, t.c] {
                minX = min(minX, p.x); minY = min(minY, p.y); minZ = min(minZ, p.z)
                maxX = max(maxX, p.x); maxY = max(maxY, p.y); maxZ = max(maxZ, p.z)
            }
        }
        return STLMesh(
            triangles: tris,
            bounds: STLBounds(minX: minX, minY: minY, minZ: minZ, maxX: maxX, maxY: maxY, maxZ: maxZ),
            format: .binary
        )
    }

    // MARK: - Tests

    func testCleanCoaxialShaftAndBorePassAllChecks() {
        let shaft = makeCylinderX(x0: 0, x1: 60, radius: 14.29, cy: 0.0, cz: 117.5)
        let bore = makeHollowTubeX(x0: 10, x1: 55, innerRadius: 14.35, outerRadius: 24.0, cy: 0.0, cz: 117.5)

        let report = AssemblyFitTestEngine.run(
            parts: [
                AssemblyPartInput(name: "Motor Shaft", key: "motor_shaft", mesh: shaft),
                AssemblyPartInput(name: "Coupler", key: "coupler", mesh: bore)
            ],
            tabName: "CleanAssembly"
        )

        XCTAssertTrue(report.overallPass, "Expected clean coaxial shaft+bore to pass: \(report.aiContextText())")
        XCTAssertEqual(report.totalInterferenceVolumeMm3, 0.0, accuracy: 0.05)
        XCTAssertTrue(report.collisionBoxes.isEmpty)

        XCTAssertEqual(report.coaxialityChecks.count, 1)
        XCTAssertTrue(report.coaxialityChecks[0].passed)
        XCTAssertLessThan(report.coaxialityChecks[0].radialOffsetMm, 0.05)

        XCTAssertEqual(report.clearanceChecks.count, 1)
        XCTAssertTrue(report.clearanceChecks[0].passed)
        XCTAssertEqual(report.clearanceChecks[0].minRadialClearanceMm, 0.06, accuracy: 0.05)
        XCTAssertTrue(report.clearanceChecks[0].iso286FitClass.contains("Running") || report.clearanceChecks[0].iso286FitClass.contains("Slip"))
    }

    func testOffCenterShaftDetectsInterferenceAndExactYCoaxialityError() {
        let shaft = makeCylinderX(x0: 0, x1: 60, radius: 13.5, cy: 9.0, cz: 117.5)
        let coupler = makeHollowTubeX(x0: 10, x1: 55, innerRadius: 14.0, outerRadius: 24.0, cy: 0.0, cz: 117.5)

        let report = AssemblyFitTestEngine.run(
            parts: [
                AssemblyPartInput(name: "T5 Shaft", key: "t5_shaft", mesh: shaft),
                AssemblyPartInput(name: "Coupler", key: "coupler", mesh: coupler)
            ],
            tabName: "MisalignedAssembly"
        )

        XCTAssertFalse(report.overallPass)
        XCTAssertGreaterThan(report.totalInterferenceVolumeMm3, 500.0, "9 mm off-center shaft must report large interference volume")
        XCTAssertFalse(report.collisionBoxes.isEmpty, "Collision boxes should be populated for red 3D visualization")

        XCTAssertEqual(report.coaxialityChecks.count, 1)
        let coax = report.coaxialityChecks[0]
        XCTAssertFalse(coax.passed)
        XCTAssertEqual(coax.radialOffsetMm, 9.0, accuracy: 0.6)
        XCTAssertEqual(abs(coax.deltaXYZ[1]), 9.0, accuracy: 0.6)
    }

    func testTenSplineClockingErrorDetectedAndResolvedBySweep() {
        let shaft = makeSplineShaftX(
            x0: 0, x1: 50,
            teeth: 10, majorR: 13.5, minorR: 11.4,
            cy: 0, cz: 117.5,
            angleOffsetDeg: 14.0, dutyCycle: 0.44
        )
        let coupler = makeSplineCouplerX(
            x0: 10, x1: 45,
            teeth: 10, innerMajorR: 13.85, innerMinorR: 11.75, outerR: 22.0,
            cy: 0, cz: 117.5,
            angleOffsetDeg: 0.0, dutyCycle: 0.54
        )

        let report = AssemblyFitTestEngine.run(
            parts: [
                AssemblyPartInput(name: "Spline Shaft", key: "spline_shaft", mesh: shaft),
                AssemblyPartInput(name: "Spline Coupler", key: "spline_coupler", mesh: coupler)
            ],
            tabName: "ClockedSpline"
        )

        XCTAssertFalse(report.overallPass)
        XCTAssertGreaterThan(report.totalInterferenceVolumeMm3, 50.0)
        XCTAssertEqual(report.splineChecks.count, 1)
        let spl = report.splineChecks[0]
        XCTAssertEqual(spl.featureKind, "spline")
        XCTAssertEqual(spl.toothCount, 10)
        XCTAssertFalse(spl.passed)
        XCTAssertTrue(spl.clockingResolvesInterference, "Clocking sweep should confirm rotation alone resolves interference: \(spl.diagnosis)")
        XCTAssertGreaterThan(abs(spl.optimalClockingDeg), 8.0)
        XCTAssertLessThan(abs(spl.optimalClockingDeg), 19.0)
        XCTAssertLessThan(spl.optimalOverlapAreaMm2, 0.05)
    }

    func testCleanClockedTenSplinePasses() {
        let shaft = makeSplineShaftX(
            x0: 0, x1: 50,
            teeth: 10, majorR: 13.5, minorR: 11.4,
            cy: 0, cz: 117.5,
            angleOffsetDeg: 2.0, dutyCycle: 0.42
        )
        let coupler = makeSplineCouplerX(
            x0: 10, x1: 45,
            teeth: 10, innerMajorR: 13.85, innerMinorR: 11.75, outerR: 22.0,
            cy: 0, cz: 117.5,
            angleOffsetDeg: 0.0, dutyCycle: 0.56
        )

        let report = AssemblyFitTestEngine.run(
            parts: [
                AssemblyPartInput(name: "Spline Shaft", key: "spline_shaft", mesh: shaft),
                AssemblyPartInput(name: "Spline Coupler", key: "spline_coupler", mesh: coupler)
            ],
            tabName: "CleanSpline"
        )

        XCTAssertTrue(report.overallPass, "Expected cleanly clocked 10-spline to pass: \(report.aiContextText())")
        XCTAssertEqual(report.totalInterferenceVolumeMm3, 0.0, accuracy: 0.05)
        XCTAssertEqual(report.splineChecks.count, 1)
        XCTAssertEqual(report.splineChecks[0].toothCount, 10)
        XCTAssertTrue(report.splineChecks[0].passed)
    }

    func testAssemblyFitTestAndReconstructFeatureActionParsing() {
        let fence = String(repeating: String(Character(UnicodeScalar(96))), count: 3)
        let reply = """
        Running assembly fit-test and feature reconstruction now.
        \(fence)aicad-action
        {"action": "assembly_fit_test", "tab": "Main"}
        \(fence)
        \(fence)aicad-action
        {"action": "reconstruct_feature", "feature_type": "spline_shaft", "axis": "+X", "axial_start": 100.0, "axial_end": 180.0, "standard": "sae_10_1_1_16", "use_oem": true, "apply": false}
        \(fence)
        """

        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.count, 2)

        XCTAssertEqual(actions[0].action, "assembly_fit_test")
        XCTAssertTrue(actions[0].isInspectionToolAction)
        XCTAssertEqual(actions[0].tab, "Main")

        XCTAssertEqual(actions[1].action, "reconstruct_feature")
        XCTAssertTrue(actions[1].isInspectionToolAction)
        XCTAssertEqual(actions[1].featureType, "spline_shaft")
        XCTAssertEqual(actions[1].axis, "+X")
        XCTAssertEqual(actions[1].axialStart, 100.0)
        XCTAssertEqual(actions[1].axialEnd, 180.0)
        XCTAssertEqual(actions[1].standard, "sae_10_1_1_16")
        XCTAssertEqual(actions[1].useOEM, true)
        XCTAssertEqual(actions[1].apply, false)
    }

    func testFeatureReconstructorFitsNoisySplineMatchesSAEJ499AndGeneratesHybridSCAD() {
        let noisySpline = makeSplineShaftX(
            x0: 260.0, x1: 340.0,
            teeth: 10, majorR: 13.50, minorR: 11.60,
            cy: -4.64, cz: 156.12,
            angleOffsetDeg: 5.0, dutyCycle: 0.48,
            radialNoiseMm: 0.12
        )

        let res = FeatureReconstructor.reconstruct(
            mesh: noisySpline,
            featureType: .splineShaft,
            axisOverride: "+X",
            axialStartMm: 265.0,
            axialEndMm: 335.0,
            sourceImportPath: "assets/transmission_t5_manual.stl",
            useOEMDimensions: true
        )

        XCTAssertEqual(res.featureType, .splineShaft)
        XCTAssertEqual(res.axisName, "X")
        XCTAssertEqual(res.measuredToothCount, 10)
        XCTAssertEqual(res.worldCenterline[1], -4.64, accuracy: 0.25)
        XCTAssertEqual(res.worldCenterline[2], 156.12, accuracy: 0.25)
        XCTAssertEqual(res.measuredMajorDiameterMm, 27.0, accuracy: 0.8)

        XCTAssertNotNil(res.oemMatch)
        XCTAssertEqual(res.oemMatch?.id, "sae_10_1_1_16")
        XCTAssertEqual(res.oemMatch?.standard, "SAE J499")

        XCTAssertTrue(res.generatedSCAD.contains("import(source_stl"))
        XCTAssertTrue(res.generatedSCAD.contains("assets/transmission_t5_manual.stl"))
        XCTAssertTrue(res.generatedSCAD.contains("difference()"))
        XCTAssertTrue(res.generatedSCAD.contains("precision_spline_shaft()"))
        XCTAssertTrue(res.generatedSCAD.contains("spline_teeth    = 10;"))
    }
}

