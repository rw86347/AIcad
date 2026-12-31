import SwiftUI

/// Detailed modal sheet showing Single-Tab Multi-Part Assembly Fit-Test results (Interference mm³,
/// ASME Y14.5 Coaxiality, ISO 286 / ANSI B4.1 Clearance, SAE J499 Spline/Keyway Clocking),
/// 3-Tab Adapter Plate Datum A/B/C Fit-Test results, Red Collision Overlay controls,
/// and 1-Click Parametric Feature Reconstruction for low-detail scans.
struct FitTestDetailSheet: View {
    @EnvironmentObject var store: CADStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedFeatureType: ReconstructFeatureType = .splineShaft
    @State private var activeTabMode: Int = 0 // 0 = Assembly Fit-Test, 1 = Adapter Plate GD&T

    private var asmReport: AssemblyFitTestReport? { store.lastAssemblyFitReport }
    private var plateReport: FitTestReport? { store.lastFitTestReport }

    private var showingAssembly: Bool {
        if asmReport != nil && plateReport == nil { return true }
        if asmReport == nil && plateReport != nil { return false }
        return activeTabMode == 0
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()

            if asmReport != nil && plateReport != nil {
                Picker("Report Mode", selection: $activeTabMode) {
                    Text("Multi-Part Assembly").tag(0)
                    Text("Adapter Plate GD&T").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if showingAssembly, let report = asmReport {
                        assemblyReportBody(report)
                    } else if let report = plateReport {
                        adapterPlateReportBody(report)
                    } else {
                        emptyStateView
                    }

                    featureReconstructionCard
                }
                .padding(16)
            }

            Divider()
            footerBar
        }
        .frame(minWidth: 720, idealWidth: 800, minHeight: 520, idealHeight: 640)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            let passed: Bool = {
                if showingAssembly, let r = asmReport { return r.overallPass }
                if let r = plateReport { return r.overallPass }
                return true
            }()
            let hasReport = (showingAssembly ? asmReport != nil : plateReport != nil)

            Image(systemName: !hasReport ? "wrench.and.screwdriver.fill" : (passed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"))
                .font(.system(size: 26))
                .foregroundStyle(!hasReport ? .blue : (passed ? .green : .red))

            VStack(alignment: .leading, spacing: 2) {
                if showingAssembly, let r = asmReport {
                    Text(r.overallPass ? "Assembly Fit-Test PASSED" : "Assembly Fit-Test FAILED (\(r.failCount) failure\(r.failCount == 1 ? "" : "s"))")
                        .font(.title3.weight(.semibold))
                    Text("\(r.passCount)/\(r.totalCheckCount) checks passed · \(String(format: "%.3f", r.totalInterferenceVolumeMm3)) mm³ interference · \(r.partNames.count) parts · \(String(format: "%.0f", r.computeMilliseconds)) ms")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if let r = plateReport {
                    Text(r.overallPass ? "Fit-Test PASSED" : "Fit-Test FAILED (\(r.failCount) failure\(r.failCount == 1 ? "" : "s"))")
                        .font(.title3.weight(.semibold))
                    Text("\(r.passCount)/\(r.assertions.count) assertions passed · Datum A: \(r.datumAPass ? "PASS" : "FAIL") · Datum B: \(r.datumBPass ? "PASS" : "FAIL") · Datum C: \(r.datumCPass ? "PASS" : "FAIL")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Assembly Fit-Test & Feature Repair")
                        .font(.title3.weight(.semibold))
                    Text("Run pairwise 3D interference, ASME Y14.5 coaxiality, ISO 286 clearance, and SAE J499 spline checks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(16)
    }

    // MARK: - Multi-Part Assembly Report Body

    @ViewBuilder
    private func assemblyReportBody(_ report: AssemblyFitTestReport) -> some View {
        // Red Collision Overlay controls
        if !report.collisionBoxes.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "flame.fill")
                    .foregroundStyle(.red)
                Text("Detected \(report.collisionBoxes.count) collision region(s) totaling \(String(format: "%.2f", report.totalInterferenceVolumeMm3)) mm³")
                    .font(.callout.weight(.medium))
                Spacer()
                Toggle("Highlight Collisions (Red)", isOn: Binding(
                    get: { store.showCollisionOverlay },
                    set: { val in
                        store.showCollisionOverlay = val
                        store.collisionOverlayRevision += 1
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)

                if store.showCollisionOverlay {
                    Button("Clear") {
                        store.clearCollisionOverlay()
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        // 1. Pairwise 3D Interference
        sectionHeader("1. Pairwise 3D Interference Volume (mm³)", icon: "cube.transparent")
        ForEach(Array(report.interferenceChecks.enumerated()), id: \.offset) { _, c in
            checkCard(
                passed: c.passed,
                title: "\(c.partA) ↔ \(c.partB)",
                metric: String(format: "%.3f mm³", c.interferenceVolumeMm3),
                detail: c.aabbOverlaps
                    ? String(format: "Max slice overlap: %.2f mm² · Max penetration: %.2f mm (%d slices)", c.maxSliceOverlapAreaMm2, c.maxPenetrationDepthMm, c.sliceCount)
                    : "Bounding boxes do not overlap (0.000 mm³)."
            )
        }

        // 2. ASME Y14.5 Coaxiality
        if !report.coaxialityChecks.isEmpty {
            sectionHeader("2. ASME Y14.5 Coaxiality / Concentricity (World Coords)", icon: "scope")
            ForEach(Array(report.coaxialityChecks.enumerated()), id: \.offset) { _, c in
                checkCard(
                    passed: c.passed,
                    title: "\(c.partA) ↔ \(c.partB) (Axis \(c.axisName))",
                    metric: String(format: "Ø%.3f mm (e=%.3f mm)", c.asmeCoaxialityMm, c.radialOffsetMm),
                    detail: String(
                        format: "A=(%.2f, %.2f, %.2f) · B=(%.2f, %.2f, %.2f) · Δ=(%+.2f, %+.2f, %+.2f) mm · Tol ≤ Ø%.2f mm",
                        c.partAAxisCenter[0], c.partAAxisCenter[1], c.partAAxisCenter[2],
                        c.partBAxisCenter[0], c.partBAxisCenter[1], c.partBAxisCenter[2],
                        c.deltaXYZ[0], c.deltaXYZ[1], c.deltaXYZ[2],
                        c.toleranceRadialMm * 2.0
                    )
                )
            }
        }

        // 3. ISO 286 / ANSI B4.1 360° Shaft-Bore Clearance
        if !report.clearanceChecks.isEmpty {
            sectionHeader("3. ISO 286 / ANSI B4.1 360° Shaft–Bore Clearance", icon: "circle.dashed")
            ForEach(Array(report.clearanceChecks.enumerated()), id: \.offset) { _, c in
                checkCard(
                    passed: c.passed,
                    title: "\(c.shaftPart) in \(c.borePart) (Ø\(String(format: "%.2f", c.nominalDiameterMm)) mm)",
                    metric: c.iso286FitClass,
                    detail: String(
                        format: "Min radial: %.3f mm · Max: %.3f mm · Mean: %.3f mm · ANSI: %@ · Engagement: %.1f mm",
                        c.minRadialClearanceMm, c.maxRadialClearanceMm, c.meanRadialClearanceMm,
                        c.ansiB41FitClass, c.engagementLengthMm
                    )
                )
            }
        }

        // 4. SAE J499 Spline & Keyway Engagement / Clocking
        if !report.splineChecks.isEmpty {
            sectionHeader("4. SAE J499 Spline & Keyway Engagement / Clocking", icon: "gearshape.2")
            ForEach(Array(report.splineChecks.enumerated()), id: \.offset) { _, c in
                checkCard(
                    passed: c.passed,
                    title: "\(c.shaftPart) in \(c.borePart) (\(c.featureKind.capitalized), N=\(c.toothCount))",
                    metric: String(format: "Optimal %+.1f°", c.optimalClockingDeg),
                    detail: String(
                        format: "Shaft Ø%.2f/%.2f mm vs Bore Ø%.2f/%.2f mm · Current overlap %.2f mm² -> Optimal %.2f mm²\n%@",
                        c.shaftMajorDiameterMm, c.shaftMinorDiameterMm,
                        c.boreMajorDiameterMm, c.boreMinorDiameterMm,
                        c.currentOverlapAreaMm2, c.optimalOverlapAreaMm2,
                        c.diagnosis
                    )
                )
            }
        }
    }

    // MARK: - Adapter Plate GD&T Body

    @ViewBuilder
    private func adapterPlateReportBody(_ report: FitTestReport) -> some View {
        if let clocking = report.clocking {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.cyan)
                Text(String(format: "Clocking: current min hole spacing %.2f mm (optimal %.2f mm at %.0f°)", clocking.currentMinCenterDistMm, clocking.optimalMinCenterDistMm, clocking.optimalAngleDeg))
                    .font(.callout)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        ForEach(Array(report.assertions.enumerated()), id: \.offset) { _, a in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: a.status == .pass ? "checkmark.circle.fill" : (a.status == .warn ? "exclamationmark.circle.fill" : "xmark.octagon.fill"))
                        .foregroundStyle(a.status == .pass ? .green : (a.status == .warn ? .orange : .red))
                    Text("[\(a.status.rawValue.uppercased())]")
                        .font(.caption.weight(.bold).monospaced())
                        .foregroundStyle(a.status == .pass ? .green : (a.status == .warn ? .orange : .red))
                    Text("\(a.datum) · \(a.title)")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Text(a.measured)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if !a.detail.isEmpty {
                    Text(a.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let rem = a.remediation, !rem.isEmpty {
                    Text("Fix: \(rem)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                (a.status == .pass ? Color.green.opacity(0.06) : (a.status == .warn ? Color.orange.opacity(0.08) : Color.red.opacity(0.08))),
                in: RoundedRectangle(cornerRadius: 8)
            )
        }
    }

    // MARK: - Low-Detail Scan Feature Reconstruction Card

    private var featureReconstructionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("Low-Detail Mesh Repair · Parametric Feature Reconstruction", icon: "wand.and.rays")
            Text("Fits the true centerline & OEM standard (SAE J499 / NEMA) on a lumpy scanned shaft, spline, pilot bore, or flange, then trims only the noisy zone and replaces it with a CAD-precision parametric feature.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Picker("Feature", selection: $selectedFeatureType) {
                    ForEach(ReconstructFeatureType.allCases, id: \.self) { ft in
                        Text(ft.displayName).tag(ft)
                    }
                }
                .labelsHidden()
                .frame(width: 160)

                Button {
                    store.reconstructFeatureFromUI(featureType: selectedFeatureType, apply: false)
                } label: {
                    Label("Measure & Preview SCAD", systemImage: "ruler")
                }
                .disabled(store.isBusy || store.mesh == nil)

                Button {
                    dismiss()
                    store.reconstructFeatureFromUI(featureType: selectedFeatureType, apply: true)
                } label: {
                    Label("Reconstruct Feature", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBusy || store.mesh == nil)
            }

            if let rec = store.lastFeatureReconstruction {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rec.summary)
                        .font(.caption.weight(.medium))
                    if let oem = rec.oemMatch {
                        Text(String(format: "OEM Match: %@ (%@) — Major Ø%.2f mm (Δ%+.2f mm), Minor Ø%.2f mm, Width %.2f mm", oem.name, oem.standard, oem.majorDiameterMm, oem.majorDeltaMm, oem.minorDiameterMm, oem.toothOrKeyWidthMm))
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private var emptyStateView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No Fit-Test report yet.")
                .font(.headline)
            Text("Click **Run Assembly Fit-Test** below to measure pairwise 3D interference (mm³), ASME Y14.5 coaxiality, ISO 286 shaft–bore clearance, and SAE J499 spline/keyway clocking on the active tab.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
        .padding(.top, 4)
    }

    private func checkCard(passed: Bool, title: String, metric: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(passed ? .green : .red)
                Text(passed ? "[PASS]" : "[FAIL]")
                    .font(.caption.weight(.bold).monospaced())
                    .foregroundStyle(passed ? .green : .red)
                Text(title)
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(metric)
                    .font(.caption.monospaced().weight(.medium))
                    .foregroundStyle(passed ? Color.secondary : Color.red)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (passed ? Color.green.opacity(0.06) : Color.red.opacity(0.08)),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button {
                store.runAssemblyFitTestFromUI()
            } label: {
                Label("Run Assembly Fit-Test", systemImage: "checkmark.shield")
            }
            .disabled(store.isBusy || (store.mesh?.assemblyPartCount ?? 0) < 2)

            if store.tabs.count >= 3 {
                Button {
                    dismiss()
                    store.runFitTestFromUI()
                } label: {
                    Label("Run Adapter Plate Fit-Test", systemImage: "arrow.clockwise")
                }
                .disabled(store.isBusy)
            }

            Spacer()

            if showingAssembly, let r = asmReport, !r.overallPass {
                Button {
                    dismiss()
                    store.askAIToFixAssemblyFit(r)
                } label: {
                    Label("Ask AI to Fix Failures", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBusy)
            } else if !showingAssembly, let r = plateReport, !r.overallPass {
                Button {
                    dismiss()
                    store.askAIToFixFitTest(r)
                } label: {
                    Label("Ask AI to Fix", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isBusy)
            }
        }
        .padding(14)
    }
}

