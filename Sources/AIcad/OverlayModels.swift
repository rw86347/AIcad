import Foundation
import simd

// MARK: - Overlay state

/// A second tab shown translucently in the active 3D viewport so the user can judge placement.
/// The transform is in the active tab's OpenSCAD coordinates and matches
/// translate([x, y, z]) rotate([rx, ry, rz]) scale(s) <slug>();
struct OverlayState: Codable, Equatable {
    var tabID: UUID
    var tabName: String
    var tabSlug: String
    var color: String = "orange"
    var opacity: Double = 0.68
    var translateX: Double = 0
    var translateY: Double = 0
    var translateZ: Double = 0
    var rotateX: Double = 0
    var rotateY: Double = 0
    var rotateZ: Double = 0
    var scale: Double = 1.0
    var lockX: Bool = false
    var lockY: Bool = false
    var lockZ: Bool = false

    init(
        tabID: UUID,
        tabName: String,
        tabSlug: String,
        color: String = "orange",
        opacity: Double = 0.68,
        translateX: Double = 0,
        translateY: Double = 0,
        translateZ: Double = 0,
        rotateX: Double = 0,
        rotateY: Double = 0,
        rotateZ: Double = 0,
        scale: Double = 1.0,
        lockX: Bool = false,
        lockY: Bool = false,
        lockZ: Bool = false
    ) {
        self.tabID = tabID
        self.tabName = tabName
        self.tabSlug = tabSlug
        self.color = OverlayColor.normalize(color)
        self.opacity = min(1, max(0.05, opacity))
        self.translateX = translateX
        self.translateY = translateY
        self.translateZ = translateZ
        self.rotateX = rotateX
        self.rotateY = rotateY
        self.rotateZ = rotateZ
        self.scale = scale
        self.lockX = lockX
        self.lockY = lockY
        self.lockZ = lockZ
    }

    private static func f2(_ v: Double) -> String { String(format: "%.2f", abs(v) < 0.005 ? 0 : v) }
    private static func f1(_ v: Double) -> String { String(format: "%.1f", abs(v) < 0.05 ? 0 : v) }

    /// "translate([-8.00, 12.00, 8.00]) rotate([0.0, 0.0, 0.0]) scale(0.42)"
    var transformText: String {
        var s = "translate([\(Self.f2(translateX)), \(Self.f2(translateY)), \(Self.f2(translateZ))]) rotate([\(Self.f1(rotateX)), \(Self.f1(rotateY)), \(Self.f1(rotateZ))])"
        if abs(scale - 1) > 0.0005 {
            s += " scale(\(Self.f2(scale)))"
        }
        return s
    }

    /// Full OpenSCAD call for the overlay tab at the current placement.
    var callText: String { "\(transformText) \(tabSlug)();" }

    /// Message sent back to Grok with the exact placement.
    func placementMessage(instruction: String? = nil, operation: String? = nil) -> String {
        var text = "Overlay placement for tab \"\(tabName)\" (use <parts/\(tabSlug).scad>; \(tabSlug)();): \(transformText)"
        if let operation {
            switch operation {
            case "subtract":
                text += "\nSubtract the \(tabName) tab from the current tab at exactly this placement: difference() { <current model>; \(callText) }"
            case "union":
                text += "\nUnion (add) the \(tabName) tab to the current tab at exactly this placement: union() { <current model>; \(callText) }"
            default:
                break
            }
        }
        if let instruction, !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text += "\n" + instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        text += "\nUse this exact transform for the \(tabSlug)() module."
        if operation == "subtract" {
            text += " Return the full updated model."
        } else {
            text += " Keep the current source tab unchanged. Use create_tab to create or update a separate Assembly tab that references both tabs, with distinct colors."
        }
        return text
    }

    /// 4x4 matrix (column vectors) applying scale, then rotate X, Y, Z (OpenSCAD order), then translate.
    var matrix: simd_double4x4 {
        let s = simd_double4x4(diagonal: SIMD4(scale, scale, scale, 1))
        let ax = rotateX * .pi / 180, ay = rotateY * .pi / 180, az = rotateZ * .pi / 180
        let rx = simd_double4x4(rows: [
            SIMD4(1, 0, 0, 0),
            SIMD4(0, cos(ax), -sin(ax), 0),
            SIMD4(0, sin(ax), cos(ax), 0),
            SIMD4(0, 0, 0, 1)
        ])
        let ry = simd_double4x4(rows: [
            SIMD4(cos(ay), 0, sin(ay), 0),
            SIMD4(0, 1, 0, 0),
            SIMD4(-sin(ay), 0, cos(ay), 0),
            SIMD4(0, 0, 0, 1)
        ])
        let rz = simd_double4x4(rows: [
            SIMD4(cos(az), -sin(az), 0, 0),
            SIMD4(sin(az), cos(az), 0, 0),
            SIMD4(0, 0, 1, 0),
            SIMD4(0, 0, 0, 1)
        ])
        var t = matrix_identity_double4x4
        t.columns.3 = SIMD4(translateX, translateY, translateZ, 1)
        return t * rz * ry * rx * s
    }
}


// MARK: - Axis locks and compatible decoding

extension OverlayState {
    private enum CodingKeys: String, CodingKey {
        case tabID, tabName, tabSlug, color, opacity
        case translateX, translateY, translateZ
        case rotateX, rotateY, rotateZ, scale
        case lockX, lockY, lockZ
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            tabID: try c.decode(UUID.self, forKey: .tabID),
            tabName: try c.decode(String.self, forKey: .tabName),
            tabSlug: try c.decode(String.self, forKey: .tabSlug)
        )
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "orange"
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.68
        translateX = try c.decodeIfPresent(Double.self, forKey: .translateX) ?? 0
        translateY = try c.decodeIfPresent(Double.self, forKey: .translateY) ?? 0
        translateZ = try c.decodeIfPresent(Double.self, forKey: .translateZ) ?? 0
        rotateX = try c.decodeIfPresent(Double.self, forKey: .rotateX) ?? 0
        rotateY = try c.decodeIfPresent(Double.self, forKey: .rotateY) ?? 0
        rotateZ = try c.decodeIfPresent(Double.self, forKey: .rotateZ) ?? 0
        scale = try c.decodeIfPresent(Double.self, forKey: .scale) ?? 1
        lockX = try c.decodeIfPresent(Bool.self, forKey: .lockX) ?? false
        lockY = try c.decodeIfPresent(Bool.self, forKey: .lockY) ?? false
        lockZ = try c.decodeIfPresent(Bool.self, forKey: .lockZ) ?? false
    }

    /// With X and Y locked, vertical mouse movement and Up/Down arrows move Z.
    var usesZForVerticalMovement: Bool { lockX && lockY && !lockZ }

    /// Shared clamping for mouse drags, keyboard nudges, steppers, and IPC.
    func clampedDelta(dx: Double = 0, dy: Double = 0, dz: Double = 0) -> SIMD3<Double> {
        SIMD3<Double>(lockX ? 0 : dx, lockY ? 0 : dy, lockZ ? 0 : dz)
    }

    mutating func applyNudge(dx: Double = 0, dy: Double = 0, dz: Double = 0) {
        let d = clampedDelta(dx: dx, dy: dy, dz: dz)
        if !lockX { translateX += d.x }
        if !lockY { translateY += d.y }
        if !lockZ { translateZ += d.z }
    }
}

enum OverlayColor {
    static let all = ["orange", "green", "purple", "yellow", "cyan"]

    static func normalize(_ value: String?) -> String {
        guard let value else { return "orange" }
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if v == "coral" || v == "coral-orange" || v == "coral orange" { return "orange" }
        return all.contains(v) ? v : "orange"
    }

    static func rgb(_ name: String) -> SIMD3<Double> {
        switch normalize(name) {
        case "green": return SIMD3(0.15, 0.9, 0.25)
        case "purple": return SIMD3(0.66, 0.33, 0.97)
        case "yellow": return SIMD3(1.0, 0.88, 0.1)
        case "cyan": return SIMD3(0.05, 0.85, 0.95)
        default: return SIMD3(1.0, 0.45, 0.18) // coral orange
        }
    }
}

// MARK: - Pending laser dot

/// A laser dot that has been placed but not yet confirmed with Done.
struct PendingPinFlow: Equatable {
    var pending: PinPoint?

    /// Places the pending dot, or moves it (keeping its id, label, and color) if one is already pending.
    mutating func placeOrMove(label: String, color: String, x: Double, y: Double, z: Double, normalX: Double, normalY: Double, normalZ: Double, partID: String? = nil, partName: String? = nil) {
        if var existing = pending {
            existing.x = x
            existing.y = y
            existing.z = z
            existing.normalX = normalX
            existing.normalY = normalY
            existing.normalZ = normalZ
            if let partID { existing.partID = partID }
            if let partName { existing.partName = partName }
            pending = existing
        } else {
            pending = PinPoint(label: label, x: x, y: y, z: z, normalX: normalX, normalY: normalY, normalZ: normalZ, color: color, partID: partID, partName: partName)
        }
    }

    /// Confirms and returns the pending dot, clearing it.
    mutating func confirm() -> PinPoint? {
        defer { pending = nil }
        return pending
    }

    mutating func cancel() {
        pending = nil
    }
}
