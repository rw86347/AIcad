import Foundation
import simd

// MARK: - Detected circular features

enum MeshFeatureKind: String, Codable, Sendable {
    case hole
    case bore
    case bossOrShaft = "boss_or_shaft"
}

struct MeshCircularFeature: Sendable {
    var kind: MeshFeatureKind
    /// Center on the mating face, in the tab's normalized OpenSCAD coordinates (mm).
    var center: SIMD3<Double>
    var diameterMm: Double
    /// Outward normal of the face this feature opens on / protrudes from.
    var faceNormal: SIMD3<Double>
    var rmsMm: Double
    /// Depth of the hole / height of the boss along the face normal, when measurable.
    var depthMm: Double?

    func line() -> String {
        var s = "\(kind.rawValue) diameter \(MeshContactReport.f2(diameterMm)) mm at \(MeshContactReport.point(center))"
        s += ", face normal \(MeshContactReport.vec(faceNormal))"
        if let depthMm { s += ", \(kind == .bossOrShaft ? "height" : "depth") \(MeshContactReport.f2(depthMm)) mm" }
                return s
    }

    func jsonObject() -> [String: Any] {
        func arr(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z].map { ($0 * 10000).rounded() / 10000 } }
        var o: [String: Any] = [
            "kind": kind.rawValue,
            "center": arr(center),
            "diameterMm": (diameterMm * 1000).rounded() / 1000,
            "faceNormal": arr(faceNormal),
            "circularityRmsMm": (rmsMm * 10000).rounded() / 10000
        ]
        if let depthMm { o["depthMm"] = (depthMm * 1000).rounded() / 1000 }
        return o
    }
}

struct MeshBoltCircle: Sendable {
    var center: SIMD3<Double>
    var pitchCircleDiameterMm: Double
    var holeCount: Int
    var holeDiameterMm: Double
    var faceNormal: SIMD3<Double>

    func line() -> String {
        "bolt circle: \(holeCount) × ⌀\(MeshContactReport.f2(holeDiameterMm)) mm holes on PCD \(MeshContactReport.f2(pitchCircleDiameterMm)) mm around \(MeshContactReport.point(center)), face normal \(MeshContactReport.vec(faceNormal))"
    }

    func jsonObject() -> [String: Any] {
        func arr(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z].map { ($0 * 10000).rounded() / 10000 } }
        return [
            "center": arr(center),
            "pitchCircleDiameterMm": (pitchCircleDiameterMm * 1000).rounded() / 1000,
            "holeCount": holeCount,
            "holeDiameterMm": (holeDiameterMm * 1000).rounded() / 1000,
            "faceNormal": arr(faceNormal)
        ]
    }
}

struct MeshFeatureSummary: Sendable {
    var features: [MeshCircularFeature]
    var boltCircles: [MeshBoltCircle]
    /// Face normals that were sliced (outward).
    var analyzedFaces: [SIMD3<Double>]
    var computeMilliseconds: Double = 0
    /// If set, only features on faces whose outward normal matches this direction are kept.
    var matingNormalFilter: SIMD3<Double>?

    var holes: [MeshCircularFeature] { features.filter { $0.kind == .hole } }
    var bores: [MeshCircularFeature] { features.filter { $0.kind == .bore } }
    var bosses: [MeshCircularFeature] { features.filter { $0.kind == .bossOrShaft } }

    func filtered(faceNormal n: SIMD3<Double>, toleranceDeg: Double = 20) -> MeshFeatureSummary {
        let nn = simd_normalize(n)
        let c = cos(toleranceDeg * .pi / 180)
        var s = self
        s.features = features.filter { simd_dot($0.faceNormal, nn) >= c }
        s.boltCircles = boltCircles.filter { simd_dot($0.faceNormal, nn) >= c }
        s.matingNormalFilter = nn
        return s
    }

    /// Applies a rigid placement (e.g. an overlay transform) to all coordinates and normals.
    func transformed(by placement: MeshPlacement) -> MeshFeatureSummary {
        if placement.isIdentity { return self }
        let m = placement.matrix
        let linear = simd_double3x3(columns: (
            SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
            SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
            SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        ))
        func pt(_ p: SIMD3<Double>) -> SIMD3<Double> { let r = m * SIMD4(p, 1); return SIMD3(r.x, r.y, r.z) }
        func dir(_ n: SIMD3<Double>) -> SIMD3<Double> { let r = linear * n; let l = simd_length(r); return l > 1e-12 ? r / l : n }
        var s = self
        s.features = features.map { f in var g = f; g.center = pt(f.center); g.faceNormal = dir(f.faceNormal); g.diameterMm = f.diameterMm * abs(placement.scale); return g }
        s.boltCircles = boltCircles.map { b in var c = b; c.center = pt(b.center); c.faceNormal = dir(b.faceNormal); c.pitchCircleDiameterMm *= abs(placement.scale); c.holeDiameterMm *= abs(placement.scale); return c }
        s.analyzedFaces = analyzedFaces.map(dir)
        if let f = matingNormalFilter { s.matingNormalFilter = dir(f) }
        return s
    }

    func contextText(tabName: String, indent: String = "") -> String {
        var lines: [String] = []
        var header = "\(indent)Detected mating-face holes, bores & bosses for tab \"\(tabName)\" (measured from the mesh, mm, in this tab's own OpenSCAD coordinates)"
        if let f = matingNormalFilter { header += ", only faces facing \(MeshContactReport.vec(f))" }
        lines.append(header + ":")
        if features.isEmpty {
            lines.append("\(indent)- none detected")
        }
        for f in features { lines.append("\(indent)- " + f.line()) }
        for b in boltCircles { lines.append("\(indent)- " + b.line()) }
        return lines.joined(separator: "\n")
    }

    func jsonObject() -> [String: Any] {
        [
            "features": features.map { $0.jsonObject() },
            "boltCircles": boltCircles.map { $0.jsonObject() },
            "analyzedFaces": analyzedFaces.map { n in [n.x, n.y, n.z].map { ($0 * 10000).rounded() / 10000 } },
            "holeCount": holes.count,
            "boreCount": bores.count,
            "bossCount": bosses.count,
            "computeMs": (computeMilliseconds * 100).rounded() / 100
        ]
    }
}

// MARK: - Analyzer

enum MeshFeatureAnalyzer {
    struct Loop {
        var points: [SIMD2<Double>]
        var closed: Bool
        var area: Double          // signed area
        var centroid: SIMD2<Double>
        var fit: CircleFit?
        var extent: SIMD2<Double>
    }

    struct CircleFit {
        var center: SIMD2<Double>
        var radius: Double
        var rms: Double
        var coverageDeg: Double
    }

    struct SliceHit {
        var kind: MeshFeatureKind
        var center2D: SIMD2<Double>
        var radius: Double
        var rms: Double
        var depth: Double          // slice coordinate along axis
        var faceOffset: Double     // plane offset of the face being probed
        var probeIndex: Int
        var axis: SIMD3<Double>    // slice axis (unit)
        var origin: SIMD3<Double>
        var u: SIMD3<Double>
        var v: SIMD3<Double>
    }

    static func basis(for n: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let helper = abs(n.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        let u = simd_normalize(simd_cross(helper, n))
        let v = simd_cross(n, u)
        return (u, v)
    }

    // MARK: slicing

    /// Intersects triangles with the plane dot(p, axis) == depth and stitches segments into loops.
    static func sliceLoops(tris: [MeshContactAnalyzer.Tri], axis: SIMD3<Double>, depth: Double, origin: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>) -> [Loop] {
        var segments: [(SIMD2<Double>, SIMD2<Double>)] = []
        let eps = 1e-7
        func project(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - origin, u), simd_dot(p - origin, v)) }
        for t in tris {
            let dMin = min(simd_dot(t.lo, axis), simd_dot(t.hi, axis))
            // Cheap reject using triangle bounds projected on axis (bounds are axis aligned; safe only for axis-aligned axes).
            _ = dMin
            let ds = [simd_dot(t.a, axis) - depth, simd_dot(t.b, axis) - depth, simd_dot(t.c, axis) - depth]
            if (ds[0] > eps && ds[1] > eps && ds[2] > eps) || (ds[0] < -eps && ds[1] < -eps && ds[2] < -eps) { continue }
            let ps = [t.a, t.b, t.c]
            var pts: [SIMD3<Double>] = []
            for i in 0..<3 {
                let j = (i + 1) % 3
                let di = ds[i], dj = ds[j]
                if abs(di) <= eps {
                    pts.append(ps[i])
                }
                if (di > eps && dj < -eps) || (di < -eps && dj > eps) {
                    let s = di / (di - dj)
                    pts.append(ps[i] + (ps[j] - ps[i]) * s)
                }
            }
            // Deduplicate
            var uniq: [SIMD3<Double>] = []
            for p in pts where !uniq.contains(where: { simd_length($0 - p) < 1e-7 }) { uniq.append(p) }
            if uniq.count == 2 {
                segments.append((project(uniq[0]), project(uniq[1])))
            } else if uniq.count == 3 {
                // Triangle lies in the plane: use its edges only if it is a boundary? Coplanar faces produce
                // duplicate internal edges; skip them, neighbouring non-coplanar triangles define the contour.
                continue
            }
        }
        return stitch(segments)
    }

    struct GridKey: Hashable { var x: Int64; var y: Int64 }

    static func stitch(_ segments: [(SIMD2<Double>, SIMD2<Double>)]) -> [Loop] {
        let tol = 1e-3
        var nodes: [SIMD2<Double>] = []
        var grid: [GridKey: [Int]] = [:]
        func nodeIndex(_ p: SIMD2<Double>) -> Int {
            let gx = Int64(floor(p.x / tol)), gy = Int64(floor(p.y / tol))
            for dx in -1...1 {
                for dy in -1...1 {
                    if let list = grid[GridKey(x: gx + Int64(dx), y: gy + Int64(dy))] {
                        for i in list where simd_length(nodes[i] - p) <= tol { return i }
                    }
                }
            }
            nodes.append(p)
            grid[GridKey(x: gx, y: gy), default: []].append(nodes.count - 1)
            return nodes.count - 1
        }
        var edges: [(Int, Int)] = []
        var adjacency: [Int: [Int]] = [:]
        for (a, b) in segments {
            let ia = nodeIndex(a), ib = nodeIndex(b)
            if ia == ib { continue }
            let e = edges.count
            edges.append((ia, ib))
            adjacency[ia, default: []].append(e)
            adjacency[ib, default: []].append(e)
        }
        var used = [Bool](repeating: false, count: edges.count)
        var loops: [Loop] = []
        for e0 in 0..<edges.count where !used[e0] {
            used[e0] = true
            var chain = [edges[e0].0, edges[e0].1]
            var closed = false
            // extend forward
            while true {
                let tail = chain[chain.count - 1]
                if tail == chain[0] { closed = true; break }
                guard let next = adjacency[tail]?.first(where: { !used[$0] }) else { break }
                used[next] = true
                let (a, b) = edges[next]
                chain.append(a == tail ? b : a)
            }
            // extend backward if open
            if !closed {
                while true {
                    let head = chain[0]
                    guard let next = adjacency[head]?.first(where: { !used[$0] }) else { break }
                    used[next] = true
                    let (a, b) = edges[next]
                    chain.insert(a == head ? b : a, at: 0)
                    if chain[0] == chain[chain.count - 1] { closed = true; break }
                }
            }
            let pts = chain.map { nodes[$0] }
            guard pts.count >= 4 else { continue }
            loops.append(makeLoop(pts, closed: closed))
        }
        return loops
    }

    static func makeLoop(_ pts: [SIMD2<Double>], closed: Bool) -> Loop {
        var area = 0.0
        var cx = 0.0, cy = 0.0
        let n = pts.count
        let last = closed ? n - 1 : n
        for i in 0..<last {
            let p = pts[i], q = pts[(i + 1) % n]
            let cross = p.x * q.y - q.x * p.y
            area += cross
            cx += (p.x + q.x) * cross
            cy += (p.y + q.y) * cross
        }
        area /= 2
        var centroid: SIMD2<Double>
        if abs(area) > 1e-12 {
            centroid = SIMD2(cx / (6 * area), cy / (6 * area))
        } else {
            centroid = pts.reduce(SIMD2<Double>.zero, +) / Double(n)
        }
        var lo = pts[0], hi = pts[0]
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let fitPts = closed && simd_length(pts[0] - pts[n - 1]) < 1e-9 ? Array(pts.dropLast()) : pts
        return Loop(points: pts, closed: closed, area: area, centroid: centroid, fit: fitCircle(fitPts), extent: hi - lo)
    }

    /// Kåsa algebraic least-squares circle fit.
    static func fitCircle(_ points: [SIMD2<Double>]) -> CircleFit? {
        guard points.count >= 5 else { return nil }
        var mean = SIMD2<Double>.zero
        for p in points { mean += p }
        mean /= Double(points.count)
        var suu = 0.0, suv = 0.0, svv = 0.0, suuu = 0.0, svvv = 0.0, suvv = 0.0, svuu = 0.0
        for p in points {
            let u = p.x - mean.x, v = p.y - mean.y
            suu += u * u; suv += u * v; svv += v * v
            suuu += u * u * u; svvv += v * v * v; suvv += u * v * v; svuu += v * u * u
        }
        let rhs1 = 0.5 * (suuu + suvv)
        let rhs2 = 0.5 * (svvv + svuu)
        let det = suu * svv - suv * suv
        guard abs(det) > 1e-12 else { return nil }
        let uc = (rhs1 * svv - rhs2 * suv) / det
        let vc = (suu * rhs2 - suv * rhs1) / det
        let r2 = uc * uc + vc * vc + (suu + svv) / Double(points.count)
        guard r2 > 1e-12 else { return nil }
        let radius = r2.squareRoot()
        let center = SIMD2(uc + mean.x, vc + mean.y)
        var sumSq = 0.0
        var angles: [Double] = []
        for p in points {
            let d = simd_length(p - center)
            sumSq += (d - radius) * (d - radius)
            var a = atan2(p.y - center.y, p.x - center.x) * 180 / .pi
            if a < 0 { a += 360 }
            angles.append(a)
        }
        angles.sort()
        var maxGap = 0.0
        for i in 0..<angles.count {
            let next = i + 1 < angles.count ? angles[i + 1] : angles[0] + 360
            maxGap = max(maxGap, next - angles[i])
        }
        return CircleFit(center: center, radius: radius, rms: (sumSq / Double(points.count)).squareRoot(), coverageDeg: max(0, 360 - maxGap))
    }

    static func pointInPolygon(_ p: SIMD2<Double>, _ poly: [SIMD2<Double>]) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y) {
                let x = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    // MARK: planar faces

    struct PlanarFace {
        var normal: SIMD3<Double>   // outward
        var offset: Double          // dot(point, normal)
        var area: Double
    }

    /// Finds prominent planar faces: clusters of triangles sharing an outward normal and plane offset.
    static func planarFaces(tris: [MeshContactAnalyzer.Tri], minimumArea: Double) -> [PlanarFace] {
        struct Key: Hashable { var nx: Int; var ny: Int; var nz: Int; var d: Int }
        var groups: [Key: (SIMD3<Double>, Double, Double)] = [:]
        for t in tris {
            let n = t.n
            let d = simd_dot(n, t.a)
            let key = Key(nx: Int((n.x * 50).rounded()), ny: Int((n.y * 50).rounded()), nz: Int((n.z * 50).rounded()), d: Int((d * 5).rounded()))
            var g = groups[key] ?? (.zero, 0, 0)
            let a = t.area
            g.0 += n * a; g.1 += d * a; g.2 += a
            groups[key] = g
        }
        var faces: [PlanarFace] = []
        for (_, g) in groups where g.2 >= minimumArea {
            let len = simd_length(g.0)
            guard len > 1e-9 else { continue }
            faces.append(PlanarFace(normal: g.0 / len, offset: g.1 / g.2, area: g.2))
        }
        return faces.sorted { $0.area > $1.area }
    }

    // MARK: detection

    /// Detects circular holes, bores, and bosses.
    /// - Parameters:
    ///   - mesh: mesh in the tab's normalized OpenSCAD coordinates.
    ///   - matingNormal: optional outward normal of the mating face of interest. When nil, all prominent planar faces are analyzed.
    static func analyze(mesh: STLMesh, matingNormal: SIMD3<Double>? = nil, transform: simd_double4x4? = nil) -> MeshFeatureSummary {
        let start = Date()
        let tris = MeshContactAnalyzer.triangles(of: mesh, transform: transform)
        guard !tris.isEmpty else { return MeshFeatureSummary(features: [], boltCircles: [], analyzedFaces: []) }
        _ = MeshContactAnalyzer.bounds(tris)
        let totalArea = tris.reduce(0.0) { $0 + $1.area }
        var faces = planarFaces(tris: tris, minimumArea: max(6.0, totalArea * 0.0012))
        // Cylinder walls are made of narrow planar facets; only faces perpendicular to a principal axis
        // (or to the requested mating normal) are mating-face candidates.
        faces = faces.filter { f in
            let a = abs(f.normal)
            if max(a.x, max(a.y, a.z)) > 0.999 { return true }
            if let m = matingNormal, simd_length(m) > 1e-9, abs(simd_dot(f.normal, simd_normalize(m))) > 0.999 { return true }
            return false
        }

        var selected: [PlanarFace] = []
        if let m = matingNormal, simd_length(m) > 1e-9 {
            let mn = simd_normalize(m)
            let aligned = faces.filter { simd_dot($0.normal, mn) > cos(25 * Double.pi / 180) }
            // Outermost faces along the mating direction first, but keep all aligned faces (e.g. flange + boss tip).
            selected = aligned.sorted { $0.offset > $1.offset }
            if selected.isEmpty {
                // No planar face found: use the extreme plane along the mating normal.
                var maxOff = -Double.infinity
                for t in tris { maxOff = max(maxOff, max(simd_dot(t.a, mn), max(simd_dot(t.b, mn), simd_dot(t.c, mn)))) }
                selected = [PlanarFace(normal: mn, offset: maxOff, area: 0)]
            }
        } else {
            selected = Array(faces.prefix(40))
        }

        var hits: [SliceHit] = []
        var analyzed: [SIMD3<Double>] = []
        for face in selected {
            let n = face.normal
            let (u, v) = basis(for: n)
            let origin = SIMD3<Double>.zero
            if !analyzed.contains(where: { simd_dot($0, n) > 0.999 }) { analyzed.append(n) }
            // Probe just inside the face, and deeper, to catch counterbores and recessed features.
            let probes = [0.25, 0.6, 1.2, 2.5, 4.0, 6.0]
            var faceHits: [(SliceHit, Int)] = []
            for (pi, probe) in probes.enumerated() {
                let depth = face.offset - probe
                // Stop if we passed the far side of the part.
                var minOff = Double.infinity
                for t in tris { minOff = min(minOff, min(simd_dot(t.a, n), min(simd_dot(t.b, n), simd_dot(t.c, n)))) }
                if depth < minOff + 1e-4 { break }
                let loops = sliceLoops(tris: tris, axis: n, depth: depth, origin: origin, u: u, v: v).filter { $0.closed }
                guard !loops.isEmpty else { continue }
                let classified = classify(loops: loops, partCrossSection: crossSection(tris: tris, u: u, v: v))
                for h in classified {
                    faceHits.append((SliceHit(kind: h.0, center2D: h.1.center, radius: h.1.radius, rms: h.1.rms, depth: depth, faceOffset: face.offset, probeIndex: pi, axis: n, origin: origin, u: u, v: v), pi))
                }
            }
            // Keep hits and remember which face they belong to via axis + face offset encoded in origin? store separately.
            for (h, _) in faceHits {
                hits.append(h)
            }
        }

        var features = deduplicate(hits: hits, faces: faces, tris: tris, bvh: MeshContactAnalyzer.BVH(tris))
        features.sort {
            if $0.kind != $1.kind { return order($0.kind) < order($1.kind) }
            return $0.diameterMm > $1.diameterMm
        }
        let bolts = boltCircles(features)
        var summary = MeshFeatureSummary(features: features, boltCircles: bolts, analyzedFaces: analyzed)
        summary.computeMilliseconds = Date().timeIntervalSince(start) * 1000
        if let m = matingNormal, simd_length(m) > 1e-9 { summary.matingNormalFilter = simd_normalize(m) }
        return summary
    }

    static func order(_ k: MeshFeatureKind) -> Int {
        switch k {
        case .hole: return 0
        case .bore: return 1
        case .bossOrShaft: return 2
        }
    }

    static func crossSection(tris: [MeshContactAnalyzer.Tri], u: SIMD3<Double>, v: SIMD3<Double>) -> Double {
        var ulo = Double.infinity, uhi = -Double.infinity, vlo = Double.infinity, vhi = -Double.infinity
        for t in tris {
            for p in [t.a, t.b, t.c] {
                let pu = simd_dot(p, u), pv = simd_dot(p, v)
                ulo = min(ulo, pu); uhi = max(uhi, pu); vlo = min(vlo, pv); vhi = max(vhi, pv)
            }
        }
        return max(uhi - ulo, vhi - vlo)
    }

    /// Classifies circular loops in one slice.
    static func classify(loops: [Loop], partCrossSection: Double = .infinity) -> [(MeshFeatureKind, CircleFit)] {
        guard !loops.isEmpty else { return [] }
        let sorted = loops.sorted { abs($0.area) > abs($1.area) }
        guard let outer = sorted.first else { return [] }
        let outerExtent = max(outer.extent.x, outer.extent.y)
        var result: [(MeshFeatureKind, CircleFit)] = []
        for (i, loop) in sorted.enumerated() {
            guard let fit = loop.fit else { continue }
            let diameter = fit.radius * 2
            guard diameter >= 1.5 && diameter <= 200 else { continue }
            guard fit.coverageDeg >= 250 else { continue }
            let rmsLimit = max(0.04, fit.radius * 0.008)
            guard fit.rms <= rmsLimit else { continue }
            // Nesting depth: how many other loops contain this loop's centroid.
            var depth = 0
            for (j, other) in sorted.enumerated() where j != i {
                if abs(other.area) > abs(loop.area) && pointInPolygon(loop.centroid, other.points) { depth += 1 }
            }
            if i == 0 {
                // Outermost contour of the slice: a boss or shaft only if it is circular and clearly smaller
                // than the whole part's cross-section (the body of a round part is not a boss).
                if diameter <= partCrossSection * 0.85 {
                    result.append((.bossOrShaft, fit))
                }
                continue
            }
            if depth % 2 == 1 {
                // Inside material boundary an odd number of times => void (hole / bore).
                let big = diameter >= 12 && diameter >= outerExtent * 0.35
                result.append((big ? .bore : .hole, fit))
            } else {
                // Island of material inside a void (e.g. a shaft inside a bore, or a gear).
                result.append((.bossOrShaft, fit))
            }
        }
        return result
    }

    struct Cluster {
        var kind: MeshFeatureKind
        var center: SIMD3<Double>
        var diameter: Double
        var normal: SIMD3<Double>
        var rms: Double
        var faceOffset: Double
        var minDepth: Double
        var maxDepth: Double
    }

    static func deduplicate(hits: [SliceHit], faces: [PlanarFace], tris: [MeshContactAnalyzer.Tri], bvh: MeshContactAnalyzer.BVH) -> [MeshCircularFeature] {
        var clusters: [Cluster] = []
        for h in hits {
            let c3 = h.origin + h.u * h.center2D.x + h.v * h.center2D.y + h.axis * h.depth
            let diameter = h.radius * 2
            let radial = c3 - h.axis * simd_dot(c3, h.axis)
            if let k = clusters.firstIndex(where: { c in
                simd_dot(c.normal, h.axis) > 0.999 && abs(c.diameter - diameter) < max(0.3, diameter * 0.04)
                    && simd_length((c.center - c.normal * simd_dot(c.center, c.normal)) - radial) < 0.6
            }) {
                clusters[k].minDepth = min(clusters[k].minDepth, h.depth)
                clusters[k].maxDepth = max(clusters[k].maxDepth, h.depth)
                if h.rms < clusters[k].rms { clusters[k].rms = h.rms; clusters[k].diameter = diameter }
                continue
            }
            clusters.append(Cluster(kind: h.kind, center: c3, diameter: diameter, normal: h.axis, rms: h.rms, faceOffset: h.faceOffset, minDepth: h.depth, maxDepth: h.depth))
        }

        func inside(_ p: SIMD3<Double>) -> Bool { MeshContactAnalyzer.contains(p, bvh) }

        var out: [MeshCircularFeature] = []
        for c in clusters {
            let n = c.normal
            let radial = c.center - n * simd_dot(c.center, n)
            // Candidate faces: planar faces with the same outward normal.
            let candidates = faces.filter { simd_dot($0.normal, n) > 0.999 }
            var chosen: Double?
            if c.kind == .bossOrShaft {
                // A boss / shaft: its end face is the outermost candidate face at or beyond the outermost slice,
                // where the material ends just inside the face.
                let outer = candidates.filter { $0.offset >= c.maxDepth - 0.05 }.sorted { $0.offset < $1.offset }
                for f in outer {
                    let p = radial + n * (f.offset - 0.15)
                    if inside(p) { chosen = f.offset; break }
                }
                if chosen == nil { chosen = c.maxDepth }
            } else {
                // A hole / bore opens on a face if the space just outside that face, at the hole center, is empty,
                // and the hole wall exists just inside it.
                let ordered = candidates.sorted { $0.offset < $1.offset }
                for f in ordered {
                    guard f.offset >= c.maxDepth - 0.05 else { continue }
                    let outside = radial + n * (f.offset + 0.2)
                    let inHole = radial + n * (f.offset - 0.2)
                    if !inside(outside) && !inside(inHole) && f.offset <= c.maxDepth + 3.0 {
                        chosen = f.offset
                        break
                    }
                }
                if chosen == nil { continue }
            }
            let faceOffset = chosen!
            let planePoint = radial + n * faceOffset
            let depth = c.kind == .bossOrShaft ? max(0, faceOffset - c.minDepth) : max(0, faceOffset - c.minDepth)
            out.append(MeshCircularFeature(kind: c.kind, center: planePoint, diameterMm: c.diameter, faceNormal: n, rmsMm: c.rms, depthMm: depth > 0.3 ? depth : nil))
        }

        // Merge duplicates that landed on the same face.
        var merged: [MeshCircularFeature] = []
        for f in out {
            if merged.contains(where: { m in m.kind == f.kind && simd_length(m.center - f.center) < 0.5 && abs(m.diameterMm - f.diameterMm) < 0.3 }) { continue }
            merged.append(f)
        }
        return merged
    }

    static func boltCircles(_ features: [MeshCircularFeature]) -> [MeshBoltCircle] {
        let holes = features.filter { $0.kind == .hole }
        var result: [MeshBoltCircle] = []
        var used = Set<Int>()
        for i in 0..<holes.count where !used.contains(i) {
            let a = holes[i]
            // group holes on same face with same diameter
            var group = [i]
            for j in (i + 1)..<holes.count where !used.contains(j) {
                let b = holes[j]
                if simd_dot(a.faceNormal, b.faceNormal) > 0.999 && abs(a.diameterMm - b.diameterMm) < 0.3 && abs(simd_dot(a.center - b.center, a.faceNormal)) < 0.5 {
                    group.append(j)
                }
            }
            guard group.count >= 3 else { continue }
            // candidate centers: centroid of group, and centers of coaxial bores/bosses
            let pts = group.map { holes[$0].center }
            var candidates: [SIMD3<Double>] = [pts.reduce(SIMD3<Double>.zero, +) / Double(pts.count)]
            for f in features where f.kind != .hole && simd_dot(f.faceNormal, a.faceNormal) > 0.999 {
                candidates.append(f.center - a.faceNormal * simd_dot(f.center - a.center, a.faceNormal))
            }
            var best: (SIMD3<Double>, Double, [Int])?
            for c in candidates {
                let radii = group.map { simd_length(holes[$0].center - c) }
                // find largest subset with similar radius
                for r in radii {
                    let subset = group.indices.filter { abs(radii[$0] - r) < max(0.3, r * 0.02) }.map { group[$0] }
                    if subset.count >= 3 && (best == nil || subset.count > best!.2.count) {
                        best = (c, r, subset)
                    }
                }
            }
            guard let b = best else { continue }
            // symmetry: angular spacing roughly even
            let n = a.faceNormal
            let (u, v) = basis(for: n)
            var angles = b.2.map { idx -> Double in
                let d = holes[idx].center - b.0
                return atan2(simd_dot(d, v), simd_dot(d, u))
            }
            angles.sort()
            let expected = 2 * Double.pi / Double(angles.count)
            var even = true
            for k in 0..<angles.count {
                let next = k + 1 < angles.count ? angles[k + 1] : angles[0] + 2 * .pi
                if abs(next - angles[k] - expected) > expected * 0.25 { even = false }
            }
            guard even else { continue }
            for idx in b.2 { used.insert(idx) }
            let center = b.0 - n * simd_dot(b.0, n) + n * simd_dot(a.center, n)
            result.append(MeshBoltCircle(center: center, pitchCircleDiameterMm: b.1 * 2, holeCount: b.2.count, holeDiameterMm: a.diameterMm, faceNormal: n))
        }
        return result
    }
}
