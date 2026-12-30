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
    private static func pt(_ p: [Double]) -> String {
        guard p.count == 3 else { return "(0, 0, 0)" }
        return "[\(f2(p[0])), \(f2(p[1])), \(f2(p[2]))]"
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
        lines.append("Use these EXACT measured coordinates with place_pin (set snap_to_surface: false so the 3D laser crosshair sits dead-center on the tip/center without snapping off-center onto a tooth wall).")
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
    }

    /// Automatically scans the mesh along its principal axes (longest span first)
    /// using CT cross-sections to locate a male/female spline, keyed shaft, or protruding shaft tip.
    static func detect(in stlMesh: STLMesh) -> SplineDetectionResult {
        guard !stlMesh.triangles.isEmpty else {
            return notFound("Mesh has no triangles.")
        }
        let ctMesh = CTSTLMesh(stlMesh: stlMesh)
        let axes: [(CTAxis, String)] = [(.x, "X"), (.y, "Y"), (.z, "Z")]
        let ordered = axes.map { (ax, name) -> (CTAxis, String, Double, Double, Double) in
            let r = ax.range(of: ctMesh)
            return (ax, name, r.min, r.max, r.max - r.min)
        }.sorted { $0.4 > $1.4 }

        var bestCandidate: CandidateScore? = nil

        for (axis, name, minS, maxS, span) in ordered {
            guard span >= 5.0 else { continue }
            if let cand = scanAxis(ctMesh: ctMesh, axis: axis, axisName: name, minS: minS, maxS: maxS) {
                if bestCandidate == nil || cand.score > bestCandidate!.score {
                    bestCandidate = cand
                }
                // Early exit once we find a strong spline on the dominant axis.
                if cand.score >= 1000 {
                    break
                }
            }
        }

        guard let winner = bestCandidate else {
            return notFound("No cylindrical shaft, bore, or spline profile found along X, Y, or Z.")
        }

        return refineCandidate(ctMesh: ctMesh, candidate: winner)
    }

    private static func scanAxis(
        ctMesh: CTSTLMesh,
        axis: CTAxis,
        axisName: String,
        minS: Double,
        maxS: Double
    ) -> CandidateScore? {
        let span = maxS - minS
        let slicer = CTSectionSlicer(mesh: ctMesh, axis: axis)

        // Coarse stations across the full length + denser sampling near both ends
        // where protruding shafts and bore mouths live.
        var fracs: [Double] = [0.015, 0.03, 0.05, 0.075, 0.10, 0.90, 0.925, 0.95, 0.97, 0.985]
        let steps = 22
        for i in 1..<steps {
            fracs.append(Double(i) / Double(steps))
        }
        let stations = fracs.sorted().reduce(into: [Double]()) { acc, f in
            let s = minS + f * span
            if let last = acc.last, abs(s - last) < max(0.5, span * 0.008) { return }
            acc.append(s)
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

        // Evaluate the most promising clusters (at least 2 slices).
        let candidates = clusters
            .filter { $0.samples.count >= 2 }
            .sorted { a, b in
                let aNearEnd = (a.minStation - minS) < span * 0.12 || (maxS - a.maxStation) < span * 0.12
                let bNearEnd = (b.minStation - minS) < span * 0.12 || (maxS - b.maxStation) < span * 0.12
                if aNearEnd != bNearEnd { return aNearEnd }
                return a.samples.count > b.samples.count
            }
            .prefix(12)

        var best: CandidateScore? = nil

        for cluster in candidates {
            let sortedSamples = cluster.samples.sorted { $0.station < $1.station }
            let pickCount = min(7, sortedSamples.count)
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

            let nearEnd = (cluster.minStation - minS) < span * 0.12 || (maxS - cluster.maxStation) < span * 0.12
            let protrudesFree = sortedSamples.contains { !$0.hasSurrounding && $0.insideMaterial }
            let score: Double
            if splineCount >= 1 {
                score = 1000.0 + Double(splineCount) * 40.0 + (nearEnd ? 50.0 : 0.0) + (protrudesFree ? 30.0 : 0.0)
            } else if keyedCount >= 1 {
                score = 500.0 + Double(keyedCount) * 25.0 + (nearEnd ? 30.0 : 0.0)
            } else if smoothCount >= 2 && nearEnd && protrudesFree {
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
                axis: axis,
                axisBaseName: axisName,
                rangeMin: minS,
                rangeMax: maxS,
                center: refinedC,
                minStation: splineStations.min() ?? cluster.minStation,
                maxStation: splineStations.max() ?? cluster.maxStation,
                score: score,
                bestKind: bestKind,
                bestToothCount: bestTeeth
            )
            if best == nil || cand.score > best!.score {
                best = cand
            }
        }

        return best
    }

    private static func refineCandidate(ctMesh: CTSTLMesh, candidate: CandidateScore) -> SplineDetectionResult {
        let axis = candidate.axis
        let minS = candidate.rangeMin
        let maxS = candidate.rangeMax

        // Fine scan window around the detected shaft/spline span, clamped to mesh bounds.
        var fineStart = max(minS + 0.25, candidate.minStation - 40.0)
        var fineEnd = min(maxS - 0.25, candidate.maxStation + 40.0)
        if fineEnd - fineStart > 160.0 {
            let mid = 0.5 * (candidate.minStation + candidate.maxStation)
            fineStart = max(minS + 0.25, mid - 80.0)
            fineEnd = min(maxS - 0.25, mid + 80.0)
        }
        if fineEnd <= fineStart + 1.0 {
            fineStart = minS + 0.25
            fineEnd = maxS - 0.25
        }

        let mapper = SplineMapper(mesh: ctMesh, axis: axis, center: candidate.center, samples: 1440)
        let map = mapper.map(from: fineStart, through: fineEnd, step: 1.5)

        // Re-center on the mean centroid of the spline/feature loops for sub-0.05 mm accuracy.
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

        // Decide which end is the free protruding tip (male) or open entry mouth (female).
        let regionStart = map.engagementStart ?? map.featureStart ?? fineStart
        let regionEnd = map.engagementEnd ?? map.featureEnd ?? fineEnd
        let distToMax = abs(maxS - regionEnd)
        let distToMin = abs(regionStart - minS)

        let slicer = CTSectionSlicer(mesh: ctMesh, axis: axis)
        let mapperRefined = SplineMapper(mesh: ctMesh, axis: axis, center: refinedCenter, samples: 720)

        let isInternal = map.splineKind.isInternal || candidate.bestKind.isInternal
        let highEndIsTip: Bool
        if !isInternal {
            let highSlice = map.slices.last(where: { $0.featureLoop != nil })
            let lowSlice = map.slices.first(where: { $0.featureLoop != nil })
            let highFree = (highSlice?.surroundingLoop == nil)
            let lowFree = (lowSlice?.surroundingLoop == nil)
            if highFree != lowFree {
                highEndIsTip = highFree
            } else {
                highEndIsTip = distToMax <= distToMin
            }
        } else {
            highEndIsTip = distToMax <= distToMin
        }

        let dirSign: Double = highEndIsTip ? 1.0 : -1.0
        let signedAxisName = (dirSign > 0 ? "+" : "-") + candidate.axisBaseName
        let dirVec = axis.direction * dirSign

        // Find the exact physical tip (for male protruding shaft) or entry mouth (for female internal bore).
        let startWalk = highEndIsTip ? max(regionEnd, map.featureEnd ?? regionEnd) : min(regionStart, map.featureStart ?? regionStart)
        var tipStation = startWalk
        if isInternal {
            var probe = startWalk
            let limit = highEndIsTip ? maxS : minS
            let stepOut = 0.25 * dirSign
            var stepsTaken = 0
            while stepsTaken < 200 {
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
            // Exact physical shaft tip: furthest mesh vertex along dirSign inside the shaft's radial envelope
            // around refinedCenter (immune to single-slice 3D-scan gaps and instantaneous).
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
