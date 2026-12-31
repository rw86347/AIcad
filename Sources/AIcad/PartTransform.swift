import Foundation
import simd

enum PartTransformMode: String, CaseIterable {
    case slide, rotate, resize
    var title: String {
        switch self {
        case .slide: return "Slide"
        case .rotate: return "Rotate"
        case .resize: return "Resize"
        }
    }
}

enum PartAxis: String, CaseIterable {
    case free, x, y, z
    var title: String { self == .free ? "Free" : rawValue.uppercased() }
}

extension PartTransformOverride: Codable {}

/// Pending live GPU transform for one part, relative to the currently rendered mesh.
/// Rotation and scale pivot around the part's own bounding-box center.
struct PartTransformOverride: Equatable {
    var dx = 0.0
    var dy = 0.0
    var dz = 0.0
    var rx = 0.0
    var ry = 0.0
    var rz = 0.0
    var scale = 1.0

    var isIdentity: Bool {
        abs(dx) < 1e-9 && abs(dy) < 1e-9 && abs(dz) < 1e-9 &&
        abs(rx) < 1e-9 && abs(ry) < 1e-9 && abs(rz) < 1e-9 && abs(scale - 1) < 1e-12
    }

    var readout: String {
        func f(_ v: Double, _ d: Int = 1) -> String { String(format: "%." + String(d) + "f", v) }
        return "ΔPos (\(f(dx)), \(f(dy)), \(f(dz))) mm · Rot (\(f(rx))°, \(f(ry))°, \(f(rz))°) · Scale \(f(scale, 3))×"
    }
}

/// Row-major 4x4 affine matrix (OpenSCAD multmatrix convention).
struct Affine4: Equatable {
    var m: [Double]

    static let identity = Affine4(m: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    static func translation(_ x: Double, _ y: Double, _ z: Double) -> Affine4 {
        Affine4(m: [1, 0, 0, x, 0, 1, 0, y, 0, 0, 1, z, 0, 0, 0, 1])
    }

    static func scale(_ s: Double) -> Affine4 {
        Affine4(m: [s, 0, 0, 0, 0, s, 0, 0, 0, 0, s, 0, 0, 0, 0, 1])
    }

    /// OpenSCAD rotate([rx, ry, rz]) = Rz * Ry * Rx, angles in degrees.
    static func rotation(rx: Double, ry: Double, rz: Double) -> Affine4 {
        let a = rx * .pi / 180, b = ry * .pi / 180, c = rz * .pi / 180
        let rxm = Affine4(m: [1, 0, 0, 0, 0, cos(a), -sin(a), 0, 0, sin(a), cos(a), 0, 0, 0, 0, 1])
        let rym = Affine4(m: [cos(b), 0, sin(b), 0, 0, 1, 0, 0, -sin(b), 0, cos(b), 0, 0, 0, 0, 1])
        let rzm = Affine4(m: [cos(c), -sin(c), 0, 0, sin(c), cos(c), 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])
        return rzm * rym * rxm
    }

    static func * (l: Affine4, r: Affine4) -> Affine4 {
        var out = [Double](repeating: 0, count: 16)
        for i in 0..<4 {
            for j in 0..<4 {
                var s = 0.0
                for k in 0..<4 { s += l.m[i * 4 + k] * r.m[k * 4 + j] }
                out[i * 4 + j] = s
            }
        }
        return Affine4(m: out)
    }

    func apply(_ p: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(m[0] * p.x + m[1] * p.y + m[2] * p.z + m[3],
              m[4] * p.x + m[5] * p.y + m[6] * p.z + m[7],
              m[8] * p.x + m[9] * p.y + m[10] * p.z + m[11])
    }

    var isIdentity: Bool {
        zip(m, Affine4.identity.m).allSatisfy { abs($0 - $1) < 1e-9 }
    }

    /// Column-major matrix for SceneKit. Geometry coordinates share the OpenSCAD axes.
    var simd: simd_float4x4 {
        let d = floatMatrix
        return simd_float4x4(columns: (SIMD4<Float>(d.columns.0), SIMD4<Float>(d.columns.1), SIMD4<Float>(d.columns.2), SIMD4<Float>(d.columns.3)))
    }

    var floatMatrix: simd_double4x4 {
        simd_double4x4(columns: (
            SIMD4(m[0], m[4], m[8], m[12]),
            SIMD4(m[1], m[5], m[9], m[13]),
            SIMD4(m[2], m[6], m[10], m[14]),
            SIMD4(m[3], m[7], m[11], m[15])
        ))
    }

    func multmatrixCall() -> String {
        func f(_ v: Double) -> String {
            let r = (v * 1e9).rounded() / 1e9
            if r == r.rounded() && abs(r) < 1e15 { return String(Int(r)) }
            return String(format: "%.9g", r)
        }
        let rows = (0..<4).map { i in "[" + (0..<4).map { j in f(m[i * 4 + j]) }.joined(separator: ", ") + "]" }
        return "multmatrix([" + rows.joined(separator: ", ") + "])"
    }
}

enum PartTransformMath {
    /// translate(C + d) rotate(r) scale(s) translate(-C)
    static func delta(_ t: PartTransformOverride, center c: SIMD3<Double>) -> Affine4 {
        Affine4.translation(c.x + t.dx, c.y + t.dy, c.z + t.dz)
            * Affine4.rotation(rx: t.rx, ry: t.ry, rz: t.rz)
            * Affine4.scale(t.scale)
            * Affine4.translation(-c.x, -c.y, -c.z)
    }

    static func slideStep(shift: Bool, option: Bool, command: Bool, control: Bool) -> Double {
        if command || control { return 0.1 }
        if shift { return 5.0 }
        if option { return 0.2 }
        return 1.0
    }

    static func rotateStep(shift: Bool, option: Bool, command: Bool, control: Bool) -> Double {
        if command || control { return 90 }
        if shift { return 15 }
        if option { return 1 }
        return 5
    }

    static func resizeFactor(grow: Bool, shift: Bool, option: Bool, command: Bool, control: Bool) -> Double {
        let pct: Double
        if command || control { pct = 0.005 }
        else if shift { pct = 0.10 }
        else if option { pct = 0.01 }
        else { pct = 0.05 }
        return grow ? 1 + pct : 1 / (1 + pct)
    }
}

/// Who receives arrow keys: laser dot > overlay > selected part.
enum KeyboardRouteTarget: Equatable {
    case laserDot, overlay, selectedPart, none
}

enum KeyboardRouter {
    static func target(laserDotActive: Bool, overlayPresent: Bool, partSelected: Bool) -> KeyboardRouteTarget {
        if laserDotActive { return .laserDot }
        if overlayPresent { return .overlay }
        if partSelected { return .selectedPart }
        return .none
    }
}
