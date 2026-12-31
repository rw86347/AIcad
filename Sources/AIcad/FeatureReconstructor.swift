import Foundation
import simd

// MARK: - Feature Reconstruction Models

enum ReconstructFeatureType: String, Codable, CaseIterable, Sendable {
    case splineShaft = "spline_shaft"
    case keyedShaft = "keyed_shaft"
    case pilotBore = "pilot_bore"
    case flangeRing = "flange_ring"

    static func parse(_ raw: String?) -> ReconstructFeatureType {
        guard let raw else { return .splineShaft }
        let norm = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if let exact = ReconstructFeatureType(rawValue: norm) { return exact }
        if norm.contains("key") { return .keyedShaft }
        if norm.contains("bore") || norm.contains("pilot") { return .pilotBore }
        if norm.contains("flange") || norm.contains("ring") { return .flangeRing }
        return .splineShaft
    }

    var displayName: String {
        switch self {
        case .splineShaft: return "Spline Shaft"
        case .keyedShaft: return "Keyed Shaft"
        case .pilotBore: return "Pilot Bore"
        case .flangeRing: return "Flange Ring"
        }
    }
}

struct OEMFeatureStandard: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var standard: String
    var featureType: ReconstructFeatureType
    var toothCount: Int
    var majorDiameterMm: Double
    var minorDiameterMm: Double
    var toothOrKeyWidthMm: Double
    var pilotTipDiameterMm: Double?
    var pilotTipLengthMm: Double?
    var majorDeltaMm: Double
    var matchScore: Double

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        var o: [String: Any] = [
            "id": id,
            "name": name,
            "standard": standard,
            "featureType": featureType.rawValue,
            "toothCount": toothCount,
            "majorDiameterMm": r3(majorDiameterMm),
            "minorDiameterMm": r3(minorDiameterMm),
            "toothOrKeyWidthMm": r3(toothOrKeyWidthMm),
            "majorDeltaMm": r3(majorDeltaMm),
            "matchScore": r3(matchScore)
        ]
        if let p = pilotTipDiameterMm { o["pilotTipDiameterMm"] = r3(p) }
        if let l = pilotTipLengthMm { o["pilotTipLengthMm"] = r3(l) }
        return o
    }
}

struct FeatureReconstructionResult: Sendable {
    var featureType: ReconstructFeatureType
    var axisName: String
    var axisSign: Double                // +1 or -1 direction of protruding feature
    var worldCenterline: [Double]       // [x, y, z] at feature midpoint
    var trimPlaneCoordMm: Double        // Plane along axis where noisy scan is trimmed
    var featureStartCoordMm: Double
    var featureEndCoordMm: Double
    var featureLengthMm: Double
    var measuredToothCount: Int
    var measuredMajorDiameterMm: Double
    var measuredMinorDiameterMm: Double
    var measuredToothOrKeyWidthMm: Double
    var pilotTipDiameterMm: Double?
    var pilotTipLengthMm: Double?
    var oemMatch: OEMFeatureStandard?
    var sourceImportPath: String
    var generatedSCAD: String
    var summary: String
    var computeMilliseconds: Double

    func jsonObject() -> [String: Any] {
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        var o: [String: Any] = [
            "ok": true,
            "featureType": featureType.rawValue,
            "axis": axisName,
            "axisSign": axisSign,
            "worldCenterlineMm": worldCenterline.map(r3),
            "trimPlaneCoordMm": r3(trimPlaneCoordMm),
            "featureStartCoordMm": r3(featureStartCoordMm),
            "featureEndCoordMm": r3(featureEndCoordMm),
            "featureLengthMm": r3(featureLengthMm),
            "measuredToothCount": measuredToothCount,
            "measuredMajorDiameterMm": r3(measuredMajorDiameterMm),
            "measuredMinorDiameterMm": r3(measuredMinorDiameterMm),
            "measuredToothOrKeyWidthMm": r3(measuredToothOrKeyWidthMm),
            "sourceImportPath": sourceImportPath,
            "generatedSCAD": generatedSCAD,
            "summary": summary,
            "computeMs": r3(computeMilliseconds)
        ]
        if let p = pilotTipDiameterMm { o["pilotTipDiameterMm"] = r3(p) }
        if let l = pilotTipLengthMm { o["pilotTipLengthMm"] = r3(l) }
        if let oem = oemMatch { o["oemMatch"] = oem.jsonObject() }
        return o
    }

    func aiContextText() -> String {
        func f2(_ v: Double) -> String { String(format: "%.2f", v) }
        var lines: [String] = []
        lines.append("=== Parametric Feature Reconstruction (\(featureType.displayName)) ===")
        let cStr = worldCenterline.map(f2).joined(separator: ", ")
        lines.append("Axis: \(axisSign >= 0 ? "+" : "-")\(axisName) | Centerline: (\(cStr)) mm | Trim Plane: \(axisName)=\(f2(trimPlaneCoordMm)) mm")
        lines.append("Axial Span: \(f2(featureStartCoordMm))..\(f2(featureEndCoordMm)) mm (L=\(f2(featureLengthMm)) mm)")
        lines.append("Measured Scan: N=\(measuredToothCount), Major Ø\(f2(measuredMajorDiameterMm)) mm, Minor Ø\(f2(measuredMinorDiameterMm)) mm, Tooth/Key Width \(f2(measuredToothOrKeyWidthMm)) mm")
        if let p = pilotTipDiameterMm, let l = pilotTipLengthMm {
            lines.append("Pilot Tip: Ø\(f2(p)) mm × \(f2(l)) mm")
        }
        if let oem = oemMatch {
            lines.append("Closest OEM Standard: \(oem.name) (\(oem.standard)) — Major Ø\(f2(oem.majorDiameterMm)) mm (Δ\(f2(oem.majorDeltaMm)) mm), Minor Ø\(f2(oem.minorDiameterMm)) mm, Width \(f2(oem.toothOrKeyWidthMm)) mm")
        }
        lines.append("Hybrid OpenSCAD generated (\(generatedSCAD.count) chars) preserving scanned housing and replacing the noisy \(featureType.displayName.lowercased()) coaxially.")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Feature Reconstructor Engine

enum FeatureReconstructor {
    struct StandardSpec: Sendable {
        var id: String
        var name: String
        var standard: String
        var featureType: ReconstructFeatureType
        var toothCount: Int
        var majorDiameterMm: Double
        var minorDiameterMm: Double
        var toothOrKeyWidthMm: Double
        var pilotTipDiameterMm: Double?
        var pilotTipLengthMm: Double?
    }

    static let oemCatalog: [StandardSpec] = [
        // SAE J499 Spline Shafts
        StandardSpec(id: "sae_10_1_1_16", name: "Ford T5 / Tremec 1-1/16\"-10 Spline", standard: "SAE J499", featureType: .splineShaft, toothCount: 10, majorDiameterMm: 26.99, minorDiameterMm: 23.21, toothOrKeyWidthMm: 4.21, pilotTipDiameterMm: 16.97, pilotTipLengthMm: 19.0),
        StandardSpec(id: "sae_10_1_1_8", name: "GM Muncie / BorgWarner 1-1/8\"-10 Spline", standard: "SAE J499", featureType: .splineShaft, toothCount: 10, majorDiameterMm: 28.58, minorDiameterMm: 24.58, toothOrKeyWidthMm: 4.46, pilotTipDiameterMm: 15.00, pilotTipLengthMm: 19.0),
        StandardSpec(id: "sae_10_1_3_8", name: "Heavy-Duty 1-3/8\"-10 Spline", standard: "SAE J499", featureType: .splineShaft, toothCount: 10, majorDiameterMm: 34.93, minorDiameterMm: 30.04, toothOrKeyWidthMm: 5.45, pilotTipDiameterMm: 19.05, pilotTipLengthMm: 22.0),
        StandardSpec(id: "sae_26_1_1_8", name: "GM T56 / Tremec 1-1/8\"-26 Spline", standard: "SAE J499", featureType: .splineShaft, toothCount: 26, majorDiameterMm: 28.58, minorDiameterMm: 26.04, toothOrKeyWidthMm: 1.73, pilotTipDiameterMm: 15.00, pilotTipLengthMm: 19.0),
        StandardSpec(id: "sae_23_1_0", name: "Chrysler 1\"-23 Spline", standard: "SAE J499", featureType: .splineShaft, toothCount: 23, majorDiameterMm: 25.40, minorDiameterMm: 22.80, toothOrKeyWidthMm: 1.70, pilotTipDiameterMm: 19.05, pilotTipLengthMm: 18.0),
        // NEMA / ANSI B17.1 & ISO Keyed Shafts
        StandardSpec(id: "nema_1_1_8_keyed", name: "NetGain HyPer 9 / NEMA 1-1/8\" Keyed Shaft", standard: "NEMA / ANSI B17.1", featureType: .keyedShaft, toothCount: 1, majorDiameterMm: 28.575, minorDiameterMm: 25.40, toothOrKeyWidthMm: 6.35, pilotTipDiameterMm: nil, pilotTipLengthMm: nil),
        StandardSpec(id: "nema_1_0_keyed", name: "NEMA 1\" Keyed Shaft (1/4\" Key)", standard: "NEMA / ANSI B17.1", featureType: .keyedShaft, toothCount: 1, majorDiameterMm: 25.40, minorDiameterMm: 22.225, toothOrKeyWidthMm: 6.35, pilotTipDiameterMm: nil, pilotTipLengthMm: nil),
        StandardSpec(id: "nema_7_8_keyed", name: "NEMA 7/8\" Keyed Shaft (3/16\" Key)", standard: "NEMA / ANSI B17.1", featureType: .keyedShaft, toothCount: 1, majorDiameterMm: 22.225, minorDiameterMm: 19.84, toothOrKeyWidthMm: 4.76, pilotTipDiameterMm: nil, pilotTipLengthMm: nil),
        StandardSpec(id: "din_28_keyed", name: "ISO Metric Ø28 mm Keyed Shaft (8 mm Key)", standard: "DIN 6885", featureType: .keyedShaft, toothCount: 1, majorDiameterMm: 28.00, minorDiameterMm: 24.00, toothOrKeyWidthMm: 8.00, pilotTipDiameterMm: nil, pilotTipLengthMm: nil)
    ]

    /// Matches measured feature parameters against the OEM standard catalog.
    static func matchOEMStandard(
        featureType: ReconstructFeatureType,
        toothCount: Int,
        majorDiameterMm: Double,
        minorDiameterMm: Double,
        overrideStandardID: String? = nil
    ) -> OEMFeatureStandard? {
        if let id = overrideStandardID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           let exact = oemCatalog.first(where: { $0.id.lowercased() == id || $0.name.lowercased().contains(id) }) {
            return OEMFeatureStandard(
                id: exact.id, name: exact.name, standard: exact.standard,
                featureType: exact.featureType, toothCount: exact.toothCount,
                majorDiameterMm: exact.majorDiameterMm, minorDiameterMm: exact.minorDiameterMm,
                toothOrKeyWidthMm: exact.toothOrKeyWidthMm,
                pilotTipDiameterMm: exact.pilotTipDiameterMm, pilotTipLengthMm: exact.pilotTipLengthMm,
                majorDeltaMm: majorDiameterMm - exact.majorDiameterMm, matchScore: 1.0
            )
        }

        let candidates = oemCatalog.filter { $0.featureType == featureType }
        guard !candidates.isEmpty else { return nil }

        var best: (StandardSpec, Double)? = nil
        for spec in candidates {
            let toothPenalty = featureType == .splineShaft ? Double(abs(spec.toothCount - toothCount)) * 4.0 : 0.0
            let majorDiff = abs(spec.majorDiameterMm - majorDiameterMm)
            let minorDiff = abs(spec.minorDiameterMm - minorDiameterMm) * 0.5
            let dist = toothPenalty + majorDiff + minorDiff
            if best == nil || dist < best!.1 {
                best = (spec, dist)
            }
        }
        guard let (chosen, dist) = best else { return nil }
        let score = max(0.0, min(1.0, 1.0 / (1.0 + dist * 0.15)))
        return OEMFeatureStandard(
            id: chosen.id, name: chosen.name, standard: chosen.standard,
            featureType: chosen.featureType, toothCount: chosen.toothCount,
            majorDiameterMm: chosen.majorDiameterMm, minorDiameterMm: chosen.minorDiameterMm,
            toothOrKeyWidthMm: chosen.toothOrKeyWidthMm,
            pilotTipDiameterMm: chosen.pilotTipDiameterMm, pilotTipLengthMm: chosen.pilotTipLengthMm,
            majorDeltaMm: majorDiameterMm - chosen.majorDiameterMm, matchScore: score
        )
    }

    /// Analyzes a noisy scanned mesh and generates clean parametric hybrid OpenSCAD replacement code.
    /// Designed to execute off @MainActor.
    static func reconstruct(
        mesh: STLMesh,
        featureType: ReconstructFeatureType = .splineShaft,
        axisOverride: String? = nil,
        axialStartMm: Double? = nil,
        axialEndMm: Double? = nil,
        sourceImportPath: String = "assets/scanned_part.stl",
        overrideStandardID: String? = nil,
        useOEMDimensions: Bool = true
    ) -> FeatureReconstructionResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let bounds = computeExactBounds(mesh)
        let splineHit = (featureType == .splineShaft || featureType == .keyedShaft) ? SplineFinder.detect(in: mesh) : nil

        // Determine primary axis and sign
        let axisName: String
        let axisSign: Double
        if let ov = axisOverride?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           ["X", "Y", "Z", "+X", "-X", "+Y", "-Y", "+Z", "-Z"].contains(ov) {
            axisSign = ov.hasPrefix("-") ? -1.0 : 1.0
            axisName = String(ov.last!)
        } else if let hit = splineHit, hit.found, ["X", "Y", "Z"].contains(hit.axisName.uppercased()) {
            axisName = hit.axisName.uppercased()
            let idx = axisName == "X" ? 0 : (axisName == "Y" ? 1 : 2)
            let dirVal = idx < hit.axisDirection.count ? hit.axisDirection[idx] : 1.0
            axisSign = dirVal < 0 ? -1.0 : 1.0
        } else {
            let ex = bounds.maxP - bounds.minP
            if ex.x >= ex.y && ex.x >= ex.z { axisName = "X" }
            else if ex.y >= ex.x && ex.y >= ex.z { axisName = "Y" }
            else { axisName = "Z" }
            axisSign = 1.0
        }

        let axisIdx = axisName == "X" ? 0 : (axisName == "Y" ? 1 : 2)
        let loAxis = axisVal(bounds.minP, axisIdx)
        let hiAxis = axisVal(bounds.maxP, axisIdx)
        let totalSpan = max(hiAxis - loAxis, 1.0)

        // Fit cross-section centerline and radial profile in the feature span
        let startCoord: Double
        let endCoord: Double
        if let s0 = axialStartMm, let s1 = axialEndMm, abs(s1 - s0) >= 2.0 {
            startCoord = min(s0, s1)
            endCoord = max(s0, s1)
        } else if let hit = splineHit, hit.found,
                  let sc = hit.splineStartCenter, let ec = hit.splineEndCenter,
                  sc.count == 3, ec.count == 3 {
            let c0 = sc[axisIdx]
            let c1 = ec[axisIdx]
            startCoord = min(c0, c1)
            endCoord = max(c0, c1)
        } else {
            // Default to the protruding 25% at the chosen end
            if axisSign >= 0 {
                startCoord = hiAxis - min(totalSpan * 0.25, 80.0)
                endCoord = hiAxis
            } else {
                startCoord = loAxis
                endCoord = loAxis + min(totalSpan * 0.25, 80.0)
            }
        }

        let fitted = fitFeatureSlices(
            mesh: mesh,
            axisIdx: axisIdx,
            startCoord: startCoord,
            endCoord: endCoord,
            featureType: featureType
        )

        var worldCenter = fitted.worldCenter
        if let hit = splineHit, hit.found, hit.tipCenter.count == 3, !fitted.hasValidCenter {
            worldCenter = SIMD3(hit.tipCenter[0], hit.tipCenter[1], hit.tipCenter[2])
        }

        let measuredN: Int
        let measuredMajor: Double
        let measuredMinor: Double
        let measuredWidth: Double
        if featureType == .splineShaft {
            let hitN = (splineHit?.found == true && (splineHit?.toothCount ?? 0) >= 4) ? splineHit!.toothCount : 0
            measuredN = fitted.toothCount >= 4 ? fitted.toothCount : (hitN >= 4 ? hitN : 10)
            measuredMajor = fitted.majorDiameter > 2 ? fitted.majorDiameter : (splineHit?.majorDiameter ?? 27.0)
            measuredMinor = fitted.minorDiameter > 2 ? fitted.minorDiameter : (splineHit?.minorDiameter ?? 23.0)
            measuredWidth = fitted.toothWidth > 0.5 ? fitted.toothWidth : (Double.pi * (measuredMajor + measuredMinor) * 0.25 / Double(max(1, measuredN)))
        } else if featureType == .keyedShaft {
            measuredN = 1
            measuredMajor = fitted.majorDiameter > 2 ? fitted.majorDiameter : 28.575
            measuredMinor = fitted.minorDiameter > 2 ? fitted.minorDiameter : (measuredMajor - 3.175)
            measuredWidth = max(3.0, min(12.0, measuredMajor * 0.222))
        } else {
            measuredN = 0
            measuredMajor = fitted.majorDiameter > 2 ? fitted.majorDiameter : 101.6
            measuredMinor = fitted.minorDiameter > 2 ? fitted.minorDiameter : (measuredMajor * 0.8)
            measuredWidth = 0.0
        }

        let trimPlane = axisSign >= 0 ? startCoord : endCoord
        let featLen = max(4.0, abs(endCoord - startCoord))

        let oemMatch = matchOEMStandard(
            featureType: featureType,
            toothCount: measuredN,
            majorDiameterMm: measuredMajor,
            minorDiameterMm: measuredMinor,
            overrideStandardID: overrideStandardID
        )

        let pilotTipD = oemMatch?.pilotTipDiameterMm ?? (featureType == .splineShaft ? measuredMinor * 0.72 : nil)
        let pilotTipL = oemMatch?.pilotTipLengthMm ?? (featureType == .splineShaft ? min(20.0, featLen * 0.25) : nil)

        let scad = generateHybridSCAD(
            featureType: featureType,
            sourceImportPath: sourceImportPath,
            axisName: axisName,
            axisSign: axisSign,
            worldCenter: worldCenter,
            trimPlane: trimPlane,
            featureLength: featLen,
            bounds: bounds,
            measuredN: measuredN,
            measuredMajor: measuredMajor,
            measuredMinor: measuredMinor,
            measuredWidth: measuredWidth,
            pilotTipD: pilotTipD,
            pilotTipL: pilotTipL,
            oem: useOEMDimensions ? oemMatch : nil
        )

        let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        let oemNote = oemMatch.map { " | OEM match: \($0.name) (Ø\(String(format: "%.2f", $0.majorDiameterMm)) mm)" } ?? ""
        let summary = String(
            format: "Reconstructed %@ on %@%@ axis at (%.2f, %.2f, %.2f) mm · trim %@=%.2f mm · N=%d, Ø%.2f/%.2f mm%@",
            featureType.displayName,
            axisSign >= 0 ? "+" : "-", axisName,
            worldCenter.x, worldCenter.y, worldCenter.z,
            axisName, trimPlane,
            measuredN, measuredMajor, measuredMinor,
            oemNote
        )

        return FeatureReconstructionResult(
            featureType: featureType,
            axisName: axisName,
            axisSign: axisSign,
            worldCenterline: [worldCenter.x, worldCenter.y, worldCenter.z],
            trimPlaneCoordMm: trimPlane,
            featureStartCoordMm: startCoord,
            featureEndCoordMm: endCoord,
            featureLengthMm: featLen,
            measuredToothCount: measuredN,
            measuredMajorDiameterMm: measuredMajor,
            measuredMinorDiameterMm: measuredMinor,
            measuredToothOrKeyWidthMm: measuredWidth,
            pilotTipDiameterMm: pilotTipD,
            pilotTipLengthMm: pilotTipL,
            oemMatch: oemMatch,
            sourceImportPath: sourceImportPath,
            generatedSCAD: scad,
            summary: summary,
            computeMilliseconds: elapsedMs
        )
    }

    // MARK: - Internal Slice Fitting

    private struct Bounds3 {
        var minP: SIMD3<Double>
        var maxP: SIMD3<Double>
    }

    private static func computeExactBounds(_ mesh: STLMesh) -> Bounds3 {
        var lo = SIMD3<Double>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Double>(repeating: -.greatestFiniteMagnitude)
        for t in mesh.triangles {
            for v in [t.a, t.b, t.c] {
                let p = SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }
        if mesh.triangles.isEmpty { return Bounds3(minP: .zero, maxP: .zero) }
        return Bounds3(minP: lo, maxP: hi)
    }

    @inline(__always) private static func axisVal(_ p: SIMD3<Double>, _ idx: Int) -> Double {
        idx == 0 ? p.x : (idx == 1 ? p.y : p.z)
    }

    @inline(__always) private static func uvVal(_ p: SIMD3<Double>, _ idx: Int) -> SIMD2<Double> {
        idx == 0 ? SIMD2(p.y, p.z) : (idx == 1 ? SIMD2(p.z, p.x) : SIMD2(p.x, p.y))
    }

    @inline(__always) private static func worldFromSUV(_ s: Double, _ u: Double, _ v: Double, _ idx: Int) -> SIMD3<Double> {
        idx == 0 ? SIMD3(s, u, v) : (idx == 1 ? SIMD3(v, s, u) : SIMD3(u, v, s))
    }

    private struct SliceFitSummary {
        var hasValidCenter: Bool
        var worldCenter: SIMD3<Double>
        var toothCount: Int
        var majorDiameter: Double
        var minorDiameter: Double
        var toothWidth: Double
    }

    private static func fitFeatureSlices(
        mesh: STLMesh,
        axisIdx: Int,
        startCoord: Double,
        endCoord: Double,
        featureType: ReconstructFeatureType
    ) -> SliceFitSummary {
        let sLo = min(startCoord, endCoord)
        let sHi = max(startCoord, endCoord)
        let sMid = (sLo + sHi) * 0.5
        let stations = 7

        var centersU: [Double] = []
        var centersV: [Double] = []
        var majors: [Double] = []
        var minors: [Double] = []
        var toothVotes: [Int: Int] = [:]
        var toothWidths: [Double] = []

        for k in 0..<stations {
            let s = sLo + (sHi - sLo) * (Double(k) + 0.5) / Double(stations)
            let pts = sliceIntersectionPoints(mesh: mesh, axisIdx: axisIdx, station: s)
            guard pts.count >= 12 else { continue }

            // Compute robust center using bounding-box midpoint (stable for symmetric splines/bores)
            var minU = Double.greatestFiniteMagnitude, maxU = -Double.greatestFiniteMagnitude
            var minV = Double.greatestFiniteMagnitude, maxV = -Double.greatestFiniteMagnitude
            for p in pts {
                minU = min(minU, p.x); maxU = max(maxU, p.x)
                minV = min(minV, p.y); maxV = max(maxV, p.y)
            }
            let cu = (minU + maxU) * 0.5
            let cv = (minV + maxV) * 0.5
            centersU.append(cu)
            centersV.append(cv)

            // Bin into 180 angular buckets
            let bins = 180
            var binR = Array(repeating: -1.0, count: bins)
            let twoPi = 2.0 * Double.pi
            for p in pts {
                let du = p.x - cu
                let dv = p.y - cv
                let r = hypot(du, dv)
                var ang = atan2(dv, du)
                if ang < 0 { ang += twoPi }
                let b = min(bins - 1, Int((ang / twoPi) * Double(bins)))
                if featureType == .pilotBore {
                    if binR[b] < 0 || r < binR[b] { binR[b] = r }
                } else {
                    if r > binR[b] { binR[b] = r }
                }
            }

            let validR = binR.filter { $0 > 0.5 }.sorted()
            guard validR.count >= 36 else { continue }
            let rMin = validR[max(0, Int(Double(validR.count) * 0.05))]
            let rMax = validR[min(validR.count - 1, Int(Double(validR.count) * 0.95))]
            majors.append(2.0 * rMax)
            minors.append(2.0 * rMin)

            if featureType == .splineShaft {
                let med = validR[validR.count / 2]
                let filled = binR.map { $0 > 0.5 ? $0 : med }
                let (n, power) = dominantHarmonic(filled, minN: 4, maxN: 32)
                if power >= 0.18 && (rMax - rMin) >= 0.4 {
                    toothVotes[n, default: 0] += 1
                    let rPitch = (rMax + rMin) * 0.5
                    let aboveCount = filled.filter { $0 >= rPitch }.count
                    let duty = Double(aboveCount) / Double(bins)
                    let circPitch = 2.0 * Double.pi * rPitch / Double(n)
                    toothWidths.append(circPitch * duty)
                }
            }
        }

        let hasCenter = !centersU.isEmpty
        let uMed = median(centersU)
        let vMed = median(centersV)
        let bestN = toothVotes.max(by: { $0.value < $1.value })?.key ?? 0
        return SliceFitSummary(
            hasValidCenter: hasCenter,
            worldCenter: worldFromSUV(sMid, uMed, vMed, axisIdx),
            toothCount: bestN,
            majorDiameter: median(majors),
            minorDiameter: median(minors),
            toothWidth: median(toothWidths)
        )
    }

    private static func sliceIntersectionPoints(mesh: STLMesh, axisIdx: Int, station: Double) -> [SIMD2<Double>] {
        let sPlane = station + 1.37e-6
        var pts: [SIMD2<Double>] = []
        for t in mesh.triangles {
            let a = SIMD3<Double>(Double(t.a.x), Double(t.a.y), Double(t.a.z))
            let b = SIMD3<Double>(Double(t.b.x), Double(t.b.y), Double(t.b.z))
            let c = SIMD3<Double>(Double(t.c.x), Double(t.c.y), Double(t.c.z))
            let sa = axisVal(a, axisIdx) - sPlane
            let sb = axisVal(b, axisIdx) - sPlane
            let sc = axisVal(c, axisIdx) - sPlane
            if (sa > 0 && sb > 0 && sc > 0) || (sa < 0 && sb < 0 && sc < 0) { continue }
            @inline(__always) func edge(_ p0: SIMD3<Double>, _ d0: Double, _ p1: SIMD3<Double>, _ d1: Double) {
                if (d0 <= 0 && d1 > 0) || (d1 <= 0 && d0 > 0) {
                    let frac = d0 / (d0 - d1)
                    let p = p0 + (p1 - p0) * frac
                    pts.append(uvVal(p, axisIdx))
                }
            }
            edge(a, sa, b, sb)
            edge(b, sb, c, sc)
            edge(c, sc, a, sa)
        }
        return pts
    }

    private static func dominantHarmonic(_ profile: [Double], minN: Int, maxN: Int) -> (Int, Double) {
        let count = profile.count
        guard count > 0 else { return (0, 0) }
        let mean = profile.reduce(0, +) / Double(count)
        let centered = profile.map { $0 - mean }
        let energy = centered.reduce(0) { $0 + $1 * $1 }
        guard energy > 1e-6 else { return (0, 0) }

        var bestN = minN
        var bestPower = 0.0
        let step = 2.0 * Double.pi / Double(count)
        for n in minN...maxN {
            var re = 0.0
            var im = 0.0
            for k in 0..<count {
                let ang = step * Double(n * k)
                re += centered[k] * cos(ang)
                im += centered[k] * sin(ang)
            }
            let power = (2.0 * (re * re + im * im) / Double(count)) / energy
            if power > bestPower {
                bestPower = power
                bestN = n
            }
        }
        return (bestN, bestPower)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let m = s.count / 2
        return s.count % 2 == 0 ? (s[m - 1] + s[m]) * 0.5 : s[m]
    }

    // MARK: - Parametric Hybrid OpenSCAD Code Generator

    private static func generateHybridSCAD(
        featureType: ReconstructFeatureType,
        sourceImportPath: String,
        axisName: String,
        axisSign: Double,
        worldCenter: SIMD3<Double>,
        trimPlane: Double,
        featureLength: Double,
        bounds: Bounds3,
        measuredN: Int,
        measuredMajor: Double,
        measuredMinor: Double,
        measuredWidth: Double,
        pilotTipD: Double?,
        pilotTipL: Double?,
        oem: OEMFeatureStandard?
    ) -> String {
        func f3(_ v: Double) -> String { String(format: "%.3f", v) }
        let majorD = oem?.majorDiameterMm ?? measuredMajor
        let minorD = oem?.minorDiameterMm ?? measuredMinor
        let width = oem?.toothOrKeyWidthMm ?? measuredWidth
        let nTeeth = oem?.toothCount ?? max(1, measuredN)
        let tipD = oem?.pilotTipDiameterMm ?? pilotTipD ?? 16.97
        let tipL = oem?.pilotTipLengthMm ?? pilotTipL ?? 19.0
        let span = max(bounds.maxP.x - bounds.minP.x, max(bounds.maxP.y - bounds.minP.y, bounds.maxP.z - bounds.minP.z)) + 100.0
        let clipBoxSize = max(400.0, span * 1.5)

        // Orientation rotation to map local +Z cylinder/extrusion onto +/-axisName
        let rotExpr: String
        switch (axisName, axisSign >= 0) {
        case ("X", true):  rotExpr = "[0, 90, 0]"
        case ("X", false): rotExpr = "[0, -90, 0]"
        case ("Y", true):  rotExpr = "[-90, 0, 0]"
        case ("Y", false): rotExpr = "[90, 0, 0]"
        case ("Z", true):  rotExpr = "[0, 0, 0]"
        default:           rotExpr = "[180, 0, 0]"
        }

        // Trim origin along axis so the half-space removes only the noisy scanned feature
        let trimTranslate: String
        let half = clipBoxSize * 0.5
        switch (axisName, axisSign >= 0) {
        case ("X", true):  trimTranslate = "[\(f3(trimPlane + half)), \(f3(worldCenter.y)), \(f3(worldCenter.z))]"
        case ("X", false): trimTranslate = "[\(f3(trimPlane - half)), \(f3(worldCenter.y)), \(f3(worldCenter.z))]"
        case ("Y", true):  trimTranslate = "[\(f3(worldCenter.x)), \(f3(trimPlane + half)), \(f3(worldCenter.z))]"
        case ("Y", false): trimTranslate = "[\(f3(worldCenter.x)), \(f3(trimPlane - half)), \(f3(worldCenter.z))]"
        case ("Z", true):  trimTranslate = "[\(f3(worldCenter.x)), \(f3(worldCenter.y)), \(f3(trimPlane + half))]"
        default:           trimTranslate = "[\(f3(worldCenter.x)), \(f3(worldCenter.y)), \(f3(trimPlane - half))]"
        }

        let featureAnchor: String
        switch axisName {
        case "X": featureAnchor = "[\(f3(trimPlane)), \(f3(worldCenter.y)), \(f3(worldCenter.z))]"
        case "Y": featureAnchor = "[\(f3(worldCenter.x)), \(f3(trimPlane)), \(f3(worldCenter.z))]"
        default:  featureAnchor = "[\(f3(worldCenter.x)), \(f3(worldCenter.y)), \(f3(trimPlane))]"
        }

        let oemHeader = oem.map { "// Matched OEM Standard: \($0.name) (\($0.standard))" } ?? "// Using measured scan dimensions"

        switch featureType {
        case .splineShaft:
            return """
            // Hybrid Scan-to-CAD Reconstruction: Precision Parametric Spline Shaft
            \(oemHeader)
            // Trims only the noisy scanned spline zone at trim_plane and unions a CAD-exact symmetric spline.
            $fn = 96;

            source_stl      = "\(sourceImportPath)";
            trim_plane      = \(f3(trimPlane));
            spline_teeth    = \(nTeeth);
            spline_major_d  = \(f3(majorD));    // Measured scan: \(f3(measuredMajor)) mm
            spline_minor_d  = \(f3(minorD));    // Measured scan: \(f3(measuredMinor)) mm
            tooth_width     = \(f3(width));     // Straight-sided tooth width at pitch
            spline_length   = \(f3(featureLength));
            pilot_tip_d     = \(f3(tipD));
            pilot_tip_len   = \(f3(tipL));
            root_overlap    = 2.0;              // Clean manifold union into retainer housing

            module precision_spline_shaft() {
                // Root core shaft
                translate([0, 0, -root_overlap])
                    cylinder(d = spline_minor_d, h = spline_length + root_overlap);
                // N symmetric straight-sided SAE J499 spline teeth
                linear_extrude(height = spline_length) {
                    intersection() {
                        circle(d = spline_major_d);
                        union() {
                            circle(d = spline_minor_d);
                            for (i = [0 : spline_teeth - 1]) {
                                rotate([0, 0, i * (360 / spline_teeth)])
                                    translate([0, -tooth_width / 2])
                                        square([spline_major_d / 2 + 1.0, tooth_width]);
                            }
                        }
                    }
                }
                // Pilot bearing tip with lead-in chamfer
                translate([0, 0, spline_length - 0.5])
                    cylinder(d = pilot_tip_d, h = pilot_tip_len);
                translate([0, 0, spline_length + pilot_tip_len - 0.5])
                    cylinder(d1 = pilot_tip_d, d2 = pilot_tip_d - 2.0, h = 1.5);
            }

            union() {
                // 1. Preserve original scanned housing, trimming only the noisy shaft beyond trim_plane
                difference() {
                    import(source_stl, convexity = 10);
                    translate(\(trimTranslate))
                        cube(\(f3(clipBoxSize)), center = true);
                }
                // 2. Union high-resolution parametric spline shaft coaxially onto fitted centerline
                translate(\(featureAnchor))
                    rotate(\(rotExpr))
                        precision_spline_shaft();
            }
            """

        case .keyedShaft:
            return """
            // Hybrid Scan-to-CAD Reconstruction: Precision Parametric Keyed Shaft
            \(oemHeader)
            $fn = 96;

            source_stl    = "\(sourceImportPath)";
            shaft_d       = \(f3(majorD));
            shaft_length  = \(f3(featureLength));
            key_width     = \(f3(width));
            key_depth     = \(f3(max(1.5, (majorD - minorD) * 0.5)));
            key_angle_deg = 0;
            root_overlap  = 2.0;

            module precision_keyed_shaft() {
                difference() {
                    translate([0, 0, -root_overlap])
                        cylinder(d = shaft_d, h = shaft_length + root_overlap);
                    rotate([0, 0, key_angle_deg])
                        translate([shaft_d / 2 - key_depth, -key_width / 2, 1.0])
                            cube([key_depth + 2.0, key_width, shaft_length + 4.0]);
                }
            }

            union() {
                difference() {
                    import(source_stl, convexity = 10);
                    translate(\(trimTranslate))
                        cube(\(f3(clipBoxSize)), center = true);
                }
                translate(\(featureAnchor))
                    rotate(\(rotExpr))
                        precision_keyed_shaft();
            }
            """

        case .pilotBore:
            return """
            // Hybrid Scan-to-CAD Reconstruction: Precision Reamed Pilot Bore
            // Re-bores a noisy scanned pilot bore coaxially with overshoot past both faces.
            $fn = 96;

            source_stl = "\(sourceImportPath)";
            bore_d     = \(f3(majorD));
            bore_depth = \(f3(featureLength));
            overshoot  = 4.0;

            difference() {
                import(source_stl, convexity = 10);
                translate(\(featureAnchor))
                    rotate(\(rotExpr))
                        translate([0, 0, -overshoot])
                            cylinder(d = bore_d, h = bore_depth + 2 * overshoot);
            }
            """

        case .flangeRing:
            return """
            // Hybrid Scan-to-CAD Reconstruction: Precision Mating Flange Ring
            $fn = 96;

            source_stl     = "\(sourceImportPath)";
            flange_od      = \(f3(majorD));
            flange_id      = \(f3(minorD));
            flange_thick   = \(f3(max(8.0, min(25.0, featureLength))));

            union() {
                import(source_stl, convexity = 10);
                translate(\(featureAnchor))
                    rotate(\(rotExpr))
                        difference() {
                            cylinder(d = flange_od, h = flange_thick);
                            translate([0, 0, -2.0])
                                cylinder(d = flange_id, h = flange_thick + 4.0);
                        }
            }
            """
        }
    }
}

