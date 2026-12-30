import Foundation
import simd

extension CADStore {

    /// Starts the interactive Per-Hole Confirmation Wizard from the toolbar/chat button or AI action.
    func startHoleWizardFromUI() {
        guard !isBusy, !isRunningHoleVerification else { return }
        Task {
            if let wizard = await startHoleWizard() {
                statusText = "Hole Confirmation: Hole #1 of \(wizard.totalHoles) — Is this an important hole?"
            } else {
                chatError = "Open or create an Assembly tab combining 2 parts and an adapter plate to verify holes."
            }
        }
    }

    @discardableResult
    func startHoleWizard(
        assemblyTabName: String? = nil,
        plateTabName: String? = nil,
        partATabName: String? = nil,
        partBTabName: String? = nil
    ) async -> HoleWizardState? {
        flushActiveTab()
        guard let resolved = await resolveFitTestInputs(
            assemblyTabName: assemblyTabName,
            plateTabName: plateTabName,
            partATabName: partATabName,
            partBTabName: partBTabName
        ) else {
            return nil
        }

        isRunningHoleVerification = true
        beginStage("Detecting candidate mounting holes…")
        let context = await Task.detached(priority: .userInitiated) {
            HoleVerificationEngine.detectHoles(
                plate: resolved.plate,
                partA: resolved.partA,
                partB: resolved.partB
            )
        }.value
        isRunningHoleVerification = false
        endActivity()

        guard !context.holes.isEmpty else {
            statusText = "No candidate mounting holes detected on mating faces."
            return nil
        }

        let state = HoleWizardState(context: context)
        holeWizard = state
        if let first = state.currentHole {
            HoleProofRenderer.showWizardHighlight(for: first, totalHoles: state.totalHoles, placement: placement)
            statusText = "Hole #\(first.index) of \(state.totalHoles) (\(first.label)) — Is this an important hole?"
        }
        return state
    }

    /// Records a Yes/No answer in the active hole confirmation wizard.
    /// When the final hole is answered, automatically runs the Daylight Ray + 3D Bolt Insertion tests and renders proof images.
    @discardableResult
    func answerHoleWizard(
        important: Bool? = nil,
        holeIndex: Int? = nil,
        allImportant: Bool = false,
        process: String? = nil
    ) async -> (wizard: HoleWizardState?, report: HoleVerificationReport?) {
        guard var state = holeWizard else { return (nil, nil) }

        if allImportant {
            state.markAllRemainingImportant()
        } else if let important {
            _ = state.record(important: important, holeIndex: holeIndex)
        }

        if state.isComplete {
            HoleProofRenderer.clearWizardHighlight()
            let confirmed = state.confirmedHoles.map(\.index)
            let context = state.context
            holeWizard = nil
            if confirmed.isEmpty {
                statusText = "Hole verification finished: 0 holes selected."
                messages.append(ChatMessage(role: .assistant, text: "No holes were marked as important; skipped daylight and bolt insertion tests."))
                return (nil, nil)
            }
            let report = await runHoleVerification(
                context: context,
                holeIndices: confirmed,
                process: process,
                postToChat: true
            )
            return (nil, report)
        } else {
            holeWizard = state
            if let next = state.currentHole {
                HoleProofRenderer.showWizardHighlight(for: next, totalHoles: state.totalHoles, placement: placement)
                statusText = "Hole #\(next.index) of \(state.totalHoles) (\(next.label)) — Is this an important hole?"
            }
            return (state, nil)
        }
    }

    func cancelHoleWizard() {
        HoleProofRenderer.clearWizardHighlight()
        holeWizard = nil
        statusText = "Hole verification cancelled"
    }

    /// Directly runs Daylight Ray Test + 3D Bolt Insertion Test + Metal-GPU close-up proof gallery.
    @discardableResult
    func verifyHoles(
        holeIndices: [Int]? = nil,
        process: String? = nil,
        postToChat: Bool = true,
        assemblyTabName: String? = nil,
        plateTabName: String? = nil,
        partATabName: String? = nil,
        partBTabName: String? = nil
    ) async -> HoleVerificationReport? {
        flushActiveTab()
        guard let resolved = await resolveFitTestInputs(
            assemblyTabName: assemblyTabName,
            plateTabName: plateTabName,
            partATabName: partATabName,
            partBTabName: partBTabName
        ) else {
            return nil
        }

        isRunningHoleVerification = true
        beginStage("Detecting holes & running Daylight + 3D Bolt tests…")
        let context = await Task.detached(priority: .userInitiated) {
            HoleVerificationEngine.detectHoles(
                plate: resolved.plate,
                partA: resolved.partA,
                partB: resolved.partB
            )
        }.value
        isRunningHoleVerification = false
        endActivity()

        guard !context.holes.isEmpty else {
            statusText = "No candidate mounting holes detected."
            return nil
        }

        return await runHoleVerification(
            context: context,
            holeIndices: holeIndices,
            process: process,
            postToChat: postToChat
        )
    }

    private func runHoleVerification(
        context: HoleDetectionContext,
        holeIndices: [Int]?,
        process: String?,
        postToChat: Bool
    ) async -> HoleVerificationReport {
        isRunningHoleVerification = true
        beginStage("Running Daylight Ray + 3D Bolt Insertion tests…")
        defer {
            isRunningHoleVerification = false
            endActivity()
        }

        let requested = ManufacturingProcess.parse(process) ?? .auto
        let resolvedProc = ManufacturingProcess.resolve(requested, context: manufacturingContextText(explicit: process))

        var report = await Task.detached(priority: .userInitiated) {
            HoleVerificationEngine.verify(
                context: context,
                holeIndices: holeIndices,
                process: resolvedProc
            )
        }.value

        beginStage("Rendering Metal-GPU per-hole proof gallery…")
        var sheetPNG: Data? = nil
        if let rendered = HoleProofRenderer.renderProofGallery(
            report: report,
            context: context,
            placement: placement
        ) {
            report.results = rendered.results
            report.contactSheetPath = rendered.contactSheetPath
            report.outputDirectory = rendered.outputDirectory
            sheetPNG = rendered.contactSheetPNG
        }

        lastHoleVerification = report
        statusText = report.summaryLine

        if postToChat {
            var lines: [String] = []
            lines.append("**\(report.summaryLine)**")
            for r in report.results {
                let icon = r.passed ? "✅" : "❌"
                let lightTag = r.daylight.passed
                    ? String(format: "Light PASS (%.0f%%)", r.daylight.daylightPercent)
                    : String(format: "Light FAIL (%.0f%%)", r.daylight.daylightPercent)
                let boltTag = r.bolt.passed ? "Bolt PASS (\(r.bolt.fastenerName))" : "Bolt FAIL"
                lines.append("\(icon) Hole #\(r.hole.index) (\(r.hole.label)): \(lightTag) · \(boltTag)")
            }
            if let path = report.contactSheetPath {
                lines.append("\nProof sheet saved: \(path)")
            }
            messages.append(ChatMessage(role: .assistant, text: lines.joined(separator: "\n"), imagePNG: sheetPNG))
        }

        return report
    }

    func handleVerifyHolesAction(_ action: AIcadAction) async {
        if let indices = action.holeIndices, !indices.isEmpty {
            _ = await verifyHoles(
                holeIndices: indices,
                process: action.process,
                postToChat: true,
                assemblyTabName: action.assembly,
                plateTabName: action.plate,
                partATabName: action.partA,
                partBTabName: action.partB
            )
        } else {
            _ = await startHoleWizard(
                assemblyTabName: action.assembly,
                plateTabName: action.plate,
                partATabName: action.partA,
                partBTabName: action.partB
            )
        }
    }
}

