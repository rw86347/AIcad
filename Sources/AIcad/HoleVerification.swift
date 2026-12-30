import Foundation
import simd

// MARK: - Generic Detected Mounting Hole

struct DetectedHole: Identifiable, Sendable, Equatable {
    var id: Int { index }
    /// 1-based sequential index across all detected mating holes (1 ... N).
    var index: Int
    var partName: String
    var opposingPartName: String
    /// Side of the plate this hole's owning part sits on (-1 = wMin side, +1 = wMax side).
    var partSide: Int
    var center2D: SIMD2<Double>
    /// 3D point on the entry face of the plate, in OpenSCAD world coordinates (mm).
    var center3D: SIMD3<Double>
    var entryFaceW: Double
    var farFaceW: Double
    var plateThicknessMm: Double
    /// Unit vector pointing from the bolt entry side INTO the plate.
    var insertionAxis: SIMD3<Double>
    var partHoleDiameterMm: Double
    var plateHoleDiameterMm: Double?
    var fastener: FastenerSpec
    var isTappedInPlate: Bool
    var label: String

    func jsonObject() -> [String: Any] {
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var obj: [String: Any] = [
            "index": index,
            "label": label,
            "partName": partName,
            "opposingPartName": opposingPartName,
            "partSide": partSide < 0 ? "-" : "+",
            "center2D": [r2(center2D.x), r2(center2D.y)],
            "center3D": [r2(center3D.x), r2(center3D.y), r2(center3D.z)],
            "insertionAxis": [r2(insertionAxis.x), r2(insertionAxis.y), r2(insertionAxis.z)],
            "partHoleDiameterMm": r2(partHoleDiameterMm),
            "fastener": fastener.name,
            "mode": isTappedInPlate ? "tapped" : "through_bolt",
            "isTappedInPlate": isTappedInPlate
        ]
        if let pd = plateHoleDiameterMm {
            obj["plateHoleDiameterMm"] = r2(pd)
        }
        return obj
    }
}

// MARK: - Daylight Ray Test Result

struct DaylightRayResult: Sendable {
    var passed: Bool
    /// Primary reported daylight percentage (0...100) for the active fastener mode.
    var daylightPercent: Double
    var clearRays: Int
    var totalRays: Int
    /// Daylight through the plate alone (verifies straight-through cut).
    var plateThroughPercent: Double
    /// Daylight from outside the entry part through the part's hole and full plate thickness.
    var entryAndPlatePercent: Double
    /// Daylight 2.5 mm past the far face of the plate (through the opposing part's side).
    var farExitPercent: Double
    var farExitClear: Bool
    var blockedBy: String?
    var blockPoint: SIMD3<Double>?
    var detail: String

    func jsonObject() -> [String: Any] {
        func r1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var obj: [String: Any] = [
            "passed": passed,
            "daylightPercent": r1(daylightPercent),
            "clearRays": clearRays,
            "totalRays": totalRays,
            "plateThroughPercent": r1(plateThroughPercent),
            "entryAndPlatePercent": r1(entryAndPlatePercent),
            "farExitPercent": r1(farExitPercent),
            "farExitClear": farExitClear,
            "detail": detail
        ]
        if let blockedBy { obj["blockedBy"] = blockedBy }
        if let p = blockPoint { obj["blockPoint"] = [r2(p.x), r2(p.y), r2(p.z)] }
        return obj
    }
}

// MARK: - 3D Virtual Bolt Insertion Test Result

struct BoltInsertionResult: Sendable {
    var passed: Bool
    var fastenerName: String
    /// "tapped" or "through_bolt"
    var mode: String
    var shankDiameterMm: Double
    var headDiameterMm: Double
    var headHeightMm: Double
    /// Axial coordinate (in plate frame) where the bolt head seats on the entry part.
    var seatW: Double
    /// Axial coordinate where the bolt tip stops.
    var tipW: Double
    /// Axial coordinate where the bolt begins its slide-in path outside the assembly.
    var entryStartW: Double
    /// Minimum radial clearance along the swept path (negative = penetration in mm).
    var minClearanceMm: Double
    var blockedBy: String?
    var collisionPoint: SIMD3<Double>?
    var detail: String

    func jsonObject() -> [String: Any] {
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        var obj: [String: Any] = [
            "passed": passed,
            "fastenerName": fastenerName,
            "mode": mode,
            "shankDiameterMm": r2(shankDiameterMm),
            "headDiameterMm": r2(headDiameterMm),
            "headHeightMm": r2(headHeightMm),
            "seatW": r2(seatW),
            "tipW": r2(tipW),
            "entryStartW": r2(entryStartW),
            "minClearanceMm": r2(minClearanceMm),
            "detail": detail
        ]
        if let blockedBy { obj["blockedBy"] = blockedBy }
        if let p = collisionPoint { obj["collisionPoint"] = [r2(p.x), r2(p.y), r2(p.z)] }
        return obj
    }
}

// MARK: - Combined Per-Hole Result & Report

struct HoleVerificationResult: Sendable {
    var hole: DetectedHole
    var daylight: DaylightRayResult
    var bolt: BoltInsertionResult
    var passed: Bool { daylight.passed && bolt.passed }
    var lightImagePath: String?
    var boltImagePath: String?

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "hole": hole.jsonObject(),
            "passed": passed,
            "daylight": daylight.jsonObject(),
            "bolt": bolt.jsonObject()
        ]
        if let lightImagePath { obj["lightImagePath"] = lightImagePath }
        if let boltImagePath { obj["boltImagePath"] = boltImagePath }
        return obj
    }
}

struct HoleVerificationReport: Sendable {
    var plateName: String
    var partAName: String
    var partBName: String
    var process: ManufacturingProcess
    var results: [HoleVerificationResult]
    var contactSheetPath: String?
    var outputDirectory: String?
    var durationSeconds: Double

    var passCount: Int { results.filter(\.passed).count }
    var failCount: Int { results.filter { !$0.passed }.count }
    var overallPass: Bool { !results.isEmpty && failCount == 0 }

    var summaryLine: String {
        let badge = overallPass ? "PASS" : "FAIL"
        return "Hole Verification \(badge): \(passCount)/\(results.count) holes passed (Light + 3D Bolt) — \(partAName) + \(plateName) + \(partBName)"
    }

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "plate": plateName,
            "partA": partAName,
            "partB": partBName,
            "process": process.rawValue,
            "overallPass": overallPass,
            "passCount": passCount,
            "failCount": failCount,
            "totalHoles": results.count,
            "durationSeconds": (durationSeconds * 1000).rounded() / 1000,
            "summaryLine": summaryLine,
            "holes": results.map { $0.jsonObject() }
        ]
        if let contactSheetPath { obj["contactSheetPath"] = contactSheetPath }
        if let outputDirectory { obj["outputDirectory"] = outputDirectory }
        return obj
    }
}

// MARK: - Detection Context & Wizard State

struct HoleDetectionContext: @unchecked Sendable {
    var plateName: String
    var partAName: String
    var partBName: String
    var frame: CADFitTestRunner.PlateFrame
    var plateTris: [MeshContactAnalyzer.Tri]
    var aTris: [MeshContactAnalyzer.Tri]
    var bTris: [MeshContactAnalyzer.Tri]
    var plateBVH: MeshContactAnalyzer.BVH
    var aBVH: MeshContactAnalyzer.BVH
    var bBVH: MeshContactAnalyzer.BVH
    var sideA: Int
    var sideB: Int
    var holes: [DetectedHole]
}

struct HoleWizardState: Sendable {
    var context: HoleDetectionContext
    var currentPosition: Int = 0
    var decisions: [Int: Bool] = [:]

    var totalHoles: Int { context.holes.count }
    var isComplete: Bool { currentPosition >= context.holes.count }

    var currentHole: DetectedHole? {
        guard currentPosition >= 0 && currentPosition < context.holes.count else { return nil }
        return context.holes[currentPosition]
    }

    var confirmedHoles: [DetectedHole] {
        context.holes.filter { decisions[$0.index] == true }
    }

    mutating func record(important: Bool, holeIndex: Int? = nil) -> DetectedHole? {
        if let idx = holeIndex, let pos = context.holes.firstIndex(where: { $0.index == idx }) {
            decisions[idx] = important
            if pos == currentPosition {
                advanceToNextUnanswered()
            }
            return context.holes[pos]
        }
        guard let hole = currentHole else { return nil }
        decisions[hole.index] = important
        advanceToNextUnanswered()
        return hole
    }

    mutating func markAllRemainingImportant() {
        for hole in context.holes where decisions[hole.index] == nil {
            decisions[hole.index] = true
        }
        currentPosition = context.holes.count
    }

    private mutating func advanceToNextUnanswered() {
        while currentPosition < context.holes.count && decisions[context.holes[currentPosition].index] != nil {
            currentPosition += 1
        }
    }
}

// MARK: - Generic Hole Verification Engine

enum HoleVerificationEngine {

    /// Detects all candidate mounting holes on the mating faces of Part A and Part B.
    static func detectHoles(
        plate: FitTestPartInput,
        partA: FitTestPartInput,
        partB: FitTestPartInput
    ) -> HoleDetectionContext {
        let plateTris = MeshContactAnalyzer.triangles(of: plate.mesh, transform: plate.transform)
        let aTris = MeshContactAnalyzer.triangles(of: partA.mesh, transform: partA.transform)
        let bTris = MeshContactAnalyzer.triangles(of: partB.mesh, transform: partB.transform)
        let plateBVH = MeshContactAnalyzer.BVH(plateTris)
        let aBVH = MeshContactAnalyzer.BVH(aTris)
        let bBVH = MeshContactAnalyzer.BVH(bTris)

        let plateFeats = (plate.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: plate.mesh)).transformed(byMatrix: plate.transform)
        let aFeats = (partA.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: partA.mesh)).transformed(byMatrix: partA.transform)
        let bFeats = (partB.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: partB.mesh)).transformed(byMatrix: partB.transform)

        let frame = CADFitTestRunner.detectPlateFrame(tris: plateTris)
        let sideA = CADFitTestRunner.detectPartSide(tris: aTris, frame: frame)
        let sideB = CADFitTestRunner.detectPartSide(tris: bTris, frame: frame)

        let plateFaceWA = sideA < 0 ? frame.wMin : frame.wMax
        let plateFaceWB = sideB < 0 ? frame.wMin : frame.wMax
        let plateOutwardA = frame.axis * Double(sideA)
        let plateOutwardB = frame.axis * Double(sideB)

        let rawHolesA = CADFitTestRunner.matingFaceHoles(in: aFeats, towardPlateNormal: -plateOutwardA, plateFaceW: plateFaceWA, frame: frame)
        let rawHolesB = CADFitTestRunner.matingFaceHoles(in: bFeats, towardPlateNormal: -plateOutwardB, plateFaceW: plateFaceWB, frame: frame)

        let plateHoles = CADFitTestRunner.deduplicatePlateFeatures(plateFeats.holes, isBore: false, frame: frame)
        let plateBores = CADFitTestRunner.deduplicatePlateFeatures(plateFeats.bores, isBore: true, frame: frame)
        let allPlateCircular = plateHoles + plateBores

        // Deterministic sort by angle around plate origin so numbering is stable across runs.
        func sortHoles(_ list: [MeshCircularFeature]) -> [MeshCircularFeature] {
            list.sorted { a, b in
                let pa = frame.project2D(a.center)
                let pb = frame.project2D(b.center)
                let angA = atan2(pa.y, pa.x)
                let angB = atan2(pb.y, pb.x)
                if abs(angA - angB) > 1e-3 { return angA < angB }
                return simd_length(pa) < simd_length(pb)
            }
        }

        var detected: [DetectedHole] = []
        var nextIndex = 1

        func appendHoles(
            _ list: [MeshCircularFeature],
            partName: String,
            opposingName: String,
            side: Int
        ) {
            let entryW = side < 0 ? frame.wMin : frame.wMax
            let farW = side < 0 ? frame.wMax : frame.wMin
            let axis = -frame.axis * Double(side)
            var localNum = 1
            for h in sortHoles(list) {
                let c2 = frame.project2D(h.center)
                let spec = FastenerSpec.match(holeDiameterMm: h.diameterMm)
                let matchedPlate = CADFitTestRunner.nearestPlateHole(c2, in: allPlateCircular)
                let tapped: Bool
                if let pd = matchedPlate?.diameterMm {
                    tapped = spec.isTappedPlateHole(diameterMm: pd, plateThicknessMm: frame.thickness)
                } else {
                    tapped = false
                }
                let c3 = frame.point(u: c2.x, v: c2.y, w: entryW)
                detected.append(DetectedHole(
                    index: nextIndex,
                    partName: partName,
                    opposingPartName: opposingName,
                    partSide: side,
                    center2D: c2,
                    center3D: c3,
                    entryFaceW: entryW,
                    farFaceW: farW,
                    plateThicknessMm: frame.thickness,
                    insertionAxis: axis,
                    partHoleDiameterMm: h.diameterMm,
                    plateHoleDiameterMm: matchedPlate?.diameterMm,
                    fastener: spec,
                    isTappedInPlate: tapped,
                    label: "\(partName) #\(localNum) · \(spec.name)"
                ))
                nextIndex += 1
                localNum += 1
            }
        }

        appendHoles(rawHolesA, partName: partA.name, opposingName: partB.name, side: sideA)
        appendHoles(rawHolesB, partName: partB.name, opposingName: partA.name, side: sideB)

        return HoleDetectionContext(
            plateName: plate.name,
            partAName: partA.name,
            partBName: partB.name,
            frame: frame,
            plateTris: plateTris,
            aTris: aTris,
            bTris: bTris,
            plateBVH: plateBVH,
            aBVH: aBVH,
            bBVH: bBVH,
            sideA: sideA,
            sideB: sideB,
            holes: detected
        )
    }

    // MARK: - Daylight Ray Test ("Shine Light Through It")

    /// Deterministic concentric-ring ray bundle (61 rays: 1 + 6 + 12 + 18 + 24) inside radius `r`.
    static func rayBundleOffsets(radius r: Double) -> [SIMD2<Double>] {
        var pts: [SIMD2<Double>] = [.zero]
        let rings: [(Double, Int)] = [
            (0.25, 6),
            (0.50, 12),
            (0.75, 18),
            (0.95, 24)
        ]
        for (frac, count) in rings {
            let rad = r * frac
            for k in 0..<count {
                let ang = (2.0 * .pi * Double(k)) / Double(count)
                pts.append(SIMD2(rad * cos(ang), rad * sin(ang)))
            }
        }
        return pts
    }

    private static func filterNearCylinder(
        tris: [MeshContactAnalyzer.Tri],
        center2D: SIMD2<Double>,
        radius: Double,
        frame: CADFitTestRunner.PlateFrame
    ) -> [MeshContactAnalyzer.Tri] {
        let r2 = (radius + 0.05) * (radius + 0.05)
        return tris.filter { t in
            let u0 = frame.project2D(t.a)
            let u1 = frame.project2D(t.b)
            let u2 = frame.project2D(t.c)
            let lo = simd_min(u0, simd_min(u1, u2))
            let hi = simd_max(u0, simd_max(u1, u2))
            let dx = max(lo.x - center2D.x, 0, center2D.x - hi.x)
            let dy = max(lo.y - center2D.y, 0, center2D.y - hi.y)
            return dx * dx + dy * dy <= r2
        }
    }

    private static func rayBundleBlocked(
        center2D: SIMD2<Double>,
        offsets: [SIMD2<Double>],
        wLo: Double,
        wHi: Double,
        tris: [MeshContactAnalyzer.Tri],
        frame: CADFitTestRunner.PlateFrame
    ) -> (clearCount: Int, firstHit: SIMD3<Double>?) {
        var clearCount = 0
        var firstHit: SIMD3<Double>? = nil
        for off in offsets {
            let uv = center2D + off
            var hitW: Double? = nil
            for t in tris {
                let ws = [frame.w(t.a), frame.w(t.b), frame.w(t.c)]
                if ws.max()! < wLo || ws.min()! > wHi { continue }
                if let w = CADFitTestRunner.axialHit(uv: uv, t: t, frame: frame), w >= wLo && w <= wHi {
                    hitW = w
                    break
                }
            }
            if let hitW {
                if firstHit == nil {
                    firstHit = frame.point(u: uv.x, v: uv.y, w: hitW)
                }
            } else {
                clearCount += 1
            }
        }
        return (clearCount, firstHit)
    }

    static func runDaylightTest(
        hole: DetectedHole,
        context: HoleDetectionContext
    ) -> DaylightRayResult {
        let frame = context.frame
        let isPartA = (hole.partName == context.partAName && hole.partSide == context.sideA)
        let ownTris = isPartA ? context.aTris : context.bTris
        let oppTris = isPartA ? context.bTris : context.aTris

        let nominalD = min(hole.partHoleDiameterMm, hole.plateHoleDiameterMm ?? hole.partHoleDiameterMm)
        // Inset by 0.15 mm to stay inside faceted STL cylinder walls while catching any real misalignment/intrusion.
        let rTest = max(0.25, nominalD * 0.5 - 0.15)
        let offsets = rayBundleOffsets(radius: rTest)
        let total = offsets.count

        let nearPlate = filterNearCylinder(tris: context.plateTris, center2D: hole.center2D, radius: rTest, frame: frame)
        let nearOwn = filterNearCylinder(tris: ownTris, center2D: hole.center2D, radius: rTest, frame: frame)
        let nearOpp = filterNearCylinder(tris: oppTris, center2D: hole.center2D, radius: rTest, frame: frame)

        // 1. Plate through-cut daylight: from 1.0 mm below wMin to 1.0 mm above wMax against Plate alone.
        let plateRes = rayBundleBlocked(
            center2D: hole.center2D,
            offsets: offsets,
            wLo: frame.wMin - 1.0,
            wHi: frame.wMax + 1.0,
            tris: nearPlate,
            frame: frame
        )
        let platePct = (Double(plateRes.clearCount) / Double(total)) * 100.0

        // 2. Entry part + Plate daylight: from well outside entry part through its hole and through the plate.
        let ownWs = ownTris.flatMap { [frame.w($0.a), frame.w($0.b), frame.w($0.c)] }
        let entryOuterW: Double
        if hole.partSide < 0 {
            entryOuterW = (ownWs.min() ?? (hole.entryFaceW - 20.0)) - 5.0
        } else {
            entryOuterW = (ownWs.max() ?? (hole.entryFaceW + 20.0)) + 5.0
        }
        // Stop 0.05 mm short of farFaceW so an opposing part sitting flush on farFaceW does not falsely trip the entry+plate check.
        let stopW = hole.farFaceW + Double(hole.partSide) * 0.05
        let epLo = min(entryOuterW, stopW)
        let epHi = max(entryOuterW, stopW)

        // Check entry part and plate separately so we know exactly which mesh blocked a ray.
        let ownRes = rayBundleBlocked(center2D: hole.center2D, offsets: offsets, wLo: epLo, wHi: epHi, tris: nearOwn, frame: frame)
        let epCombined = rayBundleBlocked(center2D: hole.center2D, offsets: offsets, wLo: epLo, wHi: epHi, tris: nearOwn + nearPlate, frame: frame)
        let entryPlatePct = (Double(epCombined.clearCount) / Double(total)) * 100.0

        // 3. Opposing part inside plate slab (never allowed even for tapped holes) and 2.5 mm past far face.
        let oppInPlate = rayBundleBlocked(
            center2D: hole.center2D,
            offsets: offsets,
            wLo: frame.wMin + 0.05,
            wHi: frame.wMax - 0.05,
            tris: nearOpp,
            frame: frame
        )
        let farA = hole.farFaceW + Double(hole.partSide) * 0.02
        let farB = hole.farFaceW - Double(hole.partSide) * 2.5
        let farRes = rayBundleBlocked(
            center2D: hole.center2D,
            offsets: offsets,
            wLo: min(farA, farB),
            wHi: max(farA, farB),
            tris: nearOpp,
            frame: frame
        )
        let farPct = (Double(farRes.clearCount) / Double(total)) * 100.0
        let farClear = (farRes.clearCount == total) && (oppInPlate.clearCount == total)

        let passed: Bool
        let activeClear: Int
        let blockedBy: String?
        let blockPoint: SIMD3<Double>?
        let detail: String

        if plateRes.clearCount < total {
            passed = false
            activeClear = plateRes.clearCount
            blockedBy = context.plateName
            blockPoint = plateRes.firstHit
            detail = String(format: "%@ blocks %.1f%% of through-hole light rays (%d/%d clear; blind, missing, or shifted hole).", context.plateName, 100.0 - platePct, plateRes.clearCount, total)
        } else if ownRes.clearCount < total {
            passed = false
            activeClear = ownRes.clearCount
            blockedBy = hole.partName
            blockPoint = ownRes.firstHit
            detail = String(format: "%@ blocks %.1f%% of entry-side light rays (%d/%d clear).", hole.partName, 100.0 - (Double(ownRes.clearCount) / Double(total) * 100.0), ownRes.clearCount, total)
        } else if oppInPlate.clearCount < total {
            passed = false
            activeClear = oppInPlate.clearCount
            blockedBy = hole.opposingPartName
            blockPoint = oppInPlate.firstHit
            detail = String(format: "%@ intrudes inside %@ hole bore (%d/%d clear).", hole.opposingPartName, context.plateName, oppInPlate.clearCount, total)
        } else if !hole.isTappedInPlate && !farClear {
            passed = false
            activeClear = farRes.clearCount
            blockedBy = hole.opposingPartName
            blockPoint = farRes.firstHit
            detail = String(format: "Through-bolt exit blocked by %@ (%.1f%% daylight past far face; %d/%d clear).", hole.opposingPartName, farPct, farRes.clearCount, total)
        } else {
            passed = true
            activeClear = total
            blockedBy = nil
            blockPoint = nil
            if farClear {
                detail = "100% full-assembly daylight (\(total)/\(total) rays clear through \(hole.partName), \(context.plateName), and far exit)."
            } else {
                detail = String(format: "100%% plate & entry daylight (%d/%d rays clear); tapped %@ in %.2f mm plate (far face covered by %@ — valid for tapped blind-ended engagement).", total, total, hole.fastener.name, hole.plateThicknessMm, hole.opposingPartName)
            }
        }

        return DaylightRayResult(
            passed: passed,
            daylightPercent: (Double(activeClear) / Double(total)) * 100.0,
            clearRays: activeClear,
            totalRays: total,
            plateThroughPercent: platePct,
            entryAndPlatePercent: entryPlatePct,
            farExitPercent: farPct,
            farExitClear: farClear,
            blockedBy: blockedBy,
            blockPoint: blockPoint,
            detail: detail
        )
    }

    // MARK: - Full-Path 3D Virtual Bolt Insertion Test

    static func runBoltInsertionTest(
        hole: DetectedHole,
        context: HoleDetectionContext
    ) -> BoltInsertionResult {
        let frame = context.frame
        let spec = hole.fastener
        let side = hole.partSide
        let isPartA = (hole.partName == context.partAName && hole.partSide == context.sideA)
        let ownTris = isPartA ? context.aTris : context.bTris
        let ownBVH = isPartA ? context.aBVH : context.bBVH
        let oppTris = isPartA ? context.bTris : context.aTris
        let oppBVH = isPartA ? context.bBVH : context.aBVH

        let plateHoleR = (hole.plateHoleDiameterMm ?? spec.nominalDiameterMm) * 0.5
        let headR = spec.shcsHeadDiameterMm * 0.5
        let headH = spec.shcsHeadHeightMm

        // Find the bolt head seating surface on the entry part's outer face.
        let seatW = CADFitTestRunner.seatingSurfaceW(
            center2D: hole.center2D,
            innerRadius: max(plateHoleR + 0.15, spec.nominalDiameterMm * 0.5 + 0.15),
            outerRadius: headR,
            side: side,
            plateFaceW: hole.entryFaceW,
            tris: ownTris,
            frame: frame
        ) ?? (hole.entryFaceW + Double(side) * 4.0)

        let entryStartW = seatW + Double(side) * (headH + 18.0)

        // Where the bolt tip stops:
        // - Tapped into plate: engages into the steel plate, stopping at least 1.0 mm short of the far face so it does not poke into the opposing part.
        // - Through-bolt: emerges past farFaceW to engage a hex nut + 2.0 mm thread protrusion.
        let tipW: Double
        if hole.isTappedInPlate {
            let maxEngagement = max(2.0, frame.thickness - 1.0)
            let targetEngagement = min(maxEngagement, max(spec.nominalDiameterMm * 1.5, 5.0))
            tipW = hole.entryFaceW - Double(side) * targetEngagement
        } else {
            tipW = hole.farFaceW - Double(side) * (spec.hexNutHeightMm + 2.0)
        }

        // 1a. Check full bolt head clearance zone (seatW + 0.35 mm out to headH + 4.0 mm above seat).
        let headStopW = seatW + Double(side) * 0.35
        let headZoneEndW = seatW + Double(side) * (headH + 4.0)
        let headLo = min(headStopW, headZoneEndW)
        let headHi = max(headStopW, headZoneEndW)

        let headOwn = CADFitTestRunner.cylinderIntrusion(
            center2D: hole.center2D, radius: headR, wStart: headLo, wEnd: headHi,
            tris: ownTris, bvh: ownBVH, frame: frame
        )
        let headPlate = CADFitTestRunner.cylinderIntrusion(
            center2D: hole.center2D, radius: headR, wStart: headLo, wEnd: headHi,
            tris: context.plateTris, bvh: context.plateBVH, frame: frame
        )
        let headOpp = CADFitTestRunner.cylinderIntrusion(
            center2D: hole.center2D, radius: headR, wStart: headLo, wEnd: headHi,
            tris: oppTris, bvh: oppBVH, frame: frame
        )

        // 1b. Check hex-key / driver approach path above the bolt head (headZoneEndW to entryStartW).
        let driverR = max(spec.nominalDiameterMm * 0.5, headR * 0.50)
        let drvLo = min(headZoneEndW, entryStartW)
        let drvHi = max(headZoneEndW, entryStartW)
        let driverOwn = CADFitTestRunner.cylinderIntrusion(
            center2D: hole.center2D, radius: driverR, wStart: drvLo, wEnd: drvHi,
            tris: ownTris, bvh: ownBVH, frame: frame
        )
        let driverOpp = CADFitTestRunner.cylinderIntrusion(
            center2D: hole.center2D, radius: driverR, wStart: drvLo, wEnd: drvHi,
            tris: oppTris, bvh: oppBVH, frame: frame
        )

        // 2. Check shank inside entry part (from seatW to entryFaceW).
        let shankEntryR = max(0.3, spec.nominalDiameterMm * 0.5 - 0.12)
        let entryLo = min(seatW, hole.entryFaceW) + 0.15
        let entryHi = max(seatW, hole.entryFaceW) - 0.15
        let shankOwn = entryHi > entryLo
            ? CADFitTestRunner.cylinderIntrusion(
                center2D: hole.center2D, radius: shankEntryR, wStart: entryLo, wEnd: entryHi,
                tris: ownTris, bvh: ownBVH, frame: frame
              )
            : CADFitTestRunner.CylinderIntrusion(hit: false, penetrationMm: 0, point: nil)

        // 3. Check shank inside plate (from entryFaceW to tipW, clamped to plate bounds for tapped).
        let shankPlateR = max(0.3, (hole.isTappedInPlate ? spec.tapDrillMm * 0.5 : spec.nominalDiameterMm * 0.5) - 0.12)
        let plateSegEnd = hole.isTappedInPlate ? tipW : hole.farFaceW
        let plateLo = min(hole.entryFaceW, plateSegEnd) + 0.10
        let plateHi = max(hole.entryFaceW, plateSegEnd) - 0.10
        let shankPlate = plateHi > plateLo
            ? CADFitTestRunner.cylinderIntrusion(
                center2D: hole.center2D, radius: shankPlateR, wStart: plateLo, wEnd: plateHi,
                tris: context.plateTris, bvh: context.plateBVH, frame: frame
              )
            : CADFitTestRunner.CylinderIntrusion(hit: false, penetrationMm: 0, point: nil)
        let shankOppInPlate = plateHi > plateLo
            ? CADFitTestRunner.cylinderIntrusion(
                center2D: hole.center2D, radius: shankPlateR, wStart: plateLo, wEnd: plateHi,
                tris: oppTris, bvh: oppBVH, frame: frame
              )
            : CADFitTestRunner.CylinderIntrusion(hit: false, penetrationMm: 0, point: nil)

        // 4. For through-bolt, check nut & emerging shank past farFaceW against opposing part.
        var nutOpp = CADFitTestRunner.CylinderIntrusion(hit: false, penetrationMm: 0, point: nil)
        if !hole.isTappedInPlate {
            let nutR = spec.hexNutAcrossCornersMm * 0.5 + 0.10
            let nutStart = hole.farFaceW - Double(side) * 0.10
            let nutLo = min(nutStart, tipW)
            let nutHi = max(nutStart, tipW)
            nutOpp = CADFitTestRunner.cylinderIntrusion(
                center2D: hole.center2D, radius: nutR, wStart: nutLo, wEnd: nutHi,
                tris: oppTris, bvh: oppBVH, frame: frame
            )
        }

        // Aggregate worst collision (ignore grazing <= 0.12 mm on faceted walls).
        let candidates: [(String, String, CADFitTestRunner.CylinderIntrusion)] = [
            (hole.partName, "bolt head seat/clearance zone", headOwn),
            (context.plateName, "bolt head seat/clearance zone", headPlate),
            (hole.opposingPartName, "bolt head seat/clearance zone", headOpp),
            (hole.partName, "hex-key/driver approach path", driverOwn),
            (hole.opposingPartName, "hex-key/driver approach path", driverOpp),
            (hole.partName, "entry shank bore", shankOwn),
            (context.plateName, "plate bore", shankPlate),
            (hole.opposingPartName, "plate bore", shankOppInPlate),
            (hole.opposingPartName, "far-side nut/exit zone", nutOpp)
        ]

        let worst = candidates
            .filter { $0.2.hit && $0.2.penetrationMm > 0.12 }
            .max(by: { $0.2.penetrationMm < $1.2.penetrationMm })

        if let worst {
            let p = worst.2.point
            let ptStr = p.map { String(format: "(%.2f, %.2f, %.2f)", $0.x, $0.y, $0.z) } ?? ""
            return BoltInsertionResult(
                passed: false,
                fastenerName: "\(spec.name) SHCS",
                mode: hole.isTappedInPlate ? "tapped" : "through_bolt",
                shankDiameterMm: spec.nominalDiameterMm,
                headDiameterMm: spec.shcsHeadDiameterMm,
                headHeightMm: headH,
                seatW: seatW,
                tipW: tipW,
                entryStartW: entryStartW,
                minClearanceMm: -worst.2.penetrationMm,
                blockedBy: worst.0,
                collisionPoint: p,
                detail: String(format: "%@ SHCS blocked along %@ by %@ (%.2f mm interference at %@).", spec.name, worst.1, worst.0, worst.2.penetrationMm, ptStr)
            )
        }

        let radialClearance = max(0, plateHoleR - (hole.isTappedInPlate ? spec.tapDrillMm * 0.5 : spec.nominalDiameterMm * 0.5))
        let engagementMm = abs(hole.entryFaceW - tipW)
        let modeDesc = hole.isTappedInPlate
            ? String(format: "tapped %.1f mm into %.2f mm plate (stops %.1f mm short of far face)", engagementMm, frame.thickness, max(0, frame.thickness - engagementMm))
            : "through-bolt + hex nut clear on far side"

        return BoltInsertionResult(
            passed: true,
            fastenerName: "\(spec.name) SHCS",
            mode: hole.isTappedInPlate ? "tapped" : "through_bolt",
            shankDiameterMm: spec.nominalDiameterMm,
            headDiameterMm: spec.shcsHeadDiameterMm,
            headHeightMm: headH,
            seatW: seatW,
            tipW: tipW,
            entryStartW: entryStartW,
            minClearanceMm: radialClearance,
            blockedBy: nil,
            collisionPoint: nil,
            detail: "\(spec.name) SHCS slides cleanly from entry to seat (\(modeDesc))."
        )
    }

    // MARK: - Run Full Verification on Selected Holes

    static func verify(
        context: HoleDetectionContext,
        holeIndices: [Int]? = nil,
        process: ManufacturingProcess = .auto
    ) -> HoleVerificationReport {
        let t0 = CFAbsoluteTimeGetCurrent()
        let selected: [DetectedHole]
        if let indices = holeIndices, !indices.isEmpty {
            let set = Set(indices)
            selected = context.holes.filter { set.contains($0.index) }
        } else {
            selected = context.holes
        }

        var results: [HoleVerificationResult] = []
        for hole in selected {
            let daylight = runDaylightTest(hole: hole, context: context)
            let bolt = runBoltInsertionTest(hole: hole, context: context)
            results.append(HoleVerificationResult(
                hole: hole,
                daylight: daylight,
                bolt: bolt,
                lightImagePath: nil,
                boltImagePath: nil
            ))
        }

        return HoleVerificationReport(
            plateName: context.plateName,
            partAName: context.partAName,
            partBName: context.partBName,
            process: process,
            results: results,
            contactSheetPath: nil,
            outputDirectory: nil,
            durationSeconds: CFAbsoluteTimeGetCurrent() - t0
        )
    }
}

