
extension IPCRouter {
    /// POST /part/transform
    /// {"part": "Bellhousing"} selects a part first (optional).
    /// {"mode": "slide|rotate|resize", "axis": "free|x|y|z"}
    /// {"step": n} nudges: slide mm (sign = direction), rotate degrees, resize percent (+/-).
    /// {"direction": -1|1} optional sign for step.
    /// {"dx","dy","dz","rx","ry","rz","scale"} sets the pending delta directly.
    /// {"apply": true} writes the pending transform into the code; {"reset": true} clears it.
    /// {"hidden": true|false} toggles visibility of "part"; {"showAll": true} unhides every part.
    static func partTransformEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = IPCRouter.jsonBody(request) ?? [:]
        @Sendable func num(_ key: String) -> Double? {
            if let d = body[key] as? Double { return d }
            if let i = body[key] as? Int { return Double(i) }
            if let s = body[key] as? String { return Double(s) }
            return nil
        }
        let selectionError: String? = await MainActor.run {
            if let part = body["part"] as? String, !part.isEmpty {
                let parts = store.viewportParts
                guard let match = PartOpacity.match(part, in: parts, keys: store.mesh?.partKeys ?? []) else {
                    return "No part named \(part)"
                }
                store.selectViewportPart(id: match.id)
            }
            if (body["showAll"] as? Bool) == true { store.showAllParts() }
            if let hidden = body["hidden"] as? Bool, let id = store.selectedPartID {
                store.setPartHidden(id: id, hidden: hidden)
            }
            if let mode = (body["mode"] as? String)?.lowercased() {
                guard let m = PartTransformMode(rawValue: mode == "move" ? "slide" : (mode == "scale" ? "resize" : mode)) else {
                    return "mode must be slide, rotate, or resize"
                }
                store.setPartTransformMode(m)
            }
            if let axis = (body["axis"] as? String)?.lowercased() {
                guard let a = PartAxis(rawValue: axis) else { return "axis must be free, x, y, or z" }
                store.setPartTransformAxis(a)
            }
            return nil
        }
        if let selectionError { return .error(selectionError, status: 400) }

        await MainActor.run {
            if (body["reset"] as? Bool) == true { store.resetSelectedPartTransform() }
            let keys = ["dx", "dy", "dz", "rx", "ry", "rz", "scale"]
            if keys.contains(where: { body[$0] != nil }) {
                store.updateSelectedPartTransform { t in
                    if let v = num("dx") { t.dx = v }
                    if let v = num("dy") { t.dy = v }
                    if let v = num("dz") { t.dz = v }
                    if let v = num("rx") { t.rx = v }
                    if let v = num("ry") { t.ry = v }
                    if let v = num("rz") { t.rz = v }
                    if let v = num("scale"), v > 0 { t.scale = v }
                }
            }
            if let step = num("step"), step != 0 {
                let sign = (num("direction") ?? 1) < 0 ? -1.0 : 1.0
                switch store.partTransformMode {
                case .slide:
                    let axis = store.partTransformAxis == .free ? PartAxis.x : store.partTransformAxis
                    store.slideSelectedPart(sign: step < 0 ? -sign : sign, naturalAxis: axis, step: abs(step))
                case .rotate:
                    store.rotateSelectedPart(degrees: step * sign)
                case .resize:
                    let factor = 1 + abs(step) / 100
                    let grow = (step > 0) == (sign > 0)
                    store.resizeSelectedPart(factor: grow ? factor : 1 / factor)
                }
            }
        }
        if (body["apply"] as? Bool) == true {
            _ = await store.applySelectedPartTransform()
        }
        return await MainActor.run { .json(store.partTransformReport()) }
    }

    static func partTransformGet() async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        return await MainActor.run { .json(store.partTransformReport()) }
    }
}
