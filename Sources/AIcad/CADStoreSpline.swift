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

    /// Handles an AI find_spline action in ONE single local call (no extra back-and-forth AI round-trip!):
    /// runs 6-side ranked CT slicing off-main-thread, stages the glowing laser dot dead-center on the
    /// detected spline/shaft tip, and posts the exact measured dimensions in chat.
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
        if cancelRequested || Task.isCancelled { return }

        if result.found, result.tipCenter.count == 3 {
            let label = action.label?.isEmpty == false
                ? action.label!
                : (result.toothCount > 0 ? "\(result.toothCount)-tooth spline tip" : "Shaft tip")
            let pinColor = LaserColor.normalize(action.color ?? laserColor)
            let pinAction = AIcadAction(
                action: "place_pin",
                label: label,
                prompt: "Review the laser dot on the spline tip, nudge with arrow keys (or X/Y/Z lock) if needed, then click Done ✓.",
                color: pinColor,
                x: result.tipCenter[0],
                y: result.tipCenter[1],
                z: result.tipCenter[2],
                snap_to_surface: false
            )
            _ = placeProposedPin(pinAction)
            appendMessage(ChatMessage(role: .assistant, text: result.userFacingSummary), to: originTabID)
            statusText = "CT-scan located \(result.kind) (N=\(result.toothCount)) at \(pendingPin?.coordinateTextOneDecimal ?? "")"
        } else {
            appendMessage(ChatMessage(role: .assistant, text: result.userFacingSummary), to: originTabID)
            statusText = "CT-scan found no spline"
        }
    }
}
