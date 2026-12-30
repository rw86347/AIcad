import Foundation
import simd
import ModelIO

// MARK: - Shared triangle soup -> binary STL

enum MeshImportError: LocalizedError, Equatable {
    case noTriangles(String)
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .noTriangles(let what): return "The \(what) file contains no triangle faces."
        case .invalid(let why): return why
        }
    }
}

enum BinarySTLWriter {
    static func write(_ triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) -> Data {
        var data = Data(count: 80)
        var count = UInt32(triangles.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for tri in triangles {
            let n = normal(tri.0, tri.1, tri.2)
            for v in [n, tri.0, tri.1, tri.2] {
                for c in [v.x, v.y, v.z] {
                    var bits = c.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                }
            }
            var attr: UInt16 = 0
            withUnsafeBytes(of: &attr) { data.append(contentsOf: $0) }
        }
        return data
    }

    static func normal(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let n = simd_cross(b - a, c - a)
        let len = simd_length(n)
        return len > 0 ? n / len : SIMD3<Float>(0, 0, 1)
    }

    /// Fan-triangulates a polygon face.
    static func fan(_ face: [SIMD3<Float>], into triangles: inout [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) {
        guard face.count >= 3 else { return }
        for i in 1..<(face.count - 1) {
            triangles.append((face[0], face[i], face[i + 1]))
        }
    }
}

// MARK: - PLY -> STL

enum PLYConverter {
    private enum Format { case ascii, binaryLE, binaryBE }

    private struct Property {
        var name: String
        var type: String
        var listCountType: String?
        var listItemType: String?
        var isList: Bool { listCountType != nil }
    }

    private struct Element {
        var name: String
        var count: Int
        var properties: [Property] = []
    }

    static func binarySTL(fromPLY data: Data) throws -> Data {
        guard let headerEnd = findHeaderEnd(data) else { throw MeshImportError.invalid("The PLY file has no end_header.") }
        let headerData = data.subdata(in: data.startIndex..<(data.startIndex + headerEnd.headerLength))
        guard let header = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .ascii) else {
            throw MeshImportError.invalid("The PLY header is not text.")
        }
        var format: Format?
        var elements: [Element] = []
        for rawLine in header.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let keyword = parts.first else { continue }
            switch keyword {
            case "ply", "comment", "obj_info":
                continue
            case "format":
                guard parts.count >= 2 else { continue }
                switch parts[1] {
                case "ascii": format = .ascii
                case "binary_little_endian": format = .binaryLE
                case "binary_big_endian": format = .binaryBE
                default: throw MeshImportError.invalid("Unsupported PLY format \(parts[1]).")
                }
            case "element":
                guard parts.count >= 3, let count = Int(parts[2]) else { throw MeshImportError.invalid("Bad PLY element line.") }
                elements.append(Element(name: parts[1], count: max(0, count)))
            case "property":
                guard !elements.isEmpty else { continue }
                if parts.count >= 5, parts[1] == "list" {
                    elements[elements.count - 1].properties.append(Property(name: parts[4], type: "list", listCountType: parts[2], listItemType: parts[3]))
                } else if parts.count >= 3 {
                    elements[elements.count - 1].properties.append(Property(name: parts[2], type: parts[1]))
                }
            default:
                continue
            }
        }
        guard let format else { throw MeshImportError.invalid("The PLY file has no format line.") }
        guard elements.contains(where: { $0.name == "vertex" }) else { throw MeshImportError.invalid("The PLY file has no vertex element.") }

        let body = data.subdata(in: (data.startIndex + headerEnd.bodyStart)..<data.endIndex)
        var vertices: [SIMD3<Float>] = []
        var faces: [[Int]] = []
        switch format {
        case .ascii:
            try parseASCII(body, elements: elements, vertices: &vertices, faces: &faces)
        case .binaryLE:
            try parseBinary(body, bigEndian: false, elements: elements, vertices: &vertices, faces: &faces)
        case .binaryBE:
            try parseBinary(body, bigEndian: true, elements: elements, vertices: &vertices, faces: &faces)
        }

        var triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        for face in faces {
            let pts = face.compactMap { $0 >= 0 && $0 < vertices.count ? vertices[$0] : nil }
            BinarySTLWriter.fan(pts, into: &triangles)
        }
        guard !triangles.isEmpty else { throw MeshImportError.noTriangles("PLY") }
        return BinarySTLWriter.write(triangles)
    }

    private static func findHeaderEnd(_ data: Data) -> (headerLength: Int, bodyStart: Int)? {
        let marker = Array("end_header".utf8)
        let bytes = [UInt8](data.prefix(1 << 20))
        guard bytes.count >= marker.count else { return nil }
        for i in 0...(bytes.count - marker.count) where Array(bytes[i..<(i + marker.count)]) == marker {
            var j = i + marker.count
            while j < bytes.count, bytes[j] != 0x0A { j += 1 }
            if j < bytes.count { j += 1 }
            return (i, j)
        }
        return nil
    }

    private static func parseASCII(_ body: Data, elements: [Element], vertices: inout [SIMD3<Float>], faces: inout [[Int]]) throws {
        guard let text = String(data: body, encoding: .utf8) ?? String(data: body, encoding: .ascii) else {
            throw MeshImportError.invalid("The PLY body is not readable.")
        }
        var lines: [[String]] = []
        text.enumerateLines { line, _ in
            let tokens = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
            if !tokens.isEmpty { lines.append(tokens) }
        }
        var cursor = 0
        for element in elements {
            for _ in 0..<element.count {
                guard cursor < lines.count else { throw MeshImportError.invalid("The PLY file ended early.") }
                let tokens = lines[cursor]
                cursor += 1
                var t = 0
                var xyz: [String: Float] = [:]
                var face: [Int]? = nil
                for prop in element.properties {
                    if prop.isList {
                        guard t < tokens.count, let n = Int(tokens[t]) else { throw MeshImportError.invalid("Bad PLY list.") }
                        t += 1
                        var values: [Int] = []
                        for _ in 0..<max(0, n) where t < tokens.count {
                            if let v = Int(tokens[t]) ?? Double(tokens[t]).map({ Int($0) }) { values.append(v) }
                            t += 1
                        }
                        if element.name == "face", face == nil || prop.name.contains("vertex") { face = values }
                    } else {
                        if t < tokens.count, ["x", "y", "z"].contains(prop.name), let v = Float(tokens[t]) {
                            xyz[prop.name] = v
                        }
                        t += 1
                    }
                }
                if element.name == "vertex" {
                    vertices.append(SIMD3(xyz["x"] ?? 0, xyz["y"] ?? 0, xyz["z"] ?? 0))
                } else if element.name == "face", let face {
                    faces.append(face)
                }
            }
        }
    }

    private struct BinaryReader {
        var bytes: [UInt8]
        var offset = 0
        var bigEndian: Bool

        mutating func read(type: String) throws -> Double {
            let size = PLYConverter.size(of: type)
            guard size > 0, offset + size <= bytes.count else { throw MeshImportError.invalid("The binary PLY file ended early.") }
            var raw: UInt64 = 0
            if bigEndian {
                for i in 0..<size { raw = (raw << 8) | UInt64(bytes[offset + i]) }
            } else {
                for i in 0..<size { raw |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
            }
            offset += size
            switch PLYConverter.canonical(type) {
            case "char": return Double(Int8(bitPattern: UInt8(truncatingIfNeeded: raw)))
            case "uchar": return Double(UInt8(truncatingIfNeeded: raw))
            case "short": return Double(Int16(bitPattern: UInt16(truncatingIfNeeded: raw)))
            case "ushort": return Double(UInt16(truncatingIfNeeded: raw))
            case "int": return Double(Int32(bitPattern: UInt32(truncatingIfNeeded: raw)))
            case "uint": return Double(UInt32(truncatingIfNeeded: raw))
            case "float": return Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
            case "double": return Double(bitPattern: raw)
            default: throw MeshImportError.invalid("Unknown PLY property type \(type).")
            }
        }
    }

    static func canonical(_ type: String) -> String {
        switch type {
        case "int8": return "char"
        case "uint8": return "uchar"
        case "int16": return "short"
        case "uint16": return "ushort"
        case "int32": return "int"
        case "uint32": return "uint"
        case "float32": return "float"
        case "float64": return "double"
        default: return type
        }
    }

    static func size(of type: String) -> Int {
        switch canonical(type) {
        case "char", "uchar": return 1
        case "short", "ushort": return 2
        case "int", "uint", "float": return 4
        case "double": return 8
        default: return 0
        }
    }

    private static func parseBinary(_ body: Data, bigEndian: Bool, elements: [Element], vertices: inout [SIMD3<Float>], faces: inout [[Int]]) throws {
        var reader = BinaryReader(bytes: [UInt8](body), bigEndian: bigEndian)
        for element in elements {
            for _ in 0..<element.count {
                var xyz: [String: Double] = [:]
                var face: [Int]? = nil
                for prop in element.properties {
                    if prop.isList {
                        let n = Int(try reader.read(type: prop.listCountType ?? "uchar"))
                        var values: [Int] = []
                        for _ in 0..<max(0, n) {
                            values.append(Int(try reader.read(type: prop.listItemType ?? "int")))
                        }
                        if element.name == "face", face == nil || prop.name.contains("vertex") { face = values }
                    } else {
                        let v = try reader.read(type: prop.type)
                        if element.name == "vertex", ["x", "y", "z"].contains(prop.name) { xyz[prop.name] = v }
                    }
                }
                if element.name == "vertex" {
                    vertices.append(SIMD3(Float(xyz["x"] ?? 0), Float(xyz["y"] ?? 0), Float(xyz["z"] ?? 0)))
                } else if element.name == "face", let face {
                    faces.append(face)
                }
            }
        }
    }
}

// MARK: - USDZ / USD -> STL (macOS ModelIO)

enum USDZConverter {
    static func binarySTL(fromUSD url: URL) throws -> Data {
        let asset = MDLAsset(url: url)
        var triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        for i in 0..<asset.count {
            collect(asset.object(at: i), parent: matrix_identity_float4x4, into: &triangles)
        }
        guard !triangles.isEmpty else { throw MeshImportError.noTriangles(url.pathExtension.uppercased()) }
        return BinarySTLWriter.write(triangles)
    }

    private static func collect(_ object: MDLObject, parent: simd_float4x4, into triangles: inout [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) {
        var world = parent
        if object.transform != nil {
            world = MDLTransform.globalTransform(with: object, atTime: 0)
        }
        if let mesh = object as? MDLMesh {
            append(mesh, transform: world, into: &triangles)
        }
        for child in object.children.objects {
            collect(child, parent: world, into: &triangles)
        }
    }

    private static func append(_ mesh: MDLMesh, transform: simd_float4x4, into triangles: inout [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]) {
        guard let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { return }
        let count = mesh.vertexCount
        var vertices: [SIMD3<Float>] = []
        vertices.reserveCapacity(count)
        let stride = positions.stride
        for i in 0..<count {
            let p = positions.dataStart.advanced(by: i * stride).assumingMemoryBound(to: SIMD3<Float>.self).pointee
            let w = transform * SIMD4<Float>(p.x, p.y, p.z, 1)
            vertices.append(SIMD3(w.x, w.y, w.z))
        }
        for sub in mesh.submeshes ?? [] {
            guard let submesh = sub as? MDLSubmesh else { continue }
            let map = submesh.indexBuffer.map()
            let indexCount = submesh.indexCount
            var indices: [Int] = []
            indices.reserveCapacity(indexCount)
            switch submesh.indexType {
            case .uInt8:
                let p = map.bytes.assumingMemoryBound(to: UInt8.self)
                for i in 0..<indexCount { indices.append(Int(p[i])) }
            case .uInt16:
                let p = map.bytes.assumingMemoryBound(to: UInt16.self)
                for i in 0..<indexCount { indices.append(Int(p[i])) }
            case .uInt32:
                let p = map.bytes.assumingMemoryBound(to: UInt32.self)
                for i in 0..<indexCount { indices.append(Int(p[i])) }
            default:
                continue
            }
            func v(_ i: Int) -> SIMD3<Float>? { (i >= 0 && i < vertices.count) ? vertices[i] : nil }
            switch submesh.geometryType {
            case .triangles:
                var i = 0
                while i + 2 < indices.count {
                    if let a = v(indices[i]), let b = v(indices[i + 1]), let c = v(indices[i + 2]) { triangles.append((a, b, c)) }
                    i += 3
                }
            case .triangleStrips:
                for i in 0..<max(0, indices.count - 2) {
                    guard let a = v(indices[i]), let b = v(indices[i + 1]), let c = v(indices[i + 2]) else { continue }
                    triangles.append(i % 2 == 0 ? (a, b, c) : (b, a, c))
                }
            case .quads:
                var i = 0
                while i + 3 < indices.count {
                    let face = [indices[i], indices[i + 1], indices[i + 2], indices[i + 3]].compactMap(v)
                    BinarySTLWriter.fan(face, into: &triangles)
                    i += 4
                }
            default:
                continue
            }
        }
    }
}

// MARK: - GLB / glTF -> STL

enum GLTFConverter {
    static func binarySTL(fromGLTF url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        var json: [String: Any]
        var glbBin: Data?
        if data.count >= 12, data.prefix(4) == Data("glTF".utf8) {
            var offset = 12
            var jsonData: Data?
            while offset + 8 <= data.count {
                let length = Int(u32(data, offset))
                let type = u32(data, offset + 4)
                let start = offset + 8
                guard start + length <= data.count else { break }
                let chunk = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + length))
                if type == 0x4E4F534A { jsonData = chunk }
                if type == 0x004E4942 { glbBin = chunk }
                offset = start + length
            }
            guard let jsonData, let obj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                throw MeshImportError.invalid("The GLB file has no JSON chunk.")
            }
            json = obj
        } else {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw MeshImportError.invalid("The glTF file is not valid JSON.")
            }
            json = obj
        }

        let baseDir = url.deletingLastPathComponent()
        var buffers: [Data] = []
        for (i, b) in (json["buffers"] as? [[String: Any]] ?? []).enumerated() {
            if let uri = b["uri"] as? String {
                if uri.hasPrefix("data:") {
                    guard let comma = uri.firstIndex(of: ","), let decoded = Data(base64Encoded: String(uri[uri.index(after: comma)...])) else {
                        throw MeshImportError.invalid("Bad glTF data URI buffer.")
                    }
                    buffers.append(decoded)
                } else {
                    let name = uri.removingPercentEncoding ?? uri
                    buffers.append(try Data(contentsOf: baseDir.appendingPathComponent(name)))
                }
            } else if i == 0, let glbBin {
                buffers.append(glbBin)
            } else {
                buffers.append(Data())
            }
        }
        let bufferViews = json["bufferViews"] as? [[String: Any]] ?? []
        let accessors = json["accessors"] as? [[String: Any]] ?? []
        let meshes = json["meshes"] as? [[String: Any]] ?? []
        let nodes = json["nodes"] as? [[String: Any]] ?? []

        func accessorBytes(_ index: Int) throws -> (data: Data, offset: Int, stride: Int, count: Int, componentType: Int) {
            guard index >= 0, index < accessors.count else { throw MeshImportError.invalid("glTF accessor index out of range.") }
            let acc = accessors[index]
            let componentType = acc["componentType"] as? Int ?? 5126
            let type = acc["type"] as? String ?? "SCALAR"
            let count = acc["count"] as? Int ?? 0
            let accOffset = acc["byteOffset"] as? Int ?? 0
            let comps = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16][type] ?? 1
            let compSize = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][componentType] ?? 4
            guard let bvIndex = acc["bufferView"] as? Int, bvIndex < bufferViews.count else {
                return (Data(count: max(0, count * comps * compSize)), 0, comps * compSize, count, componentType)
            }
            let bv = bufferViews[bvIndex]
            let bufferIndex = bv["buffer"] as? Int ?? 0
            guard bufferIndex < buffers.count else { throw MeshImportError.invalid("glTF buffer index out of range.") }
            let stride = bv["byteStride"] as? Int ?? comps * compSize
            let offset = (bv["byteOffset"] as? Int ?? 0) + accOffset
            return (buffers[bufferIndex], offset, stride, count, componentType)
        }

        func positions(_ index: Int) throws -> [SIMD3<Float>] {
            let a = try accessorBytes(index)
            let bytes = [UInt8](a.data)
            var out: [SIMD3<Float>] = []
            for i in 0..<a.count {
                let base = a.offset + i * a.stride
                guard base + 12 <= bytes.count else { break }
                func f(_ o: Int) -> Float {
                    let bits = UInt32(bytes[base + o]) | UInt32(bytes[base + o + 1]) << 8 | UInt32(bytes[base + o + 2]) << 16 | UInt32(bytes[base + o + 3]) << 24
                    return Float(bitPattern: bits)
                }
                out.append(SIMD3(f(0), f(4), f(8)))
            }
            return out
        }

        func indices(_ index: Int) throws -> [Int] {
            let a = try accessorBytes(index)
            let bytes = [UInt8](a.data)
            let size = [5121: 1, 5123: 2, 5125: 4][a.componentType] ?? 4
            var out: [Int] = []
            for i in 0..<a.count {
                let base = a.offset + i * a.stride
                guard base + size <= bytes.count else { break }
                var v = 0
                for k in 0..<size { v |= Int(bytes[base + k]) << (8 * k) }
                out.append(v)
            }
            return out
        }

        var triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []

        func appendMesh(_ meshIndex: Int, transform: simd_float4x4) throws {
            guard meshIndex >= 0, meshIndex < meshes.count else { return }
            for prim in meshes[meshIndex]["primitives"] as? [[String: Any]] ?? [] {
                let mode = prim["mode"] as? Int ?? 4
                guard let attrs = prim["attributes"] as? [String: Any], let posIndex = attrs["POSITION"] as? Int else { continue }
                let pts = try positions(posIndex)
                let idx: [Int]
                if let ii = prim["indices"] as? Int {
                    idx = try indices(ii)
                } else {
                    idx = Array(0..<pts.count)
                }
                func v(_ i: Int) -> SIMD3<Float>? {
                    guard i >= 0, i < pts.count else { return nil }
                    let p = pts[i]
                    let w = transform * SIMD4<Float>(p.x, p.y, p.z, 1)
                    return SIMD3(w.x, w.y, w.z)
                }
                switch mode {
                case 4:
                    var i = 0
                    while i + 2 < idx.count {
                        if let a = v(idx[i]), let b = v(idx[i + 1]), let c = v(idx[i + 2]) { triangles.append((a, b, c)) }
                        i += 3
                    }
                case 5:
                    for i in 0..<max(0, idx.count - 2) {
                        guard let a = v(idx[i]), let b = v(idx[i + 1]), let c = v(idx[i + 2]) else { continue }
                        if a == b || b == c || a == c { continue }
                        triangles.append(i % 2 == 0 ? (a, b, c) : (b, a, c))
                    }
                case 6:
                    for i in 1..<max(1, idx.count - 1) {
                        if let a = v(idx[0]), let b = v(idx[i]), let c = v(idx[i + 1]) { triangles.append((a, b, c)) }
                    }
                default:
                    continue
                }
            }
        }

        func nodeTransform(_ node: [String: Any]) -> simd_float4x4 {
            if let m = node["matrix"] as? [Double], m.count == 16 {
                let f = m.map { Float($0) }
                return simd_float4x4(columns: (
                    SIMD4(f[0], f[1], f[2], f[3]),
                    SIMD4(f[4], f[5], f[6], f[7]),
                    SIMD4(f[8], f[9], f[10], f[11]),
                    SIMD4(f[12], f[13], f[14], f[15])
                ))
            }
            var t = matrix_identity_float4x4
            if let tr = node["translation"] as? [Double], tr.count == 3 {
                t.columns.3 = SIMD4(Float(tr[0]), Float(tr[1]), Float(tr[2]), 1)
            }
            var r = matrix_identity_float4x4
            if let q = node["rotation"] as? [Double], q.count == 4 {
                let quat = simd_quatf(ix: Float(q[0]), iy: Float(q[1]), iz: Float(q[2]), r: Float(q[3]))
                r = simd_float4x4(quat)
            }
            var s = matrix_identity_float4x4
            if let sc = node["scale"] as? [Double], sc.count == 3 {
                s = simd_float4x4(diagonal: SIMD4(Float(sc[0]), Float(sc[1]), Float(sc[2]), 1))
            }
            return t * r * s
        }

        func visit(_ nodeIndex: Int, parent: simd_float4x4, depth: Int) throws {
            guard depth < 256, nodeIndex >= 0, nodeIndex < nodes.count else { return }
            let node = nodes[nodeIndex]
            let world = parent * nodeTransform(node)
            if let meshIndex = node["mesh"] as? Int {
                try appendMesh(meshIndex, transform: world)
            }
            for child in node["children"] as? [Int] ?? [] {
                try visit(child, parent: world, depth: depth + 1)
            }
        }

        if !nodes.isEmpty {
            var roots: [Int] = []
            let scenes = json["scenes"] as? [[String: Any]] ?? []
            let sceneIndex = json["scene"] as? Int ?? 0
            if sceneIndex < scenes.count, let r = scenes[sceneIndex]["nodes"] as? [Int] {
                roots = r
            } else {
                let children = Set(nodes.flatMap { $0["children"] as? [Int] ?? [] })
                roots = nodes.indices.filter { !children.contains($0) }
            }
            for r in roots { try visit(r, parent: matrix_identity_float4x4, depth: 0) }
        } else {
            for i in meshes.indices { try appendMesh(i, transform: matrix_identity_float4x4) }
        }

        guard !triangles.isEmpty else { throw MeshImportError.noTriangles("glTF") }
        return BinarySTLWriter.write(triangles)
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        let s = data.startIndex + offset
        return UInt32(data[s]) | UInt32(data[s + 1]) << 8 | UInt32(data[s + 2]) << 16 | UInt32(data[s + 3]) << 24
    }
}
