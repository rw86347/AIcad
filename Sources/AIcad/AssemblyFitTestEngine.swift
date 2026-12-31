import Foundation
import simd

// MARK: - Single-Tab Multi-Part Assembly Fit-Test Models

/// One named solid part in a multi-part assembly, already in world OpenSCAD coordinates (mm).
struct AssemblyPartInput: Sendable {
    var name: String
    var key: String
    var mesh: STLMesh
}

/// World-space AABB for a detected collision sub-region (used for red 3D collision overlay).
struct CollisionBox: Codable, Equatable, Sendable {
    var minX: Double
    var minY: Double
    var minZ: Double
    var maxX: Double
    var maxY: Double
    var maxZ: Double
    var partA: String
    var partB: String

    var center: SIMD3<Double> {
        SIMD3((minX + maxX) * 0.5, (minY + maxY) * 0.5, (minZ + maxZ) * 0.5)
    }

    var size: SIMD3<Double> {
        SIMD3(max(maxX - minX, 0.2), max(maxY - minY, 0.2), max(maxZ - minZ, 0.2))
    }

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return [
            "min": [r3(minX), r3(minY), r3(minZ)],
            "max": [r3(maxX), r3(maxY), r3(maxZ)],
            "partA": partA,
            "partB": partB
        ]
    }
}

/// (a) Pairwise 3D boolean/slice-integrated interference result.
struct PairwiseInterferenceResult: Sendable {
    var partA: String
    var partB: String
    var aabbOverlaps: Bool
    var interferenceVolumeMm3: Double
    var maxSliceOverlapAreaMm2: Double
    var maxPenetrationDepthMm: Double
    var sliceCount: Int
    var collisionBoxes: [CollisionBox]
    var passed: Bool

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return [
            "partA": partA,
            "partB": partB,
            "aabbOverlaps": aabbOverlaps,
            "interferenceVolumeMm3": r3(interferenceVolumeMm3),
            "maxSliceOverlapAreaMm2": r3(maxSliceOverlapAreaMm2),
            "maxPenetrationDepthMm": r3(maxPenetrationDepthMm),
            "sliceCount": sliceCount,
            "collisionBoxCount": collisionBoxes.count,
            "passed": passed
        ]
    }
}

/// (b) ASME Y14.5 coaxiality / concentricity check in world coordinates.
struct CoaxialityCheckResult: Sendable {
    var partA: String
    var partB: String
    var axisName: String             // "X", "Y", or "Z"
    var partAAxisCenter: [Double]    // [x, y, z] in world mm
    var partBAxisCenter: [Double]    // [x, y, z] in world mm
    var deltaXYZ: [Double]           // partB - partA in world mm
    var radialOffsetMm: Double       // e = hypot(du, dv)
    var asmeCoaxialityMm: Double     // Ø = 2 * e per ASME Y14.5
    var toleranceRadialMm: Double
    var passed: Bool

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return [
            "partA": partA,
            "partB": partB,
            "axis": axisName,
            "partAAxisCenterMm": partAAxisCenter.map(r3),
            "partBAxisCenterMm": partBAxisCenter.map(r3),
            "deltaXYZMm": deltaXYZ.map(r3),
            "radialOffsetMm": r3(radialOffsetMm),
            "asmeCoaxialityDiameterMm": r3(asmeCoaxialityMm),
            "toleranceRadialMm": r3(toleranceRadialMm),
            "passed": passed
        ]
    }
}

/// (c) ISO 286 / ANSI B4.1 360-degree shaft-bore clearance class check.
struct ISO286ClearanceResult: Sendable {
    var shaftPart: String
    var borePart: String
    var axisName: String
    var nominalDiameterMm: Double
    var minRadialClearanceMm: Double
    var maxRadialClearanceMm: Double
    var meanRadialClearanceMm: Double
    var minDiametralClearanceMm: Double
    var iso286FitClass: String
    var ansiB41FitClass: String
    var engagementLengthMm: Double
    var passed: Bool

    func jsonObject() -> [String: Any] {
        func r4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
        return [
            "shaftPart": shaftPart,
            "borePart": borePart,
            "axis": axisName,
            "nominalDiameterMm": r4(nominalDiameterMm),
            "minRadialClearanceMm": r4(minRadialClearanceMm),
            "maxRadialClearanceMm": r4(maxRadialClearanceMm),
            "meanRadialClearanceMm": r4(meanRadialClearanceMm),
            "minDiametralClearanceMm": r4(minDiametralClearanceMm),
            "iso286FitClass": iso286FitClass,
            "ansiB41FitClass": ansiB41FitClass,
            "engagementLengthMm": r4(engagementLengthMm),
            "passed": passed
        ]
    }
}

/// (d) SAE J499 spline & keyway engagement / angular clocking check.
struct SAEJ499SplineCheckResult: Sendable {
    var shaftPart: String
    var borePart: String
    var axisName: String
    var featureKind: String          // "spline" or "keyway"
    var toothCount: Int
    var shaftMajorDiameterMm: Double
    var shaftMinorDiameterMm: Double
    var boreMajorDiameterMm: Double
    var boreMinorDiameterMm: Double
    var engagementLengthMm: Double
    var currentMinClearanceMm: Double
    var currentOverlapAreaMm2: Double
    var optimalClockingDeg: Double
    var optimalMinClearanceMm: Double
    var optimalOverlapAreaMm2: Double
    var clockingResolvesInterference: Bool
    var passed: Bool
    var diagnosis: String

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return [
            "shaftPart": shaftPart,
            "borePart": borePart,
            "axis": axisName,
            "featureKind": featureKind,
            "toothCount": toothCount,
            "shaftMajorDiameterMm": r3(shaftMajorDiameterMm),
            "shaftMinorDiameterMm": r3(shaftMinorDiameterMm),
            "boreMajorDiameterMm": r3(boreMajorDiameterMm),
            "boreMinorDiameterMm": r3(boreMinorDiameterMm),
            "engagementLengthMm": r3(engagementLengthMm),
            "currentMinClearanceMm": r3(currentMinClearanceMm),
            "currentOverlapAreaMm2": r3(currentOverlapAreaMm2),
            "optimalClockingDeg": r3(optimalClockingDeg),
            "optimalMinClearanceMm": r3(optimalMinClearanceMm),
            "optimalOverlapAreaMm2": r3(optimalOverlapAreaMm2),
            "clockingResolvesInterference": clockingResolvesInterference,
            "passed": passed,
            "diagnosis": diagnosis
        ]
    }
}

/// Complete single-tab multi-part assembly fit-test report.
struct AssemblyFitTestReport: Sendable {
    var tabName: String
    var partNames: [String]
    var overallPass: Bool
    var totalInterferenceVolumeMm3: Double
    var interferenceChecks: [PairwiseInterferenceResult]
    var coaxialityChecks: [CoaxialityCheckResult]
    var clearanceChecks: [ISO286ClearanceResult]
    var splineChecks: [SAEJ499SplineCheckResult]
    var collisionBoxes: [CollisionBox]
    var computeMilliseconds: Double

    var failCount: Int {
        interferenceChecks.filter { !$0.passed }.count
        + coaxialityChecks.filter { !$0.passed }.count
        + clearanceChecks.filter { !$0.passed }.count
        + splineChecks.filter { !$0.passed }.count
    }

    var totalCheckCount: Int {
        interferenceChecks.count + coaxialityChecks.count + clearanceChecks.count + splineChecks.count
    }

    var passCount: Int {
        max(0, totalCheckCount - failCount)
    }

    var summaryLine: String {
        let badge = overallPass ? "PASS" : "FAIL"
        let volStr = String(format: "%.2f", totalInterferenceVolumeMm3)
        return "Assembly Fit-Test \(badge): \(passCount)/\(totalCheckCount) passed · \(volStr) mm³ interference (\(partNames.count) parts)"
    }

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return [
            "ok": true,
            "mode": "single_tab_assembly",
            "tabName": tabName,
            "partNames": partNames,
            "passed": overallPass,
            "overallPass": overallPass,
            "passCount": passCount,
            "failCount": failCount,
            "totalChecks": totalCheckCount,
            "totalInterferenceVolumeMm3": r3(totalInterferenceVolumeMm3),
            "summaryLine": summaryLine,
            "computeMs": r3(computeMilliseconds),
            "interferenceChecks": interferenceChecks.map { $0.jsonObject() },
            "coaxialityChecks": coaxialityChecks.map { $0.jsonObject() },
            "clearanceChecks": clearanceChecks.map { $0.jsonObject() },
            "splineChecks": splineChecks.map { $0.jsonObject() },
            "collisionBoxes": collisionBoxes.prefix(300).map { $0.jsonObject() }
        ]
    }

    func aiContextText() -> String {
        func f2(_ v: Double) -> String { String(format: "%.2f", v) }
        func f3(_ v: Double) -> String { String(format: "%.3f", v) }
        var lines: [String] = []
        lines.append("=== Multi-Part Assembly Fit-Test Report (\(overallPass ? "ALL PASS" : "FAILURES DETECTED")) ===")
        lines.append("Tab: \(tabName) | Parts (\(partNames.count)): \(partNames.joined(separator: ", "))")
        lines.append("Total 3D Interference Volume: \(f3(totalInterferenceVolumeMm3)) mm³ | Checks: \(passCount)/\(totalCheckCount) passed, \(failCount) failed")

        lines.append("")
        lines.append("1. Pairwise 3D Interference:")
        for c in interferenceChecks {
            let tag = c.passed ? "PASS" : "FAIL"
            lines.append("  [\(tag)] \(c.partA) <-> \(c.partB): \(f3(c.interferenceVolumeMm3)) mm³ (max slice overlap \(f2(c.maxSliceOverlapAreaMm2)) mm², max penetration \(f2(c.maxPenetrationDepthMm)) mm)")
        }

        if !coaxialityChecks.isEmpty {
            lines.append("")
            lines.append("2. ASME Y14.5 Coaxiality / Concentricity (World Coords):")
            for c in coaxialityChecks {
                let tag = c.passed ? "PASS" : "FAIL"
                let a = c.partAAxisCenter.map(f2).joined(separator: ", ")
                let b = c.partBAxisCenter.map(f2).joined(separator: ", ")
                let d = c.deltaXYZ.map(f2).joined(separator: ", ")
                lines.append("  [\(tag)] \(c.partA) <-> \(c.partB) (axis \(c.axisName)): radial offset \(f3(c.radialOffsetMm)) mm (ASME Ø\(f3(c.asmeCoaxialityMm)) mm vs tol Ø\(f2(c.toleranceRadialMm * 2)) mm) | A=(\(a)), B=(\(b)), Δ=(\(d)) mm")
            }
        }

        if !clearanceChecks.isEmpty {
            lines.append("")
            lines.append("3. ISO 286 / ANSI B4.1 360° Shaft-Bore Clearance:")
            for c in clearanceChecks {
                let tag = c.passed ? "PASS" : "FAIL"
                lines.append("  [\(tag)] \(c.shaftPart) in \(c.borePart) (Ø\(f2(c.nominalDiameterMm)) mm, L=\(f2(c.engagementLengthMm)) mm): min radial \(f3(c.minRadialClearanceMm)) mm, max \(f3(c.maxRadialClearanceMm)) mm, mean \(f3(c.meanRadialClearanceMm)) mm -> \(c.iso286FitClass) / \(c.ansiB41FitClass)")
            }
        }

        if !splineChecks.isEmpty {
            lines.append("")
            lines.append("4. SAE J499 Spline / Keyway Engagement & Clocking:")
            for c in splineChecks {
                let tag = c.passed ? "PASS" : "FAIL"
                lines.append("  [\(tag)] \(c.shaftPart) in \(c.borePart) (\(c.featureKind), N=\(c.toothCount), L=\(f2(c.engagementLengthMm)) mm): shaft Ø\(f2(c.shaftMajorDiameterMm))/\(f2(c.shaftMinorDiameterMm)) vs bore Ø\(f2(c.boreMajorDiameterMm))/\(f2(c.boreMinorDiameterMm)) mm | current overlap \(f2(c.currentOverlapAreaMm2)) mm² -> optimal clocking \(f2(c.optimalClockingDeg))° (overlap \(f2(c.optimalOverlapAreaMm2)) mm², min clr \(f3(c.optimalMinClearanceMm)) mm)")
                lines.append("    Diagnosis: \(c.diagnosis)")
            }
        }

        return lines.joined(separator: "\n")
    }
}

// MARK: - Assembly Fit-Test Engine

enum AssemblyFitTestEngine {
    /// Extracts individual closed part meshes from a rendered multi-part STLMesh.
    static func parts(from mesh: STLMesh) -> [AssemblyPartInput] {
        let count = mesh.assemblyPartCount
        guard count >= 2 else { return [] }
        var out: [AssemblyPartInput] = []
        for i in 0..<count {
            let name = i < mesh.partNames.count ? mesh.partNames[i] : "Part \(i + 1)"
            let key = i < mesh.partKeys.count ? mesh.partKeys[i] : "part_\(i + 1)"
            let partMesh = mesh.intactPartMesh(i)
            guard !partMesh.triangles.isEmpty else { continue }
            out.append(AssemblyPartInput(name: name, key: key, mesh: partMesh))
        }
        return out
    }

    /// Runs the full 4-part industry-standard assembly fit-test suite on a single-tab multi-part assembly.
    /// Designed to execute off @MainActor.
    static func run(
        parts: [AssemblyPartInput],
        tabName: String = "Assembly",
        interferenceToleranceMm3: Double = 0.05,
        coaxialityRadialToleranceMm: Double = 0.15
    ) -> AssemblyFitTestReport {
        let t0 = CFAbsoluteTimeGetCurrent()
        let prepared = parts.map { PreparedPart(input: $0) }

        var interferenceChecks: [PairwiseInterferenceResult] = []
        var coaxialityChecks: [CoaxialityCheckResult] = []
        var clearanceChecks: [ISO286ClearanceResult] = []
        var splineChecks: [SAEJ499SplineCheckResult] = []
        var allCollisionBoxes: [CollisionBox] = []

        for i in 0..<prepared.count {
            for j in (i + 1)..<prepared.count {
                let a = prepared[i]
                let b = prepared[j]

                // (a) Pairwise 3D Interference Volume + Red Collision Boxes
                let inter = computePairwiseInterference(
                    a: a,
                    b: b,
                    volumeToleranceMm3: interferenceToleranceMm3
                )
                interferenceChecks.append(inter)
                allCollisionBoxes.append(contentsOf: inter.collisionBoxes)

                // If parts overlap in AABB (or are axially nested/mated), run (b), (c), (d)
                if let overlap = a.aabb.intersection(with: b.aabb), overlap.volume > 1e-4 {
                    let mating = analyzeMatingPair(
                        a: a,
                        b: b,
                        overlap: overlap,
                        coaxialityRadialToleranceMm: coaxialityRadialToleranceMm
                    )
                    if let coax = mating.coaxiality { coaxialityChecks.append(coax) }
                    if let clr = mating.clearance { clearanceChecks.append(clr) }
                    if let spl = mating.spline { splineChecks.append(spl) }
                }
            }
        }

        let totalVol = interferenceChecks.reduce(0.0) { $0 + $1.interferenceVolumeMm3 }
        let allPassed = interferenceChecks.allSatisfy(\.passed)
            && coaxialityChecks.allSatisfy(\.passed)
            && clearanceChecks.allSatisfy(\.passed)
            && splineChecks.allSatisfy(\.passed)

        let cappedBoxes = downsampleBoxes(allCollisionBoxes, limit: 350)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        return AssemblyFitTestReport(
            tabName: tabName,
            partNames: parts.map(\.name),
            overallPass: allPassed,
            totalInterferenceVolumeMm3: totalVol,
            interferenceChecks: interferenceChecks,
            coaxialityChecks: coaxialityChecks,
            clearanceChecks: clearanceChecks,
            splineChecks: splineChecks,
            collisionBoxes: cappedBoxes,
            computeMilliseconds: elapsedMs
        )
    }

    // MARK: - Internal Geometry Primitives

    private struct AABB: Sendable {
        var minP: SIMD3<Double>
        var maxP: SIMD3<Double>

        var size: SIMD3<Double> { maxP - minP }
        var center: SIMD3<Double> { (minP + maxP) * 0.5 }
        var volume: Double {
            let s = size
            return max(0, s.x) * max(0, s.y) * max(0, s.z)
        }

        func intersection(with other: AABB) -> AABB? {
            let lo = SIMD3<Double>(max(minP.x, other.minP.x), max(minP.y, other.minP.y), max(minP.z, other.minP.z))
            let hi = SIMD3<Double>(min(maxP.x, other.maxP.x), min(maxP.y, other.maxP.y), min(maxP.z, other.maxP.z))
            if hi.x <= lo.x || hi.y <= lo.y || hi.z <= lo.z { return nil }
            return AABB(minP: lo, maxP: hi)
        }
    }

    private struct Tri3: Sendable {
        var a: SIMD3<Double>
        var b: SIMD3<Double>
        var c: SIMD3<Double>
        var minP: SIMD3<Double>
        var maxP: SIMD3<Double>
    }

    private struct Seg2: Sendable {
        var u0: Double
        var v0: Double
        var u1: Double
        var v1: Double
    }

    private struct PreparedPart: Sendable {
        var name: String
        var key: String
        var tris: [Tri3]
        var aabb: AABB

        init(input: AssemblyPartInput) {
            self.name = input.name
            self.key = input.key
            var minP = SIMD3<Double>(repeating: .greatestFiniteMagnitude)
            var maxP = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)
            var out: [Tri3] = []
            out.reserveCapacity(input.mesh.triangles.count)
            for t in input.mesh.triangles {
                let a = SIMD3<Double>(Double(t.a.x), Double(t.a.y), Double(t.a.z))
                let b = SIMD3<Double>(Double(t.b.x), Double(t.b.y), Double(t.b.z))
                let c = SIMD3<Double>(Double(t.c.x), Double(t.c.y), Double(t.c.z))
                let tMin = simd_min(a, simd_min(b, c))
                let tMax = simd_max(a, simd_max(b, c))
                minP = simd_min(minP, tMin)
                maxP = simd_max(maxP, tMax)
                out.append(Tri3(a: a, b: b, c: c, minP: tMin, maxP: tMax))
            }
            if out.isEmpty {
                minP = .zero
                maxP = .zero
            }
            self.tris = out
            self.aabb = AABB(minP: minP, maxP: maxP)
        }

        func trianglesInAxialRange(axis: OrthoAxis, sMin: Double, sMax: Double) -> [Tri3] {
            tris.filter { axis.s($0.maxP) >= sMin && axis.s($0.minP) <= sMax }
        }
    }

    private struct OrthoAxis: Sendable {
        var index: Int
        var name: String

        static let x = OrthoAxis(index: 0, name: "X")
        static let y = OrthoAxis(index: 1, name: "Y")
        static let z = OrthoAxis(index: 2, name: "Z")

        @inline(__always) func s(_ p: SIMD3<Double>) -> Double {
            index == 0 ? p.x : (index == 1 ? p.y : p.z)
        }

        @inline(__always) func u(_ p: SIMD3<Double>) -> Double {
            index == 0 ? p.y : (index == 1 ? p.z : p.x)
        }

        @inline(__always) func v(_ p: SIMD3<Double>) -> Double {
            index == 0 ? p.z : (index == 1 ? p.x : p.y)
        }

        @inline(__always) func world(s: Double, u: Double, v: Double) -> SIMD3<Double> {
            switch index {
            case 0: return SIMD3(s, u, v)
            case 1: return SIMD3(v, s, u)
            default: return SIMD3(u, v, s)
            }
        }
    }

    // MARK: - (a) Pairwise 3D Interference Volume + Red Collision Boxes

    private static func computePairwiseInterference(
        a: PreparedPart,
        b: PreparedPart,
        volumeToleranceMm3: Double
    ) -> PairwiseInterferenceResult {
        guard let rawOverlap = a.aabb.intersection(with: b.aabb) else {
            return PairwiseInterferenceResult(
                partA: a.name, partB: b.name, aabbOverlaps: false,
                interferenceVolumeMm3: 0, maxSliceOverlapAreaMm2: 0,
                maxPenetrationDepthMm: 0, sliceCount: 0, collisionBoxes: [], passed: true
            )
        }

        let eps = 0.015
        let overlap = AABB(
            minP: rawOverlap.minP + SIMD3(repeating: eps),
            maxP: rawOverlap.maxP - SIMD3(repeating: eps)
        )
        if overlap.size.x <= 0 || overlap.size.y <= 0 || overlap.size.z <= 0 {
            return PairwiseInterferenceResult(
                partA: a.name, partB: b.name, aabbOverlaps: true,
                interferenceVolumeMm3: 0, maxSliceOverlapAreaMm2: 0,
                maxPenetrationDepthMm: 0, sliceCount: 0, collisionBoxes: [], passed: true
            )
        }

        let sz = overlap.size
        let axis: OrthoAxis
        if sz.x >= sz.y && sz.x >= sz.z { axis = .x }
        else if sz.y >= sz.x && sz.y >= sz.z { axis = .y }
        else { axis = .z }

        let sMin = axis.s(overlap.minP)
        let sMax = axis.s(overlap.maxP)

        let trisA = a.trianglesInAxialRange(axis: axis, sMin: sMin, sMax: sMax)
        let trisB = b.trianglesInAxialRange(axis: axis, sMin: sMin, sMax: sMax)
        if trisA.isEmpty || trisB.isEmpty {
            return PairwiseInterferenceResult(
                partA: a.name, partB: b.name, aabbOverlaps: true,
                interferenceVolumeMm3: 0, maxSliceOverlapAreaMm2: 0,
                maxPenetrationDepthMm: 0, sliceCount: 0, collisionBoxes: [], passed: true
            )
        }
        let sSpan = sMax - sMin
        let sliceCount = max(16, min(40, Int((sSpan / 2.0).rounded(.up))))
        let ds = sSpan / Double(sliceCount)

        let bucketsA = bucketTriangles(trisA, axis: axis, sMin: sMin, sMax: sMax, sliceCount: sliceCount)
        let bucketsB = bucketTriangles(trisB, axis: axis, sMin: sMin, sMax: sMax, sliceCount: sliceCount)

        var totalVol = 0.0
        var maxSliceArea = 0.0
        var maxPenDepth = 0.0
        var collisionBoxes: [CollisionBox] = []

        for k in 0..<sliceCount {
            let sMid = sMin + (Double(k) + 0.5) * ds
            if bucketsA[k].isEmpty || bucketsB[k].isEmpty { continue }
            let segsA = sliceSegments(bucketsA[k], axis: axis, station: sMid)
            let segsB = sliceSegments(bucketsB[k], axis: axis, station: sMid)
            if segsA.count < 3 || segsB.count < 3 { continue }

            let sliceRes = compute2DSliceOverlap(segsA: segsA, segsB: segsB)
            if sliceRes.areaMm2 > 1e-5 {
                totalVol += sliceRes.areaMm2 * ds
                maxSliceArea = max(maxSliceArea, sliceRes.areaMm2)
                maxPenDepth = max(maxPenDepth, sliceRes.maxPenetrationMm)

                for strip in sliceRes.strips {
                    let p0 = axis.world(s: sMid - ds * 0.5, u: strip.u0, v: strip.v0)
                    let p1 = axis.world(s: sMid + ds * 0.5, u: strip.u1, v: strip.v1)
                    let lo = simd_min(p0, p1)
                    let hi = simd_max(p0, p1)
                    collisionBoxes.append(CollisionBox(
                        minX: lo.x, minY: lo.y, minZ: lo.z,
                        maxX: hi.x, maxY: hi.y, maxZ: hi.z,
                        partA: a.name, partB: b.name
                    ))
                }
            }
        }

        let passed = totalVol <= volumeToleranceMm3
        return PairwiseInterferenceResult(
            partA: a.name,
            partB: b.name,
            aabbOverlaps: true,
            interferenceVolumeMm3: totalVol,
            maxSliceOverlapAreaMm2: maxSliceArea,
            maxPenetrationDepthMm: maxPenDepth,
            sliceCount: sliceCount,
            collisionBoxes: passed ? [] : collisionBoxes,
            passed: passed
        )
    }

    private static func bucketTriangles(
        _ tris: [Tri3],
        axis: OrthoAxis,
        sMin: Double,
        sMax: Double,
        sliceCount: Int
    ) -> [[Tri3]] {
        var buckets = Array(repeating: [Tri3](), count: sliceCount)
        let invSpan = Double(sliceCount) / max(sMax - sMin, 1e-9)
        for t in tris {
            let lo = axis.s(t.minP)
            let hi = axis.s(t.maxP)
            if hi < sMin || lo > sMax { continue }
            let i0 = max(0, min(sliceCount - 1, Int(((lo - sMin) * invSpan).rounded(.down))))
            let i1 = max(0, min(sliceCount - 1, Int(((hi - sMin) * invSpan).rounded(.down))))
            for i in i0...i1 {
                buckets[i].append(t)
            }
        }
        return buckets
    }

    private static func sliceSegments(_ tris: [Tri3], axis: OrthoAxis, station: Double) -> [Seg2] {
        var segs: [Seg2] = []
        segs.reserveCapacity(tris.count / 2)
        let sPlane = station + 1.37e-6

        for t in tris {
            let sa = axis.s(t.a) - sPlane
            let sb = axis.s(t.b) - sPlane
            let sc = axis.s(t.c) - sPlane

            if (sa > 0 && sb > 0 && sc > 0) || (sa < 0 && sb < 0 && sc < 0) { continue }

            var pts: [SIMD2<Double>] = []
            @inline(__always) func checkEdge(_ p0: SIMD3<Double>, _ d0: Double, _ p1: SIMD3<Double>, _ d1: Double) {
                if (d0 <= 0 && d1 > 0) || (d1 <= 0 && d0 > 0) {
                    let frac = d0 / (d0 - d1)
                    let p = p0 + (p1 - p0) * frac
                    pts.append(SIMD2(axis.u(p), axis.v(p)))
                }
            }
            checkEdge(t.a, sa, t.b, sb)
            checkEdge(t.b, sb, t.c, sc)
            checkEdge(t.c, sc, t.a, sa)
            if pts.count == 2 {
                let du = pts[1].x - pts[0].x
                let dv = pts[1].y - pts[0].y
                if du * du + dv * dv > 1e-12 {
                    segs.append(Seg2(u0: pts[0].x, v0: pts[0].y, u1: pts[1].x, v1: pts[1].y))
                }
            }
        }
        return segs
    }

    private struct Strip2D {
        var u0: Double
        var u1: Double
        var v0: Double
        var v1: Double
    }

    private struct SliceOverlap2D {
        var areaMm2: Double
        var maxPenetrationMm: Double
        var strips: [Strip2D]
    }

    private static func compute2DSliceOverlap(segsA: [Seg2], segsB: [Seg2]) -> SliceOverlap2D {
        func bounds2(_ segs: [Seg2]) -> (Double, Double, Double, Double) {
            var uMin = Double.greatestFiniteMagnitude
            var uMax = -Double.greatestFiniteMagnitude
            var vMin = Double.greatestFiniteMagnitude
            var vMax = -Double.greatestFiniteMagnitude
            for s in segs {
                uMin = min(uMin, min(s.u0, s.u1))
                uMax = max(uMax, max(s.u0, s.u1))
                vMin = min(vMin, min(s.v0, s.v1))
                vMax = max(vMax, max(s.v0, s.v1))
            }
            return (uMin, uMax, vMin, vMax)
        }

        let bA = bounds2(segsA)
        let bB = bounds2(segsB)
        let uLo = max(bA.0, bB.0)
        let uHi = min(bA.1, bB.1)
        let vLo = max(bA.2, bB.2)
        let vHi = min(bA.3, bB.3)
        if uHi <= uLo + 1e-5 || vHi <= vLo + 1e-5 {
            return SliceOverlap2D(areaMm2: 0, maxPenetrationMm: 0, strips: [])
        }

        let vSpan = vHi - vLo
        let scanCount = max(32, min(96, Int((vSpan / 0.35).rounded(.up))))
        let dv = vSpan / Double(scanCount)

        var area = 0.0
        var maxPen = 0.0
        var strips: [Strip2D] = []

        for r in 0..<scanCount {
            let v = vLo + (Double(r) + 0.5) * dv
            let intA = scanlineIntervals(segsA, atV: v)
            if intA.isEmpty { continue }
            let intB = scanlineIntervals(segsB, atV: v)
            if intB.isEmpty { continue }

            var ia = 0
            var ib = 0
            while ia < intA.count && ib < intB.count {
                let lo = max(intA[ia].0, intB[ib].0)
                let hi = min(intA[ia].1, intB[ib].1)
                if hi > lo + 1e-5 {
                    let len = hi - lo
                    area += len * dv
                    let midU = (lo + hi) * 0.5
                    let dA = minDistToSegments(u: midU, v: v, segs: segsA)
                    let dB = minDistToSegments(u: midU, v: v, segs: segsB)
                    maxPen = max(maxPen, dA + dB)
                    strips.append(Strip2D(u0: lo, u1: hi, v0: v - dv * 0.5, v1: v + dv * 0.5))
                }
                if intA[ia].1 < intB[ib].1 { ia += 1 } else { ib += 1 }
            }
        }

        let compactStrips = compactSliceStrips(strips, maxPerSlice: 12)
        return SliceOverlap2D(areaMm2: area, maxPenetrationMm: maxPen, strips: compactStrips)
    }

    private static func scanlineIntervals(_ segs: [Seg2], atV v: Double) -> [(Double, Double)] {
        var xs: [Double] = []
        for s in segs {
            let v0 = s.v0
            let v1 = s.v1
            if (v0 <= v && v1 > v) || (v1 <= v && v0 > v) {
                let t = (v - v0) / (v1 - v0)
                xs.append(s.u0 + t * (s.u1 - s.u0))
            }
        }
        guard xs.count >= 2 else { return [] }
        xs.sort()
        var out: [(Double, Double)] = []
        var i = 0
        while i + 1 < xs.count {
            if xs[i + 1] > xs[i] + 1e-6 {
                out.append((xs[i], xs[i + 1]))
            }
            i += 2
        }
        return out
    }

    private static func minDistToSegments(u: Double, v: Double, segs: [Seg2]) -> Double {
        var bestSq = Double.greatestFiniteMagnitude
        for s in segs {
            let du = s.u1 - s.u0
            let dv = s.v1 - s.v0
            let lenSq = du * du + dv * dv
            let t: Double
            if lenSq > 1e-12 {
                t = max(0.0, min(1.0, ((u - s.u0) * du + (v - s.v0) * dv) / lenSq))
            } else {
                t = 0.0
            }
            let pu = s.u0 + t * du - u
            let pv = s.v0 + t * dv - v
            let dSq = pu * pu + pv * pv
            if dSq < bestSq { bestSq = dSq }
        }
        return bestSq.isFinite ? bestSq.squareRoot() : 0.0
    }

    private static func compactSliceStrips(_ strips: [Strip2D], maxPerSlice: Int) -> [Strip2D] {
        guard strips.count > maxPerSlice else { return strips }
        let stride = max(1, strips.count / maxPerSlice)
        var out: [Strip2D] = []
        var idx = 0
        while idx < strips.count {
            let end = min(strips.count, idx + stride)
            var u0 = strips[idx].u0
            var u1 = strips[idx].u1
            var v0 = strips[idx].v0
            var v1 = strips[idx].v1
            for k in (idx + 1)..<end {
                u0 = min(u0, strips[k].u0)
                u1 = max(u1, strips[k].u1)
                v0 = min(v0, strips[k].v0)
                v1 = max(v1, strips[k].v1)
            }
            out.append(Strip2D(u0: u0, u1: u1, v0: v0, v1: v1))
            idx = end
        }
        return out
    }

    private static func downsampleBoxes(_ boxes: [CollisionBox], limit: Int) -> [CollisionBox] {
        guard boxes.count > limit else { return boxes }
        let step = Double(boxes.count) / Double(limit)
        var out: [CollisionBox] = []
        out.reserveCapacity(limit)
        for i in 0..<limit {
            out.append(boxes[min(boxes.count - 1, Int(Double(i) * step))])
        }
        return out
    }

    // MARK: - (b) Coaxiality, (c) ISO 286 Clearance, (d) SAE J499 Spline / Keyway

    private struct Loop2D {
        var points: [SIMD2<Double>]
        var center: SIMD2<Double>
        var area: Double
        var meanRadius: Double
        var minRadius: Double
        var maxRadius: Double
    }

    private struct MatingAnalysis {
        var coaxiality: CoaxialityCheckResult?
        var clearance: ISO286ClearanceResult?
        var spline: SAEJ499SplineCheckResult?
    }

    private static func analyzeMatingPair(
        a: PreparedPart,
        b: PreparedPart,
        overlap: AABB,
        coaxialityRadialToleranceMm: Double
    ) -> MatingAnalysis {
        let candidateAxes: [OrthoAxis] = [.x, .y, .z].sorted { axisScore($0, overlap: overlap) > axisScore($1, overlap: overlap) }

        for axis in candidateAxes {
            let sMin = axis.s(overlap.minP)
            let sMax = axis.s(overlap.maxP)
            let sSpan = sMax - sMin
            guard sSpan >= 2.0 else { continue }

            let trisA = a.trianglesInAxialRange(axis: axis, sMin: sMin, sMax: sMax)
            let trisB = b.trianglesInAxialRange(axis: axis, sMin: sMin, sMax: sMax)
            guard trisA.count >= 12 && trisB.count >= 12 else { continue }

            let stationCount = 7
            var pairsFound: [(
                station: Double,
                shaftIsA: Bool,
                shaftCenter: SIMD2<Double>,
                boreCenter: SIMD2<Double>,
                shaftLoop: Loop2D,
                boreLoop: Loop2D
            )] = []

            for k in 0..<stationCount {
                let frac = (Double(k) + 0.5) / Double(stationCount)
                let s = sMin + sSpan * frac
                let segsA = sliceSegments(trisA, axis: axis, station: s)
                let segsB = sliceSegments(trisB, axis: axis, station: s)
                guard segsA.count >= 6 && segsB.count >= 6 else { continue }

                let loopsA = extractClosedLoops(from: segsA)
                let loopsB = extractClosedLoops(from: segsB)
                guard !loopsA.isEmpty && !loopsB.isEmpty else { continue }

                if let match = matchShaftAndBore(loopsA: loopsA, loopsB: loopsB) {
                    pairsFound.append((
                        station: s,
                        shaftIsA: match.shaftIsA,
                        shaftCenter: match.shaftLoop.center,
                        boreCenter: match.boreLoop.center,
                        shaftLoop: match.shaftLoop,
                        boreLoop: match.boreLoop
                    ))
                }
            }

            guard pairsFound.count >= 2 else { continue }

            let shaftACount = pairsFound.filter(\.shaftIsA).count
            let shaftIsA = shaftACount >= pairsFound.count - shaftACount
            let valid = pairsFound.filter { $0.shaftIsA == shaftIsA }
            guard !valid.isEmpty else { continue }

            let shaftName = shaftIsA ? a.name : b.name
            let boreName = shaftIsA ? b.name : a.name

            let sMid = valid[valid.count / 2].station
            let shaftU = median(valid.map(\.shaftCenter.x))
            let shaftV = median(valid.map(\.shaftCenter.y))
            let boreU = median(valid.map(\.boreCenter.x))
            let boreV = median(valid.map(\.boreCenter.y))

            let shaftWorld = axis.world(s: sMid, u: shaftU, v: shaftV)
            let boreWorld = axis.world(s: sMid, u: boreU, v: boreV)
            let partAWorld = shaftIsA ? shaftWorld : boreWorld
            let partBWorld = shaftIsA ? boreWorld : shaftWorld
            let delta = partBWorld - partAWorld
            let radialOffset = hypot(shaftU - boreU, shaftV - boreV)
            let asmeCoax = 2.0 * radialOffset

            let coaxiality = CoaxialityCheckResult(
                partA: a.name,
                partB: b.name,
                axisName: axis.name,
                partAAxisCenter: [partAWorld.x, partAWorld.y, partAWorld.z],
                partBAxisCenter: [partBWorld.x, partBWorld.y, partBWorld.z],
                deltaXYZ: [delta.x, delta.y, delta.z],
                radialOffsetMm: radialOffset,
                asmeCoaxialityMm: asmeCoax,
                toleranceRadialMm: coaxialityRadialToleranceMm,
                passed: radialOffset <= coaxialityRadialToleranceMm
            )

            // (c) ISO 286 / ANSI B4.1 360-degree Shaft-Bore Clearance Check
            let engagementLen = sSpan * (Double(valid.count) / Double(stationCount))
            var minRadClr = Double.greatestFiniteMagnitude
            var maxRadClr = -Double.greatestFiniteMagnitude
            var sumRadClr = 0.0
            var clrSamples = 0
            var sumBoreR = 0.0
            var boreRSamples = 0

            let midSample = valid[valid.count / 2]
            for item in valid {
                let boreOrigin = item.boreCenter
                let shaftProfile = polarProfile(loop: item.shaftLoop, origin: boreOrigin, bins: 180, mode: .maxRadius)
                let boreProfile = polarProfile(loop: item.boreLoop, origin: boreOrigin, bins: 180, mode: .minRadius)
                for k in 0..<180 {
                    guard let rs = shaftProfile[k], let rb = boreProfile[k] else { continue }
                    let clr = rb - rs
                    minRadClr = min(minRadClr, clr)
                    maxRadClr = max(maxRadClr, clr)
                    sumRadClr += clr
                    clrSamples += 1
                    sumBoreR += rb
                    boreRSamples += 1
                }
            }

            var clearance: ISO286ClearanceResult? = nil
            if clrSamples > 30 {
                let meanRadClr = sumRadClr / Double(clrSamples)
                let nomD = 2.0 * (sumBoreR / Double(max(1, boreRSamples)))
                let minDiaClr = 2.0 * minRadClr
                let (isoClass, ansiClass, clrPass) = classifyISO286(minRadialClearanceMm: minRadClr)
                clearance = ISO286ClearanceResult(
                    shaftPart: shaftName,
                    borePart: boreName,
                    axisName: axis.name,
                    nominalDiameterMm: nomD,
                    minRadialClearanceMm: minRadClr,
                    maxRadialClearanceMm: maxRadClr,
                    meanRadialClearanceMm: meanRadClr,
                    minDiametralClearanceMm: minDiaClr,
                    iso286FitClass: isoClass,
                    ansiB41FitClass: ansiClass,
                    engagementLengthMm: engagementLen,
                    passed: clrPass
                )
            }

            // (d) SAE J499 Spline & Keyway Engagement / Clocking Check
            let spline = analyzeSplineAndKeyway(
                shaftName: shaftName,
                boreName: boreName,
                axisName: axis.name,
                shaftLoop: midSample.shaftLoop,
                boreLoop: midSample.boreLoop,
                engagementLengthMm: engagementLen
            )

            return MatingAnalysis(coaxiality: coaxiality, clearance: clearance, spline: spline)
        }

        return MatingAnalysis(coaxiality: nil, clearance: nil, spline: nil)
    }

    private static func axisScore(_ axis: OrthoAxis, overlap: AABB) -> Double {
        axis.s(overlap.size)
    }

    private static func extractClosedLoops(from segs: [Seg2]) -> [Loop2D] {
        guard !segs.isEmpty else { return [] }
        struct Key: Hashable { var u: Int; var v: Int }
        func keyOf(_ u: Double, _ v: Double) -> Key {
            Key(u: Int((u * 50.0).rounded()), v: Int((v * 50.0).rounded()))
        }

        var adj: [Key: [(Int, SIMD2<Double>, Key)]] = [:]
        for (idx, s) in segs.enumerated() {
            let k0 = keyOf(s.u0, s.v0)
            let k1 = keyOf(s.u1, s.v1)
            if k0 == k1 { continue }
            let p0 = SIMD2(s.u0, s.v0)
            let p1 = SIMD2(s.u1, s.v1)
            adj[k0, default: []].append((idx, p1, k1))
            adj[k1, default: []].append((idx, p0, k0))
        }

        var used = Array(repeating: false, count: segs.count)
        var loops: [Loop2D] = []

        for startIdx in 0..<segs.count where !used[startIdx] {
            used[startIdx] = true
            let s0 = segs[startIdx]
            let startKey = keyOf(s0.u0, s0.v0)
            var curKey = keyOf(s0.u1, s0.v1)
            var pts: [SIMD2<Double>] = [SIMD2(s0.u0, s0.v0), SIMD2(s0.u1, s0.v1)]

            var guardSteps = 0
            while curKey != startKey && guardSteps < segs.count + 2 {
                guardSteps += 1
                guard let nextList = adj[curKey],
                      let next = nextList.first(where: { !used[$0.0] }) else { break }
                used[next.0] = true
                pts.append(next.1)
                curKey = next.2
            }

            if pts.count >= 6 {
                if let loop = buildLoop2D(pts) {
                    loops.append(loop)
                }
            }
        }
        return loops
    }

    private static func buildLoop2D(_ pts: [SIMD2<Double>]) -> Loop2D? {
        guard pts.count >= 6 else { return nil }
        var signedArea2 = 0.0
        var cx = 0.0
        var cy = 0.0
        var minU = Double.greatestFiniteMagnitude
        var maxU = -Double.greatestFiniteMagnitude
        var minV = Double.greatestFiniteMagnitude
        var maxV = -Double.greatestFiniteMagnitude

        for i in 0..<pts.count {
            let p0 = pts[i]
            let p1 = pts[(i + 1) % pts.count]
            let cross = p0.x * p1.y - p1.x * p0.y
            signedArea2 += cross
            cx += (p0.x + p1.x) * cross
            cy += (p0.y + p1.y) * cross
            minU = min(minU, p0.x); maxU = max(maxU, p0.x)
            minV = min(minV, p0.y); maxV = max(maxV, p0.y)
        }
        let area = abs(signedArea2) * 0.5
        guard area > 4.0 else { return nil }

        let center: SIMD2<Double>
        if abs(signedArea2) > 1e-6 {
            center = SIMD2(cx / (3.0 * signedArea2), cy / (3.0 * signedArea2))
        } else {
            center = SIMD2((minU + maxU) * 0.5, (minV + maxV) * 0.5)
        }

        var sumR = 0.0
        var minR = Double.greatestFiniteMagnitude
        var maxR = 0.0
        for p in pts {
            let r = hypot(p.x - center.x, p.y - center.y)
            sumR += r
            minR = min(minR, r)
            maxR = max(maxR, r)
        }
        let meanR = sumR / Double(pts.count)
        guard meanR >= 2.0 else { return nil }

        return Loop2D(points: pts, center: center, area: area, meanRadius: meanR, minRadius: minR, maxRadius: maxR)
    }

    private static func matchShaftAndBore(
        loopsA: [Loop2D],
        loopsB: [Loop2D]
    ) -> (shaftIsA: Bool, shaftLoop: Loop2D, boreLoop: Loop2D)? {
        func innerBores(of loops: [Loop2D]) -> [Loop2D] {
            guard loops.count >= 2 else { return [] }
            let sorted = loops.sorted { $0.area > $1.area }
            let outer = sorted[0]
            return sorted.dropFirst().filter { inner in
                let d = hypot(inner.center.x - outer.center.x, inner.center.y - outer.center.y)
                return inner.maxRadius < outer.maxRadius * 0.98 && d < outer.maxRadius
            }
        }

        func bestOuterShaft(of loops: [Loop2D], near bore: Loop2D) -> Loop2D? {
            let sorted = loops.sorted { $0.area > $1.area }
            return sorted.first { cand in
                let d = hypot(cand.center.x - bore.center.x, cand.center.y - bore.center.y)
                return cand.meanRadius >= bore.meanRadius * 0.35
                    && cand.meanRadius <= bore.meanRadius * 1.60
                    && d < bore.maxRadius * 1.4
            }
        }

        var bestScore = Double.greatestFiniteMagnitude
        var bestMatch: (Bool, Loop2D, Loop2D)? = nil

        for boreB in innerBores(of: loopsB) {
            if let shaftA = bestOuterShaft(of: loopsA, near: boreB) {
                let score = abs(boreB.meanRadius - shaftA.meanRadius) + hypot(boreB.center.x - shaftA.center.x, boreB.center.y - shaftA.center.y) * 0.5
                if score < bestScore {
                    bestScore = score
                    bestMatch = (true, shaftA, boreB)
                }
            }
        }
        for boreA in innerBores(of: loopsA) {
            if let shaftB = bestOuterShaft(of: loopsB, near: boreA) {
                let score = abs(boreA.meanRadius - shaftB.meanRadius) + hypot(boreA.center.x - shaftB.center.x, boreA.center.y - shaftB.center.y) * 0.5
                if score < bestScore {
                    bestScore = score
                    bestMatch = (false, shaftB, boreA)
                }
            }
        }
        return bestMatch
    }

    private enum PolarMode { case minRadius, maxRadius }

    /// Samples a 2D closed polygon loop into angular rays from origin.
    private static func polarProfile(loop: Loop2D, origin: SIMD2<Double>, bins: Int, mode: PolarMode) -> [Double?] {
        var out: [Double?] = Array(repeating: nil, count: bins)
        let pts = loop.points
        let n = pts.count
        guard n >= 3 else { return out }

        let twoPi = 2.0 * Double.pi
        for b in 0..<bins {
            let theta = twoPi * Double(b) / Double(bins)
            let dx = cos(theta)
            let dy = sin(theta)
            var bestR: Double? = nil

            for i in 0..<n {
                let p0 = pts[i] - origin
                let p1 = pts[(i + 1) % n] - origin
                let ex = p1.x - p0.x
                let ey = p1.y - p0.y
                let denom = dx * ey - dy * ex
                if abs(denom) < 1e-10 { continue }
                let t = (p0.x * ey - p0.y * ex) / denom
                let s = (p0.x * dy - p0.y * dx) / denom
                if t > 0 && s >= -1e-6 && s <= 1.0 + 1e-6 {
                    if let cur = bestR {
                        bestR = (mode == .maxRadius) ? max(cur, t) : min(cur, t)
                    } else {
                        bestR = t
                    }
                }
            }
            out[b] = bestR
        }
        return out
    }

    private static func classifyISO286(minRadialClearanceMm: Double) -> (iso: String, ansi: String, passed: Bool) {
        if minRadialClearanceMm < -0.005 {
            return ("Interference (Press/Force Fit)", "FN / Interference", false)
        } else if minRadialClearanceMm < 0.005 {
            return ("Transition (ISO H7/k6–H7/n6)", "ANSI LT (Transition)", true)
        } else if minRadialClearanceMm < 0.030 {
            return ("Precision Slip (ISO H7/g6)", "ANSI LC1–LC2", true)
        } else if minRadialClearanceMm < 0.080 {
            return ("Close Running (ISO H7/f7)", "ANSI RC3–RC4", true)
        } else if minRadialClearanceMm < 0.250 {
            return ("Free Running (ISO H8/e8)", "ANSI RC5–RC6", true)
        } else {
            return ("Loose Clearance (ISO H9/d9–H11/c11)", "ANSI RC7–RC9", true)
        }
    }

    private static func analyzeSplineAndKeyway(
        shaftName: String,
        boreName: String,
        axisName: String,
        shaftLoop: Loop2D,
        boreLoop: Loop2D,
        engagementLengthMm: Double
    ) -> SAEJ499SplineCheckResult? {
        let bins = 360
        let rawShaft = polarProfile(loop: shaftLoop, origin: shaftLoop.center, bins: bins, mode: .maxRadius)
        let rawBore = polarProfile(loop: boreLoop, origin: boreLoop.center, bins: bins, mode: .minRadius)
        let sProf = fillPolarGaps(rawShaft)
        let bProf = fillPolarGaps(rawBore)
        guard !sProf.isEmpty, !bProf.isEmpty else { return nil }

        let sMin = sProf.min() ?? 0
        let sMax = sProf.max() ?? 0
        let bMin = bProf.min() ?? 0
        let bMax = bProf.max() ?? 0
        let sToothH = sMax - sMin
        let bToothH = bMax - bMin

        let (shaftN, shaftPower) = dominantHarmonic(profile: sProf, minN: 4, maxN: 36)
        let (boreN, borePower) = dominantHarmonic(profile: bProf, minN: 4, maxN: 36)

        let isSpline = (sToothH >= 0.45 && shaftPower >= 0.22) || (bToothH >= 0.45 && borePower >= 0.22)
        let isKeyway = !isSpline && (detectKeywayNotch(profile: sProf) || detectKeywayNotch(profile: bProf))
        guard isSpline || isKeyway else { return nil }

        let featureKind = isSpline ? "spline" : "keyway"
        let toothCount: Int
        if isSpline {
            toothCount = shaftPower >= borePower ? shaftN : boreN
        } else {
            toothCount = 1
        }

        let periodBins = max(1, bins / max(1, toothCount))
        let dTheta = 2.0 * Double.pi / Double(bins)

        func evaluateShift(_ shiftBins: Int) -> (minClr: Double, overlapArea: Double) {
            var minClr = Double.greatestFiniteMagnitude
            var overlapArea = 0.0
            for k in 0..<bins {
                let sk = (k - shiftBins % bins + bins) % bins
                let rs = sProf[sk]
                let rb = bProf[k]
                let clr = rb - rs
                if clr < minClr { minClr = clr }
                if rs > rb {
                    overlapArea += 0.5 * (rs * rs - rb * rb) * dTheta
                }
            }
            return (minClr, overlapArea)
        }

        let current = evaluateShift(0)
        var bestShift = 0
        var bestEval = current
        for sh in 0..<periodBins {
            let ev = evaluateShift(sh)
            if ev.overlapArea < bestEval.overlapArea - 1e-4 ||
               (abs(ev.overlapArea - bestEval.overlapArea) <= 1e-4 && ev.minClr > bestEval.minClr) {
                bestShift = sh
                bestEval = ev
            }
        }

        let signedBins = bestShift <= periodBins / 2 ? bestShift : bestShift - periodBins
        let optimalDeg = Double(signedBins) * (360.0 / Double(bins))
        let resolves = bestEval.overlapArea < 0.05 && bestEval.minClr >= -0.01
        let passed = current.overlapArea < 0.05 && current.minClr >= -0.01

        let diagnosis: String
        if passed {
            diagnosis = String(format: "Clean %@ engagement (N=%d, min clearance %.2f mm, 0.00 mm² flank overlap).", featureKind, toothCount, current.minClr)
        } else if resolves {
            diagnosis = String(format: "Clocking error: rotating %@ by %+.1f° resolves flank interference (min clearance improves from %.2f mm to %.2f mm).", shaftName, optimalDeg, current.minClr, bestEval.minClr)
        } else {
            diagnosis = String(format: "Profile interference: even at optimal clocking (%+.1f°), %.2f mm² overlap remains (min clearance %.2f mm). Widen female bore major/minor diameter or tooth space width.", optimalDeg, bestEval.overlapArea, bestEval.minClr)
        }

        return SAEJ499SplineCheckResult(
            shaftPart: shaftName,
            borePart: boreName,
            axisName: axisName,
            featureKind: featureKind,
            toothCount: toothCount,
            shaftMajorDiameterMm: 2.0 * sMax,
            shaftMinorDiameterMm: 2.0 * sMin,
            boreMajorDiameterMm: 2.0 * bMax,
            boreMinorDiameterMm: 2.0 * bMin,
            engagementLengthMm: engagementLengthMm,
            currentMinClearanceMm: current.minClr,
            currentOverlapAreaMm2: current.overlapArea,
            optimalClockingDeg: optimalDeg,
            optimalMinClearanceMm: bestEval.minClr,
            optimalOverlapAreaMm2: bestEval.overlapArea,
            clockingResolvesInterference: resolves,
            passed: passed,
            diagnosis: diagnosis
        )
    }

    private static func fillPolarGaps(_ raw: [Double?]) -> [Double] {
        let valid = raw.compactMap { $0 }
        guard valid.count >= raw.count / 2 else { return [] }
        let fallback = median(valid)
        return raw.map { $0 ?? fallback }
    }

    private static func dominantHarmonic(profile: [Double], minN: Int, maxN: Int) -> (n: Int, normalizedPower: Double) {
        let count = profile.count
        guard count > 0 else { return (0, 0) }
        let mean = profile.reduce(0, +) / Double(count)
        let centered = profile.map { $0 - mean }
        let totalEnergy = centered.reduce(0) { $0 + $1 * $1 }
        guard totalEnergy > 1e-6 else { return (0, 0) }

        var bestN = minN
        var bestPower = 0.0
        let twoPiOverN = 2.0 * Double.pi / Double(count)
        for n in minN...maxN {
            var re = 0.0
            var im = 0.0
            for k in 0..<count {
                let ang = twoPiOverN * Double(n * k)
                re += centered[k] * cos(ang)
                im += centered[k] * sin(ang)
            }
            let power = (2.0 * (re * re + im * im) / Double(count)) / totalEnergy
            if power > bestPower {
                bestPower = power
                bestN = n
            }
        }
        return (bestN, bestPower)
    }

    private static func detectKeywayNotch(profile: [Double]) -> Bool {
        guard profile.count >= 36 else { return false }
        let med = median(profile)
        var notchCount = 0
        for r in profile {
            if abs(r - med) >= 0.8 { notchCount += 1 }
        }
        let frac = Double(notchCount) / Double(profile.count)
        return frac >= 0.02 && frac <= 0.20
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        return s.count % 2 == 0 ? (s[mid - 1] + s[mid]) * 0.5 : s[mid]
    }
}

