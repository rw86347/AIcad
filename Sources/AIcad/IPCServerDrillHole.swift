import Foundation
import simd

extension IPCRouter {
    /// POST /hole/drill
    /// {"x","y","z", "diameter": 8.5, "through": true, "depth": 15, "axis": "normal|x|y|z",
    ///  "normalX","normalY","normalZ", "part": "Bellhousing" (optional)}
    static func holeDrill(_ request: IPCRequest) async -> IPCResponse {
        let body = IPCRouter.jsonBody(request) ?? [:]
        func num(_ key: String) -> Double? {
            if let n = body[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { return n.doubleValue }
            if let s = body[key] as? String { return Double(s) }
            return nil
        }
        guard let x = num("x"), let y = num("y"), let z = num("z"), x.isFinite, y.isFinite, z.isFinite else {
            return .error("x, y, z must be finite numbers", status: 400)
        }
        let diameter = num("diameter") ?? 8.5
        guard diameter > 0, diameter.isFinite else { return .error("diameter must be > 0", status: 400) }
        let throughFlag: Bool = {
        var through = true
        if let b = body["through"] as? Bool { through = b }
        else if let s = body["through"] as? String { through = !["false", "blind", "no", "0"].contains(s.lowercased()) }
        if let s = (body["depthMode"] as? String)?.lowercased() { through = s != "blind" }
        return through
        }()
        let through = throughFlag
        let depth = num("depth") ?? 15.0
        guard depth > 0, depth.isFinite else { return .error("depth must be > 0", status: 400) }
        let axisRaw = ((body["axis"] as? String) ?? "normal").lowercased()
        guard let axis = DrillHoleCode.AxisChoice(rawValue: axisRaw) else {
            return .error("axis must be one of normal, x, y, z", status: 400)
        }
        let normal = SIMD3<Double>(num("normalX") ?? 0, num("normalY") ?? 0, num("normalZ") ?? 1)
        let partName = body["part"] as? String

        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let result: (Bool, String, String) = await store.drillFromIPC(
            x: x, y: y, z: z, normal: normal, diameter: diameter, through: through, depth: depth, axis: axis, partName: partName
        )
        if !result.0 { return .error(result.1, status: 422) }
        return .json(["ok": true, "status": result.1, "scad": result.2])
    }
}

extension CADStore {
    func drillFromIPC(
        x: Double, y: Double, z: Double, normal: SIMD3<Double>,
        diameter: Double, through: Bool, depth: Double,
        axis: DrillHoleCode.AxisChoice, partName: String?
    ) async -> (Bool, String, String) {
        var draft = DrillHoleDraft()
        draft.point = SIMD3(x, y, z)
        draft.normal = simd_length(normal) > 1e-12 ? normal : SIMD3(0, 0, 1)
        draft.diameter = diameter
        draft.through = through
        draft.depth = depth
        draft.axis = axis
        if let partName, !partName.isEmpty {
            guard let match = PartOpacity.match(partName, in: viewportParts, keys: mesh?.partKeys ?? []) else {
                return (false, "No part named " + partName, project.scadCode)
            }
            draft.partID = match.id
            draft.partName = match.name
        }
        let ok = await drillHole(draft)
        return (ok, statusText, project.scadCode)
    }
}
