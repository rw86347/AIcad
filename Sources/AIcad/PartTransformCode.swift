import Foundation

/// Locates assembly part statements in the ORIGINAL source (comments kept) and wraps them
/// in an idempotent `// aicad-part-transform:<key>` + multmatrix(...) block.
enum PartTransformCode {
    static let markerPrefix = "// aicad-part-transform:"

    struct Span: Equatable {
        var start: Int
        var end: Int
    }

    static func blankComments(_ c: [Character]) -> [Character] {
        var out = c
        var i = 0
        while i < c.count {
            if c[i] == "\"" {
                i += 1
                while i < c.count {
                    if c[i] == "\\" { i += 2; continue }
                    if c[i] == "\"" { i += 1; break }
                    i += 1
                }
                continue
            }
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "/" {
                while i < c.count && c[i] != "\n" { out[i] = " "; i += 1 }
                continue
            }
            if c[i] == "/", i + 1 < c.count, c[i + 1] == "*" {
                while i < c.count && !(c[i] == "*" && i + 1 < c.count && c[i + 1] == "/") {
                    if c[i] != "\n" { out[i] = " " }
                    i += 1
                }
                if i < c.count { out[i] = " " }
                if i + 1 < c.count { out[i + 1] = " " }
                i += 2
                continue
            }
            i += 1
        }
        return out
    }

    /// Top-level statement spans within `span`, using comment-blanked text for structure.
    static func statementSpans(_ c: [Character], blank: [Character], in span: Span) -> [Span] {
        var result: [Span] = []
        var depth = 0
        var start = span.start
        var i = span.start
        func emit(_ end: Int) {
            var s = start, e = end
            while s < e && c[s].isWhitespace { s += 1 }
            while e > s && c[e - 1].isWhitespace { e -= 1 }
            if s < e { result.append(Span(start: s, end: e)) }
            start = end
        }
        while i < span.end {
            let ch = blank[i]
            if ch == "\"" {
                i += 1
                while i < span.end {
                    if blank[i] == "\\" { i += 2; continue }
                    if blank[i] == "\"" { i += 1; break }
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
                    while next < span.end && blank[next].isWhitespace { next += 1 }
                    if next < span.end && blank[next] == ";" {
                        emit(next + 1)
                        i = next + 1
                        continue
                    }
                    let rest = String(blank[next..<min(span.end, next + 4)])
                    if rest != "else" { emit(i + 1) }
                }
            } else if ch == ";" && depth == 0 {
                emit(i + 1)
            }
            i += 1
        }
        emit(span.end)
        return result
    }

    static func stripped(_ blank: [Character], _ r: Span) -> String {
        String(blank[r.start..<r.end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func leadingIdentifierCall(_ s: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "^([A-Za-z_][A-Za-z0-9_]*)\\s*\\("),
              let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    /// Inside the first top-level brace pair of a statement.
    static func braceBody(of r: Span, blank: [Character]) -> Span? {
        var depth = 0
        var open: Int?
        var i = r.start
        while i < r.end {
            let ch = blank[i]
            if ch == "\"" {
                i += 1
                while i < r.end {
                    if blank[i] == "\\" { i += 2; continue }
                    if blank[i] == "\"" { break }
                    i += 1
                }
            } else if ch == "{" {
                if open == nil { open = i }
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0, let o = open { return Span(start: o + 1, end: i) }
            }
            i += 1
        }
        return nil
    }

    static func moduleBody(named name: String, blank: [Character]) -> Span? {
        let s = String(blank)
        let pattern = "module\\s+" + NSRegularExpression.escapedPattern(for: name) + "\\s*\\([^)]*\\)\\s*\\{"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let rr = Range(m.range, in: s) else { return nil }
        let open = s.distance(from: s.startIndex, to: rr.upperBound) - 1
        var depth = 1
        var i = open + 1
        while i < blank.count {
            if blank[i] == "{" { depth += 1 }
            if blank[i] == "}" {
                depth -= 1
                if depth == 0 { return Span(start: open + 1, end: i) }
            }
            i += 1
        }
        return nil
    }

    static func unwrapUnion(_ r: Span, c: [Character], blank: [Character]) -> [Span] {
        let s = stripped(blank, r)
        guard let regex = try? NSRegularExpression(pattern: "^(union|group)\\s*\\(\\s*\\)\\s*\\{"),
              regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil,
              let inner = braceBody(of: r, blank: blank) else { return [r] }
        let children = statementSpans(c, blank: blank, in: inner)
        if children.contains(where: { OpenSCADColors.isDeclaration(stripped(blank, $0)) }) { return [r] }
        if children.isEmpty { return [r] }
        return children.flatMap { unwrapUnion($0, c: c, blank: blank) }
    }

    /// Part statement spans in source order, mirroring AssemblyParts.discover for sources whose
    /// parts live in this file (top level, inside union/group, or inside a module defined here).
    static func partSpans(source: String) -> (spans: [Span], chars: [Character], blank: [Character]) {
        let c = Array(source)
        let blank = blankComments(c)
        let all = Span(start: 0, end: c.count)
        let ranges = statementSpans(c, blank: blank, in: all)
        var body = ranges.filter { !OpenSCADColors.isDeclaration(stripped(blank, $0)) }
        if body.count == 1, let called = leadingIdentifierCall(stripped(blank, body[0])),
           !AssemblyParts.builtins.contains(called),
           let inner = moduleBody(named: called, blank: blank) {
            body = statementSpans(c, blank: blank, in: inner).filter { !OpenSCADColors.isDeclaration(stripped(blank, $0)) }
        }
        var flat: [Span] = []
        for r in body { flat.append(contentsOf: unwrapUnion(r, c: c, blank: blank)) }
        return (flat, c, blank)
    }

    /// If the source only calls a module defined in a parts/ file, returns that module name and file.
    static func externalModuleFile(source: String, partsDirectory: URL?) -> (name: String, url: URL)? {
        guard let partsDirectory else { return nil }
        let clean = OpenSCADColors.removingComments(source)
        let statements = OpenSCADColors.split(clean)
        let body = statements.filter { !OpenSCADColors.isDeclaration($0) }
        guard body.count == 1,
              let called = leadingIdentifierCall(body[0].trimmingCharacters(in: .whitespacesAndNewlines)),
              !AssemblyParts.builtins.contains(called),
              AssemblyParts.extractModule(named: called, from: clean) == nil else { return nil }
        var candidates: [URL] = []
        for line in statements {
            if let regex = try? NSRegularExpression(pattern: "(?:use|include)\\s*<([^>]+)>"),
               let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let r = Range(m.range(at: 1), in: line) {
                candidates.append(partsDirectory.appendingPathComponent((String(line[r]) as NSString).lastPathComponent))
            }
        }
        candidates.append(partsDirectory.appendingPathComponent("\(called).scad"))
        for url in candidates {
            if let t = try? String(contentsOf: url, encoding: .utf8),
               AssemblyParts.extractModule(named: called, from: OpenSCADColors.removingComments(t)) != nil {
                return (called, url)
            }
        }
        return nil
    }

    struct Wrapper {
        var outer: Span
        var inner: Span
        var matrix: Affine4
    }

    static func existingWrapper(at r: Span, c: [Character], blank: [Character]) -> Wrapper? {
        guard stripped(blank, r).hasPrefix("multmatrix") else { return nil }
        // The statement span may begin at its own marker comment (comments are not whitespace).
        if String(c[r.start..<r.end]).hasPrefix(markerPrefix) {
            guard let body = braceBody(of: r, blank: blank) else { return nil }
            let head = String(c[r.start..<body.start])
            var matrix = Affine4.identity
            if let mr = head.range(of: "matrix=") {
                let nums = head[mr.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\n" }).prefix(16).compactMap { Double($0) }
                if nums.count == 16 { matrix = Affine4(m: nums) }
            }
            var s0 = body.start
            while s0 < body.end && c[s0].isWhitespace { s0 += 1 }
            var e0 = body.end
            while e0 > s0 && c[e0 - 1].isWhitespace { e0 -= 1 }
            return Wrapper(outer: r, inner: Span(start: s0, end: max(s0, e0)), matrix: matrix)
        }
        var lineStart = r.start
        while lineStart > 0 && c[lineStart - 1] != "\n" { lineStart -= 1 }
        var searchStart = lineStart
        if !String(c[lineStart..<r.start]).contains(markerPrefix) {
            guard lineStart > 0 else { return nil }
            var prevEnd = lineStart - 1
            while prevEnd > 0 && c[prevEnd - 1].isWhitespace { prevEnd -= 1 }
            var prevStart = prevEnd
            while prevStart > 0 && c[prevStart - 1] != "\n" { prevStart -= 1 }
            guard prevStart < prevEnd else { return nil }
            searchStart = prevStart
        }
        let markerText = String(c[searchStart..<r.start])
        guard let markerRange = markerText.range(of: markerPrefix) else { return nil }
        let markerOffset = searchStart + markerText.distance(from: markerText.startIndex, to: markerRange.lowerBound)
        var matrix = Affine4.identity
        if let mr = markerText.range(of: "matrix=") {
            let nums = markerText[mr.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\n" }).prefix(16).compactMap { Double($0) }
            if nums.count == 16 { matrix = Affine4(m: nums) }
        }
        guard let body = braceBody(of: r, blank: blank) else { return nil }
        // Skip whitespace and the marker comment so the inner range starts at the original statement.
        var s0 = body.start
        while s0 < body.end {
            if c[s0].isWhitespace { s0 += 1; continue }
            if c[s0] == "/", s0 + 1 < body.end, c[s0 + 1] == "/" {
                while s0 < body.end && c[s0] != "\n" { s0 += 1 }
                continue
            }
            if c[s0] == "/", s0 + 1 < body.end, c[s0 + 1] == "*" {
                s0 += 2
                while s0 + 1 < body.end && !(c[s0] == "*" && c[s0 + 1] == "/") { s0 += 1 }
                s0 = min(body.end, s0 + 2)
                continue
            }
            break
        }
        var e0 = body.end
        while e0 > s0 && c[e0 - 1].isWhitespace { e0 -= 1 }
        let inner = Span(start: s0, end: max(s0, e0))
        return Wrapper(outer: Span(start: markerOffset, end: r.end), inner: inner, matrix: matrix)
    }

    static func marker(key: String, matrix: Affine4) -> String {
        markerPrefix + key + " matrix=" + matrix.m.map { String(format: "%.12g", $0) }.joined(separator: " ")
    }

    /// Wraps part `index` so the rendered result equals `delta` applied to the current mesh.
    /// `index` nil wraps every geometry statement (single-part tab).
    static func applying(delta: Affine4, toPartAt index: Int?, key: String, source: String) -> String? {
        var (spans, c, blank) = partSpans(source: source)
        if index == nil {
            // Single-part tab: wrap all geometry statements as one block.
            guard !spans.isEmpty else { return nil }
            let whole = Span(start: spans.first!.start, end: spans.last!.end)
            spans = [whole]
        }
        let i = index ?? 0
        guard i >= 0, i < spans.count else { return nil }
        let r = spans[i]
        var composed = delta
        var replace = r
        var innerText = String(c[r.start..<r.end])
        if index == nil, spans.count == 1, let w = existingWrapper(at: r, c: c, blank: blank) {
            composed = delta * w.matrix
            replace = w.outer
            innerText = String(c[w.inner.start..<w.inner.end])
        } else if let w = existingWrapper(at: r, c: c, blank: blank) {
            composed = delta * w.matrix
            replace = w.outer
            innerText = String(c[w.inner.start..<w.inner.end])
        }
        var lineStart = replace.start
        while lineStart > 0 && c[lineStart - 1] != "\n" { lineStart -= 1 }
        let indent = String(c[lineStart..<replace.start].prefix(while: { $0 == " " || $0 == "\t" }))
        let replacement: String
        if composed.isIdentity {
            replacement = innerText
        } else {
            replacement = marker(key: key, matrix: composed) + "\n" + indent + composed.multmatrixCall() + " {\n"
                + indent + "    " + innerText + "\n" + indent + "}"
        }
        var out = c
        out.replaceSubrange(replace.start..<replace.end, with: Array(replacement))
        return String(out)
    }
}
