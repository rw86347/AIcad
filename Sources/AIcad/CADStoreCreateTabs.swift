import Foundation

extension CADStore {
    enum CreateTabResult: Equatable {
        case created(UUID)
        case updated(UUID)
        case failed(String)

        var id: UUID? {
            switch self {
            case .created(let id), .updated(let id): return id
            case .failed: return nil
            }
        }
    }

    /// Finds the tab that create_tab would update: same name ignoring case, or the same slug.
    func existingTabForCreation(named name: String) -> ProjectTab? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let tab = tabs.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return tab }
        let slug = TabSlug.make(from: trimmed)
        return tabs.first(where: { $0.slug == slug })
    }

    /// Creates or updates a tab without changing the active tab, and immediately writes its reusable module.
    @discardableResult
    func upsertTab(from action: AIcadAction) -> CreateTabResult {
        guard let name = AIcadAction.cleaned(action.name) ?? AIcadAction.cleaned(action.tab) else {
            return .failed("Could not create a tab: the create_tab action has no name.")
        }
        flushActiveTab()
        if history.current != nil || !project.scadCode.isEmpty { prepareHistoryChange() }
        flushActiveTab()

        var newCode = action.scad
        if let code = newCode, !code.isEmpty, !code.hasSuffix("\n") {
            newCode = code + "\n"
        }

        let result: CreateTabResult
        if let existing = existingTabForCreation(named: name),
           let i = tabs.firstIndex(where: { $0.id == existing.id }) {
            if let code = newCode, code != tabs[i].scadCode {
                var tab = tabs[i]
                if tab.history.current?.scadCode != tab.scadCode {
                    tab.history.push(HistoryEntry(
                        summary: "Previous version of \(tab.name)",
                        scadCode: tab.scadCode, pins: tab.pins,
                        importedAsset: tab.importedAsset, messageCount: tab.messages.count
                    ))
                }
                tab.scadCode = code
                var updatedEntry = HistoryEntry(
                    summary: "AI updated tab \(tab.name)",
                    scadCode: code, pins: tab.pins,
                    importedAsset: tab.importedAsset, messageCount: tab.messages.count
                )
                updatedEntry.view = tab.id == activeTabID ? currentHistoryView : (tabRuntime[tab.id]?.historyView ?? tab.history.current?.view ?? HistoryViewState(drawing: tab.drawing2D))
                tab.history.push(updatedEntry)
                tab.lastStats = nil
                tabs[i] = tab
                invalidateTabRender(tab.id)
                if tab.id == activeTabID {
                    project.scadCode = code
                    history = tab.history
                    breakHistoryCoalescing()
                    UndoCommandRouter.shared.noteProjectChange()
                    mesh = nil
                    stats = nil
                    contactSheetPNG = nil
                    compileError = nil
                    renderGeneration += 1
                    isRendering = false
                    geometryRevision += 1
                }
                partsRevision += 1
                project.isDirty = true
            }
            result = .updated(existing.id)
        } else {
            let code = newCode ?? ""
            var newHistory = HistoryStack()
            newHistory.push(HistoryEntry(
                summary: "AI created tab \(name)",
                scadCode: code, pins: [], importedAsset: nil, messageCount: 0
            ))
            let tab = ProjectTab(
                name: name,
                slug: TabSlug.unique(for: name, taken: Set(tabs.map(\.slug))),
                scadCode: code,
                history: newHistory
            )
            tabs.append(tab)
            partsRevision += 1
            project.isDirty = true
            result = .created(tab.id)
        }

        let snapshot = tabs
        let directory = projectDirectory
        let session = projectSession
        let operation = BackgroundWork.submit { try PartModules.writeAll(snapshot, in: directory) }
        Task { @MainActor [weak self] in
            do { try await operation.value() }
            catch {
                guard let self, self.projectSession == session else { return }
                let message = "Could not write parts/: \(error.localizedDescription)"
                self.statusText = message
                self.chatError = message
            }
        }
        return result
    }

    private func invalidateTabRender(_ id: UUID) {
        var runtime = tabRuntime[id] ?? TabRuntimeState()
        runtime.mesh = nil
        runtime.stats = nil
        runtime.contactSheetPNG = nil
        runtime.compileError = nil
        runtime.renderedPartsRevision = -1
        tabRuntime[id] = runtime
    }

    /// Renders a tab without switching to it.
    private func renderTabInBackground(_ id: UUID) async {
        flushActiveTab()
        guard let tab = tabs.first(where: { $0.id == id }),
              !tab.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if id == activeTabID {
            await renderCurrent()
            return
        }
        let code = tab.scadCode
        let revision = partsRevision
        beginStage("Rendering tab \(tab.name) with OpenSCAD…")
        do {
            let compiled = try await OpenSCADEngine.compile(
                scad: code, binary: settings.resolvedOpenSCADPath, assetsDirectory: assetsDirectory
            )
            guard let i = tabs.firstIndex(where: { $0.id == id }), tabs[i].scadCode == code else { return }
            let m = compiled.mesh
            let st = RenderStats(
                sizeX: Double(m.bounds.sizeX), sizeY: Double(m.bounds.sizeY), sizeZ: Double(m.bounds.sizeZ),
                triangleCount: m.triangleCount, duration: compiled.duration, format: m.format.rawValue,
                minX: Double(m.bounds.minX), minY: Double(m.bounds.minY), minZ: Double(m.bounds.minZ),
                maxX: Double(m.bounds.maxX), maxY: Double(m.bounds.maxY), maxZ: Double(m.bounds.maxZ)
            )
            var runtime = tabRuntime[id] ?? TabRuntimeState()
            runtime.mesh = m
            runtime.stats = st
            runtime.compileError = nil
            runtime.renderedPartsRevision = revision
            tabRuntime[id] = runtime
            tabs[i].lastStats = RenderStatsSnapshot(st)
            if id == activeTabID {
                mesh = m
                stats = st
                compileError = nil
                geometryRevision += 1
            }
        } catch {
            guard let i = tabs.firstIndex(where: { $0.id == id }), tabs[i].scadCode == code else { return }
            var runtime = tabRuntime[id] ?? TabRuntimeState()
            runtime.compileError = error.localizedDescription
            tabRuntime[id] = runtime
            if id == activeTabID { compileError = error.localizedDescription }
        }
    }

    private func appendChat(_ message: ChatMessage, to id: UUID) {
        if id == activeTabID {
            messages.append(message)
        } else if let i = tabs.firstIndex(where: { $0.id == id }) {
            tabs[i].messages.append(message)
        }
    }

    private func updateChat(_ id: UUID, change: (inout ChatMessage) -> Void) {
        if let i = messages.firstIndex(where: { $0.id == id }) {
            change(&messages[i])
        }
        flushActiveTab()
        for t in tabs.indices {
            if let i = tabs[t].messages.firstIndex(where: { $0.id == id }) {
                change(&tabs[t].messages[i])
            }
        }
        if let tab = activeTab { messages = tab.messages }
    }

    /// Executes every action in a reply that creates or updates tabs, in the order Grok wrote them.
    func executeTabActions(
        in replyText: String,
        appliedCode: Bool = false,
        render: Bool = true,
        postMessage: Bool = true,
        originTabID: UUID? = nil,
        isCancelled: () -> Bool = { false }
    ) async {
        let actions = AIcadActionParser.parse(from: replyText)
        let origin = originTabID ?? activeTabID
        let userLeftOrigin = activeTabID != origin
        let lastCreate = actions.lastIndex(where: { CADStore.isTabCreationAction($0) })

        // Existing tabs are known before execution; compute accurate fallback text first.
        var initialText = AIcadActionParser.stripActions(from: replyText)
        let useFallback = initialText.isEmpty
        if !useFallback && actions.contains(where: { $0.action == "place_pin" }) {
            initialText = assistantMessage(for: replyText, appliedCode: appliedCode)
        }

        var messageIDs: [UUID] = []
        func post(_ text: String) {
            guard postMessage else { return }
            let message = ChatMessage(role: .assistant, text: text, appliedCode: true)
            appendChat(message, to: origin)
            messageIDs = [message.id]
        }
        // Post before mutations only when there is prose; otherwise post after all actions complete.
        if !useFallback { post(initialText) }

        var descriptions: [String] = useFallback && appliedCode ? ["I updated the model."] : []
        var errors: [String] = []
        var changed: [UUID] = []
        var requestedSelection: UUID?
        var mockupAutoSelectID: UUID?
        var sawCreate = false

        for (index, action) in actions.enumerated() {
            if isCancelled() { break }
            switch action.action {
            case "create_tab", "create_mockup":
                sawCreate = true
                var effectiveAction = action
                if let name = action.name ?? action.tab, let code = action.scad,
                   let existing = existingTabForCreation(named: name),
                   wouldPolluteSourcePart(code, existingCode: existing.id == activeTabID ? project.scadCode : existing.scadCode) {
                    var target = "Assembly"
                    if let assembly = existingTabForCreation(named: target),
                       assembly.id == existing.id || (!assembly.scadCode.isEmpty && referencedParts(in: assembly.scadCode).isEmpty) {
                        var n = 2
                        while existingTabForCreation(named: "Assembly \(n)") != nil { n += 1 }
                        target = "Assembly \(n)"
                    }
                    effectiveAction.name = target
                    descriptions.append("I kept the \(existing.name) tab unchanged.")
                }
                clearOverlay(recordHistory: false)
                let result = upsertTab(from: effectiveAction)
                switch result {
                case .failed(let error):
                    errors.append(error)
                    continue
                case .created(let id):
                    changed.append(id)
                    descriptions.append("I created the \(tabs.first(where: { $0.id == id })?.name ?? "new") tab.")
                case .updated(let id):
                    changed.append(id)
                    descriptions.append("I updated the \(tabs.first(where: { $0.id == id })?.name ?? "existing") tab.")
                }
                guard let id = result.id else { continue }
                let shouldSelect = (action.select ?? (index == lastCreate)) && !userLeftOrigin
                if shouldSelect {
                    requestedSelection = id
                    if activeTabID != id {
                        flushActiveTab()
                        renderGeneration += 1
                        isRendering = false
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
                    }
                }
                if action.isMockup == true || action.action == "create_mockup" {
                    markMockup(tabID: id, isMockup: true)
                    // Always bring a new temporary mockup to the front so the "Is this right?" banner is visible,
                    // even if AI wrote "select": false or the user looked at another tab meanwhile.
                    requestedSelection = id
                    mockupAutoSelectID = id
                    descriptions.append("This is a temporary Mockup tab — please check it: Is this right? [Yes ✓] [No ✗] [Other comments…]")
                } else if action.isMockup == false {
                    markMockup(tabID: id, isMockup: false)
                }
                if render { await renderTabInBackground(id) }

            case "place_pin":
                if render && (mesh == nil || tabRuntime[activeTabID]?.renderedPartsRevision != partsRevision) {
                    await renderCurrent()
                }
                let pin = placeProposedPin(action)
                descriptions.append(action.descriptiveMessage(resolvedPin: pin))
                flushActiveTab()

            case "request_pin":
                if actions.contains(where: { $0.action == "place_pin" }) { continue }
                awaitingPin = true
                pinPlacementMode = true
                pendingPin = nil
                pendingPinRevision += 1
                pendingPinLabel = action.label
                laserColor = LaserColor.normalize(action.color)
                pinPrompt = action.prompt ?? "Click on the 3D model."
                descriptions.append(action.descriptiveMessage())
                flushActiveTab()

            case "overlay_tab":
                if let key = action.tab, render {
                    await activateOverlay(
                        tabKey: key, color: action.color, opacity: action.opacity,
                        translate: action.translate, rotate: action.rotate, scale: action.scale,
                        prompt: action.prompt, ringBell: false
                    )
                }
                descriptions.append(action.descriptiveMessage(overlayTabName: action.tab.flatMap { findTab($0)?.name }))

            default:
                descriptions.append(action.descriptiveMessage())
            }
        }

        if !isCancelled() {
            if let mockup = mockupAutoSelectID, tabs.contains(where: { $0.id == mockup }) {
                requestedSelection = mockup
            }
            if let target = requestedSelection, activeTabID != target, !userLeftOrigin || target == mockupAutoSelectID {
                _ = await selectTab(id: target)
            }
            if render {
                let current = tabRuntime[activeTabID]
                let changedActive = changed.contains(activeTabID)
                let stale = project.scadCode.contains("parts/") && current?.renderedPartsRevision != partsRevision
                if (changedActive || stale || appliedCode) && current?.compileError == nil {
                    if mesh == nil || stale {
                        await renderCurrent()
                    }
                }
            }
        } else {
            descriptions.append("Cancelled.")
        }

        for id in changed {
            if let tab = tabs.first(where: { $0.id == id }), let error = tabRuntime[id]?.compileError {
                let line = "\(tab.name) could not be rendered: \(error)"
                if !errors.contains(line) { errors.append(line) }
            }
        }

        if useFallback {
            var text = descriptions.joined(separator: "\n\n")
            if text.isEmpty {
                text = sawCreate || !errors.isEmpty ? "" : AIcadActionParser.fallbackMessage(for: [], appliedCode: appliedCode)
            }
            if !errors.isEmpty {
                if !text.isEmpty { text += "\n\n" }
                text += errors.joined(separator: "\n\n")
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = "I finished processing the tab actions."
            }
            post(text)
            initialText = text
        } else if !errors.isEmpty {
            let errorsText = errors.joined(separator: "\n\n")
            for id in messageIDs {
                updateChat(id) { $0.text += "\n\n" + errorsText }
            }
            initialText += "\n\n" + errorsText
        }

        // Make the explanation visible in the newly selected tab as well.
        if postMessage, activeTabID != origin, tabs.contains(where: { $0.id == activeTabID }) {
            messages.append(ChatMessage(role: .assistant, text: initialText, appliedCode: true))
        }
        awaitingConfirmation = pendingPin == nil && !awaitingPin && !isCancelled()
        if !isCancelled() {
            let count = changed.count
            if errors.isEmpty {
                statusText = "Processed \(count) tab change\(count == 1 ? "" : "s")"
            } else {
                statusText = "Some tab actions failed"
            }
        }
        writePartModules()
    }
}

extension CADStore {
    var lastUserRequestForCurrentTab: String {
        messages.last(where: {
            $0.role == .user && !$0.text.hasPrefix("Visual review:") && !$0.text.hasPrefix("Review Render:")
        })?.text ?? ""
    }

    func referencedParts(in code: String) -> Set<String> {
        var clean = code
        for pattern in ["(?s)/\\*.*?\\*/", "(?m)//.*$"] {
            clean = clean.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let pattern = "(?:use|include)\\s*<\\s*(?:\\./)?parts/([^>]+)\\.scad\\s*>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(clean.startIndex..., in: clean)
        return Set(regex.matches(in: clean, range: range).compactMap { match in
            Range(match.range(at: 1), in: clean).map { String(clean[$0]) }
        })
    }

    func wouldPolluteSourcePart(_ code: String, existingCode: String? = nil) -> Bool {
        let existing = existingCode ?? project.scadCode
        guard !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return referencedParts(in: existing).isEmpty && !referencedParts(in: code).isEmpty
    }

    /// Keeps a source part unchanged when Grok returns a combined model as plain OpenSCAD.
    func redirectCombinedCode(_ code: String, replyText: String) -> String {
        let actions = AIcadActionParser.parse(from: replyText)
        var target = "Assembly"
        if let existing = existingTabForCreation(named: target),
           existing.id == activeTabID || (referencedParts(in: existing.scadCode).isEmpty && !existing.scadCode.isEmpty) {
            var n = 2
            while existingTabForCreation(named: "Assembly \(n)") != nil { n += 1 }
            target = "Assembly \(n)"
        }
        if actions.contains(where: { $0.action == "create_tab" && ($0.name?.caseInsensitiveCompare(target) == .orderedSame) }) {
            var n = 2
            while existingTabForCreation(named: "Assembly \(n)") != nil ||
                    actions.contains(where: { $0.name?.caseInsensitiveCompare("Assembly \(n)") == .orderedSame }) { n += 1 }
            target = "Assembly \(n)"
        }
        let object: [String: Any] = ["action": "create_tab", "name": target, "scad": code, "select": true]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let action = tick + "aicad-action\n" + String(decoding: data, as: UTF8.self) + "\n" + tick
        var originalActions: [String] = []
        for block in GrokService.fencedBlocks(in: replyText) where block.language.lowercased() == "aicad-action" {
            originalActions.append(tick + "aicad-action\n" + block.body + "\n" + tick)
        }
        let intro = "I kept the \(activeTabName) tab unchanged and put the combined model in the \(target) tab."
        return ([intro] + originalActions + [action]).joined(separator: "\n\n")
    }
}

