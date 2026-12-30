import Foundation
import simd

// MARK: - Manufacturing process

enum ManufacturingProcess: String, Sendable, CaseIterable {
    case wireEDM = "wire_edm"
    case cnc = "cnc"
    case print3D = "3d_print"
    case auto = "auto"

    /// Normalizes user/API spellings ("wire-EDM", "Wire EDM", "3D print", "fdm", ...).
    static func parse(_ raw: String?) -> ManufacturingProcess? {
        guard let raw else { return nil }
        let s = raw.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        switch s {
        case "wire_edm", "wireedm", "edm", "wedm", "wire", "laser", "waterjet", "2d", "dxf": return .wireEDM
        case "cnc", "mill", "milling", "cnc_mill", "machined": return .cnc
        case "3d_print", "3dprint", "print", "printed", "fdm", "sla", "additive": return .print3D
        case "auto", "": return .auto
        default: return nil
        }
    }

    /// "auto" infers wire-EDM when the chat or code mentions wire-EDM, DXF, laser/waterjet cutting, or a 2D plate.
    static func resolve(_ requested: ManufacturingProcess, context: String) -> ManufacturingProcess {
        guard requested == .auto else { return requested }
        let s = context.lowercased()
        let hints = ["wire-edm", "wire edm", "wire_edm", "wireedm", "wedm", "dxf", "waterjet", "water jet", "laser cut", "laser-cut", "2d plate", "2d cut"]
        if hints.contains(where: { s.contains($0) }) { return .wireEDM }
        if s.contains("3d print") || s.contains("3d-print") || s.contains("3d_print") { return .print3D }
        if s.contains("cnc") { return .cnc }
        return .auto
    }
}

extension FastenerSpec {
    /// Diameter of the head/nut/washer envelope that must stay clear for insertion and tightening.
    var headClearanceDiameter: Double { shcsHeadDiameterMm }
    var headHeightMm: Double { max(shcsHeadHeightMm, hexNutHeightMm) }
}
import Foundation
import simd

extension CADFitTestRunner {

    struct CylinderIntrusion {
        var hit: Bool
        var penetrationMm: Double
        var point: SIMD3<Double>?
    }

    /// Exact test: does any triangle of `tris` enter the finite cylinder whose axis is the plate axis?
    /// Also catches a solid that fully contains the cylinder (axis sample inside the mesh).
    static func cylinderIntrusion(
        center2D: SIMD2<Double>,
        radius: Double,
        wStart: Double,
        wEnd: Double,
        tris: [MeshContactAnalyzer.Tri],
        bvh: MeshContactAnalyzer.BVH?,
        frame: PlateFrame
    ) -> CylinderIntrusion {
        var best = CylinderIntrusion(hit: false, penetrationMm: 0, point: nil)
        guard wEnd > wStart, radius > 0 else { return best }
        let c = center2D
        for t in tris {
            let ws = [frame.w(t.a), frame.w(t.b), frame.w(t.c)]
            if ws.max()! < wStart - 1e-9 || ws.min()! > wEnd + 1e-9 { continue }
            let uvs = [t.a, t.b, t.c].map { frame.project2D($0) }
            let lo = uvs.reduce(uvs[0]) { simd_min($0, $1) }
            let hi = uvs.reduce(uvs[0]) { simd_max($0, $1) }
            let dx = max(lo.x - c.x, 0, c.x - hi.x)
            let dy = max(lo.y - c.y, 0, c.y - hi.y)
            if dx * dx + dy * dy > radius * radius { continue }

            var poly: [(uv: SIMD2<Double>, w: Double)] = zip(uvs, ws).map { ($0, $1) }
            poly = clipSlab(poly, limit: wStart, keepAbove: true)
            poly = clipSlab(poly, limit: wEnd, keepAbove: false)
            guard !poly.isEmpty else { continue }
            let pts = poly.map { $0.uv }

            var minDist = Double.infinity
            var minPt = pts[0]
            var minW = poly[0].w
            if pts.count >= 3 && pointInPoly(c, pts) {
                minDist = 0
                minPt = c
                minW = poly.map { $0.w }.reduce(0, +) / Double(poly.count)
            } else {
                let n = pts.count
                let edges = n == 1 ? 0 : (n == 2 ? 1 : n)
                if n == 1 { minDist = simd_length(pts[0] - c) }
                for i in 0..<edges {
                    let a = pts[i]
                    let b = pts[(i + 1) % n]
                    let (d, q, s) = distPointSegment(c, a, b)
                    if d < minDist {
                        minDist = d
                        minPt = q
                        minW = poly[i].w + (poly[(i + 1) % n].w - poly[i].w) * s
                    }
                }
            }
            if minDist < radius - 1e-6 {
                let pen = radius - minDist
                if !best.hit || pen > best.penetrationMm {
                    best = CylinderIntrusion(hit: true, penetrationMm: pen, point: frame.point(u: minPt.x, v: minPt.y, w: minW))
                }
            }
        }
        if !best.hit, let bvh {
            for f in [0.2, 0.5, 0.8] {
                let mid = frame.point(u: c.x, v: c.y, w: wStart + (wEnd - wStart) * f)
                if MeshContactAnalyzer.contains(mid, bvh) {
                    best = CylinderIntrusion(hit: true, penetrationMm: radius, point: mid)
                    break
                }
            }
        }
        return best
    }

    private static func clipSlab(_ poly: [(uv: SIMD2<Double>, w: Double)], limit: Double, keepAbove: Bool) -> [(uv: SIMD2<Double>, w: Double)] {
        guard !poly.isEmpty else { return [] }
        func inside(_ p: (uv: SIMD2<Double>, w: Double)) -> Bool { keepAbove ? p.w >= limit - 1e-9 : p.w <= limit + 1e-9 }
        var out: [(uv: SIMD2<Double>, w: Double)] = []
        for i in 0..<poly.count {
            let a = poly[i]
            let b = poly[(i + 1) % poly.count]
            let ia = inside(a), ib = inside(b)
            if ia { out.append(a) }
            if ia != ib {
                let denom = b.w - a.w
                let t = abs(denom) < 1e-12 ? 0 : (limit - a.w) / denom
                out.append((a.uv + (b.uv - a.uv) * t, limit))
            }
        }
        return out
    }

    private static func pointInPoly(_ p: SIMD2<Double>, _ poly: [SIMD2<Double>]) -> Bool {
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

    private static func distPointSegment(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> (Double, SIMD2<Double>, Double) {
        let ab = b - a
        let len2 = simd_length_squared(ab)
        var t = len2 < 1e-18 ? 0 : simd_dot(p - a, ab) / len2
        t = max(0, min(1, t))
        let q = a + ab * t
        return (simd_length(p - q), q, t)
    }

    /// Axial coordinate where the line through `uv`, parallel to the plate axis, crosses triangle `t`.
    static func axialHit(uv: SIMD2<Double>, t: MeshContactAnalyzer.Tri, frame: PlateFrame) -> Double? {
        let a = frame.project2D(t.a), b = frame.project2D(t.b), cc = frame.project2D(t.c)
        let d = (b.y - cc.y) * (a.x - cc.x) + (cc.x - b.x) * (a.y - cc.y)
        if abs(d) < 1e-12 { return nil }
        let l1 = ((b.y - cc.y) * (uv.x - cc.x) + (cc.x - b.x) * (uv.y - cc.y)) / d
        let l2 = ((cc.y - a.y) * (uv.x - cc.x) + (a.x - cc.x) * (uv.y - cc.y)) / d
        let l3 = 1 - l1 - l2
        if l1 < -1e-9 || l2 < -1e-9 || l3 < -1e-9 { return nil }
        return l1 * frame.w(t.a) + l2 * frame.w(t.b) + l3 * frame.w(t.c)
    }

    /// Seating surface on `side` of the plate around a bolt: axial hits of lines parallel to the axis
    /// in the annulus between the hole and the head radius. Uses the quartile closest to the plate so a
    /// minority of raised ribs/ears above the seat are still treated as obstructions.
    static func seatingSurfaceW(
        center2D: SIMD2<Double>,
        innerRadius: Double,
        outerRadius: Double,
        side: Int,
        plateFaceW: Double,
        tris: [MeshContactAnalyzer.Tri],
        frame: PlateFrame
    ) -> Double? {
        var hits: [Double] = []
        let radii = [innerRadius, (innerRadius + outerRadius) * 0.5, outerRadius]
        for r in radii where r > 0 {
            for k in 0..<12 {
                let ang = Double(k) * .pi / 6 + 0.13
                let uv = SIMD2(center2D.x + r * cos(ang), center2D.y + r * sin(ang))
                var bestW: Double? = nil
                for t in tris {
                    guard let w = axialHit(uv: uv, t: t, frame: frame) else { continue }
                    if side < 0 ? (w > plateFaceW + 0.05) : (w < plateFaceW - 0.05) { continue }
                    if let b = bestW {
                        if side < 0 ? (w < b) : (w > b) { bestW = w }
                    } else {
                        bestW = w
                    }
                }
                if let bestW { hits.append(bestW) }
            }
        }
        guard !hits.isEmpty else { return nil }
        // Sort from farthest-outward to closest-to-plate; pick lower quartile closest to plate.
        hits.sort { side < 0 ? $0 > $1 : $0 < $1 }
        return hits[min(hits.count - 1, (hits.count * 3) / 4)]
    }
}
import Foundation
import simd

extension CADFitTestRunner {

    struct ClearanceBolt {
        var index: Int
        var label: String
        var center2D: SIMD2<Double>
        var plateHoleRadius: Double
        var spec: FastenerSpec
        var tapped: Bool
    }

    static func fmt(_ v: Double) -> String { String(format: "%.2f", v) }

    /// Nearest plate hole to a part hole, within 2.5 mm.
    static func nearestPlateHole(_ target: SIMD2<Double>, in holes: [PlateHole2D]) -> PlateHole2D? {
        guard let n = holes.min(by: { simd_length($0.center2D - target) < simd_length($1.center2D - target) }) else { return nil }
        return simd_length(n.center2D - target) <= 2.5 ? n : nil
    }

    /// Generic 3D opposing-mesh bolt & wrench clearance for one side's bolts.
    /// `ownSide` is the side of the plate the bolt's own part sits on (-1 = wMin side, +1 = wMax side).
    static func opposingMeshClearanceChecks(
        bolts: [ClearanceBolt],
        ownPartName: String,
        ownSide: Int,
        ownTris: [MeshContactAnalyzer.Tri],
        opposingPartName: String,
        opposingTris: [MeshContactAnalyzer.Tri],
        opposingBVH: MeshContactAnalyzer.BVH,
        plateName: String,
        frame: PlateFrame
    ) -> [FitTestAssertion] {
        var out: [FitTestAssertion] = []
        let oppSide = -ownSide
        let farFaceW = oppSide < 0 ? frame.wMin : frame.wMax
        let ownFaceW = ownSide < 0 ? frame.wMin : frame.wMax
        let idSide = ownSide < 0 ? "a" : "b"

        for bolt in bolts {
            let c = bolt.center2D
            let coord = "(\(fmt(c.x)), \(fmt(c.y)))"
            // ---- Shank / through-hole opening zone on the opposing side ----
            let r = bolt.plateHoleRadius + 0.1
            let w1 = farFaceW - Double(oppSide) * 0.05
            let w2 = farFaceW + Double(oppSide) * 2.0
            let shank = cylinderIntrusion(center2D: c, radius: r, wStart: min(w1, w2), wEnd: max(w1, w2), tris: opposingTris, bvh: opposingBVH, frame: frame)
            let shankID = "opposing_mesh_opening_\(idSide)_\(bolt.index)"
            // The +0.10 mm test band also touches the wall of an aligned hole in the opposing part
            // (penetration ~= 0.10). Only geometry that reaches inside the nominal opening counts.
            let shankClips = shank.hit && shank.penetrationMm > 0.13
            if shankClips {
                let p = shank.point ?? frame.point(u: c.x, v: c.y, w: farFaceW)
                out.append(FitTestAssertion(
                    id: shankID, datum: "Datum C",
                    title: "Opposing-Mesh Hole Opening (\(bolt.label) · \(bolt.spec.name))",
                    status: .fail,
                    measured: "\(opposingPartName) intrudes \(fmt(shank.penetrationMm)) mm into the opening (test ⌀\(fmt(r * 2)) mm) near (\(fmt(p.x)), \(fmt(p.y)), \(fmt(p.z)))",
                    limit: "no \(opposingPartName) triangles inside the hole opening + 0.10 mm, 2.0 mm past the far face",
                    detail: "\(bolt.label) at \(coord): solid geometry of \(opposingPartName) (ear, rib, boss, or housing) clips the far-side opening of this hole in \(plateName), so the hole is partly blocked even if hole centers are far apart.",
                    remediation: "Move or re-clock so no part of \(opposingPartName) overlaps the \(bolt.spec.name) hole at \(coord), enlarge the clearance around it, or change the joint (stepped/CNC plate, spacer, or different fastener side). If the geometry makes this impossible on a flat plate, explain the physical trade-off to the user instead of leaving the hole clipped."
                ))
            } else {
                out.append(FitTestAssertion(
                    id: shankID, datum: "Datum C",
                    title: "Opposing-Mesh Hole Opening (\(bolt.label) · \(bolt.spec.name))",
                    status: .pass,
                    measured: "clear (test ⌀\(fmt(r * 2)) mm, 2.0 mm past far face)",
                    limit: "no \(opposingPartName) triangles inside the hole opening",
                    detail: "\(bolt.label) at \(coord): the far-side opening is not clipped by \(opposingPartName).",
                    remediation: nil
                ))
            }

            // ---- Head / nut / wrench approach zone ----
            let headR = bolt.spec.headClearanceDiameter * 0.5
            let reach = bolt.spec.headHeightMm + 4.0
            let checkSide: Int
            let seatTris: [MeshContactAnalyzer.Tri]
            let obstacleTris: [MeshContactAnalyzer.Tri]
            let obstacleBVH: MeshContactAnalyzer.BVH?
            let obstacleName: String
            let zoneName: String
            if bolt.tapped {
                // Tapped from its own side: the socket/wrench comes in from the own part's side.
                checkSide = ownSide
                seatTris = ownTris
                obstacleTris = ownTris + opposingTris
                obstacleBVH = nil
                obstacleName = "surrounding geometry"
                zoneName = "insertion-side socket/wrench approach"
            } else {
                // Through-bolt: the nut (or head) needs access on the opposing side.
                checkSide = oppSide
                seatTris = opposingTris
                obstacleTris = opposingTris
                obstacleBVH = opposingBVH
                obstacleName = opposingPartName
                zoneName = "opposing-side nut/head approach"
            }
            let faceW = checkSide < 0 ? frame.wMin : frame.wMax
            _ = ownFaceW
            let seat = seatingSurfaceW(center2D: c, innerRadius: bolt.plateHoleRadius + 0.3, outerRadius: max(bolt.plateHoleRadius + 0.6, headR * 0.9), side: checkSide, plateFaceW: faceW, tris: seatTris, frame: frame) ?? faceW
            let z1 = seat + Double(checkSide) * 0.6
            let z2 = seat + Double(checkSide) * reach
            let wrench = cylinderIntrusion(center2D: c, radius: headR, wStart: min(z1, z2), wEnd: max(z1, z2), tris: obstacleTris, bvh: obstacleBVH, frame: frame)
            let wid = "wrench_approach_\(idSide)_\(bolt.index)"
            if wrench.hit {
                let p = wrench.point ?? frame.point(u: c.x, v: c.y, w: seat)
                out.append(FitTestAssertion(
                    id: wid, datum: "Datum C",
                    title: "Head/Nut/Wrench Approach (\(bolt.label) · \(bolt.spec.name))",
                    status: .fail,
                    measured: "\(obstacleName) intrudes \(fmt(wrench.penetrationMm)) mm into the ⌀\(fmt(headR * 2)) mm approach zone near (\(fmt(p.x)), \(fmt(p.y)), \(fmt(p.z)))",
                    limit: "clear ⌀\(fmt(headR * 2)) mm × \(fmt(reach)) mm \(zoneName)",
                    detail: "\(bolt.label) at \(coord): the \(zoneName) is blocked, so the \(bolt.spec.name) head, nut, or socket cannot seat or be turned.",
                    remediation: "Clear a ⌀\(fmt(headR * 2)) mm approach around \(bolt.label) at \(coord) on its \(bolt.tapped ? "insertion" : "nut") side, or change clocking/fastener strategy."
                ))
            } else {
                out.append(FitTestAssertion(
                    id: wid, datum: "Datum C",
                    title: "Head/Nut/Wrench Approach (\(bolt.label) · \(bolt.spec.name))",
                    status: .pass,
                    measured: "clear ⌀\(fmt(headR * 2)) mm × \(fmt(reach)) mm",
                    limit: "unobstructed \(zoneName)",
                    detail: "\(bolt.label) at \(coord): \(zoneName) is clear (\(bolt.tapped ? "tapped, inserted from \(ownPartName) side" : "through-bolt" )).",
                    remediation: nil
                ))
            }
        }
        return out
    }

    // MARK: - Manufacturing process gate

    struct FaceOpening {
        var center2D: SIMD2<Double>
        var diameterMm: Double
    }

    /// Circular holes/bores that open on the slice plane at axial coordinate `w`.
    static func faceOpenings(tris: [MeshContactAnalyzer.Tri], w: Double, frame: PlateFrame) -> [FaceOpening] {
        let loops = MeshFeatureAnalyzer.sliceLoops(tris: tris, axis: frame.axis, depth: w, origin: .zero, u: frame.u, v: frame.v).filter { $0.closed }
        let classified = MeshFeatureAnalyzer.classify(loops: loops)
        return classified.filter { $0.0 == .hole || $0.0 == .bore }.map { FaceOpening(center2D: $0.1.center, diameterMm: $0.1.radius * 2) }
    }

    static func manufacturingGate(
        process: ManufacturingProcess,
        requested: ManufacturingProcess,
        plateTris: [MeshContactAnalyzer.Tri],
        plateName: String,
        frame: PlateFrame
    ) -> FitTestAssertion? {
        guard process != .auto || requested != .auto else {
            return FitTestAssertion(
                id: "manufacturing_process_gate", datum: "Manufacturing",
                title: "Manufacturing Process Gate", status: .pass,
                measured: "process: auto (no wire-EDM / DXF / 2D-cut request detected)",
                limit: "through-cuts required only for wire-EDM",
                detail: "No manufacturing process was specified and none was inferred; blind holes are not rejected.",
                remediation: nil)
        }
        let inset = min(0.2, frame.thickness * 0.1)
        let bottom = faceOpenings(tris: plateTris, w: frame.wMin + inset, frame: frame)
        let top = faceOpenings(tris: plateTris, w: frame.wMax - inset, frame: frame)
        if process != .wireEDM {
            return FitTestAssertion(
                id: "manufacturing_process_gate", datum: "Manufacturing",
                title: "Manufacturing Process Gate (\(process.rawValue))", status: .pass,
                measured: "\(bottom.count) openings on -face, \(top.count) on +face",
                limit: "blind holes / counterbores allowed for \(process.rawValue)",
                detail: "\(process.rawValue) can produce blind holes and counterbores, so through-cut enforcement is not applied to \(plateName).",
                remediation: nil)
        }
        var problems: [String] = []
        func match(_ o: FaceOpening, _ list: [FaceOpening]) -> FaceOpening? {
            list.filter { simd_length($0.center2D - o.center2D) <= 0.15 }.min { simd_length($0.center2D - o.center2D) < simd_length($1.center2D - o.center2D) }
        }
        for o in bottom {
            let c = "(\(fmt(o.center2D.x)), \(fmt(o.center2D.y)))"
            if let m = match(o, top) {
                if abs(m.diameterMm - o.diameterMm) > 0.3 {
                    problems.append("stepped/counterbored opening at \(c): ⌀\(fmt(o.diameterMm)) mm on the -face vs ⌀\(fmt(m.diameterMm)) mm on the +face")
                }
            } else {
                problems.append("blind opening ⌀\(fmt(o.diameterMm)) mm at \(c) opens on the -face only")
            }
        }
        for o in top where match(o, bottom) == nil {
            problems.append("blind opening ⌀\(fmt(o.diameterMm)) mm at (\(fmt(o.center2D.x)), \(fmt(o.center2D.y))) opens on the +face only")
        }
        // Also confirm the middle of the plate is open at every opening (catches a mid-plate web).
        if problems.isEmpty {
            let mid = faceOpenings(tris: plateTris, w: frame.wMid, frame: frame)
            for o in bottom where match(o, mid) == nil {
                problems.append("opening ⌀\(fmt(o.diameterMm)) mm at (\(fmt(o.center2D.x)), \(fmt(o.center2D.y))) is closed inside the plate")
            }
        }
        let ok = problems.isEmpty
        return FitTestAssertion(
            id: "manufacturing_process_gate", datum: "Manufacturing",
            title: "Manufacturing Process Gate (wire-EDM through-cuts)",
            status: ok ? .pass : .fail,
            measured: ok ? "\(bottom.count) openings on -face and \(top.count) on +face, all straight through" : "\(problems.count) non-through feature(s)",
            limit: "every hole/bore opens on BOTH plate faces at the same (X, Y) within 0.15 mm",
            detail: ok ? "Every bolt hole and bore in \(plateName) is a straight-through cut, suitable for wire-EDM." : "\(plateName): " + problems.joined(separator: "; ") + ".",
            remediation: ok ? nil : "Wire-EDM requires 100% straight-through cuts; blind holes require CNC milling or 3D printing. Cut every hole and the center bore straight through \(plateName) (from below the bottom face to above the top face), or confirm with the user that the part will be CNC milled."
        )
    }
}
