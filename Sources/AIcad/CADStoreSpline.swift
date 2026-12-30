import Foundation
import simd

extension CADStore {
    /// Safety net: if the user asked to find/locate/mark a spline or shaft tip and AI replied
    /// in plain text saying it is scanning/locating without emitting the fenced action block,
    /// trigger find_spline automatically so the user is never left hanging.
    nonisolated static func shouldAutoRunSplineScan(userPrompt: String, assistantReply: String) -> Bool {
        let u = userPrompt.lowercased()
        let a = assistantReply.lowercased()
        let userWantsSpline = u.contains("spline") || u.contains("shaft tip") || u.contains("shaft center") || u.contains("keyway")
        guard userWantsSpline else { return false }
        let aiPromisesScan = a.contains("scan") || a.contains("slic") || a.contains("spline finder") || a.contains("find_spline") || a.contains("locat")
        return aiPromisesScan
    }

    /// Runs the CT-scan spline / shaft-tip finder strictly off the main actor.
    func analyzeSpline(tabName: String? = nil) async -> SplineDetectionResult? {
        let targetMesh: STLMesh?
        if let name = tabName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
           let tab = findTab(name) {
            targetMesh = await meshForTab(tab.id)
        } else {
            targetMesh = mesh
        }
        guard let targetMesh else { return nil }
        return await Task.detached(priority: .userInitiated) {
            SplineFinder.detect(in: targetMesh)
        }.value
    }

    /// Handles an AI find_spline action: runs CT slicing off-main-thread, feeds exact
    /// coordinates back to AI, and runs the follow-up turn so AI can drop a laser dot
    /// dead-center on the detected spline/shaft tip.
    func handleFindSplineAction(_ action: AIcadAction, originTabID: UUID) async {
        beginStage("CT-scanning mesh for spline / shaft tip…")
        guard let result = await analyzeSpline(tabName: action.tab) else {
            appendMessage(
                ChatMessage(role: .assistant, text: "I couldn't scan for a spline because there is no rendered 3D mesh on the active tab."),
                to: originTabID
            )
            statusText = "Spline scan skipped (no mesh)"
            return
        }

        let toolNote = result.aiContextText
        var followUpHistory = messages
        followUpHistory.append(ChatMessage(role: .user, text: toolNote))

        let key = settings.effectiveAPIKey
        let model = settings.model
        let endpoint = settings.endpoint
        let current = project.scadCode
        let contextSnapshot = grokContextText()
        let contactSheetSnapshot = contactSheetPNG

        beginStage("Placing laser dot from CT spline measurements…")
        do {
            liveReasoning = ""
            liveReply = ""
            let task = Task.detached(priority: .userInitiated) {
                try await GrokService.complete(
                    apiKey: key,
                    model: model,
                    endpoint: endpoint,
                    history: followUpHistory,
                    currentSCAD: current,
                    onReasoningDelta: { delta in
                        Task { @MainActor in
                            CADStore.shared?.appendReasoning(delta)
                        }
                    },
                    onContentDelta: { delta in
                        Task { @MainActor in
                            CADStore.shared?.appendReply(delta)
                        }
                    },
                    contextText: contextSnapshot,
                    contextImagePNG: contactSheetSnapshot
                )
            }
            grokTask = task
            let reply = try await task.value
            lastAIReplyText = reply.text
            if cancelRequested || Task.isCancelled { return }

            let text = assistantMessage(for: reply.text, appliedCode: false)
            if !text.isEmpty {
                appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
            }
            let followActions = AIcadActionParser.parse(from: reply.text)
            if followActions.contains(where: { $0.action == "place_pin" }) {
                handleActions(in: reply.text, appliedCode: false)
            } else if result.found, result.tipCenter.count == 3 {
                let fallback = AIcadAction(
                    action: "place_pin",
                    label: result.toothCount > 0 ? "\(result.toothCount)-tooth spline tip" : "Shaft tip",
                    prompt: "Review the laser dot at the measured spline tip, nudge with arrow keys if needed, then click Done ✓.",
                    color: laserColor,
                    x: result.tipCenter[0],
                    y: result.tipCenter[1],
                    z: result.tipCenter[2],
                    snap_to_surface: false
                )
                _ = placeProposedPin(fallback)
            }
            statusText = result.found
                ? "CT-scan located \(result.kind) (N=\(result.toothCount))"
                : "CT-scan found no spline"
        } catch {
            if cancelRequested || error is CancellationError { return }
            appendMessage(ChatMessage(role: .assistant, text: toolNote), to: originTabID)
            statusText = "Spline scan finished"
        }
    }
}
