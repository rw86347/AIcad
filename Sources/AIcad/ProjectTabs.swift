import Foundation

// MARK: - Render stats snapshot

/// Dimensions of a tab's last successful render, shared with other tabs' Grok prompts.
struct RenderStatsSnapshot: Codable, Equatable {
    var sizeX: Double
    var sizeY: Double
    var sizeZ: Double
    var triangleCount: Int
    var minX: Double?
    var minY: Double?
    var minZ: Double?
    var maxX: Double?
    var maxY: Double?
    var maxZ: Double?

    init(sizeX: Double, sizeY: Double, sizeZ: Double, triangleCount: Int,
         minX: Double? = nil, minY: Double? = nil, minZ: Double? = nil,
         maxX: Double? = nil, maxY: Double? = nil, maxZ: Double? = nil) {
        self.sizeX = sizeX
        self.sizeY = sizeY
        self.sizeZ = sizeZ
        self.triangleCount = triangleCount
        self.minX = minX
        self.minY = minY
        self.minZ = minZ
        self.maxX = maxX
        self.maxY = maxY
        self.maxZ = maxZ
    }

    init(_ stats: RenderStats) {
        self.init(sizeX: stats.sizeX, sizeY: stats.sizeY, sizeZ: stats.sizeZ, triangleCount: stats.triangleCount,
                  minX: stats.minX, minY: stats.minY, minZ: stats.minZ,
                  maxX: stats.maxX, maxY: stats.maxY, maxZ: stats.maxZ)
    }

    /// Exact min/max bounds text, falling back to centered-size estimates for older sidecars.
    var boundsText: String {
        if let minX, let minY, let minZ, let maxX, let maxY, let maxZ {
            return String(format: "X: [%.2f, %.2f], Y: [%.2f, %.2f], Z: [%.2f, %.2f]", minX, maxX, minY, maxY, minZ, maxZ)
        }
        return String(format: "size %.2f × %.2f × %.2f mm (exact min/max not recorded yet)", sizeX, sizeY, sizeZ)
    }

    var dimensionsText: String {
        String(format: "%.2f × %.2f × %.2f mm", sizeX, sizeY, sizeZ)
    }
}

// MARK: - Project tab

/// One named object tab inside a project. Each tab owns its code, chat, laser dots, import, and infinite undo stack.
struct ProjectTab: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var slug: String
    var scadCode: String
    var messages: [ChatMessage]
    var pins: [PinPoint]
    var importedAsset: ImportedAssetInfo?
    var history: HistoryStack
    var lastStats: RenderStatsSnapshot?
    var drawing2D: Drawing2DDocument?
    /// Temporary AI mockup tab awaiting the user's "Is this right?" answer.
    var isMockup: Bool = false

    init(
        id: UUID = UUID(),
        name: String,
        slug: String,
        scadCode: String = "",
        messages: [ChatMessage] = [],
        pins: [PinPoint] = [],
        importedAsset: ImportedAssetInfo? = nil,
        history: HistoryStack = HistoryStack(),
        lastStats: RenderStatsSnapshot? = nil,
        drawing2D: Drawing2DDocument? = nil,
        isMockup: Bool = false
    ) {
        self.id = id
        self.name = name
        self.slug = slug
        self.scadCode = scadCode
        self.messages = messages
        self.pins = pins
        self.importedAsset = importedAsset
        self.history = history
        self.lastStats = lastStats
        self.drawing2D = drawing2D
        self.isMockup = isMockup
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, slug, scadCode, messages, pins, importedAsset, history, lastStats, drawing2D, isMockup
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Main"
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? TabSlug.make(from: name)
        scadCode = try c.decodeIfPresent(String.self, forKey: .scadCode) ?? ""
        messages = try c.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        pins = try c.decodeIfPresent([PinPoint].self, forKey: .pins) ?? []
        importedAsset = try c.decodeIfPresent(ImportedAssetInfo.self, forKey: .importedAsset)
        history = try c.decodeIfPresent(HistoryStack.self, forKey: .history) ?? HistoryStack()
        lastStats = try c.decodeIfPresent(RenderStatsSnapshot.self, forKey: .lastStats)
        drawing2D = try c.decodeIfPresent(Drawing2DDocument.self, forKey: .drawing2D)
        isMockup = try c.decodeIfPresent(Bool.self, forKey: .isMockup) ?? false
    }
}

// MARK: - Slugs

enum TabSlug {
    /// OpenSCAD keywords and built-in modules that a tab module must not shadow.
    static let reserved: Set<String> = [
        "module", "function", "if", "else", "for", "let", "each", "true", "false", "undef", "use", "include",
        "cube", "sphere", "cylinder", "polyhedron", "square", "circle", "polygon", "text", "import",
        "union", "difference", "intersection", "hull", "minkowski", "translate", "rotate", "scale", "mirror",
        "multmatrix", "color", "offset", "resize", "linear_extrude", "rotate_extrude", "projection", "surface",
        "render", "children", "echo", "assert", "intersection_for", "assign", "group"
    ]

    /// Turns a tab name into a valid, lowercase OpenSCAD identifier.
    static func make(from name: String) -> String {
        var out = ""
        var lastUnderscore = false
        for scalar in name.lowercased().unicodeScalars {
            let c = Character(scalar)
            if scalar.isASCII, c.isLetter || c.isNumber {
                out.append(c)
                lastUnderscore = false
            } else if !lastUnderscore {
                out.append("_")
                lastUnderscore = true
            }
        }
        while out.hasPrefix("_") { out.removeFirst() }
        while out.hasSuffix("_") { out.removeLast() }
        if out.isEmpty { out = "part" }
        if let first = out.first, first.isNumber { out = "part_" + out }
        if reserved.contains(out) { out += "_part" }
        return out
    }

    /// A slug derived from name that is not in taken.
    static func unique(for name: String, taken: Set<String>) -> String {
        let base = make(from: name)
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base)_\(n)") { n += 1 }
        return "\(base)_\(n)"
    }

    /// Makes every tab's slug valid and unique, preserving order.
    static func uniqued(_ tabs: [ProjectTab]) -> [ProjectTab] {
        var seen: Set<String> = []
        return tabs.map { tab in
            var t = tab
            let base = t.slug.isEmpty ? t.name : t.slug
            t.slug = unique(for: base, taken: seen)
            seen.insert(t.slug)
            return t
        }
    }
}

// MARK: - Reusable part modules

enum PartModules {
    static let directoryName = "parts"

    static func fileName(for slug: String) -> String { slug + ".scad" }

    /// Wraps a tab's OpenSCAD into parts/<slug>.scad so other tabs can call
    ///     use <parts/<slug>.scad>;
    ///     <slug>();
    /// use imports only modules and functions, so the wrapped geometry runs only when the module is called.
    /// Files in parts/ resolve paths relative to parts/, so assets/ becomes ../assets/ and parts/x.scad becomes x.scad.
    static func moduleSource(for tab: ProjectTab) -> String {
        var directives: [String] = []
        var body: [String] = []
        for line in tab.scadCode.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("use ") || trimmed.hasPrefix("use<") || trimmed.hasPrefix("include ") || trimmed.hasPrefix("include<") {
                directives.append(rewritePathsForPartsFolder(line))
            } else {
                body.append(rewritePathsForPartsFolder(line))
            }
        }
        while let last = body.last, last.trimmingCharacters(in: .whitespaces).isEmpty { body.removeLast() }
        let indented = body.map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n")
        var out = "// AIcad reusable part for tab \"\(tab.name)\". Generated automatically; edit the tab instead.\n"
        out += "// From the project root, another tab calls:  use the parts/\(tab.slug).scad module;  then  \(tab.slug)();\n"
        if !directives.isEmpty {
            out += directives.joined(separator: "\n") + "\n"
        }
        out += "\nmodule \(tab.slug)() {\n"
        if !indented.isEmpty { out += indented + "\n" }
        out += "}\n"
        return out
    }

    static func rewritePathsForPartsFolder(_ line: String) -> String {
        var s = line
        for quote in ["\"", "'"] {
            s = s.replacingOccurrences(of: "import(\(quote)assets/", with: "import(\(quote)../assets/")
            s = s.replacingOccurrences(of: "import(\(quote)./assets/", with: "import(\(quote)../assets/")
            s = s.replacingOccurrences(of: "surface(\(quote)assets/", with: "surface(\(quote)../assets/")
        }
        s = s.replacingOccurrences(of: "<parts/", with: "<")
        s = s.replacingOccurrences(of: "<./parts/", with: "<")
        return s
    }

    private static let writeLock = NSRecursiveLock()

    /// Writes parts/<slug>.scad for every tab and removes generated part files for tabs that no longer exist.
    static func writeAll(_ tabs: [ProjectTab], in projectDirectory: URL) throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let fm = FileManager.default
        let dir = projectDirectory.appendingPathComponent(directoryName, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let wanted = Set(tabs.map { fileName(for: $0.slug) })
        for tab in tabs {
            let url = dir.appendingPathComponent(fileName(for: tab.slug))
            let source = moduleSource(for: tab)
            if let existing = try? String(contentsOf: url, encoding: .utf8), existing == source { continue }
            try source.write(to: url, atomically: true, encoding: .utf8)
        }
        if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension == "scad" && !wanted.contains(item.lastPathComponent) {
                if let text = try? String(contentsOf: item, encoding: .utf8), text.hasPrefix("// AIcad reusable part for tab") {
                    try? fm.removeItem(at: item)
                }
            }
        }
    }
}
