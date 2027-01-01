import Foundation
import Darwin

/// Dedicated queues keep blocking disk, iCloud, and process calls away from the UI and Swift's cooperative pool.
enum BackgroundWork {
    static let projectIO = DispatchQueue(label: "com.aicad.project-io", qos: .userInitiated)
    static let staging = DispatchQueue(label: "com.aicad.asset-staging", qos: .userInitiated, attributes: .concurrent)
    static let processes = DispatchQueue(label: "com.aicad.openscad", qos: .userInitiated, attributes: .concurrent)

    final class Operation<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<T, Error>?
        private var waiters: [CheckedContinuation<T, Error>] = []

        func finish(_ value: Result<T, Error>) {
            lock.lock()
            result = value
            let pending = waiters
            waiters.removeAll()
            lock.unlock()
            for waiter in pending { waiter.resume(with: value) }
        }

        func value() async throws -> T {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                } else {
                    waiters.append(continuation)
                    lock.unlock()
                }
            }
        }
    }

    private static let lock = NSLock()
    private static var pendingProjectIO = 0

    static var hasPendingProjectIO: Bool {
        lock.lock(); defer { lock.unlock() }
        return pendingProjectIO > 0
    }

    /// Enqueues immediately, preserving the order of edits, saves, and opens made on the main thread.
    @discardableResult
    static func submit<T>(_ operation: @escaping () throws -> T) -> Operation<T> {
        let completion = Operation<T>()
        lock.lock()
        pendingProjectIO += 1
        lock.unlock()
        projectIO.async {
            let result = Result { try operation() }
            lock.lock()
            pendingProjectIO -= 1
            lock.unlock()
            completion.finish(result)
        }
        return completion
    }

    static func run<T>(on queue: DispatchQueue = staging, _ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try operation() })
            }
        }
    }

    static func waitForProjectIO() async {
        guard hasPendingProjectIO else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            projectIO.async { continuation.resume() }
        }
    }

    /// Used only when quitting so an already-requested save is not lost.
    static func finishProjectIOBeforeTermination(timeout: TimeInterval = 10) {
        guard hasPendingProjectIO else { return }
        let semaphore = DispatchSemaphore(value: 0)
        projectIO.async { semaphore.signal() }
        _ = semaphore.wait(timeout: .now() + timeout)
    }
}

enum RenderProgress {
    @TaskLocal static var handler: (@Sendable (String) async -> Void)? = nil

    static func report(_ message: String) async {
        if let handler { await handler(message) }
    }
}

struct LoadedProject {
    var url: URL
    var text: String
    var sidecar: URL
    var context: Result<AIcadSessionContext, Error>?

    static func locations(for selected: URL) -> (URL, URL) {
        if selected.lastPathComponent.lowercased().hasSuffix(".aicad.json") {
            return (AIcadSessionContext.scadURL(forSidecar: selected), selected)
        }
        return (selected, AIcadSessionContext.sidecarURL(for: selected))
    }

    static func read(_ selected: URL) throws -> LoadedProject {
        let (url, sidecar) = locations(for: selected)
        let text = try String(contentsOf: url, encoding: .utf8)
        let fm = FileManager.default
        let placeholder = sidecar.deletingLastPathComponent()
            .appendingPathComponent("." + sidecar.lastPathComponent + ".icloud")
        var context: Result<AIcadSessionContext, Error>?
        if fm.fileExists(atPath: sidecar.path) {
            context = Result { try AIcadSessionContext.read(from: sidecar) }
        } else if fm.fileExists(atPath: placeholder.path) {
            // Older iCloud placeholders hide the original sidecar until it has downloaded.
            context = Result {
                try fm.startDownloadingUbiquitousItem(at: sidecar)
                let deadline = Date().addingTimeInterval(60)
                while !fm.fileExists(atPath: sidecar.path) && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.2)
                }
                return try AIcadSessionContext.read(from: sidecar)
            }
        }
        return LoadedProject(url: url, text: text, sidecar: sidecar, context: context)
    }
}

extension CADStore {
    func externalModuleInBackground(source: String, partsDirectory: URL) async -> (name: String, url: URL)? {
        let previousStatus = statusText
        let previousActive = activeStage
        let report = BackgroundWork.hasPendingProjectIO
        let session = projectSession
        if report && !isSending {
            activeStage = "Preparing project files…"
            statusText = "Preparing project files…"
        }
        await BackgroundWork.waitForProjectIO()
        let result = try? await BackgroundWork.run {
            PartTransformCode.externalModuleFile(source: source, partsDirectory: partsDirectory)
        }
        if report && !isSending && projectSession == session && statusText == "Preparing project files…" {
            statusText = previousStatus
            activeStage = previousActive
        }
        return result ?? nil
    }
}
