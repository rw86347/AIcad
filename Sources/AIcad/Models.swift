import Foundation
import Combine
import Security

// MARK: - Chat

enum ChatRole: String, Codable, Equatable {
    case user
    case assistant
    case system
}

struct ChatMessage: Identifiable, Equatable, Codable {
    var id: UUID
    var role: ChatRole
    var text: String
    var date: Date
    var isError: Bool
    /// True when this message carries OpenSCAD code that was applied to the model.
    var appliedCode: Bool
    /// Optional inspection image (PNG) shown as a thumbnail in the chat.
    var imagePNG: Data? = nil
    /// Multiple-choice question from an AI ask_question action, shown as clickable buttons.
    var questionPrompt: String? = nil
    var questionOptions: [String]? = nil
    var questionAllowsOther: Bool? = nil
    /// The option the user clicked (or typed) for this question.
    var selectedOption: String? = nil

    var hasQuestionButtons: Bool {
        !(questionOptions ?? []).isEmpty
    }

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        date: Date = Date(),
        isError: Bool = false,
        appliedCode: Bool = false,
        imagePNG: Data? = nil,
        questionPrompt: String? = nil,
        questionOptions: [String]? = nil,
        questionAllowsOther: Bool? = nil,
        selectedOption: String? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.date = date
        self.isError = isError
        self.appliedCode = appliedCode
        self.imagePNG = imagePNG
        self.questionPrompt = questionPrompt
        self.questionOptions = questionOptions
        self.questionAllowsOther = questionAllowsOther
        self.selectedOption = selectedOption
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, date, isError, appliedCode, imagePNG
        case questionPrompt, questionOptions, questionAllowsOther, selectedOption
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        role = try c.decodeIfPresent(ChatRole.self, forKey: .role) ?? .assistant
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        appliedCode = try c.decodeIfPresent(Bool.self, forKey: .appliedCode) ?? false
        imagePNG = try c.decodeIfPresent(Data.self, forKey: .imagePNG)
        questionPrompt = try c.decodeIfPresent(String.self, forKey: .questionPrompt)
        questionOptions = try c.decodeIfPresent([String].self, forKey: .questionOptions)
        questionAllowsOther = try c.decodeIfPresent(Bool.self, forKey: .questionAllowsOther)
        selectedOption = try c.decodeIfPresent(String.self, forKey: .selectedOption)
    }
}

// MARK: - Render stats

struct RenderStats: Equatable {
    var sizeX: Double
    var sizeY: Double
    var sizeZ: Double
    var triangleCount: Int
    var duration: TimeInterval
    var format: String
    /// Exact bounds in OpenSCAD coordinates (mm).
    var minX: Double = 0
    var minY: Double = 0
    var minZ: Double = 0
    var maxX: Double = 0
    var maxY: Double = 0
    var maxZ: Double = 0

    var boundsText: String {
        String(format: "X: [%.2f, %.2f], Y: [%.2f, %.2f], Z: [%.2f, %.2f]", minX, maxX, minY, maxY, minZ, maxZ)
    }

    var dimensionsText: String {
        String(format: "%.2f × %.2f × %.2f mm", sizeX, sizeY, sizeZ)
    }

    var durationText: String {
        if duration < 1 {
            return String(format: "%.0f ms", duration * 1000)
        }
        return String(format: "%.2f s", duration)
    }
}

struct CADProjectState: Equatable {
    var name: String = "Untitled"
    var fileURL: URL?
    var scadCode: String = ""
    var isDirty: Bool = false
}

// MARK: - Keychain

enum KeychainStore {
    static let service = "com.rodgerwilson.aicad"
    static let account = "xai-api-key"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        let value = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    @discardableResult
    static func save(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete()
            return true
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Settings

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    static let defaultModel = "grok-4.20-0309-reasoning"
    static let knownModels: [String] = [
        "grok-4.20-0309-reasoning",
        "grok-4.7",
        "grok-4.7-latest",
        "grok-4.6",
        "grok-4.5",
        "grok-4.3",
        "grok-4.20-0309-reasoning",
        "grok-4.20-0309-non-reasoning",
        "grok-4.20-multi-agent-0309"
    ]

    static let modelDefaultsKey = "aicad.grokModel"
    static let openSCADDefaultsKey = "aicad.openSCADPath"
    static let apiKeyFallbackDefaultsKey = "aicad.apiKeyFallback"
    static let endpointDefaultsKey = "aicad.apiEndpoint"
    static let ipcPortDefaultsKey = "aicad.ipcPort"
    static let autoVisualReviewDefaultsKey = "aicad.autoVisualReview"

    static let defaultEndpoint = "https://api.x.ai/v1/chat/completions"

    @Published var apiKey: String = ""
    @Published var model: String = AppSettings.defaultModel
    @Published var openSCADPath: String = ""
    @Published var endpoint: String = AppSettings.defaultEndpoint
    @Published var keyStorageNote: String = ""
    @Published var ipcPort: Int = Int(IPCServer.defaultPort)
    /// When true, Grok inspects a snapshot of each newly rendered model once and may refine it.
    @Published var autoVisualReview: Bool = true

    private let defaults = UserDefaults.standard

    init() {
        reload()
    }

    func reload() {
        if let stored = KeychainStore.read() {
            apiKey = stored
            keyStorageNote = "Saved in the macOS Keychain."
        } else if let fallback = defaults.string(forKey: Self.apiKeyFallbackDefaultsKey), !fallback.isEmpty {
            apiKey = fallback
            keyStorageNote = "Saved in app preferences (Keychain was unavailable)."
        } else if let env = Self.environmentAPIKey() {
            apiKey = env
            keyStorageNote = "Loaded from the XAI_API_KEY environment variable."
        } else if let fileKey = Self.keyFileAPIKey() {
            apiKey = fileKey
            keyStorageNote = "Loaded the key from ~/.ssh/openai.key."
        } else if let grokKey = Self.openAIKeysFileGrokKey() {
            apiKey = grokKey
            keyStorageNote = "Loaded the AI key from ~/.ssh/openAI.keys."
        } else {
            apiKey = ""
            keyStorageNote = "No API key saved yet. You can also put one in ~/.ssh/openai.key."
        }

        let savedModel = defaults.string(forKey: Self.modelDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        model = savedModel.isEmpty ? Self.defaultModel : savedModel

        let savedPath = defaults.string(forKey: Self.openSCADDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        openSCADPath = savedPath.isEmpty ? (OpenSCADEngine.detectBinary() ?? "") : savedPath

        let savedEndpoint = defaults.string(forKey: Self.endpointDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        endpoint = savedEndpoint.isEmpty ? Self.defaultEndpoint : savedEndpoint

        ipcPort = Int(IPCServer.configuredPort())

        if defaults.object(forKey: Self.autoVisualReviewDefaultsKey) == nil {
            autoVisualReview = true
        } else {
            autoVisualReview = defaults.bool(forKey: Self.autoVisualReviewDefaultsKey)
        }
    }

    func saveAutoVisualReview(_ value: Bool) {
        autoVisualReview = value
        defaults.set(value, forKey: Self.autoVisualReviewDefaultsKey)
    }

    /// Saves the IPC port. Takes effect the next time AIcad launches, unless AICAD_IPC_PORT is set.
    func saveIPCPort(_ value: Int) {
        if value <= 0 {
            defaults.removeObject(forKey: Self.ipcPortDefaultsKey)
        } else if value <= 65535 {
            defaults.set(value, forKey: Self.ipcPortDefaultsKey)
        }
        ipcPort = Int(IPCServer.configuredPort())
    }

    static func environmentAPIKey() -> String? {
        let env = ProcessInfo.processInfo.environment["XAI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (env?.isEmpty == false) ? env : nil
    }

    /// Reads and trims the default key file ~/.ssh/openai.key, if it exists.
    /// The value is never printed or logged.
    static func keyFileAPIKey() -> String? {
        let path = NSString(string: "~/.ssh/openai.key").expandingTildeInPath
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Fallback: reads the Grok key from ~/.ssh/openAI.keys, which lists keys under labels.
    /// Uses the first non-empty line after a label that mentions "grok". The value is never printed or logged.
    static func openAIKeysFileGrokKey() -> String? {
        let path = NSString(string: "~/.ssh/openAI.keys").expandingTildeInPath
        guard let raw = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        for (index, line) in lines.enumerated() {
            let lower = line.lowercased()
            guard lower.contains("grok") else { continue }
            // "grok: xai-..." on one line
            if let colon = line.firstIndex(of: ":") {
                let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !rest.isEmpty { return rest }
            } else if lower.hasPrefix("xai-") {
                return line
            }
            // Label on its own line: take the next non-empty line, unless it is another label.
            var next = index + 1
            while next < lines.count && lines[next].isEmpty { next += 1 }
            if next < lines.count {
                let candidate = lines[next]
                if candidate.lowercased().hasPrefix("xai-") || !candidate.hasSuffix(":") {
                    return candidate
                }
            }
        }
        return nil
    }

    /// Key used for requests: the saved key, otherwise XAI_API_KEY, otherwise ~/.ssh/openai.key.
    var effectiveAPIKey: String {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return Self.environmentAPIKey() ?? Self.keyFileAPIKey() ?? Self.openAIKeysFileGrokKey() ?? ""
    }

    var hasAPIKey: Bool { !effectiveAPIKey.isEmpty }

    func saveAPIKey(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        if trimmed.isEmpty {
            KeychainStore.delete()
            defaults.removeObject(forKey: Self.apiKeyFallbackDefaultsKey)
            if Self.environmentAPIKey() != nil {
                keyStorageNote = "Using the XAI_API_KEY environment variable."
            } else if Self.keyFileAPIKey() != nil {
                keyStorageNote = "Loaded the key from ~/.ssh/openai.key."
            } else if Self.openAIKeysFileGrokKey() != nil {
                keyStorageNote = "Loaded the AI key from ~/.ssh/openAI.keys."
            } else {
                keyStorageNote = "No API key saved yet."
            }
            return
        }
        if KeychainStore.save(trimmed) {
            defaults.removeObject(forKey: Self.apiKeyFallbackDefaultsKey)
            keyStorageNote = "Saved in the macOS Keychain."
        } else {
            defaults.set(trimmed, forKey: Self.apiKeyFallbackDefaultsKey)
            keyStorageNote = "Saved in app preferences (Keychain was unavailable)."
        }
    }

    func saveModel(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        model = trimmed.isEmpty ? Self.defaultModel : trimmed
        defaults.set(model, forKey: Self.modelDefaultsKey)
    }

    func saveOpenSCADPath(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        openSCADPath = trimmed
        if trimmed.isEmpty {
            defaults.removeObject(forKey: Self.openSCADDefaultsKey)
            openSCADPath = OpenSCADEngine.detectBinary() ?? ""
        } else {
            defaults.set(trimmed, forKey: Self.openSCADDefaultsKey)
        }
    }

    func saveEndpoint(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        endpoint = trimmed.isEmpty ? Self.defaultEndpoint : trimmed
        defaults.set(endpoint, forKey: Self.endpointDefaultsKey)
    }

    var resolvedOpenSCADPath: String? {
        let trimmed = openSCADPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        return OpenSCADEngine.detectBinary()
    }
}

// MARK: - Session context sidecar

/// Saved beside a .scad file as <stem>.aicad.json so later sessions keep the Grok conversation.
/// Saved beside a .scad file as <stem>.aicad.json so later sessions keep every tab, chat, laser dots, and undo history.
struct AIcadSessionContext: Codable, Equatable {
    var version: Int
    var savedAt: Date
    var model: String
    var scadFileName: String
    var activeTabID: UUID
    var tabs: [ProjectTab]

    static let currentVersion = 3

    init(
        version: Int = AIcadSessionContext.currentVersion,
        savedAt: Date = Date(),
        model: String,
        scadFileName: String,
        activeTabID: UUID,
        tabs: [ProjectTab]
    ) {
        self.version = version
        self.savedAt = savedAt
        self.model = model
        self.scadFileName = scadFileName
        self.activeTabID = activeTabID
        self.tabs = tabs
    }

    /// Convenience for a single-tab project.
    init(
        savedAt: Date = Date(),
        model: String,
        scadFileName: String,
        messages: [ChatMessage],
        sizeX: Double? = nil,
        sizeY: Double? = nil,
        sizeZ: Double? = nil,
        triangleCount: Int? = nil,
        history: [HistoryEntry] = [],
        historyIndex: Int = -1,
        pins: [PinPoint] = [],
        importedAsset: ImportedAssetInfo? = nil
    ) {
        var stack = HistoryStack()
        stack.entries = history
        stack.index = historyIndex
        var stats: RenderStatsSnapshot?
        if let sizeX, let sizeY, let sizeZ {
            stats = RenderStatsSnapshot(sizeX: sizeX, sizeY: sizeY, sizeZ: sizeZ, triangleCount: triangleCount ?? 0)
        }
        let tab = ProjectTab(name: "Main", slug: "main", messages: messages, pins: pins, importedAsset: importedAsset, history: stack, lastStats: stats)
        self.init(savedAt: savedAt, model: model, scadFileName: scadFileName, activeTabID: tab.id, tabs: [tab])
    }

    var activeTab: ProjectTab? {
        tabs.first { $0.id == activeTabID } ?? tabs.first
    }

    // Active-tab views used by callers that work with the visible tab.
    var messages: [ChatMessage] { activeTab?.messages ?? [] }
    var pins: [PinPoint] { activeTab?.pins ?? [] }
    var importedAsset: ImportedAssetInfo? { activeTab?.importedAsset }
    var history: [HistoryEntry] { activeTab?.history.entries ?? [] }
    var historyIndex: Int { activeTab?.history.index ?? -1 }
    var triangleCount: Int? { activeTab?.lastStats?.triangleCount }

    private enum CodingKeys: String, CodingKey {
        case version, savedAt, model, scadFileName, activeTabID, tabs
        // Older single-tab sidecars stored the one tab at the top level.
        case messages, history, historyIndex, pins, importedAsset, sizeX, sizeY, sizeZ, triangleCount, scadCode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        scadFileName = try c.decodeIfPresent(String.self, forKey: .scadFileName) ?? ""
        if let decoded = try c.decodeIfPresent([ProjectTab].self, forKey: .tabs), !decoded.isEmpty {
            tabs = TabSlug.uniqued(decoded)
            let wanted = try c.decodeIfPresent(UUID.self, forKey: .activeTabID)
            activeTabID = tabs.contains(where: { $0.id == wanted }) ? wanted! : tabs[0].id
        } else {
            var stack = HistoryStack()
            stack.entries = try c.decodeIfPresent([HistoryEntry].self, forKey: .history) ?? []
            let idx = try c.decodeIfPresent(Int.self, forKey: .historyIndex) ?? (stack.entries.count - 1)
            stack.index = stack.entries.isEmpty ? -1 : min(max(idx, 0), stack.entries.count - 1)
            var stats: RenderStatsSnapshot?
            if let sx = try c.decodeIfPresent(Double.self, forKey: .sizeX),
               let sy = try c.decodeIfPresent(Double.self, forKey: .sizeY),
               let sz = try c.decodeIfPresent(Double.self, forKey: .sizeZ) {
                stats = RenderStatsSnapshot(sizeX: sx, sizeY: sy, sizeZ: sz, triangleCount: try c.decodeIfPresent(Int.self, forKey: .triangleCount) ?? 0)
            }
            let tab = ProjectTab(
                name: "Main",
                slug: "main",
                scadCode: try c.decodeIfPresent(String.self, forKey: .scadCode) ?? "",
                messages: try c.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? [],
                pins: try c.decodeIfPresent([PinPoint].self, forKey: .pins) ?? [],
                importedAsset: try c.decodeIfPresent(ImportedAssetInfo.self, forKey: .importedAsset),
                history: stack,
                lastStats: stats
            )
            tabs = [tab]
            activeTabID = tab.id
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(savedAt, forKey: .savedAt)
        try c.encode(model, forKey: .model)
        try c.encode(scadFileName, forKey: .scadFileName)
        try c.encode(activeTabID, forKey: .activeTabID)
        try c.encode(tabs, forKey: .tabs)
    }

    /// foo.scad -> foo.aicad.json, in the same folder. Also works if given foo.aicad.json.
    static func sidecarURL(for url: URL) -> URL {
        let name = url.lastPathComponent
        let stem: String
        if name.lowercased().hasSuffix(".aicad.json") {
            stem = String(name.dropLast(".aicad.json".count))
        } else {
            stem = url.deletingPathExtension().lastPathComponent
        }
        return url.deletingLastPathComponent().appendingPathComponent(stem + ".aicad.json")
    }

    /// foo.aicad.json -> foo.scad
    static func scadURL(forSidecar url: URL) -> URL {
        let name = url.lastPathComponent
        let stem = name.lowercased().hasSuffix(".aicad.json")
            ? String(name.dropLast(".aicad.json".count))
            : url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent(stem + ".scad")
    }

    // Store the underlying reference-date value so timestamps survive saving exactly.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode("reference:" + String(date.timeIntervalSinceReferenceDate))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                if text.hasPrefix("reference:"), let seconds = Double(text.dropFirst("reference:".count)) {
                    return Date(timeIntervalSinceReferenceDate: seconds)
                }
                if let seconds = Double(text) {
                    return Date(timeIntervalSince1970: seconds)
                }
            }
            if let seconds = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: seconds)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
        }
        return decoder
    }

    func write(to url: URL) throws {
        let data = try Self.encoder().encode(self)
        try data.write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> AIcadSessionContext {
        let data = try Data(contentsOf: url)
        return try decoder().decode(AIcadSessionContext.self, from: data)
    }
}
