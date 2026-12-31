import Foundation
import AppKit

extension CADStore {
    static let maxAgentSteps = 6

    /// Alias matching IPC / external callers checking if AI is active.
    var askingGrok: Bool { isSending }

    /// True if a running AI turn has been cancelled or superseded by a newer run token.
    func isRunStale(_ token: UUID) -> Bool {
        cancelRequested || Task.isCancelled || aiRunToken != token
    }

    /// Cancels any active AI run immediately so stale completions can never mutate state.
    func stopAI(appendNote: Bool = true) {
        let wasSending = isSending || activeAITask != nil || grokTask != nil
        aiRunToken = UUID()
        cancelRequested = true
        activeAITask?.cancel()
        activeAITask = nil
        grokTask?.cancel()
        grokTask = nil
        OpenSCADProcessRegistry.shared.cancelAll()

        isSending = false
        sendingTabID = nil
        pendingReasoning = ""
        pendingReply = ""
        streamFlushScheduled = false
        liveReasoning = ""
        liveReply = ""
        activeStage = ""
        endActivity()
        statusText = "AI stopped"

        if appendNote && wasSending {
            appendMessage(ChatMessage(role: .assistant, text: "AI stopped."), to: activeTabID)
        }
    }

    /// Starts a tracked AI task, silently interrupting any previous in-flight run first.
    func startAITask(_ operation: @escaping @MainActor () async -> Void) {
        if isSending || activeAITask != nil || grokTask != nil {
            stopAI(appendNote: false)
        }
        cancelRequested = false
        activeAITask = Task { @MainActor [weak self] in
            guard self != nil else { return }
            await operation()
        }
    }

    // MARK: - Geometry Inspection Actions (off @MainActor)

    /// Executes measure_part strictly off @MainActor using the 256-slab CTSectionSlicer.
    func runMeasurePartAction(_ action: AIcadAction) async -> PartGeometryMeasurement? {
        let requestedTab = action.tab?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetMesh: STLMesh?
        let resolvedTabName: String
        if let name = requestedTab, !name.isEmpty, let tab = findTab(name) {
            targetMesh = await meshForTab(tab.id)
            resolvedTabName = tab.name
        } else {
            targetMesh = mesh
            resolvedTabName = activeTabName
        }
        guard let targetMesh else { return nil }
        let axis = action.axis
        let stations = action.stations
        return await Task.detached(priority: .userInitiated) {
            GeometryInspector.measurePart(
                mesh: targetMesh,
                axisName: axis,
                stations: stations,
                tabName: resolvedTabName
            )
        }.value
    }

    /// Executes run_geometry_script strictly off @MainActor with read-only sandbox & 8s timeout.
    func runGeometryScriptAction(_ action: AIcadAction) async -> GeometryScriptResult {
        guard let code = action.code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return GeometryScriptResult(ok: false, stdout: "", stderr: "Missing Python code in run_geometry_script action.", timedOut: false, rejectedReason: nil, durationMs: 0)
        }
        let targetMesh: STLMesh?
        if let name = action.tab?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty, let tab = findTab(name) {
            targetMesh = await meshForTab(tab.id)
        } else {
            targetMesh = mesh
        }
        let assetsDir = assetsDirectory
        return await Task.detached(priority: .userInitiated) {
            var tempSTLURL: URL? = nil
            if let targetMesh {
                tempSTLURL = GeometryScriptRunner.writeTemporaryBinarySTL(mesh: targetMesh)
            }
            defer {
                if let tempSTLURL { try? FileManager.default.removeItem(at: tempSTLURL) }
            }
            return GeometryScriptRunner.run(
                code: code,
                activeSTLPath: tempSTLURL?.path,
                assetsDirectory: assetsDir
            )
        }.value
    }

    // MARK: - Coordinate with Grok Bot (Team Webhook Bridge)

    /// Sends the current project context + prompt to Grok Bot via signed HMAC-SHA256 webhook,
    /// working alongside AIcad's internal AI without replacing it.
    func coordinateWithGrokBot(customPrompt: String? = nil) {
        let rawDraft = customPrompt ?? draft
        let trimmed = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let promptText = trimmed.isEmpty ? "Coordinate on the active tab and current model" : trimmed
        if customPrompt == nil && !trimmed.isEmpty {
            draft = ""
        }

        let originTabID = activeTabID
        appendMessage(ChatMessage(role: .user, text: "Sent to Grok Bot: \(promptText)"), to: originTabID)
        isCoordinatingWithGrokBot = true
        statusText = "Sending to Grok Bot…"

        let projectPath = project.fileURL?.path
        let projectName = project.name
        let activeTab = activeTabName
        let tabNames = tabs.map(\.name)
        let scadCode = project.scadCode
        let pinsPayload: [[String: Any]] = pins.map { p in
            var obj: [String: Any] = [
                "label": p.label,
                "color": p.color,
                "x": p.x,
                "y": p.y,
                "z": p.z
            ]
            if let partName = p.partName { obj["partName"] = partName }
            return obj
        }
        let recentMessages: [[String: Any]] = messages.suffix(12).map { m in
            [
                "role": m.role.rawValue,
                "text": String(m.text.prefix(1200))
            ]
        }

        Task.detached(priority: .userInitiated) {
            do {
                let status = try await GrokBotBridge.sendUsingDefaultCredentials(
                    projectPath: projectPath,
                    projectName: projectName,
                    activeTab: activeTab,
                    tabNames: tabNames,
                    prompt: promptText,
                    scadCode: scadCode,
                    pins: pinsPayload,
                    recentMessages: recentMessages
                )
                await MainActor.run {
                    self.isCoordinatingWithGrokBot = false
                    self.statusText = "Sent to Grok Bot ✓"
                    self.appendMessage(
                        ChatMessage(role: .assistant, text: "Sent to Grok Bot ✓ (HTTP \(status)). Grok Bot can inspect this project and post updates right back into this chat."),
                        to: originTabID
                    )
                }
            } catch {
                await MainActor.run {
                    self.isCoordinatingWithGrokBot = false
                    self.statusText = "Grok Bot webhook failed"
                    self.appendMessage(
                        ChatMessage(role: .assistant, text: "Could not reach Grok Bot: \(error.localizedDescription)", isError: true),
                        to: originTabID
                    )
                }
            }
        }
    }

    /// Appends an assistant message posted externally via IPC (e.g. POST /chat/assistant from Grok Bot).
    func appendExternalAssistantMessage(text: String, sender: String? = nil, tabName: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetTabID: UUID
        if let tabName, !tabName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let tab = findTab(tabName) {
            targetTabID = tab.id
        } else {
            targetTabID = activeTabID
        }
        let senderLabel = sender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let formatted = senderLabel.isEmpty ? trimmed : "**\(senderLabel):**\n\(trimmed)"
        appendMessage(ChatMessage(role: .assistant, text: formatted), to: targetTabID)
        statusText = senderLabel.isEmpty ? "Message received" : "\(senderLabel) replied"
    }

    // MARK: - Multi-Step Measure -> Build -> Verify Agent Loop

    func performMultiStepAgentRequest() async {
        let runToken = UUID()
        aiRunToken = runToken

        let originTabID = activeTabID
        let originTabName = activeTabName
        if let lastUser = messages.last(where: { $0.role == .user }) {
            lastUserRequest = lastUser.text
        }
        isSending = true
        sendingTabID = originTabID
        cancelRequested = false
        chatError = nil
        beginStage("Step 1/\(Self.maxAgentSteps) · Asking AI (\(settings.model))…")

        defer {
            if aiRunToken == runToken {
                isSending = false
                sendingTabID = nil
                grokTask = nil
                activeAITask = nil
                liveReasoning = ""
                liveReply = ""
                endActivity()
            }
        }

        let key = settings.effectiveAPIKey
        let model = settings.model
        let endpoint = settings.endpoint
        var agentHistory = messages
        var pendingReviewImage: Data? = nil
        var pendingReviewPrompt: String? = nil
        var appliedCodeInTurn = false
        var hasVerifiedRenderInTurn = false

        do {
            for step in 1...Self.maxAgentSteps {
                if isRunStale(runToken) { return }

                liveReasoning = ""
                liveReply = ""
                beginStage(step == 1
                    ? "Step 1/\(Self.maxAgentSteps) · Asking AI (\(model))…"
                    : "Step \(step)/\(Self.maxAgentSteps) · Reasoning & refining (\(model))…")

                let currentSCAD = project.scadCode
                let contextSnapshot = grokContextText()
                let contactSheetSnapshot = contactSheetPNG
                let stepHistory = agentHistory
                let stepReviewImg = pendingReviewImage
                let stepReviewPrompt = pendingReviewPrompt
                pendingReviewImage = nil
                pendingReviewPrompt = nil

                let task = Task.detached(priority: .userInitiated) {
                    try await GrokService.complete(
                        apiKey: key,
                        model: model,
                        endpoint: endpoint,
                        history: stepHistory,
                        currentSCAD: currentSCAD,
                        onReasoningDelta: { delta in
                            Task { @MainActor in
                                guard let store = CADStore.shared, store.aiRunToken == runToken else { return }
                                store.appendReasoning(delta)
                            }
                        },
                        onContentDelta: { delta in
                            Task { @MainActor in
                                guard let store = CADStore.shared, store.aiRunToken == runToken else { return }
                                store.appendReply(delta)
                            }
                        },
                        reviewImagePNG: stepReviewImg,
                        reviewPrompt: stepReviewPrompt,
                        contextText: contextSnapshot,
                        contextImagePNG: contactSheetSnapshot
                    )
                }
                grokTask = task
                let reply = try await task.value
                if isRunStale(runToken) { return }

                lastAIReplyText = reply.text
                let allActions = AIcadActionParser.parse(from: reply.text)

                // 1. Handle spline finder (single-turn local pin placement when user asked to locate/mark spline)
                let splineActionNames: Set<String> = ["find_spline", "ct_scan", "scan_spline", "analyze_spline", "detect_spline"]
                let hasInspectionTools = allActions.contains { $0.isInspectionToolAction }

                if let splineAction = allActions.first(where: { splineActionNames.contains($0.action) }),
                   !hasInspectionTools, reply.scadCode == nil, !isRunStale(runToken) {
                    let text = assistantMessage(for: reply.text, appliedCode: false)
                    if !text.isEmpty {
                        appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                    }
                    await handleFindSplineAction(splineAction, originTabID: originTabID)
                    return
                }
                if !isRunStale(runToken),
                   step == 1,
                   allActions.isEmpty,
                   reply.scadCode == nil,
                   mesh != nil,
                   Self.shouldAutoRunSplineScan(userPrompt: lastUserRequestForCurrentTab, assistantReply: reply.text) {
                    let text = assistantMessage(for: reply.text, appliedCode: false)
                    if !text.isEmpty {
                        appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                    }
                    await handleFindSplineAction(AIcadAction(action: "find_spline"), originTabID: originTabID)
                    return
                }

                // 2. Handle 2D drawing / wire-EDM DXF actions
                let has2DAction = allActions.contains { $0.action == "create_2d_drawing" || $0.action == "export_edm_dxf" }
                if has2DAction && !allActions.contains(where: { Self.isTabCreationAction($0) }) && !hasInspectionTools {
                    let text = assistantMessage(for: reply.text, appliedCode: false)
                    if !text.isEmpty {
                        appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                    }
                    for act in allActions where !isRunStale(runToken) {
                        if act.action == "create_2d_drawing" {
                            await handleCreate2DDrawingAction(act, originTabID: originTabID)
                        } else if act.action == "export_edm_dxf" {
                            await handleExportEDMDXFAction(act, originTabID: originTabID)
                        }
                    }
                    if !isRunStale(runToken) { SoundNotifier.ring() }
                    return
                }

                // 3. Multi-step inspection tool execution (measure_part, run_geometry_script, camera_inspect, optional find_spline)
                if hasInspectionTools && step < Self.maxAgentSteps {
                    if let code = reply.scadCode {
                        beginStage("Step \(step)/\(Self.maxAgentSteps) · Writing & rendering…")
                        await applyAICode(code, summary: "AI updated the model", to: originTabID)
                        appliedCodeInTurn = true
                        if isRunStale(runToken) { return }
                    }

                    var toolReports: [String] = []
                    for act in allActions {
                        if isRunStale(runToken) { return }
                        switch act.action {
                        case "measure_part":
                            beginStage("Step \(step)/\(Self.maxAgentSteps) · Measuring geometry…")
                            if let m = await runMeasurePartAction(act) {
                                toolReports.append(m.aiContextText)
                            } else {
                                toolReports.append("measure_part: no rendered 3D mesh available on the requested tab.")
                            }
                        case "run_geometry_script", "geometry_script", "python_inspect":
                            beginStage("Step \(step)/\(Self.maxAgentSteps) · Running geometry script…")
                            let res = await runGeometryScriptAction(act)
                            toolReports.append(res.aiContextText)
                        case "assembly_fit_test":
                            beginStage("Step \(step)/\(Self.maxAgentSteps) · Running Assembly Fit-Test…")
                            if let report = await runAssemblyFitTest(tabName: act.tab, appendChatSummary: false, showSheet: false) {
                                toolReports.append(report.aiContextText())
                            } else {
                                toolReports.append("assembly_fit_test: active tab needs at least 2 distinct rendered assembly parts.")
                            }
                        case "reconstruct_feature":
                            beginStage("Step \(step)/\(Self.maxAgentSteps) · Reconstructing parametric feature…")
                            let ft = ReconstructFeatureType.parse(act.featureType)
                            if let rec = await reconstructFeature(
                                featureType: ft,
                                tabName: act.tab,
                                axisOverride: act.axis,
                                axialStartMm: act.axialStart,
                                axialEndMm: act.axialEnd,
                                sourceImportPath: act.outputPath,
                                overrideStandardID: act.standard,
                                useOEMDimensions: act.useOEM ?? true,
                                applyToTab: act.apply ?? false
                            ) {
                                toolReports.append(rec.aiContextText() + "\n\nGenerated SCAD:\n```openscad\n" + rec.generatedSCAD + "\n```")
                            } else {
                                toolReports.append("reconstruct_feature: no rendered 3D mesh available on the requested tab.")
                            }
                        case "camera_inspect":
                            beginStage("Step \(step)/\(Self.maxAgentSteps) · Inspecting views…")
                            var body: [String: Any] = [:]
                            if let v = act.views { body["views"] = v }
                            if let v = act.view { body["view"] = v }
                            if let y = act.yawDeg { body["yawDeg"] = y }
                            if let p = act.pitchDeg { body["pitchDeg"] = p }
                            if let z = act.zoom { body["zoom"] = z }
                            let views = ViewportSnapshot.parseViews(body)
                            if let inspected = cameraInspect(views: views, postToChat: false, saveCopy: true) {
                                pendingReviewImage = inspected.png
                                pendingReviewPrompt = "Here is the multi-angle camera_inspect render you requested (\(inspected.views.joined(separator: ", "))). Inspect alignment, bore/shaft orientation, through-hole daylight, and clearance. Fix any issues with updated OpenSCAD code, or give your final concise reply if everything looks accurate."
                                hasVerifiedRenderInTurn = true
                                toolReports.append("camera_inspect captured \(inspected.views.count) views (\(inspected.views.joined(separator: ", "))) and attached the composite image.")
                            } else {
                                toolReports.append("camera_inspect: viewport snapshot unavailable.")
                            }
                        default:
                            if splineActionNames.contains(act.action) {
                                beginStage("Step \(step)/\(Self.maxAgentSteps) · Scanning spline…")
                                if let s = await analyzeSpline(tabName: act.tab) {
                                    toolReports.append(s.aiContextText)
                                } else {
                                    toolReports.append("find_spline: no mesh available to scan.")
                                }
                            }
                        }
                    }

                    if isRunStale(runToken) { return }
                    if let err = compileError, !err.isEmpty {
                        toolReports.append("OpenSCAD compiler error after applying your code:\n\(err)\nFix the OpenSCAD code.")
                    }
                    agentHistory.append(ChatMessage(role: .assistant, text: reply.text))
                    agentHistory.append(ChatMessage(
                        role: .user,
                        text: "Tool results from Step \(step)/\(Self.maxAgentSteps):\n\n" + toolReports.joined(separator: "\n\n")
                    ))
                    continue
                }

                // 4. Protect source part from combined-code pollution
                if !isRunStale(runToken), let code = reply.scadCode,
                   wouldPolluteSourcePart(code),
                   !lastUserRequestForCurrentTab.contains("Subtract the ") {
                    let redirected = redirectCombinedCode(code, replyText: reply.text)
                    await executeTabActions(in: redirected, originTabID: originTabID, isCancelled: { self.isRunStale(runToken) })
                    if !isRunStale(runToken) { SoundNotifier.ring() }
                    return
                }

                // 5. Tab creation actions
                if allActions.contains(where: { Self.isTabCreationAction($0) }) {
                    if isRunStale(runToken) { return }
                    var appliedCode = false
                    if let code = reply.scadCode {
                        beginStage("Step \(step)/\(Self.maxAgentSteps) · Writing & rendering…")
                        await applyAICode(code, summary: "AI updated the model", to: originTabID)
                        appliedCode = true
                        appliedCodeInTurn = true
                    }
                    await executeTabActions(in: reply.text, appliedCode: appliedCode, originTabID: originTabID, isCancelled: { self.isRunStale(runToken) })
                    if !isRunStale(runToken), let cam = allActions.first(where: { $0.action == "camera_inspect" }) {
                        handleCameraInspect(cam)
                    }
                    if !isRunStale(runToken), let vh = allActions.first(where: { $0.action == "verify_holes" }) {
                        await handleVerifyHolesAction(vh)
                    }
                    for act in allActions where !isRunStale(runToken) {
                        if act.action == "create_2d_drawing" {
                            await handleCreate2DDrawingAction(act, originTabID: originTabID)
                        } else if act.action == "export_edm_dxf" {
                            await handleExportEDMDXFAction(act, originTabID: originTabID)
                        }
                    }
                    if !isRunStale(runToken) {
                        await runAutoFitTestLoop(maxPasses: 2)
                    }
                    if !isRunStale(runToken) { SoundNotifier.ring() }
                    return
                }

                // 6. Standard OpenSCAD code edit (with automatic compile-fix & multi-angle visual verification)
                let wantsPlacedPin = allActions.contains { $0.action == "place_pin" }
                let wantsPin = allActions.contains { $0.action == "request_pin" } && !wantsPlacedPin
                let wantsOverlay = allActions.contains { $0.action == "overlay_tab" }

                if let code = reply.scadCode, !wantsPin {
                    beginStage("Step \(step)/\(Self.maxAgentSteps) · Writing & rendering…")
                    await applyAICode(code, summary: "AI updated the model", to: originTabID)
                    appliedCodeInTurn = true
                    if isRunStale(runToken) { return }

                    // Auto-fix compile errors within the multi-step loop
                    if let err = compileError, !err.isEmpty, step < Self.maxAgentSteps {
                        agentHistory.append(ChatMessage(role: .assistant, text: reply.text))
                        agentHistory.append(ChatMessage(
                            role: .user,
                            text: "OpenSCAD failed to compile your Step \(step) code:\n\(err)\nFix the error and return the full corrected OpenSCAD model."
                        ))
                        continue
                    }

                    // Automatic multi-angle visual verification before presenting to the user
                    if settings.autoVisualReview, compileError == nil, mesh != nil,
                       !hasVerifiedRenderInTurn, !wantsPlacedPin, step < Self.maxAgentSteps {
                        beginStage("Step \(step)/\(Self.maxAgentSteps) · Inspecting 4 views…")
                        let views = ViewportSnapshot.parseViews(["views": ["front", "side", "top", "isometric"]])
                        if let inspected = cameraInspect(views: views, postToChat: false, saveCopy: true) {
                            hasVerifiedRenderInTurn = true
                            pendingReviewImage = inspected.png
                            pendingReviewPrompt = "Verify this 4-view render (Front, Side, Top, Isometric) against the user's request (\(lastUserRequest)). Check bore-to-shaft coaxial alignment, orientation, through-hole daylight, and solid interference. If everything looks accurate, reply concisely confirming what was built (with NO openscad code block). If you spot any flaw or misalignment, return the full corrected OpenSCAD model."
                            agentHistory.append(ChatMessage(role: .assistant, text: reply.text))
                            continue
                        }
                    }

                    let message = ChatMessage(role: .assistant, text: assistantMessage(for: reply.text, appliedCode: true), appliedCode: true)
                    appendMessage(message, to: originTabID)
                    statusText = activeTabID == originTabID ? "AI updated the model" : "AI updated \(originTabName)"
                    if wantsPlacedPin {
                        if !isRunStale(runToken) {
                            if wantsOverlay { await handleOverlayActions(in: reply.text) }
                            if let i = messages.firstIndex(where: { $0.id == message.id }) {
                                messages[i].text = assistantMessage(for: reply.text, appliedCode: true)
                            }
                            handleActions(in: reply.text, appliedCode: true)
                        }
                        return
                    }
                    if !isRunStale(runToken) {
                        awaitingConfirmation = true
                        SoundNotifier.ring()
                    }
                    if wantsOverlay, !isRunStale(runToken) {
                        await handleOverlayActions(in: reply.text)
                    }
                    return
                }

                // 7. Final assistant text reply (either direct answer or post-verification confirmation)
                let finalMsg = ChatMessage(
                    role: .assistant,
                    text: assistantMessage(for: reply.text, appliedCode: appliedCodeInTurn),
                    appliedCode: appliedCodeInTurn
                )
                appendMessage(finalMsg, to: originTabID)
                statusText = appliedCodeInTurn
                    ? (activeTabID == originTabID ? "AI updated the model" : "AI updated \(originTabName)")
                    : (activeTabID == originTabID ? "AI replied" : "AI replied on \(originTabName)")
                if wantsPlacedPin && wantsOverlay {
                    await handleOverlayActions(in: reply.text)
                }
                handleActions(in: reply.text, appliedCode: appliedCodeInTurn)
                if let fitAction = allActions.first(where: { $0.action == "run_fit_test" }), !isRunStale(runToken) {
                    await runFitTest(
                        assemblyTabName: fitAction.assembly,
                        plateTabName: fitAction.plate,
                        partATabName: fitAction.partA,
                        partBTabName: fitAction.partB,
                        process: fitAction.process,
                        appendChatSummary: true
                    )
                }
                if let cam = allActions.first(where: { $0.action == "camera_inspect" }), !isRunStale(runToken) {
                    handleCameraInspect(cam)
                }
                if let vh = allActions.first(where: { $0.action == "verify_holes" }), !isRunStale(runToken) {
                    await handleVerifyHolesAction(vh)
                }
                if wantsPlacedPin && wantsOverlay {
                    moveOverlayMode = false
                }
                if appliedCodeInTurn && !isRunStale(runToken) {
                    awaitingConfirmation = true
                    SoundNotifier.ring()
                }
                return
            }

            // Reached maxAgentSteps after tool calls
            if !isRunStale(runToken) && appliedCodeInTurn {
                awaitingConfirmation = true
                SoundNotifier.ring()
            }
        } catch {
            if isRunStale(runToken) || error is CancellationError || (error as? URLError)?.code == .cancelled {
                chatError = nil
                return
            }
            let message = error.localizedDescription
            if activeTabID == originTabID { chatError = message }
            appendMessage(ChatMessage(role: .assistant, text: message, isError: true), to: originTabID)
            statusText = "AI request failed"
        }
    }
}
