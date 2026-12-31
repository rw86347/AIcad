import Foundation
import simd

extension CADStore {
    /// Manual "Fit-Test" button in the UI.
    /// Automatically runs single-tab Multi-Part Assembly Fit-Test when the active tab has 2+ rendered parts,
    /// or falls back to the 3-tab Adapter Plate GD&T Fit-Test Suite.
    func runFitTestFromUI() {
        guard !isBusy, !isRunningFitTest else { return }
        Task {
            if (mesh?.assemblyPartCount ?? 0) >= 2 {
                if let report = await runAssemblyFitTest(appendChatSummary: true, showSheet: true) {
                    statusText = report.summaryLine
                    return
                }
            }
            if let report = await runFitTest(appendChatSummary: true) {
                statusText = report.summaryLine
                showFitTestDetailSheet = true
            } else if mesh != nil {
                showFitTestDetailSheet = true
            } else {
                chatError = "Open a multi-part assembly tab or a 3-tab adapter plate project to run Fit-Test."
            }
        }
    }

    /// Sends the failing Fit-Test report directly to AI to fix.
    func askAIToFixFitTest(_ report: FitTestReport) {
        guard !isSending else { return }
        let prompt = """
        The CAD Fit-Test Suite found \(report.failCount) failure(s):

        \(report.contextText())

        Please fix every failing assertion on the Adapter Plate and/or Assembly tabs while keeping the source part tabs untouched.
        """
        messages.append(ChatMessage(role: .user, text: prompt))
        Task { await askGrok() }
    }

    /// Runs the GD&T Datum A -> B -> C Fit-Test Suite on the project's Assembly + Plate + 2 Parts.
    @discardableResult
    func runFitTest(
        assemblyTabName: String? = nil,
        plateTabName: String? = nil,
        partATabName: String? = nil,
        partBTabName: String? = nil,
        process: String? = nil,
        appendChatSummary: Bool = false
    ) async -> FitTestReport? {
        flushActiveTab()
        guard let resolved = await resolveFitTestInputs(
            assemblyTabName: assemblyTabName,
            plateTabName: plateTabName,
            partATabName: partATabName,
            partBTabName: partBTabName
        ) else {
            return nil
        }

        isRunningFitTest = true
        beginStage("Running CAD Fit-Test Suite…")
        defer {
            isRunningFitTest = false
            endActivity()
        }

        let requested = ManufacturingProcess.parse(process) ?? .auto
        let context = manufacturingContextText(explicit: process)
        let report = await Task.detached(priority: .userInitiated) {
            CADFitTestRunner.run(plate: resolved.plate, partA: resolved.partA, partB: resolved.partB, process: requested, manufacturingContext: context)
        }.value

        lastFitTestReport = report
        statusText = report.summaryLine

        if appendChatSummary {
            let badge = report.overallPass ? "PASS" : "FAIL"
            var lines: [String] = []
            lines.append("**Fit-Test \(badge)** (\(report.passCount)/\(report.assertions.count) passed, \(report.failCount) failed)")
            lines.append("Datum A (Flush Faces): \(report.datumAPass ? "PASS" : "FAIL") · Datum B (Centering): \(report.datumBPass ? "PASS" : "FAIL") · Datum C (Bolts/Edge/Web): \(report.datumCPass ? "PASS" : "FAIL")")
            if let c = report.clocking {
                lines.append(String(format: "Clocking: current min hole spacing %.2f mm (optimal %.2f mm at %.0f°)", c.currentMinCenterDistMm, c.optimalMinCenterDistMm, c.optimalAngleDeg))
            }
            for a in report.assertions where a.status != .pass {
                lines.append("- **[\(a.status.rawValue.uppercased())]** \(a.datum) · \(a.title): \(a.measured) — \(a.detail)")
                if let rem = a.remediation { lines.append("  Fix: \(rem)") }
            }
            messages.append(ChatMessage(role: .assistant, text: lines.joined(separator: "\n")))
        }
        return report
    }

    /// Automatically runs Fit-Test after an AI turn creates/updates an Assembly or Adapter Plate,
    /// and gives the AI up to maxPasses self-fix rounds if any assertion fails.
    func runAutoFitTestLoop(maxPasses: Int = 2) async {
        guard !cancelRequested else { return }
        guard findAssemblyTab(named: nil) != nil else { return }

        for pass in 0...maxPasses {
            guard !cancelRequested else { return }
            guard let report = await runFitTest(appendChatSummary: false) else { return }
            if report.overallPass {
                messages.append(ChatMessage(
                    role: .assistant,
                    text: "Fit-Test PASS (\(report.passCount)/\(report.assertions.count)): Datum A flush faces, Datum B coaxial centering (< 0.05 mm), and Datum C virtual bolt drops, head/nut clearance, edge distance, and steel web ligaments all verified."
                ))
                statusText = report.summaryLine
                return
            }

            if pass >= maxPasses {
                _ = await runFitTest(appendChatSummary: true)
                return
            }

            let apiKey = settings.effectiveAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !apiKey.isEmpty else { return }

            let fixPrompt = """
            The automated CAD Fit-Test Suite ran on your Adapter Plate and Assembly and found \(report.failCount) failure(s):

            \(report.contextText())

            Fix EVERY failing assertion right now (Datum A flush flange faces first, Datum B coaxial centering < 0.05 mm BEFORE bolt patterns, then Datum C exact bolt coordinates, tapped/clearance holes, clocking, edge distance, and solid steel web).
            Keep the source part tabs untouched. Emit create_tab actions to update the Adapter Plate and/or Assembly tabs so EVERY assertion passes.
            """

            messages.append(ChatMessage(role: .user, text: "Auto Fit-Test (pass \(pass + 1)/\(maxPasses)): \(report.failCount) failure(s) detected — asking AI to fix."))
            isSending = true
            liveReasoning = ""
            liveReply = ""
            beginStage("AI fixing \(report.failCount) Fit-Test failure(s)…")

            do {
                let model = settings.model
                let endpoint = settings.endpoint
                var history = messages
                history.append(ChatMessage(role: .user, text: fixPrompt))
                let currentCode = project.scadCode
                let context = grokContextText()
                let reply = try await Task.detached(priority: .userInitiated) {
                    try await GrokService.complete(
                    apiKey: apiKey,
                    model: model,
                    endpoint: endpoint,
                    history: history,
                    currentSCAD: currentCode,
                    onReasoningDelta: { delta in
                        Task { @MainActor in CADStore.shared?.appendReasoning(delta) }
                    },
                    onContentDelta: { delta in
                        Task { @MainActor in CADStore.shared?.appendReply(delta) }
                    },
                    contextText: context
                    )
                }.value
                isSending = false
                liveReasoning = ""
                liveReply = ""

                let actions = AIcadActionParser.parse(from: reply.text)
                if actions.contains(where: { $0.action == "create_tab" }) {
                    await executeTabActions(in: reply.text, appliedCode: false, isCancelled: { self.cancelRequested })
                } else if let code = reply.scadCode {
                    prepareHistoryChange()
                    project.scadCode = code.hasSuffix("\n") ? code : code + "\n"
                    project.isDirty = true
                    messages.append(ChatMessage(role: .assistant, text: assistantMessage(for: reply.text, appliedCode: true), appliedCode: true))
                    pushHistory("AI fit-test refinement")
                    await renderCurrent()
                } else {
                    messages.append(ChatMessage(role: .assistant, text: assistantMessage(for: reply.text)))
                    return
                }
            } catch {
                isSending = false
                liveReasoning = ""
                liveReply = ""
                statusText = "Fit-Test auto-fix failed"
                return
            }
        }
    }

    /// Text used to infer the manufacturing process when it is "auto".
    func manufacturingContextText(explicit: String?) -> String {
        var parts: [String] = []
        if let explicit { parts.append(explicit) }
        parts.append(contentsOf: tabs.map { $0.name + "\n" + $0.scadCode })
        parts.append(contentsOf: messages.filter { $0.role == .user }.suffix(12).map { $0.text })
        return parts.joined(separator: "\n")
    }

    /// Handles a camera_inspect action from the AI.
    func handleCameraInspect(_ action: AIcadAction) {
        var body: [String: Any] = [:]
        if let v = action.views { body["views"] = v }
        if let v = action.view { body["view"] = v }
        if let y = action.yawDeg { body["yawDeg"] = y }
        if let p = action.pitchDeg { body["pitchDeg"] = p }
        if let z = action.zoom { body["zoom"] = z }
        cameraInspect(views: ViewportSnapshot.parseViews(body))
    }

    // MARK: - Resolution Helpers

    private func findAssemblyTab(named name: String?) -> ProjectTab? {
        let modelTabs = tabs.filter { $0.drawing2D == nil && !$0.name.lowercased().contains("2d drawing") }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let t = modelTabs.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame || $0.slug.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return t
            }
        }
        if let active = modelTabs.first(where: { $0.id == activeTabID }),
           AssemblySCADParser.extractUseSlugs(active.scadCode).count >= 2 {
            return active
        }
        if let asm = modelTabs.first(where: { $0.name.lowercased().contains("assembly") && AssemblySCADParser.extractUseSlugs($0.scadCode).count >= 2 }) {
            return asm
        }
        return modelTabs.first(where: { AssemblySCADParser.extractUseSlugs($0.scadCode).count >= 2 })
    }

    private func ensureMesh(for tab: ProjectTab) async -> STLMesh? {
        if tab.id == activeTabID, let m = mesh { return m }
        if let m = tabRuntime[tab.id]?.mesh { return m }
        guard !tab.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            writePartModules()
            let binary = settings.resolvedOpenSCADPath
            let res = try await OpenSCADEngine.compile(scad: tab.scadCode, binary: binary, assetsDirectory: assetsDirectory)
            var rt = tabRuntime[tab.id] ?? TabRuntimeState()
            rt.mesh = res.mesh
            rt.stats = RenderStats(
                sizeX: Double(res.mesh.bounds.sizeX),
                sizeY: Double(res.mesh.bounds.sizeY),
                sizeZ: Double(res.mesh.bounds.sizeZ),
                triangleCount: res.mesh.triangleCount,
                duration: res.duration,
                format: res.mesh.format.rawValue,
                minX: Double(res.mesh.bounds.minX), minY: Double(res.mesh.bounds.minY), minZ: Double(res.mesh.bounds.minZ),
                maxX: Double(res.mesh.bounds.maxX), maxY: Double(res.mesh.bounds.maxY), maxZ: Double(res.mesh.bounds.maxZ)
            )
            tabRuntime[tab.id] = rt
            return res.mesh
        } catch {
            return nil
        }
    }

    func resolveFitTestInputs(
        assemblyTabName: String?,
        plateTabName: String?,
        partATabName: String?,
        partBTabName: String?
    ) async -> (plate: FitTestPartInput, partA: FitTestPartInput, partB: FitTestPartInput)? {
        guard let asmTab = findAssemblyTab(named: assemblyTabName) else { return nil }
        let parsed = AssemblySCADParser.parse(scadCode: asmTab.scadCode)
        var bySlug: [String: ParsedAssemblyPart] = [:]
        var orderedSlugs: [String] = []
        for p in parsed where bySlug[p.slug] == nil {
            bySlug[p.slug] = p
            orderedSlugs.append(p.slug)
        }
        guard orderedSlugs.count >= 3 else { return nil }

        let partTabs = tabs.filter { $0.drawing2D == nil && !$0.name.lowercased().contains("2d drawing") }
        func tabForSlug(_ slug: String) -> ProjectTab? {
            partTabs.first(where: { $0.slug.caseInsensitiveCompare(slug) == .orderedSame })
        }
        func tabForName(_ name: String?) -> ProjectTab? {
            guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
            return partTabs.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.slug.caseInsensitiveCompare(name) == .orderedSame })
        }

        let resolvedTabs = orderedSlugs.compactMap { slug -> (tab: ProjectTab, transform: simd_double4x4)? in
            guard let t = tabForSlug(slug), let p = bySlug[slug] else { return nil }
            return (t, p.transform)
        }
        guard resolvedTabs.count >= 3 else { return nil }

        let plateEntry: (tab: ProjectTab, transform: simd_double4x4)
        if let explicitPlate = tabForName(plateTabName),
           let match = resolvedTabs.first(where: { $0.tab.id == explicitPlate.id }) {
            plateEntry = match
        } else if let byName = resolvedTabs.first(where: {
            let l = $0.tab.name.lowercased()
            return l.contains("plate") || l.contains("adapter") || l.contains("adaptor") || l.contains("flange")
        }) {
            plateEntry = byName
        } else if let nonImported = resolvedTabs.first(where: { $0.tab.importedAsset == nil }) {
            plateEntry = nonImported
        } else {
            plateEntry = resolvedTabs[1]
        }

        let others = resolvedTabs.filter { $0.tab.id != plateEntry.tab.id }
        guard others.count >= 2 else { return nil }

        let entryA: (tab: ProjectTab, transform: simd_double4x4)
        let entryB: (tab: ProjectTab, transform: simd_double4x4)
        if let explicitA = tabForName(partATabName), let mA = others.first(where: { $0.tab.id == explicitA.id }) {
            entryA = mA
            if let explicitB = tabForName(partBTabName), let mB = others.first(where: { $0.tab.id == explicitB.id && $0.tab.id != mA.tab.id }) {
                entryB = mB
            } else {
                entryB = others.first(where: { $0.tab.id != mA.tab.id })!
            }
        } else {
            entryA = others[0]
            entryB = others[1]
        }

        guard let plateMesh = await ensureMesh(for: plateEntry.tab),
              let meshA = await ensureMesh(for: entryA.tab),
              let meshB = await ensureMesh(for: entryB.tab) else {
            return nil
        }

        let plateInput = FitTestPartInput(
            name: plateEntry.tab.name,
            mesh: plateMesh,
            transform: plateEntry.transform,
            localFeatures: features(forTab: plateEntry.tab.id, mesh: plateMesh)
        )
        let aInput = FitTestPartInput(
            name: entryA.tab.name,
            mesh: meshA,
            transform: entryA.transform,
            localFeatures: features(forTab: entryA.tab.id, mesh: meshA)
        )
        let bInput = FitTestPartInput(
            name: entryB.tab.name,
            mesh: meshB,
            transform: entryB.transform,
            localFeatures: features(forTab: entryB.tab.id, mesh: meshB)
        )
        return (plateInput, aInput, bInput)
    }
}

