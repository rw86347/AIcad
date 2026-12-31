import Foundation
import AppKit

// MARK: - Pins

/// A point the user clicked on the model, in OpenSCAD millimeter coordinates.
struct PinPoint: Codable, Equatable, Identifiable {
    var id: UUID
    var label: String
    var x: Double
    var y: Double
    var z: Double
    var normalX: Double
    var normalY: Double
    var normalZ: Double
    var createdAt: Date
    var color: String
    /// True for a laser dot in open space, such as the center of a bore.
    var floating: Bool
    /// ViewportPart.id of the part this dot sits on (e.g. "part:0", "part:1", "model").
    var partID: String?
    /// Human-readable part name (e.g. "Transmission", "Bellhousing").
    var partName: String?

    init(
        id: UUID = UUID(),
        label: String,
        x: Double,
        y: Double,
        z: Double,
        normalX: Double = 0,
        normalY: Double = 0,
        normalZ: Double = 1,
        createdAt: Date = Date(),
        color: String = "red",
        floating: Bool = false,
        partID: String? = nil,
        partName: String? = nil
    ) {
        self.id = id
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.x = x
        self.y = y
        self.z = z
        self.normalX = normalX
        self.normalY = normalY
        self.normalZ = normalZ
        self.createdAt = createdAt
        self.color = LaserColor.normalize(color)
        self.floating = floating
        self.partID = partID
        self.partName = partName
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, x, y, z, normalX, normalY, normalZ, createdAt, color, floating, partID, partName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        x = try c.decode(Double.self, forKey: .x)
        y = try c.decode(Double.self, forKey: .y)
        z = try c.decode(Double.self, forKey: .z)
        normalX = try c.decode(Double.self, forKey: .normalX)
        normalY = try c.decode(Double.self, forKey: .normalY)
        normalZ = try c.decode(Double.self, forKey: .normalZ)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        color = LaserColor.normalize(try c.decodeIfPresent(String.self, forKey: .color))
        floating = try c.decodeIfPresent(Bool.self, forKey: .floating) ?? false
        partID = try c.decodeIfPresent(String.self, forKey: .partID)
        partName = try c.decodeIfPresent(String.self, forKey: .partName)
    }

    var normalizedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var partBadgeText: String? {
        guard let partName else { return nil }
        let t = partName.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    var displayName: String {
        if let part = partBadgeText {
            return "\(color) laser dot (\(label) · \(part))"
        }
        return "\(color) laser dot (\(label))"
    }

    var coordinateText: String {
        String(format: "(%.2f, %.2f, %.2f) mm", x, y, z)
    }

    var coordinateTextOneDecimal: String {
        String(format: "(%.1f, %.1f, %.1f) mm", x, y, z)
    }

    var normalText: String {
        String(format: "(%.3f, %.3f, %.3f)", normalX, normalY, normalZ)
    }
}

// MARK: - Imported asset

struct ImportedAssetInfo: Codable, Equatable {
    /// File name inside assets/, e.g. "vase.stl".
    var fileName: String
    var originalName: String
    var originalFormat: String
    /// Raw bounds of the imported file, before normalization.
    var rawMinX: Double
    var rawMinY: Double
    var rawMinZ: Double
    var rawMaxX: Double
    var rawMaxY: Double
    var rawMaxZ: Double
    var triangleCount: Int

    var sizeX: Double { rawMaxX - rawMinX }
    var sizeY: Double { rawMaxY - rawMinY }
    var sizeZ: Double { rawMaxZ - rawMinZ }
    var centerX: Double { (rawMinX + rawMaxX) / 2 }
    var centerY: Double { (rawMinY + rawMaxY) / 2 }

    var dimensionsText: String {
        String(format: "%.2f x %.2f x %.2f mm", sizeX, sizeY, sizeZ)
    }

    /// Bounds after centering X/Y and resting on Z = 0.
    var normalizedBoundsText: String {
        String(
            format: "X: [%.2f, %.2f], Y: [%.2f, %.2f], Z: [0, %.2f]",
            -sizeX / 2, sizeX / 2, -sizeY / 2, sizeY / 2, sizeZ
        )
    }

    func starterSCAD() -> String {
        let name = originalName
        return """
        // Imported base object: \(name) (\(dimensionsText))
        // Normalized: centered on X/Y, resting flat on Z = 0.
        // Normalized bounds: \(normalizedBoundsText)
        module imported_part() {
            translate([\(fmt(-centerX)), \(fmt(-centerY)), \(fmt(-rawMinZ))])
                import("assets/\(fileName)", convexity = 10);
        }

        difference() {
            union() {
                imported_part();
                // Additions go here
            }
            // Subtractions go here
        }

        """
    }

    private func fmt(_ v: Double) -> String {
        if abs(v) < 0.00005 { return "0" }
        var s = String(format: "%.4f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}

// MARK: - History

struct HistoryViewState: Codable, Equatable {
    var opacities: [String: Double] = [:]
    var colors: [String: [Double]] = [:]
    var transforms: [String: PartTransformOverride] = [:]
    var hidden: Set<String> = []
    var overlay: OverlayState? = nil
    var drawing: Drawing2DDocument? = nil
}

struct HistoryLinkedCode: Codable, Equatable {
    var tabID: UUID
    var before: String
    var after: String
}

final class HistoryDeletedTab: Codable, Equatable {
    var tab: ProjectTab
    var index: Int

    init(tab: ProjectTab, index: Int) {
        self.tab = tab
        self.index = index
    }

    static func == (lhs: HistoryDeletedTab, rhs: HistoryDeletedTab) -> Bool {
        lhs.tab == rhs.tab && lhs.index == rhs.index
    }
}

struct HistoryTransition: Codable, Equatable {
    var linked: [HistoryLinkedCode] = []
    var deletedTab: HistoryDeletedTab? = nil
}

struct HistoryEntry: Codable, Equatable, Identifiable {
    var id: UUID
    var timestamp: Date
    var summary: String
    var scadCode: String
    var pins: [PinPoint]
    var importedAsset: ImportedAssetInfo?
    var messageCount: Int
    var view: HistoryViewState? = nil
    var transition: HistoryTransition? = nil

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        summary: String,
        scadCode: String,
        pins: [PinPoint],
        importedAsset: ImportedAssetInfo?,
        messageCount: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.summary = summary
        self.scadCode = scadCode
        self.pins = pins
        self.importedAsset = importedAsset
        self.messageCount = messageCount
    }
}

/// Unbounded undo/redo history.
struct HistoryStack: Codable, Equatable {
    var entries: [HistoryEntry] = []
    var index: Int = -1

    var canUndo: Bool { index > 0 }
    var canRedo: Bool { index >= 0 && index < entries.count - 1 }
    var current: HistoryEntry? { (index >= 0 && index < entries.count) ? entries[index] : nil }

    mutating func reset() {
        entries = []
        index = -1
    }

    /// Pushes a new state, dropping any redo states after the current index.
    mutating func push(_ entry: HistoryEntry) {
        if index < entries.count - 1 && index >= -1 {
            entries.removeSubrange((index + 1)..<entries.count)
        }
        entries.append(entry)
        index = entries.count - 1
    }

    mutating func undo() -> HistoryEntry? {
        guard canUndo else { return nil }
        index -= 1
        return entries[index]
    }

    mutating func redo() -> HistoryEntry? {
        guard canRedo else { return nil }
        index += 1
        return entries[index]
    }

    mutating func jump(to newIndex: Int) -> HistoryEntry? {
        guard newIndex >= 0, newIndex < entries.count else { return nil }
        index = newIndex
        return entries[index]
    }
}

// MARK: - Grok actions

struct AIcadAction: Equatable {
    var action: String
    var label: String?
    var prompt: String?
    var color: String? = nil
    /// overlay_tab fields.
    var tab: String? = nil
    var translate: [Double]? = nil
    var rotate: [Double]? = nil
    var scale: Double? = nil
    var opacity: Double? = nil
    /// place_pin fields, in OpenSCAD millimeters.
    var x: Double? = nil
    var y: Double? = nil
    var z: Double? = nil
    var snap_to_surface: Bool? = nil
    /// create_tab fields.
    var name: String? = nil
    var scad: String? = nil
    var select: Bool? = nil
    /// run_fit_test fields.
    var assembly: String? = nil
    var plate: String? = nil
    var partA: String? = nil
    var partB: String? = nil
    /// run_fit_test manufacturing process (wire_edm, cnc, 3d_print, auto).
    var process: String? = nil
    /// camera_inspect fields.
    var views: [String]? = nil
    var view: String? = nil
    var yawDeg: Double? = nil
    var pitchDeg: Double? = nil
    var zoom: Double? = nil
    /// verify_holes fields.
    var holeIndices: [Int]? = nil
    /// create_2d_drawing / export_edm_dxf fields.
    var sourceTab: String? = nil
    var title: String? = nil
    var outputPath: String? = nil
    var exportDXF: Bool? = nil
    var drawingSpecJSON: String? = nil
    /// ask_question multiple-choice fields.
    var options: [String]? = nil
    var allowOther: Bool? = nil
    /// create_tab / create_mockup temporary mockup flag.
    var isMockup: Bool? = nil
    /// measure_part fields.
    var axis: String? = nil
    var stations: [Double]? = nil
    /// run_geometry_script Python source code.
    var code: String? = nil
    var featureType: String? = nil
    var axialStart: Double? = nil
    var axialEnd: Double? = nil
    var standard: String? = nil
    var useOEM: Bool? = nil
    var apply: Bool? = nil

    /// True when this action gathers geometry/visual measurements inside the multi-step AI agent loop.
    var isInspectionToolAction: Bool {
        switch action {
        case "measure_part", "run_geometry_script", "geometry_script", "python_inspect", "camera_inspect", "assembly_fit_test", "reconstruct_feature":
            return true
        default:
            return false
        }
    }

    var drawingSpec: [String: Any]? {
        guard let raw = drawingSpecJSON, let data = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return dict
    }

    // MARK: - Laser dot proposals

    static func isBoolean(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    static func coordinate(_ value: Any?) -> Double? {
        guard !isBoolean(value), let v = number(value), v.isFinite, Float(v).isFinite else { return nil }
        return v
    }

    static func boolValue(_ value: Any?) -> Bool? {
        guard let value else { return nil }
        if isBoolean(value), let n = value as? NSNumber { return n.boolValue }
        if let b = value as? Bool { return b }
        if let s = value as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    /// Accepts an array of strings (or {label|text|title} objects) and returns trimmed, de-duplicated labels.
    static func stringList(_ value: Any?) -> [String]? {
        guard let arr = value as? [Any] else { return nil }
        var out: [String] = []
        for item in arr {
            var label: String?
            if let s = item as? String { label = s }
            else if let d = item as? [String: Any] {
                label = (d["label"] as? String) ?? (d["text"] as? String) ?? (d["title"] as? String) ?? (d["value"] as? String)
            } else if let n = item as? NSNumber, !isBoolean(n) { label = n.stringValue }
            if let cleaned = cleaned(label), !out.contains(cleaned) { out.append(cleaned) }
        }
        return out.isEmpty ? nil : out
    }

    static func cleaned(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    var pinCoordinates: [Double]? {
        guard let x = Self.coordinate(x), let y = Self.coordinate(y), let z = Self.coordinate(z) else { return nil }
        return [x, y, z]
    }

    func descriptiveMessage(resolvedPin: PinPoint? = nil, overlayTabName: String? = nil) -> String {
        let chosen = LaserColor.normalize(color)
        let note = Self.cleaned(prompt)
        switch action {
        case "place_pin":
            let values = resolvedPin.map { [$0.x, $0.y, $0.z] } ?? pinCoordinates
            guard let values, values.count == 3 else {
                return "I couldn't place the laser dot because I didn't provide valid coordinates."
            }
            let pinName = resolvedPin?.label ?? Self.cleaned(label) ?? "Proposed location"
            let pinColor = resolvedPin?.color ?? chosen
            let coordinates = String(format: "(%.2f, %.2f, %.2f) mm", values[0], values[1], values[2])
            let floating = resolvedPin?.floating ?? (snap_to_surface == false)
            let location = floating ? " in open space" : ""
            let text = "I placed a \(pinColor) laser dot (\(pinName)) at \(coordinates)\(location) for you to review—drag it if needed, then click Done ✓."
            if let note { return text + " " + note }
            return text
        case "request_pin":
            if let note { return note }
            let suffix = Self.cleaned(label).map { " (\($0))" } ?? ""
            return "Please click on the 3D model to place a \(chosen) laser dot\(suffix), then click Done ✓."
        case "overlay_tab":
            let tabName = Self.cleaned(overlayTabName) ?? Self.cleaned(tab) ?? "another tab"
            var text = "I'm overlaying \(tabName) on the current model"
            if let overlayColor = Self.cleaned(color)?.lowercased() {
                text += " in \(overlayColor)"
            }
            text += "."
            if let translate, translate.count == 3 {
                text += String(format: " Position: (%.2f, %.2f, %.2f) mm.", translate[0], translate[1], translate[2])
            }
            text += " " + (note ?? "Drag it into position to adjust the placement.")
            return text
        case "find_spline":
            return "CT-scanning the 3D mesh to locate the exact spline / shaft tip."
        case "camera_inspect":
            return "Captured inspection views."
        case "verify_holes":
            return "Starting per-hole confirmation, daylight ray test, and 3D bolt insertion verification."
        case "create_2d_drawing":
            return "Created the classic green-on-black 2D AutoCAD wire-EDM drawing."
        case "export_edm_dxf":
            return "Exported the wire-EDM AutoCAD R2000 (.dxf) file in millimeters."
        case "run_fit_test":
            return "Running the automated CAD Fit-Test Suite (Datum A flush faces, Datum B coaxial centering, Datum C virtual bolt & nut clearance)."
        case "assembly_fit_test":
            return "Running the Multi-Part Assembly Fit-Test (pairwise 3D interference, ASME Y14.5 coaxiality, ISO 286 clearance, and SAE J499 spline/keyway clocking)."
        case "reconstruct_feature":
            return "Reconstructing a clean parametric feature from the scanned 3D mesh."
        case "create_mockup":
            let mockName = AIcadAction.cleaned(name) ?? AIcadAction.cleaned(tab) ?? "Mockup"
            return "I opened a temporary Mockup tab (\(mockName)) for you to check. Is this right?"
        case "create_tab":
            guard let tabName = AIcadAction.cleaned(name) ?? AIcadAction.cleaned(tab) else {
                return "I couldn't create a tab because I didn't provide a tab name."
            }
            let mode = select == false ? " in the background" : ""
            let text = "I prepared the \(tabName) tab\(mode)."
            if let note { return text + " " + note }
            return text
        case "ask_question":
            return note ?? "I need a little more information before continuing. Could you clarify what you'd like me to do?"
        case "confirm_result":
            return note ?? "Please check the model and tell me whether it looks right or needs any changes."
        default:
            if let note { return note }
            let readable = action.replacingOccurrences(of: "_", with: " ")
            return "I received the \"\(readable)\" action. Please tell me if you need anything else."
        }
    }

    static func numbers(_ value: Any?) -> [Double]? {
        if let arr = value as? [Any] {
            let nums = arr.compactMap { v -> Double? in
                if let d = v as? Double { return d }
                if let i = v as? Int { return Double(i) }
                if let s = v as? String { return Double(s) }
                return nil
            }
            return nums.count == arr.count ? nums : nil
        }
        if let d = value as? Double { return [d, d, d] }
        if let i = value as? Int { return [Double(i), Double(i), Double(i)] }
        return nil
    }

    static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

enum AIcadActionParser {
    /// Parses fenced aicad-action blocks from a Grok reply.
    static func parse(from text: String) -> [AIcadAction] {
        let blocks = GrokService.fencedBlocks(in: text)
        var actions: [AIcadAction] = []
        for block in blocks where block.language.lowercased() == "aicad-action" {
            for json in actionObjects(in: block.body) {
                if let parsed = parseObject(json) { actions.append(parsed) }
            }
        }
        return actions
    }

    /// Escapes literal control characters inside JSON strings, which some models emit for multiline code.
    private static func escapingControlCharacters(_ text: String) -> String {
        var out = ""
        var inString = false
        var escaped = false
        for ch in text.unicodeScalars {
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                } else if ch == "\n" {
                    out += "\\n"
                    continue
                } else if ch == "\r" {
                    out += "\\r"
                    continue
                } else if ch == "\t" {
                    out += "\\t"
                    continue
                }
            } else if ch == "\"" {
                inString = true
            }
            out.unicodeScalars.append(ch)
        }
        return out
    }

    /// Accepts one JSON object, an array of objects, or several consecutive objects in one block.
    private static func actionObjects(in body: String) -> [[String: Any]] {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        func decode(_ value: String) -> Any? {
            guard let data = value.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        func flatten(_ value: Any?) -> [[String: Any]] {
            if let dict = value as? [String: Any] {
                if dict["action"] == nil, let nested = dict["actions"] as? [Any] {
                    return nested.compactMap { $0 as? [String: Any] }
                }
                return [dict]
            }
            if let array = value as? [Any] {
                return array.compactMap { $0 as? [String: Any] }
            }
            return []
        }
        if let value = decode(text) { return flatten(value) }
        let repaired = escapingControlCharacters(text)
        if let value = decode(repaired) { return flatten(value) }

        // Several consecutive JSON objects.
        var result: [[String: Any]] = []
        var depth = 0
        var inString = false
        var escaped = false
        var current = ""
        for ch in repaired {
            if depth == 0 && ch != "{" && ch != "[" { continue }
            current.append(ch)
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
            } else if ch == "{" || ch == "[" {
                depth += 1
            } else if ch == "}" || ch == "]" {
                depth -= 1
                if depth == 0 {
                    result.append(contentsOf: flatten(decode(current)))
                    current = ""
                }
            }
        }
        return result
    }

    private static func parseObject(_ json: [String: Any]) -> AIcadAction? {
            guard let action = json["action"] as? String else { return nil }
            var parsed = AIcadAction(
                action: action.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                label: json["label"] as? String,
                prompt: json["prompt"] as? String,
                color: json["color"] as? String
            )
            parsed.tab = (json["tab"] as? String) ?? (json["tabName"] as? String) ?? (json["slug"] as? String)
            parsed.translate = AIcadAction.numbers(json["translate"])
            parsed.rotate = AIcadAction.numbers(json["rotate"])
            parsed.scale = AIcadAction.number(json["scale"]) ?? AIcadAction.numbers(json["scale"])?.first
            parsed.opacity = AIcadAction.number(json["opacity"])
            parsed.x = AIcadAction.coordinate(json["x"])
            parsed.y = AIcadAction.coordinate(json["y"])
            parsed.z = AIcadAction.coordinate(json["z"])
            if parsed.pinCoordinates == nil, let position = json["position"] as? [Any], position.count == 3 {
                let values = position.compactMap { AIcadAction.coordinate($0) }
                if values.count == 3 {
                    parsed.x = values[0]
                    parsed.y = values[1]
                    parsed.z = values[2]
                }
            }
            if let snap = json["snap_to_surface"] ?? json["snapToSurface"] {
                if AIcadAction.isBoolean(snap), let n = snap as? NSNumber {
                    parsed.snap_to_surface = n.boolValue
                } else if let s = snap as? String {
                    switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "true": parsed.snap_to_surface = true
                    case "false": parsed.snap_to_surface = false
                    default: break
                    }
                }
            }
            parsed.name = AIcadAction.cleaned(json["name"] as? String)
            parsed.scad = (json["scad"] as? String) ?? (json["scadCode"] as? String)
            parsed.assembly = AIcadAction.cleaned(json["assembly"] as? String)
            parsed.plate = AIcadAction.cleaned(json["plate"] as? String)
            parsed.partA = AIcadAction.cleaned(json["partA"] as? String)
            parsed.partB = AIcadAction.cleaned(json["partB"] as? String)
            parsed.process = AIcadAction.cleaned(json["process"] as? String)
            if let vs = json["views"] as? [Any] { parsed.views = vs.compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["view"] as? String) } }
            parsed.view = AIcadAction.cleaned(json["view"] as? String)
            parsed.yawDeg = AIcadAction.number(json["yawDeg"]) ?? AIcadAction.number(json["yaw"])
            if let hi = json["holeIndices"] as? [Any] { parsed.holeIndices = hi.compactMap { ($0 as? Int) ?? (($0 as? NSNumber)?.intValue) } }
            parsed.pitchDeg = AIcadAction.number(json["pitchDeg"]) ?? AIcadAction.number(json["pitch"])
            parsed.zoom = AIcadAction.number(json["zoom"]) ?? AIcadAction.number(json["zoomFactor"])
            parsed.sourceTab = AIcadAction.cleaned((json["source_tab"] as? String) ?? (json["sourceTab"] as? String))
            parsed.title = AIcadAction.cleaned(json["title"] as? String)
            parsed.outputPath = AIcadAction.cleaned((json["output_path"] as? String) ?? (json["outputPath"] as? String) ?? (json["path"] as? String))
            if let ed = json["export_dxf"] ?? json["exportDXF"] {
                if AIcadAction.isBoolean(ed), let n = ed as? NSNumber {
                    parsed.exportDXF = n.boolValue
                } else if let s = ed as? String {
                    let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if low == "true" { parsed.exportDXF = true }
                    else if low == "false" { parsed.exportDXF = false }
                }
            }
            if let specObj = json["spec"] as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: specObj),
               let str = String(data: data, encoding: .utf8) {
                parsed.drawingSpecJSON = str
            }
            parsed.options = AIcadAction.stringList(json["options"] ?? json["choices"])
            parsed.allowOther = AIcadAction.boolValue(json["allowOther"] ?? json["allow_other"])
            parsed.isMockup = AIcadAction.boolValue(json["isMockup"] ?? json["is_mockup"] ?? json["mockup"])
            parsed.featureType = AIcadAction.cleaned((json["featureType"] as? String) ?? (json["feature_type"] as? String))
            parsed.axialStart = AIcadAction.number(json["axialStart"] ?? json["axial_start"] ?? json["axialStartMm"])
            parsed.axialEnd = AIcadAction.number(json["axialEnd"] ?? json["axial_end"] ?? json["axialEndMm"])
            parsed.standard = AIcadAction.cleaned((json["standard"] as? String) ?? (json["overrideStandard"] as? String))
            parsed.useOEM = AIcadAction.boolValue(json["useOEM"] ?? json["use_oem"] ?? json["useOEMDimensions"])
            parsed.apply = AIcadAction.boolValue(json["apply"])
            parsed.axis = AIcadAction.cleaned(json["axis"] as? String)
            parsed.stations = AIcadAction.numbers(json["stations"])
            if let pyCode = (json["code"] as? String) ?? (json["script"] as? String) ?? (json["python"] as? String) {
                let trimmed = pyCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parsed.code = trimmed }
            }
            if parsed.action == "create_mockup" {
                parsed.isMockup = true
                if parsed.name == nil { parsed.name = AIcadAction.cleaned(parsed.tab) ?? "Mockup" }
                if parsed.scad == nil {
                    if let lines = json["scad"] as? [String] {
                        parsed.scad = lines.joined(separator: "\n")
                    } else if let code = json["code"] as? String {
                        parsed.scad = code
                    }
                }
            }
            if parsed.action == "create_tab" {
                if parsed.name == nil { parsed.name = AIcadAction.cleaned(parsed.tab) }
                if parsed.scad == nil {
                    if let lines = json["scad"] as? [String] {
                        parsed.scad = lines.joined(separator: "\n")
                    } else if let code = json["code"] as? String {
                        parsed.scad = code
                    }
                }
            }
            if let select = json["select"] {
                if AIcadAction.isBoolean(select), let n = select as? NSNumber {
                    parsed.select = n.boolValue
                } else if let value = select as? String {
                    switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "true": parsed.select = true
                    case "false": parsed.select = false
                    default: break
                    }
                }
            }
            return parsed
    }

    static func fallbackMessage(for actions: [AIcadAction], appliedCode: Bool = false, resolvedPin: PinPoint? = nil) -> String {
        var visible = actions
        if actions.contains(where: { $0.action == "place_pin" }) {
            visible.removeAll { $0.action == "request_pin" }
        }
        if visible.isEmpty {
            return appliedCode ? "I updated the model." : "I didn't have anything else to add. What would you like to do next?"
        }
        var lines = visible.map { action in
            action.descriptiveMessage(resolvedPin: action.action == "place_pin" ? resolvedPin : nil)
        }
        if appliedCode {
            lines.insert("I updated the model.", at: 0)
        }
        return lines.joined(separator: "\n\n")
    }

    static func displayText(from text: String, appliedCode: Bool = false) -> String {
        let shown = stripActions(from: text)
        if !shown.isEmpty { return shown }
        return fallbackMessage(for: parse(from: text), appliedCode: appliedCode)
    }

    /// Removes aicad-action blocks so they are not shown as chat text.
    static func stripActions(from text: String) -> String {
        let fence = String(repeating: String(Character(UnicodeScalar(96))), count: 3)
        var result = text
        while let start = result.range(of: fence + "aicad-action") {
            if let end = result.range(of: fence, range: start.upperBound..<result.endIndex) {
                result.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                result.removeSubrange(start.lowerBound..<result.endIndex)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Coordinates

/// Converts between SceneKit geometry coordinates and OpenSCAD millimeter coordinates.
///
/// STLParser builds geometry centered in X/Y and resting on Z = 0:
///   geometry = (x - cx, y - cy, z - minZ)
/// The geometry node is not rotated itself; its parent zUpRoot is rotated -90 degrees about X
/// so OpenSCAD Z points up. A hit's localCoordinates on the model node are therefore geometry coordinates.
enum ModelCoordinates {
    struct Placement: Equatable {
        var cx: Double
        var cy: Double
        var minZ: Double

        static func from(bounds: STLBounds) -> Placement {
            Placement(
                cx: Double(bounds.minX + bounds.maxX) / 2,
                cy: Double(bounds.minY + bounds.maxY) / 2,
                minZ: Double(bounds.minZ)
            )
        }
    }

    static func openSCADPoint(fromGeometryLocal p: SIMD3<Double>, placement: Placement) -> SIMD3<Double> {
        SIMD3(p.x + placement.cx, p.y + placement.cy, p.z + placement.minZ)
    }

    static func geometryLocal(fromOpenSCAD p: SIMD3<Double>, placement: Placement) -> SIMD3<Double> {
        SIMD3(p.x - placement.cx, p.y - placement.cy, p.z - placement.minZ)
    }

    /// zUpRoot rotation of -90 degrees about X maps (x, y, z) -> (x, z, -y).
    static func sceneWorld(fromGeometryLocal p: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(p.x, p.z, -p.y)
    }

    static func geometryLocal(fromSceneWorld w: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(w.x, -w.z, w.y)
    }

    static func openSCADPoint(fromSceneWorld w: SIMD3<Double>, placement: Placement) -> SIMD3<Double> {
        openSCADPoint(fromGeometryLocal: geometryLocal(fromSceneWorld: w), placement: placement)
    }

    /// Directions transform like points without the translation.
    static func openSCADNormal(fromGeometryLocal n: SIMD3<Double>) -> SIMD3<Double> {
        let len = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
        guard len > 1e-12 else { return SIMD3(0, 0, 1) }
        return SIMD3(n.x / len, n.y / len, n.z / len)
    }

    static func openSCADNormal(fromSceneWorld n: SIMD3<Double>) -> SIMD3<Double> {
        openSCADNormal(fromGeometryLocal: geometryLocal(fromSceneWorld: n))
    }
}

// MARK: - OBJ -> STL

enum OBJConverterError: LocalizedError {
    case noFaces
    var errorDescription: String? { "The OBJ file contains no faces." }
}

enum OBJConverter {
    /// Converts Wavefront OBJ text to a binary STL.
    static func binarySTL(fromOBJ text: String) throws -> Data {
        var vertices: [SIMD3<Float>] = []
        var triangles: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("v ") {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                if parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) {
                    vertices.append(SIMD3(x, y, z))
                }
            } else if line.hasPrefix("f ") {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst()
                var face: [SIMD3<Float>] = []
                for part in parts {
                    let indexText = part.split(separator: "/", omittingEmptySubsequences: false).first ?? ""
                    guard let raw = Int(indexText) else { continue }
                    let index = raw > 0 ? raw - 1 : vertices.count + raw
                    if index >= 0 && index < vertices.count {
                        face.append(vertices[index])
                    }
                }
                if face.count >= 3 {
                    for i in 1..<(face.count - 1) {
                        triangles.append((face[0], face[i], face[i + 1]))
                    }
                }
            }
        }

        guard !triangles.isEmpty else { throw OBJConverterError.noFaces }

        var data = Data(count: 80)
        var count = UInt32(triangles.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for tri in triangles {
            let n = normal(tri.0, tri.1, tri.2)
            for v in [n, tri.0, tri.1, tri.2] {
                for c in [v.x, v.y, v.z] {
                    var bits = c.bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                }
            }
            var attr: UInt16 = 0
            withUnsafeBytes(of: &attr) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func normal(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let u = b - a
        let v = c - a
        let n = SIMD3<Float>(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        let len = (n.x * n.x + n.y * n.y + n.z * n.z).squareRoot()
        return len > 0 ? n / len : SIMD3<Float>(0, 0, 1)
    }
}

// MARK: - Bell

@MainActor
enum SoundNotifier {
    static let defaultsKey = "aicad.bellEnabled"

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: defaultsKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: defaultsKey)
    }

    static func ring() {
        guard isEnabled else { return }
        if let sound = NSSound(named: "Glass") ?? NSSound(named: "Ping") {
            sound.play()
        } else {
            NSSound.beep()
        }
    }
}

// MARK: - Contact sheet

enum ContactSheet {
    /// Stitches labeled view images into one PNG grid.
    static func make(views: [(String, NSImage)], tileSize: CGSize = CGSize(width: 480, height: 360)) -> Data? {
        guard !views.isEmpty else { return nil }
        let columns = 2
        let rows = Int(ceil(Double(views.count) / Double(columns)))
        let labelHeight: CGFloat = 26
        let size = CGSize(width: tileSize.width * CGFloat(columns), height: (tileSize.height + labelHeight) * CGFloat(rows))
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, view) in views.enumerated() {
            let col = i % columns
            let row = i / columns
            let x = CGFloat(col) * tileSize.width
            let y = size.height - CGFloat(row + 1) * (tileSize.height + labelHeight)
            view.1.draw(in: NSRect(x: x, y: y, width: tileSize.width, height: tileSize.height),
                        from: .zero, operation: .sourceOver, fraction: 1)
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold)
            ]
            (view.0 as NSString).draw(at: NSPoint(x: x + 10, y: y + tileSize.height + 4), withAttributes: attrs)
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
