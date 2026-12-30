import Foundation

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
        var any: Bool { enableFlag || backendFlag }
    }

    /// OpenSCAD 2024.x turns Manifold on with `--enable=manifold`. Later builds also accept `--backend=Manifold`.
    static func manifoldSupport(_ binary: String) async -> ManifoldSupport {
        var support = ManifoldSupport(enableFlag: false, backendFlag: false)
        if let result = try? await runProcess(executable: binary, arguments: ["--help"], timeout: 15) {
            let text = (result.stdout + "\n" + result.stderr).lowercased()
            support.enableFlag = text.contains("manifold")
            support.backendFlag = text.contains("--backend")
        }
        return support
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

    static func compile(scad: String, binary: String?, timeout: TimeInterval = 120, assetsDirectory: URL? = nil, preserveColors: Bool = true) async throws -> OpenSCADCompileResult {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        guard let binary, FileManager.default.isExecutableFile(atPath: binary) else {
            throw OpenSCADError.binaryNotFound
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("aicad-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let input = work.appendingPathComponent("model.scad")
        let output = work.appendingPathComponent("model.stl")
        try source.write(to: input, atomically: true, encoding: .utf8)
        copyAssets(assetsDirectory, into: work)

        let start = Date()
        var usedManifold = false
        let manifold = await manifoldSupport(binary)
        var args = ["-o", output.path, "--export-format", "binstl", input.path]
        if manifold.any {
            args.insert(contentsOf: manifoldArguments(manifold), at: 0)
            usedManifold = true
        }

        var result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
        var log = combinedLog(result)

        if usedManifold && (result.status != 0 || !fm.fileExists(atPath: output.path)) && mentionsUnknownBackend(log) {
            usedManifold = false
            args = ["-o", output.path, "--export-format", "binstl", input.path]
            result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
            log = combinedLog(result)
        }

        // Older builds may not accept --export-format.
        if (result.status != 0 || !fm.fileExists(atPath: output.path)) && log.lowercased().contains("export-format") {
            args = (usedManifold ? manifoldArguments(manifold) : []) + ["-o", output.path, input.path]
            result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
            log = combinedLog(result)
        }

        let duration = Date().timeIntervalSince(start)

        guard fm.fileExists(atPath: output.path) else {
            if result.status != 0 {
                throw OpenSCADError.compileFailed(cleanLog(log, status: result.status))
            }
            throw OpenSCADError.noOutput
        }

        let data = try Data(contentsOf: output)
        if data.isEmpty {
            throw OpenSCADError.compileFailed(cleanLog(log, status: result.status))
        }

        do {
            var mesh = try STLParser.parse(data)
            if preserveColors, !Task.isCancelled {
                let coloredSources = OpenSCADColors.sources(for: source)
                if !coloredSources.isEmpty {
                    var components: [(color: STLColor?, mesh: STLMesh)] = []
                    for item in coloredSources {
                        if Task.isCancelled { break }
                        if let component = try? await compile(scad: item.code, binary: binary, timeout: timeout,
                                                              assetsDirectory: assetsDirectory, preserveColors: false) {
                            components.append((color: item.color, mesh: component.mesh))
                        }
                    }
                    if !components.isEmpty {
                        OpenSCADColors.apply(components, to: &mesh)
                    }
                }
                if !Task.isCancelled {
                    await AssemblyParts.annotate(source: source, mesh: &mesh, binary: binary, assetsDirectory: assetsDirectory)
                }
            }
            return OpenSCADCompileResult(
                stlData: data,
                mesh: mesh,
                duration: duration,
                log: log,
                binaryPath: binary,
                usedManifold: usedManifold
            )
        } catch {
            let detail = cleanLog(log, status: result.status)
            throw OpenSCADError.compileFailed(detail.isEmpty ? error.localizedDescription : detail + "\n" + error.localizedDescription)
        }
    }

    /// Renders a PNG preview with the OpenSCAD CLI. Used when no SceneKit viewport is attached.
    static func renderPNG(scad: String, binary: String?, width: Int, height: Int, angle: String?, assetsDirectory: URL? = nil) async throws -> Data {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        guard let binary, FileManager.default.isExecutableFile(atPath: binary) else {
            throw OpenSCADError.binaryNotFound
        }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("aicad-png-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let input = work.appendingPathComponent("model.scad")
        let output = work.appendingPathComponent("preview.png")
        try source.write(to: input, atomically: true, encoding: .utf8)
        copyAssets(assetsDirectory, into: work)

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
        if !fm.fileExists(atPath: output.path) {
            args.removeAll { $0.hasPrefix("--enable") || $0.hasPrefix("--backend") || $0.hasPrefix("--camera") }
            result = try await runProcess(executable: binary, arguments: args, timeout: 180)
        }
        guard fm.fileExists(atPath: output.path) else {
            throw OpenSCADError.compileFailed(cleanLog(combinedLog(result), status: result.status))
        }
        return try Data(contentsOf: output)
    }

    /// Exports the current model to STL or 3MF at a user-chosen URL.
    static func export(scad: String, binary: String?, to destination: URL, timeout: TimeInterval = 180, assetsDirectory: URL? = nil) async throws -> String {
        let source = scad.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw OpenSCADError.emptySource }
        guard let binary, FileManager.default.isExecutableFile(atPath: binary) else {
            throw OpenSCADError.binaryNotFound
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("aicad-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let input = work.appendingPathComponent("model.scad")
        try source.write(to: input, atomically: true, encoding: .utf8)
        copyAssets(assetsDirectory, into: work)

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
        if (result.status != 0 || !fm.fileExists(atPath: destination.path)) && mentionsUnknownBackend(log) {
            args.removeAll { $0.hasPrefix("--backend") || $0.hasPrefix("--enable") }
            result = try await runProcess(executable: binary, arguments: args, timeout: timeout)
            log = combinedLog(result)
        }
        guard fm.fileExists(atPath: destination.path) else {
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


    /// Copies the project's assets/ folder next to the temporary .scad so relative import("assets/...") resolves.
    static func copyAssets(_ assets: URL?, into work: URL) {
        guard let assets else { return }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: assets.path, isDirectory: &isDir), isDir.boolValue {
            let dest = work.appendingPathComponent("assets", isDirectory: true)
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: assets, to: dest)
        }
        // Reusable tab modules live in parts/ beside assets/.
        let parts = assets.deletingLastPathComponent().appendingPathComponent("parts", isDirectory: true)
        var partsDir: ObjCBool = false
        if fm.fileExists(atPath: parts.path, isDirectory: &partsDir), partsDir.boolValue {
            let dest = work.appendingPathComponent("parts", isDirectory: true)
            try? fm.removeItem(at: dest)
            try? fm.copyItem(at: parts, to: dest)
        }
    }

    static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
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
