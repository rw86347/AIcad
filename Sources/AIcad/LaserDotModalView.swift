import SwiftUI
import AppKit

/// Compact, translucent floating modal for naming, coloring, and fine-tuning a laser dot live.
/// Triggered by right-clicking any 3D surface or existing laser dot, or clicking "Tune…" in the pin bar.
struct LaserDotFineTuneModal: View {
    @EnvironmentObject var store: CADStore

    @State private var xText: String = ""
    @State private var yText: String = ""
    @State private var zText: String = ""
    @State private var syncedPinID: UUID?

    private let stepChoices: [Double] = [0.1, 0.5, 1.0, 5.0]
    private let modalColors: [String] = ["red", "blue", "green", "yellow", "cyan", "magenta", "orange"]

    var body: some View {
        if store.showPinFineTuneModal, let pin = store.activeModalPin {
            let isEditingExisting = store.editingPinID != nil
            VStack(alignment: .leading, spacing: 10) {
                // Header
                HStack(spacing: 8) {
                    Circle()
                        .fill(LaserColor.swiftUI(pin.color))
                        .frame(width: 12, height: 12)
                        .shadow(color: LaserColor.swiftUI(pin.color), radius: 4)
                    Text(isEditingExisting ? "Edit Laser Dot" : (store.rightClickMode == .drill ? "Drill a Hole" : "Place Laser Dot"))
                        .font(.callout.weight(.semibold))
                    if let part = pin.partBadgeText {
                        Text(part)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.22), in: Capsule())
                            .foregroundStyle(.cyan)
                    } else if pin.floating {
                        Text("Open Space")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.18), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        store.closePinFineTuneModal(discardPending: !isEditingExisting)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }

                if !isEditingExisting {
                    RightClickModeChooser()
                        .environmentObject(store)
                }

                if !isEditingExisting && store.rightClickMode == .drill {
                    DrillHoleForm()
                        .environmentObject(store)
                } else {
                // Name / Label Picker (existing names + custom typing)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Name / Pair Label")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TextField(
                            "Type a name (e.g. A, top bolt)…",
                            text: Binding(
                                get: { store.activeModalPin?.label ?? "" },
                                set: { store.updateActivePinLabel($0, adoptExistingColor: false) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .onSubmit {
                            Task { await store.savePinModal() }
                        }

                        ExistingPinLabelsMenu()
                            .environmentObject(store)
                    }

                    // Clickable existing names + quick A/B/C chips
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(store.suggestedPinLabels, id: \.self) { label in
                                let active = pin.normalizedLabel.lowercased() == label.lowercased()
                                let existingColor = store.allProjectPins.first(where: { $0.normalizedLabel.lowercased() == label.lowercased() })?.color
                                Button {
                                    store.updateActivePinLabel(label, adoptExistingColor: true)
                                } label: {
                                    HStack(spacing: 4) {
                                        if let c = existingColor {
                                            Circle()
                                                .fill(LaserColor.swiftUI(c))
                                                .frame(width: 7, height: 7)
                                        }
                                        Text(label)
                                            .font(.caption.weight(active ? .semibold : .regular))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        active ? LaserColor.swiftUI(pin.color).opacity(0.28) : Color.primary.opacity(0.08),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(
                                            active ? LaserColor.swiftUI(pin.color) : Color.primary.opacity(0.12),
                                            lineWidth: active ? 1.2 : 0.6
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                                .help("Use label \"\(label)\" (same name on two parts pairs them for Align Parts)")
                            }
                        }
                    }
                }

                // Color selector
                HStack(spacing: 7) {
                    Text("Color")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(modalColors, id: \.self) { c in
                        let selected = LaserColor.normalize(pin.color) == c
                        Button {
                            store.updateActivePinColor(c)
                        } label: {
                            Circle()
                                .fill(LaserColor.swiftUI(c))
                                .frame(width: 15, height: 15)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: selected ? 2 : 0)
                                )
                                .shadow(color: selected ? LaserColor.swiftUI(c) : .clear, radius: 4)
                        }
                        .buttonStyle(.plain)
                        .help(LaserColor.title(c))
                    }
                    Spacer(minLength: 0)
                }

                Divider()

                // Fine-tune X/Y/Z coordinates
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Text("Fine-Tune (mm)")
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
                            .background(active ? Color.cyan.opacity(0.32) : Color.primary.opacity(0.08), in: Capsule())
                        }
                    }

                    coordRow(axis: "X", text: $xText, value: pin.x, delta: { d in store.nudgeActiveModalPin(dx: d) }) { v in
                        store.updateActivePinCoordinates(x: v, y: pin.y, z: pin.z, markFloating: true)
                    }
                    coordRow(axis: "Y", text: $yText, value: pin.y, delta: { d in store.nudgeActiveModalPin(dy: d) }) { v in
                        store.updateActivePinCoordinates(x: pin.x, y: v, z: pin.z, markFloating: true)
                    }
                    coordRow(axis: "Z", text: $zText, value: pin.z, delta: { d in store.nudgeActiveModalPin(dz: d) }) { v in
                        store.updateActivePinCoordinates(x: pin.x, y: pin.y, z: v, markFloating: true)
                    }
                }

                // Actions
                HStack(spacing: 8) {
                    if isEditingExisting {
                        Button(role: .destructive) {
                            store.deleteEditingPin()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    Spacer(minLength: 4)
                    Button("Cancel") {
                        store.closePinFineTuneModal(discardPending: !isEditingExisting)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    Button(isEditingExisting ? "Save Dot ✓" : "Place Dot ✓") {
                        Task { await store.savePinModal() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
                }
            }
            .padding(12)
            .frame(width: 330)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(LaserColor.swiftUI(pin.color).opacity(0.7), lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
            .onAppear { syncCoordFields(from: pin) }
            .onChange(of: pin.id) { _, _ in syncCoordFields(from: pin) }
            .onChange(of: pin.x) { _, _ in syncCoordFields(from: pin) }
            .onChange(of: pin.y) { _, _ in syncCoordFields(from: pin) }
            .onChange(of: pin.z) { _, _ in syncCoordFields(from: pin) }
        }
    }

    private func syncCoordFields(from pin: PinPoint) {
        syncedPinID = pin.id
        xText = String(format: "%.2f", pin.x)
        yText = String(format: "%.2f", pin.y)
        zText = String(format: "%.2f", pin.z)
    }

    private func coordRow(
        axis: String,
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
            Button {
                delta(-store.pinFineTuneStep)
            } label: {
                Image(systemName: "minus")
                    .frame(width: 18, height: 18)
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
            Button {
                delta(store.pinFineTuneStep)
            } label: {
                Image(systemName: "plus")
                    .frame(width: 18, height: 18)
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            Text("mm")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

/// Inline label picker strip shown inside the bottom Laser Dot banner.
struct LaserDotLabelStrip: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        HStack(spacing: 6) {
            Text("Name:")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(
                "A, B, top bolt…",
                text: Binding(
                    get: { store.pendingPin?.label ?? store.pendingPinLabel ?? "" },
                    set: { store.updateActivePinLabel($0, adoptExistingColor: false) }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            .frame(width: 110)

            ExistingPinLabelsMenu()
                .environmentObject(store)

            ForEach(store.suggestedPinLabels.prefix(6), id: \.self) { label in
                let current = (store.pendingPin?.normalizedLabel ?? store.pendingPinLabel ?? "").lowercased()
                let active = current == label.lowercased()
                let existingColor = store.allProjectPins.first(where: { $0.normalizedLabel.lowercased() == label.lowercased() })?.color
                Button {
                    store.updateActivePinLabel(label, adoptExistingColor: true)
                } label: {
                    HStack(spacing: 3) {
                        if let c = existingColor {
                            Circle()
                                .fill(LaserColor.swiftUI(c))
                                .frame(width: 6, height: 6)
                        }
                        Text(label)
                            .font(.caption2.weight(active ? .semibold : .regular))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(active ? Color.cyan.opacity(0.32) : Color.primary.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if let part = store.pendingPin?.partBadgeText {
                Text("on \(part)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.cyan)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.cyan.opacity(0.16), in: Capsule())
            }
        }
    }
}

/// Compact 1-click Align Parts pill shown whenever >= 1 matching laser-dot label exists across two parts.
struct PairedDotAlignPill: View {
    @EnvironmentObject var store: CADStore
    @State private var swapped = false

    var body: some View {
        let candidates = store.pairedAlignmentCandidates
        if let first = candidates.first {
            let movingID = swapped ? first.fixedPartID : first.movingPartID
            let movingName = swapped ? first.fixedPartName : first.movingPartName
            let fixedID = swapped ? first.movingPartID : first.fixedPartID
            let fixedName = swapped ? first.movingPartName : first.fixedPartName
            let count = first.pairs.count

            HStack(spacing: 8) {
                Image(systemName: "scope")
                    .foregroundStyle(.cyan)
                Button {
                    Task {
                        let useScale = count >= 2 ? store.alignMatchScale : false
                        await store.applyPairedDotAlignment(
                            movingPartID: movingID,
                            fixedPartID: fixedID,
                            matchScale: useScale
                        )
                    }
                } label: {
                    Text("Align \(movingName) → \(fixedName) (\(count) \(count == 1 ? "pair" : "pairs"))")
                        .font(.caption.weight(.semibold))
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .help("Move, rotate, and optionally scale \(movingName) so its matching laser dots land on \(fixedName) (⌘Z to undo)")

                Button {
                    swapped.toggle()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Swap which part moves and which stays fixed")

                if count >= 2 {
                    Toggle("Match Scale", isOn: $store.alignMatchScale)
                        .toggleStyle(.checkbox)
                        .font(.caption2)
                        .help("Also scale the moving part to match the spacing between paired dots")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.cyan.opacity(0.6), lineWidth: 1.2))
            .shadow(radius: 4, y: 2)
        }
    }
}


/// Dropdown menu listing laser-dot names from other tabs first, then the current tab, plus quick A/B/C defaults.
struct ExistingPinLabelsMenu: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        let all = store.allTabPinLabels
        let otherTabs = all.filter { !$0.isCurrentTab }
        let thisTab = all.filter { $0.isCurrentTab }

        Menu {
            if !otherTabs.isEmpty {
                Section("From Other Tabs") {
                    ForEach(otherTabs) { item in
                        Button {
                            store.updateActivePinLabel(item.label, adoptExistingColor: true)
                        } label: {
                            Text("● \(item.label)  (\(item.tabName))")
                        }
                    }
                }
            }
            if !thisTab.isEmpty {
                Section("This Tab") {
                    ForEach(thisTab) { item in
                        Button {
                            store.updateActivePinLabel(item.label, adoptExistingColor: true)
                        } label: {
                            Text("● \(item.label)")
                        }
                    }
                }
            }
            Section("Quick Names") {
                ForEach(["A", "B", "C"], id: \.self) { quick in
                    Button(quick) {
                        store.updateActivePinLabel(quick, adoptExistingColor: true)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text("Existing")
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Pick an existing laser dot name from another tab or this tab")
    }
}
