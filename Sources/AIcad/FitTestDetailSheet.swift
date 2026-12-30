import SwiftUI

/// Detailed modal sheet showing every Fit-Test assertion (PASS/FAIL, measured vs limit, remediation),
/// with Re-run Fit-Test and Ask AI to Fix actions.
struct FitTestDetailSheet: View {
    @EnvironmentObject var store: CADStore
    @Environment(\.dismiss) private var dismiss
    let report: FitTestReport

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: report.overallPass ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(report.overallPass ? .green : .red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.overallPass ? "Fit-Test PASSED" : "Fit-Test FAILED (\(report.failCount) failure\(report.failCount == 1 ? "" : "s"))")
                        .font(.title3.weight(.semibold))
                    Text("\(report.passCount)/\(report.assertions.count) assertions passed · Datum A: \(report.datumAPass ? "PASS" : "FAIL") · Datum B: \(report.datumBPass ? "PASS" : "FAIL") · Datum C: \(report.datumCPass ? "PASS" : "FAIL")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            // Assertion list
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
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
                .padding(16)
            }

            Divider()

            // Footer actions
            HStack {
                Button {
                    dismiss()
                    store.runFitTestFromUI()
                } label: {
                    Label("Re-run Fit-Test", systemImage: "arrow.clockwise")
                }
                .disabled(store.isBusy)

                Spacer()

                if !report.overallPass {
                    Button {
                        dismiss()
                        store.askAIToFixFitTest(report)
                    } label: {
                        Label("Ask AI to Fix", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isBusy)
                }
            }
            .padding(14)
        }
        .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 560)
    }
}
