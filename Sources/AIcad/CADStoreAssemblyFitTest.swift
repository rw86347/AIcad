import Foundation
import simd

extension CADStore {
    /// Runs the single-tab multi-part assembly fit-test suite on the active (or named) tab off @MainActor.
    @discardableResult
    func runAssemblyFitTest(
        tabName: String? = nil,
        interferenceToleranceMm3: Double = 0.05,
        coaxialityRadialToleranceMm: Double = 0.15,
        appendChatSummary: Bool = false,
        showSheet: Bool = false
    ) async -> AssemblyFitTestReport? {
        flushActiveTab()

        let targetMesh: STLMesh?
        let resolvedTabName: String
        if let tabName, !tabName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let tab = findTab(tabName) {
            resolvedTabName = tab.name
            if tab.id == activeTabID {
                targetMesh = mesh
            } else {
                targetMesh = tabRuntime[tab.id]?.mesh
            }
        } else {
            resolvedTabName = activeTabName
            targetMesh = mesh
        }

        guard let targetMesh else { return nil }
        let parts = AssemblyFitTestEngine.parts(from: targetMesh)
        guard parts.count >= 2 else { return nil }

        isRunningFitTest = true
        beginStage("Running Assembly Fit-Test (\(parts.count) parts)…")
        defer {
            isRunningFitTest = false
            endActivity()
        }

        let report = await Task.detached(priority: .userInitiated) {
            AssemblyFitTestEngine.run(
                parts: parts,
                tabName: resolvedTabName,
                interferenceToleranceMm3: interferenceToleranceMm3,
                coaxialityRadialToleranceMm: coaxialityRadialToleranceMm
            )
        }.value

        lastAssemblyFitReport = report
        showCollisionOverlay = !report.collisionBoxes.isEmpty
        collisionOverlayRevision += 1
        statusText = report.summaryLine

        if appendChatSummary {
            var lines: [String] = []
            let badge = report.overallPass ? "PASS" : "FAIL"
            lines.append("**Assembly Fit-Test \(badge)** (\(report.passCount)/\(report.totalCheckCount) passed · \(String(format: "%.2f", report.totalInterferenceVolumeMm3)) mm³ interference)")
            for c in report.interferenceChecks where !c.passed {
                lines.append(String(format: "- **[INTERFERENCE]** %@ ↔ %@: %.2f mm³ (max penetration %.2f mm)", c.partA, c.partB, c.interferenceVolumeMm3, c.maxPenetrationDepthMm))
            }
            for c in report.coaxialityChecks where !c.passed {
                lines.append(String(format: "- **[COAXIALITY]** %@ ↔ %@ (%@): radial offset %.2f mm (ASME Ø%.2f mm, Δ=[%.2f, %.2f, %.2f] mm)", c.partA, c.partB, c.axisName, c.radialOffsetMm, c.asmeCoaxialityMm, c.deltaXYZ[0], c.deltaXYZ[1], c.deltaXYZ[2]))
            }
            for c in report.clearanceChecks {
                let tag = c.passed ? "PASS" : "FAIL"
                lines.append(String(format: "- **[ISO 286 %@]** %@ in %@: min radial %.3f mm (%@ / %@)", tag, c.shaftPart, c.borePart, c.minRadialClearanceMm, c.iso286FitClass, c.ansiB41FitClass))
            }
            for c in report.splineChecks {
                let tag = c.passed ? "PASS" : "FAIL"
                lines.append("- **[SAE J499 \(tag)]** \(c.shaftPart) in \(c.borePart) (N=\(c.toothCount)): \(c.diagnosis)")
            }
            messages.append(ChatMessage(role: .assistant, text: lines.joined(separator: "\n")))
        }

        if showSheet {
            showFitTestDetailSheet = true
        }
        return report
    }

    func runAssemblyFitTestFromUI() {
        guard !isBusy else { return }
        Task {
            if let report = await runAssemblyFitTest(appendChatSummary: true, showSheet: true) {
                statusText = report.summaryLine
            } else {
                chatError = "The active tab needs at least 2 distinct assembly parts rendered to run Assembly Fit-Test."
            }
        }
    }

    func toggleCollisionOverlay() {
        showCollisionOverlay.toggle()
        collisionOverlayRevision += 1
    }

    func clearCollisionOverlay() {
        showCollisionOverlay = false
        collisionOverlayRevision += 1
    }

    /// Sends the failing multi-part assembly fit-test report directly to the built-in AI to fix.
    func askAIToFixAssemblyFit(_ report: AssemblyFitTestReport) {
        guard !isSending else { return }
        let prompt = """
        The Multi-Part Assembly Fit-Test found \(report.failCount) failure(s) (\(String(format: "%.2f", report.totalInterferenceVolumeMm3)) mm³ total interference):

        \(report.aiContextText())

        Please fix every interference, ASME Y14.5 coaxiality offset, ISO 286 clearance issue, and SAE J499 spline/keyway clocking or profile error in the OpenSCAD code, then re-run assembly_fit_test to confirm 0.000 mm³ interference and all checks passing.
        """
        messages.append(ChatMessage(role: .user, text: prompt))
        Task { await askGrok() }
    }

    /// Detects the first import("...") path in an OpenSCAD script.
    static func firstImportPath(in scadCode: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"import\s*\(\s*"([^"]+)""#),
              let match = regex.firstMatch(in: scadCode, range: NSRange(scadCode.startIndex..., in: scadCode)),
              let range = Range(match.range(at: 1), in: scadCode) else {
            return nil
        }
        return String(scadCode[range])
    }

    /// Runs the Low-Detail Mesh Repair & Parametric Feature-Reconstruction tool off @MainActor.
    @discardableResult
    func reconstructFeature(
        featureType: ReconstructFeatureType = .splineShaft,
        tabName: String? = nil,
        axisOverride: String? = nil,
        axialStartMm: Double? = nil,
        axialEndMm: Double? = nil,
        sourceImportPath: String? = nil,
        overrideStandardID: String? = nil,
        useOEMDimensions: Bool = true,
        applyToTab: Bool = false
    ) async -> FeatureReconstructionResult? {
        flushActiveTab()

        let targetMesh: STLMesh?
        let targetSCAD: String
        let targetTabID: UUID
        if let tabName, !tabName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let tab = findTab(tabName) {
            targetTabID = tab.id
            targetSCAD = tab.id == activeTabID ? project.scadCode : tab.scadCode
            targetMesh = tab.id == activeTabID ? mesh : tabRuntime[tab.id]?.mesh
        } else {
            targetTabID = activeTabID
            targetSCAD = project.scadCode
            targetMesh = mesh
        }

        guard let targetMesh else { return nil }
        let resolvedImport = sourceImportPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? sourceImportPath!
            : (Self.firstImportPath(in: targetSCAD) ?? importedAsset.map { "assets/\($0.fileName)" } ?? "assets/scanned_part.stl")

        isRunningFeatureReconstruct = true
        beginStage("Reconstructing \(featureType.displayName)…")
        defer {
            isRunningFeatureReconstruct = false
            endActivity()
        }

        let result = await Task.detached(priority: .userInitiated) {
            FeatureReconstructor.reconstruct(
                mesh: targetMesh,
                featureType: featureType,
                axisOverride: axisOverride,
                axialStartMm: axialStartMm,
                axialEndMm: axialEndMm,
                sourceImportPath: resolvedImport,
                overrideStandardID: overrideStandardID,
                useOEMDimensions: useOEMDimensions
            )
        }.value

        lastFeatureReconstruction = result
        statusText = result.summary

        if applyToTab {
            await applyAICode(result.generatedSCAD, summary: "Reconstructed \(featureType.displayName)", to: targetTabID)
        }
        return result
    }

    func reconstructFeatureFromUI(featureType: ReconstructFeatureType = .splineShaft, apply: Bool = false) {
        guard !isBusy else { return }
        Task {
            if let res = await reconstructFeature(featureType: featureType, applyToTab: apply) {
                var text = "**Feature Reconstruction (\(res.featureType.displayName))**\n\(res.summary)"
                if !apply {
                    text += "\n\nGenerated clean hybrid OpenSCAD replacement code. Use **Apply Reconstruction** or ask AI to integrate it into your part tab."
                }
                messages.append(ChatMessage(role: .assistant, text: text))
            } else {
                chatError = "No rendered 3D mesh available on the active tab to reconstruct."
            }
        }
    }
}

