import Foundation
import Compression
import simd

enum ThreeMFParserError: LocalizedError {
    case invalidArchive
    case missingModel
    case decompressionFailed
    case invalidXML(String)
    case noTriangles

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "Invalid 3MF ZIP archive."
        case .missingModel: return "3MF archive does not contain 3D/3dmodel.model."
        case .decompressionFailed: return "Could not decompress 3MF model entry."
        case .invalidXML(let msg): return "Could not parse 3MF XML: \(msg)"
        case .noTriangles: return "3MF model contains no triangles."
        }
    }
}

/// Pure-Swift, background-safe 3MF archive and multi-color mesh parser.
/// Supports `<basematerials>`, `<m:colorgroup>`, object-level `pid`/`pindex`,
/// per-triangle `pid`/`p1`, `<components>`, and `<build>` affine transforms.
enum ThreeMFParser {

    /// Parses a `.3mf` ZIP archive into an `STLMesh` with per-triangle colors preserved.
    static func parse(_ data: Data) throws -> STLMesh {
        let xmlData = try extractModelXML(from: data)
        return try parseModelXML(xmlData)
    }

    /// Parses raw `3D/3dmodel.model` XML data into an `STLMesh`.
    static func parseModelXML(_ xmlData: Data) throws -> STLMesh {
        let delegate = ModelXMLDelegate()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        guard parser.parse() else {
            let msg = parser.parserError?.localizedDescription ?? "Unknown XML error"
            throw ThreeMFParserError.invalidXML(msg)
        }
        return try delegate.buildMesh()
    }

    /// Extracts `3D/3dmodel.model` (or the first `.model` entry) from a ZIP archive in memory.
    static func extractModelXML(from data: Data) throws -> Data {
        let count = data.count
        guard count >= 22 else { throw ThreeMFParserError.invalidArchive }

        // Locate End of Central Directory (signature 0x06054b50) within trailing 65KB.
        let searchStart = max(0, count - 65557)
        var eocdOffset = -1
        for i in stride(from: count - 22, through: searchStart, by: -1) {
            if readUInt32(data, i) == 0x0605_4b50 {
                eocdOffset = i
                break
            }
        }
        guard eocdOffset >= 0 else { throw ThreeMFParserError.invalidArchive }

        let totalEntries = Int(readUInt16(data, eocdOffset + 10))
        let cdOffset = Int(readUInt32(data, eocdOffset + 16))
        guard cdOffset >= 0, cdOffset < count else { throw ThreeMFParserError.invalidArchive }

        struct Entry {
            var name: String
            var compressionMethod: UInt16
            var compressedSize: Int
            var uncompressedSize: Int
            var localHeaderOffset: Int
        }

        var entries: [Entry] = []
        var cursor = cdOffset
        for _ in 0..<totalEntries {
            guard cursor + 46 <= count, readUInt32(data, cursor) == 0x0201_4b50 else { break }
            let method = readUInt16(data, cursor + 10)
            let compSize = Int(readUInt32(data, cursor + 20))
            let uncompSize = Int(readUInt32(data, cursor + 24))
            let nameLen = Int(readUInt16(data, cursor + 28))
            let extraLen = Int(readUInt16(data, cursor + 30))
            let commentLen = Int(readUInt16(data, cursor + 32))
            let localOff = Int(readUInt32(data, cursor + 42))
            guard cursor + 46 + nameLen <= count else { break }
            let nameData = data.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8) ?? ""
            entries.append(Entry(
                name: name,
                compressionMethod: method,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOff
            ))
            cursor += 46 + nameLen + extraLen + commentLen
        }

        guard let target = entries.first(where: { $0.name.lowercased() == "3d/3dmodel.model" })
                ?? entries.first(where: { $0.name.lowercased().hasSuffix(".model") }) else {
            throw ThreeMFParserError.missingModel
        }

        let lh = target.localHeaderOffset
        guard lh + 30 <= count, readUInt32(data, lh) == 0x0403_4b50 else {
            throw ThreeMFParserError.invalidArchive
        }
        let lhNameLen = Int(readUInt16(data, lh + 26))
        let lhExtraLen = Int(readUInt16(data, lh + 28))
        let payloadStart = lh + 30 + lhNameLen + lhExtraLen
        let payloadEnd = payloadStart + target.compressedSize
        guard payloadStart >= 0, payloadEnd <= count else {
            throw ThreeMFParserError.invalidArchive
        }

        let compressed = data.subdata(in: payloadStart..<payloadEnd)
        if target.compressionMethod == 0 {
            return compressed
        } else if target.compressionMethod == 8 {
            return try inflateRawDeflate(compressed, expectedSize: target.uncompressedSize)
        } else {
            throw ThreeMFParserError.decompressionFailed
        }
    }

    /// Creates a minimal valid uncompressed `.3mf` ZIP archive containing `3D/3dmodel.model`.
    static func makeArchive(modelXML: String) -> Data {
        let nameBytes = Array("3D/3dmodel.model".utf8)
        let payload = Data(modelXML.utf8)
        let crc = crc32(payload)
        var out = Data()

        // Local file header
        appendUInt32(&out, 0x0403_4b50)
        appendUInt16(&out, 20) // version needed
        appendUInt16(&out, 0)  // flags
        appendUInt16(&out, 0)  // method: stored
        appendUInt16(&out, 0)  // mod time
        appendUInt16(&out, 0)  // mod date
        appendUInt32(&out, crc)
        appendUInt32(&out, UInt32(payload.count))
        appendUInt32(&out, UInt32(payload.count))
        appendUInt16(&out, UInt16(nameBytes.count))
        appendUInt16(&out, 0)  // extra len
        out.append(contentsOf: nameBytes)
        out.append(payload)

        let cdOffset = UInt32(out.count)

        // Central directory header
        appendUInt32(&out, 0x0201_4b50)
        appendUInt16(&out, 20) // version made by
        appendUInt16(&out, 20) // version needed
        appendUInt16(&out, 0)  // flags
        appendUInt16(&out, 0)  // method: stored
        appendUInt16(&out, 0)  // mod time
        appendUInt16(&out, 0)  // mod date
        appendUInt32(&out, crc)
        appendUInt32(&out, UInt32(payload.count))
        appendUInt32(&out, UInt32(payload.count))
        appendUInt16(&out, UInt16(nameBytes.count))
        appendUInt16(&out, 0)  // extra len
        appendUInt16(&out, 0)  // comment len
        appendUInt16(&out, 0)  // disk start
        appendUInt16(&out, 0)  // internal attr
        appendUInt32(&out, 0)  // external attr
        appendUInt32(&out, 0)  // local header offset
        out.append(contentsOf: nameBytes)

        let cdSize = UInt32(out.count) - cdOffset

        // End of central directory
        appendUInt32(&out, 0x0605_4b50)
        appendUInt16(&out, 0) // disk num
        appendUInt16(&out, 0) // cd disk
        appendUInt16(&out, 1) // entries on disk
        appendUInt16(&out, 1) // total entries
        appendUInt32(&out, cdSize)
        appendUInt32(&out, cdOffset)
        appendUInt16(&out, 0) // comment len
        return out
    }

    // MARK: - Helpers

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        let initialCap = max(expectedSize, compressed.count * 4, 4096)
        var dstSize = initialCap
        for _ in 0..<4 {
            var out = Data(count: dstSize)
            let decoded: Int = out.withUnsafeMutableBytes { dstBuf in
                compressed.withUnsafeBytes { srcBuf in
                    guard let dstPtr = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                          let srcPtr = srcBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(
                        dstPtr, dstSize,
                        srcPtr, compressed.count,
                        nil,
                        COMPRESSION_ZLIB
                    )
                }
            }
            if decoded > 0 && decoded < dstSize {
                out.count = decoded
                return out
            }
            if decoded == dstSize && expectedSize > 0 && decoded == expectedSize {
                return out
            }
            dstSize *= 2
        }
        throw ThreeMFParserError.decompressionFailed
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return UInt32(data[i])
            | (UInt32(data[i + 1]) << 8)
            | (UInt32(data[i + 2]) << 16)
            | (UInt32(data[i + 3]) << 24)
    }

    private static func appendUInt16(_ data: inout Data, _ v: UInt16) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendUInt32(_ data: inout Data, _ v: UInt32) {
        data.append(UInt8(v & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF))
        data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 24) & 0xFF))
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
            }
        }
        return ~crc
    }

    static func parseHexColor(_ raw: String?) -> STLColor? {
        guard var hex = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !hex.isEmpty else { return nil }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8, let val = UInt64(hex, radix: 16) else { return nil }
        if hex.count == 6 {
            let r = Double((val >> 16) & 0xFF) / 255.0
            let g = Double((val >> 8) & 0xFF) / 255.0
            let b = Double(val & 0xFF) / 255.0
            return STLColor(r: r, g: g, b: b, a: 1.0)
        } else {
            let r = Double((val >> 24) & 0xFF) / 255.0
            let g = Double((val >> 16) & 0xFF) / 255.0
            let b = Double((val >> 8) & 0xFF) / 255.0
            let a = Double(val & 0xFF) / 255.0
            return STLColor(r: r, g: g, b: b, a: a)
        }
    }

    /// Parses a 3MF 12-number affine transform string into a 4x4 matrix.
    static func parseTransform(_ raw: String?) -> simd_float4x4 {
        guard let raw else { return matrix_identity_float4x4 }
        let nums = raw.split(whereSeparator: { $0.isWhitespace }).compactMap { Float($0) }
        guard nums.count == 12 else { return matrix_identity_float4x4 }
        // 3MF spec: [m00 m01 m02 m10 m11 m12 m20 m21 m22 m30 m31 m32]
        // Row-vector convention: [x y z 1] * M
        // x' = x*m00 + y*m10 + z*m20 + m30
        // y' = x*m01 + y*m11 + z*m21 + m31
        // z' = x*m02 + y*m12 + z*m22 + m32
        return simd_float4x4(columns: (
            SIMD4<Float>(nums[0], nums[1], nums[2], 0),
            SIMD4<Float>(nums[3], nums[4], nums[5], 0),
            SIMD4<Float>(nums[6], nums[7], nums[8], 0),
            SIMD4<Float>(nums[9], nums[10], nums[11], 1)
        ))
    }

    // MARK: - XML Delegate

    private final class ModelXMLDelegate: NSObject, XMLParserDelegate {
        struct RawTriangle {
            var v1: Int
            var v2: Int
            var v3: Int
            var pid: String?
            var p1: Int?
        }

        struct ComponentRef {
            var objectID: String
            var transform: simd_float4x4
        }

        struct ModelObject {
            var id: String
            var pid: String?
            var pindex: Int?
            var vertices: [SIMD3<Float>] = []
            var triangles: [RawTriangle] = []
            var components: [ComponentRef] = []
        }

        struct BuildItem {
            var objectID: String
            var transform: simd_float4x4
        }

        var colorResources: [String: [STLColor?]] = [:]
        var objects: [String: ModelObject] = [:]
        var objectOrder: [String] = []
        var buildItems: [BuildItem] = []

        private var activeResourceID: String?
        private var activeObject: ModelObject?

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()

            switch local {
            case "basematerials", "colorgroup":
                if let id = attributeDict["id"] {
                    activeResourceID = id
                    colorResources[id] = []
                }

            case "base":
                if let rid = activeResourceID {
                    colorResources[rid, default: []].append(ThreeMFParser.parseHexColor(attributeDict["displaycolor"]))
                }

            case "color":
                if let rid = activeResourceID {
                    colorResources[rid, default: []].append(ThreeMFParser.parseHexColor(attributeDict["color"]))
                }

            case "object":
                if let id = attributeDict["id"] {
                    activeObject = ModelObject(
                        id: id,
                        pid: attributeDict["pid"],
                        pindex: attributeDict["pindex"].flatMap(Int.init)
                    )
                }

            case "vertex":
                if activeObject != nil,
                   let x = attributeDict["x"].flatMap(Float.init),
                   let y = attributeDict["y"].flatMap(Float.init),
                   let z = attributeDict["z"].flatMap(Float.init) {
                    activeObject?.vertices.append(SIMD3<Float>(x, y, z))
                }

            case "triangle":
                if activeObject != nil,
                   let v1 = attributeDict["v1"].flatMap(Int.init),
                   let v2 = attributeDict["v2"].flatMap(Int.init),
                   let v3 = attributeDict["v3"].flatMap(Int.init) {
                    activeObject?.triangles.append(RawTriangle(
                        v1: v1, v2: v2, v3: v3,
                        pid: attributeDict["pid"],
                        p1: attributeDict["p1"].flatMap(Int.init)
                    ))
                }

            case "component":
                if activeObject != nil, let oid = attributeDict["objectid"] {
                    activeObject?.components.append(ComponentRef(
                        objectID: oid,
                        transform: ThreeMFParser.parseTransform(attributeDict["transform"])
                    ))
                }

            case "item":
                if let oid = attributeDict["objectid"] {
                    buildItems.append(BuildItem(
                        objectID: oid,
                        transform: ThreeMFParser.parseTransform(attributeDict["transform"])
                    ))
                }

            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            switch local {
            case "basematerials", "colorgroup":
                activeResourceID = nil
            case "object":
                if let obj = activeObject {
                    objects[obj.id] = obj
                    objectOrder.append(obj.id)
                    activeObject = nil
                }
            default:
                break
            }
        }

        private func lookupColor(pid: String?, index: Int?) -> STLColor? {
            guard let pid, let index, index >= 0, let palette = colorResources[pid], index < palette.count else {
                return nil
            }
            return palette[index]
        }

        func buildMesh() throws -> STLMesh {
            var triangles: [STLTriangle] = []
            var colors: [STLColor?] = []
            var hasAnyColor = false
            var minX = Float.greatestFiniteMagnitude
            var minY = Float.greatestFiniteMagnitude
            var minZ = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            var maxZ = -Float.greatestFiniteMagnitude

            func emitObject(_ id: String, transform: simd_float4x4, inheritedPID: String?, inheritedPIndex: Int?, depth: Int) {
                guard depth < 32, let obj = objects[id] else { return }
                let effPID = obj.pid ?? inheritedPID
                let effPIndex = obj.pindex ?? inheritedPIndex

                if !obj.triangles.isEmpty {
                    let transformedVerts = obj.vertices.map { v -> STLVector in
                        let p = transform * SIMD4<Float>(v.x, v.y, v.z, 1)
                        return STLVector(x: p.x, y: p.y, z: p.z)
                    }
                    for raw in obj.triangles {
                        guard raw.v1 >= 0, raw.v1 < transformedVerts.count,
                              raw.v2 >= 0, raw.v2 < transformedVerts.count,
                              raw.v3 >= 0, raw.v3 < transformedVerts.count else { continue }
                        let a = transformedVerts[raw.v1]
                        let b = transformedVerts[raw.v2]
                        let c = transformedVerts[raw.v3]
                        let av = SIMD3<Float>(a.x, a.y, a.z)
                        let bv = SIMD3<Float>(b.x, b.y, b.z)
                        let cv = SIMD3<Float>(c.x, c.y, c.z)
                        let cross = simd_cross(bv - av, cv - av)
                        let len = simd_length(cross)
                        let normal = len > 1e-7
                            ? STLVector(x: cross.x / len, y: cross.y / len, z: cross.z / len)
                            : STLVector(x: 0, y: 0, z: 1)

                        let triPID = raw.pid ?? effPID
                        let triIndex = raw.p1 ?? (raw.pid == nil ? effPIndex : 0)
                        let col = lookupColor(pid: triPID, index: triIndex)
                        if col != nil { hasAnyColor = true }

                        triangles.append(STLTriangle(normal: normal, a: a, b: b, c: c))
                        colors.append(col)

                        for v in [a, b, c] {
                            if v.x < minX { minX = v.x }
                            if v.y < minY { minY = v.y }
                            if v.z < minZ { minZ = v.z }
                            if v.x > maxX { maxX = v.x }
                            if v.y > maxY { maxY = v.y }
                            if v.z > maxZ { maxZ = v.z }
                        }
                    }
                }

                for comp in obj.components {
                    emitObject(comp.objectID,
                               transform: simd_mul(transform, comp.transform),
                               inheritedPID: effPID,
                               inheritedPIndex: effPIndex,
                               depth: depth + 1)
                }
            }

            if !buildItems.isEmpty {
                for item in buildItems {
                    emitObject(item.objectID, transform: item.transform, inheritedPID: nil, inheritedPIndex: nil, depth: 0)
                }
            } else {
                for id in objectOrder {
                    emitObject(id, transform: matrix_identity_float4x4, inheritedPID: nil, inheritedPIndex: nil, depth: 0)
                }
            }

            guard !triangles.isEmpty else { throw ThreeMFParserError.noTriangles }
            let bounds = STLBounds(minX: minX, minY: minY, minZ: minZ, maxX: maxX, maxY: maxY, maxZ: maxZ)
            return STLMesh(
                triangles: triangles,
                bounds: bounds,
                format: .threeMF,
                triangleColors: hasAnyColor ? colors : nil
            )
        }
    }
}
