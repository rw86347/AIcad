import SwiftUI
import AppKit

/// Top-of-modal chooser shown when right-clicking a location: Set Pin / Laser Dot vs Drill a Hole.
struct RightClickModeChooser: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        HStack(spacing: 4) {
            ForEach(DrillHoleCode.Mode.allCases, id: \.self) { mode in
                let active = store.rightClickMode == mode
                Button {
                    store.setRightClickMode(mode)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode == .pin ? "mappin.circle.fill" : "circle.circle")
                        Text(mode.title)
                            .font(.caption.weight(active ? .semibold : .regular))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        active ? (mode == .drill ? Color.orange.opacity(0.35) : Color.cyan.opacity(0.30)) : Color.clear,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(active ? (mode == .drill ? Color.orange : Color.cyan) : Color.clear, lineWidth: 1.2)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(mode == .pin ? "Place a named laser dot here" : "Drill a hole centered here")
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }
}

/// "Drill a Hole" form inside the right-click modal, with a live translucent drill-cylinder preview.
struct DrillHoleForm: View {
    @EnvironmentObject var store: CADStore

    @State private var xText = ""
    @State private var yText = ""
    @State private var zText = ""
    @State private var diameterText = ""
    @State private var depthText = ""

    private let stepChoices: [Double] = [0.1, 0.5, 1.0, 5.0]
    private let presets: [(String, Double)] = [("M6", 6.5), ("M8", 8.5), ("M10", 10.5), ("M12", 12.5)]

    var body: some View {
        let d = store.drillDraft ?? DrillHoleDraft()
        let pin = store.pendingPin
        VStack(alignment: .leading, spacing: 9) {
            // Diameter
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Diameter (mm)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    TextField("", text: $diameterText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 64)
                        .onSubmit {
                            if let v = Double(diameterText.trimmingCharacters(in: .whitespaces)), v > 0 {
                                store.updateDrillDraft { $0.diameter = v }
                            }
                            syncFields()
                        }
                }
                HStack(spacing: 5) {
                    ForEach(presets, id: \.0) { preset in
                        let active = abs(d.diameter - preset.1) < 1e-6
                        Button {
                            store.updateDrillDraft { $0.diameter = preset.1 }
                            syncFields()
                        } label: {
                            Text("\(preset.0) (\(DrillHoleCode.fmt(preset.1)))")
                                .font(.system(size: 10, weight: active ? .bold : .regular))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(active ? Color.orange.opacity(0.32) : Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("\(preset.0) clearance hole, Ø\(DrillHoleCode.fmt(preset.1)) mm")
                    }
                }
            }

            // Depth mode
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("Depth")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    pill("Through", active: d.through) { store.updateDrillDraft { $0.through = true } }
                    pill("Blind", active: !d.through) { store.updateDrillDraft { $0.through = false } }
                    Spacer(minLength: 0)
                }
                if !d.through {
                    HStack(spacing: 6) {
                        Text("Depth (mm)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        TextField("", text: $depthText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.caption, design: .monospaced))
                            .multilineTextAlignment(.trailing)
                            .frame(width: 64)
                            .onSubmit {
                                if let v = Double(depthText.trimmingCharacters(in: .whitespaces)), v > 0 {
                                    store.updateDrillDraft { $0.depth = v }
                                }
                                syncFields()
                            }
                    }
                } else {
                    Text("Through: cutter runs 4 mm past the top and past the bottom.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            // Axis
            HStack(spacing: 6) {
                Text("Drill Axis")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(DrillHoleCode.AxisChoice.allCases, id: \.self) { axis in
                    pill(axis.title, active: d.axis == axis) { store.updateDrillDraft { $0.axis = axis } }
                }
                Spacer(minLength: 0)
            }

            Divider()

            // Center fine-tuning
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("Center (mm)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("Step:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(stepChoices, id: \.self) { step in
                        let active = abs(store.pinFineTuneStep - step) < 1e-6
                        Button(step == floor(step) ? "\(Int(step))" : String(format: "%.1f", step)) {
                            store.pinFineTuneStep = step
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: active ? .bold : .regular, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(active ? Color.orange.opacity(0.32) : Color.primary.opacity(0.08), in: Capsule())
                    }
                }
                let px = pin?.x ?? d.point.x
                let py = pin?.y ?? d.point.y
                let pz = pin?.z ?? d.point.z
                coordRow("X", text: $xText, value: px, delta: { store.nudgeDrillCenter(dx: $0) }) { store.setDrillCenter(x: $0, y: py, z: pz) }
                coordRow("Y", text: $yText, value: py, delta: { store.nudgeDrillCenter(dy: $0) }) { store.setDrillCenter(x: px, y: $0, z: pz) }
                coordRow("Z", text: $zText, value: pz, delta: { store.nudgeDrillCenter(dz: $0) }) { store.setDrillCenter(x: px, y: py, z: $0) }
            }

            HStack(spacing: 8) {
                Spacer(minLength: 4)
                Button("Cancel") {
                    store.closePinFineTuneModal(discardPending: true)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                Button("Drill Hole ✓") {
                    Task { await store.drillHoleFromModal() }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.orange)
            }
        }
        .onAppear { syncFields() }
        .onChange(of: pin?.x) { _, _ in syncFields() }
        .onChange(of: pin?.y) { _, _ in syncFields() }
        .onChange(of: pin?.z) { _, _ in syncFields() }
    }

    private func syncFields() {
        let d = store.drillDraft ?? DrillHoleDraft()
        let p = store.pendingPin
        xText = String(format: "%.2f", p?.x ?? d.point.x)
        yText = String(format: "%.2f", p?.y ?? d.point.y)
        zText = String(format: "%.2f", p?.z ?? d.point.z)
        diameterText = DrillHoleCode.fmt(d.diameter)
        depthText = DrillHoleCode.fmt(d.depth)
    }

    private func pill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Color.orange.opacity(0.32) : Color.primary.opacity(0.08), in: Capsule())
                .overlay(Capsule().stroke(active ? Color.orange : Color.primary.opacity(0.12), lineWidth: active ? 1.2 : 0.6))
        }
        .buttonStyle(.plain)
    }

    private func coordRow(
        _ axis: String,
        text: Binding<String>,
        value: Double,
        delta: @escaping (Double) -> Void,
        commit: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Text(axis)
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .leading)
            Button { delta(-store.pinFineTuneStep) } label: {
                Image(systemName: "minus").frame(width: 18, height: 18)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            TextField("", text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.caption, design: .monospaced))
                .multilineTextAlignment(.trailing)
                .onSubmit {
                    if let parsed = Double(text.wrappedValue.trimmingCharacters(in: .whitespaces)) {
                        commit(parsed)
                    } else {
                        text.wrappedValue = String(format: "%.2f", value)
                    }
                }
            Button { delta(store.pinFineTuneStep) } label: {
                Image(systemName: "plus").frame(width: 18, height: 18)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Text("mm")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
