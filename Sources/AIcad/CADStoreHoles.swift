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
        process: String? = nil,
        openModal: Bool = true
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
                postToChat: true,
                openModal: openModal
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
        openModal: Bool = true,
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
            postToChat: postToChat,
            openModal: openModal
        )
    }

    private func runHoleVerification(
        context: HoleDetectionContext,
        holeIndices: [Int]?,
        process: String?,
        postToChat: Bool,
        openModal: Bool = true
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
            let message = ChatMessage(role: .assistant, text: lines.joined(separator: "\n"), imagePNG: sheetPNG)
            messages.append(message)
            chatHoleReports[message.id] = (report, sheetPNG)
        }

        // Pop the huge zoomable proof viewer open so the report can be inspected closely.
        if openModal, sheetPNG != nil || report.contactSheetPath != nil {
            ProofModalState.shared.present(.holeReport(report: report, sheetPNG: sheetPNG))
        }

        return report
    }

    /// Opens the huge zoomable viewer for a chat thumbnail: the full hole report (with per-hole
    /// Light + Bolt pages) when the thumbnail is a proof sheet, otherwise the image itself.
    func openProofModal(for message: ChatMessage) {
        if let entry = chatHoleReports[message.id] {
            ProofModalState.shared.present(.holeReport(report: entry.report, sheetPNG: entry.sheetPNG ?? message.imagePNG))
            return
        }
        guard let png = message.imagePNG else { return }
        if let last = lastHoleVerification, let path = last.contactSheetPath,
           let disk = FileManager.default.contents(atPath: path), disk == png {
            ProofModalState.shared.present(.holeReport(report: last, sheetPNG: png))
            return
        }
        let firstLine = message.text.split(separator: "\n").first.map(String.init) ?? "Image"
        ProofModalState.shared.present(.singleImage(png: png, title: firstLine))
    }

    /// Opens the latest hole verification report (or latest inspection sheet) in the modal.
    @discardableResult
    func openLatestProofModal(page: Int = 0) -> Bool {
        if let last = lastHoleVerification {
            ProofModalState.shared.present(.holeReport(report: last, sheetPNG: nil), page: page)
            return true
        }
        if let png = lastInspectionPNG {
            ProofModalState.shared.present(.singleImage(png: png, title: "Inspection views", path: lastInspectionPath))
            return true
        }
        return false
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

