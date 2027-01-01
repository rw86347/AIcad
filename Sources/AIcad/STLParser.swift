import Foundation
import SceneKit
import simd

struct STLVector: Equatable {
    var x: Float
    var y: Float
    var z: Float
}

struct STLTriangle: Equatable {
    var normal: STLVector
    var a: STLVector
    var b: STLVector
    var c: STLVector
}

struct STLBounds: Equatable {
    var minX: Float
    var minY: Float
    var minZ: Float
    var maxX: Float
    var maxY: Float
    var maxZ: Float

    var sizeX: Float { maxX - minX }
    var sizeY: Float { maxY - minY }
    var sizeZ: Float { maxZ - minZ }

    static let zero = STLBounds(minX: 0, minY: 0, minZ: 0, maxX: 0, maxY: 0, maxZ: 0)
}

enum STLFormat: String, Equatable {
    case binary
    case ascii
    case off
    case threeMF
}

struct STLMesh: Equatable {
    var triangles: [STLTriangle]
    /// Bounds in the original OpenSCAD coordinates, in millimeters.
    var bounds: STLBounds
    var format: STLFormat
    var triangleColors: [STLColor?]? = nil
    /// Assembly part index for each triangle (multi-part assemblies only).
    var triangleParts: [Int]? = nil
    /// Display names of assembly parts, indexed by `triangleParts`.
    var partNames: [String] = []
    /// Module / file keys of assembly parts, indexed by `triangleParts`.
    var partKeys: [String] = []
    /// Optional display color declared with color(...) for each assembly part.
    var partColors: [STLColor?] = []
    /// Each assembly part's OWN closed mesh (from rendering that part alone), so faces where
    /// parts touch are never deleted by the combined union. Bounds are the combined assembly bounds.
    var partMeshes: [STLMesh] = []

    /// Triangles belonging to one assembly part, keeping the full mesh bounds so placement is unchanged.
    func submesh(part index: Int) -> STLMesh {
        guard let tags = triangleParts, tags.count == triangles.count else { return self }
        var out = self
        var tris: [STLTriangle] = []
        var colors: [STLColor?]? = (triangleColors?.count == triangles.count) ? [] : nil
        for i in triangles.indices where tags[i] == index {
            tris.append(triangles[i])
            if colors != nil { colors!.append(triangleColors![i]) }
        }
        out.triangles = tris
        out.triangleColors = colors
        out.triangleParts = nil
        out.bounds = bounds
        return out
    }

    var assemblyPartCount: Int {
        guard partNames.count >= 2 else { return 0 }
        if partMeshes.count == partNames.count { return partNames.count }
        guard let tags = triangleParts, tags.count == triangles.count else { return 0 }
        return partNames.count
    }

    /// The intact closed mesh for one assembly part, aligned to the combined assembly placement.
    func intactPartMesh(_ index: Int) -> STLMesh {
        if index < partMeshes.count {
            var m = partMeshes[index]
            m.bounds = bounds
            return m
        }
        return submesh(part: index)
    }

    var triangleCount: Int { triangles.count }

    /// True when at least one triangle carries an explicit OpenSCAD / 3MF / OFF color.
    var hasPerTriangleColors: Bool {
        guard let colors = triangleColors, colors.count == triangles.count else { return false }
        return colors.contains(where: { $0 != nil })
    }
}

extension STLMesh {
    /// Exact nearest point on the mesh surface, in original OpenSCAD coordinates.
    func nearestSurfacePoint(to target: STLVector) -> (point: STLVector, normal: STLVector)? {
        guard target.x.isFinite, target.y.isFinite, target.z.isFinite else { return nil }

        func vector(_ v: STLVector) -> SIMD3<Double> {
            SIMD3<Double>(Double(v.x), Double(v.y), Double(v.z))
        }

        /// Christer Ericson, Real-Time Collision Detection: closest point by Voronoi regions.
        func closest(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
            let ab = b - a
            let ac = c - a
            let ap = p - a
            let d1 = simd_dot(ab, ap)
            let d2 = simd_dot(ac, ap)
            if d1 <= 0 && d2 <= 0 { return a }

            let bp = p - b
            let d3 = simd_dot(ab, bp)
            let d4 = simd_dot(ac, bp)
            if d3 >= 0 && d4 <= d3 { return b }

            let vc = d1 * d4 - d3 * d2
            if vc <= 0 && d1 >= 0 && d3 <= 0 {
                return a + (d1 / (d1 - d3)) * ab
            }

            let cp = p - c
            let d5 = simd_dot(ab, cp)
            let d6 = simd_dot(ac, cp)
            if d6 >= 0 && d5 <= d6 { return c }

            let vb = d5 * d2 - d1 * d6
            if vb <= 0 && d2 >= 0 && d6 <= 0 {
                return a + (d2 / (d2 - d6)) * ac
            }

            let va = d3 * d6 - d5 * d4
            if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
                let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
                return b + w * (c - b)
            }

            let denominator = va + vb + vc
            let v = vb / denominator
            let w = vc / denominator
            return a + ab * v + ac * w
        }

        let p = vector(target)
        var bestDistance = Double.infinity
        var best: (point: STLVector, normal: STLVector)?

        for triangle in triangles {
            let a = vector(triangle.a)
            let b = vector(triangle.b)
            let c = vector(triangle.c)
            let low = simd_min(a, simd_min(b, c))
            let high = simd_max(a, simd_max(b, c))
            let outside = simd_max(low - p, simd_max(p - high, SIMD3<Double>(repeating: 0)))
            if simd_length_squared(outside) >= bestDistance { continue }

            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            guard length.isFinite, length > 0 else { continue }

            let q = closest(p, a, b, c)
            let distance = simd_length_squared(q - p)
            guard distance.isFinite, distance < bestDistance else { continue }

            // STL triangles are wound counterclockwise when viewed from outside.
            var normal = cross / length
            let stored = vector(triangle.normal)
            let storedLength = simd_length(stored)
            if storedLength.isFinite, storedLength > 0.0001, simd_dot(stored, normal) < 0 {
                normal = -normal
            }

            bestDistance = distance
            best = (
                point: STLVector(x: Float(q.x), y: Float(q.y), z: Float(q.z)),
                normal: STLVector(x: Float(normal.x), y: Float(normal.y), z: Float(normal.z))
            )
        }
        return best
    }
}

enum STLParserError: LocalizedError, Equatable {
    case empty
    case unrecognized
    case truncatedBinary
    case noTriangles

    var errorDescription: String? {
        switch self {
        case .empty:
            return "The STL file is empty."
        case .unrecognized:
            return "The file is not a binary or ASCII STL."
        case .truncatedBinary:
            return "The binary STL is truncated."
        case .noTriangles:
            return "The STL contains no triangles."
        }
    }
}

enum STLParser {
    static func parse(_ data: Data) throws -> STLMesh {
        guard !data.isEmpty else { throw STLParserError.empty }
        if isBinary(data) {
            return try parseBinary(data)
        }
        if looksLikeASCII(data) {
            return try parseASCII(data)
        }
        // Some binary files have a mismatched triangle count but still start with a header.
        if data.count >= 84 {
            if let mesh = try? parseBinary(data, strictSize: false), mesh.triangleCount > 0 {
                return mesh
            }
        }
        throw STLParserError.unrecognized
    }

    static func isBinary(_ data: Data) -> Bool {
        guard data.count >= 84 else { return false }
        let count = readUInt32(data, 80)
        let expected = 84 + Int(count) * 50
        if expected == data.count && count > 0 {
            return true
        }
        // ASCII files begin with "solid" and contain "facet".
        if looksLikeASCII(data) && expected != data.count {
            return false
        }
        return false
    }

    static func looksLikeASCII(_ data: Data) -> Bool {
        let prefix = data.prefix(512)
        guard let text = String(data: prefix, encoding: .utf8) ?? String(data: prefix, encoding: .ascii) else {
            return false
        }
        let lower = text.lowercased()
        return lower.contains("solid") && (lower.contains("facet") || lower.contains("endsolid") || data.count < 84)
    }

    static func parseBinary(_ data: Data, strictSize: Bool = true) throws -> STLMesh {
        guard data.count >= 84 else { throw STLParserError.truncatedBinary }
        let declared = Int(readUInt32(data, 80))
        let available = (data.count - 84) / 50
        if strictSize && 84 + declared * 50 != data.count {
            throw STLParserError.truncatedBinary
        }
        let count = min(declared, available)
        guard count > 0 else { throw STLParserError.noTriangles }

        var triangles: [STLTriangle] = []
        triangles.reserveCapacity(count)
        var offset = 84
        for _ in 0..<count {
            let n = STLVector(x: readFloat(data, offset), y: readFloat(data, offset + 4), z: readFloat(data, offset + 8))
            let a = STLVector(x: readFloat(data, offset + 12), y: readFloat(data, offset + 16), z: readFloat(data, offset + 20))
            let b = STLVector(x: readFloat(data, offset + 24), y: readFloat(data, offset + 28), z: readFloat(data, offset + 32))
            let c = STLVector(x: readFloat(data, offset + 36), y: readFloat(data, offset + 40), z: readFloat(data, offset + 44))
            triangles.append(STLTriangle(normal: n, a: a, b: b, c: c))
            offset += 50
        }
        return STLMesh(triangles: triangles, bounds: bounds(of: triangles), format: .binary)
    }

    static func parseASCII(_ data: Data) throws -> STLMesh {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw STLParserError.unrecognized
        }
        var triangles: [STLTriangle] = []
        var normal = STLVector(x: 0, y: 0, z: 0)
        var verts: [STLVector] = []

        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            if lower.hasPrefix("facet normal") {
                let nums = numbers(in: trimmed)
                if nums.count >= 3 {
                    normal = STLVector(x: nums[0], y: nums[1], z: nums[2])
                } else {
                    normal = STLVector(x: 0, y: 0, z: 0)
                }
                verts.removeAll(keepingCapacity: true)
            } else if lower.hasPrefix("vertex") {
                let nums = numbers(in: trimmed)
                if nums.count >= 3 {
                    verts.append(STLVector(x: nums[0], y: nums[1], z: nums[2]))
                }
            } else if lower.hasPrefix("endfacet") {
                if verts.count >= 3 {
                    triangles.append(STLTriangle(normal: normal, a: verts[0], b: verts[1], c: verts[2]))
                }
                verts.removeAll(keepingCapacity: true)
            }
        }

        guard !triangles.isEmpty else { throw STLParserError.noTriangles }
        return STLMesh(triangles: triangles, bounds: bounds(of: triangles), format: .ascii)
    }

    static func bounds(of triangles: [STLTriangle]) -> STLBounds {
        guard let first = triangles.first else { return .zero }
        var b = STLBounds(
            minX: first.a.x, minY: first.a.y, minZ: first.a.z,
            maxX: first.a.x, maxY: first.a.y, maxZ: first.a.z
        )
        func include(_ v: STLVector) {
            b.minX = min(b.minX, v.x); b.maxX = max(b.maxX, v.x)
            b.minY = min(b.minY, v.y); b.maxY = max(b.maxY, v.y)
            b.minZ = min(b.minZ, v.z); b.maxZ = max(b.maxZ, v.z)
        }
        for t in triangles {
            include(t.a); include(t.b); include(t.c)
        }
        return b
    }

    private struct VertexKey: Hashable {
        var x: Float
        var y: Float
        var z: Float

        init(_ v: STLVector) {
            // Normalize negative zero so equivalent vertices match.
            x = v.x == 0 ? 0 : v.x
            y = v.y == 0 ? 0 : v.y
            z = v.z == 0 ? 0 : v.z
        }
    }

    /// Builds geometry centered in X/Y and resting on Z = 0.
    /// Averages normals across adjacent faces whose angle differs by no more than 35 degrees,
    /// so curved surfaces look smooth while sharp edges stay crisp.
    static func makeGeometry(from mesh: STLMesh, color: NSColor = NSColor(calibratedRed: 0.36, green: 0.62, blue: 0.86, alpha: 1)) -> SCNGeometry {
        let cx = (mesh.bounds.minX + mesh.bounds.maxX) / 2
        let cy = (mesh.bounds.minY + mesh.bounds.maxY) / 2
        let z0 = mesh.bounds.minZ

        var positions: [SCNVector3] = []
        var normals: [SCNVector3] = []
        positions.reserveCapacity(mesh.triangles.count * 3)
        normals.reserveCapacity(mesh.triangles.count * 3)

        var faceNormals: [simd_float3] = []
        var weights: [Float] = []
        faceNormals.reserveCapacity(mesh.triangles.count)
        weights.reserveCapacity(mesh.triangles.count)
        var adjacent: [VertexKey: [Int]] = [:]
        adjacent.reserveCapacity(mesh.triangles.count)

        for (i, tri) in mesh.triangles.enumerated() {
            let a = shift(tri.a, cx: cx, cy: cy, z0: z0)
            let b = shift(tri.b, cx: cx, cy: cy, z0: z0)
            let c = shift(tri.c, cx: cx, cy: cy, z0: z0)
            let n = faceNormal(tri, a: a, b: b, c: c)
            faceNormals.append(simd_float3(Float(n.x), Float(n.y), Float(n.z)))

            let av = simd_float3(tri.a.x, tri.a.y, tri.a.z)
            let bv = simd_float3(tri.b.x, tri.b.y, tri.b.z)
            let cv = simd_float3(tri.c.x, tri.c.y, tri.c.z)
            let area = simd_length(simd_cross(bv - av, cv - av))
            weights.append(area.isFinite ? area : 0)
            adjacent[VertexKey(tri.a), default: []].append(i)
            adjacent[VertexKey(tri.b), default: []].append(i)
            adjacent[VertexKey(tri.c), default: []].append(i)
            positions.append(contentsOf: [a, b, c])
        }

        let threshold = cos(Float(35) * Float.pi / 180)
        for (i, tri) in mesh.triangles.enumerated() {
            let base = faceNormals[i]
            for v in [tri.a, tri.b, tri.c] {
                var sum = simd_float3(0, 0, 0)
                if let neighbors = adjacent[VertexKey(v)] {
                    for j in neighbors {
                        let other = faceNormals[j]
                        if simd_dot(base, other) >= threshold {
                            sum += other * weights[j]
                        }
                    }
                }
                let n = simd_length(sum) > 0.0000001 ? simd_normalize(sum) : base
                normals.append(SCNVector3(n.x, n.y, n.z))
            }
        }

        let vertexSource = SCNGeometrySource(vertices: positions)
        let normalSource = SCNGeometrySource(normals: normals)
        if let colors = mesh.triangleColors, colors.count == mesh.triangles.count,
           colors.contains(where: { $0 != nil }) {
            var palette: [STLColor?] = []
            var grouped: [[Int32]] = []
            for (i, c) in colors.enumerated() {
                let group: Int
                if let existing = palette.firstIndex(where: { $0 == c }) {
                    group = existing
                } else {
                    palette.append(c)
                    grouped.append([])
                    group = palette.count - 1
                }
                grouped[group].append(contentsOf: [Int32(i * 3), Int32(i * 3 + 1), Int32(i * 3 + 2)])
            }
            var elements: [SCNGeometryElement] = []
            var materials: [SCNMaterial] = []
            for (i, c) in palette.enumerated() {
                var indices = grouped[i]
                let data = Data(bytes: &indices, count: indices.count * MemoryLayout<Int32>.size)
                elements.append(SCNGeometryElement(data: data, primitiveType: .triangles,
                                                   primitiveCount: indices.count / 3,
                                                   bytesPerIndex: MemoryLayout<Int32>.size))
                materials.append(makeMaterial(for: c, fallback: color))
            }
            let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: elements)
            geometry.materials = materials
            return geometry
        }

        var indices: [Int32] = Array(0..<Int32(positions.count))
        let indexData = Data(bytes: &indices, count: indices.count * MemoryLayout<Int32>.size)
        let element = SCNGeometryElement(
            data: indexData,
            primitiveType: .triangles,
            primitiveCount: mesh.triangles.count,
            bytesPerIndex: MemoryLayout<Int32>.size
        )
        let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.specular.contents = NSColor(white: 0.35, alpha: 1)
        material.shininess = 0.35
        material.lightingModel = .blinn
        material.isDoubleSided = false
        geometry.materials = [material]
        return geometry
    }

    /// Creates a SceneKit material tuned for multi-color CAD & populated PCB rendering
    /// (warm metallic sheen for gold/copper traces & pins, bright specular for silver leads,
    /// subtle edge definition on dark charcoal ICs/headers, and satin finish on FR-4/plastics).
    static func makeMaterial(for c: STLColor?, fallback: NSColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .blinn
        if let c {
            let maxC = max(c.r, max(c.g, c.b))
            let minC = min(c.r, min(c.g, c.b))
            let isDark = maxC < 0.24
            let isGoldOrCopper = c.r > 0.65 && c.g > 0.42 && c.b < 0.45 && (c.r - c.b) > 0.25
            let isSilver = minC > 0.68 && (maxC - minC) < 0.12

            if isDark {
                let lift = 0.04
                material.diffuse.contents = NSColor(
                    calibratedRed: min(1, c.r + lift),
                    green: min(1, c.g + lift),
                    blue: min(1, c.b + lift),
                    alpha: 1
                )
                material.specular.contents = NSColor(white: 0.28, alpha: 1)
                material.shininess = 0.35
            } else if isGoldOrCopper {
                material.diffuse.contents = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
                material.specular.contents = NSColor(calibratedRed: 0.95, green: 0.85, blue: 0.55, alpha: 1)
                material.shininess = 0.72
            } else if isSilver {
                material.diffuse.contents = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
                material.specular.contents = NSColor(white: 0.85, alpha: 1)
                material.shininess = 0.75
            } else {
                material.diffuse.contents = NSColor(calibratedRed: c.r, green: c.g, blue: c.b, alpha: 1)
                material.specular.contents = NSColor(white: 0.42, alpha: 1)
                material.shininess = 0.45
            }

            if c.a < 0.99 {
                material.transparency = CGFloat(c.a)
                material.writesToDepthBuffer = false
                material.isDoubleSided = true
            } else {
                material.isDoubleSided = false
            }
        } else {
            material.diffuse.contents = fallback
            material.specular.contents = NSColor(white: 0.35, alpha: 1)
            material.shininess = 0.35
            material.isDoubleSided = false
        }
        return material
    }

    private static func shift(_ v: STLVector, cx: Float, cy: Float, z0: Float) -> SCNVector3 {
        SCNVector3(v.x - cx, v.y - cy, v.z - z0)
    }

    private static func faceNormal(_ tri: STLTriangle, a: SCNVector3, b: SCNVector3, c: SCNVector3) -> SCNVector3 {
        let stored = simd_float3(tri.normal.x, tri.normal.y, tri.normal.z)
        if simd_length(stored) > 0.0001 {
            let n = simd_normalize(stored)
            return SCNVector3(n.x, n.y, n.z)
        }
        let av = simd_float3(Float(a.x), Float(a.y), Float(a.z))
        let bv = simd_float3(Float(b.x), Float(b.y), Float(b.z))
        let cv = simd_float3(Float(c.x), Float(c.y), Float(c.z))
        let cross = simd_cross(bv - av, cv - av)
        if simd_length(cross) < 0.0000001 {
            return SCNVector3(0, 0, 1)
        }
        let n = simd_normalize(cross)
        return SCNVector3(n.x, n.y, n.z)
    }

    private static func numbers(in line: String) -> [Float] {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        var values: [Float] = []
        for part in parts {
            if let v = Float(part) {
                values.append(v)
            }
        }
        return values
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private static func readFloat(_ data: Data, _ offset: Int) -> Float {
        Float(bitPattern: readUInt32(data, offset))
    }
}
