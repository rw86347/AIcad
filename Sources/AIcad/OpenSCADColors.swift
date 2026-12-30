import Foundation
import AppKit
import simd

struct STLColor: Equatable, Hashable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1
}

/// STL does not preserve OpenSCAD colors. Render literal color groups separately
/// and transfer their colors to the combined mesh for display.
enum OpenSCADColors {
    struct Group {
        var color: STLColor?
        var statements: [String]
    }

    static let named: [String: Int] = [
        "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF, "orange": 0xFFA500,
        "yellow": 0xFFFF00, "cyan": 0x00FFFF, "magenta": 0xFF00FF, "purple": 0x800080,
        "silver": 0xC0C0C0, "gray": 0x808080, "grey": 0x808080, "white": 0xFFFFFF,
        "black": 0x202020, "gold": 0xFFD700, "steelblue": 0x4682B4, "gainsboro": 0xDCDCDC,
        "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "darkgray": 0xA9A9A9, "darkgrey": 0xA9A9A9,
        "darkorange": 0xFF8C00, "brown": 0xA52A2A, "pink": 0xFFC0CB, "lime": 0x00FF00,
        "teal": 0x008080, "navy": 0x000080, "coral": 0xFF7F50, "tomato": 0xFF6347,
        "dodgerblue": 0x1E90FF, "royalblue": 0x4169E1, "skyblue": 0x87CEEB,
        "forestgreen": 0x228B22, "limegreen": 0x32CD32, "crimson": 0xDC143C,
        "violet": 0xEE82EE, "maroon": 0x800000, "olive": 0x808000, "tan": 0xD2B48C,
        "beige": 0xF5F5DC, "lightsteelblue": 0xB0C4DE, "slategray": 0x708090,
        "dimgray": 0x696969, "darkslategray": 0x2F4F4F, "turquoise": 0x40E0D0,
        "darkred": 0x8B0000, "darkgreen": 0x006400, "darkblue": 0x00008B,
        "orangered": 0xFF4500, "peru": 0xCD853F, "chocolate": 0xD2691E,
        "mediumpurple": 0x9370DB, "deepskyblue": 0x00BFFF, "lightblue": 0xADD8E6
    ]

    static func removingComments(_ source: String) -> String {
        let c = Array(source)
        var out = ""
        var i = 0
        while i < c.count {
            if c[i] == "\"" {
                out.append(c[i]); i += 1
                while i < c.count {
                    let ch = c[i]
                    out.append(ch); i += 1
                    if ch == "\\", i < c.count {
                        out.append(c[i]); i += 1
                    } else if ch == "\"" { break }
                }
            } else if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count && c[i] != "\n" { i += 1 }
            } else if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                i += 2
                while i + 1 < c.count && !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
                i = min(c.count, i + 2)
                out.append(" ")
            } else {
                out.append(c[i]); i += 1
            }
        }
        return out
    }

    static func split(_ source: String) -> [String] {
        let c = Array(source)
        var result: [String] = []
        var start = 0
        var depth = 0
        var i = 0
        func emit(_ end: Int) {
            if start < end {
                let text = String(c[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { result.append(text) }
            }
            start = end
        }
        while i < c.count {
            let ch = c[i]
            if ch == "\"" {
                i += 1
                while i < c.count {
                    if c[i] == "\\" { i += 2; continue }
                    if c[i] == "\"" { i += 1; break }
                    i += 1
                }
                continue
            }
            if ch == "(" || ch == "[" || ch == "{" {
                depth += 1
            } else if ch == ")" || ch == "]" || ch == "}" {
                depth -= 1
                if depth == 0 && ch == "}" {
                    var next = i + 1
                    while next < c.count && c[next].isWhitespace { next += 1 }
                    let rest = String(c[next..<min(c.count, next + 4)])
                    if next < c.count && c[next] == ";" {
                        emit(next + 1)
                        i = next + 1
                        continue
                    }
                    if rest != "else" { emit(i + 1) }
                }
            } else if ch == ";" && depth == 0 {
                emit(i + 1)
            }
            i += 1
        }
        emit(c.count)
        return result
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func isDeclaration(_ text: String) -> Bool {
        matches(text, #"^(use|include)\s*<"#) ||
        matches(text, #"^(module|function)\s+[A-Za-z_$]"#) ||
        matches(text, #"^\$?[A-Za-z_][A-Za-z0-9_]*\s*=(?!=)"#)
    }

    static func parseColor(_ argument: String) -> STLColor? {
        var value = argument.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("c"), let eq = value.firstIndex(of: "=") {
            value = String(value[value.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if value.hasPrefix("\"") {
            let parts = value.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            let name = String(parts[1]).lowercased()
            var color: STLColor?
            if let hex = named[name] {
                color = STLColor(r: Double((hex >> 16) & 255) / 255,
                                 g: Double((hex >> 8) & 255) / 255,
                                 b: Double(hex & 255) / 255)
            } else if name.hasPrefix("#") {
                var hex = String(name.dropFirst())
                if hex.count == 3 { hex = hex.map { String(repeating: String($0), count: 2) }.joined() }
                if hex.count == 6, let n = Int(hex, radix: 16) {
                    color = STLColor(r: Double((n >> 16) & 255) / 255,
                                     g: Double((n >> 8) & 255) / 255,
                                     b: Double(n & 255) / 255)
                }
            }
            guard var color else { return nil }
            if let lastQuote = value.lastIndex(of: "\"") {
                let suffix = value[value.index(after: lastQuote)...]
                for item in suffix.split(separator: ",") {
                    var number = item.trimmingCharacters(in: .whitespacesAndNewlines)
                    if number.hasPrefix("alpha"), let eq = number.firstIndex(of: "=") {
                        number = String(number[number.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if let alpha = Double(number), alpha.isFinite { color.a = min(1, max(0.05, alpha)) }
                }
            }
            return color
        }
        if value.hasPrefix("["), let end = value.firstIndex(of: "]") {
            let inside = value[value.index(after: value.startIndex)..<end]
            let numbers = inside.split(separator: ",").compactMap {
                Double($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if numbers.count >= 3, numbers.allSatisfy({ $0.isFinite }) {
                return STLColor(r: min(1, max(0, numbers[0])),
                                g: min(1, max(0, numbers[1])),
                                b: min(1, max(0, numbers[2])),
                                a: numbers.count > 3 ? min(1, max(0.05, numbers[3])) : 1)
            }
        }
        return nil
    }

    /// Returns separate sources, or an empty array if this model has no supported colors.
    static func sources(for source: String) -> [(color: STLColor?, code: String)] {
        guard source.contains("color") else { return [] }
        let clean = removingComments(source)
        var declarations: [String] = []
        var groups: [Group] = []

        func add(_ statement: String, _ color: STLColor?) {
            if let i = groups.firstIndex(where: { $0.color == color }) {
                groups[i].statements.append(statement)
            } else {
                groups.append(Group(color: color, statements: [statement]))
            }
        }

        func collect(_ statement: String) {
            if let regex = try? NSRegularExpression(pattern: #"^union\s*\(\s*\)\s*\{"#),
               let match = regex.firstMatch(in: statement, range: NSRange(statement.startIndex..., in: statement)),
               let start = Range(match.range, in: statement),
               let end = statement.lastIndex(of: "}") {
                let body = String(statement[start.upperBound..<end])
                for child in split(body) {
                    if matches(child, #"^\$?[A-Za-z_][A-Za-z0-9_]*\s*=(?!=)"#) {
                        // Keep union-local declarations local by wrapping each later statement is unnecessary:
                        // preserve this whole union if it contains declarations.
                    }
                }
                let children = split(body)
                if children.contains(where: { isDeclaration($0) }) {
                    add(statement, nil)
                } else {
                    children.forEach(collect)
                }
                return
            }

            guard let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9_$])color\s*\("#),
                  let match = regex.firstMatch(in: statement, range: NSRange(statement.startIndex..., in: statement)),
                  let range = Range(match.range, in: statement) else {
                add(statement, nil)
                return
            }

            // Only treat a color as the statement's color when preceding calls are transformations.
            let prefix = String(statement[..<range.lowerBound])
            let cleanedPrefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedPrefix.isEmpty && !matches(cleanedPrefix, #"^(translate|rotate|scale|mirror|multmatrix|resize|render)\b"#) {
                add(statement, nil)
                return
            }
            if cleanedPrefix.contains("difference") || cleanedPrefix.contains("intersection") {
                add(statement, nil)
                return
            }

            var depth = 1
            var index = range.upperBound
            var quoted = false
            while index < statement.endIndex && depth > 0 {
                let ch = statement[index]
                if ch == "\"" { quoted.toggle() }
                if !quoted {
                    if ch == "(" { depth += 1 }
                    if ch == ")" { depth -= 1 }
                }
                if depth > 0 { index = statement.index(after: index) }
            }
            let arg = String(statement[range.upperBound..<index])
            add(statement, parseColor(arg))
        }

        for statement in split(clean) {
            if isDeclaration(statement) {
                declarations.append(statement)
            } else {
                collect(statement)
            }
        }
        guard groups.contains(where: { $0.color != nil }), groups.count <= 8 else { return [] }
        let header = declarations.joined(separator: "\n")
        return groups.map { group in
            (color: group.color, code: header + "\n" + group.statements.joined(separator: "\n") + "\n")
        }
    }

    private struct Key: Hashable {
        var x: Int64
        var y: Int64
        var z: Int64
        init(_ v: STLVector) {
            x = Int64((Double(v.x) * 1000).rounded())
            y = Int64((Double(v.y) * 1000).rounded())
            z = Int64((Double(v.z) * 1000).rounded())
        }
    }

    private struct TriangleKey: Hashable {
        var a: Key
        var b: Key
        var c: Key
        init(_ t: STLTriangle) {
            let keys = [Key(t.a), Key(t.b), Key(t.c)].sorted {
                if $0.x != $1.x { return $0.x < $1.x }
                if $0.y != $1.y { return $0.y < $1.y }
                return $0.z < $1.z
            }
            a = keys[0]; b = keys[1]; c = keys[2]
        }
    }

    static func apply(_ components: [(color: STLColor?, mesh: STLMesh)], to mesh: inout STLMesh) {
        var exact: [TriangleKey: Int] = [:]
        var vertices: [Key: [Int]] = [:]
        var entries: [(color: STLColor?, triangle: STLTriangle)] = []

        for component in components {
            for triangle in component.mesh.triangles {
                let index = entries.count
                entries.append((component.color, triangle))
                exact[TriangleKey(triangle)] = index
                for v in [triangle.a, triangle.b, triangle.c] {
                    vertices[Key(v), default: []].append(index)
                }
            }
        }

        func vec(_ v: STLVector) -> SIMD3<Float> { SIMD3<Float>(v.x, v.y, v.z) }
        var colors: [STLColor?] = []
        colors.reserveCapacity(mesh.triangles.count)
        for triangle in mesh.triangles {
            if let i = exact[TriangleKey(triangle)] {
                colors.append(entries[i].color)
                continue
            }
            // Boolean unions can split or retriangulate faces. Compare coplanar neighboring faces.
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
                if score < bestScore {
                    bestScore = score
                    best = i
                }
            }
            colors.append(best.flatMap { entries[$0].color })
        }
        mesh.triangleColors = colors
    }
}
