import Foundation
import Darwin

struct OpenSCADCompileResult {

    var stlData: Data
    var mesh: STLMesh
    var duration: TimeInterval
    var log: String
    var binaryPath: String
    var usedManifold: Bool
}

enum OpenSCADError: LocalizedError {
    case binaryNotFound
    case emptySource
    case launchFailed(String)
    case compileFailed(String)
    case timedOut
    case cancelled
    case noOutput

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "OpenSCAD was not found. Install OpenSCAD or set its path in Settings."
        case .emptySource:
            return "There is no OpenSCAD code to render."
        case .launchFailed(let message):
            return "Could not start OpenSCAD: \(message)"
        case .compileFailed(let log):
            return log.isEmpty ? "OpenSCAD failed to compile the model." : log
        case .timedOut:
            return "OpenSCAD took too long and was stopped."
        case .cancelled:
            return "Rendering was cancelled."
        case .noOutput:
            return "OpenSCAD finished but did not produce an STL file."
        }
    }
}


/// Tracks running OpenSCAD processes so the user can cancel a render.
final class OpenSCADProcessRegistry: @unchecked Sendable {
    static let shared = OpenSCADProcessRegistry()
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]
    private var cancelRequested = false

    func register(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        // A new process starts fresh; ignore any stale cancel from an earlier operation.
        if processes.isEmpty { cancelRequested = false }
        processes[ObjectIdentifier(process)] = process
    }

    func unregister(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        processes[ObjectIdentifier(process)] = nil
    }

    func cancelAll() {
        lock.lock()
        cancelRequested = true
        let running = Array(processes.values)
        lock.unlock()
        for process in running where process.isRunning {
            process.terminate()
        }
    }

    /// Clears and returns whether a cancel was requested since the last check.
    func consumeCancelFlag() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let value = cancelRequested
        cancelRequested = false
        return value
    }
}

enum OpenSCADEngine {
    static let candidatePaths = [
        "/Applications/OpenSCAD.app/Contents/MacOS/OpenSCAD",
        "/opt/homebrew/bin/openscad",
        "/usr/local/bin/openscad"
    ]

    static func detectBinary() -> String? {
        let fm = FileManager.default
        for path in candidatePaths where fm.isExecutableFile(atPath: path) {
            return path
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = (String(dir) as NSString).appendingPathComponent("openscad")
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func resolveBinary(configured: String) -> String? {
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, FileManager.default.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        return detectBinary()
    }

    static func version(of binary: String) async -> String {
        do {
            let result = try await runProcess(executable: binary, arguments: ["--version"], timeout: 15)
            let text = (result.stdout + "\n" + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "OpenSCAD responded, but printed no version." : text
        } catch {
            return "Could not read OpenSCAD version: \(error.localizedDescription)"
        }
    }

    struct ManifoldSupport {
        var enableFlag: Bool
        var backendFlag: Bool
        var renderColorsFlag: Bool = false
        var any: Bool { enableFlag || backendFlag }
    }

    private static let supportCacheLock = NSLock()
    private static var supportCache: [String: ManifoldSupport] = [:]

    private static func cachedSupport(for binary: String) -> ManifoldSupport? {
        supportCacheLock.lock()
        defer { supportCacheLock.unlock() }
        return supportCache[binary]
    }

    private static func storeSupport(_ support: ManifoldSupport, for binary: String) {
        supportCacheLock.lock()
        defer { supportCacheLock.unlock() }
        supportCache[binary] = support
    }

    /// OpenSCAD 2024.x turns Manifold on with --enable=manifold and per-face colors with --enable=render-colors.
    /// Later builds also accept --backend=Manifold. Cached per binary path so --help runs once.
    static func manifoldSupport(_ binary: String) async -> ManifoldSupport {
        if let cached = cachedSupport(for: binary) {
            return cached
        }

        var support = ManifoldSupport(enableFlag: false, backendFlag: false, renderColorsFlag: false)
        if let result = try? await runProcess(executable: binary, arguments: ["--help"], timeout: 15) {
            let text = (result.stdout + "\n" + result.stderr).lowercased()
            support.enableFlag = text.contains("manifold")
            support.backendFlag = text.contains("--backend")
            support.renderColorsFlag = text.contains("render-colors")
        }
        storeSupport(support, for: binary)
        return support
    }

    /// Returns true if source or any use/include .scad file it references may invoke color(...).
    /// Plain monochrome models return false so they stay on the fast binary STL path.
    static func mayContainColors(source: String, assetsDirectory: URL?) -> Bool {
        let stripped = OpenSCADColors.removingComments(source)
        if stripped.contains("color(") || stripped.contains("color (") {
            return true
        }
        guard stripped.contains("use") || stripped.contains("include") else {
            return false
        }
        guard let regex = try? NSRegularExpression(pattern: #"(?:use|include)\s*<([^>]+)>"#) else {
            return false
        }
        let ns = stripped as NSString
        let matches = regex.matches(in: stripped, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return false }

        let root = assetsDirectory?.deletingLastPathComponent()
        let parts = root?.appendingPathComponent("parts", isDirectory: true)
        let fm = FileManager.default
        for match in matches {
            let rel = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rel.isEmpty else { continue }
            var candidates: [URL] = []
            if let root { candidates.append(root.appendingPathComponent(rel)) }
            if let parts { candidates.append(parts.appendingPathComponent(rel)) }
            if let assetsDirectory { candidates.append(assetsDirectory.appendingPathComponent(rel)) }

            var resolved = false
            for candidate in candidates where fm.fileExists(atPath: candidate.path) {
                resolved = true
                if let text = try? String(contentsOf: candidate, encoding: .utf8) {
                    let clean = OpenSCADColors.removingComments(text)
                    if clean.contains("color(") || clean.contains("color (") {
                        return true
                    }
                }
                break
            }
            if !resolved && rel.lowercased().hasSuffix(".scad") {
                return true
            }
        }
        return false
    }

    static func supportsManifold(_ binary: String) async -> Bool {
        await manifoldSupport(binary).any
    }

    static func manifoldArguments(_ support: ManifoldSupport) -> [String] {
        var args: [String] = []
        if support.enableFlag { args.append("--enable=manifold") }
        if support.backendFlag { args.append("--backend=Manifold") }
        return args
    }

    static func compile(scad: String, binary: String?, timeout: TimeInterval = 120, assetsDirectory: URL? = nil, preserveColors: Bool = true, annotateAssembly: Bool = true) async throws -> OpenSCADCompileResult {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        try Task.checkCancellation()
        guard let binary, try await BackgroundWork.run({ FileManager.default.isExecutableFile(atPath: binary) }) else {
            throw OpenSCADError.binaryNotFound
        }
        let work = try await prepareWorkspace(prefix: "aicad-", source: source, assetsDirectory: assetsDirectory)
        defer { cleanupWorkspace(work) }

        let input = work.appendingPathComponent("model.scad")
        let output = work.appendingPathComponent("model.stl")
        let offOutput = work.appendingPathComponent("model.off")
        try Task.checkCancellation()

        let manifold = await manifoldSupport(binary)
        let wantsColorExport: Bool
        if preserveColors && manifold.any && manifold.renderColorsFlag {
            wantsColorExport = try await BackgroundWork.run {
                mayContainColors(source: source, assetsDirectory: assetsDirectory)
            }
        } else {
            wantsColorExport = false
        }

        await RenderProgress.report(wantsColorExport ? "Rendering multi-color model with OpenSCAD…" : "Rendering with OpenSCAD…")
        let start = Date()
        var usedManifold = false
        var data = Data()
        var mesh: STLMesh? = nil
        var log = ""
        var lastStatus: Int32 = 0

        // Fast single-pass multi-color path: OpenSCAD Manifold + --enable=render-colors -> OFF with per-face RGBA.
        if wantsColorExport {
            let offArgs = manifoldArguments(manifold) + ["--enable=render-colors", "-o", offOutput.path, input.path]
            let offResult = try await runProcess(executable: binary, arguments: offArgs, timeout: timeout)
            let offLog = combinedLog(offResult)
            if offResult.status == 0, try await fileExists(offOutput) {
                await RenderProgress.report("Loading multi-color 3D model…")
                let offData = try await BackgroundWork.run { try Data(contentsOf: offOutput) }
                if !offData.isEmpty,
                   let parsed = try? await BackgroundWork.run({ try OFFParser.parse(offData) }),
                   !parsed.triangles.isEmpty {
                    data = offData
                    mesh = parsed
                    log = offLog
                    lastStatus = offResult.status
                    usedManifold = true
                }
            }
        }

        // Standard fast binary STL path (used for monochrome models or as fallback if colored OFF failed).
        if mesh == nil {
            var args = ["-o", output.path, "--export-format", "binstl", input.path]
            if manifold.any {
                args.insert(contentsOf: manifoldArguments(manifold), at: 0)
                usedManifold = true
            }

            var result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
            log = combinedLog(result)
            lastStatus = result.status

            if usedManifold && mentionsUnknownBackend(log) {
                let exists = try await fileExists(output)
                if result.status != 0 || !exists {
                    usedManifold = false
                    args = ["-o", output.path, "--export-format", "binstl", input.path]
                    result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
                    log = combinedLog(result)
                    lastStatus = result.status
                }
            }

            // Older builds may not accept --export-format.
            if log.lowercased().contains("export-format") {
                let exists = try await fileExists(output)
                if result.status != 0 || !exists {
                    args = (usedManifold ? manifoldArguments(manifold) : []) + ["-o", output.path, input.path]
                    result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
                    log = combinedLog(result)
                    lastStatus = result.status
                }
            }

            try Task.checkCancellation()
            guard try await fileExists(output) else {
                if result.status != 0 {
                    throw OpenSCADError.compileFailed(cleanLog(log, status: result.status))
                }
                throw OpenSCADError.noOutput
            }

            await RenderProgress.report("Loading rendered 3D model…")
            data = try await BackgroundWork.run { try Data(contentsOf: output) }
            if data.isEmpty {
                throw OpenSCADError.compileFailed(cleanLog(log, status: result.status))
            }
        }

        try Task.checkCancellation()
        let duration = Date().timeIntervalSince(start)

        do {
            var resolvedMesh: STLMesh
            if let existing = mesh {
                resolvedMesh = existing
            } else {
                resolvedMesh = try await BackgroundWork.run { try STLParser.parse(data) }
                // Legacy fallback for older OpenSCAD builds without --enable=render-colors.
                if preserveColors, !Task.isCancelled {
                    let coloredSources = OpenSCADColors.sources(for: source)
                    if !coloredSources.isEmpty {
                        await RenderProgress.report("Rendering colors…")
                        var components: [(color: STLColor?, mesh: STLMesh)] = []
                        for item in coloredSources {
                            if Task.isCancelled { break }
                            if let component = try? await RenderProgress.$handler.withValue(nil, operation: {
                                try await compile(scad: item.code, binary: binary, timeout: timeout,
                                                  assetsDirectory: assetsDirectory, preserveColors: false, annotateAssembly: false)
                            }) {
                                components.append((color: item.color, mesh: component.mesh))
                            }
                        }
                        if !components.isEmpty {
                            let baseMesh = resolvedMesh
                            let coloredComponents = components
                            resolvedMesh = try await BackgroundWork.run {
                                var value = baseMesh
                                OpenSCADColors.apply(coloredComponents, to: &value)
                                return value
                            }
                        }
                    }
                }
            }

            if annotateAssembly, preserveColors, !Task.isCancelled {
                await RenderProgress.report("Preparing assembly parts…")
                await RenderProgress.$handler.withValue(nil, operation: {
                    await AssemblyParts.annotate(source: source, mesh: &resolvedMesh, binary: binary, assetsDirectory: assetsDirectory)
                })
            }

            try Task.checkCancellation()
            return OpenSCADCompileResult(
                stlData: data,
                mesh: resolvedMesh,
                duration: duration,
                log: log,
                binaryPath: binary,
                usedManifold: usedManifold
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let detail = cleanLog(log, status: lastStatus)
            throw OpenSCADError.compileFailed(detail.isEmpty ? error.localizedDescription : detail + "\n" + error.localizedDescription)
        }
    }

    /// Renders a PNG preview with the OpenSCAD CLI. Used when no SceneKit viewport is attached.
    static func renderPNG(scad: String, binary: String?, width: Int, height: Int, angle: String?, assetsDirectory: URL? = nil) async throws -> Data {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        guard let binary, try await BackgroundWork.run({ FileManager.default.isExecutableFile(atPath: binary) }) else {
            throw OpenSCADError.binaryNotFound
        }
        let work = try await prepareWorkspace(prefix: "aicad-png-", source: source, assetsDirectory: assetsDirectory)
        defer { cleanupWorkspace(work) }
        let input = work.appendingPathComponent("model.scad")
        let output = work.appendingPathComponent("preview.png")

        var args = [
            "-o", output.path,
            "--imgsize=\(max(64, min(width, 4096))),\(max(64, min(height, 4096)))",
            "--autocenter", "--viewall",
            "--colorscheme=Tomorrow"
        ]
        switch angle ?? "" {
        case "front": args.append("--camera=0,-1,0,90,0,0,0")
        case "top": args.append("--camera=0,0,1,0,0,0,0")
        case "side", "right": args.append("--camera=1,0,0,90,0,90,0")
        default: break
        }
        let manifold = await manifoldSupport(binary)
        if manifold.any {
            args.insert(contentsOf: manifoldArguments(manifold), at: 0)
        }
        args.append(input.path)
        var result = try await runProcess(executable: binary, arguments: args, timeout: 180)
        if !(try await fileExists(output)) {
            args.removeAll { $0.hasPrefix("--enable") || $0.hasPrefix("--backend") || $0.hasPrefix("--camera") }
            result = try await runProcess(executable: binary, arguments: args, timeout: 180)
        }
        guard (try await fileExists(output)) else {
            throw OpenSCADError.compileFailed(cleanLog(combinedLog(result), status: result.status))
        }
        return try await BackgroundWork.run { try Data(contentsOf: output) }
    }

    /// Exports the current model to STL or 3MF at a user-chosen URL.
    static func export(scad: String, binary: String?, to destination: URL, timeout: TimeInterval = 180, assetsDirectory: URL? = nil) async throws -> String {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        guard let binary, try await BackgroundWork.run({ FileManager.default.isExecutableFile(atPath: binary) }) else {
            throw OpenSCADError.binaryNotFound
        }
        let work = try await prepareWorkspace(prefix: "aicad-export-", source: source, assetsDirectory: assetsDirectory)
        defer { cleanupWorkspace(work) }
        let input = work.appendingPathComponent("model.scad")

        let ext = destination.pathExtension.lowercased()
        var args: [String] = ["-o", destination.path]
        if ext == "stl" {
            args.append(contentsOf: ["--export-format", "binstl"])
        } else if ext == "3mf" {
            args.append(contentsOf: ["--export-format", "3mf"])
        }
        let manifold = await manifoldSupport(binary)
        if manifold.any {
            args.insert(contentsOf: manifoldArguments(manifold), at: 0)
        }
        args.append(input.path)

        var result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
        var log = combinedLog(result)
        let destinationExists = try await fileExists(destination)
        if (result.status != 0 || !destinationExists) && mentionsUnknownBackend(log) {
            args.removeAll { $0.hasPrefix("--backend") || $0.hasPrefix("--enable") }
            result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
            log = combinedLog(result)
        }
        guard (try await fileExists(destination)) else {
            throw OpenSCADError.compileFailed(cleanLog(log, status: result.status))
        }
        return log
    }

    private static func mentionsUnknownBackend(_ log: String) -> Bool {
        let lower = log.lowercased()
        return lower.contains("backend") || lower.contains("manifold") || lower.contains("unknown option") || lower.contains("unrecognised option") || lower.contains("unrecognized option")
    }

    private static func combinedLog(_ result: ProcessOutput) -> String {
        [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func cleanLog(_ log: String, status: Int32) -> String {
        let trimmed = log.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "OpenSCAD exited with status \(status)."
        }
        return trimmed
    }

    struct ProcessOutput {
        var status: Int32
        var stdout: String
        var stderr: String
    }


    private static func fileExists(_ url: URL) async throws -> Bool {
        try await BackgroundWork.run { FileManager.default.fileExists(atPath: url.path) }
    }

    private static func prepareWorkspace(prefix: String, source: String, assetsDirectory: URL?) async throws -> URL {
        try Task.checkCancellation()
        await RenderProgress.report("Staging assets…")
        await BackgroundWork.waitForProjectIO()
        return try await BackgroundWork.run {
            let fm = FileManager.default
            let work = fm.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            do {
                try source.write(to: work.appendingPathComponent("model.scad"), atomically: true, encoding: .utf8)
                copyAssets(assetsDirectory, into: work, source: source)
                return work
            } catch {
                try? fm.removeItem(at: work)
                throw error
            }
        }
    }

    private static func cleanupWorkspace(_ work: URL) {
        BackgroundWork.staging.async {
            try? FileManager.default.removeItem(at: work)
        }
    }

    private static let cadAssetExtensions: Set<String> = [
        "scad", "stl", "dxf", "svg", "obj", "3mf", "off", "amf", "dat"
    ]
    private static let scratchDirectories: Set<String> = [
        "pcb", "pcb_work", "renders", "render", "debug", "compact", "backup", "backups",
        "scratch", "tmp", "temp", "cache", ".git", "node_modules", "__pycache__",
        "screenshots", "logs", "dist", "build"
    ]

    private static func isScratchDirectory(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix(".") || lower.hasPrefix("backup-") || lower.hasPrefix("backup_")
            || scratchDirectories.contains(lower)
    }

    private static func linkExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Stages only CAD inputs as symbolic links. Metadata-only directory listing avoids reading unrelated files,
    /// and scratch directories are never entered.
    static func copyAssets(_ assets: URL?, into work: URL) {
        copyAssets(assets, into: work, source: "", createLink: { link, target in
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        })
    }

    static func copyAssets(_ assets: URL?, into work: URL, source: String) {
        copyAssets(assets, into: work, source: source, createLink: { link, target in
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        })
    }

    static func copyAssets(_ assets: URL?, into work: URL, source: String,
                           createLink: (URL, URL) throws -> Void) {
        guard let assets else { return }
        let fm = FileManager.default

        func kind(_ url: URL) -> (exists: Bool, directory: Bool) {
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
            return (exists, exists && isDir.boolValue)
        }

        func stageFile(_ item: URL, _ destination: URL) {
            if item.standardizedFileURL == destination.standardizedFileURL { return }
            if linkExists(destination) { try? fm.removeItem(at: destination) }
            do {
                try createLink(destination, item.standardizedFileURL)
            } catch {
                try? fm.copyItem(at: item, to: destination)
            }
        }

        func stageDirectory(_ directory: URL, into destination: URL, ancestors: Set<String>) {
            var visited = ancestors
            let canonical = directory.resolvingSymlinksInPath().standardizedFileURL.path
            guard visited.insert(canonical).inserted else { return }
            try? fm.createDirectory(at: destination, withIntermediateDirectories: true)
            guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                          options: [.skipsHiddenFiles]) else { return }
            for item in items {
                let name = item.lastPathComponent
                guard !name.hasPrefix(".") else { continue }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDirectory: Bool
                if values?.isSymbolicLink == true {
                    // Never follow a scratch directory, even when it is itself a link.
                    if isScratchDirectory(name) { continue }
                    isDirectory = kind(item).directory
                } else {
                    isDirectory = values?.isDirectory ?? false
                }
                let target = destination.appendingPathComponent(name, isDirectory: isDirectory)
                if isDirectory {
                    guard !isScratchDirectory(name) else { continue }
                    if item.resolvingSymlinksInPath().standardizedFileURL == work.resolvingSymlinksInPath().standardizedFileURL { continue }
                    stageDirectory(item, into: target, ancestors: visited)
                } else if cadAssetExtensions.contains(item.pathExtension.lowercased()) {
                    stageFile(item, target)
                }
            }
        }

        let root = assets.deletingLastPathComponent()
        let parts = root.appendingPathComponent("parts", isDirectory: true)
        for (directory, name) in [(assets, "assets"), (parts, "parts")] {
            if kind(directory).directory {
                let destination = work.appendingPathComponent(name, isDirectory: true)
                if linkExists(destination) { try? fm.removeItem(at: destination) }
                stageDirectory(directory, into: destination, ancestors: [])
            }
        }

        // Root-level CAD files may also be referenced directly. Never stage directories from the project root,
        // and never link over the temporary compiler input or its output files.
        let reserved: Set<String> = ["model.scad", "model.stl", "model.off", "model.3mf", "preview.png"]
        if let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                   options: [.skipsHiddenFiles]) {
            for item in items {
                let name = item.lastPathComponent
                guard !name.hasPrefix("."), !reserved.contains(name.lowercased()),
                      cadAssetExtensions.contains(item.pathExtension.lowercased()) else { continue }
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDirectory = values?.isSymbolicLink == true ? kind(item).directory : (values?.isDirectory ?? false)
                guard !isDirectory else { continue }
                stageFile(item, work.appendingPathComponent(name))
            }
        }

        // OpenSCAD surface() can read PNG heightmaps. Stage only images the model explicitly names.
        if source.contains("surface"),
           let regex = try? NSRegularExpression(pattern: #"surface\s*\(\s*(?:file\s*=\s*)?"([^"]+)""#) {
            let ns = source as NSString
            for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                let reference = ns.substring(with: match.range(at: 1))
                let components = reference.split(separator: "/").map(String.init).filter { $0 != "." }
                guard components.count > 1, ["assets", "parts"].contains(components[0]),
                      !components.contains(".."), !reference.hasPrefix("/"),
                      (reference as NSString).pathExtension.lowercased() == "png" else { continue }
                let base = components[0] == "assets" ? assets : parts
                let original = components.dropFirst().reduce(base) { $0.appendingPathComponent($1) }
                let destination = components.reduce(work) { $0.appendingPathComponent($1) }
                var isDir: ObjCBool = false
                if !linkExists(destination), fm.fileExists(atPath: original.path, isDirectory: &isDir), !isDir.boolValue {
                    try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    stageFile(original, destination)
                }
            }
        }
    }

    static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ProcessOutput {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            BackgroundWork.processes.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                    OpenSCADProcessRegistry.shared.register(process)
                } catch {
                    continuation.resume(throwing: OpenSCADError.launchFailed(error.localizedDescription))
                    return
                }

                let group = DispatchGroup()
                var outData = Data()
                var errData = Data()
                group.enter()
                DispatchQueue.global().async {
                    outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                group.enter()
                DispatchQueue.global().async {
                    errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                let deadline = DispatchTime.now() + timeout
                let waitResult = group.wait(timeout: deadline)
                if waitResult == .timedOut {
                    process.terminate()
                    OpenSCADProcessRegistry.shared.unregister(process)
                    _ = group.wait(timeout: .now() + 2)
                    continuation.resume(throwing: OpenSCADError.timedOut)
                    return
                }
                process.waitUntilExit()
                OpenSCADProcessRegistry.shared.unregister(process)
                if OpenSCADProcessRegistry.shared.consumeCancelFlag() {
                    continuation.resume(throwing: OpenSCADError.cancelled)
                    return
                }
                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                continuation.resume(returning: ProcessOutput(status: process.terminationStatus, stdout: stdout, stderr: stderr))
            }
        }
    }
}
