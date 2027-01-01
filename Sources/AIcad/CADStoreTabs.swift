import Foundation
import AppKit

/// View state that belongs to a tab but is not saved in the sidecar.
struct TabRuntimeState {
    var mesh: STLMesh?
    var stats: RenderStats?
    var contactSheetPNG: Data?
    var draft: String = ""
    var lastUserRequest: String = ""
    var awaitingPin = false
    var awaitingConfirmation = false
    var pinPlacementMode = false
    var pinPrompt: String?
    var pendingPinLabel: String?
    var laserColor: String = "red"
    /// partsRevision at the time this tab's mesh was rendered.
    var renderedPartsRevision = -1
    var compileError: String?
    var drawing2DPNG: Data?
    var historyView: HistoryViewState?
    var historyOverlayMesh: STLMesh?
}

extension CADStore {
    // MARK: - Tab bookkeeping

    var activeTabIndex: Int? {
        tabs.firstIndex { $0.id == activeTabID }
    }

    var activeTab: ProjectTab? {
        guard let i = activeTabIndex else { return nil }
        return tabs[i]
    }

    var activeTabName: String { activeTab?.name ?? "Main" }
    var activeTabSlug: String { activeTab?.slug ?? "main" }

    var partsDirectory: URL {
        projectDirectory.appendingPathComponent(PartModules.directoryName, isDirectory: true)
    }

    /// Copies the live editor state into the active tab record.
    func flushActiveTab() {
        guard let i = activeTabIndex else { return }
        tabs[i].scadCode = project.scadCode
        tabs[i].messages = messages
        tabs[i].pins = pins
        tabs[i].importedAsset = importedAsset
        tabs[i].history = history
        tabs[i].drawing2D = activeDrawing2D
        if let stats, compileError == nil {
            tabs[i].lastStats = RenderStatsSnapshot(stats)
        }
        var runtime = tabRuntime[activeTabID] ?? TabRuntimeState()
        runtime.mesh = mesh
        runtime.stats = stats
        runtime.contactSheetPNG = contactSheetPNG
        runtime.draft = draft
        runtime.lastUserRequest = lastUserRequest
        runtime.awaitingPin = awaitingPin
        runtime.awaitingConfirmation = awaitingConfirmation
        runtime.pinPlacementMode = pinPlacementMode
        runtime.pinPrompt = pinPrompt
        runtime.pendingPinLabel = pendingPinLabel
        runtime.laserColor = laserColor
        runtime.compileError = compileError
        runtime.drawing2DPNG = activeDrawing2DPNG
        runtime.historyView = currentHistoryView
        runtime.historyOverlayMesh = overlayMeshSource
        tabRuntime[activeTabID] = runtime
    }

    /// Loads the active tab record into the live editor state.
    func loadActiveTab() {
        guard let tab = activeTab else { return }
        resetPartOpacityForTabChange()
        let runtime = tabRuntime[tab.id] ?? TabRuntimeState()
        project.scadCode = tab.scadCode
        messages = tab.messages
        pins = tab.pins
        importedAsset = tab.importedAsset
        history = tab.history
        activeDrawing2D = tab.drawing2D
        if let doc = tab.drawing2D {
            if let cached = runtime.drawing2DPNG {
                activeDrawing2DPNG = cached
            } else {
                let rendered = Drawing2DRenderer.renderPNG(doc)
                activeDrawing2DPNG = rendered
                var updated = runtime
                updated.drawing2DPNG = rendered
                tabRuntime[tab.id] = updated
            }
        } else {
            activeDrawing2DPNG = nil
        }
        mesh = runtime.mesh
        stats = runtime.stats
        contactSheetPNG = runtime.contactSheetPNG
        draft = runtime.draft
        lastUserRequest = runtime.lastUserRequest
        awaitingPin = runtime.awaitingPin
        awaitingConfirmation = runtime.awaitingConfirmation
        pinPlacementMode = runtime.pinPlacementMode
        pinPrompt = runtime.pinPrompt
        pendingPinLabel = runtime.pendingPinLabel
        laserColor = runtime.laserColor
        compileError = runtime.compileError
        chatError = nil
        if let view = runtime.historyView ?? tab.history.current?.view {
            if let mesh = runtime.historyOverlayMesh, let ov = view.overlay {
                historyOverlayMeshes[ov.tabID] = mesh
            }
            applyHistoryView(view)
        } else {
            overlay = nil
            overlayMeshSource = nil
            overlayPrompt = nil
            moveOverlayMode = false
            overlayRevision += 1
        }
        breakHistoryCoalescing()
        pinRevision += 1
        geometryRevision += 1
        cameraResetToken += 1
    }

    /// Appends a chat message to the specified tab without disturbing whichever tab the user is currently viewing.
    func appendMessage(_ message: ChatMessage, to tabID: UUID) {
        if activeTabID == tabID {
            messages.append(message)
            if let i = activeTabIndex { tabs[i].messages = messages }
        } else if let i = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[i].messages.append(message)
        }
    }

    /// Applies updated OpenSCAD code to the specified tab safely even if the user switched tabs while AI was thinking.
    func applyAICode(_ code: String, summary: String, to tabID: UUID) async {
        let normalized = code.hasSuffix("\n") ? code : code + "\n"
        if activeTabID == tabID {
            prepareHistoryChange()
            project.scadCode = normalized
            clearOverlay(recordHistory: false)
            project.isDirty = true
            // Record before rendering so undo is available immediately and remains on the originating tab.
            pushHistory(summary)
            await renderCurrent()
        } else if let i = tabs.firstIndex(where: { $0.id == tabID }) {
            ensureInactiveHistoryBaseline(i)
            setTabCodeForHistory(normalized, tabID: tabID, summary: summary)
            partsRevision += 1
            project.isDirty = true
            UndoCommandRouter.shared.noteProjectChange()
            writePartModules()
        }
    }

    /// Starts a fresh project with a single "Main" tab.
    func resetTabs() {
        let tab = ProjectTab(name: "Main", slug: "main")
        tabs = [tab]
        activeTabID = tab.id
        tabRuntime = [:]
        partsRevision += 1
    }

    /// Writes parts/<slug>.scad for every tab into the working project directory.
    @discardableResult
    func writePartModules() -> BackgroundWork.Operation<Void> {
        flushActiveTab()
        let snapshot = tabs
        let directory = projectDirectory
        let session = projectSession
        let operation = BackgroundWork.submit {
            try PartModules.writeAll(snapshot, in: directory)
        }
        Task { @MainActor [weak self] in
            do { try await operation.value() }
            catch {
                guard let self, self.projectSession == session else { return }
                self.statusText = "Could not write parts/: \(error.localizedDescription)"
            }
        }
        return operation
    }

    /// True when the active tab's cached mesh is still valid.
    private func activeTabCacheIsFresh() -> Bool {
        guard let runtime = tabRuntime[activeTabID], runtime.mesh != nil || project.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let usesParts = project.scadCode.contains("parts/")
        return !usesParts || runtime.renderedPartsRevision == partsRevision
    }

    func markRendered() {
        var runtime = tabRuntime[activeTabID] ?? TabRuntimeState()
        runtime.renderedPartsRevision = partsRevision
        tabRuntime[activeTabID] = runtime
        if let i = activeTabIndex {
            tabs[i].lastStats = stats.map(RenderStatsSnapshot.init)
        }
    }

    // MARK: - Tab actions

    @discardableResult
    func addTab(name: String? = nil, select: Bool = true) -> ProjectTab {
        flushActiveTab()
        let count = tabs.count + 1
        let requested = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tabName = (requested?.isEmpty == false) ? requested! : "Object \(count)"
        let slug = TabSlug.unique(for: tabName, taken: Set(tabs.map(\.slug)))
        if hasUnrecordedHistoryChange { pushHistory("Manual edit") }
        flushActiveTab()
        let tab = ProjectTab(name: tabName, slug: slug)
        tabs.append(tab)
        partsRevision += 1
        project.isDirty = true
        writePartModules()
        if select {
            activeTabID = tab.id
            loadActiveTab()
            statusText = "Added tab \(tab.name)"
        }
        return tab
    }

    @discardableResult
    func selectTab(id: UUID) async -> Bool {
        guard tabs.contains(where: { $0.id == id }) else { return false }
        if id == activeTabID {
            if !activeTabCacheIsFresh() { await renderCurrent() }
            return true
        }
        if hasUnrecordedHistoryChange { pushHistory("Manual edit") }
        flushActiveTab()
        renderGeneration += 1
        activeTabID = id
        pendingPin = nil
        pendingPinRevision += 1
        if overlay != nil {
            overlay = nil
            overlayMeshSource = nil
            overlayPrompt = nil
            moveOverlayMode = false
            overlayRevision += 1
        }
        loadActiveTab()
        statusText = "Switched to tab \(activeTabName)"
        if activeDrawing2D == nil && !activeTabCacheIsFresh() {
            await renderCurrent()
            if importedAsset != nil, contactSheetPNG == nil { await makeContactSheet() }
        }
        return true
    }

    /// Finds a tab by UUID, slug, or name (case-insensitive).
    func findTab(_ key: String) -> ProjectTab? {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed), let tab = tabs.first(where: { $0.id == uuid }) { return tab }
        if let tab = tabs.first(where: { $0.slug == trimmed }) { return tab }
        if let tab = tabs.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return tab }
        return tabs.first { $0.slug == TabSlug.make(from: trimmed) }
    }

    @discardableResult
    func renameTab(id: UUID, to newName: String) -> Bool {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = tabs.firstIndex(where: { $0.id == id }) else { return false }
        flushActiveTab()
        let oldSlug = tabs[i].slug
        tabs[i].name = name
        let taken = Set(tabs.enumerated().filter { $0.offset != i }.map { $0.element.slug })
        let newSlug = TabSlug.unique(for: name, taken: taken)
        tabs[i].slug = newSlug
        if newSlug != oldSlug {
            rewritePartReferences(from: oldSlug, to: newSlug)
            if activeTabID == id { project.scadCode = tabs[i].scadCode }
        }
        partsRevision += 1
        project.isDirty = true
        writePartModules()
        statusText = "Renamed tab to \(name)"
        return true
    }

    /// Updates use <parts/old.scad> and old() calls in every tab after a slug change.
    private func rewritePartReferences(from old: String, to new: String) {
        for i in tabs.indices {
            var code = tabs[i].scadCode
            code = code.replacingOccurrences(of: "parts/\(old).scad", with: "parts/\(new).scad")
            if let regex = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9_$])\(NSRegularExpression.escapedPattern(for: old))\\s*\\(") {
                let range = NSRange(code.startIndex..., in: code)
                code = regex.stringByReplacingMatches(in: code, range: range, withTemplate: "\(new)(")
            }
            tabs[i].scadCode = code
            for h in tabs[i].history.entries.indices {
                tabs[i].history.entries[h].scadCode = tabs[i].history.entries[h].scadCode
                    .replacingOccurrences(of: "parts/\(old).scad", with: "parts/\(new).scad")
                if var transition = tabs[i].history.entries[h].transition {
                    for l in transition.linked.indices {
                        transition.linked[l].before = transition.linked[l].before.replacingOccurrences(of: "parts/\(old).scad", with: "parts/\(new).scad")
                        transition.linked[l].after = transition.linked[l].after.replacingOccurrences(of: "parts/\(old).scad", with: "parts/\(new).scad")
                    }
                    tabs[i].history.entries[h].transition = transition
                }
            }
        }
        if let i = activeTabIndex {
            project.scadCode = tabs[i].scadCode
            history = tabs[i].history
        }
    }

    @discardableResult
    func duplicateTab(id: UUID) -> ProjectTab? {
        flushActiveTab()
        guard let source = tabs.first(where: { $0.id == id }) else { return nil }
        var copy = source
        copy.id = UUID()
        copy.name = source.name + " copy"
        copy.slug = TabSlug.unique(for: copy.name, taken: Set(tabs.map(\.slug)))
        if let index = tabs.firstIndex(where: { $0.id == id }) {
            tabs.insert(copy, at: index + 1)
        } else {
            tabs.append(copy)
        }
        if let runtime = tabRuntime[id] { tabRuntime[copy.id] = runtime }
        partsRevision += 1
        project.isDirty = true
        writePartModules()
        statusText = "Duplicated tab \(source.name)"
        return copy
    }

    @discardableResult
    func deleteTab(id: UUID) async -> Bool {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        flushActiveTab()
        if activeTabID == id, hasUnrecordedHistoryChange {
            pushHistory("Manual edit")
            flushActiveTab()
        }
        let removed = tabs.remove(at: index)
        tabRuntime[id] = nil
        partsRevision += 1
        project.isDirty = true
        if activeTabID == id {
            let next = tabs[min(index, tabs.count - 1)]
            activeTabID = next.id
            loadActiveTab()
            writePartModules()
            recordDeletedTab(removed, index: index)
            await renderCurrent()
        } else {
            recordDeletedTab(removed, index: index)
            writePartModules()
        }
        statusText = "Deleted tab \(removed.name)"
        return true
    }

    func tabSummaries() -> [[String: Any]] {
        flushActiveTab()
        return tabs.map { tab in
            var obj: [String: Any] = [
                "id": tab.id.uuidString,
                "name": tab.name,
                "slug": tab.slug,
                "active": tab.id == activeTabID,
                "module": "use <parts/\(tab.slug).scad>; \(tab.slug)();",
                "historyCount": tab.history.entries.count,
                "historyIndex": tab.history.index,
                "messageCount": tab.messages.count,
                "pinCount": tab.pins.count,
                "imported": tab.importedAsset != nil,
                "scadChars": tab.scadCode.count,
                "isMockup": tab.isMockup
            ]
            obj["importedAsset"] = tab.importedAsset?.originalName ?? NSNull()
            obj["sizeX"] = tab.lastStats?.sizeX ?? NSNull()
            obj["sizeY"] = tab.lastStats?.sizeY ?? NSNull()
            obj["sizeZ"] = tab.lastStats?.sizeZ ?? NSNull()
            obj["triangleCount"] = tab.lastStats?.triangleCount ?? NSNull()
            return obj
        }
    }

    /// Description of the other tabs, injected into every Grok prompt.
    func otherTabsContextText() -> String {
        flushActiveTab()
        var lines: [String] = []
        if let stats, compileError == nil {
            lines.append("The tab you are editing, \"\(activeTabName)\", currently renders with exact bounds \(stats.boundsText) (mm, in its own OpenSCAD coordinates).")
        }
        lines.append("This project has \(tabs.count) object tab\(tabs.count == 1 ? "" : "s"). You are editing the tab \"\(activeTabName)\" (module \(activeTabSlug)()).")
        let others = tabs.filter { $0.id != activeTabID }
        if others.isEmpty {
            lines.append("There are no other tabs yet.")
        } else {
            lines.append("Other tabs in this project, each available as a reusable OpenSCAD module:")
            for tab in others {
                var line = "- Tab \"\(tab.name)\": use <parts/\(tab.slug).scad>; then call \(tab.slug)();"
                if let s = tab.lastStats {
                    line += " Rendered size \(s.dimensionsText), \(s.triangleCount) triangles. Exact bounds in its own coordinates (mm): \(s.boundsText)."
                } else if tab.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    line += " This tab is empty."
                } else {
                    line += " Size not rendered yet."
                }
                if let asset = tab.importedAsset {
                    line += " Imported mesh \(asset.originalName)."
                }
                lines.append(line)
            }
            lines.append("Use these exact min/max bounds to line tabs up (for example to center one tab on another, match faces, or place one inside another) before applying translate/rotate/scale.")
            lines.append("When the user asks to combine, add, subtract, or intersect another tab, reuse it with use <parts/<slug>.scad>; and <slug>(); inside union(), difference(), or intersection(). Never recreate another tab's geometry by hand.")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Rename prompt

    func promptRenameTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.informativeText = "Other tabs reuse this tab as module \(tab.slug)(). Renaming updates those references."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = tab.name
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            renameTab(id: id, to: field.stringValue)
        }
    }
}

extension CADStore {
    /// Renders the active tab first, displays it immediately, then caches the remaining tabs in the background.
    func renderAllTabs() async {
        flushActiveTab()
        let original = activeTabID
        let configuredBinary = settings.openSCADPath
        let assets = assetsDirectory
        let directory = projectDirectory
        let session = projectSession
        let token = UUID()

        // A newer batch supersedes an older batch without stopping the UI.
        batchCancelTask?.cancel()
        projectBatchToken = token
        projectBatchCancelled = false
        isRenderingProjectTabs = true
        setBackgroundProgress("Preparing project files…")

        let work = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.performRenderAllTabs(original: original, configuredBinary: configuredBinary,
                                            assets: assets, directory: directory, session: session, token: token)
        }
        batchCancelTask = work
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func performRenderAllTabs(original: UUID, configuredBinary: String, assets: URL,
                                      directory: URL, session: UUID, token: UUID) async {
        func isCurrent() -> Bool {
            projectSession == session && projectBatchToken == token
        }
        defer {
            if isCurrent() {
                isRenderingProjectTabs = false
                batchCancelTask = nil
                backgroundProgress = ""
                finishBackgroundProgress()
            }
        }

        let snapshot = tabs
        do {
            try await BackgroundWork.submit {
                try PartModules.writeAll(snapshot, in: directory)
            }.value()
        } catch {
            if isCurrent() {
                chatError = "Could not write parts/: \(error.localizedDescription)"
            }
        }
        guard isCurrent() else { return }

        let binary = try? await BackgroundWork.run {
            OpenSCADEngine.resolveBinary(configured: configuredBinary)
        }
        guard isCurrent() else { return }

        var remaining = tabs
            .filter { !$0.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map(\.id)
        let total = remaining.count
        var completed = 0
        var failures = 0

        while !remaining.isEmpty {
            guard isCurrent() else { return }
            if Task.isCancelled || projectBatchCancelled { break }

            // Prioritize the active tab, including when the user switches to a tab that has not rendered yet.
            let next = remaining.firstIndex(where: { $0 == activeTabID })
                ?? (completed == 0 ? remaining.firstIndex(where: { $0 == original }) : nil)
                ?? 0
            let id = remaining.remove(at: next)
            guard let tab = tabs.first(where: { $0.id == id }) else {
                completed += 1
                continue
            }
            let code = id == activeTabID ? project.scadCode : tab.scadCode
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                completed += 1
                continue
            }
            let revision = partsRevision
            let generation = renderGeneration
            let label = "Rendering tab \(completed + 1)/\(total): \(tab.name)"
            setBackgroundProgress(label + "…")

            var compiled: OpenSCADCompileResult?
            var failure: Error?
            do {
                compiled = try await RenderProgress.$handler.withValue({ [weak self] stage in
                    await MainActor.run {
                        guard let self, self.projectSession == session, self.projectBatchToken == token,
                              !self.projectBatchCancelled else { return }
                        if self.isSending || self.isRendering {
                            self.backgroundProgress = label + " · " + stage
                        } else {
                            self.setBackgroundProgress(label + " · " + stage)
                        }
                    }
                }, operation: {
                    try await OpenSCADEngine.compile(scad: code, binary: binary ?? nil, assetsDirectory: assets)
                })
            } catch {
                failure = error
            }

            guard isCurrent() else { return }
            if Task.isCancelled || projectBatchCancelled { break }
            completed += 1

            // Preserve edits or a more recent individual render completed while this tab was compiling.
            guard let i = tabs.firstIndex(where: { $0.id == id }) else { continue }
            let liveCode = id == activeTabID ? project.scadCode : tabs[i].scadCode
            guard liveCode == code else { continue }
            if id == activeTabID && generation != renderGeneration &&
                (isRendering || tabRuntime[id]?.renderedPartsRevision == partsRevision) && tabRuntime[id]?.mesh != nil {
                continue
            }

            if id == activeTabID { flushActiveTab() }
            var runtime = tabRuntime[id] ?? TabRuntimeState()
            if let result = compiled {
                let st = RenderStats(
                    sizeX: Double(result.mesh.bounds.sizeX),
                    sizeY: Double(result.mesh.bounds.sizeY),
                    sizeZ: Double(result.mesh.bounds.sizeZ),
                    triangleCount: result.mesh.triangleCount,
                    duration: result.duration,
                    format: result.mesh.format.rawValue,
                    minX: Double(result.mesh.bounds.minX), minY: Double(result.mesh.bounds.minY), minZ: Double(result.mesh.bounds.minZ),
                    maxX: Double(result.mesh.bounds.maxX), maxY: Double(result.mesh.bounds.maxY), maxZ: Double(result.mesh.bounds.maxZ)
                )
                runtime.mesh = result.mesh
                runtime.stats = st
                runtime.compileError = nil
                runtime.renderedPartsRevision = revision
                tabs[i].lastStats = RenderStatsSnapshot(st)
                tabRuntime[id] = runtime

                if id == activeTabID {
                    mesh = result.mesh
                    stats = st
                    compileError = nil
                    lastLog = result.log
                    geometryRevision += 1
                    cameraResetToken += 1
                }
            } else if failure != nil {
                failures += 1
            }
        }

        guard isCurrent() else { return }
        if Task.isCancelled || projectBatchCancelled {
            if !isSending { statusText = "Rendering cancelled (\(completed)/\(total) tabs)" }
        } else if !isSending && !isRendering {
            if failures > 0 {
                statusText = "Rendered \(completed - failures)/\(total) tabs; \(failures) could not be rendered"
            } else {
                statusText = "Rendered \(completed) tab\(completed == 1 ? "" : "s")"
            }
        }
    }
}
