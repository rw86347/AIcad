import Foundation

/// A part that can be clicked and made see-through in the 3D viewport.
struct ViewportPart: Equatable, Identifiable {
    /// Stable id: "part:<index>" for assembly parts, "model" for a single-part tab, "overlay" for an overlaid tab.
    var id: String
    var name: String
    /// Assembly part index, or nil for the whole model / overlay.
    var assemblyIndex: Int?
    var isOverlay: Bool
}

/// Pure helpers for per-part opacity (kept separate so they are easy to unit test).
enum PartOpacity {
    static let minimum = 0.05
    static let maximum = 1.0

    static func clamp(_ alpha: Double) -> Double {
        guard alpha.isFinite else { return maximum }
        return min(maximum, max(minimum, alpha))
    }

    /// Accepts 0.3 or 30 (percent).
    static func normalizeInput(_ value: Double) -> Double {
        clamp(value > 1.0 ? value / 100.0 : value)
    }

    /// Finds a part by id, name, key, index (1-based), or case-insensitive partial name.
    static func match(_ query: String, in parts: [ViewportPart], keys: [String] = []) -> ViewportPart? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return nil }
        if let p = parts.first(where: { $0.id.lowercased() == q }) { return p }
        if let p = parts.first(where: { $0.name.lowercased() == q }) { return p }
        let slug = q.replacingOccurrences(of: " ", with: "_")
        for (i, key) in keys.enumerated() where key.lowercased() == q || key.lowercased() == slug {
            if let p = parts.first(where: { $0.assemblyIndex == i }) { return p }
        }
        if let n = Int(q), n >= 1, n <= parts.count { return parts[n - 1] }
        return parts.first(where: { $0.name.lowercased().contains(q) })
    }
}

extension CADStore {
    /// Parts that can be selected in the current 3D view.
    var viewportParts: [ViewportPart] {
        var parts: [ViewportPart] = []
        if let mesh, mesh.assemblyPartCount >= 2 {
            for (i, rawName) in mesh.partNames.enumerated() {
                var name = rawName
                if i < mesh.partKeys.count, let tab = tabs.first(where: { $0.slug == mesh.partKeys[i] }) {
                    name = tab.name
                }
                parts.append(ViewportPart(id: "part:\(i)", name: name, assemblyIndex: i, isOverlay: false))
            }
            var seen: [String: Int] = [:]
            for i in parts.indices {
                let base = parts[i].name
                let n = (seen[base] ?? 0) + 1
                seen[base] = n
                if n > 1 { parts[i].name = "\(base) \(n)" }
            }
        } else if mesh != nil {
            parts.append(ViewportPart(id: "model", name: activeTabName, assemblyIndex: nil, isOverlay: false))
        }
        if let overlay, overlayMeshSource != nil {
            parts.append(ViewportPart(id: "overlay", name: overlay.tabName, assemblyIndex: nil, isOverlay: true))
        }
        return parts
    }

    /// True when the viewport shows more than one separately clickable part.
    var hasMultipleViewportParts: Bool { viewportParts.count >= 2 }

    func partOpacity(for id: String) -> Double {
        if id == "overlay", let overlay, partOpacities[id] == nil {
            return overlay.opacity
        }
        return partOpacities[id] ?? 1.0
    }

    var selectedViewportPart: ViewportPart? {
        guard let id = selectedPartID else { return nil }
        return viewportParts.first(where: { $0.id == id })
    }

    func selectViewportPart(id: String?) {
        if let id, !viewportParts.contains(where: { $0.id == id }) { return }
        guard selectedPartID != id else { return }
        selectedPartID = id
        partOpacityRevision += 1
    }

    @discardableResult
    func setPartOpacity(id: String, alpha: Double) -> Double {
        let value = PartOpacity.clamp(alpha)
        prepareHistoryChange()
        partOpacities[id] = value
        if id == "overlay", overlay != nil {
            overlay?.opacity = value
        }
        partOpacityRevision += 1
        pushViewHistory("Changed part opacity", coalescing: "opacity-\(id)")
        return value
    }

    func resetAllPartOpacities() {
        prepareHistoryChange()
        partOpacities.removeAll()
        partCustomColors.removeAll()
        if overlay != nil {
            overlay?.opacity = 1.0
        }
        partOpacityRevision += 1
        pushHistory("Reset part appearance")
    }

    /// Called when the active tab changes: chosen alphas last until Reset All or a tab change.
    func resetPartOpacityForTabChange() {
        partOpacities.removeAll()
        partCustomColors.removeAll()
        selectedPartID = nil
        hiddenPartIDs.removeAll()
        partTransforms.removeAll()
        partTransformRevision += 1
        partOpacityRevision += 1
    }

    func partOpacityReport() -> [String: Any] {
        let parts = viewportParts
        return [
            "ok": true,
            "activeTab": activeTabName,
            "multiPart": parts.count >= 2,
            "selectedPart": selectedViewportPart?.name ?? NSNull(),
            "selectedPartID": selectedPartID ?? NSNull(),
            "parts": parts.map { part -> [String: Any] in
                [
                    "id": part.id,
                    "name": part.name,
                    "alpha": partOpacity(for: part.id),
                    "percent": Int((partOpacity(for: part.id) * 100).rounded()),
                    "selected": part.id == selectedPartID,
                    "overlay": part.isOverlay,
                    "color": PartPalette.hex(partColorRGB(for: part.id)),
                    "customColor": partCustomColors[part.id] != nil
                ]
            }
        ]
    }
}

/// Distinct default CAD colors for assembly parts that do not declare color(...).
enum PartPalette {
    static let defaults: [(name: String, rgb: [Double])] = [
        ("Steel Blue", [0.27, 0.51, 0.71]),
        ("Light Gray", [0.78, 0.78, 0.80]),
        ("Amber", [1.00, 0.60, 0.10]),
        ("Emerald", [0.10, 0.66, 0.42]),
        ("Crimson", [0.80, 0.16, 0.25]),
        ("Purple", [0.55, 0.36, 0.78]),
        ("Teal", [0.00, 0.55, 0.55]),
        ("Gold", [0.93, 0.76, 0.20])
    ]

    static func rgb(named name: String) -> [Double]? {
        let q = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: " ", with: "")
        if let hit = defaults.first(where: { $0.name.lowercased().replacingOccurrences(of: " ", with: "") == q }) { return hit.rgb }
        if q == "orange" { return defaults[2].rgb }
        if q == "gray" || q == "grey" || q == "silver" { return defaults[1].rgb }
        if q == "green" { return defaults[3].rgb }
        if q == "red" { return defaults[4].rgb }
        if q == "blue" || q == "steelblue" { return defaults[0].rgb }
        if q.hasPrefix("#"), q.count == 7, let n = Int(q.dropFirst(), radix: 16) {
            return [Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255]
        }
        return nil
    }

    static func hex(_ rgb: [Double]) -> String {
        let c = rgb.map { Int((min(1, max(0, $0)) * 255).rounded()) }
        guard c.count >= 3 else { return "#000000" }
        return String(format: "#%02X%02X%02X", c[0], c[1], c[2])
    }
}

extension CADStore {
    /// Display color for a viewport part: custom choice, declared color(...), or a distinct default.
    func partColorRGB(for id: String) -> [Double] {
        if let custom = partCustomColors[id] { return custom }
        if id.hasPrefix("part:"), let index = Int(id.dropFirst(5)), let mesh {
            if index < mesh.partColors.count, let c = mesh.partColors[index] {
                return [c.r, c.g, c.b]
            }
            return PartPalette.defaults[index % PartPalette.defaults.count].rgb
        }
        return [0.36, 0.62, 0.86]
    }

    func setPartColor(id: String, rgb: [Double]?) {
        prepareHistoryChange()
        if let rgb, rgb.count >= 3 {
            partCustomColors[id] = Array(rgb.prefix(3)).map { min(1, max(0, $0)) }
        } else {
            partCustomColors.removeValue(forKey: id)
        }
        partOpacityRevision += 1
        pushViewHistory("Changed part color", coalescing: "color-\(id)")
    }
}
