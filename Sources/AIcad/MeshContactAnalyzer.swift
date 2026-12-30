import Foundation
import simd

// MARK: - Rigid placement of a part (OpenSCAD order: scale, rotate X, rotate Y, rotate Z, translate)

struct MeshPlacement: Equatable, Sendable {
    var translate: SIMD3<Double> = .zero
    var rotateDeg: SIMD3<Double> = .zero
    var scale: Double = 1

    static let identity = MeshPlacement()

    init(translate: SIMD3<Double> = .zero, rotateDeg: SIMD3<Double> = .zero, scale: Double = 1) {
        self.translate = translate
        self.rotateDeg = rotateDeg
        self.scale = scale
    }

    init(overlay: OverlayState) {
        self.init(
            translate: SIMD3(overlay.translateX, overlay.translateY, overlay.translateZ),
            rotateDeg: SIMD3(overlay.rotateX, overlay.rotateY, overlay.rotateZ),
            scale: overlay.scale
        )
    }

    var isIdentity: Bool { translate == .zero && rotateDeg == .zero && abs(scale - 1) < 1e-12 }

    /// Column-vector matrix: T * Rz * Ry * Rx * S (same convention as OverlayState.matrix).
    var matrix: simd_double4x4 {
        let s = simd_double4x4(diagonal: SIMD4(scale, scale, scale, 1))
        let ax = rotateDeg.x * .pi / 180, ay = rotateDeg.y * .pi / 180, az = rotateDeg.z * .pi / 180
        let rx = simd_double4x4(rows: [
            SIMD4(1, 0, 0, 0), SIMD4(0, cos(ax), -sin(ax), 0), SIMD4(0, sin(ax), cos(ax), 0), SIMD4(0, 0, 0, 1)
        ])
        let ry = simd_double4x4(rows: [
            SIMD4(cos(ay), 0, sin(ay), 0), SIMD4(0, 1, 0, 0), SIMD4(-sin(ay), 0, cos(ay), 0), SIMD4(0, 0, 0, 1)
        ])
        let rz = simd_double4x4(rows: [
            SIMD4(cos(az), -sin(az), 0, 0), SIMD4(sin(az), cos(az), 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)
        ])
        var t = matrix_identity_double4x4
        t.columns.3 = SIMD4(translate, 1)
        return t * rz * ry * rx * s
    }

    var text: String {
        func f(_ v: Double) -> String { String(format: "%.2f", abs(v) < 0.005 ? 0 : v) }
        func f1(_ v: Double) -> String { String(format: "%.1f", abs(v) < 0.05 ? 0 : v) }
        var s = "translate([\(f(translate.x)), \(f(translate.y)), \(f(translate.z))]) rotate([\(f1(rotateDeg.x)), \(f1(rotateDeg.y)), \(f1(rotateDeg.z))])"
        if abs(scale - 1) > 0.0005 { s += " scale(\(f(scale)))" }
        return s
    }
}

// MARK: - Report

enum MeshContactStatus: String, Codable, Sendable {
    case separated
    case touching
    case intersecting
}

struct MeshContactReport: Sendable {
    var status: MeshContactStatus
    var minGapMm: Double
    var penetrationDepthMm: Double
    var closestPointA: SIMD3<Double>
    var closestPointB: SIMD3<Double>
    var contactCentroid: SIMD3<Double>
    var contactMin: SIMD3<Double>
    var contactMax: SIMD3<Double>
    /// Unit normal pointing from A toward B at the contact / closest zone.
    var matingNormal: SIMD3<Double>
    var summaryLine: String
    var partAName: String = "A"
    var partBName: String = "B"
    var placementB: MeshPlacement = .identity
    var computeMilliseconds: Double = 0

    static func f2(_ v: Double) -> String { String(format: "%.2f", abs(v) < 0.005 ? 0 : v) }
    static func f1(_ v: Double) -> String { String(format: "%.1f", abs(v) < 0.05 ? 0 : v) }
    static func point(_ p: SIMD3<Double>) -> String { "(\(f2(p.x)), \(f2(p.y)), \(f2(p.z)))" }
    static func vec(_ p: SIMD3<Double>) -> String { "[\(f2(p.x)), \(f2(p.y)), \(f2(p.z))]" }

    static func axisName(_ n: SIMD3<Double>) -> String? {
        let a = abs(n)
        if a.x > 0.9995 { return "X" }
        if a.y > 0.9995 { return "Y" }
        if a.z > 0.9995 { return "Z" }
        return nil
    }

    /// Short label for the live overlay HUD pill.
    var hudLabel: String {
        switch status {
        case .touching: return "Touching"
        case .separated: return "Gap \(Self.f1(minGapMm)) mm"
        case .intersecting: return "Overlap \(Self.f1(penetrationDepthMm)) mm"
        }
    }

    func jsonObject() -> [String: Any] {
        func arr(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z].map { ($0 * 10000).rounded() / 10000 } }
        func r4(_ v: Double) -> Double { v.isFinite ? (v * 10000).rounded() / 10000 : -1 }
        return [
            "status": status.rawValue,
            "minGapMm": r4(minGapMm),
            "penetrationDepthMm": r4(penetrationDepthMm),
            "closestPointA": arr(closestPointA),
            "closestPointB": arr(closestPointB),
            "contactCentroid": arr(contactCentroid),
            "contactMin": arr(contactMin),
            "contactMax": arr(contactMax),
            "matingNormal": arr(matingNormal),
            "summary": summaryLine,
            "partA": partAName,
            "partB": partBName,
            "placementB": placementB.text,
            "computeMs": (computeMilliseconds * 100).rounded() / 100
        ]
    }

    /// Multi-line description for Grok.
    func contextText() -> String {
        var lines: [String] = []
        lines.append("3D Touch/Contact Report between \"\(partAName)\" (A) and \"\(partBName)\" (B). Coordinates are mm in the OpenSCAD coordinate system of \"\(partAName)\".")
        lines.append("- Placement of \"\(partBName)\" relative to \"\(partAName)\": \(placementB.text)")
        lines.append("- Status: \(status.rawValue.uppercased()). \(summaryLine)")
        switch status {
        case .separated:
            lines.append("- Minimum gap: \(Self.f2(minGapMm)) mm. Closest point on A: \(Self.vec(closestPointA)), closest point on B: \(Self.vec(closestPointB)).")
        case .touching:
            lines.append("- Surfaces touch. Contact centroid \(Self.point(contactCentroid)), contact zone bounds X [\(Self.f2(contactMin.x)), \(Self.f2(contactMax.x))], Y [\(Self.f2(contactMin.y)), \(Self.f2(contactMax.y))], Z [\(Self.f2(contactMin.z)), \(Self.f2(contactMax.z))].")
        case .intersecting:
            lines.append("- Solids overlap; penetration depth \(Self.f2(penetrationDepthMm)) mm. Overlap centroid \(Self.point(contactCentroid)), overlap bounds X [\(Self.f2(contactMin.x)), \(Self.f2(contactMax.x))], Y [\(Self.f2(contactMin.y)), \(Self.f2(contactMax.y))], Z [\(Self.f2(contactMin.z)), \(Self.f2(contactMax.z))].")
        }
        lines.append("- Mating normal (from A toward B): \(Self.vec(matingNormal)). So the mating face of \"\(partAName)\" faces \(Self.vec(matingNormal)) and the mating face of \"\(partBName)\" faces \(Self.vec(-matingNormal)).")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Analyzer

enum MeshContactAnalyzer {
    static let touchToleranceMm = 0.5

    struct Tri {
        var a: SIMD3<Double>
        var b: SIMD3<Double>
        var c: SIMD3<Double>
        var n: SIMD3<Double>
        var lo: SIMD3<Double>
        var hi: SIMD3<Double>
        var centroid: SIMD3<Double> { (a + b + c) / 3 }
        var area: Double { simd_length(simd_cross(b - a, c - a)) / 2 }
    }

    static func triangles(of mesh: STLMesh, transform: simd_double4x4? = nil) -> [Tri] {
        var out: [Tri] = []
        out.reserveCapacity(mesh.triangles.count)
        func p(_ v: STLVector) -> SIMD3<Double> {
            let q = SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
            guard let m = transform else { return q }
            let r = m * SIMD4(q, 1)
            return SIMD3(r.x, r.y, r.z)
        }
        for t in mesh.triangles {
            let a = p(t.a), b = p(t.b), c = p(t.c)
            let cr = simd_cross(b - a, c - a)
            let len = simd_length(cr)
            if len < 1e-12 { continue }
            out.append(Tri(a: a, b: b, c: c, n: cr / len, lo: simd_min(a, simd_min(b, c)), hi: simd_max(a, simd_max(b, c))))
        }
        return out
    }

    // MARK: BVH

    final class BVH {
        struct Node {
            var lo: SIMD3<Double>
            var hi: SIMD3<Double>
            var left: Int32
            var right: Int32
            var start: Int32
            var count: Int32
        }
        var nodes: [Node] = []
        var order: [Int32] = []
        let tris: [Tri]

        init(_ tris: [Tri]) {
            self.tris = tris
            order = Array(0..<Int32(tris.count))
            if !tris.isEmpty { _ = build(0, Int32(tris.count)) }
        }

        private func build(_ start: Int32, _ end: Int32) -> Int32 {
            var lo = SIMD3<Double>(repeating: .infinity)
            var hi = SIMD3<Double>(repeating: -.infinity)
            var clo = lo, chi = hi
            for i in Int(start)..<Int(end) {
                let t = tris[Int(order[i])]
                lo = simd_min(lo, t.lo); hi = simd_max(hi, t.hi)
                let c = t.centroid
                clo = simd_min(clo, c); chi = simd_max(chi, c)
            }
            let index = Int32(nodes.count)
            nodes.append(Node(lo: lo, hi: hi, left: -1, right: -1, start: start, count: end - start))
            let count = end - start
            if count <= 4 { return index }
            let ext = chi - clo
            var axis = 0
            if ext.y > ext.x { axis = 1 }
            if ext.z > ext[axis] { axis = 2 }
            if ext[axis] < 1e-12 { return index }
            let slice = Array(order[Int(start)..<Int(end)]).sorted { tris[Int($0)].centroid[axis] < tris[Int($1)].centroid[axis] }
            for (k, v) in slice.enumerated() { order[Int(start) + k] = v }
            let mid = start + count / 2
            let l = build(start, mid)
            let r = build(mid, end)
            nodes[Int(index)].left = l
            nodes[Int(index)].right = r
            return index
        }
    }

    static func boxDistance(_ alo: SIMD3<Double>, _ ahi: SIMD3<Double>, _ blo: SIMD3<Double>, _ bhi: SIMD3<Double>) -> Double {
        let d = simd_max(SIMD3<Double>.zero, simd_max(alo - bhi, blo - ahi))
        return simd_length(d)
    }

    static func pointBoxDistance(_ p: SIMD3<Double>, _ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> Double {
        let d = simd_max(SIMD3<Double>.zero, simd_max(lo - p, p - hi))
        return simd_length(d)
    }

    // MARK: Distances

    static func closestPointOnTriangle(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            return b + (c - b) * w
        }
        let denom = 1 / (va + vb + vc)
        let v = vb * denom, w = vc * denom
        return a + ab * v + ac * w
    }

    static func closestSegmentSegment(_ p1: SIMD3<Double>, _ q1: SIMD3<Double>, _ p2: SIMD3<Double>, _ q2: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = simd_dot(d1, d1), e = simd_dot(d2, d2), f = simd_dot(d2, r)
        var s = 0.0, t = 0.0
        let eps = 1e-14
        if a <= eps && e <= eps { return (p1, p2) }
        if a <= eps {
            t = min(1, max(0, f / e))
        } else {
            let c = simd_dot(d1, r)
            if e <= eps {
                s = min(1, max(0, -c / a))
            } else {
                let b = simd_dot(d1, d2)
                let denom = a * e - b * b
                s = denom > eps ? min(1, max(0, (b * f - c * e) / denom)) : 0
                t = (b * s + f) / e
                if t < 0 {
                    t = 0
                    s = min(1, max(0, -c / a))
                } else if t > 1 {
                    t = 1
                    s = min(1, max(0, (b - c) / a))
                }
            }
        }
        return (p1 + d1 * s, p2 + d2 * t)
    }

    static func segmentTriangle(_ p: SIMD3<Double>, _ q: SIMD3<Double>, _ t: Tri) -> Bool {
        let dir = q - p
        let e1 = t.b - t.a, e2 = t.c - t.a
        let h = simd_cross(dir, e2)
        let det = simd_dot(e1, h)
        if abs(det) < 1e-14 { return false }
        let inv = 1 / det
        let s = p - t.a
        let u = inv * simd_dot(s, h)
        if u < -1e-9 || u > 1 + 1e-9 { return false }
        let qq = simd_cross(s, e1)
        let v = inv * simd_dot(dir, qq)
        if v < -1e-9 || u + v > 1 + 1e-9 { return false }
        let tt = inv * simd_dot(e2, qq)
        // Strict crossing only: an endpoint merely touching the triangle is contact, not penetration.
        if tt < 1e-7 || tt > 1 - 1e-7 { return false }
        return true
    }

    /// True when the triangles cross or overlap (including coplanar overlap).
    static func trianglesIntersect(_ t1: Tri, _ t2: Tri) -> Bool {
        let eps = 1e-7
        let d1 = simd_dot(t2.n, t1.a - t2.a), d2 = simd_dot(t2.n, t1.b - t2.a), d3 = simd_dot(t2.n, t1.c - t2.a)
        if (d1 > eps && d2 > eps && d3 > eps) || (d1 < -eps && d2 < -eps && d3 < -eps) { return false }
        let e1 = simd_dot(t1.n, t2.a - t1.a), e2 = simd_dot(t1.n, t2.b - t1.a), e3 = simd_dot(t1.n, t2.c - t1.a)
        if (e1 > eps && e2 > eps && e3 > eps) || (e1 < -eps && e2 < -eps && e3 < -eps) { return false }
        if abs(d1) <= eps && abs(d2) <= eps && abs(d3) <= eps {
            return coplanarOverlap(t1, t2)
        }
        let edges1 = [(t1.a, t1.b), (t1.b, t1.c), (t1.c, t1.a)]
        let edges2 = [(t2.a, t2.b), (t2.b, t2.c), (t2.c, t2.a)]
        for (p, q) in edges1 where segmentTriangle(p, q, t2) { return true }
        for (p, q) in edges2 where segmentTriangle(p, q, t1) { return true }
        return false
    }

    static func coplanarOverlap(_ t1: Tri, _ t2: Tri) -> Bool {
        let n = abs(t1.n)
        let drop = (n.x >= n.y && n.x >= n.z) ? 0 : (n.y >= n.z ? 1 : 2)
        func proj(_ p: SIMD3<Double>) -> SIMD2<Double> {
            switch drop {
            case 0: return SIMD2(p.y, p.z)
            case 1: return SIMD2(p.x, p.z)
            default: return SIMD2(p.x, p.y)
            }
        }
        let A = [proj(t1.a), proj(t1.b), proj(t1.c)]
        let B = [proj(t2.a), proj(t2.b), proj(t2.c)]
        func orient(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        func segCross(_ p1: SIMD2<Double>, _ p2: SIMD2<Double>, _ p3: SIMD2<Double>, _ p4: SIMD2<Double>) -> Bool {
            let o1 = orient(p1, p2, p3), o2 = orient(p1, p2, p4), o3 = orient(p3, p4, p1), o4 = orient(p3, p4, p2)
            return ((o1 > 0) != (o2 > 0)) && ((o3 > 0) != (o4 > 0)) && abs(o1) > 1e-14 && abs(o2) > 1e-14 && abs(o3) > 1e-14 && abs(o4) > 1e-14
        }
        for i in 0..<3 {
            for j in 0..<3 where segCross(A[i], A[(i + 1) % 3], B[j], B[(j + 1) % 3]) { return true }
        }
        func inside(_ p: SIMD2<Double>, _ tri: [SIMD2<Double>]) -> Bool {
            let o1 = orient(tri[0], tri[1], p), o2 = orient(tri[1], tri[2], p), o3 = orient(tri[2], tri[0], p)
            let neg = o1 < -1e-12 || o2 < -1e-12 || o3 < -1e-12
            let pos = o1 > 1e-12 || o2 > 1e-12 || o3 > 1e-12
            return !(neg && pos)
        }
        // Strictly interior only: triangles that merely share an edge or vertex touch but do not overlap.
        func strictlyInside(_ p: SIMD2<Double>, _ tri: [SIMD2<Double>]) -> Bool {
            let o1 = orient(tri[0], tri[1], p), o2 = orient(tri[1], tri[2], p), o3 = orient(tri[2], tri[0], p)
            return (o1 > 1e-9 && o2 > 1e-9 && o3 > 1e-9) || (o1 < -1e-9 && o2 < -1e-9 && o3 < -1e-9)
        }
        _ = inside
        if strictlyInside(A[0], B) || strictlyInside(B[0], A) { return true }
        // One triangle's centroid inside the other also indicates area overlap.
        let ca = (A[0] + A[1] + A[2]) / 3, cb = (B[0] + B[1] + B[2]) / 3
        return strictlyInside(ca, B) || strictlyInside(cb, A)
    }

    static func triangleDistance(_ t1: Tri, _ t2: Tri) -> (Double, SIMD3<Double>, SIMD3<Double>) {
        if trianglesIntersect(t1, t2) {
            return (0, t1.centroid, closestPointOnTriangle(t1.centroid, t2.a, t2.b, t2.c))
        }
        var best = Double.infinity
        var pa = t1.a, pb = t2.a
        func consider(_ p: SIMD3<Double>, _ q: SIMD3<Double>) {
            let d = simd_length(p - q)
            if d < best { best = d; pa = p; pb = q }
        }
        for v in [t1.a, t1.b, t1.c] { consider(v, closestPointOnTriangle(v, t2.a, t2.b, t2.c)) }
        for v in [t2.a, t2.b, t2.c] { consider(closestPointOnTriangle(v, t1.a, t1.b, t1.c), v) }
        let e1 = [(t1.a, t1.b), (t1.b, t1.c), (t1.c, t1.a)]
        let e2 = [(t2.a, t2.b), (t2.b, t2.c), (t2.c, t2.a)]
        for s in e1 {
            for u in e2 {
                let (p, q) = closestSegmentSegment(s.0, s.1, u.0, u.1)
                consider(p, q)
            }
        }
        return (best, pa, pb)
    }

    /// Minimum distance between the two triangle sets, with the closest pair of points.
    static func closestDistance(_ A: BVH, _ B: BVH) -> (Double, SIMD3<Double>, SIMD3<Double>) {
        guard !A.nodes.isEmpty, !B.nodes.isEmpty else { return (.infinity, .zero, .zero) }
        var best = Double.infinity
        var pa = SIMD3<Double>.zero, pb = SIMD3<Double>.zero
        var stack: [(Int32, Int32)] = [(0, 0)]
        while let (ia, ib) = stack.popLast() {
            let na = A.nodes[Int(ia)], nb = B.nodes[Int(ib)]
            if boxDistance(na.lo, na.hi, nb.lo, nb.hi) >= best && best < .infinity { continue }
            let leafA = na.left < 0, leafB = nb.left < 0
            if leafA && leafB {
                for i in Int(na.start)..<Int(na.start + na.count) {
                    for j in Int(nb.start)..<Int(nb.start + nb.count) {
                        let (d, p, q) = triangleDistance(A.tris[Int(A.order[i])], B.tris[Int(B.order[j])])
                        if d < best { best = d; pa = p; pb = q }
                    }
                }
            } else if leafB || (!leafA && (na.hi - na.lo).max() >= (nb.hi - nb.lo).max()) {
                stack.append((na.left, ib)); stack.append((na.right, ib))
            } else {
                stack.append((ia, nb.left)); stack.append((ia, nb.right))
            }
        }
        return (best, pa, pb)
    }

    /// Visits triangle pairs whose boxes are within `limit`.
    static func forEachNearPair(_ A: BVH, _ B: BVH, limit: Double, cap: Int = 400_000, _ body: (Int, Int) -> Void) {
        guard !A.nodes.isEmpty, !B.nodes.isEmpty else { return }
        var visited = 0
        var stack: [(Int32, Int32)] = [(0, 0)]
        while let (ia, ib) = stack.popLast() {
            let na = A.nodes[Int(ia)], nb = B.nodes[Int(ib)]
            if boxDistance(na.lo, na.hi, nb.lo, nb.hi) > limit { continue }
            let leafA = na.left < 0, leafB = nb.left < 0
            if leafA && leafB {
                for i in Int(na.start)..<Int(na.start + na.count) {
                    let ta = A.tris[Int(A.order[i])]
                    for j in Int(nb.start)..<Int(nb.start + nb.count) {
                        let tb = B.tris[Int(B.order[j])]
                        if boxDistance(ta.lo, ta.hi, tb.lo, tb.hi) > limit { continue }
                        visited += 1
                        if visited > cap { return }
                        body(Int(A.order[i]), Int(B.order[j]))
                    }
                }
            } else if leafB || (!leafA && (na.hi - na.lo).max() >= (nb.hi - nb.lo).max()) {
                stack.append((na.left, ib)); stack.append((na.right, ib))
            } else {
                stack.append((ia, nb.left)); stack.append((ia, nb.right))
            }
        }
    }

    // MARK: Point in mesh

    static func contains(_ p: SIMD3<Double>, _ mesh: BVH) -> Bool {
        guard !mesh.nodes.isEmpty else { return false }
        let dir = simd_normalize(SIMD3<Double>(1.0, 0.0137, 0.0071))
        var hits = 0
        var stack: [Int32] = [0]
        while let idx = stack.popLast() {
            let node = mesh.nodes[Int(idx)]
            if !rayHitsBox(p, dir, node.lo, node.hi) { continue }
            if node.left < 0 {
                for i in Int(node.start)..<Int(node.start + node.count) {
                    if rayHitsTriangle(p, dir, mesh.tris[Int(mesh.order[i])]) { hits += 1 }
                }
            } else {
                stack.append(node.left); stack.append(node.right)
            }
        }
        return hits % 2 == 1
    }

    static func rayHitsBox(_ o: SIMD3<Double>, _ d: SIMD3<Double>, _ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> Bool {
        var tmin = 0.0, tmax = Double.infinity
        for k in 0..<3 {
            if abs(d[k]) < 1e-15 {
                if o[k] < lo[k] || o[k] > hi[k] { return false }
            } else {
                var t1 = (lo[k] - o[k]) / d[k], t2 = (hi[k] - o[k]) / d[k]
                if t1 > t2 { swap(&t1, &t2) }
                tmin = max(tmin, t1); tmax = min(tmax, t2)
                if tmin > tmax { return false }
            }
        }
        return true
    }

    static func rayHitsTriangle(_ o: SIMD3<Double>, _ d: SIMD3<Double>, _ t: Tri) -> Bool {
        let e1 = t.b - t.a, e2 = t.c - t.a
        let h = simd_cross(d, e2)
        let det = simd_dot(e1, h)
        if abs(det) < 1e-14 { return false }
        let inv = 1 / det
        let s = o - t.a
        let u = inv * simd_dot(s, h)
        if u < 0 || u > 1 { return false }
        let q = simd_cross(s, e1)
        let v = inv * simd_dot(d, q)
        if v < 0 || u + v > 1 { return false }
        let tt = inv * simd_dot(e2, q)
        return tt > 1e-9
    }

    static func distanceToSurface(_ p: SIMD3<Double>, _ mesh: BVH) -> Double {
        guard !mesh.nodes.isEmpty else { return .infinity }
        var best = Double.infinity
        var stack: [Int32] = [0]
        while let idx = stack.popLast() {
            let node = mesh.nodes[Int(idx)]
            if pointBoxDistance(p, node.lo, node.hi) >= best { continue }
            if node.left < 0 {
                for i in Int(node.start)..<Int(node.start + node.count) {
                    let t = mesh.tris[Int(mesh.order[i])]
                    let q = closestPointOnTriangle(p, t.a, t.b, t.c)
                    best = min(best, simd_length(p - q))
                }
            } else {
                let l = mesh.nodes[Int(node.left)], r = mesh.nodes[Int(node.right)]
                if pointBoxDistance(p, l.lo, l.hi) < pointBoxDistance(p, r.lo, r.hi) {
                    stack.append(node.right); stack.append(node.left)
                } else {
                    stack.append(node.left); stack.append(node.right)
                }
            }
        }
        return best
    }

    static func centroidAndBounds(_ pts: [SIMD3<Double>]) -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        var sum = SIMD3<Double>.zero
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for p in pts { sum += p; lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (sum / Double(max(1, pts.count)), lo, hi)
    }

    static func bounds(_ tris: [Tri]) -> (SIMD3<Double>, SIMD3<Double>) {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        for t in tris { lo = simd_min(lo, t.lo); hi = simd_max(hi, t.hi) }
        return (lo, hi)
    }

    static func snapAxial(_ n: SIMD3<Double>) -> SIMD3<Double> {
        var v = n
        for k in 0..<3 where abs(v[k]) > 0.9995 {
            let s = v[k] < 0 ? -1.0 : 1.0
            v = .zero
            v[k] = s
            return v
        }
        return v
    }

    // MARK: Main entry

    static func analyze(
        meshA: STLMesh,
        meshB: STLMesh,
        placementB: MeshPlacement = .identity,
        nameA: String = "A",
        nameB: String = "B",
        touchTolerance: Double = touchToleranceMm
    ) -> MeshContactReport {
        let start = Date()
        let trisA = triangles(of: meshA)
        let trisB = triangles(of: meshB, transform: placementB.isIdentity ? nil : placementB.matrix)
        var report = analyzeCore(A: BVH(trisA), B: BVH(trisB), touchTolerance: touchTolerance)
        report.partAName = nameA
        report.partBName = nameB
        report.placementB = placementB
        report.computeMilliseconds = Date().timeIntervalSince(start) * 1000
        return report
    }

    private static func analyzeCore(A: BVH, B: BVH, touchTolerance: Double) -> MeshContactReport {
        guard !A.tris.isEmpty, !B.tris.isEmpty else {
            return MeshContactReport(status: .separated, minGapMm: .infinity, penetrationDepthMm: 0, closestPointA: .zero, closestPointB: .zero, contactCentroid: .zero, contactMin: .zero, contactMax: .zero, matingNormal: SIMD3(0, 0, 1), summaryLine: "One of the parts has no geometry.")
        }
        let (dist, cpA, cpB) = closestDistance(A, B)
        let (alo, ahi) = bounds(A.tris)
        let (blo, bhi) = bounds(B.tris)
        let centerA = (alo + ahi) / 2, centerB = (blo + bhi) / 2

        if dist > touchTolerance {
            var normal = cpB - cpA
            let len = simd_length(normal)
            normal = len > 1e-12 ? snapAxial(normal / len) : SIMD3(0, 0, 1)
            var axis = ""
            if let a = MeshContactReport.axisName(normal) { axis = " along " + a }
            let summary = "Separated by \(MeshContactReport.f2(dist)) mm\(axis) (closest A: \(MeshContactReport.vec(cpA)), B: \(MeshContactReport.vec(cpB)))"
            return MeshContactReport(status: .separated, minGapMm: dist, penetrationDepthMm: 0, closestPointA: cpA, closestPointB: cpB, contactCentroid: (cpA + cpB) / 2, contactMin: simd_min(cpA, cpB), contactMax: simd_max(cpA, cpB), matingNormal: normal, summaryLine: summary)
        }

        // Surfaces are within the touch tolerance: decide touching vs intersecting by looking for
        // proper crossings and for points of one solid lying strictly inside the other.
        var crossingPoints: [SIMD3<Double>] = []
        var coplanarPoints: [SIMD3<Double>] = []
        forEachNearPair(A, B, limit: 1e-5, cap: 600_000) { i, j in
            let ta = A.tris[i], tb = B.tris[j]
            guard trianglesIntersect(ta, tb) else { return }
            let coplanar = abs(abs(simd_dot(ta.n, tb.n)) - 1) < 1e-4 && abs(simd_dot(tb.n, ta.a - tb.a)) < 1e-5
            if coplanar {
                // Use vertices of A that lie on B's triangle (and vice versa) so the contact zone is exact.
                for v in [ta.a, ta.b, ta.c] where simd_length(v - closestPointOnTriangle(v, tb.a, tb.b, tb.c)) < 1e-5 { coplanarPoints.append(v) }
                for v in [tb.a, tb.b, tb.c] where simd_length(v - closestPointOnTriangle(v, ta.a, ta.b, ta.c)) < 1e-5 { coplanarPoints.append(v) }
                coplanarPoints.append(closestPointOnTriangle(ta.centroid, tb.a, tb.b, tb.c))
            } else {
                crossingPoints.append((ta.centroid + tb.centroid) / 2)
            }
        }

        // Interior samples: unique vertices plus edge midpoints and triangle centroids.
        struct Key: Hashable { var x: Int64; var y: Int64; var z: Int64 }
        func samples(_ tris: [Tri]) -> [SIMD3<Double>] {
            var pts: [SIMD3<Double>] = []
            var seen = Set<Key>()
            func add(_ p: SIMD3<Double>) {
                let k = Key(x: Int64((p.x * 1000).rounded()), y: Int64((p.y * 1000).rounded()), z: Int64((p.z * 1000).rounded()))
                if seen.insert(k).inserted { pts.append(p) }
            }
            for t in tris {
                add(t.a); add(t.b); add(t.c)
                add((t.a + t.b) / 2); add((t.b + t.c) / 2); add((t.c + t.a) / 2)
            }
            return pts
        }
        let surfaceMargin = 1e-3
        func insidePoints(_ pts: [SIMD3<Double>], other: BVH, lo: SIMD3<Double>, hi: SIMD3<Double>) -> [(SIMD3<Double>, Double)] {
            var result: [(SIMD3<Double>, Double)] = []
            var checked = 0
            for p in pts {
                if p.x < lo.x || p.y < lo.y || p.z < lo.z || p.x > hi.x || p.y > hi.y || p.z > hi.z { continue }
                checked += 1
                if checked > 80_000 { break }
                let d = distanceToSurface(p, other)
                if d <= surfaceMargin { continue }
                if contains(p, other) { result.append((p, d)) }
            }
            return result
        }
        let insideA = insidePoints(samples(A.tris), other: B, lo: blo, hi: bhi)
        let insideB = insidePoints(samples(B.tris), other: A, lo: alo, hi: ahi)

        var depth = 0.0
        for (_, d) in insideA { depth = max(depth, d) }
        for (_, d) in insideB { depth = max(depth, d) }
        // Crossings with no measurable penetration (e.g. a shaft resting exactly in a bore, or edges grazing)
        // are contact, not overlap.
        let intersecting = !insideA.isEmpty || !insideB.isEmpty || (!crossingPoints.isEmpty && depth > 0.05)

        if intersecting {
            var pts = crossingPoints
            pts.append(contentsOf: insideA.map { $0.0 })
            pts.append(contentsOf: insideB.map { $0.0 })
            if pts.isEmpty { pts = [(simd_max(alo, blo) + simd_min(ahi, bhi)) / 2] }
            let (c, lo, hi) = centroidAndBounds(pts)
            var normal = centerB - centerA
            normal = simd_length(normal) > 1e-9 ? snapAxial(simd_normalize(normal)) : SIMD3(0, 0, 1)
            let summary = "Intersecting by \(MeshContactReport.f2(depth)) mm around \(MeshContactReport.point(c)) mm"
            return MeshContactReport(status: .intersecting, minGapMm: 0, penetrationDepthMm: depth, closestPointA: cpA, closestPointB: cpB, contactCentroid: c, contactMin: lo, contactMax: hi, matingNormal: normal, summaryLine: summary)
        }

        // Touching: gather surface points of A that are within tolerance of B's surface.
        var contact: [SIMD3<Double>] = coplanarPoints
        var normalSum = SIMD3<Double>.zero
        var weight = 0.0
        let limit = dist + 0.05
        forEachNearPair(A, B, limit: limit, cap: 400_000) { i, j in
            let ta = A.tris[i], tb = B.tris[j]
            let (d, p, q) = triangleDistance(ta, tb)
            guard d <= limit else { return }
            contact.append(p)
            contact.append(q)
            // Only faces roughly parallel to the contact contribute to the mating normal.
            let parallel = abs(simd_dot(ta.n, tb.n))
            guard parallel > 0.9 else { return }
            var n = ta.n
            if simd_dot(n, centerB - ta.centroid) < 0 { n = -n }
            normalSum += n * ta.area
            weight += ta.area
        }
        if contact.isEmpty { contact = [cpA, cpB] }
        let (_, lo, hi) = centroidAndBounds(contact)
        var normal: SIMD3<Double>
        if weight > 0 && simd_length(normalSum) > 1e-9 {
            normal = simd_normalize(normalSum)
        } else if dist > 1e-6 {
            normal = simd_normalize(cpB - cpA)
        } else {
            let d = centerB - centerA
            normal = simd_length(d) > 1e-9 ? simd_normalize(d) : SIMD3(0, 0, 1)
        }
        if simd_dot(normal, centerB - centerA) < 0 { normal = -normal }
        normal = snapAxial(normal)
        // Report the center of the contact zone's bounding box (stable for symmetric face contact).
        let c = (lo + hi) / 2
        let size = hi - lo
        let dims = [size.x, size.y, size.z].sorted(by: >)
        let summary = "Touching at \(MeshContactReport.point(c)) mm (normal \(MeshContactReport.vec(normal)), contact area \(MeshContactReport.f1(dims[0])) × \(MeshContactReport.f1(dims[1])) mm)"
        return MeshContactReport(status: .touching, minGapMm: 0, penetrationDepthMm: 0, closestPointA: cpA, closestPointB: cpB, contactCentroid: c, contactMin: lo, contactMax: hi, matingNormal: normal, summaryLine: summary)
    }
}
