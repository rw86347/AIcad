import Foundation
import simd

extension CTSTLMesh {
    /// Converts an AIcad STLMesh (in OpenSCAD millimeter coordinates) into a CTSTLMesh.
    init(stlMesh: STLMesh) {
        var out: [CTTriangle] = []
        out.reserveCapacity(stlMesh.triangles.count)
        for t in stlMesh.triangles {
            out.append(CTTriangle(
                SIMD3<Double>(Double(t.a.x), Double(t.a.y), Double(t.a.z)),
                SIMD3<Double>(Double(t.b.x), Double(t.b.y), Double(t.b.z)),
                SIMD3<Double>(Double(t.c.x), Double(t.c.y), Double(t.c.z))
            ))
        }
        self.init(triangles: out)
    }
}

struct SplineDetectionResult: Codable, Equatable, Sendable {
    var found: Bool
    var kind: String
    var axisName: String
    var axisDirection: [Double]
    var toothCount: Int
    var majorDiameter: Double
    var minorDiameter: Double
    var pitchDiameter: Double
    var toothRadialHeight: Double
    var engagementDepth: Double?
    /// Exact protruding shaft/spline tip center (or female spline entry mouth center) in OpenSCAD mm.
    var tipCenter: [Double]
    /// Center point where spline teeth begin (inner/root end), in OpenSCAD mm.
    var splineStartCenter: [Double]?
    /// Center point where spline teeth terminate (outer/tip end), in OpenSCAD mm.
    var splineEndCenter: [Double]?
    var summary: String

    private static func f2(_ v: Double) -> String { String(format: "%.2f", abs(v) < 0.005 ? 0 : v) }
    private static func f1(_ v: Double) -> String { String(format: "%.1f", abs(v) < 0.05 ? 0 : v) }
    private static func pt(_ p: [Double]) -> String {
        guard p.count == 3 else { return "(0, 0, 0)" }
        return "[\(f2(p[0])), \(f2(p[1])), \(f2(p[2]))]"
    }

    var userFacingSummary: String {
        guard found else {
            return "CT-scan could not find a spline or protruding shaft on this mesh (\(summary))."
        }
        let kindLabel: String
        switch kind {
        case "maleSpline": kindLabel = "\(toothCount)-tooth male spline"
        case "femaleSpline": kindLabel = "\(toothCount)-tooth internal female spline"
        case "keyedShaft": kindLabel = "keyed shaft"
        case "keyedBore": kindLabel = "keyed bore"
        case "smoothShaft": kindLabel = "smooth protruding shaft"
        case "smoothBore": kindLabel = "smooth bore"
        default: kindLabel = kind
        }
        var parts = [
            "CT-scan found a **\(kindLabel)** along **\(axisName)**",
            "major ⌀\(Self.f2(majorDiameter)) mm / minor ⌀\(Self.f2(minorDiameter)) mm / pitch ⌀\(Self.f2(pitchDiameter)) mm"
        ]
        if let depth = engagementDepth {
            parts.append("engagement \(Self.f1(depth)) mm")
        }
        let tipStr = tipCenter.count == 3
            ? "(\(Self.f1(tipCenter[0])), \(Self.f1(tipCenter[1])), \(Self.f1(tipCenter[2]))) mm"
            : "(0, 0, 0)"
        return "\(parts.joined(separator: " · ")). Placed the laser dot dead-center on the tip at **\(tipStr)** — nudge with arrow keys (or lock X/Y/Z) if needed, then click **Done ✓**."
    }

    var aiContextText: String {
        guard found else {
            return "CT-Scan Spline Finder result: No spline, keyed shaft, or protruding shaft tip was detected on the active mesh. \(summary)"
        }
        var lines: [String] = [
            "CT-Scan Spline Finder result (measured directly from 3D mesh cross-sections in OpenSCAD mm):",
            "- Feature kind: \(kind) along \(axisName) axis (direction \(Self.pt(axisDirection)))"
        ]
        if toothCount > 0 {
            lines.append("- Tooth count: N = \(toothCount)")
        }
        lines.append("- Major diameter: \(Self.f2(majorDiameter)) mm, Minor (root) diameter: \(Self.f2(minorDiameter)) mm, Pitch diameter: \(Self.f2(pitchDiameter)) mm, Tooth height: \(Self.f2(toothRadialHeight)) mm")
        if let depth = engagementDepth {
            lines.append("- Spline engagement depth: \(Self.f2(depth)) mm")
        }
        lines.append("- Exact tipCenter (protruding shaft/spline end, or bore mouth): \(Self.pt(tipCenter)) mm")
        if let s = splineStartCenter {
            lines.append("- splineStartCenter (inner end of teeth): \(Self.pt(s)) mm")
        }
        if let e = splineEndCenter {
            lines.append("- splineEndCenter (outer end of teeth): \(Self.pt(e)) mm")
        }
        return lines.joined(separator: "\n")
    }

    func jsonObject() -> [String: Any] {
        var obj: [String: Any] = [
            "found": found,
            "kind": kind,
            "axisName": axisName,
            "axisDirection": axisDirection,
            "toothCount": toothCount,
            "majorDiameter": majorDiameter,
            "minorDiameter": minorDiameter,
            "pitchDiameter": pitchDiameter,
            "toothRadialHeight": toothRadialHeight,
            "tipCenter": tipCenter,
            "summary": summary
        ]
        if let engagementDepth { obj["engagementDepth"] = engagementDepth }
        if let splineStartCenter { obj["splineStartCenter"] = splineStartCenter }
        if let splineEndCenter { obj["splineEndCenter"] = splineEndCenter }
        return obj
    }
}

enum SplineFinder {
    struct SideHint {
        var axis: CTAxis
        var axisBaseName: String
        var sign: Double // +1 for +axis face, -1 for -axis face
        var minS: Double
        var maxS: Double
        var score: Double
        var lateralSpanU: Double
        var lateralSpanV: Double
    }

    private struct LoopSample {
        var station: Double
        var centroid: SIMD2<Double>
        var equivDiameter: Double
        var loop: CTLoop
        var insideMaterial: Bool
        var hasSurrounding: Bool
    }

    private struct LoopCluster {
        var sumCenter: SIMD2<Double>
        var samples: [LoopSample]
        var center: SIMD2<Double> { sumCenter / Double(max(1, samples.count)) }
        var minStation: Double { samples.map(\.station).min() ?? 0 }
        var maxStation: Double { samples.map(\.station).max() ?? 0 }
    }

    private struct CandidateScore {
        var axis: CTAxis
        var axisBaseName: String
        var rangeMin: Double
        var rangeMax: Double
        var center: SIMD2<Double>
        var minStation: Double
        var maxStation: Double
        var score: Double
        var bestKind: CTFeatureKind
        var bestToothCount: Int
        var preferredSign: Double
    }

    /// Fast (~1-2 ms) 6-side bounding-box heuristic ranker (+X, -X, +Y, -Y, +Z, -Z).
    /// Measures the lateral cross-section span of vertices within 5..45 mm inward from each
    /// extreme bounding face: a protruding shaft/spline has a compact ~10..75 mm cross-section,
    /// whereas a housing/flange face is much wider.
    static func rankSixSides(stlMesh: STLMesh) -> [SideHint] {
        let b = stlMesh.bounds
        let minX = Double(b.minX), maxX = Double(b.maxX)
        let minY = Double(b.minY), maxY = Double(b.maxY)
        let minZ = Double(b.minZ), maxZ = Double(b.maxZ)
        let spanX = maxX - minX, spanY = maxY - minY, spanZ = maxZ - minZ

        struct Acc {
            var uMin = Double.infinity, uMax = -Double.infinity
            var vMin = Double.infinity, vMax = -Double.infinity
            var count = 0
            mutating func add(_ u: Double, _ v: Double) {
                if u < uMin { uMin = u }; if u > uMax { uMax = u }
                if v < vMin { vMin = v }; if v > vMax { vMax = v }
                count += 1
            }
            var spanU: Double { count > 0 ? (uMax - uMin) : 0 }
            var spanV: Double { count > 0 ? (vMax - vMin) : 0 }
        }

        // 0:+X, 1:-X, 2:+Y, 3:-Y, 4:+Z, 5:-Z
        var acc = [Acc](repeating: Acc(), count: 6)
        let depthX = min(45.0, spanX * 0.15)
        let depthY = min(45.0, spanY * 0.15)
        let depthZ = min(45.0, spanZ * 0.15)
        let insetX = min(5.0, depthX * 0.25)
        let insetY = min(5.0, depthY * 0.25)
        let insetZ = min(5.0, depthZ * 0.25)

        for tri in stlMesh.triangles {
            for v in [tri.a, tri.b, tri.c] {
                let x = Double(v.x), y = Double(v.y), z = Double(v.z)
                let dxPos = maxX - x
                if dxPos >= insetX && dxPos <= depthX { acc[0].add(y, z) }
                let dxNeg = x - minX
                if dxNeg >= insetX && dxNeg <= depthX { acc[1].add(y, z) }
                let dyPos = maxY - y
                if dyPos >= insetY && dyPos <= depthY { acc[2].add(x, z) }
                let dyNeg = y - minY
                if dyNeg >= insetY && dyNeg <= depthY { acc[3].add(x, z) }
                let dzPos = maxZ - z
                if dzPos >= insetZ && dzPos <= depthZ { acc[4].add(x, y) }
                let dzNeg = z - minZ
                if dzNeg >= insetZ && dzNeg <= depthZ { acc[5].add(x, y) }
            }
        }

        let specs: [(CTAxis, String, Double, Double, Double, Double, Double)] = [
            (.x, "X",  1, minX, maxX, spanY, spanZ),
            (.x, "X", -1, minX, maxX, spanY, spanZ),
            (.y, "Y",  1, minY, maxY, spanX, spanZ),
            (.y, "Y", -1, minY, maxY, spanX, spanZ),
            (.z, "Z",  1, minZ, maxZ, spanX, spanY),
            (.z, "Z", -1, minZ, maxZ, spanX, spanY),
        ]

        var hints: [SideHint] = []
        for (i, sp) in specs.enumerated() {
            let axialSpan = sp.4 - sp.3
            guard axialSpan >= 5.0 else { continue }
            let su = acc[i].spanU
            let sv = acc[i].spanV
            let maxLat = max(su, sv)
            let minLat = min(su, sv)
            let housingLat = max(1.0, max(sp.5, sp.6))
            let ratioToHousing = maxLat / housingLat
            let aspect = minLat > 1.0 ? (maxLat / minLat) : 9.9

            // High score for compact, circular shaft-like protrusion (8..80 mm lateral span)
            var score = 0.0
            if acc[i].count >= 12 && maxLat >= 6.0 && maxLat <= 85.0 {
                score += 100.0 * (1.0 - min(1.0, ratioToHousing))
                if aspect <= 1.8 { score += 40.0 }
                else if aspect <= 2.5 { score += 15.0 }
                if maxLat <= 55.0 { score += 25.0 }
            }
            // Tie-breaker: favor longer axial span (shafts usually align with longest axis)
            score += min(20.0, axialSpan / 40.0)

            hints.append(SideHint(
                axis: sp.0,
                axisBaseName: sp.1,
                sign: sp.2,
                minS: sp.3,
                maxS: sp.4,
                score: score,
                lateralSpanU: su,
                lateralSpanV: sv
            ))
        }
        return hints.sorted { $0.score > $1.score }
    }

    /// Automatically scans the mesh starting with the #1 most shaft-like of the 6 bounding-box sides,
    /// returning immediately as soon as a high-confidence spline is detected.
    static func detect(in stlMesh: STLMesh) -> SplineDetectionResult {
        guard !stlMesh.triangles.isEmpty else {
            return notFound("Mesh has no triangles.")
        }
        let ctMesh = CTSTLMesh(stlMesh: stlMesh)
        let rankedSides = rankSixSides(stlMesh: stlMesh)

        // Cache slicers per axis so if both +X and -X are probed we build the slab index only once.
        var slicers: [String: CTSectionSlicer] = [:]
        func slicer(for axis: CTAxis, name: String) -> CTSectionSlicer {
            if let existing = slicers[name] { return existing }
            let s = CTSectionSlicer(mesh: ctMesh, axis: axis)
            slicers[name] = s
            return s
        }

        var bestCandidate: CandidateScore? = nil

        for side in rankedSides {
            let sl = slicer(for: side.axis, name: side.axisBaseName)
            if let cand = scanSide(
                slicer: sl,
                side: side
            ) {
                if bestCandidate == nil || cand.score > bestCandidate!.score {
                    bestCandidate = cand
                }
                // Immediate early exit on a high-confidence spline!
                if cand.score >= 1000 {
                    return refineCandidate(ctMesh: ctMesh, slicer: sl, candidate: cand)
                }
            }
        }

        guard let winner = bestCandidate else {
            return notFound("No cylindrical shaft, bore, or spline profile found on any of the 6 sides.")
        }
        let sl = slicer(for: winner.axis, name: winner.axisBaseName)
        return refineCandidate(ctMesh: ctMesh, slicer: sl, candidate: winner)
    }

    private static func scanSide(
        slicer: CTSectionSlicer,
        side: SideHint
    ) -> CandidateScore? {
        let minS = side.minS
        let maxS = side.maxS
        let span = maxS - minS
        let probeDepth = min(160.0, span * 0.45)

        // Coarse stations concentrated in the outer end zone of this side (9 slices, ~10-15 mm apart).
        let offsets: [Double] = [0.02, 0.06, 0.12, 0.20, 0.30, 0.42, 0.56, 0.72, 0.90]
        var stations: [Double] = []
        stations.reserveCapacity(offsets.count)
        for f in offsets {
            let d = max(1.0, f * probeDepth)
            let s = side.sign > 0 ? (maxS - d) : (minS + d)
            if s > minS + 0.5 && s < maxS - 0.5 {
                stations.append(s)
            }
        }

        var clusters: [LoopCluster] = []

        for s in stations {
            let section = slicer.slice(at: s)
            guard !section.loops.isEmpty else { continue }
            for loop in section.loops {
                guard loop.area > 12.0 else { continue }
                let equivD = 2.0 * (loop.area / Double.pi).squareRoot()
                guard equivD >= 6.0 && equivD <= 110.0 else { continue }
                let c = loop.centroid
                let env = loop.radialEnvelope(around: c)
                guard env.minRadius >= 1.5, env.maxRadius / max(env.minRadius, 1e-6) <= 1.85 else { continue }

                let inside = section.isMaterial(at: c)
                let surrounding = section.loops(containing: c)
                let hasSurrounding = surrounding.count > 1
                let sample = LoopSample(
                    station: s,
                    centroid: c,
                    equivDiameter: equivD,
                    loop: loop,
                    insideMaterial: inside,
                    hasSurrounding: hasSurrounding
                )

                var matchedIdx: Int? = nil
                var bestDist = 3.5
                for idx in clusters.indices {
                    let d = ctLength2(clusters[idx].center - c)
                    if d < bestDist {
                        bestDist = d
                        matchedIdx = idx
                    }
                }
                if let idx = matchedIdx {
                    clusters[idx].samples.append(sample)
                    clusters[idx].sumCenter += c
                } else {
                    clusters.append(LoopCluster(sumCenter: c, samples: [sample]))
                }
            }
        }

        let candidates = clusters
            .filter { $0.samples.count >= 2 }
            .sorted { $0.samples.count > $1.samples.count }
            .prefix(6)

        var best: CandidateScore? = nil

        for cluster in candidates {
            let sortedSamples = cluster.samples.sorted { $0.station < $1.station }
            let pickCount = min(5, sortedSamples.count)
            var picked: [LoopSample] = []
            if pickCount == sortedSamples.count {
                picked = sortedSamples
            } else {
                for i in 0..<pickCount {
                    let idx = Int((Double(i) / Double(pickCount - 1) * Double(sortedSamples.count - 1)).rounded())
                    picked.append(sortedSamples[idx])
                }
            }

            var splineCount = 0
            var keyedCount = 0
            var smoothCount = 0
            var bestKind: CTFeatureKind = .none
            var bestTeeth = 0
            var splineCenters: [SIMD2<Double>] = []
            var splineStations: [Double] = []

            for sample in picked {
                let c = sample.centroid
                var prof = sample.loop.polarProfile(around: c, samples: 360, nearest: true)
                prof = SplineMapper.fillMissing(prof)
                let env = sample.loop.radialEnvelope(around: c)
                let analysis = SplineMapper.classify(
                    profile: prof,
                    envelope: env,
                    axisInsideMaterial: sample.insideMaterial,
                    minToothHeight: 0.25,
                    smoothRelativeTolerance: 0.012,
                    loopVertexCount: sample.loop.points.count
                )
                if analysis.kind.isSpline && analysis.toothCount >= 4 {
                    splineCount += 1
                    bestKind = analysis.kind
                    bestTeeth = max(bestTeeth, analysis.toothCount)
                    splineCenters.append(c)
                    splineStations.append(sample.station)
                } else if analysis.kind.isKeyed {
                    keyedCount += 1
                    if !bestKind.isSpline { bestKind = analysis.kind }
                } else if analysis.kind == .smoothShaft || analysis.kind == .smoothBore {
                    smoothCount += 1
                    if bestKind == .none { bestKind = analysis.kind }
                }
            }

            let protrudesFree = sortedSamples.contains { !$0.hasSurrounding && $0.insideMaterial }
            let score: Double
            if splineCount >= 1 {
                score = 1000.0 + Double(splineCount) * 40.0 + (protrudesFree ? 30.0 : 0.0)
            } else if keyedCount >= 1 {
                score = 500.0 + Double(keyedCount) * 25.0
            } else if smoothCount >= 2 && protrudesFree {
                score = 200.0 + Double(smoothCount) * 10.0
            } else {
                continue
            }

            let refinedC: SIMD2<Double>
            if !splineCenters.isEmpty {
                let sum = splineCenters.reduce(SIMD2<Double>(0, 0), +)
                refinedC = sum / Double(splineCenters.count)
            } else {
                refinedC = cluster.center
            }

            let cand = CandidateScore(
                axis: side.axis,
                axisBaseName: side.axisBaseName,
                rangeMin: minS,
                rangeMax: maxS,
                center: refinedC,
                minStation: splineStations.min() ?? cluster.minStation,
                maxStation: splineStations.max() ?? cluster.maxStation,
                score: score,
                bestKind: bestKind,
                bestToothCount: bestTeeth,
                preferredSign: side.sign
            )
            if best == nil || cand.score > best!.score {
                best = cand
            }
        }

        return best
    }

    private static func refineCandidate(
        ctMesh: CTSTLMesh,
        slicer: CTSectionSlicer,
        candidate: CandidateScore
    ) -> SplineDetectionResult {
        let axis = candidate.axis
        let minS = candidate.rangeMin
        let maxS = candidate.rangeMax

        // Narrow-band refinement around the detected spline/shaft span (step 2.0 mm, samples 360).
        var fineStart = max(minS + 0.5, candidate.minStation - 24.0)
        var fineEnd = min(maxS - 0.5, candidate.maxStation + 24.0)
        if fineEnd - fineStart > 110.0 {
            let mid = 0.5 * (candidate.minStation + candidate.maxStation)
            fineStart = max(minS + 0.5, mid - 55.0)
            fineEnd = min(maxS - 0.5, mid + 55.0)
        }
        if fineEnd <= fineStart + 1.0 {
            fineStart = minS + 0.5
            fineEnd = maxS - 0.5
        }

        // Reuse the pre-indexed slab slicer directly (zero redundant index rebuild!).
        let mapper = SplineMapper(mesh: ctMesh, axis: axis, center: candidate.center, samples: 360)
        var fineSlices: [CTSliceFeature] = []
        for s in CTSectionSlicer.stations(from: fineStart, through: fineEnd, step: 2.0) {
            fineSlices.append(mapper.analyzeSlice(slicer.slice(at: s)))
        }
        let map = SplineMapper.buildMap(
            slices: fineSlices,
            axis: axis,
            center: candidate.center,
            step: 2.0,
            minToothHeight: mapper.minToothHeight,
            preferredStation: nil
        )

        let featureSlices = map.slices.filter { sl in
            if let r = map.splineRegion {
                return sl.station >= r.startStation - 0.5 && sl.station <= r.endStation + 0.5 && sl.featureLoop != nil
            }
            return sl.analysis != nil && sl.kind != .none && sl.featureLoop != nil
        }
        let refinedCenter: SIMD2<Double>
        if !featureSlices.isEmpty {
            let sum = featureSlices.compactMap { $0.featureLoop?.centroid }.reduce(SIMD2<Double>(0, 0), +)
            refinedCenter = sum / Double(featureSlices.count)
        } else {
            refinedCenter = candidate.center
        }

        let regionStart = map.engagementStart ?? map.featureStart ?? fineStart
        let regionEnd = map.engagementEnd ?? map.featureEnd ?? fineEnd
        let isInternal = map.splineKind.isInternal || candidate.bestKind.isInternal
        let highEndIsTip: Bool = candidate.preferredSign > 0

        let dirSign: Double = highEndIsTip ? 1.0 : -1.0
        let signedAxisName = (dirSign > 0 ? "+" : "-") + candidate.axisBaseName
        let dirVec = axis.direction * dirSign

        // Exact physical tip (male) or entry mouth (female).
        let startWalk = highEndIsTip ? max(regionEnd, map.featureEnd ?? regionEnd) : min(regionStart, map.featureStart ?? regionStart)
        var tipStation = startWalk
        if isInternal {
            let mapperRefined = SplineMapper(mesh: ctMesh, axis: axis, center: refinedCenter, samples: 360)
            var probe = startWalk
            let limit = highEndIsTip ? maxS : minS
            let stepOut = 0.5 * dirSign
            var stepsTaken = 0
            while stepsTaken < 100 {
                let next = probe + stepOut
                if (dirSign > 0 && next > limit) || (dirSign < 0 && next < limit) { break }
                let sec = slicer.slice(at: next)
                let sl = mapperRefined.analyzeSlice(sec)
                if sl.featureLoop == nil || sec.isMaterial(at: refinedCenter) {
                    break
                }
                tipStation = next
                probe = next
                stepsTaken += 1
            }
        } else {
            let shaftRadiusBound = max(16.0, (map.majorDiameter > 1 ? map.majorDiameter : 30.0) * 0.65)
            for tri in ctMesh.triangles {
                for v in [tri.a, tri.b, tri.c] {
                    let st = axis.station(of: v)
                    let further = dirSign > 0 ? (st > tipStation) : (st < tipStation)
                    guard further else { continue }
                    let p2 = axis.project(v)
                    if ctLength2(p2 - refinedCenter) <= shaftRadiusBound {
                        tipStation = st
                    }
                }
            }
        }

        let tip3D = axis.point(station: tipStation, plane: refinedCenter)
        let innerStation = highEndIsTip ? regionStart : regionEnd
        let outerStation = highEndIsTip ? regionEnd : regionStart
        let start3D = map.engagementStart != nil ? axis.point(station: innerStation, plane: refinedCenter) : nil
        let end3D = map.engagementEnd != nil ? axis.point(station: outerStation, plane: refinedCenter) : nil

        let finalKind: CTFeatureKind
        if map.splineKind != .none {
            finalKind = map.splineKind
        } else if let keyed = map.keyedRegions.first {
            finalKind = keyed.kind
        } else if let smooth = map.smoothRegions.first {
            finalKind = smooth.kind
        } else {
            finalKind = candidate.bestKind
        }

        let majorD: Double
        let minorD: Double
        let pitchD: Double
        let toothH: Double
        if map.splineRegion != nil {
            majorD = map.majorDiameter
            minorD = map.minorDiameter
            pitchD = map.pitchDiameter
            toothH = map.toothRadialHeight
        } else if let r = map.keyedRegions.first ?? map.smoothRegions.first {
            majorD = r.majorDiameter
            minorD = r.minorDiameter
            pitchD = r.pitchDiameter
            toothH = r.toothRadialHeight
        } else {
            majorD = 0; minorD = 0; pitchD = 0; toothH = 0
        }

        let summaryText = map.summary.isEmpty
            ? "\(finalKind.rawValue) along \(signedAxisName), tip at [\(String(format: "%.2f, %.2f, %.2f", tip3D.x, tip3D.y, tip3D.z))]"
            : map.summary

        return SplineDetectionResult(
            found: true,
            kind: finalKind.rawValue,
            axisName: signedAxisName,
            axisDirection: [dirVec.x, dirVec.y, dirVec.z],
            toothCount: map.toothCount,
            majorDiameter: majorD,
            minorDiameter: minorD,
            pitchDiameter: pitchD,
            toothRadialHeight: toothH,
            engagementDepth: map.engagementDepth,
            tipCenter: [tip3D.x, tip3D.y, tip3D.z],
            splineStartCenter: start3D.map { [$0.x, $0.y, $0.z] },
            splineEndCenter: end3D.map { [$0.x, $0.y, $0.z] },
            summary: summaryText
        )
    }

    private static func notFound(_ reason: String) -> SplineDetectionResult {
        SplineDetectionResult(
            found: false,
            kind: "none",
            axisName: "",
            axisDirection: [0, 0, 0],
            toothCount: 0,
            majorDiameter: 0,
            minorDiameter: 0,
            pitchDiameter: 0,
            toothRadialHeight: 0,
            engagementDepth: nil,
            tipCenter: [0, 0, 0],
            splineStartCenter: nil,
            splineEndCenter: nil,
            summary: reason
        )
    }
}
