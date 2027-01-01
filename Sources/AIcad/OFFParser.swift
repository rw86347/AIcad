import Foundation
import simd

enum OFFParserError: LocalizedError {
    case empty
    case invalidHeader
    case invalidGeometry
    case noTriangles

    var errorDescription: String? {
        switch self {
        case .empty: return "OFF file is empty."
        case .invalidHeader: return "Unrecognized OFF mesh header."
        case .invalidGeometry: return "OFF mesh geometry is truncated or malformed."
        case .noTriangles: return "OFF mesh contains no triangles."
        }
    }
}

/// Fast parser for ASCII OFF / COFF / NOFF / CNOFF meshes, preserving per-face RGB/RGBA colors
/// exported by OpenSCAD with `--enable=manifold --enable=render-colors`.
enum OFFParser {
    static func parse(_ data: Data) throws -> STLMesh {
        guard !data.isEmpty else { throw OFFParserError.empty }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw OFFParserError.invalidHeader
        }
        return try parse(text)
    }

    static func parse(_ text: String) throws -> STLMesh {
        var vertices: [STLVector] = []
        var triangles: [STLTriangle] = []
        var colors: [STLColor?] = []
        var hasAnyColor = false

        var vertexCount = -1
        var faceCount = -1
        var headerSeen = false
        var countsSeen = false
        var verticesRead = 0
        var facesRead = 0

        var minX = Float.greatestFiniteMagnitude
        var minY = Float.greatestFiniteMagnitude
        var minZ = Float.greatestFiniteMagnitude
        var maxX = -Float.greatestFiniteMagnitude
        var maxY = -Float.greatestFiniteMagnitude
        var maxZ = -Float.greatestFiniteMagnitude

        text.enumerateLines { rawLine, stop in
            if countsSeen && facesRead >= faceCount {
                stop = true
                return
            }

            // Strip '#' comments
            let lineSlice: Substring
            if let hash = rawLine.firstIndex(of: "#") {
                lineSlice = rawLine[..<hash]
            } else {
                lineSlice = rawLine[...]
            }

            let tokens = lineSlice.split(whereSeparator: { $0.isWhitespace })
            guard !tokens.isEmpty else { return }

            if !headerSeen {
                let first = tokens[0].uppercased()
                guard first.hasSuffix("OFF") else {
                    stop = true
                    return
                }
                headerSeen = true
                // OpenSCAD writes "OFF <nv> <nf> <ne>" on the first line.
                if tokens.count >= 3,
                   let nv = Int(tokens[1]),
                   let nf = Int(tokens[2]),
                   nv >= 0, nf >= 0 {
                    vertexCount = nv
                    faceCount = nf
                    countsSeen = true
                    vertices.reserveCapacity(nv)
                    triangles.reserveCapacity(nf)
                    colors.reserveCapacity(nf)
                }
                return
            }

            if !countsSeen {
                if tokens.count >= 2,
                   let nv = Int(tokens[0]),
                   let nf = Int(tokens[1]),
                   nv >= 0, nf >= 0 {
                    vertexCount = nv
                    faceCount = nf
                    countsSeen = true
                    vertices.reserveCapacity(nv)
                    triangles.reserveCapacity(nf)
                    colors.reserveCapacity(nf)
                } else {
                    stop = true
                }
                return
            }

            if verticesRead < vertexCount {
                if tokens.count >= 3,
                   let x = Float(tokens[0]),
                   let y = Float(tokens[1]),
                   let z = Float(tokens[2]) {
                    vertices.append(STLVector(x: x, y: y, z: z))
                    verticesRead += 1
                }
                return
            }

            if facesRead < faceCount {
                facesRead += 1
                guard let n = Int(tokens[0]), n >= 3, tokens.count >= 1 + n else { return }
                guard let i0 = Int(tokens[1]), i0 >= 0, i0 < vertices.count else { return }

                // Parse optional per-face color (3 or 4 components after vertex indices).
                var faceColor: STLColor? = nil
                let colorStart = 1 + n
                let colorCount = tokens.count - colorStart
                if colorCount >= 3 {
                    let rTok = tokens[colorStart]
                    let gTok = tokens[colorStart + 1]
                    let bTok = tokens[colorStart + 2]
                    let aTok: Substring? = colorCount >= 4 ? tokens[colorStart + 3] : nil
                    if let rVal = Double(rTok), let gVal = Double(gTok), let bVal = Double(bTok) {
                        let aVal = aTok.flatMap(Double.init)
                        let isFloat = rTok.contains(".") || gTok.contains(".") || bTok.contains(".")
                            || rTok.contains("e") || rTok.contains("E")
                            || (aTok?.contains(".") ?? false)
                        let scale: Double = isFloat ? 1.0 : (1.0 / 255.0)
                        let r = min(1.0, max(0.0, rVal * scale))
                        let g = min(1.0, max(0.0, gVal * scale))
                        let b = min(1.0, max(0.0, bVal * scale))
                        let a = aVal.map { min(1.0, max(0.0, $0 * scale)) } ?? 1.0
                        faceColor = STLColor(r: r, g: g, b: b, a: a)
                        hasAnyColor = true
                    }
                }

                let v0 = vertices[i0]
                for k in 1..<(n - 1) {
                    guard let i1 = Int(tokens[1 + k]),
                          let i2 = Int(tokens[2 + k]),
                          i1 >= 0, i1 < vertices.count,
                          i2 >= 0, i2 < vertices.count else { continue }
                    let v1 = vertices[i1]
                    let v2 = vertices[i2]
                    let av = SIMD3<Float>(v0.x, v0.y, v0.z)
                    let bv = SIMD3<Float>(v1.x, v1.y, v1.z)
                    let cv = SIMD3<Float>(v2.x, v2.y, v2.z)
                    let cross = simd_cross(bv - av, cv - av)
                    let len = simd_length(cross)
                    let normal = len > 1e-7
                        ? STLVector(x: cross.x / len, y: cross.y / len, z: cross.z / len)
                        : STLVector(x: 0, y: 0, z: 1)

                    triangles.append(STLTriangle(normal: normal, a: v0, b: v1, c: v2))
                    colors.append(faceColor)

                    for v in [v0, v1, v2] {
                        if v.x < minX { minX = v.x }
                        if v.y < minY { minY = v.y }
                        if v.z < minZ { minZ = v.z }
                        if v.x > maxX { maxX = v.x }
                        if v.y > maxY { maxY = v.y }
                        if v.z > maxZ { maxZ = v.z }
                    }
                }
            }
        }

        guard headerSeen && countsSeen else { throw OFFParserError.invalidHeader }
        guard !triangles.isEmpty else { throw OFFParserError.noTriangles }

        let bounds = STLBounds(minX: minX, minY: minY, minZ: minZ, maxX: maxX, maxY: maxY, maxZ: maxZ)
        return STLMesh(
            triangles: triangles,
            bounds: bounds,
            format: .off,
            triangleColors: hasAnyColor ? colors : nil
        )
    }
}
