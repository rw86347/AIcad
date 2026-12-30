import Foundation
import simd

/// Right-click "Drill a Hole" geometry + OpenSCAD code generation.
///
/// Standing rule (Rodger): a through-hole cutter MUST extend past BOTH ends of the part
/// (bounding-box projection along the drill axis, +4 mm past each side) so OpenSCAD never
/// leaves a zero-thickness skin closing over the hole. A blind hole starts 2 mm outside the
/// entry face for the same reason.
enum DrillHoleCode {
    static let marker = "// aicad-drilled-holes"
    static let throughOvershoot = 4.0
    static let blindEntryOvershoot = 2.0
    static let segments = 72

    enum Mode: String, CaseIterable, Equatable {
        case pin
        case drill
        var title: String { self == .pin ? "Set Pin / Laser Dot" : "Drill a Hole" }
    }

    enum AxisChoice: String, CaseIterable, Equatable {
        case normal, x, y, z
        var title: String {
            switch self {
            case .normal: return "Normal"
            case .x: return "X"
            case .y: return "Y"
            case .z: return "Z"
            }
        }
    }

    struct Cylinder: Equatable {
        /// Start of the cutter (OpenSCAD cylinder base).
        var start: SIMD3<Double>
        /// Unit direction from start toward the end of the cutter.
        var direction: SIMD3<Double>
        var length: Double
        var radius: Double
        var end: SIMD3<Double> { start + direction * length }
    }

    // MARK: - Directions

    static func normalized(_ v: SIMD3<Double>, fallback: SIMD3<Double> = SIMD3(0, 0, 1)) -> SIMD3<Double> {
        let l = simd_length(v)
        guard l.isFinite, l > 1e-12 else { return fallback }
        return v / l
    }

    /// Snaps a surface normal to the nearest cardinal axis when it is within degrees of it,
    /// so slightly faceted STL normals drill dead straight.
    static func snapNormal(_ n: SIMD3<Double>, degrees: Double = 3.0) -> SIMD3<Double> {
        let u = normalized(n)
        let limit = cos(degrees * .pi / 180)
        let axes: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
        var best: SIMD3<Double>? = nil
        var bestDot = limit
        for a in axes {
            let d = simd_dot(u, a)
            if abs(d) >= bestDot - 1e-12 {
                bestDot = abs(d)
                best = d >= 0 ? a : -a
            }
        }
        return best ?? u
    }

    /// Outward drill direction for the chosen axis. Cardinal choices take the sign that points
    /// out of the clicked surface (same side as the outward normal).
    static func outwardDirection(choice: AxisChoice, normal: SIMD3<Double>) -> SIMD3<Double> {
        let n = snapNormal(normal)
        switch choice {
        case .normal:
            return n
        case .x, .y, .z:
            let a: SIMD3<Double> = choice == .x ? SIMD3(1, 0, 0) : (choice == .y ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1))
            let d = simd_dot(a, n)
            if abs(d) < 1e-9 { return a }
            return d >= 0 ? a : -a
        }
    }

    // MARK: - Cutter geometry

    /// Projection range [min, max] of points onto unit dir.
    static func projectionRange(points: [SIMD3<Double>], dir: SIMD3<Double>) -> (min: Double, max: Double)? {
        guard !points.isEmpty else { return nil }
        var lo = Double.infinity, hi = -Double.infinity
        for p in points {
            let d = simd_dot(p, dir)
            lo = Swift.min(lo, d)
            hi = Swift.max(hi, d)
        }
        return (lo, hi)
    }

    /// Through-hole cutter: one continuous cylinder from minProj - 4 to maxProj + 4 along the axis through center.
    static func throughCylinder(center: SIMD3<Double>, outward: SIMD3<Double>, points: [SIMD3<Double>], diameter: Double) -> Cylinder {
        let axis = normalized(outward)
        let pc = simd_dot(center, axis)
        let range = projectionRange(points: points, dir: axis) ?? (pc - 10, pc + 10)
        let lo = range.min - throughOvershoot
        let hi = range.max + throughOvershoot
        return Cylinder(start: center + axis * (lo - pc), direction: axis, length: hi - lo, radius: diameter / 2)
    }

    /// Blind-hole cutter: starts 2 mm outside the entry face and stops exactly depth mm below it.
    static func blindCylinder(center: SIMD3<Double>, outward: SIMD3<Double>, diameter: Double, depth: Double) -> Cylinder {
        let out = normalized(outward)
        let d = Swift.max(0.01, depth)
        return Cylinder(start: center + out * blindEntryOvershoot, direction: -out, length: d + blindEntryOvershoot, radius: diameter / 2)
    }

    /// Orthonormal right-handed basis whose third column is dir (maps +Z onto dir).
    static func basis(aligningZTo dir: SIMD3<Double>, origin: SIMD3<Double>) -> Affine4 {
        let w = normalized(dir)
        let helper: SIMD3<Double> = abs(w.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
        let u = normalized(simd_cross(helper, w), fallback: SIMD3(1, 0, 0))
        let v = simd_cross(w, u)
        return Affine4(m: [
            u.x, v.x, w.x, origin.x,
            u.y, v.y, w.y, origin.y,
            u.z, v.z, w.z, origin.z,
            0, 0, 0, 1
        ])
    }

    static func fmt(_ v: Double) -> String {
        let r = (v * 1e6).rounded() / 1e6
        if r == r.rounded() && abs(r) < 1e15 { return String(Int(r)) }
        return String(format: "%.6g", r)
    }

    /// OpenSCAD statement for a cutter cylinder.
    static func cutterStatement(_ c: Cylinder, note: String) -> String {
        let m = basis(aligningZTo: c.direction, origin: c.start)
        return m.multmatrixCall() + " cylinder(h = " + fmt(c.length) + ", r = " + fmt(c.radius) + ", $fn = " + String(segments) + "); " + marker + " " + note
    }

    // MARK: - Affine inverse

    static func inverse(_ a: Affine4) -> Affine4? {
        let m = a.m
        let a00 = m[0], a01 = m[1], a02 = m[2]
        let a10 = m[4], a11 = m[5], a12 = m[6]
        let a20 = m[8], a21 = m[9], a22 = m[10]
        let c00 = a11 * a22 - a12 * a21
        let c01 = a12 * a20 - a10 * a22
        let c02 = a10 * a21 - a11 * a20
        let det = a00 * c00 + a01 * c01 + a02 * c02
        guard abs(det) > 1e-15 else { return nil }
        let inv = [
            c00 / det, (a02 * a21 - a01 * a22) / det, (a01 * a12 - a02 * a11) / det,
            c01 / det, (a00 * a22 - a02 * a20) / det, (a02 * a10 - a00 * a12) / det,
            c02 / det, (a01 * a20 - a00 * a21) / det, (a00 * a11 - a01 * a10) / det
        ]
        let t = SIMD3(m[3], m[7], m[11])
        let ti = SIMD3(
            inv[0] * t.x + inv[1] * t.y + inv[2] * t.z,
            inv[3] * t.x + inv[4] * t.y + inv[5] * t.z,
            inv[6] * t.x + inv[7] * t.y + inv[8] * t.z
        )
        return Affine4(m: [
            inv[0], inv[1], inv[2], -ti.x,
            inv[3], inv[4], inv[5], -ti.y,
            inv[6], inv[7], inv[8], -ti.z,
            0, 0, 0, 1
        ])
    }

    /// Uniform scale factor of an affine transform.
    static func scaleFactor(_ a: Affine4) -> Double {
        let m = a.m
        let sx = simd_length(SIMD3(m[0], m[4], m[8]))
        let sy = simd_length(SIMD3(m[1], m[5], m[9]))
        let sz = simd_length(SIMD3(m[2], m[6], m[10]))
        let s = (sx + sy + sz) / 3
        return s > 1e-12 ? s : 1
    }

    /// Maps a world-space cutter into the local frame of a part wrapped in matrix (local -> world).
    static func localCylinder(_ c: Cylinder, worldFromLocal matrix: Affine4) -> Cylinder {
        guard let inv = inverse(matrix) else { return c }
        let s = scaleFactor(matrix)
        let p0 = inv.apply(c.start)
        let p1 = inv.apply(c.end)
        return Cylinder(start: p0, direction: normalized(p1 - p0), length: simd_length(p1 - p0), radius: c.radius / s)
    }

    // MARK: - Source editing

    private static func isDrilledDifference(_ r: PartTransformCode.Span, c: [Character], blank: [Character]) -> Bool {
        let s = PartTransformCode.stripped(blank, r)
        guard s.hasPrefix("difference") else { return false }
        return String(c[r.start..<r.end]).contains(marker)
    }

    private static func indent(of index: Int, c: [Character]) -> String {
        var lineStart = index
        while lineStart > 0 && c[lineStart - 1] != "\n" { lineStart -= 1 }
        return String(c[lineStart..<index].prefix(while: { $0 == " " || $0 == "\t" }))
    }

    private static func trimmed(_ r: PartTransformCode.Span, c: [Character]) -> PartTransformCode.Span {
        var s = r.start, e = r.end
        while s < e && c[s].isWhitespace { s += 1 }
        while e > s && c[e - 1].isWhitespace { e -= 1 }
        return PartTransformCode.Span(start: s, end: max(s, e))
    }

    /// Appends cutter inside an existing drilled difference, or wraps target in a new one.
    private static func insert(cutter: String, into target: PartTransformCode.Span, c: [Character], blank: [Character]) -> [Character] {
        var out = c
        let ind = indent(of: target.start, c: c)
        if isDrilledDifference(target, c: c, blank: blank), let body = PartTransformCode.braceBody(of: target, blank: blank) {
            var at = body.end
            while at > body.start && (c[at - 1] == " " || c[at - 1] == "\t" || c[at - 1] == "\n") { at -= 1 }
            let text = "\n" + ind + "    " + cutter + "\n" + ind
            out.replaceSubrange(at..<at, with: Array(text))
            return out
        }
        let original = String(c[target.start..<target.end])
        let replacement = "difference() {\n"
            + ind + "    " + marker + "\n"
            + ind + "    " + original + "\n"
            + ind + "    " + cutter + "\n"
            + ind + "}"
        out.replaceSubrange(target.start..<target.end, with: Array(replacement))
        return out
    }

    /// Inserts a WORLD-space cutter into source.
    /// partIndex nil drills the whole body (single-part tab); otherwise drills only that assembly part.
    /// If the target sits inside an aicad-part-transform multmatrix wrapper, the cutter is placed
    /// inside the wrapper in the part's local frame so later moves keep the hole glued to the part.
    static func drilling(cutter world: Cylinder, note: String, partIndex: Int?, source: String) -> String? {
        let (spans, c, blank) = PartTransformCode.partSpans(source: source)
        guard !spans.isEmpty else { return nil }
        var target: PartTransformCode.Span
        if let partIndex {
            guard partIndex >= 0, partIndex < spans.count else { return nil }
            target = spans[partIndex]
        } else {
            target = PartTransformCode.Span(start: spans.first!.start, end: spans.last!.end)
        }

        // Case 1: the target itself is a transform wrapper -> edit inside it, in local coordinates.
        if let w = PartTransformCode.existingWrapper(at: target, c: c, blank: blank) {
            let inner = trimmed(w.inner, c: c)
            let local = localCylinder(world, worldFromLocal: w.matrix)
            let out = insert(cutter: cutterStatement(local, note: note), into: inner, c: c, blank: blank)
            return String(out)
        }

        // Case 2: drilled difference whose solid is a transform wrapper (transform applied after drilling).
        if isDrilledDifference(target, c: c, blank: blank), let body = PartTransformCode.braceBody(of: target, blank: blank) {
            let children = PartTransformCode.statementSpans(c, blank: blank, in: body)
            if let solid = children.first(where: { PartTransformCode.existingWrapper(at: $0, c: c, blank: blank) != nil }),
               let w = PartTransformCode.existingWrapper(at: solid, c: c, blank: blank) {
                let inner = trimmed(w.inner, c: c)
                let local = localCylinder(world, worldFromLocal: w.matrix)
                let out = insert(cutter: cutterStatement(local, note: note), into: inner, c: c, blank: blank)
                return String(out)
            }
        }

        let out = insert(cutter: cutterStatement(world, note: note), into: target, c: c, blank: blank)
        return String(out)
    }
}
