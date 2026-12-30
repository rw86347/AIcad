import Foundation
import simd

// MARK: - 2D Drawing Data Model

struct Drawing2DPoint: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    func distance(to other: Drawing2DPoint) -> Double {
        hypot(x - other.x, y - other.y)
    }
}

struct Drawing2DCircle: Codable, Equatable, Sendable {
    var center: Drawing2DPoint
    var diameterMm: Double

    var radiusMm: Double { diameterMm * 0.5 }
}

struct Drawing2DHole: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var center: Drawing2DPoint
    var diameterMm: Double
    var label: String
    /// "bore", "hole", or "cutout"
    var kind: String
    /// Non-nil for non-circular inner cutouts (slots, keyways, pockets).
    var polygon: [Drawing2DPoint]?

    var radiusMm: Double { diameterMm * 0.5 }
    var isCircular: Bool { polygon == nil || (polygon?.isEmpty ?? true) }
}

struct Drawing2DBoltCircle: Codable, Equatable, Sendable {
    var center: Drawing2DPoint
    var pcdMm: Double
    var holeDiameterMm: Double
    var holeCount: Int
    var label: String
}

struct Drawing2DBounds: Codable, Equatable, Sendable {
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double

    var width: Double { max(0, maxX - minX) }
    var height: Double { max(0, maxY - minY) }
    var center: Drawing2DPoint { Drawing2DPoint((minX + maxX) * 0.5, (minY + maxY) * 0.5) }
}

struct Drawing2DDocument: Codable, Equatable, Sendable {
    var title: String
    var sourceTabName: String
    var units: String = "mm"
    var thicknessMm: Double
    /// Closed outer contour polygon in mm (ordered vertices, not repeating the first point).
    var outerContour: [Drawing2DPoint]
    /// Non-nil when the outer profile is a true circle (emits CIRCLE on CUT_OUTER).
    var outerCircle: Drawing2DCircle?
    /// Inner through-cuts (center bore, mounting bolt holes, non-circular cutouts).
    var holes: [Drawing2DHole]
    /// Auto-detected concentric bolt circles for PCD callouts.
    var boltCircles: [Drawing2DBoltCircle]
    var notes: [String]
    var bounds: Drawing2DBounds
    var dxfPath: String?

    var summaryLine: String {
        let boreCount = holes.filter { $0.kind == "bore" }.count
        let boltCount = holes.filter { $0.kind == "hole" }.count
        let cutoutCount = holes.filter { $0.kind == "cutout" }.count
        var parts: [String] = []
        parts.append(String(format: "%.2f × %.2f × %.3f mm", bounds.width, bounds.height, thicknessMm))
        if boreCount > 0 { parts.append("\(boreCount) bore\(boreCount == 1 ? "" : "s")") }
        if boltCount > 0 { parts.append("\(boltCount) hole\(boltCount == 1 ? "" : "s")") }
        if cutoutCount > 0 { parts.append("\(cutoutCount) cutout\(cutoutCount == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Generic 3D Plate Mesh -> 2D Profile Extractor

enum Drawing2DExtractor {

    /// Extracts a clean 2D wire-EDM cut profile from any 3D plate STL mesh by slicing at its mid-plane.
    static func extract(from mesh: STLMesh, title: String, sourceTabName: String) -> Drawing2DDocument {
        let tris = MeshContactAnalyzer.triangles(of: mesh)
        let b = mesh.bounds
        let sx = Double(b.sizeX)
        let sy = Double(b.sizeY)
        let sz = Double(b.sizeZ)

        let axis: SIMD3<Double>
        let u: SIMD3<Double>
        let v: SIMD3<Double>
        let wMin: Double
        let wMax: Double
        let origin = SIMD3<Double>(0, 0, 0)

        if sz <= sx && sz <= sy {
            axis = SIMD3(0, 0, 1)
            u = SIMD3(1, 0, 0)
            v = SIMD3(0, 1, 0)
            wMin = Double(b.minZ)
            wMax = Double(b.maxZ)
        } else if sy <= sx && sy <= sz {
            axis = SIMD3(0, 1, 0)
            u = SIMD3(1, 0, 0)
            v = SIMD3(0, 0, 1)
            wMin = Double(b.minY)
            wMax = Double(b.maxY)
        } else {
            axis = SIMD3(1, 0, 0)
            u = SIMD3(0, 1, 0)
            v = SIMD3(0, 0, 1)
            wMin = Double(b.minX)
            wMax = Double(b.maxX)
        }

        let thickness = max(0.0, wMax - wMin)
        let wMid = (wMin + wMax) * 0.5

        var loops = MeshFeatureAnalyzer.sliceLoops(tris: tris, axis: axis, depth: wMid, origin: origin, u: u, v: v)
            .filter { $0.closed && abs($0.area) > 0.25 }
        if loops.isEmpty && thickness > 0.05 {
            loops = MeshFeatureAnalyzer.sliceLoops(tris: tris, axis: axis, depth: wMin + thickness * 0.37, origin: origin, u: u, v: v)
                .filter { $0.closed && abs($0.area) > 0.25 }
        }

        let sorted = loops.sorted { abs($0.area) > abs($1.area) }

        var outerContour: [Drawing2DPoint] = []
        var outerCircle: Drawing2DCircle? = nil
        var rawHoles: [(center: Drawing2DPoint, diameter: Double, isCircular: Bool, polygon: [Drawing2DPoint]?, area: Double)] = []

        if let outer = sorted.first {
            if let fit = outer.fit, fit.rms < 0.08, fit.radius > 2.0,
               abs(abs(outer.area) - .pi * fit.radius * fit.radius) / max(1.0, abs(outer.area)) < 0.03 {
                outerCircle = Drawing2DCircle(
                    center: Drawing2DPoint(round4(fit.center.x), round4(fit.center.y)),
                    diameterMm: round4(fit.radius * 2.0)
                )
                outerContour = sampleCircle(center: outerCircle!.center, radius: fit.radius, segments: 96)
            } else {
                let simplified = simplifyClosedPolygon(outer.points.map { Drawing2DPoint($0.x, $0.y) }, tolerance: 0.01)
                outerContour = simplified.map { Drawing2DPoint(round4($0.x), round4($0.y)) }
            }

            for loop in sorted.dropFirst() {
                guard MeshFeatureAnalyzer.pointInPolygon(loop.centroid, outer.points) else { continue }
                if let fit = loop.fit, fit.rms < 0.12, fit.radius > 0.3,
                   abs(abs(loop.area) - .pi * fit.radius * fit.radius) / max(0.5, abs(loop.area)) < 0.08 {
                    rawHoles.append((
                        center: Drawing2DPoint(round4(fit.center.x), round4(fit.center.y)),
                        diameter: round4(fit.radius * 2.0),
                        isCircular: true,
                        polygon: nil,
                        area: abs(loop.area)
                    ))
                } else {
                    let poly = simplifyClosedPolygon(loop.points.map { Drawing2DPoint($0.x, $0.y) }, tolerance: 0.01)
                        .map { Drawing2DPoint(round4($0.x), round4($0.y)) }
                    let equivD = sqrt(abs(loop.area) * 4.0 / .pi)
                    rawHoles.append((
                        center: Drawing2DPoint(round4(loop.centroid.x), round4(loop.centroid.y)),
                        diameter: round4(equivD),
                        isCircular: false,
                        polygon: poly,
                        area: abs(loop.area)
                    ))
                }
            }
        } else {
            let minX = round4(Double(b.minX)), maxX = round4(Double(b.maxX))
            let minY = round4(Double(b.minY)), maxY = round4(Double(b.maxY))
            outerContour = [
                Drawing2DPoint(minX, minY),
                Drawing2DPoint(maxX, minY),
                Drawing2DPoint(maxX, maxY),
                Drawing2DPoint(minX, maxY)
            ]
        }

        let bounds = computeBounds(outerContour: outerContour, outerCircle: outerCircle)
        let partCenter = bounds.center

        let circularDiams = rawHoles.filter { $0.isCircular }.map(\.diameter).sorted()
        let medianDiam = circularDiams.isEmpty ? 0.0 : circularDiams[circularDiams.count / 2]

        let ordered = rawHoles.sorted { a, b in
            let aBore = a.isCircular && isBore(diameter: a.diameter, center: a.center, partCenter: partCenter, medianDiam: medianDiam)
            let bBore = b.isCircular && isBore(diameter: b.diameter, center: b.center, partCenter: partCenter, medianDiam: medianDiam)
            if aBore != bBore { return aBore }
            if abs(a.diameter - b.diameter) > 0.2 { return a.diameter > b.diameter }
            let angA = atan2(a.center.y - partCenter.y, a.center.x - partCenter.x)
            let angB = atan2(b.center.y - partCenter.y, b.center.x - partCenter.x)
            return angA < angB
        }

        var holes: [Drawing2DHole] = []
        var holeIdx = 1
        for item in ordered {
            let kind: String
            let label: String
            if !item.isCircular {
                kind = "cutout"
                label = "C\(holeIdx)"
            } else if isBore(diameter: item.diameter, center: item.center, partCenter: partCenter, medianDiam: medianDiam) {
                kind = "bore"
                label = String(format: "BORE Ø%.2f", item.diameter)
            } else {
                kind = "hole"
                label = "H\(holeIdx) " + String(format: "Ø%.2f", item.diameter)
            }
            holes.append(Drawing2DHole(
                id: holeIdx,
                center: item.center,
                diameterMm: item.diameter,
                label: label,
                kind: kind,
                polygon: item.polygon
            ))
            holeIdx += 1
        }

        let boltCircles = detectBoltCircles(holes: holes, partCenter: partCenter)

        var notes: [String] = [
            "WIRE-EDM 2D CUT PROFILE · ALL DIMENSIONS IN MILLIMETERS (MM)",
            String(format: "PLATE THICKNESS: %.3f MM · SCALE 1:1", thickness),
            "CUT LAYERS: CUT_OUTER (OUTER PROFILE) + CUT_INNER (THROUGH-HOLES & BORE)",
            "NON-CUT LAYERS: CENTERLINES + DIMENSIONS (HIDE IN CAM BEFORE CUTTING)"
        ]
        for bc in boltCircles {
            notes.append("BOLT PATTERN: \(bc.holeCount) × " + String(format: "Ø%.2f MM ON PCD %.2f MM", bc.holeDiameterMm, bc.pcdMm))
        }

        return Drawing2DDocument(
            title: title,
            sourceTabName: sourceTabName,
            units: "mm",
            thicknessMm: round4(thickness),
            outerContour: outerContour,
            outerCircle: outerCircle,
            holes: holes,
            boltCircles: boltCircles,
            notes: notes,
            bounds: bounds,
            dxfPath: nil
        )
    }

    /// Builds a 2D drawing directly from an AI-supplied JSON spec dictionary.
    static func fromJSONSpec(_ spec: [String: Any], defaultTitle: String = "2D Drawing") -> Drawing2DDocument {
        let title = (spec["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let docTitle = (title?.isEmpty == false) ? title! : defaultTitle
        let thickness = num(spec["thickness_mm"] ?? spec["thickness"]) ?? 6.35

        var outerContour: [Drawing2DPoint] = []
        var outerCircle: Drawing2DCircle? = nil

        if let outerD = num(spec["outer_diameter_mm"] ?? spec["outer_diameter"]), outerD > 0 {
            let cx = num(spec["center_x"]) ?? 0
            let cy = num(spec["center_y"]) ?? 0
            outerCircle = Drawing2DCircle(center: Drawing2DPoint(cx, cy), diameterMm: outerD)
            outerContour = sampleCircle(center: Drawing2DPoint(cx, cy), radius: outerD * 0.5, segments: 96)
        } else if let pts = spec["outer_polygon"] as? [[Any]] {
            outerContour = pts.compactMap { arr in
                guard arr.count >= 2, let x = num(arr[0]), let y = num(arr[1]) else { return nil }
                return Drawing2DPoint(x, y)
            }
        } else {
            let w = num(spec["width_mm"] ?? spec["width"]) ?? 85.0
            let h = num(spec["height_mm"] ?? spec["height"]) ?? w
            let hw = w * 0.5, hh = h * 0.5
            outerContour = [
                Drawing2DPoint(-hw, -hh),
                Drawing2DPoint(hw, -hh),
                Drawing2DPoint(hw, hh),
                Drawing2DPoint(-hw, hh)
            ]
        }

        var holes: [Drawing2DHole] = []
        var idx = 1
        if let boreD = num(spec["center_bore_mm"] ?? spec["center_bore"]), boreD > 0 {
            holes.append(Drawing2DHole(
                id: idx,
                center: Drawing2DPoint(0, 0),
                diameterMm: boreD,
                label: String(format: "BORE Ø%.2f", boreD),
                kind: "bore",
                polygon: nil
            ))
            idx += 1
        }
        if let rawHoles = spec["holes"] as? [[String: Any]] {
            for h in rawHoles {
                guard let x = num(h["x"]), let y = num(h["y"]),
                      let d = num(h["diameter_mm"] ?? h["diameter"] ?? h["d"]), d > 0 else { continue }
                let kind = (h["kind"] as? String) ?? "hole"
                let label = (h["label"] as? String) ?? "H\(idx) " + String(format: "Ø%.2f", d)
                holes.append(Drawing2DHole(
                    id: idx,
                    center: Drawing2DPoint(x, y),
                    diameterMm: d,
                    label: label,
                    kind: kind,
                    polygon: nil
                ))
                idx += 1
            }
        }

        let bounds = computeBounds(outerContour: outerContour, outerCircle: outerCircle)
        let boltCircles = detectBoltCircles(holes: holes, partCenter: bounds.center)
        let notes = [
            "WIRE-EDM 2D CUT PROFILE · ALL DIMENSIONS IN MILLIMETERS (MM)",
            String(format: "PLATE THICKNESS: %.3f MM · SCALE 1:1", thickness),
            "CUT LAYERS: CUT_OUTER + CUT_INNER · NON-CUT LAYERS: CENTERLINES + DIMENSIONS"
        ]

        return Drawing2DDocument(
            title: docTitle,
            sourceTabName: (spec["source_tab"] as? String) ?? docTitle,
            units: "mm",
            thicknessMm: thickness,
            outerContour: outerContour,
            outerCircle: outerCircle,
            holes: holes,
            boltCircles: boltCircles,
            notes: notes,
            bounds: bounds,
            dxfPath: nil
        )
    }

    // MARK: - Geometry Helpers

    private static func isBore(diameter: Double, center: Drawing2DPoint, partCenter: Drawing2DPoint, medianDiam: Double) -> Bool {
        let distFromCenter = center.distance(to: partCenter)
        if distFromCenter < 3.0 && diameter >= 12.0 { return true }
        if medianDiam > 0 && diameter >= max(14.0, medianDiam * 2.5) && distFromCenter < 8.0 { return true }
        return false
    }

    private static func detectBoltCircles(holes: [Drawing2DHole], partCenter: Drawing2DPoint) -> [Drawing2DBoltCircle] {
        let circularHoles = holes.filter { $0.kind == "hole" && $0.isCircular }
        guard circularHoles.count >= 3 else { return [] }

        var groups: [[Drawing2DHole]] = []
        for h in circularHoles {
            let r = h.center.distance(to: partCenter)
            guard r > 2.0 else { continue }
            if let idx = groups.firstIndex(where: { group in
                let ref = group[0]
                let refR = ref.center.distance(to: partCenter)
                return abs(ref.diameterMm - h.diameterMm) <= 0.25 && abs(refR - r) <= 0.45
            }) {
                groups[idx].append(h)
            } else {
                groups.append([h])
            }
        }

        var result: [Drawing2DBoltCircle] = []
        for g in groups where g.count >= 3 {
            let avgR = g.map { $0.center.distance(to: partCenter) }.reduce(0, +) / Double(g.count)
            let avgD = g.map(\.diameterMm).reduce(0, +) / Double(g.count)
            let pcd = round4(avgR * 2.0)
            result.append(Drawing2DBoltCircle(
                center: partCenter,
                pcdMm: pcd,
                holeDiameterMm: round4(avgD),
                holeCount: g.count,
                label: "\(g.count)× " + String(format: "Ø%.2f · PCD %.2f", avgD, pcd)
            ))
        }
        return result.sorted { $0.holeDiameterMm > $1.holeDiameterMm }
    }

    /// Removes redundant collinear points from a closed polygon while preserving corners accurately.
    static func simplifyClosedPolygon(_ pts: [Drawing2DPoint], tolerance: Double = 0.01) -> [Drawing2DPoint] {
        guard pts.count > 3 else { return pts }
        var clean: [Drawing2DPoint] = []
        for p in pts {
            if let last = clean.last, last.distance(to: p) < 1e-4 { continue }
            clean.append(p)
        }
        if clean.count > 1, clean.first!.distance(to: clean.last!) < 1e-4 {
            clean.removeLast()
        }
        guard clean.count > 3 else { return clean }

        var current = clean
        var changed = true
        while changed && current.count > 3 {
            changed = false
            var next: [Drawing2DPoint] = []
            let n = current.count
            for i in 0..<n {
                let prev = current[(i - 1 + n) % n]
                let curr = current[i]
                let nxt = current[(i + 1) % n]
                if perpDistance(curr, lineStart: prev, lineEnd: nxt) > tolerance {
                    next.append(curr)
                } else {
                    changed = true
                }
            }
            if next.count >= 3 {
                current = next
            } else {
                break
            }
        }
        return current
    }

    private static func perpDistance(_ p: Drawing2DPoint, lineStart a: Drawing2DPoint, lineEnd b: Drawing2DPoint) -> Double {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 1e-9 else { return p.distance(to: a) }
        return abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / len
    }

    private static func sampleCircle(center: Drawing2DPoint, radius: Double, segments: Int) -> [Drawing2DPoint] {
        (0..<segments).map { i in
            let theta = Double(i) * 2.0 * .pi / Double(segments)
            return Drawing2DPoint(round4(center.x + radius * cos(theta)), round4(center.y + radius * sin(theta)))
        }
    }

    private static func computeBounds(outerContour: [Drawing2DPoint], outerCircle: Drawing2DCircle?) -> Drawing2DBounds {
        if let c = outerCircle {
            return Drawing2DBounds(
                minX: c.center.x - c.radiusMm,
                maxX: c.center.x + c.radiusMm,
                minY: c.center.y - c.radiusMm,
                maxY: c.center.y + c.radiusMm
            )
        }
        guard let first = outerContour.first else {
            return Drawing2DBounds(minX: -50, maxX: 50, minY: -50, maxY: 50)
        }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in outerContour {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return Drawing2DBounds(minX: minX, maxX: maxX, minY: minY, maxY: maxY)
    }

    private static func round4(_ v: Double) -> Double {
        let r = (v * 10000.0).rounded() / 10000.0
        return abs(r) < 1e-9 ? 0.0 : r
    }

    private static func num(_ v: Any?) -> Double? {
        if let d = v as? Double, d.isFinite { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String, let d = Double(s), d.isFinite { return d }
        return nil
    }
}

// MARK: - Wire-EDM AutoCAD R2000 (AC1015) DXF Writer & Validator

struct DXFValidationSummary: Codable, Equatable, Sendable {
    var isValid: Bool
    var acadVersion: String
    var insUnits: Int
    var measurement: Int
    var layers: [String]
    var outerEntityCount: Int
    var innerCircleCount: Int
    var innerPolylineCount: Int
    var centerlineCount: Int
    var annotationCount: Int
    var byteCount: Int
    var errors: [String]

    var totalCutEntities: Int { outerEntityCount + innerCircleCount + innerPolylineCount }
}

enum WireEDMDXFWriter {

    private static func fmt(_ value: Double) -> String {
        guard value.isFinite else { return "0.000000" }
        let cleaned = abs(value) < 1e-9 ? 0.0 : value
        return String(format: "%.6f", cleaned)
    }

    /// Writes a standards-compliant AutoCAD R2000 (AC1015) ASCII .dxf in millimeters ($INSUNITS = 4).
    /// Cut geometry is placed on CUT_OUTER and CUT_INNER (closed LWPOLYLINE and CIRCLE).
    /// Non-cut annotations and centerlines are placed on CENTERLINES and DIMENSIONS.
    static func write(_ doc: Drawing2DDocument) -> String {
        var lines: [String] = []
        lines.reserveCapacity(1024)

        func pair(_ code: Int, _ value: String) {
            lines.append(String(code))
            lines.append(value)
        }
        func pair(_ code: Int, _ value: Int) {
            lines.append(String(code))
            lines.append(String(value))
        }
        func pair(_ code: Int, _ value: Double) {
            lines.append(String(code))
            lines.append(fmt(value))
        }

        var nextHandle: UInt32 = 0x100
        func allocHandle() -> String {
            let h = String(nextHandle, radix: 16, uppercase: true)
            nextHandle += 1
            return h
        }

        let b = doc.bounds
        let pad = max(12.0, max(b.width, b.height) * 0.25)

        // 1. HEADER SECTION
        pair(0, "SECTION")
        pair(2, "HEADER")
        pair(9, "$ACADVER")
        pair(1, "AC1015")
        pair(9, "$DWGCODEPAGE")
        pair(3, "ANSI_1252")
        pair(9, "$INSUNITS")
        pair(70, 4) // 4 = Millimeters
        pair(9, "$MEASUREMENT")
        pair(70, 1) // 1 = Metric
        pair(9, "$EXTMIN")
        pair(10, b.minX - pad)
        pair(20, b.minY - pad)
        pair(30, 0.0)
        pair(9, "$EXTMAX")
        pair(10, b.maxX + pad)
        pair(20, b.maxY + pad)
        pair(30, 0.0)
        pair(9, "$HANDSEED")
        pair(5, "FFFF")
        pair(0, "ENDSEC")

        // 2. TABLES SECTION
        pair(0, "SECTION")
        pair(2, "TABLES")

        pair(0, "TABLE")
        pair(2, "LTYPE")
        pair(5, allocHandle())
        pair(100, "AcDbSymbolTable")
        pair(70, 3)

        let ltypes: [(String, String, [Double])] = [
            ("CONTINUOUS", "Solid line", []),
            ("DASHED", "Dashed __ __ __", [6.0, -3.0]),
            ("CENTER", "Center ____ _ ____ _", [12.0, -3.0, 2.0, -3.0])
        ]
        for (name, desc, pattern) in ltypes {
            pair(0, "LTYPE")
            pair(5, allocHandle())
            pair(100, "AcDbSymbolTableRecord")
            pair(100, "AcDbLinetypeTableRecord")
            pair(2, name)
            pair(70, 0)
            pair(3, desc)
            pair(72, 65)
            pair(73, pattern.count)
            pair(40, pattern.reduce(0.0) { $0 + abs($1) })
            for seg in pattern {
                pair(49, seg)
                pair(74, 0)
            }
        }
        pair(0, "ENDTAB")

        let layers: [(String, Int, String)] = [
            ("0", 7, "CONTINUOUS"),
            ("CUT_OUTER", 3, "CONTINUOUS"),
            ("CUT_INNER", 3, "CONTINUOUS"),
            ("CENTERLINES", 1, "CENTER"),
            ("DIMENSIONS", 4, "CONTINUOUS")
        ]
        pair(0, "TABLE")
        pair(2, "LAYER")
        pair(5, allocHandle())
        pair(100, "AcDbSymbolTable")
        pair(70, layers.count)
        for (name, color, ltype) in layers {
            pair(0, "LAYER")
            pair(5, allocHandle())
            pair(100, "AcDbSymbolTableRecord")
            pair(100, "AcDbLayerTableRecord")
            pair(2, name)
            pair(70, 0)
            pair(62, color)
            pair(6, ltype)
        }
        pair(0, "ENDTAB")

        pair(0, "TABLE")
        pair(2, "STYLE")
        pair(5, allocHandle())
        pair(100, "AcDbSymbolTable")
        pair(70, 1)
        pair(0, "STYLE")
        pair(5, allocHandle())
        pair(100, "AcDbSymbolTableRecord")
        pair(100, "AcDbTextStyleTableRecord")
        pair(2, "STANDARD")
        pair(70, 0)
        pair(40, 0.0)
        pair(41, 1.0)
        pair(50, 0.0)
        pair(71, 0)
        pair(42, 2.5)
        pair(3, "txt")
        pair(4, "")
        pair(0, "ENDTAB")

        pair(0, "ENDSEC")

        // 3. BLOCKS SECTION
        pair(0, "SECTION")
        pair(2, "BLOCKS")
        for blockName in ["*Model_Space", "*Paper_Space"] {
            pair(0, "BLOCK")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, "0")
            pair(100, "AcDbBlockBegin")
            pair(2, blockName)
            pair(70, 0)
            pair(10, 0.0)
            pair(20, 0.0)
            pair(30, 0.0)
            pair(3, blockName)
            pair(1, "")
            pair(0, "ENDBLK")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, "0")
            pair(100, "AcDbBlockEnd")
        }
        pair(0, "ENDSEC")

        // 4. ENTITIES SECTION
        pair(0, "SECTION")
        pair(2, "ENTITIES")

        func emitCircle(layer: String, center: Drawing2DPoint, radius: Double, linetype: String? = nil) {
            pair(0, "CIRCLE")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, layer)
            if let lt = linetype { pair(6, lt) }
            pair(100, "AcDbCircle")
            pair(10, center.x)
            pair(20, center.y)
            pair(30, 0.0)
            pair(40, radius)
        }

        func emitClosedPolyline(layer: String, points: [Drawing2DPoint]) {
            guard points.count >= 3 else { return }
            pair(0, "LWPOLYLINE")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, layer)
            pair(100, "AcDbPolyline")
            pair(90, points.count)
            pair(70, 1)
            pair(43, 0.0)
            for p in points {
                pair(10, p.x)
                pair(20, p.y)
            }
        }

        func emitLine(layer: String, start: Drawing2DPoint, end: Drawing2DPoint, linetype: String? = nil) {
            pair(0, "LINE")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, layer)
            if let lt = linetype { pair(6, lt) }
            pair(100, "AcDbLine")
            pair(10, start.x)
            pair(20, start.y)
            pair(30, 0.0)
            pair(11, end.x)
            pair(21, end.y)
            pair(31, 0.0)
        }

        func emitText(layer: String, pos: Drawing2DPoint, height: Double, text: String) {
            let safe = text.replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            pair(0, "TEXT")
            pair(5, allocHandle())
            pair(100, "AcDbEntity")
            pair(8, layer)
            pair(100, "AcDbText")
            pair(10, pos.x)
            pair(20, pos.y)
            pair(30, 0.0)
            pair(40, height)
            pair(1, safe)
            pair(7, "STANDARD")
        }

        if let oc = doc.outerCircle {
            emitCircle(layer: "CUT_OUTER", center: oc.center, radius: oc.radiusMm)
        } else {
            emitClosedPolyline(layer: "CUT_OUTER", points: doc.outerContour)
        }

        for hole in doc.holes {
            if hole.isCircular {
                emitCircle(layer: "CUT_INNER", center: hole.center, radius: hole.radiusMm)
            } else if let poly = hole.polygon, poly.count >= 3 {
                emitClosedPolyline(layer: "CUT_INNER", points: poly)
            }
        }

        let c = b.center
        let ext = max(6.0, max(b.width, b.height) * 0.08)
        emitLine(layer: "CENTERLINES", start: Drawing2DPoint(b.minX - ext, c.y), end: Drawing2DPoint(b.maxX + ext, c.y), linetype: "CENTER")
        emitLine(layer: "CENTERLINES", start: Drawing2DPoint(c.x, b.minY - ext), end: Drawing2DPoint(c.x, b.maxY + ext), linetype: "CENTER")
        for hole in doc.holes {
            let cross = max(2.0, min(6.0, hole.radiusMm * 0.7))
            emitLine(layer: "CENTERLINES", start: Drawing2DPoint(hole.center.x - cross, hole.center.y), end: Drawing2DPoint(hole.center.x + cross, hole.center.y), linetype: "CENTER")
            emitLine(layer: "CENTERLINES", start: Drawing2DPoint(hole.center.x, hole.center.y - cross), end: Drawing2DPoint(hole.center.x, hole.center.y + cross), linetype: "CENTER")
        }
        for bc in doc.boltCircles {
            emitCircle(layer: "CENTERLINES", center: bc.center, radius: bc.pcdMm * 0.5, linetype: "CENTER")
        }

        let textH = max(2.2, min(4.5, max(b.width, b.height) * 0.03))
        var noteY = b.minY - ext - textH * 1.8
        let summaryHeader = String(format: "%@ | %.2f x %.2f x %.3f mm | UNITS: MM | WIRE-EDM 2D PROFILE",
                                   doc.title, b.width, b.height, doc.thicknessMm)
        emitText(layer: "DIMENSIONS", pos: Drawing2DPoint(b.minX, noteY), height: textH, text: summaryHeader)
        noteY -= textH * 1.6
        for bc in doc.boltCircles {
            let line = String(format: "PCD %.2f mm: ", bc.pcdMm) + "\(bc.holeCount) x " + String(format: "DIA %.2f mm", bc.holeDiameterMm)
            emitText(layer: "DIMENSIONS", pos: Drawing2DPoint(b.minX, noteY), height: textH * 0.85, text: line)
            noteY -= textH * 1.4
        }

        pair(0, "ENDSEC")
        pair(0, "EOF")

        return lines.joined(separator: "\n") + "\n"
    }

    /// Validates an AutoCAD R2000 DXF string for wire-EDM readiness.
    static func validate(_ dxf: String) -> DXFValidationSummary {
        let rawLines = dxf.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var errors: [String] = []
        var acadVersion = ""
        var insUnits = 0
        var measurement = 0
        var layers: Set<String> = []
        var outerCount = 0
        var innerCircles = 0
        var innerPolys = 0
        var centerlines = 0
        var annotations = 0
        var hasEOF = false

        var inEntities = false
        var currentEntity = ""
        var currentLayer = ""

        func flushEntity() {
            guard !currentEntity.isEmpty else { return }
            if currentLayer == "CUT_OUTER" { outerCount += 1 }
            else if currentLayer == "CUT_INNER" {
                if currentEntity == "CIRCLE" { innerCircles += 1 }
                else if currentEntity == "LWPOLYLINE" { innerPolys += 1 }
            } else if currentLayer == "CENTERLINES" { centerlines += 1 }
            else if currentLayer == "DIMENSIONS" { annotations += 1 }
            if !currentLayer.isEmpty { layers.insert(currentLayer) }
            currentEntity = ""
            currentLayer = ""
        }

        var i = 0
        while i + 1 < rawLines.count {
            let code = rawLines[i].trimmingCharacters(in: .whitespaces)
            let val = rawLines[i + 1].trimmingCharacters(in: .whitespaces)
            if val.lowercased() == "nan" || val.lowercased() == "inf" || val.lowercased() == "-inf" {
                errors.append("Corrupt numeric value \(val) at line \(i + 2)")
            }
            if code == "9" && val == "$ACADVER", i + 3 < rawLines.count {
                acadVersion = rawLines[i + 3].trimmingCharacters(in: .whitespaces)
            } else if code == "9" && val == "$INSUNITS", i + 3 < rawLines.count {
                insUnits = Int(rawLines[i + 3].trimmingCharacters(in: .whitespaces)) ?? 0
            } else if code == "9" && val == "$MEASUREMENT", i + 3 < rawLines.count {
                measurement = Int(rawLines[i + 3].trimmingCharacters(in: .whitespaces)) ?? 0
            } else if code == "0" && val == "SECTION", i + 3 < rawLines.count {
                let secName = rawLines[i + 3].trimmingCharacters(in: .whitespaces)
                inEntities = (secName == "ENTITIES")
            } else if code == "0" && val == "ENDSEC" {
                if inEntities { flushEntity() }
                inEntities = false
            } else if code == "0" && val == "EOF" {
                hasEOF = true
            } else if inEntities {
                if code == "0" {
                    flushEntity()
                    currentEntity = val
                } else if code == "8" {
                    currentLayer = val
                }
            }
            i += 2
        }

        if acadVersion != "AC1015" { errors.append("Expected $ACADVER AC1015, got \(acadVersion)") }
        if insUnits != 4 { errors.append("Expected $INSUNITS 4 (mm), got \(insUnits)") }
        if outerCount == 0 { errors.append("Missing CUT_OUTER entity") }
        if !hasEOF { errors.append("Missing EOF marker") }

        return DXFValidationSummary(
            isValid: errors.isEmpty,
            acadVersion: acadVersion,
            insUnits: insUnits,
            measurement: measurement,
            layers: layers.sorted(),
            outerEntityCount: outerCount,
            innerCircleCount: innerCircles,
            innerPolylineCount: innerPolys,
            centerlineCount: centerlines,
            annotationCount: annotations,
            byteCount: dxf.utf8.count,
            errors: errors
        )
    }
}
