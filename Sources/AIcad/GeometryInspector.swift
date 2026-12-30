import Foundation
import simd

// MARK: - Part Geometry Measurement (measure_part)

struct PartFaceAnalysis: Codable, Equatable, Sendable {
    var face: String                // "+X", "-X", "+Y", "-Y", "+Z", "-Z"
    var planeCoordinate: Double     // Exact min/max coordinate along this face's axis (mm)
    var sampleStation: Double       // Slice station just inside the face (mm)
    var outerSpanU: Double
    var outerSpanV: Double
    var outerDiameterApprox: Double
    var innerBoreDiameter: Double?
    var outerLoopCount: Int
    var holeLoopCount: Int
    var center: [Double]            // 3D OpenSCAD coordinates [x, y, z] of slice centroid
    var classification: String      // "open_bore", "protruding_shaft", "flat_flange", "solid_end", "empty"
}

struct PartSliceSummary: Codable, Equatable, Sendable {
    var station: Double
    var outerSpanU: Double
    var outerSpanV: Double
    var outerDiameter: Double
    var innerBoreDiameter: Double?
    var centroid: [Double]          // 3D OpenSCAD coordinates [x, y, z]
    var outerLoopCount: Int
    var holeLoopCount: Int
    var openChainCount: Int
    var materialArea: Double
}

struct PartGeometryMeasurement: Codable, Equatable, Sendable {
    var tabName: String?
    var triangleCount: Int
    var minBounds: [Double]
    var maxBounds: [Double]
    var extents: [Double]
    var primaryAxis: String         // "X", "Y", or "Z"
    var faces: [PartFaceAnalysis]
    var slices: [PartSliceSummary]
    var hints: [String]

    private static func f1(_ v: Double) -> String {
        String(format: "%.1f", abs(v) < 0.05 ? 0 : v)
    }

    private static func pt(_ p: [Double]) -> String {
        guard p.count == 3 else { return "[0, 0, 0]" }
        return "[\(f1(p[0])), \(f1(p[1])), \(f1(p[2]))]"
    }

    /// Compact, high-signal report fed directly back into AI's agent loop.
    var aiContextText: String {
        var lines: [String] = []
        let label = tabName.map { " (\($0))" } ?? ""
        lines.append("measure_part result\(label) — \(triangleCount) triangles (OpenSCAD mm):")
        lines.append("- Bounds: X [\(Self.f1(minBounds[0])) .. \(Self.f1(maxBounds[0]))] (\(Self.f1(extents[0])) mm), Y [\(Self.f1(minBounds[1])) .. \(Self.f1(maxBounds[1]))] (\(Self.f1(extents[1])) mm), Z [\(Self.f1(minBounds[2])) .. \(Self.f1(maxBounds[2]))] (\(Self.f1(extents[2])) mm)")
        if !hints.isEmpty {
            lines.append("- Key orientation & feature hints:")
            for h in hints { lines.append("  * \(h)") }
        }
        lines.append("- 6-Face Analysis:")
        for f in faces {
            var desc = "  * \(f.face) (plane=\(Self.f1(f.planeCoordinate)) mm): \(f.classification), outer span \(Self.f1(f.outerSpanU))x\(Self.f1(f.outerSpanV)) mm (Ø≈\(Self.f1(f.outerDiameterApprox)) mm)"
            if let bore = f.innerBoreDiameter {
                desc += ", inner bore Ø\(Self.f1(bore)) mm"
            }
            desc += ", loops=\(f.outerLoopCount) outer/\(f.holeLoopCount) holes, center=\(Self.pt(f.center))"
            lines.append(desc)
        }
        lines.append("- Cross-Section Slices along \(primaryAxis) axis (\(slices.count) stations):")
        for s in slices {
            var desc = "  * \(primaryAxis)=\(Self.f1(s.station)) mm: outer \(Self.f1(s.outerSpanU))x\(Self.f1(s.outerSpanV)) mm (Ø≈\(Self.f1(s.outerDiameter)) mm)"
            if let bore = s.innerBoreDiameter {
                desc += ", inner bore Ø\(Self.f1(bore)) mm"
            }
            desc += ", holes=\(s.holeLoopCount), area=\(Self.f1(s.materialArea)) mm², centroid=\(Self.pt(s.centroid))"
            lines.append(desc)
        }
        return lines.joined(separator: "\n")
    }
}

/// 256-slab 1D spatial index along a single CTAxis so repeated CTSectionSlicer calls
/// on 60K+ triangle STLs only intersect the thin band of triangles crossing each station.
private struct SlabBucketedAxisMesh {
    let axis: CTAxis
    let minStation: Double
    let maxStation: Double
    let slabCount: Int
    let buckets: [[CTTriangle]]

    init(mesh: CTSTLMesh, axis: CTAxis, slabCount: Int = 256) {
        self.axis = axis
        self.slabCount = max(1, slabCount)
        let range = axis.range(of: mesh)
        self.minStation = range.min
        self.maxStation = range.max
        let span = max(maxStation - minStation, 1e-6)
        var bins = Array(repeating: [CTTriangle](), count: self.slabCount)
        let scale = Double(self.slabCount) / span
        for t in mesh.triangles {
            let s0 = axis.station(of: t.a)
            let s1 = axis.station(of: t.b)
            let s2 = axis.station(of: t.c)
            let lo = min(s0, min(s1, s2))
            let hi = max(s0, max(s1, s2))
            let i0 = max(0, min(self.slabCount - 1, Int(((lo - minStation) * scale).rounded(.down))))
            let i1 = max(0, min(self.slabCount - 1, Int(((hi - minStation) * scale).rounded(.down))))
            for i in i0...i1 {
                bins[i].append(t)
            }
        }
        self.buckets = bins
    }

    func slice(at station: Double) -> CTSection {
        let span = max(maxStation - minStation, 1e-6)
        let idx = max(0, min(slabCount - 1, Int(((station - minStation) / span * Double(slabCount)).rounded(.down))))
        let sub = CTSTLMesh(triangles: buckets[idx])
        return CTSectionSlicer(mesh: sub, axis: axis).slice(at: station)
    }
}

enum GeometryInspector {
    /// Measures a mesh's bounding box, all 6 extreme faces (detecting open bores, protruding shafts,
    /// and flat flanges), and cross-section slices along the requested or primary axis.
    /// Safe to run off @MainActor.
    static func measurePart(
        mesh: STLMesh,
        axisName: String? = nil,
        stations: [Double]? = nil,
        tabName: String? = nil
    ) -> PartGeometryMeasurement {
        let ctMesh = CTSTLMesh(stlMesh: mesh)
        let b = mesh.bounds
        let minB = [Double(b.minX), Double(b.minY), Double(b.minZ)]
        let maxB = [Double(b.maxX), Double(b.maxY), Double(b.maxZ)]
        let ext = [Double(b.sizeX), Double(b.sizeY), Double(b.sizeZ)]

        let axes: [(name: String, axis: CTAxis, minVal: Double, maxVal: Double, extent: Double)] = [
            ("X", .x, minB[0], maxB[0], ext[0]),
            ("Y", .y, minB[1], maxB[1], ext[1]),
            ("Z", .z, minB[2], maxB[2], ext[2])
        ]

        var slabByName: [String: SlabBucketedAxisMesh] = [:]
        var faces: [PartFaceAnalysis] = []

        for info in axes {
            let slab = SlabBucketedAxisMesh(mesh: ctMesh, axis: info.axis, slabCount: 256)
            slabByName[info.name] = slab

            var midDiams: [Double] = []
            for frac in [0.35, 0.50, 0.65] {
                let s = info.minVal + info.extent * frac
                let sec = slab.slice(at: s)
                let summary = summarize(section: sec, axis: info.axis)
                if summary.outerDiameter > 0 { midDiams.append(summary.outerDiameter) }
            }
            midDiams.sort()
            let midBodyDiam = midDiams.isEmpty ? max(ext[0], max(ext[1], ext[2])) : midDiams[midDiams.count / 2]

            let insetBase = min(max(info.extent * 0.04, 1.0), min(6.0, info.extent * 0.25))
            let fallbackInset = min(max(info.extent * 0.10, 2.0), info.extent * 0.30)

            for isPositive in [true, false] {
                let faceLabel = (isPositive ? "+" : "-") + info.name
                let planeCoord = isPositive ? info.maxVal : info.minVal
                var sampleS = isPositive ? (info.maxVal - insetBase) : (info.minVal + insetBase)
                var sec = slab.slice(at: sampleS)
                var sum = summarize(section: sec, axis: info.axis)
                if sum.outerDiameter <= 1e-6 && info.extent > 1e-3 {
                    sampleS = isPositive ? (info.maxVal - fallbackInset) : (info.minVal + fallbackInset)
                    sec = slab.slice(at: sampleS)
                    sum = summarize(section: sec, axis: info.axis)
                }

                let classification = classifyFace(summary: sum, midBodyDiameter: midBodyDiam)
                faces.append(PartFaceAnalysis(
                    face: faceLabel,
                    planeCoordinate: planeCoord,
                    sampleStation: sampleS,
                    outerSpanU: sum.outerSpanU,
                    outerSpanV: sum.outerSpanV,
                    outerDiameterApprox: sum.outerDiameter,
                    innerBoreDiameter: sum.innerBoreDiameter,
                    outerLoopCount: sum.outerLoopCount,
                    holeLoopCount: sum.holeLoopCount,
                    center: sum.centroid,
                    classification: classification
                ))
            }
        }

        let requestedAxis = axisName?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let primaryAxis: String
        if let req = requestedAxis, req == "X" || req == "Y" || req == "Z" {
            primaryAxis = req
        } else {
            func axisScore(_ name: String) -> Double {
                let axisFaces = faces.filter { $0.face.hasSuffix(name) }
                var score = 0.0
                for f in axisFaces {
                    if f.classification == "open_bore" { score += 1000.0 }
                    if f.classification == "protruding_shaft" { score += 800.0 }
                    if f.classification == "flat_flange" { score += 100.0 }
                }
                let idx = name == "X" ? 0 : (name == "Y" ? 1 : 2)
                return score + ext[idx] * 0.1
            }
            primaryAxis = ["X", "Y", "Z"].max { axisScore($0) < axisScore($1) } ?? "Z"
        }

        let chosenInfo = axes.first { $0.name == primaryAxis } ?? axes[2]
        let chosenSlab = slabByName[primaryAxis]!

        let sliceStations: [Double]
        if let custom = stations, !custom.isEmpty {
            sliceStations = custom.filter { $0.isFinite }.prefix(24).map { $0 }
        } else if chosenInfo.extent > 1e-4 {
            let count = 8
            let lo = chosenInfo.minVal + chosenInfo.extent * 0.05
            let hi = chosenInfo.maxVal - chosenInfo.extent * 0.05
            sliceStations = (0..<count).map { i in
                lo + (hi - lo) * Double(i) / Double(count - 1)
            }
        } else {
            sliceStations = [chosenInfo.minVal]
        }

        let slices: [PartSliceSummary] = sliceStations.map { s in
            let sec = chosenSlab.slice(at: s)
            return summarize(section: sec, axis: chosenInfo.axis)
        }

        var hints: [String] = []
        for f in faces {
            if f.classification == "open_bore", let bore = f.innerBoreDiameter {
                hints.append("Open bore faces \(f.face) at \(String(format: "%.1f", f.planeCoordinate)) mm (inner Ø\(String(format: "%.1f", bore)) mm, outer Ø\(String(format: "%.1f", f.outerDiameterApprox)) mm)")
            } else if f.classification == "protruding_shaft" {
                hints.append("Protruding shaft faces \(f.face) ending at \(String(format: "%.1f", f.planeCoordinate)) mm (Ø\(String(format: "%.1f", f.outerDiameterApprox)) mm)")
            } else if f.classification == "flat_flange" && f.holeLoopCount >= 2 {
                hints.append("Flat flange with \(f.holeLoopCount) holes on \(f.face) at \(String(format: "%.1f", f.planeCoordinate)) mm (outer Ø\(String(format: "%.1f", f.outerDiameterApprox)) mm)")
            }
        }

        return PartGeometryMeasurement(
            tabName: tabName,
            triangleCount: mesh.triangles.count,
            minBounds: minB,
            maxBounds: maxB,
            extents: ext,
            primaryAxis: primaryAxis,
            faces: faces,
            slices: slices,
            hints: hints
        )
    }

    private static func summarize(section: CTSection, axis: CTAxis) -> PartSliceSummary {
        let allLoops = section.loops
        let outerLoops = allLoops.filter { $0.kind == .outer }
        let holeLoops = allLoops.filter { $0.kind == .hole }

        let geomLoops = !outerLoops.isEmpty ? outerLoops : (!allLoops.isEmpty ? allLoops : section.openChains)
        guard !geomLoops.isEmpty else {
            let p3 = axis.point(station: section.station, plane: .zero)
            return PartSliceSummary(
                station: section.station,
                outerSpanU: 0,
                outerSpanV: 0,
                outerDiameter: 0,
                innerBoreDiameter: nil,
                centroid: [p3.x, p3.y, p3.z],
                outerLoopCount: 0,
                holeLoopCount: 0,
                openChainCount: section.openChains.count,
                materialArea: 0
            )
        }

        var minU = Double.infinity, minV = Double.infinity
        var maxU = -Double.infinity, maxV = -Double.infinity
        var weightedCentroid = SIMD2<Double>.zero
        var totalWeight = 0.0

        for loop in geomLoops {
            let lb = loop.bounds
            minU = min(minU, lb.min.x); minV = min(minV, lb.min.y)
            maxU = max(maxU, lb.max.x); maxV = max(maxV, lb.max.y)
            let w = max(loop.area, 1e-6)
            weightedCentroid += loop.centroid * w
            totalWeight += w
        }

        let spanU = max(0, maxU - minU)
        let spanV = max(0, maxV - minV)
        let outerDiam = 0.5 * (spanU + spanV)
        let center2D = totalWeight > 0 ? (weightedCentroid / totalWeight) : SIMD2<Double>(0.5 * (minU + maxU), 0.5 * (minV + maxV))
        let center3D = axis.point(station: section.station, plane: center2D)

        var innerBore: Double? = nil
        if let biggestHole = holeLoops.max(by: { $0.area < $1.area }), biggestHole.area > 0.5 {
            let hb = biggestHole.bounds
            let hSpanU = hb.max.x - hb.min.x
            let hSpanV = hb.max.y - hb.min.y
            innerBore = 0.5 * (hSpanU + hSpanV)
        }

        return PartSliceSummary(
            station: section.station,
            outerSpanU: spanU,
            outerSpanV: spanV,
            outerDiameter: outerDiam,
            innerBoreDiameter: innerBore,
            centroid: [center3D.x, center3D.y, center3D.z],
            outerLoopCount: outerLoops.count,
            holeLoopCount: holeLoops.count,
            openChainCount: section.openChains.count,
            materialArea: section.materialArea
        )
    }

    private static func classifyFace(summary: PartSliceSummary, midBodyDiameter: Double) -> String {
        guard summary.outerDiameter > 1e-4 else { return "empty" }
        if let bore = summary.innerBoreDiameter {
            let ratio = bore / max(summary.outerDiameter, 1e-6)
            if ratio >= 0.35 || bore >= 15.0 {
                return "open_bore"
            }
        }
        let aspect = max(summary.outerSpanU, summary.outerSpanV) / max(min(summary.outerSpanU, summary.outerSpanV), 1e-6)
        if midBodyDiameter > 1e-3 && summary.outerDiameter < midBodyDiameter * 0.55 && aspect < 1.65 {
            return "protruding_shaft"
        }
        if midBodyDiameter > 1e-3 && summary.outerDiameter >= midBodyDiameter * 0.78 && (summary.holeLoopCount >= 2 || summary.outerDiameter >= midBodyDiameter * 0.92) {
            return "flat_flange"
        }
        return "solid_end"
    }
}

// MARK: - Sandboxed Read-Only Python STL Geometry Inspector (run_geometry_script)

struct GeometryScriptResult: Codable, Equatable, Sendable {
    var ok: Bool
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var rejectedReason: String?
    var durationMs: Int

    var aiContextText: String {
        if let reason = rejectedReason {
            return "run_geometry_script REJECTED (read-only safety policy): \(reason)"
        }
        if timedOut {
            return "run_geometry_script TIMED OUT after 8 seconds. Simplify the script or sample fewer triangles."
        }
        var parts: [String] = ["run_geometry_script (\(ok ? "ok" : "error"), \(durationMs) ms):"]
        if !stdout.isEmpty {
            parts.append("stdout:\n\(stdout)")
        }
        if !stderr.isEmpty {
            parts.append("stderr:\n\(stderr)")
        }
        if stdout.isEmpty && stderr.isEmpty {
            parts.append("(no output — remember to print() your measurements)")
        }
        return parts.joined(separator: "\n")
    }
}

enum GeometryScriptRunner {
    static let defaultTimeoutSeconds: Double = 8.0
    static let defaultMaxOutputBytes: Int = 8192

    /// Static pre-validation blocklist for dangerous imports, shell calls, network calls, and file writes.
    /// Returns nil if safe, or a rejection message if blocked.
    static func validateReadOnlyPython(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Script is empty." }
        guard trimmed.count <= 32_768 else { return "Script exceeds 32 KB limit." }

        let blockedPatterns: [(pattern: String, reason: String)] = [
            (#"\b(import|from)\s+(subprocess|shutil|socket|http|urllib|requests|ftplib|smtplib|ctypes|multiprocessing|pty|fcntl|webbrowser|importlib|ssl|asyncio)\b"#,
             "Blocked module import (subprocess/network/filesystem modification is not allowed)."),
            (#"\bsubprocess\b"#, "subprocess is not allowed in read-only geometry scripts."),
            (#"\bshutil\b"#, "shutil is not allowed in read-only geometry scripts."),
            (#"\bsocket\b"#, "socket is not allowed in read-only geometry scripts."),
            (#"\burllib\b"#, "urllib is not allowed in read-only geometry scripts."),
            (#"\bhttp\."#, "http module is not allowed in read-only geometry scripts."),
            (#"\bos\.(system|popen|spawn|exec|remove|unlink|rmdir|removedirs|mkdir|makedirs|rename|replace|chmod|chown|symlink|link|kill|fork|putenv|unsetenv|truncate)\b"#,
             "Blocked os.* mutating/process call."),
            (#"\.(write_text|write_bytes|unlink|rmdir|mkdir|rename|replace|chmod|symlink_to)\s*\("#,
             "Blocked Path write/delete operation."),
            (#"\b(__import__|eval|exec|compile)\s*\("#,
             "Dynamic code execution (__import__/eval/exec/compile) is not allowed."),
            (#"\bopen\s*\([^\n\)]*(["'][wax\+]|mode\s*=\s*["'][^"']*[wax\+])"#,
             "File write/append mode in open() is not allowed in read-only geometry scripts.")
        ]

        for entry in blockedPatterns {
            if let regex = try? NSRegularExpression(pattern: entry.pattern, options: [.caseInsensitive]) {
                let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                if regex.firstMatch(in: trimmed, options: [], range: range) != nil {
                    return entry.reason
                }
            }
        }
        return nil
    }

    /// Writes an STLMesh to a temporary binary STL file so run_geometry_script always has ACTIVE_STL.
    static func writeTemporaryBinarySTL(mesh: STLMesh) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-geom-script", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("active_\(UUID().uuidString).stl")
        var data = Data(count: 84 + mesh.triangles.count * 50)
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            let header = "AIcad temporary binary STL"
            header.utf8.enumerated().forEach { idx, byte in
                if idx < 80 { base.storeBytes(of: byte, toByteOffset: idx, as: UInt8.self) }
            }
            var countLE = UInt32(mesh.triangles.count).littleEndian
            memcpy(base.advanced(by: 80), &countLE, 4)
            var off = 84
            func writeVec(_ v: STLVector) {
                var x = v.x.bitPattern.littleEndian
                var y = v.y.bitPattern.littleEndian
                var z = v.z.bitPattern.littleEndian
                memcpy(base.advanced(by: off), &x, 4); off += 4
                memcpy(base.advanced(by: off), &y, 4); off += 4
                memcpy(base.advanced(by: off), &z, 4); off += 4
            }
            for t in mesh.triangles {
                writeVec(t.normal)
                writeVec(t.a)
                writeVec(t.b)
                writeVec(t.c)
                var attr: UInt16 = 0
                memcpy(base.advanced(by: off), &attr, 2); off += 2
            }
        }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Executes a validated read-only Python 3 geometry script off @MainActor.
    static func run(
        code: String,
        activeSTLPath: String?,
        assetsDirectory: URL?,
        timeoutSeconds: Double = defaultTimeoutSeconds,
        maxOutputBytes: Int = defaultMaxOutputBytes
    ) -> GeometryScriptResult {
        if let reason = validateReadOnlyPython(code) {
            return GeometryScriptResult(ok: false, stdout: "", stderr: "", timedOut: false, rejectedReason: reason, durationMs: 0)
        }

        let start = Date()
        let preamble = """
        import builtins, json, math, os, statistics, struct, sys

        _orig_open = builtins.open
        def _readonly_open(file, mode='r', *args, **kwargs):
            m = mode if isinstance(mode, str) else 'r'
            if any(ch in m for ch in ('w', 'a', 'x', '+')):
                raise PermissionError('Read-only geometry script: file writes are disabled')
            return _orig_open(file, mode, *args, **kwargs)
        builtins.open = _readonly_open

        ACTIVE_STL = os.environ.get('ACTIVE_STL', '')
        ASSETS_DIR = os.environ.get('ASSETS_DIR', '')

        def read_stl(path=None):
            p = path or ACTIVE_STL
            if not p:
                raise ValueError('No STL path provided and ACTIVE_STL is empty')
            with _orig_open(p, 'rb') as f:
                data = f.read()
            tris = []
            normals = []
            minx = miny = minz = float('inf')
            maxx = maxy = maxz = float('-inf')
            is_bin = False
            if len(data) >= 84:
                n = struct.unpack_from('<I', data, 80)[0]
                if len(data) == 84 + 50 * n and n > 0:
                    is_bin = True
            if is_bin:
                n = struct.unpack_from('<I', data, 80)[0]
                off = 84
                for _ in range(n):
                    nx, ny, nz, ax, ay, az, bx, by, bz, cx, cy, cz = struct.unpack_from('<12f', data, off)
                    off += 50
                    normals.append((nx, ny, nz))
                    tris.append(((ax, ay, az), (bx, by, bz), (cx, cy, cz)))
                    for vx, vy, vz in ((ax, ay, az), (bx, by, bz), (cx, cy, cz)):
                        if vx < minx: minx = vx
                        if vx > maxx: maxx = vx
                        if vy < miny: miny = vy
                        if vy > maxy: maxy = vy
                        if vz < minz: minz = vz
                        if vz > maxz: maxz = vz
            else:
                text = data.decode('utf-8', errors='ignore')
                cur = []
                cur_n = (0.0, 0.0, 1.0)
                for line in text.splitlines():
                    parts = line.strip().split()
                    if not parts:
                        continue
                    if parts[0] == 'facet' and len(parts) >= 5 and parts[1] == 'normal':
                        cur_n = (float(parts[2]), float(parts[3]), float(parts[4]))
                    elif parts[0] == 'vertex' and len(parts) >= 4:
                        vx, vy, vz = float(parts[1]), float(parts[2]), float(parts[3])
                        cur.append((vx, vy, vz))
                        if vx < minx: minx = vx
                        if vx > maxx: maxx = vx
                        if vy < miny: miny = vy
                        if vy > maxy: maxy = vy
                        if vz < minz: minz = vz
                        if vz > maxz: maxz = vz
                        if len(cur) == 3:
                            tris.append((cur[0], cur[1], cur[2]))
                            normals.append(cur_n)
                            cur = []
            if not tris:
                minx = miny = minz = maxx = maxy = maxz = 0.0
            bounds = {
                'min': [minx, miny, minz],
                'max': [maxx, maxy, maxz],
                'size': [maxx - minx, maxy - miny, maxz - minz],
            }
            return {'triangles': tris, 'normals': normals, 'bounds': bounds, 'count': len(tris)}

        """

        let fullScript = preamble + "\n# --- User Geometry Script ---\n" + code + "\n"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-geom-script", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let scriptURL = tempDir.appendingPathComponent("inspect_\(UUID().uuidString).py")
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        do {
            try fullScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        } catch {
            return GeometryScriptResult(ok: false, stdout: "", stderr: "Failed to stage script: \(error.localizedDescription)", timedOut: false, rejectedReason: nil, durationMs: 0)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [scriptURL.path]

        let cwd: URL
        if let assets = assetsDirectory, FileManager.default.fileExists(atPath: assets.path) {
            cwd = assets
        } else if let stl = activeSTLPath {
            cwd = URL(fileURLWithPath: stl).deletingLastPathComponent()
        } else {
            cwd = tempDir
        }
        proc.currentDirectoryURL = cwd

        var env: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "PYTHONPATH": "",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONUNBUFFERED": "1"
        ]
        if let stl = activeSTLPath { env["ACTIVE_STL"] = stl }
        if let assets = assetsDirectory { env["ASSETS_DIR"] = assets.path }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return GeometryScriptResult(ok: false, stdout: "", stderr: "Could not launch python3: \(error.localizedDescription)", timedOut: false, rejectedReason: nil, durationMs: 0)
        }

        let outQueue = DispatchQueue(label: "aicad.geomscript.stdout")
        let errQueue = DispatchQueue(label: "aicad.geomscript.stderr")
        var outData = Data()
        var errData = Data()
        let readGroup = DispatchGroup()

        readGroup.enter()
        outQueue.async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }
        readGroup.enter()
        errQueue.async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        let waitResult = sem.wait(timeout: .now() + timeoutSeconds)
        var timedOut = false
        if waitResult == .timedOut {
            timedOut = true
            proc.terminate()
            _ = sem.wait(timeout: .now() + 0.5)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        _ = readGroup.wait(timeout: .now() + 1.0)

        let durationMs = Int(Date().timeIntervalSince(start) * 1000)

        func cappedString(_ data: Data) -> String {
            let truncated = data.count > maxOutputBytes
            let slice = truncated ? data.prefix(maxOutputBytes) : data
            let str = String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return truncated ? str + "\n... (truncated at \(maxOutputBytes) bytes)" : str
        }

        let stdoutStr = cappedString(outData)
        let stderrStr = cappedString(errData)
        let ok = !timedOut && proc.terminationStatus == 0
        return GeometryScriptResult(
            ok: ok,
            stdout: stdoutStr,
            stderr: stderrStr,
            timedOut: timedOut,
            rejectedReason: nil,
            durationMs: durationMs
        )
    }
}
