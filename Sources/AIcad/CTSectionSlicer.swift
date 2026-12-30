// CTSectionSlicer.swift
// CT-scan style cross-section slicer for STL meshes.
//
//  * Binary + ASCII STL loader (CTSTLMesh, easy to map from AIcad's STLMesh:
//    just copy the triangle vertices).
//  * Exact triangle-plane intersection along ANY 3D axis (origin + direction)
//    at arbitrary axial stations.
//  * Stitches the intersection segments into closed 2D loops (outer perimeters
//    and internal bore / cavity loops), classifies outer vs hole loops by
//    nesting, and computes area, centroid, radial envelope and the polar
//    profile r(theta) of any loop around a chosen axis point.
//
// Units: millimetres. Pure Swift + Foundation, no dependencies.
// Drop-in ready for Sources/AIcad/.

import Foundation

// MARK: - Vector helpers

@inlinable public func ctDot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
    a.x * b.x + a.y * b.y + a.z * b.z
}

@inlinable public func ctCross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3<Double>(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

@inlinable public func ctLength(_ a: SIMD3<Double>) -> Double { ctDot(a, a).squareRoot() }

@inlinable public func ctNormalize(_ a: SIMD3<Double>) -> SIMD3<Double> {
    let l = ctLength(a)
    return l > 1e-300 ? a / l : SIMD3<Double>(0, 0, 0)
}

@inlinable public func ctDot2(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
@inlinable public func ctLength2(_ a: SIMD2<Double>) -> Double { ctDot2(a, a).squareRoot() }

/// Any unit vector perpendicular to n.
func ctAnyPerpendicular(_ n: SIMD3<Double>) -> SIMD3<Double> {
    let a = abs(n.x) < 0.8 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
    return ctNormalize(ctCross(n, a))
}

// MARK: - Mesh

public struct CTTriangle: Sendable, Equatable {
    public var a: SIMD3<Double>
    public var b: SIMD3<Double>
    public var c: SIMD3<Double>

    public init(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
        self.a = a; self.b = b; self.c = c
    }

    public var vertices: [SIMD3<Double>] { [a, b, c] }
}

public enum CTSTLError: Error, CustomStringConvertible {
    case unreadable(String)
    case empty
    case malformed(String)

    public var description: String {
        switch self {
        case .unreadable(let p): return "Cannot read STL file: \(p)"
        case .empty: return "STL contains no triangles"
        case .malformed(let m): return "Malformed STL: \(m)"
        }
    }
}

/// Lightweight triangle mesh (millimetres). Map from AIcad's STLMesh by
/// copying each triangle's three vertices.
public struct CTSTLMesh: Sendable {
    public var triangles: [CTTriangle]

    public init(triangles: [CTTriangle]) { self.triangles = triangles }

    public init(vertices: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]) {
        self.triangles = vertices.map { CTTriangle($0.0, $0.1, $0.2) }
    }

    // MARK: Loading

    public static func load(contentsOf url: URL) throws -> CTSTLMesh {
        guard let data = try? Data(contentsOf: url) else { throw CTSTLError.unreadable(url.path) }
        return try load(data: data)
    }

    public static func load(path: String) throws -> CTSTLMesh {
        try load(contentsOf: URL(fileURLWithPath: path))
    }

    public static func load(data: Data) throws -> CTSTLMesh {
        guard data.count >= 15 else { throw CTSTLError.empty }
        // Binary if the size matches the 84 + 50 * n layout exactly.
        if data.count >= 84 {
            let n = data.withUnsafeBytes { raw -> UInt32 in
                var v: UInt32 = 0
                withUnsafeMutableBytes(of: &v) { dst in
                    dst.copyBytes(from: raw[80..<84])
                }
                return UInt32(littleEndian: v)
            }
            if UInt64(data.count) == 84 + 50 * UInt64(n) && n > 0 {
                return try loadBinary(data: data, count: Int(n))
            }
        }
        let head = String(decoding: data.prefix(512), as: UTF8.self).lowercased()
        if head.contains("solid") && head.contains("facet") {
            return try loadASCII(data: data)
        }
        // Binary files whose header starts with "solid" but whose size did not
        // match (trailing bytes) – accept if the count is plausible.
        if data.count >= 84 {
            let n = Int(data.withUnsafeBytes { raw -> UInt32 in
                var v: UInt32 = 0
                withUnsafeMutableBytes(of: &v) { $0.copyBytes(from: raw[80..<84]) }
                return UInt32(littleEndian: v)
            })
            if n > 0 && 84 + 50 * n <= data.count { return try loadBinary(data: data, count: n) }
        }
        throw CTSTLError.malformed("neither binary nor ASCII STL")
    }

    static func loadBinary(data: Data, count: Int) throws -> CTSTLMesh {
        var tris: [CTTriangle] = []
        tris.reserveCapacity(count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            func f(_ off: Int) -> Double {
                var v: UInt32 = 0
                withUnsafeMutableBytes(of: &v) { $0.copyBytes(from: raw[off..<off + 4]) }
                return Double(Float(bitPattern: UInt32(littleEndian: v)))
            }
            for i in 0..<count {
                let base = 84 + i * 50 + 12
                let a = SIMD3<Double>(f(base), f(base + 4), f(base + 8))
                let b = SIMD3<Double>(f(base + 12), f(base + 16), f(base + 20))
                let c = SIMD3<Double>(f(base + 24), f(base + 28), f(base + 32))
                tris.append(CTTriangle(a, b, c))
            }
        }
        if tris.isEmpty { throw CTSTLError.empty }
        return CTSTLMesh(triangles: tris)
    }

    static func loadASCII(data: Data) throws -> CTSTLMesh {
        let text = String(decoding: data, as: UTF8.self)
        var verts: [SIMD3<Double>] = []
        var tris: [CTTriangle] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("vertex") else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 4, let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) else {
                throw CTSTLError.malformed("bad vertex line: \(line)")
            }
            verts.append(SIMD3<Double>(x, y, z))
            if verts.count == 3 {
                tris.append(CTTriangle(verts[0], verts[1], verts[2]))
                verts.removeAll(keepingCapacity: true)
            }
        }
        if tris.isEmpty { throw CTSTLError.empty }
        return CTSTLMesh(triangles: tris)
    }

    /// Encode as binary STL (handy for fixtures / round-trip tests).
    public func binarySTLData(header: String = "AIcad CT STL") -> Data {
        var d = Data(count: 80)
        let h = Array(header.utf8.prefix(80))
        d.replaceSubrange(0..<h.count, with: h)
        var n = UInt32(triangles.count).littleEndian
        withUnsafeBytes(of: &n) { d.append(contentsOf: $0) }
        for t in triangles {
            let nrm = ctNormalize(ctCross(t.b - t.a, t.c - t.a))
            for v in [nrm, t.a, t.b, t.c] {
                for comp in [v.x, v.y, v.z] {
                    var f = Float(comp).bitPattern.littleEndian
                    withUnsafeBytes(of: &f) { d.append(contentsOf: $0) }
                }
            }
            d.append(0); d.append(0)
        }
        return d
    }

    // MARK: Bounds / transforms

    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>) {
        var lo = SIMD3<Double>(repeating: .infinity)
        var hi = SIMD3<Double>(repeating: -.infinity)
        for t in triangles {
            for v in t.vertices {
                lo = SIMD3<Double>(Swift.min(lo.x, v.x), Swift.min(lo.y, v.y), Swift.min(lo.z, v.z))
                hi = SIMD3<Double>(Swift.max(hi.x, v.x), Swift.max(hi.y, v.y), Swift.max(hi.z, v.z))
            }
        }
        if triangles.isEmpty { return (.zero, .zero) }
        return (lo, hi)
    }

    public var size: SIMD3<Double> { let b = bounds; return b.max - b.min }

    /// Apply an affine transform p' = R * p + t (R given by rows).
    public func transformed(rows R: [SIMD3<Double>], translation t: SIMD3<Double>) -> CTSTLMesh {
        func m(_ p: SIMD3<Double>) -> SIMD3<Double> {
            SIMD3<Double>(ctDot(R[0], p), ctDot(R[1], p), ctDot(R[2], p)) + t
        }
        return CTSTLMesh(triangles: triangles.map { CTTriangle(m($0.a), m($0.b), m($0.c)) })
    }

    public func translated(_ t: SIMD3<Double>) -> CTSTLMesh {
        CTSTLMesh(triangles: triangles.map { CTTriangle($0.a + t, $0.b + t, $0.c + t) })
    }

    /// Reverse every triangle winding (e.g. mirror).
    public func flippedWinding() -> CTSTLMesh {
        CTSTLMesh(triangles: triangles.map { CTTriangle($0.a, $0.c, $0.b) })
    }

    /// Signed volume (positive for outward winding).
    public var signedVolume: Double {
        var v = 0.0
        for t in triangles { v += ctDot(t.a, ctCross(t.b, t.c)) }
        return v / 6.0
    }
}

// MARK: - Axis / plane frame

/// A 3D slicing axis: axial station s is measured from `origin` along the unit
/// `direction`. The slice plane at station s is { p : dot(p - origin, direction) = s }.
public struct CTAxis: Sendable, Equatable {
    public var origin: SIMD3<Double>
    public var direction: SIMD3<Double>
    /// In-plane "u" axis (2D +x of slice coordinates). Always perpendicular to direction.
    public var u: SIMD3<Double>
    /// In-plane "v" axis (2D +y), chosen so u x v = direction.
    public var v: SIMD3<Double>

    public init(origin: SIMD3<Double> = .zero, direction: SIMD3<Double> = SIMD3<Double>(0, 0, 1), upHint: SIMD3<Double>? = nil) {
        let d = ctNormalize(direction)
        self.origin = origin
        self.direction = d
        var uu: SIMD3<Double>
        if let hint = upHint {
            // u = component of hint perpendicular to d
            let h = hint - d * ctDot(hint, d)
            uu = ctLength(h) > 1e-9 ? ctNormalize(h) : ctAnyPerpendicular(d)
        } else if abs(d.z) > 0.999 {
            uu = SIMD3<Double>(1, 0, 0) * (d.z > 0 ? 1 : -1)
        } else if abs(d.x) > 0.999 {
            // Keep +Z as the 2D vertical for X-axis slices when possible.
            uu = ctNormalize(ctCross(SIMD3<Double>(0, 0, 1), d))
        } else {
            uu = ctAnyPerpendicular(d)
        }
        self.u = uu
        self.v = ctCross(d, uu)
    }

    public static let z = CTAxis()
    public static let x = CTAxis(direction: SIMD3<Double>(1, 0, 0))
    public static let y = CTAxis(direction: SIMD3<Double>(0, 1, 0))

    /// Axial station of a 3D point.
    public func station(of p: SIMD3<Double>) -> Double { ctDot(p - origin, direction) }

    /// 3D point at axial station s on the axis line, plus in-plane offset.
    public func point(station s: Double, plane p: SIMD2<Double> = .zero) -> SIMD3<Double> {
        origin + direction * s + u * p.x + v * p.y
    }

    /// Project a 3D point into slice-plane 2D coordinates.
    public func project(_ p: SIMD3<Double>) -> SIMD2<Double> {
        let q = p - origin
        return SIMD2<Double>(ctDot(q, u), ctDot(q, v))
    }

    /// Axial extent of a mesh along this axis.
    public func range(of mesh: CTSTLMesh) -> (min: Double, max: Double) {
        var lo = Double.infinity, hi = -Double.infinity
        for t in mesh.triangles {
            for p in t.vertices {
                let s = station(of: p)
                lo = Swift.min(lo, s); hi = Swift.max(hi, s)
            }
        }
        return (lo, hi)
    }
}

// MARK: - 2D loops

public enum CTLoopKind: String, Sendable {
    case outer      // material inside, void outside (nesting depth even)
    case hole       // void inside, material outside (nesting depth odd)
}

public struct CTLoop: Sendable {
    /// Ordered vertices (not repeating the first point at the end).
    public var points: [SIMD2<Double>]
    public var isClosed: Bool
    /// Signed area (positive = counter-clockwise).
    public var signedArea: Double
    public var area: Double { abs(signedArea) }
    public var centroid: SIMD2<Double>
    public var perimeter: Double
    /// Nesting depth: number of other closed loops containing this loop.
    public var nestingDepth: Int = 0
    public var kind: CTLoopKind = .outer

    public init(points: [SIMD2<Double>], isClosed: Bool) {
        self.points = points
        self.isClosed = isClosed
        var a = 0.0, cx = 0.0, cy = 0.0, per = 0.0
        let n = points.count
        if isClosed && n >= 3 {
            for i in 0..<n {
                let p = points[i], q = points[(i + 1) % n]
                let cr = p.x * q.y - q.x * p.y
                a += cr
                cx += (p.x + q.x) * cr
                cy += (p.y + q.y) * cr
                per += ctLength2(q - p)
            }
            a /= 2
            if abs(a) > 1e-12 {
                centroid = SIMD2<Double>(cx / (6 * a), cy / (6 * a))
            } else {
                centroid = points.reduce(SIMD2<Double>.zero, +) / Double(n)
            }
            signedArea = a
        } else {
            for i in 0..<Swift.max(0, n - 1) { per += ctLength2(points[i + 1] - points[i]) }
            signedArea = 0
            centroid = n > 0 ? points.reduce(SIMD2<Double>.zero, +) / Double(n) : .zero
        }
        perimeter = per
    }

    public var bounds: (min: SIMD2<Double>, max: SIMD2<Double>) {
        var lo = SIMD2<Double>(repeating: .infinity), hi = SIMD2<Double>(repeating: -.infinity)
        for p in points { lo = SIMD2(Swift.min(lo.x, p.x), Swift.min(lo.y, p.y)); hi = SIMD2(Swift.max(hi.x, p.x), Swift.max(hi.y, p.y)) }
        return (lo, hi)
    }

    /// Even-odd point-in-polygon.
    public func contains(_ q: SIMD2<Double>) -> Bool {
        guard isClosed, points.count >= 3 else { return false }
        var inside = false
        let n = points.count
        var j = n - 1
        for i in 0..<n {
            let pi = points[i], pj = points[j]
            if (pi.y > q.y) != (pj.y > q.y) {
                let x = (pj.x - pi.x) * (q.y - pi.y) / (pj.y - pi.y) + pi.x
                if q.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Edges as (start, end) pairs.
    public var edges: [(SIMD2<Double>, SIMD2<Double>)] {
        let n = points.count
        guard n >= 2 else { return [] }
        let last = isClosed ? n : n - 1
        return (0..<last).map { (points[$0], points[($0 + 1) % n]) }
    }

    /// Minimum distance from point c to the loop boundary.
    public func minBoundaryDistance(from c: SIMD2<Double>) -> Double {
        var best = Double.infinity
        for (a, b) in edges {
            best = Swift.min(best, ctPointSegmentDistance(c, a, b))
        }
        return best
    }

    /// Maximum distance from point c to any loop vertex.
    public func maxVertexRadius(from c: SIMD2<Double>) -> Double {
        points.map { ctLength2($0 - c) }.max() ?? 0
    }

    /// Radial envelope of the loop around c.
    public func radialEnvelope(around c: SIMD2<Double>) -> CTRadialEnvelope {
        var rMin = Double.infinity, rMax = 0.0
        for (a, b) in edges {
            rMin = Swift.min(rMin, ctPointSegmentDistance(c, a, b))
            rMax = Swift.max(rMax, ctLength2(a - c))
        }
        if !rMin.isFinite { rMin = 0 }
        return CTRadialEnvelope(minRadius: rMin, maxRadius: rMax)
    }

    /// Polar profile r(theta) around c. For each ray from c, returns the
    /// distance to the first (nearest) boundary crossing, which for a
    /// star-shaped loop around c is the loop itself. NaN if the ray misses.
    public func polarProfile(around c: SIMD2<Double>, samples: Int = 1440, nearest: Bool = true) -> [Double] {
        var out = [Double](repeating: .nan, count: samples)
        let es = edges
        for k in 0..<samples {
            let th = 2 * Double.pi * Double(k) / Double(samples)
            let d = SIMD2<Double>(cos(th), sin(th))
            var best = nearest ? Double.infinity : -Double.infinity
            var found = false
            for (a, b) in es {
                let p = a - c, e = b - a
                let den = d.x * e.y - d.y * e.x
                if abs(den) < 1e-14 { continue }
                let t = (p.x * e.y - p.y * e.x) / den
                let s = (p.x * d.y - p.y * d.x) / den
                if s < -1e-9 || s > 1 + 1e-9 || t <= 1e-12 { continue }
                found = true
                best = nearest ? Swift.min(best, t) : Swift.max(best, t)
            }
            if found { out[k] = best }
        }
        return out
    }
}

public struct CTRadialEnvelope: Sendable, Equatable {
    /// Closest boundary distance from the axis (root / minor radius for a spline).
    public var minRadius: Double
    /// Farthest boundary distance from the axis (tip / major radius for a spline).
    public var maxRadius: Double
    public init(minRadius: Double, maxRadius: Double) { self.minRadius = minRadius; self.maxRadius = maxRadius }
}

func ctPointSegmentDistance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let ab = b - a
    let l2 = ctDot2(ab, ab)
    if l2 < 1e-24 { return ctLength2(p - a) }
    let t = Swift.max(0, Swift.min(1, ctDot2(p - a, ab) / l2))
    return ctLength2(p - (a + ab * t))
}

// MARK: - Section

public struct CTSection: Sendable {
    public var station: Double
    public var axis: CTAxis
    public var loops: [CTLoop]       // closed loops
    public var openChains: [CTLoop]  // unclosed chains (mesh defects / open scans)
    public var segmentCount: Int

    public init(station: Double, axis: CTAxis, loops: [CTLoop], openChains: [CTLoop], segmentCount: Int) {
        self.station = station
        self.axis = axis
        self.loops = loops
        self.openChains = openChains
        self.segmentCount = segmentCount
    }

    public var closedLoops: [CTLoop] { loops }

    /// Net material area: outer loops minus holes.
    public var materialArea: Double {
        loops.reduce(0.0) { $0 + ($1.kind == .outer ? $1.area : -$1.area) }
    }

    /// Closed loops that contain the 2D point c, smallest first.
    public func loops(containing c: SIMD2<Double>) -> [CTLoop] {
        loops.filter { $0.contains(c) }.sorted { $0.area < $1.area }
    }

    /// True when c lies in material (inside an odd number of closed loops).
    public func isMaterial(at c: SIMD2<Double>) -> Bool {
        loops.filter { $0.contains(c) }.count % 2 == 1
    }
}

// MARK: - Slicer

public struct CTSectionSlicer: Sendable {
    public var mesh: CTSTLMesh
    public var axis: CTAxis
    /// Vertices within this distance (mm) of the plane count as lying on it.
    public var planeEpsilon: Double
    /// Endpoints within this distance (mm) are stitched together.
    public var stitchTolerance: Double
    /// Per-triangle axial extents along axis, plus 1D uniform slab buckets for O(1) slice lookup.
    private var triMin: [Double] = []
    private var triMax: [Double] = []
    private var slabMin: Double = 0
    private var slabScale: Double = 0
    private var slabs: [[Int]] = []
    private let slabCount = 256

    public init(mesh: CTSTLMesh, axis: CTAxis = .z, planeEpsilon: Double = 1e-7, stitchTolerance: Double = 1e-4) {
        self.mesh = mesh
        self.axis = axis
        self.planeEpsilon = planeEpsilon
        self.stitchTolerance = stitchTolerance
        let n = mesh.triangles.count
        var mins: [Double] = []
        var maxs: [Double] = []
        mins.reserveCapacity(n)
        maxs.reserveCapacity(n)
        let o = axis.origin, d = axis.direction
        var gMin = Double.infinity
        var gMax = -Double.infinity
        for t in mesh.triangles {
            let a = ctDot(t.a - o, d), b = ctDot(t.b - o, d), c = ctDot(t.c - o, d)
            let lo = Swift.min(a, b, c)
            let hi = Swift.max(a, b, c)
            mins.append(lo)
            maxs.append(hi)
            if lo < gMin { gMin = lo }
            if hi > gMax { gMax = hi }
        }
        triMin = mins
        triMax = maxs
        if n > 0 && gMax > gMin {
            slabMin = gMin
            let span = gMax - gMin
            slabScale = Double(slabCount) / span
            var buckets = [[Int]](repeating: [], count: slabCount)
            for i in 0..<n {
                let b0 = Swift.max(0, Swift.min(slabCount - 1, Int((mins[i] - gMin) * slabScale)))
                let b1 = Swift.max(0, Swift.min(slabCount - 1, Int((maxs[i] - gMin) * slabScale)))
                for b in b0...b1 {
                    buckets[b].append(i)
                }
            }
            slabs = buckets
        }
    }

    /// Candidate triangles whose axial extent contains the station (O(1) slab bucket lookup).
    func candidates(at station: Double) -> [Int] {
        guard !slabs.isEmpty else { return [] }
        let sLow = station - planeEpsilon
        let sHigh = station + planeEpsilon
        let b0 = Swift.max(0, Swift.min(slabCount - 1, Int((sLow - slabMin) * slabScale)))
        let b1 = Swift.max(0, Swift.min(slabCount - 1, Int((sHigh - slabMin) * slabScale)))
        var out: [Int] = []
        if b0 == b1 {
            let bucket = slabs[b0]
            out.reserveCapacity(bucket.count)
            for i in bucket where triMin[i] <= sHigh && triMax[i] >= sLow {
                out.append(i)
            }
        } else {
            var seen = Set<Int>()
            for b in b0...b1 {
                for i in slabs[b] where triMin[i] <= sHigh && triMax[i] >= sLow && seen.insert(i).inserted {
                    out.append(i)
                }
            }
        }
        return out
    }

    /// Exact intersection segments of the mesh with the plane at `station`, in 2D slice coordinates.
    public func intersectionSegments(at station: Double) -> [(SIMD2<Double>, SIMD2<Double>)] {
        var segs: [(SIMD2<Double>, SIMD2<Double>)] = []
        segs.reserveCapacity(256)
        let eps = planeEpsilon
        let o = axis.origin, d = axis.direction
        for ti in candidates(at: station) {
            let tri = mesh.triangles[ti]
            let vs = [tri.a, tri.b, tri.c]
            let ds = [ctDot(tri.a - o, d) - station, ctDot(tri.b - o, d) - station, ctDot(tri.c - o, d) - station]
            var pos = 0, neg = 0, on = 0
            for x in ds {
                if x > eps { pos += 1 } else if x < -eps { neg += 1 } else { on += 1 }
            }
            if on == 3 { continue }                 // coplanar face: boundary comes from neighbouring faces
            if pos == 0 && on == 0 { continue }
            if neg == 0 && on == 0 { continue }
            var pts: [SIMD3<Double>] = []
            for i in 0..<3 {
                let j = (i + 1) % 3
                let di = ds[i], dj = ds[j]
                let iOn = abs(di) <= eps, jOn = abs(dj) <= eps
                if iOn { pts.append(vs[i]); continue }
                if jOn { continue } // added when j is the start of its edge
                if (di > 0) != (dj > 0) {
                    let t = di / (di - dj)
                    pts.append(vs[i] + (vs[j] - vs[i]) * t)
                }
            }
            // Deduplicate
            var uniq: [SIMD3<Double>] = []
            for p in pts where !uniq.contains(where: { ctLength($0 - p) <= Swift.max(eps * 10, 1e-9) }) { uniq.append(p) }
            if uniq.count < 2 { continue }
            if uniq.count == 2 {
                segs.append((axis.project(uniq[0]), axis.project(uniq[1])))
            } else {
                // Degenerate (e.g. edge on plane plus extra vertex): take the farthest pair.
                var best = 0.0, bi = 0, bj = 1
                for i in 0..<uniq.count { for j in (i + 1)..<uniq.count {
                    let l = ctLength(uniq[i] - uniq[j]); if l > best { best = l; bi = i; bj = j }
                } }
                segs.append((axis.project(uniq[bi]), axis.project(uniq[bj])))
            }
        }
        return segs
    }

    /// Slice at one axial station and stitch loops.
    public func slice(at station: Double) -> CTSection {
        let segs = intersectionSegments(at: station)
        let (loops, open) = CTSectionSlicer.stitch(segments: segs, tolerance: stitchTolerance)
        return CTSection(station: station, axis: axis, loops: loops, openChains: open, segmentCount: segs.count)
    }

    /// CT-scan stack: slices from `from` to `through` every `step` mm (inclusive).
    public func sliceStack(from start: Double, through end: Double, step: Double) -> [CTSection] {
        precondition(step > 0)
        var out: [CTSection] = []
        var s = start
        while s <= end + step * 1e-6 {
            out.append(slice(at: s))
            s += step
        }
        return out
    }

    /// Evenly spaced stations.
    public static func stations(from start: Double, through end: Double, step: Double) -> [Double] {
        var out: [Double] = []
        var s = start
        while s <= end + step * 1e-6 { out.append(s); s += step }
        return out
    }

    // MARK: Stitching

    struct GridKey: Hashable { var x: Int; var y: Int }

    public static func stitch(segments: [(SIMD2<Double>, SIMD2<Double>)], tolerance tol: Double) -> (loops: [CTLoop], open: [CTLoop]) {
        // 1. Cluster endpoints into nodes with a spatial hash.
        let cell = Swift.max(tol * 2, 1e-12)
        var nodes: [SIMD2<Double>] = []
        var grid: [GridKey: [Int]] = [:]
        func nodeIndex(_ p: SIMD2<Double>) -> Int {
            let gx = Int((p.x / cell).rounded(.down)), gy = Int((p.y / cell).rounded(.down))
            for dx in -1...1 { for dy in -1...1 {
                if let ids = grid[GridKey(x: gx + dx, y: gy + dy)] {
                    for id in ids where ctLength2(nodes[id] - p) <= tol { return id }
                }
            } }
            nodes.append(p)
            grid[GridKey(x: gx, y: gy), default: []].append(nodes.count - 1)
            return nodes.count - 1
        }
        var edges: [(Int, Int)] = []
        var seen = Set<Int64>()
        for (a, b) in segments {
            let i = nodeIndex(a), j = nodeIndex(b)
            if i == j { continue }
            let lo = Int64(Swift.min(i, j)), hi = Int64(Swift.max(i, j))
            let key = lo * Int64(Int32.max) + hi
            if seen.contains(key) { continue }   // duplicate segment (shared coplanar edges)
            seen.insert(key)
            edges.append((i, j))
        }
        var adj: [[Int]] = Array(repeating: [], count: nodes.count) // edge ids
        for (e, ij) in edges.enumerated() { let (i, j) = ij; adj[i].append(e); adj[j].append(e) }

        var used = [Bool](repeating: false, count: edges.count)
        var loops: [CTLoop] = []
        var open: [CTLoop] = []

        func other(_ e: Int, _ n: Int) -> Int { edges[e].0 == n ? edges[e].1 : edges[e].0 }

        for e0 in 0..<edges.count where !used[e0] {
            used[e0] = true
            let startNode = edges[e0].0
            var chainNodes = [startNode]
            var cur = edges[e0].1
            var closed = false
            chainNodes.append(cur)
            while true {
                if cur == startNode { closed = true; break }
                // Prefer an unused edge; at non-manifold junctions pick the one that
                // continues most straight (smallest turn).
                let candidates = adj[cur].filter { !used[$0] }
                if candidates.isEmpty { break }
                var pick = candidates[0]
                if candidates.count > 1 {
                    let prev = chainNodes[chainNodes.count - 2]
                    let inDir = ctNormalize2(nodes[cur] - nodes[prev])
                    var bestScore = -Double.infinity
                    for c in candidates {
                        let nd = other(c, cur)
                        let outDir = ctNormalize2(nodes[nd] - nodes[cur])
                        let score = ctDot2(inDir, outDir)
                        if score > bestScore { bestScore = score; pick = c }
                    }
                }
                used[pick] = true
                cur = other(pick, cur)
                chainNodes.append(cur)
            }
            if closed { chainNodes.removeLast() }
            // If not closed, try to extend backwards from startNode.
            if !closed {
                var back: [Int] = []
                var c = startNode
                while true {
                    let candidates = adj[c].filter { !used[$0] }
                    if candidates.isEmpty { break }
                    let pick = candidates[0]
                    used[pick] = true
                    c = other(pick, c)
                    back.append(c)
                    if c == chainNodes.last { closed = true; back.removeLast(); break }
                }
                chainNodes = back.reversed() + chainNodes
            }
            // Remove consecutive duplicates
            var pts: [SIMD2<Double>] = []
            for n in chainNodes {
                if let l = pts.last, ctLength2(l - nodes[n]) <= tol { continue }
                pts.append(nodes[n])
            }
            if closed, pts.count >= 2, ctLength2(pts[0] - pts[pts.count - 1]) <= tol { pts.removeLast() }
            if closed && pts.count >= 3 {
                loops.append(CTLoop(points: pts, isClosed: true))
            } else if pts.count >= 2 {
                // Nearly closed chains (small gap from mesh defects) are closed if the gap is tiny.
                let gap = ctLength2(pts[0] - pts[pts.count - 1])
                var per = 0.0
                for i in 0..<(pts.count - 1) { per += ctLength2(pts[i + 1] - pts[i]) }
                if pts.count >= 3 && gap <= Swift.max(tol * 10, per * 0.002) {
                    loops.append(CTLoop(points: pts, isClosed: true))
                } else {
                    open.append(CTLoop(points: pts, isClosed: false))
                }
            }
        }

        // 2. Nesting classification.
        for i in 0..<loops.count {
            var depth = 0
            let probe = loops[i].points[0]
            for j in 0..<loops.count where j != i {
                if loops[j].area > loops[i].area && loops[j].contains(probe) { depth += 1 }
            }
            loops[i].nestingDepth = depth
            loops[i].kind = depth % 2 == 0 ? .outer : .hole
        }
        loops.sort { $0.area > $1.area }
        return (loops, open)
    }
}

func ctNormalize2(_ a: SIMD2<Double>) -> SIMD2<Double> {
    let l = ctLength2(a)
    return l > 1e-300 ? a / l : .zero
}
