import Foundation
import simd

// MARK: - Fit-Test Report Models

enum FitTestStatus: String, Codable, Sendable {
    case pass
    case fail
    case warn
}

struct FitTestAssertion: Sendable {
    var id: String
    var datum: String
    var title: String
    var status: FitTestStatus
    var measured: String
    var limit: String
    var detail: String
    var remediation: String?

    func jsonObject() -> [String: Any] {
        var o: [String: Any] = [
            "id": id,
            "datum": datum,
            "title": title,
            "status": status.rawValue,
            "measured": measured,
            "limit": limit,
            "detail": detail
        ]
        if let remediation { o["remediation"] = remediation }
        return o
    }
}

struct ClockingRecommendation: Sendable {
    var currentAngleDeg: Double
    var currentMinCenterDistMm: Double
    var optimalAngleDeg: Double
    var optimalMinCenterDistMm: Double

    var improvementMm: Double { optimalMinCenterDistMm - currentMinCenterDistMm }

    func jsonObject() -> [String: Any] {
        func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }
        return [
            "currentAngleDeg": r2(currentAngleDeg),
            "currentMinCenterDistMm": r2(currentMinCenterDistMm),
            "optimalAngleDeg": r2(optimalAngleDeg),
            "optimalMinCenterDistMm": r2(optimalMinCenterDistMm),
            "improvementMm": r2(improvementMm)
        ]
    }
}

struct FitTestReport: Sendable {
    var overallPass: Bool
    var datumAPass: Bool
    var datumBPass: Bool
    var datumCPass: Bool
    var blockingCenteringFailure: Bool
    var plateName: String
    var partAName: String
    var partBName: String
    var plateThicknessMm: Double
    var clocking: ClockingRecommendation?
    var assertions: [FitTestAssertion]
    var computeMilliseconds: Double
    var manufacturingProcess: String = "auto"

    var passCount: Int { assertions.filter { $0.status == .pass }.count }
    var failCount: Int { assertions.filter { $0.status == .fail }.count }
    var warnCount: Int { assertions.filter { $0.status == .warn }.count }

    var summaryLine: String {
        let badge = overallPass ? "PASS" : "FAIL"
        return "Fit-Test \(badge): \(passCount)/\(assertions.count) passed (\(failCount) failed) — \(partAName) + \(plateName) + \(partBName)"
    }

    func jsonObject() -> [String: Any] {
        var o: [String: Any] = [
            "ok": true,
            "overallPass": overallPass,
            "datumAPass": datumAPass,
            "datumBPass": datumBPass,
            "datumCPass": datumCPass,
            "blockingCenteringFailure": blockingCenteringFailure,
            "plateName": plateName,
            "partAName": partAName,
            "partBName": partBName,
            "plateThicknessMm": (plateThicknessMm * 1000).rounded() / 1000,
            "passCount": passCount,
            "failCount": failCount,
            "warnCount": warnCount,
            "totalCount": assertions.count,
            "summaryLine": summaryLine,
            "computeMs": (computeMilliseconds * 100).rounded() / 100,
            "manufacturingProcess": manufacturingProcess,
            "assertions": assertions.map { $0.jsonObject() }
        ]
        if let clocking { o["clocking"] = clocking.jsonObject() }
        return o
    }

    /// Structured engineering feedback for AI self-correction or user display.
    func contextText() -> String {
        var lines: [String] = []
        lines.append("=== CAD Fit-Test Report (\(overallPass ? "ALL PASS" : "FAILURES DETECTED")) ===")
        lines.append("Assembly: \(partAName) + \(plateName) (\(MeshContactReport.f2(plateThicknessMm)) mm) + \(partBName)")
        lines.append("Datums: Datum A (Flush Faces) = \(datumAPass ? "PASS" : "FAIL"), Datum B (Coaxial Centering) = \(datumBPass ? "PASS" : "FAIL"), Datum C (Bolts/Heads/Edge/Web) = \(datumCPass ? "PASS" : "FAIL")")
        if blockingCenteringFailure {
            lines.append("BLOCKING FAILURE: Datum B (Coaxial Centering) FAILED. Fix centering (< 0.05 mm) FIRST before trusting bolt touch patterns!")
        }
        if let c = clocking {
            lines.append(String(format: "Clocking Optimizer: current min cross-pattern hole center distance = %.2f mm; optimal rotation = %.1f° (min center distance = %.2f mm).",
                                c.currentMinCenterDistMm, c.optimalAngleDeg, c.optimalMinCenterDistMm))
        }
        for a in assertions {
            let tag = a.status.rawValue.uppercased()
            lines.append("[\(tag)] \(a.datum) · \(a.title): measured \(a.measured) (limit \(a.limit)) — \(a.detail)")
            if let rem = a.remediation, a.status != .pass {
                lines.append("  -> FIX: \(rem)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - ISO 273 / ISO 4762 Metric Fastener Table

struct FastenerSpec: Sendable, Equatable {
    var name: String
    var nominalDiameterMm: Double
    var tapDrillMm: Double
    var clearanceCloseMm: Double
    var clearanceNormalMm: Double
    var shcsHeadDiameterMm: Double
    var shcsHeadHeightMm: Double
    var hexNutAcrossCornersMm: Double
    var hexNutHeightMm: Double

    static let standardMetric: [FastenerSpec] = [
        FastenerSpec(name: "M2",   nominalDiameterMm: 2.0,  tapDrillMm: 1.6,  clearanceCloseMm: 2.2,  clearanceNormalMm: 2.4,  shcsHeadDiameterMm: 3.8,  shcsHeadHeightMm: 2.0,  hexNutAcrossCornersMm: 4.3,  hexNutHeightMm: 1.6),
        FastenerSpec(name: "M2.5", nominalDiameterMm: 2.5,  tapDrillMm: 2.05, clearanceCloseMm: 2.7,  clearanceNormalMm: 2.9,  shcsHeadDiameterMm: 4.5,  shcsHeadHeightMm: 2.5,  hexNutAcrossCornersMm: 5.5,  hexNutHeightMm: 2.0),
        FastenerSpec(name: "M3",   nominalDiameterMm: 3.0,  tapDrillMm: 2.5,  clearanceCloseMm: 3.2,  clearanceNormalMm: 3.4,  shcsHeadDiameterMm: 5.5,  shcsHeadHeightMm: 3.0,  hexNutAcrossCornersMm: 6.4,  hexNutHeightMm: 2.4),
        FastenerSpec(name: "M4",   nominalDiameterMm: 4.0,  tapDrillMm: 3.3,  clearanceCloseMm: 4.3,  clearanceNormalMm: 4.5,  shcsHeadDiameterMm: 7.0,  shcsHeadHeightMm: 4.0,  hexNutAcrossCornersMm: 7.7,  hexNutHeightMm: 3.2),
        FastenerSpec(name: "M5",   nominalDiameterMm: 5.0,  tapDrillMm: 4.2,  clearanceCloseMm: 5.3,  clearanceNormalMm: 5.5,  shcsHeadDiameterMm: 8.5,  shcsHeadHeightMm: 5.0,  hexNutAcrossCornersMm: 9.2,  hexNutHeightMm: 4.7),
        FastenerSpec(name: "M6",   nominalDiameterMm: 6.0,  tapDrillMm: 5.0,  clearanceCloseMm: 6.4,  clearanceNormalMm: 6.6,  shcsHeadDiameterMm: 10.0, shcsHeadHeightMm: 6.0,  hexNutAcrossCornersMm: 11.1, hexNutHeightMm: 5.2),
        FastenerSpec(name: "M8",   nominalDiameterMm: 8.0,  tapDrillMm: 6.8,  clearanceCloseMm: 8.4,  clearanceNormalMm: 9.0,  shcsHeadDiameterMm: 13.0, shcsHeadHeightMm: 8.0,  hexNutAcrossCornersMm: 14.4, hexNutHeightMm: 6.8),
        FastenerSpec(name: "M10",  nominalDiameterMm: 10.0, tapDrillMm: 8.5,  clearanceCloseMm: 10.5, clearanceNormalMm: 11.0, shcsHeadDiameterMm: 16.0, shcsHeadHeightMm: 10.0, hexNutAcrossCornersMm: 17.8, hexNutHeightMm: 8.4),
        FastenerSpec(name: "M12",  nominalDiameterMm: 12.0, tapDrillMm: 10.2, clearanceCloseMm: 13.0, clearanceNormalMm: 13.5, shcsHeadDiameterMm: 18.0, shcsHeadHeightMm: 12.0, hexNutAcrossCornersMm: 20.0, hexNutHeightMm: 10.8)
    ]

    /// Matches a part's measured mounting hole diameter to the closest standard metric fastener.
    static func match(holeDiameterMm d: Double) -> FastenerSpec {
        var best = standardMetric[2]
        var bestScore = Double.infinity
        for s in standardMetric {
            let target = (s.nominalDiameterMm + s.clearanceCloseMm) / 2.0
            let score = abs(d - target)
            if score < bestScore {
                bestScore = score
                best = s
            }
        }
        return best
    }

    func isTappedPlateHole(diameterMm d: Double, plateThicknessMm t: Double) -> Bool {
        return d >= (tapDrillMm - 0.15) && d <= (tapDrillMm + 0.35) && t >= (nominalDiameterMm * 1.25 - 0.05)
    }

    func isClearancePlateHole(diameterMm d: Double) -> Bool {
        return d >= (nominalDiameterMm + 0.15) && d <= (clearanceNormalMm + 0.85)
    }
}

// MARK: - Matrix Transform Extension for MeshFeatureSummary

extension MeshFeatureSummary {
    func transformed(byMatrix m: simd_double4x4) -> MeshFeatureSummary {
        let linear = simd_double3x3(columns: (
            SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z),
            SIMD3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
            SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        ))
        let scaleApprox = (simd_length(linear.columns.0) + simd_length(linear.columns.1) + simd_length(linear.columns.2)) / 3.0
        func pt(_ p: SIMD3<Double>) -> SIMD3<Double> {
            let r = m * SIMD4(p, 1)
            return SIMD3(r.x, r.y, r.z)
        }
        func dir(_ n: SIMD3<Double>) -> SIMD3<Double> {
            let r = linear * n
            let l = simd_length(r)
            return l > 1e-12 ? r / l : n
        }
        var s = self
        s.features = features.map { f in
            var g = f
            g.center = pt(f.center)
            g.faceNormal = dir(f.faceNormal)
            g.diameterMm = f.diameterMm * scaleApprox
            if let d = f.depthMm { g.depthMm = d * scaleApprox }
            return g
        }
        s.boltCircles = boltCircles.map { b in
            var c = b
            c.center = pt(b.center)
            c.faceNormal = dir(b.faceNormal)
            c.pitchCircleDiameterMm *= scaleApprox
            c.holeDiameterMm *= scaleApprox
            return c
        }
        s.analyzedFaces = analyzedFaces.map(dir)
        if let f = matingNormalFilter { s.matingNormalFilter = dir(f) }
        return s
    }
}

// MARK: - Assembly OpenSCAD Transform Parser

struct ParsedAssemblyPart: Sendable {
    var slug: String
    var transform: simd_double4x4
}

enum AssemblySCADParser {
    /// Extracts each referenced parts/<slug>.scad module call and its composed 4x4 transform matrix.
    static func parse(scadCode: String) -> [ParsedAssemblyPart] {
        let stripped = stripComments(scadCode)
        let vars = parseVariables(stripped)
        let referencedSlugs = extractUseSlugs(stripped)
        guard !referencedSlugs.isEmpty else { return [] }
        var results: [ParsedAssemblyPart] = []
        let slugSet = Set(referencedSlugs)
        walkStatements(stripped, parentMatrix: matrix_identity_double4x4, vars: vars, slugs: slugSet, out: &results)
        return results
    }

    static func extractUseSlugs(_ text: String) -> [String] {
        let pattern = #"(?:use|include)\s*<\s*parts/([a-zA-Z0-9_]+)\.scad\s*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        var out: [String] = []
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let slug = ns.substring(with: m.range(at: 1))
            if !out.contains(slug) { out.append(slug) }
        }
        return out
    }

    private static func stripComments(_ s: String) -> String {
        var out = ""
        let chars = Array(s)
        var i = 0
        var inString = false
        while i < chars.count {
            let c = chars[i]
            if inString {
                out.append(c)
                if c == "\\" && i + 1 < chars.count {
                    i += 1
                    out.append(chars[i])
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func parseVariables(_ s: String) -> [String: Double] {
        var vars: [String: Double] = [:]
        let pattern = #"(?m)^\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*=\s*([^;\{\}]+);"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return vars }
        let ns = s as NSString
        let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        for _ in 0..<4 {
            for m in matches {
                let name = ns.substring(with: m.range(at: 1))
                let expr = ns.substring(with: m.range(at: 2))
                if let val = evalExpr(expr, vars: vars) {
                    vars[name] = val
                }
            }
        }
        return vars
    }

    private static func walkStatements(
        _ s: String,
        parentMatrix: simd_double4x4,
        vars: [String: Double],
        slugs: Set<String>,
        out: inout [ParsedAssemblyPart]
    ) {
        let chars = Array(s)
        var i = 0
        var currentMatrix = parentMatrix

        func skipWS() {
            while i < chars.count && (chars[i].isWhitespace || chars[i] == ";") {
                if chars[i] == ";" { currentMatrix = parentMatrix }
                i += 1
            }
        }

        func readIdent() -> String {
            let start = i
            while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
            return String(chars[start..<i])
        }

        func readBalanced(open: Character, close: Character) -> String {
            guard i < chars.count && chars[i] == open else { return "" }
            i += 1
            let start = i
            var depth = 1
            while i < chars.count && depth > 0 {
                if chars[i] == open { depth += 1 }
                else if chars[i] == close { depth -= 1 }
                if depth > 0 { i += 1 }
            }
            let content = String(chars[start..<i])
            if i < chars.count && chars[i] == close { i += 1 }
            return content
        }

        while i < chars.count {
            skipWS()
            if i >= chars.count { break }
            let c = chars[i]
            if c == "{" {
                let block = readBalanced(open: "{", close: "}")
                walkStatements(block, parentMatrix: currentMatrix, vars: vars, slugs: slugs, out: &out)
                currentMatrix = parentMatrix
                continue
            }
            if c.isLetter || c == "_" {
                let ident = readIdent()
                while i < chars.count && chars[i].isWhitespace { i += 1 }
                if ident == "use" || ident == "include" {
                    while i < chars.count && chars[i] != ">" && chars[i] != "\n" { i += 1 }
                    if i < chars.count { i += 1 }
                    currentMatrix = parentMatrix
                    continue
                }
                if ident == "module" {
                    while i < chars.count && chars[i] != "{" && chars[i] != ";" { i += 1 }
                    if i < chars.count && chars[i] == "{" {
                        _ = readBalanced(open: "{", close: "}")
                    }
                    currentMatrix = parentMatrix
                    continue
                }
                if i < chars.count && chars[i] == "(" {
                    let args = readBalanced(open: "(", close: ")")
                    if slugs.contains(ident) {
                        out.append(ParsedAssemblyPart(slug: ident, transform: currentMatrix))
                        currentMatrix = parentMatrix
                    } else if let m = transformMatrix(name: ident, args: args, vars: vars) {
                        currentMatrix = currentMatrix * m
                    }
                    continue
                } else {
                    while i < chars.count && chars[i] != ";" && chars[i] != "\n" { i += 1 }
                    currentMatrix = parentMatrix
                    continue
                }
            }
            i += 1
        }
    }

    private static func transformMatrix(name: String, args: String, vars: [String: Double]) -> simd_double4x4? {
        switch name {
        case "translate":
            guard let v = parseVec3(args, vars: vars) else { return nil }
            var m = matrix_identity_double4x4
            m.columns.3 = SIMD4(v.x, v.y, v.z, 1)
            return m
        case "rotate":
            if let v = parseVec3(args, vars: vars) {
                return MeshPlacement(rotateDeg: v).matrix
            }
            if let deg = evalExpr(args.replacingOccurrences(of: "a=", with: ""), vars: vars) {
                return MeshPlacement(rotateDeg: SIMD3(0, 0, deg)).matrix
            }
            return nil
        case "scale":
            if let v = parseVec3(args, vars: vars) {
                return simd_double4x4(diagonal: SIMD4(v.x, v.y, v.z, 1))
            }
            if let s = evalExpr(args, vars: vars) {
                return simd_double4x4(diagonal: SIMD4(s, s, s, 1))
            }
            return nil
        default:
            return nil
        }
    }

    private static func parseVec3(_ args: String, vars: [String: Double]) -> SIMD3<Double>? {
        guard let lb = args.firstIndex(of: "["), let rb = args.lastIndex(of: "]"), lb < rb else { return nil }
        let inner = String(args[args.index(after: lb)..<rb])
        let parts = inner.split(separator: ",").map { String($0) }
        guard parts.count >= 2 else { return nil }
        guard let x = evalExpr(parts[0], vars: vars), let y = evalExpr(parts[1], vars: vars) else { return nil }
        let z = parts.count >= 3 ? (evalExpr(parts[2], vars: vars) ?? 0) : 0
        return SIMD3(x, y, z)
    }

    static func evalExpr(_ raw: String, vars: [String: Double]) -> Double? {
        var parser = ExprParser(raw, vars: vars)
        return parser.parse()
    }

    private struct ExprParser {
        let chars: [Character]
        var i: Int = 0
        let vars: [String: Double]

        init(_ s: String, vars: [String: Double]) {
            self.chars = Array(s)
            self.vars = vars
        }

        mutating func parse() -> Double? {
            let v = parseAddSub()
            skipWS()
            return i == chars.count ? v : nil
        }

        mutating func skipWS() {
            while i < chars.count && chars[i].isWhitespace { i += 1 }
        }

        mutating func parseAddSub() -> Double? {
            guard var lhs = parseMulDiv() else { return nil }
            while true {
                skipWS()
                if i < chars.count && (chars[i] == "+" || chars[i] == "-") {
                    let op = chars[i]; i += 1
                    guard let rhs = parseMulDiv() else { return nil }
                    lhs = op == "+" ? (lhs + rhs) : (lhs - rhs)
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parseMulDiv() -> Double? {
            guard var lhs = parseUnary() else { return nil }
            while true {
                skipWS()
                if i < chars.count && (chars[i] == "*" || chars[i] == "/") {
                    let op = chars[i]; i += 1
                    guard let rhs = parseUnary() else { return nil }
                    if op == "/" {
                        guard abs(rhs) > 1e-12 else { return nil }
                        lhs /= rhs
                    } else {
                        lhs *= rhs
                    }
                } else {
                    break
                }
            }
            return lhs
        }

        mutating func parseUnary() -> Double? {
            skipWS()
            if i < chars.count && chars[i] == "-" {
                i += 1
                return parseUnary().map { -$0 }
            }
            if i < chars.count && chars[i] == "+" {
                i += 1
                return parseUnary()
            }
            return parseAtom()
        }

        mutating func parseAtom() -> Double? {
            skipWS()
            guard i < chars.count else { return nil }
            if chars[i] == "(" {
                i += 1
                let v = parseAddSub()
                skipWS()
                if i < chars.count && chars[i] == ")" { i += 1; return v }
                return nil
            }
            if chars[i].isNumber || chars[i] == "." {
                let start = i
                while i < chars.count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E") {
                    if (chars[i] == "e" || chars[i] == "E") && i + 1 < chars.count && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                        i += 1
                    }
                    i += 1
                }
                return Double(String(chars[start..<i]))
            }
            if chars[i].isLetter || chars[i] == "_" {
                let start = i
                while i < chars.count && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") { i += 1 }
                let name = String(chars[start..<i])
                return vars[name]
            }
            return nil
        }
    }
}

// MARK: - Fit-Test Input & Engine

struct FitTestPartInput: Sendable {
    var name: String
    var mesh: STLMesh
    var transform: simd_double4x4
    var localFeatures: MeshFeatureSummary?

    init(name: String, mesh: STLMesh, placement: MeshPlacement = .identity, localFeatures: MeshFeatureSummary? = nil) {
        self.name = name
        self.mesh = mesh
        self.transform = placement.matrix
        self.localFeatures = localFeatures
    }

    init(name: String, mesh: STLMesh, transform: simd_double4x4, localFeatures: MeshFeatureSummary? = nil) {
        self.name = name
        self.mesh = mesh
        self.transform = transform
        self.localFeatures = localFeatures
    }
}

enum CADFitTestRunner {
    static let flangeGapLimitMm: Double = 0.20
    static let penetrationLimitMm: Double = 0.15
    static let concentricityLimitMm: Double = 0.05
    static let boltAlignmentLimitMm: Double = 0.10
    static let boreClearanceMinMm: Double = 0.05

    struct PlateFrame {
        var axis: SIMD3<Double>
        var u: SIMD3<Double>
        var v: SIMD3<Double>
        var wMin: Double
        var wMax: Double
        var thickness: Double { wMax - wMin }
        var wMid: Double { (wMin + wMax) * 0.5 }

        func project2D(_ p: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(simd_dot(p, u), simd_dot(p, v))
        }
        func w(_ p: SIMD3<Double>) -> Double {
            simd_dot(p, axis)
        }
        func point(u uu: Double, v vv: Double, w ww: Double) -> SIMD3<Double> {
            u * uu + v * vv + axis * ww
        }
    }

    struct PlateHole2D {
        var center2D: SIMD2<Double>
        var diameterMm: Double
        var depthMm: Double?
        var isBore: Bool
    }

    static func run(plate: FitTestPartInput, partA: FitTestPartInput, partB: FitTestPartInput, process requestedProcess: ManufacturingProcess = .auto, manufacturingContext: String = "") -> FitTestReport {
        let t0 = CFAbsoluteTimeGetCurrent()
        var assertions: [FitTestAssertion] = []

        let plateTris = MeshContactAnalyzer.triangles(of: plate.mesh, transform: plate.transform)
        let aTris = MeshContactAnalyzer.triangles(of: partA.mesh, transform: partA.transform)
        let bTris = MeshContactAnalyzer.triangles(of: partB.mesh, transform: partB.transform)
        let plateBVH = MeshContactAnalyzer.BVH(plateTris)
        let aBVH = MeshContactAnalyzer.BVH(aTris)
        let bBVH = MeshContactAnalyzer.BVH(bTris)

        let plateFeats = (plate.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: plate.mesh)).transformed(byMatrix: plate.transform)
        let aFeats = (partA.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: partA.mesh)).transformed(byMatrix: partA.transform)
        let bFeats = (partB.localFeatures ?? MeshFeatureAnalyzer.analyze(mesh: partB.mesh)).transformed(byMatrix: partB.transform)

        let frame = detectPlateFrame(tris: plateTris)

        let sideA = detectPartSide(tris: aTris, frame: frame)
        let sideB = detectPartSide(tris: bTris, frame: frame)
        let plateFaceWA = sideA < 0 ? frame.wMin : frame.wMax
        let plateFaceWB = sideB < 0 ? frame.wMin : frame.wMax
        let plateOutwardA = frame.axis * Double(sideA)
        let plateOutwardB = frame.axis * Double(sideB)

        let holesA = matingFaceHoles(in: aFeats, towardPlateNormal: -plateOutwardA, plateFaceW: plateFaceWA, frame: frame)
        let holesB = matingFaceHoles(in: bFeats, towardPlateNormal: -plateOutwardB, plateFaceW: plateFaceWB, frame: frame)

        let plateHoles = deduplicatePlateFeatures(plateFeats.holes, isBore: false, frame: frame)
        let plateBores = deduplicatePlateFeatures(plateFeats.bores, isBore: true, frame: frame)
        let allPlateCircular = plateHoles + plateBores

        // =====================================================================
        // DATUM A — Mating Face Parallelism & Flush Contact (Flange != Shaft Tip)
        // =====================================================================
        let contactA = analyzePair(trisA: plateTris, bvhA: plateBVH, trisB: aTris, bvhB: aBVH)
        let contactB = analyzePair(trisA: plateTris, bvhA: plateBVH, trisB: bTris, bvhB: bBVH)

        assertions.append(checkFlangeFlush(
            id: "datum_a_flange_flush_a",
            partName: partA.name,
            plateName: plate.name,
            holes: holesA,
            plateFaceW: plateFaceWA,
            contact: contactA,
            frame: frame
        ))

        assertions.append(checkFlangeFlush(
            id: "datum_a_flange_flush_b",
            partName: partB.name,
            plateName: plate.name,
            holes: holesB,
            plateFaceW: plateFaceWB,
            contact: contactB,
            frame: frame
        ))

        let oppositeSidesOK = (sideA != sideB)
        assertions.append(FitTestAssertion(
            id: "datum_a_opposing_sides",
            datum: "Datum A",
            title: "Opposing Mating Faces",
            status: oppositeSidesOK ? .pass : .fail,
            measured: "\(partA.name) on \(sideA < 0 ? "-" : "+")side, \(partB.name) on \(sideB < 0 ? "-" : "+")side",
            limit: "Opposite plate faces",
            detail: oppositeSidesOK
                ? "\(partA.name) and \(partB.name) mate cleanly to opposite faces of \(plate.name)."
                : "\(partA.name) and \(partB.name) are on the SAME side of \(plate.name).",
            remediation: oppositeSidesOK ? nil : "Place \(partA.name) flush on one face of \(plate.name) (Z = \(MeshContactReport.f2(frame.wMin))) and \(partB.name) on the opposite face (Z = \(MeshContactReport.f2(frame.wMax)))."
        ))

        let datumAPass = assertions.filter { $0.datum == "Datum A" }.allSatisfy { $0.status == .pass }

        // =====================================================================
        // DATUM B — Coaxial Centering Gate (MUST PASS FIRST!)
        // =====================================================================
        let centerA = detectPartCenter2D(feats: aFeats, matingHoles: holesA, towardPlateNormal: -plateOutwardA, frame: frame)
        let centerB = detectPartCenter2D(feats: bFeats, matingHoles: holesB, towardPlateNormal: -plateOutwardB, frame: frame)
        let centerPlate = detectPlateBoreCenter2D(plateBores: plateBores, plateHoles: plateHoles)

        if let cA = centerA, let cP = centerPlate {
            let delta = cA - cP
            let err = simd_length(delta)
            let ok = err <= concentricityLimitMm
            assertions.append(FitTestAssertion(
                id: "datum_b_concentricity_a_plate",
                datum: "Datum B",
                title: "Coaxial Centering (\(partA.name) ↔ \(plate.name))",
                status: ok ? .pass : .fail,
                measured: String(format: "ΔR = %.3f mm (ΔU=%.2f, ΔV=%.2f)", err, delta.x, delta.y),
                limit: "≤ \(MeshContactReport.f2(concentricityLimitMm)) mm",
                detail: ok
                    ? "\(partA.name) shaft/pilot axis is coaxial with \(plate.name) center bore."
                    : "\(partA.name) centerline is offset by \(String(format: "%.2f", err)) mm from \(plate.name) center bore.",
                remediation: ok ? nil : "Shift \(partA.name) by (\(String(format: "%.2f", -delta.x)), \(String(format: "%.2f", -delta.y))) mm in the plate plane so its shaft/pilot axis is coaxial with \(plate.name) within < 0.05 mm BEFORE placing bolt holes."
            ))
        } else {
            assertions.append(FitTestAssertion(
                id: "datum_b_concentricity_a_plate",
                datum: "Datum B",
                title: "Coaxial Centering (\(partA.name) ↔ \(plate.name))",
                status: .fail,
                measured: "Missing centerline or center bore",
                limit: "≤ \(MeshContactReport.f2(concentricityLimitMm)) mm",
                detail: "Could not detect both \(partA.name) axis and \(plate.name) center bore.",
                remediation: "Add a coaxial center clearance bore in \(plate.name) centered on \(partA.name)'s shaft/pilot boss."
            ))
        }

        if let cB = centerB, let cP = centerPlate {
            let delta = cB - cP
            let err = simd_length(delta)
            let ok = err <= concentricityLimitMm
            assertions.append(FitTestAssertion(
                id: "datum_b_concentricity_b_plate",
                datum: "Datum B",
                title: "Coaxial Centering (\(partB.name) ↔ \(plate.name))",
                status: ok ? .pass : .fail,
                measured: String(format: "ΔR = %.3f mm (ΔU=%.2f, ΔV=%.2f)", err, delta.x, delta.y),
                limit: "≤ \(MeshContactReport.f2(concentricityLimitMm)) mm",
                detail: ok
                    ? "\(partB.name) central bore is coaxial with \(plate.name) center bore."
                    : "\(partB.name) centerline is offset by \(String(format: "%.2f", err)) mm from \(plate.name) center bore.",
                remediation: ok ? nil : "Shift \(partB.name) by (\(String(format: "%.2f", -delta.x)), \(String(format: "%.2f", -delta.y))) mm in the plate plane so its bore axis is coaxial with \(plate.name) within < 0.05 mm."
            ))
        } else {
            assertions.append(FitTestAssertion(
                id: "datum_b_concentricity_b_plate",
                datum: "Datum B",
                title: "Coaxial Centering (\(partB.name) ↔ \(plate.name))",
                status: .fail,
                measured: "Missing centerline or center bore",
                limit: "≤ \(MeshContactReport.f2(concentricityLimitMm)) mm",
                detail: "Could not detect both \(partB.name) axis and \(plate.name) center bore.",
                remediation: "Ensure \(plate.name) has a coaxial center bore aligned with \(partB.name)'s central bore."
            ))
        }

        assertions.append(checkBoreClearance(
            aFeats: aFeats, sideA: sideA,
            bFeats: bFeats, sideB: sideB,
            plateName: plate.name, plateBores: plateBores,
            frame: frame
        ))

        let datumBPass = assertions.filter { $0.datum == "Datum B" }.allSatisfy { $0.status == .pass }
        let blockingCenteringFailure = !datumBPass

        // =====================================================================
        // DATUM C — Clocking, Virtual Bolt/Head/Nut Drop Tests, Edge & Web
        // =====================================================================
        let centerOrigin = centerPlate ?? centerA ?? centerB ?? SIMD2(0, 0)
        let ptsA2D = holesA.map { frame.project2D($0.center) }
        let ptsB2D = holesB.map { frame.project2D($0.center) }

        var clockingRec: ClockingRecommendation? = nil
        if !ptsA2D.isEmpty && !ptsB2D.isEmpty {
            let rec = optimizeClocking(ptsA: ptsA2D, ptsB: ptsB2D, center: centerOrigin)
            clockingRec = rec
            let needsClocking = rec.improvementMm > 0.75 && rec.currentMinCenterDistMm < 10.0
            assertions.append(FitTestAssertion(
                id: "datum_c_clocking",
                datum: "Datum C",
                title: "Pattern Clocking Optimization",
                status: needsClocking ? .fail : .pass,
                measured: String(format: "min center dist %.2f mm at %.0f°", rec.currentMinCenterDistMm, rec.currentAngleDeg),
                limit: String(format: "optimal %.2f mm at %.0f°", rec.optimalMinCenterDistMm, rec.optimalAngleDeg),
                detail: needsClocking
                    ? "Current clocking leaves only \(String(format: "%.2f", rec.currentMinCenterDistMm)) mm between opposing bolt centers; rotating \(partB.name) by \(String(format: "%.0f", rec.optimalAngleDeg))° increases clearance to \(String(format: "%.2f", rec.optimalMinCenterDistMm)) mm."
                    : "Clocking is at or near optimum (\(String(format: "%.2f", rec.currentMinCenterDistMm)) mm vs max possible \(String(format: "%.2f", rec.optimalMinCenterDistMm)) mm).",
                remediation: needsClocking ? "Rotate \(partB.name) (and its plate bolt pattern) by \(String(format: "%.0f", rec.optimalAngleDeg))° around the centerline." : nil
            ))
        }

        var matchedPlateHolesA: [(hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)] = []
        var matchedPlateHolesB: [(hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)] = []

        if holesA.isEmpty {
            assertions.append(FitTestAssertion(
                id: "datum_c_bolts_a_missing",
                datum: "Datum C",
                title: "\(partA.name) Bolt Pattern Detection",
                status: .fail,
                measured: "0 mating holes detected",
                limit: "≥ 2 mounting holes",
                detail: "No mating-face mounting holes were detected on \(partA.name) facing \(plate.name).",
                remediation: "Check that \(partA.name) is oriented with its bolt-hole flange facing \(plate.name)."
            ))
        } else {
            for (idx, h) in holesA.enumerated() {
                let (assertion, matched) = runVirtualBoltDropTest(
                    id: "datum_c_bolt_a_\(idx + 1)",
                    boltLabel: "\(partA.name) Bolt #\(idx + 1)",
                    partHole: h,
                    partName: partA.name,
                    partBVH: aBVH,
                    opposingPartName: partB.name,
                    opposingBVH: bBVH,
                    opposingHoles2D: ptsB2D,
                    plateName: plate.name,
                    plateBVH: plateBVH,
                    plateHoles: allPlateCircular,
                    partSideSign: sideA,
                    frame: frame
                )
                assertions.append(assertion)
                if let matched { matchedPlateHolesA.append(matched) }
            }
        }

        if holesB.isEmpty {
            assertions.append(FitTestAssertion(
                id: "datum_c_bolts_b_missing",
                datum: "Datum C",
                title: "\(partB.name) Bolt Pattern Detection",
                status: .fail,
                measured: "0 mating holes detected",
                limit: "≥ 2 mounting holes",
                detail: "No mating-face mounting holes were detected on \(partB.name) facing \(plate.name).",
                remediation: "Check that \(partB.name) is oriented with its bolt-hole flange facing \(plate.name)."
            ))
        } else {
            for (idx, h) in holesB.enumerated() {
                let (assertion, matched) = runVirtualBoltDropTest(
                    id: "datum_c_bolt_b_\(idx + 1)",
                    boltLabel: "\(partB.name) Bolt #\(idx + 1)",
                    partHole: h,
                    partName: partB.name,
                    partBVH: bBVH,
                    opposingPartName: partA.name,
                    opposingBVH: aBVH,
                    opposingHoles2D: ptsA2D,
                    plateName: plate.name,
                    plateBVH: plateBVH,
                    plateHoles: allPlateCircular,
                    partSideSign: sideB,
                    frame: frame
                )
                assertions.append(assertion)
                if let matched { matchedPlateHolesB.append(matched) }
            }
        }

        let activeBoltHoles = (matchedPlateHolesA.map { $0.hole } + matchedPlateHolesB.map { $0.hole })
        let holesForEdgeCheck = activeBoltHoles.isEmpty ? plateHoles : activeBoltHoles
        if !holesForEdgeCheck.isEmpty {
            assertions.append(checkEdgeDistance(
                holes: holesForEdgeCheck,
                plateTris: plateTris,
                plateBVH: plateBVH,
                plateName: plate.name,
                frame: frame
            ))
        }

        if !holesForEdgeCheck.isEmpty && !plateBores.isEmpty {
            assertions.append(checkHoleToBoreWeb(
                holes: holesForEdgeCheck,
                bores: plateBores
            ))
        }

        if !matchedPlateHolesA.isEmpty || !matchedPlateHolesB.isEmpty {
            assertions.append(checkHoleToHoleWeb(
                groupA: matchedPlateHolesA,
                groupB: matchedPlateHolesB,
                clocking: clockingRec
            ))
        }


        // =====================================================================
        // Generic 3D Opposing-Mesh Bolt & Wrench Clearance (actual triangles)
        // =====================================================================
        func collectBolts(_ holes: [MeshCircularFeature], prefix: String) -> [ClearanceBolt] {
            var bolts: [ClearanceBolt] = []
            for (idx, h) in holes.enumerated() {
                let target = frame.project2D(h.center)
                let spec = FastenerSpec.match(holeDiameterMm: h.diameterMm)
                let plateHole = nearestPlateHole(target, in: allPlateCircular)
                let dia = plateHole?.diameterMm ?? h.diameterMm
                let tapped = plateHole.map { spec.isTappedPlateHole(diameterMm: $0.diameterMm, plateThicknessMm: frame.thickness) } ?? false
                bolts.append(ClearanceBolt(index: idx + 1, label: "\(prefix) Bolt #\(idx + 1)", center2D: plateHole?.center2D ?? target, plateHoleRadius: dia * 0.5, spec: spec, tapped: tapped))
            }
            return bolts
        }
        assertions.append(contentsOf: opposingMeshClearanceChecks(
            bolts: collectBolts(holesA, prefix: partA.name),
            ownPartName: partA.name, ownSide: sideA, ownTris: aTris,
            opposingPartName: partB.name, opposingTris: bTris, opposingBVH: bBVH,
            plateName: plate.name, frame: frame))
        assertions.append(contentsOf: opposingMeshClearanceChecks(
            bolts: collectBolts(holesB, prefix: partB.name),
            ownPartName: partB.name, ownSide: sideB, ownTris: bTris,
            opposingPartName: partA.name, opposingTris: aTris, opposingBVH: aBVH,
            plateName: plate.name, frame: frame))

        // =====================================================================
        // Manufacturing Process Gate (wire-EDM straight-through cuts)
        // =====================================================================
        let resolvedProcess = ManufacturingProcess.resolve(requestedProcess, context: manufacturingContext + "\n" + plate.name)
        if let gate = manufacturingGate(process: resolvedProcess, requested: requestedProcess, plateTris: plateTris, plateName: plate.name, frame: frame) {
            assertions.append(gate)
        }

        let datumCPass = assertions.filter { $0.datum == "Datum C" }.allSatisfy { $0.status == .pass }
        let manufacturingPass = assertions.filter { $0.datum == "Manufacturing" }.allSatisfy { $0.status != .fail }
        let overallPass = datumAPass && datumBPass && datumCPass && manufacturingPass
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        return FitTestReport(
            overallPass: overallPass,
            datumAPass: datumAPass,
            datumBPass: datumBPass,
            datumCPass: datumCPass,
            blockingCenteringFailure: blockingCenteringFailure,
            plateName: plate.name,
            partAName: partA.name,
            partBName: partB.name,
            plateThicknessMm: frame.thickness,
            clocking: clockingRec,
            assertions: assertions,
            computeMilliseconds: ms,
            manufacturingProcess: resolvedProcess.rawValue
        )
    }

    // MARK: - Geometry Helpers

    private static func detectPlateFrame(tris: [MeshContactAnalyzer.Tri]) -> PlateFrame {
        var areaAxis = SIMD3<Double>(0, 0, 0)
        for t in tris {
            let a = t.area
            let n = abs(t.n)
            if n.x > 0.95 { areaAxis.x += a }
            else if n.y > 0.95 { areaAxis.y += a }
            else if n.z > 0.95 { areaAxis.z += a }
        }
        let axis: SIMD3<Double>
        let u: SIMD3<Double>
        let v: SIMD3<Double>
        if areaAxis.z >= areaAxis.x && areaAxis.z >= areaAxis.y {
            axis = SIMD3(0, 0, 1); u = SIMD3(1, 0, 0); v = SIMD3(0, 1, 0)
        } else if areaAxis.y >= areaAxis.x {
            axis = SIMD3(0, 1, 0); u = SIMD3(1, 0, 0); v = SIMD3(0, 0, 1)
        } else {
            axis = SIMD3(1, 0, 0); u = SIMD3(0, 1, 0); v = SIMD3(0, 0, 1)
        }
        var wMin = Double.infinity
        var wMax = -Double.infinity
        for t in tris {
            for p in [t.a, t.b, t.c] {
                let w = simd_dot(p, axis)
                if w < wMin { wMin = w }
                if w > wMax { wMax = w }
            }
        }
        if !wMin.isFinite { wMin = 0; wMax = 0 }
        return PlateFrame(axis: axis, u: u, v: v, wMin: wMin, wMax: wMax)
    }

    private static func detectPartSide(tris: [MeshContactAnalyzer.Tri], frame: PlateFrame) -> Int {
        guard !tris.isEmpty else { return 1 }
        var sumW = 0.0
        var sumArea = 0.0
        for t in tris {
            let a = t.area
            sumW += simd_dot(t.centroid, frame.axis) * a
            sumArea += a
        }
        let meanW = sumArea > 1e-12 ? (sumW / sumArea) : 0
        return meanW < frame.wMid ? -1 : 1
    }

    private static func matingFaceHoles(
        in feats: MeshFeatureSummary,
        towardPlateNormal: SIMD3<Double>,
        plateFaceW: Double,
        frame: PlateFrame
    ) -> [MeshCircularFeature] {
        let facing = feats.holes.filter { simd_dot($0.faceNormal, towardPlateNormal) >= 0.90 }
        guard !facing.isEmpty else { return [] }
        var planes: [(w: Double, holes: [MeshCircularFeature])] = []
        for h in facing {
            let w = frame.w(h.center)
            if let idx = planes.firstIndex(where: { abs($0.w - w) < 0.35 }) {
                planes[idx].holes.append(h)
                let n = Double(planes[idx].holes.count)
                planes[idx].w = (planes[idx].w * (n - 1) + w) / n
            } else {
                planes.append((w, [h]))
            }
        }
        let multi = planes.filter { $0.holes.count >= 2 }
        let candidates = multi.isEmpty ? planes : multi
        let best = candidates.min(by: { abs($0.w - plateFaceW) < abs($1.w - plateFaceW) })!
        return best.holes
    }

    private static func deduplicatePlateFeatures(_ features: [MeshCircularFeature], isBore: Bool, frame: PlateFrame) -> [PlateHole2D] {
        var out: [PlateHole2D] = []
        let axial = features.filter { abs(simd_dot($0.faceNormal, frame.axis)) >= 0.90 }
        for f in axial {
            let p2 = frame.project2D(f.center)
            if let idx = out.firstIndex(where: { simd_length($0.center2D - p2) < 0.40 && abs($0.diameterMm - f.diameterMm) < 0.50 }) {
                out[idx].center2D = (out[idx].center2D + p2) * 0.5
                out[idx].diameterMm = (out[idx].diameterMm + f.diameterMm) * 0.5
            } else {
                out.append(PlateHole2D(center2D: p2, diameterMm: f.diameterMm, depthMm: f.depthMm, isBore: isBore))
            }
        }
        return out
    }

    private static func analyzePair(
        trisA: [MeshContactAnalyzer.Tri], bvhA: MeshContactAnalyzer.BVH,
        trisB: [MeshContactAnalyzer.Tri], bvhB: MeshContactAnalyzer.BVH
    ) -> (minGap: Double, penetration: Double) {
        let (minGap, _, _) = MeshContactAnalyzer.closestDistance(bvhA, bvhB)
        var maxPen = 0.0
        let stepA = max(1, trisA.count / 1200)
        for i in stride(from: 0, to: trisA.count, by: stepA) {
            let c = trisA[i].centroid
            if MeshContactAnalyzer.contains(c, bvhB) {
                let d = MeshContactAnalyzer.distanceToSurface(c, bvhB)
                if d > maxPen { maxPen = d }
            }
        }
        let stepB = max(1, trisB.count / 1200)
        for i in stride(from: 0, to: trisB.count, by: stepB) {
            let c = trisB[i].centroid
            if MeshContactAnalyzer.contains(c, bvhA) {
                let d = MeshContactAnalyzer.distanceToSurface(c, bvhA)
                if d > maxPen { maxPen = d }
            }
        }
        return (minGap, maxPen)
    }

    private static func checkFlangeFlush(
        id: String,
        partName: String,
        plateName: String,
        holes: [MeshCircularFeature],
        plateFaceW: Double,
        contact: (minGap: Double, penetration: Double),
        frame: PlateFrame
    ) -> FitTestAssertion {
        guard !holes.isEmpty else {
            return FitTestAssertion(
                id: id,
                datum: "Datum A",
                title: "Flush Flange Contact (\(partName) ↔ \(plateName))",
                status: .fail,
                measured: "No mating flange holes facing plate",
                limit: "gap ≤ \(MeshContactReport.f2(flangeGapLimitMm)) mm, overlap ≤ \(MeshContactReport.f2(penetrationLimitMm)) mm",
                detail: "Could not locate \(partName)'s flat bolt-hole flange face oriented toward \(plateName).",
                remediation: "Orient \(partName) so its flat bolt-hole flange face (Datum A) faces \(plateName) and sits flush at \(MeshContactReport.f2(plateFaceW)) mm."
            )
        }
        let flangeW = holes.map { frame.w($0.center) }.reduce(0, +) / Double(holes.count)
        let signedDiff = flangeW - plateFaceW
        let flangeGap = abs(signedDiff)
        let pen = contact.penetration
        let gapOK = flangeGap <= flangeGapLimitMm
        let penOK = pen <= penetrationLimitMm
        let ok = gapOK && penOK

        var rem: String? = nil
        if !gapOK {
            let shift = -signedDiff
            let shaftHint = (contact.minGap <= 0.5 && flangeGap > 2.0)
                ? " (a protruding shaft or pilot tip is touching instead of the flat bolt-hole flange face!)"
                : ""
            rem = "Shift \(partName) by \(String(format: "%+.2f", shift)) mm along the mating axis so its flat bolt-hole flange face sits flush at \(MeshContactReport.f2(plateFaceW)) mm\(shaftHint)."
        } else if !penOK {
            rem = "Solid interference of \(String(format: "%.2f", pen)) mm between \(partName) and \(plateName). Ensure the center bore clears any protruding pilot boss/shaft and the flange sits flush at \(MeshContactReport.f2(plateFaceW)) mm."
        }

        return FitTestAssertion(
            id: id,
            datum: "Datum A",
            title: "Flush Flange Contact (\(partName) ↔ \(plateName))",
            status: ok ? .pass : .fail,
            measured: String(format: "flange gap %.2f mm, solid overlap %.2f mm", flangeGap, pen),
            limit: "gap ≤ \(MeshContactReport.f2(flangeGapLimitMm)) mm, overlap ≤ \(MeshContactReport.f2(penetrationLimitMm)) mm",
            detail: ok
                ? "\(partName)'s flat bolt-hole flange face sits flush on \(plateName) with zero solid interference."
                : "\(partName)'s bolt-hole flange face is at \(MeshContactReport.f2(flangeW)) mm vs plate face \(MeshContactReport.f2(plateFaceW)) mm (overlap \(MeshContactReport.f2(pen)) mm).",
            remediation: rem
        )
    }

    private static func detectPartCenter2D(
        feats: MeshFeatureSummary,
        matingHoles: [MeshCircularFeature],
        towardPlateNormal: SIMD3<Double>,
        frame: PlateFrame
    ) -> SIMD2<Double>? {
        let bosses = feats.bosses.filter { simd_dot($0.faceNormal, towardPlateNormal) >= 0.90 }
        if let pilotOrShaft = bosses.max(by: { $0.diameterMm < $1.diameterMm }) {
            return frame.project2D(pilotOrShaft.center)
        }
        let bores = feats.bores.filter { simd_dot($0.faceNormal, towardPlateNormal) >= 0.90 }
        if let mainBore = bores.max(by: { $0.diameterMm < $1.diameterMm }) {
            return frame.project2D(mainBore.center)
        }
        if matingHoles.count >= 3 {
            let sum = matingHoles.reduce(SIMD2<Double>(0, 0)) { $0 + frame.project2D($1.center) }
            return sum / Double(matingHoles.count)
        }
        return nil
    }

    private static func detectPlateBoreCenter2D(
        plateBores: [PlateHole2D],
        plateHoles: [PlateHole2D]
    ) -> SIMD2<Double>? {
        if let mainBore = plateBores.max(by: { $0.diameterMm < $1.diameterMm }) {
            return mainBore.center2D
        }
        if let bigHole = plateHoles.filter({ $0.diameterMm >= 10.0 }).max(by: { $0.diameterMm < $1.diameterMm }) {
            return bigHole.center2D
        }
        return nil
    }

    private static func checkBoreClearance(
        aFeats: MeshFeatureSummary, sideA: Int,
        bFeats: MeshFeatureSummary, sideB: Int,
        plateName: String, plateBores: [PlateHole2D],
        frame: PlateFrame
    ) -> FitTestAssertion {
        let normalTowardPlateA = -frame.axis * Double(sideA)
        let normalTowardPlateB = -frame.axis * Double(sideB)
        let bossesA = aFeats.bosses.filter { simd_dot($0.faceNormal, normalTowardPlateA) >= 0.90 }
        let bossesB = bFeats.bosses.filter { simd_dot($0.faceNormal, normalTowardPlateB) >= 0.90 }
        let allBosses = bossesA + bossesB

        guard let largestBoss = allBosses.max(by: { $0.diameterMm < $1.diameterMm }) else {
            return FitTestAssertion(
                id: "datum_b_bore_clearance",
                datum: "Datum B",
                title: "Center Bore & Pilot/Shaft Clearance",
                status: plateBores.isEmpty ? .warn : .pass,
                measured: plateBores.isEmpty ? "No center bore detected" : String(format: "plate bore ⌀%.2f mm", plateBores.map(\.diameterMm).max() ?? 0),
                limit: "radial clearance ≥ \(MeshContactReport.f2(boreClearanceMinMm)) mm",
                detail: "No protruding shaft/pilot boss requiring clearance was detected.",
                remediation: nil
            )
        }
        guard let mainBore = plateBores.max(by: { $0.diameterMm < $1.diameterMm }) else {
            return FitTestAssertion(
                id: "datum_b_bore_clearance",
                datum: "Datum B",
                title: "Center Bore & Pilot/Shaft Clearance",
                status: .fail,
                measured: String(format: "no plate bore for ⌀%.2f mm boss/shaft", largestBoss.diameterMm),
                limit: "bore diameter > \(MeshContactReport.f2(largestBoss.diameterMm + 2 * boreClearanceMinMm)) mm",
                detail: "\(plateName) is missing a central clearance bore for the protruding ⌀\(MeshContactReport.f2(largestBoss.diameterMm)) mm pilot boss / shaft.",
                remediation: "Cut a coaxial through-bore of at least ⌀\(MeshContactReport.f2(largestBoss.diameterMm + 0.25)) mm through \(plateName)."
            )
        }
        let radialClearance = (mainBore.diameterMm - largestBoss.diameterMm) * 0.5
        let ok = radialClearance >= boreClearanceMinMm
        return FitTestAssertion(
            id: "datum_b_bore_clearance",
            datum: "Datum B",
            title: "Center Bore & Pilot/Shaft Clearance",
            status: ok ? .pass : .fail,
            measured: String(format: "plate bore ⌀%.2f mm vs boss ⌀%.2f mm (radial clearance %.2f mm)", mainBore.diameterMm, largestBoss.diameterMm, radialClearance),
            limit: "radial clearance ≥ \(MeshContactReport.f2(boreClearanceMinMm)) mm",
            detail: ok
                ? "Center bore cleanly clears the protruding pilot boss and shaft."
                : "Center bore (⌀\(MeshContactReport.f2(mainBore.diameterMm)) mm) is too tight for the ⌀\(MeshContactReport.f2(largestBoss.diameterMm)) mm pilot boss.",
            remediation: ok ? nil : "Increase \(plateName)'s center bore diameter to at least ⌀\(MeshContactReport.f2(largestBoss.diameterMm + 0.25)) mm."
        )
    }

    static func optimizeClocking(ptsA: [SIMD2<Double>], ptsB: [SIMD2<Double>], center: SIMD2<Double>) -> ClockingRecommendation {
        func minDist(angleDeg: Double) -> Double {
            let rad = angleDeg * .pi / 180.0
            let c = cos(rad), s = sin(rad)
            var best = Double.infinity
            for a in ptsA {
                for b in ptsB {
                    let d = b - center
                    let rb = center + SIMD2(d.x * c - d.y * s, d.x * s + d.y * c)
                    let dist = simd_length(a - rb)
                    if dist < best { best = dist }
                }
            }
            return best
        }
        let cur = minDist(angleDeg: 0)
        var bestDeg = 0.0
        var bestDist = cur
        for deg in 0..<360 {
            let d = minDist(angleDeg: Double(deg))
            if d > bestDist + 1e-6 {
                bestDist = d
                bestDeg = Double(deg)
            }
        }
        let normDeg = bestDeg > 180 ? bestDeg - 360 : bestDeg
        return ClockingRecommendation(
            currentAngleDeg: 0,
            currentMinCenterDistMm: cur,
            optimalAngleDeg: normDeg,
            optimalMinCenterDistMm: bestDist
        )
    }

    private static func runVirtualBoltDropTest(
        id: String,
        boltLabel: String,
        partHole: MeshCircularFeature,
        partName: String,
        partBVH: MeshContactAnalyzer.BVH,
        opposingPartName: String,
        opposingBVH: MeshContactAnalyzer.BVH,
        opposingHoles2D: [SIMD2<Double>],
        plateName: String,
        plateBVH: MeshContactAnalyzer.BVH,
        plateHoles: [PlateHole2D],
        partSideSign: Int,
        frame: PlateFrame
    ) -> (FitTestAssertion, (hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)?) {
        let spec = FastenerSpec.match(holeDiameterMm: partHole.diameterMm)
        let target2D = frame.project2D(partHole.center)

        guard let nearest = plateHoles.min(by: { simd_length($0.center2D - target2D) < simd_length($1.center2D - target2D) }),
              simd_length(nearest.center2D - target2D) <= 2.5 else {
            return (FitTestAssertion(
                id: id,
                datum: "Datum C",
                title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
                status: .fail,
                measured: String(format: "NO plate hole near (%.2f, %.2f)", target2D.x, target2D.y),
                limit: "aligned ≤ \(MeshContactReport.f2(boltAlignmentLimitMm)) mm",
                detail: "\(plateName) is missing a matching \(spec.name) hole for \(boltLabel) at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))).",
                remediation: "Add a \(spec.name) hole (tapped ⌀\(spec.tapDrillMm) mm or clearance ⌀\(spec.clearanceNormalMm) mm) at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))) in \(plateName)."
            ), nil)
        }

        let alignErr = simd_length(nearest.center2D - target2D)
        if alignErr > boltAlignmentLimitMm {
            return (FitTestAssertion(
                id: id,
                datum: "Datum C",
                title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
                status: .fail,
                measured: String(format: "misaligned by %.2f mm (plate at %.2f, %.2f vs part at %.2f, %.2f)", alignErr, nearest.center2D.x, nearest.center2D.y, target2D.x, target2D.y),
                limit: "≤ \(MeshContactReport.f2(boltAlignmentLimitMm)) mm",
                detail: "\(plateName) hole is shifted \(String(format: "%.2f", alignErr)) mm from \(partName)'s mounting hole.",
                remediation: "Move \(plateName)'s \(spec.name) hole center to exact coordinates (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y)))."
            ), (nearest, spec, false))
        }

        let isTapped = spec.isTappedPlateHole(diameterMm: nearest.diameterMm, plateThicknessMm: frame.thickness)
        let isClearance = spec.isClearancePlateHole(diameterMm: nearest.diameterMm)
        if !isTapped && !isClearance {
            return (FitTestAssertion(
                id: id,
                datum: "Datum C",
                title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
                status: .fail,
                measured: String(format: "plate hole ⌀%.2f mm", nearest.diameterMm),
                limit: "tapped ⌀\(spec.tapDrillMm) mm or ISO 273 clearance ⌀\(spec.clearanceNormalMm) mm",
                detail: "\(plateName) hole ⌀\(MeshContactReport.f2(nearest.diameterMm)) mm does not match \(spec.name) tap drill or clearance standards.",
                remediation: "Set \(plateName) hole diameter to ⌀\(spec.tapDrillMm) mm (tapped \(spec.name)) or ⌀\(spec.clearanceNormalMm) mm (ISO 273 normal clearance)."
            ), (nearest, spec, false))
        }

        // Full Line-of-Sight Virtual Bolt Shank Cylinder through BOTH plate AND part mounting flange/ear
        let shankRadius = isTapped ? (spec.tapDrillMm * 0.45) : (spec.nominalDiameterMm * 0.48)
        let plateBlocked = cylinderHitsMesh(
            center2D: target2D,
            radius: shankRadius,
            wStart: frame.wMin + 0.25,
            wEnd: frame.wMax - 0.25,
            bvh: plateBVH,
            frame: frame
        )
        if plateBlocked {
            return (FitTestAssertion(
                id: id,
                datum: "Datum C",
                title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
                status: .fail,
                measured: "shank blocked inside \(plateName)",
                limit: "unobstructed through-bore",
                detail: "Virtual \(spec.name) bolt shank hits solid triangles inside \(plateName) at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))).",
                remediation: "Ensure the \(spec.name) hole cuts cleanly all the way through \(plateName)."
            ), (nearest, spec, isTapped))
        }

        let partFaceW = frame.w(partHole.center)
        let partProbeDepth = min(partHole.depthMm ?? 1.5, 2.0)
        let partWStart = partFaceW + Double(partSideSign) * 0.25
        let partWEnd = partFaceW + Double(partSideSign) * max(0.6, partProbeDepth - 0.2)
        let partBlocked = cylinderHitsMesh(
            center2D: target2D,
            radius: shankRadius * 0.90,
            wStart: min(partWStart, partWEnd),
            wEnd: max(partWStart, partWEnd),
            bvh: partBVH,
            frame: frame
        )
        if partBlocked {
            return (FitTestAssertion(
                id: id,
                datum: "Datum C",
                title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
                status: .fail,
                measured: "partial blockage in \(partName) ear/flange",
                limit: "clear line-of-sight through plate + part hole",
                detail: "Looking through \(plateName)'s hole at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))), the virtual \(spec.name) bolt hits the edge of \(partName)'s mounting hole.",
                remediation: "Align \(partName) and \(plateName) hole center at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))) so a bolt drops cleanly through both."
            ), (nearest, spec, isTapped))
        }

        // Opposite-Side Nut / Head Clearance Check
        if !isTapped {
            let oppFaceW = partSideSign < 0 ? frame.wMax : frame.wMin
            let oppDir = Double(-partSideSign)
            let nutRadius = max(spec.shcsHeadDiameterMm, spec.hexNutAcrossCornersMm) * 0.5
            let nutHeight = spec.hexNutHeightMm
            let nutW1 = oppFaceW + oppDir * 0.35
            let nutW2 = oppFaceW + oppDir * (nutHeight + 0.2)
            let oppBodyBlocked = cylinderHitsMesh(
                center2D: target2D,
                radius: nutRadius,
                wStart: min(nutW1, nutW2),
                wEnd: max(nutW1, nutW2),
                bvh: opposingBVH,
                frame: frame
            )
            if oppBodyBlocked {
                return (FitTestAssertion(
                    id: id,
                    datum: "Datum C",
                    title: "Virtual Bolt & Nut Clearance (\(boltLabel) · \(spec.name))",
                    status: .fail,
                    measured: "through-bolt nut/head (⌀\(MeshContactReport.f1(nutRadius * 2)) mm) collides with \(opposingPartName)",
                    limit: "zero collision with opposing housing/bolts",
                    detail: "A clearance through-bolt nut/head on the \(opposingPartName) side of \(plateName) at (\(MeshContactReport.f2(target2D.x)), \(MeshContactReport.f2(target2D.y))) collides with \(opposingPartName)'s body.",
                    remediation: "Use a TAPPED \(spec.name) hole (⌀\(spec.tapDrillMm) mm tap drill) in the \(MeshContactReport.f2(frame.thickness)) mm steel plate so the bolt threads into the plate from the \(partName) side with no opposing-side nut needed."
                ), (nearest, spec, isTapped))
            }
            for opp in opposingHoles2D {
                let d = simd_length(target2D - opp)
                let minHeadDist = nutRadius + 3.2
                if d < minHeadDist {
                    return (FitTestAssertion(
                        id: id,
                        datum: "Datum C",
                        title: "Virtual Bolt & Nut Clearance (\(boltLabel) · \(spec.name))",
                        status: .fail,
                        measured: String(format: "nut/head %.2f mm from opposing bolt", d),
                        limit: String(format: "≥ %.2f mm or tapped hole", minHeadDist),
                        detail: "Through-bolt nut/head collides with an opposing-side bolt near (\(MeshContactReport.f2(opp.x)), \(MeshContactReport.f2(opp.y))).",
                        remediation: "Use a tapped \(spec.name) hole (⌀\(spec.tapDrillMm) mm) in the steel plate or adjust clocking."
                    ), (nearest, spec, isTapped))
                }
            }
        }

        let modeDesc = isTapped
            ? "tapped \(spec.name) (⌀\(MeshContactReport.f2(nearest.diameterMm)) mm in \(MeshContactReport.f2(frame.thickness)) mm steel, no opposing nut needed)"
            : "ISO 273 clearance \(spec.name) (⌀\(MeshContactReport.f2(nearest.diameterMm)) mm, nut/head clear)"
        return (FitTestAssertion(
            id: id,
            datum: "Datum C",
            title: "Virtual Bolt Drop (\(boltLabel) · \(spec.name))",
            status: .pass,
            measured: String(format: "Δc=%.3f mm, ⌀%.2f mm", alignErr, nearest.diameterMm),
            limit: "≤ \(MeshContactReport.f2(boltAlignmentLimitMm)) mm, clear shank & head/nut",
            detail: "Virtual \(spec.name) bolt drops cleanly through \(partName) and \(plateName) — \(modeDesc).",
            remediation: nil
        ), (nearest, spec, isTapped))
    }

    private static func cylinderHitsMesh(
        center2D: SIMD2<Double>,
        radius: Double,
        wStart: Double,
        wEnd: Double,
        bvh: MeshContactAnalyzer.BVH,
        frame: PlateFrame
    ) -> Bool {
        guard wEnd > wStart else { return false }
        let slices = 4
        let angles = 10
        for s in 0..<slices {
            let t = Double(s) / Double(slices - 1)
            let w = wStart + (wEnd - wStart) * t
            if MeshContactAnalyzer.contains(frame.point(u: center2D.x, v: center2D.y, w: w), bvh) {
                return true
            }
            for a in 0..<angles {
                let ang = Double(a) * (2.0 * .pi / Double(angles))
                let p = frame.point(
                    u: center2D.x + radius * cos(ang),
                    v: center2D.y + radius * sin(ang),
                    w: w
                )
                if MeshContactAnalyzer.contains(p, bvh) {
                    return true
                }
            }
        }
        return false
    }

    private static func checkEdgeDistance(
        holes: [PlateHole2D],
        plateTris: [MeshContactAnalyzer.Tri],
        plateBVH: MeshContactAnalyzer.BVH,
        plateName: String,
        frame: PlateFrame
    ) -> FitTestAssertion {
        let midW = frame.wMid
        var worstRatio = Double.infinity
        var worstDist = Double.infinity
        var worstDia = 0.0
        var worstCenter = SIMD2<Double>(0, 0)

        let sideTris = plateTris.filter { abs(simd_dot($0.n, frame.axis)) < 0.25 }
        for h in holes {
            var minEdge = Double.infinity
            for k in 0..<24 {
                let ang = Double(k) * (2.0 * .pi / 24.0)
                let dir = SIMD2(cos(ang), sin(ang))
                var lastInside = h.diameterMm * 0.5
                var step = 0.5
                var r = h.diameterMm * 0.5 + 0.25
                var everInside = false
                while r <= 120.0 {
                    let pt = frame.point(u: h.center2D.x + dir.x * r, v: h.center2D.y + dir.y * r, w: midW)
                    if MeshContactAnalyzer.contains(pt, plateBVH) {
                        lastInside = r
                        everInside = true
                    } else if everInside {
                        var reEntered = false
                        var probe = r + 1.0
                        while probe <= min(r + 65.0, 130.0) {
                            let p2 = frame.point(u: h.center2D.x + dir.x * probe, v: h.center2D.y + dir.y * probe, w: midW)
                            if MeshContactAnalyzer.contains(p2, plateBVH) {
                                reEntered = true
                                break
                            }
                            probe += 2.5
                        }
                        if !reEntered {
                            var lo = lastInside, hi = r
                            for _ in 0..<8 {
                                let mid = (lo + hi) * 0.5
                                let pm = frame.point(u: h.center2D.x + dir.x * mid, v: h.center2D.y + dir.y * mid, w: midW)
                                if MeshContactAnalyzer.contains(pm, plateBVH) { lo = mid } else { hi = mid }
                            }
                            if lo < minEdge { minEdge = lo }
                            break
                        }
                    }
                    r += step
                    if r > 20.0 { step = 1.5 }
                }
            }
            if !minEdge.isFinite && !sideTris.isEmpty { minEdge = 0 }
            let ratio = h.diameterMm > 0.1 ? (minEdge / h.diameterMm) : 99
            if ratio < worstRatio {
                worstRatio = ratio
                worstDist = minEdge
                worstDia = h.diameterMm
                worstCenter = h.center2D
            }
        }

        let ok = worstRatio >= 1.5 - 1e-3
        return FitTestAssertion(
            id: "datum_c_edge_distance",
            datum: "Datum C",
            title: "Minimum Edge Distance (≥ 1.5×D)",
            status: ok ? .pass : .fail,
            measured: String(format: "%.2f mm (%.2f×D for ⌀%.2f mm hole at %.1f, %.1f)", worstDist, worstRatio, worstDia, worstCenter.x, worstCenter.y),
            limit: String(format: "≥ 1.5×D (%.2f mm)", worstDia * 1.5),
            detail: ok
                ? "All mounting holes meet Machinery's Handbook ≥ 1.5×D minimum edge distance."
                : "Hole at (\(MeshContactReport.f1(worstCenter.x)), \(MeshContactReport.f1(worstCenter.y))) is too close to the outer plate edge.",
            remediation: ok ? nil : "Increase \(plateName)'s outer diameter/width so every bolt hole center is at least 1.5×D (≥ \(MeshContactReport.f2(worstDia * 1.5)) mm) from the outer edge."
        )
    }

    private static func checkHoleToBoreWeb(
        holes: [PlateHole2D],
        bores: [PlateHole2D]
    ) -> FitTestAssertion {
        var minWeb = Double.infinity
        var reqMin = 3.0
        for h in holes {
            for b in bores {
                let web = simd_length(h.center2D - b.center2D) - (h.diameterMm + b.diameterMm) * 0.5
                if web < minWeb {
                    minWeb = web
                    reqMin = max(h.diameterMm, 3.0)
                }
            }
        }
        let ok = minWeb >= reqMin - 1e-3
        return FitTestAssertion(
            id: "datum_c_bore_web",
            datum: "Datum C",
            title: "Hole-to-Bore Solid Steel Web",
            status: ok ? .pass : .fail,
            measured: String(format: "%.2f mm", minWeb),
            limit: String(format: "≥ %.2f mm", reqMin),
            detail: ok
                ? "Solid steel ligament between mounting holes and center bore exceeds wire-EDM minimum."
                : "Mounting hole is too close to the center bore (web only \(String(format: "%.2f", minWeb)) mm).",
            remediation: ok ? nil : "Reduce center bore diameter or verify bolt circle coordinates so hole-to-bore steel web is ≥ \(MeshContactReport.f2(reqMin)) mm."
        )
    }

    private static func checkHoleToHoleWeb(
        groupA: [(hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)],
        groupB: [(hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)],
        clocking: ClockingRecommendation?
    ) -> FitTestAssertion {
        var minSameWeb = Double.infinity
        func checkGroup(_ g: [(hole: PlateHole2D, spec: FastenerSpec, tapped: Bool)]) {
            for i in 0..<g.count {
                for j in (i + 1)..<g.count {
                    let w = simd_length(g[i].hole.center2D - g[j].hole.center2D) - (g[i].hole.diameterMm + g[j].hole.diameterMm) * 0.5
                    if w < minSameWeb { minSameWeb = w }
                }
            }
        }
        checkGroup(groupA)
        checkGroup(groupB)

        var minCrossWeb = Double.infinity
        var worstPairDesc = ""
        for a in groupA {
            for b in groupB {
                let w = simd_length(a.hole.center2D - b.hole.center2D) - (a.hole.diameterMm + b.hole.diameterMm) * 0.5
                if w < minCrossWeb {
                    minCrossWeb = w
                    worstPairDesc = "\(a.spec.name) ⌀\(MeshContactReport.f1(a.hole.diameterMm)) vs \(b.spec.name) ⌀\(MeshContactReport.f1(b.hole.diameterMm))"
                }
            }
        }

        var crossLimit = 3.0
        if let c = clocking, let a0 = groupA.first, let b0 = groupB.first {
            let maxTappedWeb = c.optimalMinCenterDistMm - (a0.spec.tapDrillMm + b0.spec.tapDrillMm) * 0.5
            if maxTappedWeb < 3.0 {
                crossLimit = max(1.2, maxTappedWeb - 0.35)
            }
        }

        let sameOK = minSameWeb >= 3.0 - 1e-3
        let crossOK = minCrossWeb >= crossLimit - 1e-3
        let ok = sameOK && crossOK
        let worstWeb = min(minSameWeb, minCrossWeb)
        let activeLimit = (minCrossWeb <= minSameWeb) ? crossLimit : 3.0

        return FitTestAssertion(
            id: "datum_c_hole_web",
            datum: "Datum C",
            title: "Hole-to-Hole Solid Steel Web Ligament",
            status: ok ? .pass : .fail,
            measured: String(format: "%.2f mm (%@)", worstWeb, worstPairDesc.isEmpty ? "same-pattern" : worstPairDesc),
            limit: String(format: "≥ %.2f mm", activeLimit),
            detail: ok
                ? "Minimum solid steel web between adjacent bolt holes (\(String(format: "%.2f", worstWeb)) mm) is safe for wire-EDM/machining."
                : "Solid steel web between adjacent bolt holes is only \(String(format: "%.2f", worstWeb)) mm (minimum \(String(format: "%.2f", activeLimit)) mm).",
            remediation: ok ? nil : "Use smaller tapped hole diameters (e.g. M5 ⌀4.2 mm / M3 ⌀2.5 mm) in the steel plate and/or rotate clocking to maximize hole-to-hole steel web."
        )
    }
}

