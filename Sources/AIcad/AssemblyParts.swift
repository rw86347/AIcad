import Foundation
import simd

/// One logical part inside a multi-part assembly (for per-part selection and opacity).
struct AssemblyPartDescriptor: Equatable {
    /// Module / file identifier used to match the part (e.g. "adapter_plate").
    var key: String
    /// Human-readable name shown in the UI (e.g. "Adapter Plate").
    var name: String
    /// The top-level statement that draws this part.
    var statement: String
}

/// Finds the separate parts of an assembly source and tags each triangle of the
/// combined mesh with the part it belongs to, so every part can be its own SceneKit node.
enum AssemblyParts {
    static let builtins: Set<String> = TabSlug.reserved.union([
        "echo", "assert", "children", "group", "roof", "fill", "rands", "concat",
        "cos", "sin", "tan", "acos", "asin", "atan", "atan2", "abs", "sign", "floor", "ceil", "round",
        "sqrt", "pow", "exp", "ln", "log", "min", "max", "len", "norm", "cross", "lookup",
        "str", "chr", "ord", "is_undef", "is_bool", "is_num", "is_string", "is_list", "is_function", "version"
    ])

    static func prettyName(_ key: String) -> String {
        let words = key.split(separator: "_").map { String($0) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return key }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    private struct Split {
        var header: [String]
        var parts: [String]
    }

    private static func splitBody(_ statements: [String]) -> (header: [String], body: [String]) {
        var header: [String] = []
        var body: [String] = []
        for statement in statements {
            if OpenSCADColors.isDeclaration(statement) { header.append(statement) } else { body.append(statement) }
        }
        return (header, body)
    }

    /// Splits an assembly into header declarations and one statement per part.
    private static func split(_ source: String, partsDirectory: URL?) -> Split {
        let clean = OpenSCADColors.removingComments(source)
        var (header, body) = splitBody(OpenSCADColors.split(clean))

        // A tab that only calls a module (assembly();) — look inside that module.
        if body.count == 1, let called = leadingModuleCall(body[0]),
           let found = moduleBody(named: called, in: clean, partsDirectory: partsDirectory, header: header) {
            let inner = splitBody(OpenSCADColors.split(found.body))
            var innerHeader = inner.header
            if found.fromPartsFile {
                innerHeader = innerHeader.map(prefixPartsPath)
            }
            header.append(contentsOf: innerHeader)
            body = inner.body
        }

        var flattened: [String] = []
        for statement in body {
            flattened.append(contentsOf: unwrapUnion(statement))
        }
        return Split(header: header, parts: flattened)
    }

    private static func prefixPartsPath(_ line: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"^(use|include)\s*<([^>/]+\.scad)>"#),
              regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil else { return line }
        return line.replacingOccurrences(of: "<", with: "<parts/")
    }

    /// Returns the parts of an assembly, or an empty array when the source is a single part.
    static func discover(source: String, partsDirectory: URL?) -> [AssemblyPartDescriptor] {
        let statements = split(source, partsDirectory: partsDirectory).parts
        var parts: [AssemblyPartDescriptor] = []
        var unnamed = 0
        for statement in statements {
            let key = partKey(in: statement)
            let name: String
            if let key {
                name = prettyName(key)
            } else {
                unnamed += 1
                name = "Part \(unnamed)"
            }
            parts.append(AssemblyPartDescriptor(key: key ?? "part_\(unnamed)", name: name, statement: statement))
        }
        guard parts.count >= 2, parts.count <= 16 else { return [] }
        var seen: [String: Int] = [:]
        for i in parts.indices {
            let base = parts[i].name
            let count = (seen[base] ?? 0) + 1
            seen[base] = count
            if count > 1 { parts[i].name = "\(base) \(count)" }
        }
        return parts
    }

    /// Header statements needed to render a single part (uses, declarations, module definitions).
    static func headerStatements(source: String, partsDirectory: URL?) -> [String] {
        split(source, partsDirectory: partsDirectory).header
    }

    private static func unwrapUnion(_ statement: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"^(union|group)\s*\(\s*\)\s*\{"#),
              regex.firstMatch(in: statement, range: NSRange(statement.startIndex..., in: statement)) != nil,
              let open = statement.firstIndex(of: "{"), let close = statement.lastIndex(of: "}") else {
            return [statement]
        }
        let inner = String(statement[statement.index(after: open)..<close])
        let children = OpenSCADColors.split(inner)
        if children.contains(where: { OpenSCADColors.isDeclaration($0) }) { return [statement] }
        if children.isEmpty { return [statement] }
        return children.flatMap(unwrapUnion)
    }

    private static func leadingModuleCall(_ statement: String) -> String? {
        let trimmed = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"^([A-Za-z_][A-Za-z0-9_]*)\s*\("#),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let range = Range(match.range(at: 1), in: trimmed) else { return nil }
        let name = String(trimmed[range])
        return builtins.contains(name) ? nil : name
    }

    private static func moduleBody(named name: String, in source: String, partsDirectory: URL?, header: [String]) -> (body: String, fromPartsFile: Bool)? {
        if let body = extractModule(named: name, from: source) { return (body, false) }
        guard let partsDirectory else { return nil }
        var candidates: [URL] = []
        for line in header {
            if let regex = try? NSRegularExpression(pattern: #"(?:use|include)\s*<([^>]+)>"#),
               let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                let file = (String(line[range]) as NSString).lastPathComponent
                candidates.append(partsDirectory.appendingPathComponent(file))
            }
        }
        candidates.append(partsDirectory.appendingPathComponent("\(name).scad"))
        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8),
               let body = extractModule(named: name, from: OpenSCADColors.removingComments(text)) {
                return (body, true)
            }
        }
        return nil
    }

    static func extractModule(named name: String, from source: String) -> String? {
        let pattern = "module\\s+" + NSRegularExpression.escapedPattern(for: name) + "\\s*\\([^)]*\\)\\s*\\{"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let range = Range(match.range, in: source) else { return nil }
        var depth = 1
        var index = range.upperBound
        let start = index
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 { return String(source[start..<index]) }
            }
            index = source.index(after: index)
        }
        return nil
    }

    /// Picks the module or imported file that identifies a part statement.
    static func partKey(in statement: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_$\.])([A-Za-z_][A-Za-z0-9_]*)\s*\("#) {
            let ns = statement as NSString
            for match in regex.matches(in: statement, range: NSRange(location: 0, length: ns.length)) {
                let ident = ns.substring(with: match.range(at: 1))
                if builtins.contains(ident) { continue }
                return ident
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"import\s*\(\s*(?:file\s*=\s*)?"([^"]+)""#),
           let match = regex.firstMatch(in: statement, range: NSRange(statement.startIndex..., in: statement)),
           let range = Range(match.range(at: 1), in: statement) {
            return ((String(statement[range]) as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return nil
    }

    /// The color(...) declared on a part statement, if any.
    static func declaredColor(in statement: String) -> STLColor? {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_$])color\s*\("#),
              let match = regex.firstMatch(in: statement, range: NSRange(statement.startIndex..., in: statement)),
              let range = Range(match.range, in: statement) else { return nil }
        var depth = 1
        var index = range.upperBound
        while index < statement.endIndex && depth > 0 {
            if statement[index] == "(" { depth += 1 }
            if statement[index] == ")" { depth -= 1 }
            if depth > 0 { index = statement.index(after: index) }
        }
        return OpenSCADColors.parseColor(String(statement[range.upperBound..<index]))
    }

    /// Source that renders only one part, keeping every declaration so variables resolve.
    static func partSource(header: [String], part: AssemblyPartDescriptor) -> String {
        header.joined(separator: "\n") + "\n" + part.statement + "\n"
    }

    // MARK: - Triangle tagging

    private struct Key: Hashable {
        var x: Int64, y: Int64, z: Int64
        init(_ v: STLVector) {
            x = Int64((Double(v.x) * 1000).rounded())
            y = Int64((Double(v.y) * 1000).rounded())
            z = Int64((Double(v.z) * 1000).rounded())
        }
    }

    private struct TriangleKey: Hashable {
        var a: Key, b: Key, c: Key
        init(_ t: STLTriangle) {
            let keys = [Key(t.a), Key(t.b), Key(t.c)].sorted {
                if $0.x != $1.x { return $0.x < $1.x }
                if $0.y != $1.y { return $0.y < $1.y }
                return $0.z < $1.z
            }
            a = keys[0]; b = keys[1]; c = keys[2]
        }
    }

    /// Tags each triangle of the combined mesh with the index of the part mesh it came from.
    static func tag(parts componentMeshes: [STLMesh], combined mesh: inout STLMesh) {
        var exact: [TriangleKey: Int] = [:]
        var vertices: [Key: [Int]] = [:]
        var entries: [(part: Int, triangle: STLTriangle)] = []
        for (partIndex, component) in componentMeshes.enumerated() {
            for triangle in component.triangles {
                let index = entries.count
                entries.append((partIndex, triangle))
                if exact[TriangleKey(triangle)] == nil { exact[TriangleKey(triangle)] = index }
                for v in [triangle.a, triangle.b, triangle.c] {
                    vertices[Key(v), default: []].append(index)
                }
            }
        }
        func vec(_ v: STLVector) -> SIMD3<Float> { SIMD3<Float>(v.x, v.y, v.z) }
        var tags: [Int] = []
        tags.reserveCapacity(mesh.triangles.count)
        for triangle in mesh.triangles {
            if let i = exact[TriangleKey(triangle)] {
                tags.append(entries[i].part)
                continue
            }
            let center = (vec(triangle.a) + vec(triangle.b) + vec(triangle.c)) / 3
            let normal = simd_cross(vec(triangle.b) - vec(triangle.a), vec(triangle.c) - vec(triangle.a))
            var candidates: [Int] = []
            for v in [triangle.a, triangle.b, triangle.c] {
                candidates.append(contentsOf: vertices[Key(v)] ?? [])
            }
            var best: Int?
            var bestScore = Float.greatestFiniteMagnitude
            for i in candidates {
                let t = entries[i].triangle
                let n = simd_cross(vec(t.b) - vec(t.a), vec(t.c) - vec(t.a))
                let length = simd_length(n)
                guard length > 0 else { continue }
                let unit = n / length
                let distance = abs(simd_dot(center - vec(t.a), unit))
                let alignment = simd_length(normal) > 0 ? abs(simd_dot(unit, simd_normalize(normal))) : 1
                let otherCenter = (vec(t.a) + vec(t.b) + vec(t.c)) / 3
                let score = distance * 100 + (1 - alignment) * 10 + simd_length(center - otherCenter) * 0.01
                if score < bestScore { bestScore = score; best = i }
            }
            if let best { tags.append(entries[best].part); continue }
            var chosen = 0
            var chosenDistance = Float.greatestFiniteMagnitude
            for (partIndex, component) in componentMeshes.enumerated() where !component.triangles.isEmpty {
                let b = component.bounds
                let inside = center.x >= b.minX - 0.01 && center.x <= b.maxX + 0.01 &&
                    center.y >= b.minY - 0.01 && center.y <= b.maxY + 0.01 &&
                    center.z >= b.minZ - 0.01 && center.z <= b.maxZ + 0.01
                let bc = SIMD3<Float>((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2, (b.minZ + b.maxZ) / 2)
                let d = simd_length(center - bc) + (inside ? 0 : 1_000_000)
                if d < chosenDistance { chosenDistance = d; chosen = partIndex }
            }
            tags.append(chosen)
        }
        mesh.triangleParts = tags
    }

    /// Compiles each discovered part separately and tags the combined mesh. Call off the main actor.
    static func annotate(source: String, mesh: inout STLMesh, binary: String?, assetsDirectory: URL?) async {
        let partsDirectory = assetsDirectory?.deletingLastPathComponent().appendingPathComponent("parts", isDirectory: true)
        let discovered = try? await BackgroundWork.run { () -> ([AssemblyPartDescriptor], [String]) in
            let found = discover(source: source, partsDirectory: partsDirectory)
            guard found.count >= 2 else { return (found, []) }
            return (found, headerStatements(source: source, partsDirectory: partsDirectory))
        }
        guard let discovered else { return }
        let parts = discovered.0
        guard parts.count >= 2 else { return }
        let header = discovered.1
        var meshes: [STLMesh] = []
        var kept: [AssemblyPartDescriptor] = []
        for part in parts {
            if Task.isCancelled { return }
            let code = partSource(header: header, part: part)
            if let result = try? await OpenSCADEngine.compile(scad: code, binary: binary, timeout: 120,
                                                              assetsDirectory: assetsDirectory, preserveColors: true, annotateAssembly: false),
               !result.mesh.triangles.isEmpty {
                meshes.append(result.mesh)
                kept.append(part)
            }
        }
        guard kept.count >= 2 else { return }
        // Keep each part's own closed solid. Tagging the combined union would drop the faces
        // where two parts touch, leaving a hollow cut-out when the neighboring part is see-through.
        mesh.partMeshes = meshes.map { part in
            var m = part
            m.bounds = mesh.bounds
            m.triangleParts = nil
            return m
        }
        tag(parts: meshes, combined: &mesh)
        mesh.partNames = kept.map(\.name)
        mesh.partKeys = kept.map(\.key)
        mesh.partColors = kept.map { declaredColor(in: $0.statement) }
    }
}
