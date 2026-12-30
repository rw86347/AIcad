import SwiftUI
import AppKit

func overlaySwiftUIColor(_ name: String) -> Color {
    let c = OverlayColor.rgb(name)
    return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1)
}

/// "Overlay Tab…" menu in the 3D viewport HUD.
struct OverlayTabMenu: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        Menu {
            let choices = store.overlayTabChoices
            if choices.isEmpty {
                Text("No other tabs in this project")
            }
            ForEach(choices) { tab in
                Button {
                    Task { await store.activateOverlay(tabKey: tab.id.uuidString) }
                } label: {
                    if store.overlay?.tabID == tab.id {
                        Label("Overlay \(tab.name)", systemImage: "checkmark")
                    } else {
                        Text("Overlay \(tab.name)")
                    }
                }
            }
            if store.overlay != nil {
                Divider()
                Menu("Overlay Color") {
                    ForEach(OverlayColor.all, id: \.self) { color in
                        Button {
                            store.setOverlayColor(color)
                        } label: {
                            Text((store.overlay?.color == color ? "● " : "○ ") + color.capitalized)
                        }
                    }
                }
                Button("Clear Overlay") { store.clearOverlay() }
            }
        } label: {
            Label("Overlay Tab…", systemImage: "square.2.layers.3d")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show another tab translucently in a different color to judge placement")
    }
}

/// Floating bar shown while an overlay is active: move tool, steppers, live transform, send to AI.
struct OverlayPlacementBar: View {
    @EnvironmentObject var store: CADStore
    let overlay: OverlayState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle()
                    .fill(overlaySwiftUIColor(overlay.color))
                    .frame(width: 13, height: 13)
                Text("Overlay: \(overlay.tabName)")
                    .font(.callout.weight(.semibold))
                if let contact = store.overlayContact {
                    Text(contact.hudLabel)
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .foregroundStyle(Color.white)
                        .background(contactPillColor(contact.status), in: Capsule())
                        .help(contact.summaryLine)
                        .accessibilityLabel("Contact status")
                        .accessibilityValue(contact.hudLabel)
                } else {
                    Text("Checking contact…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Menu {
                    ForEach(OverlayColor.all, id: \.self) { color in
                        Button(color.capitalized) { store.setOverlayColor(color) }
                    }
                } label: {
                    Text(overlay.color.capitalized)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Toggle(isOn: $store.moveOverlayMode) {
                    Label("Move Overlay", systemImage: "hand.draw")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Drag to move the overlay in X/Y. Option-drag or Shift-drag moves it up/down in Z. Turn off to orbit the camera.")
                Spacer(minLength: 4)
                Button("Reset") { store.resetOverlayTransform() }
                    .controlSize(.small)
                Button("Clear Overlay") { store.clearOverlay() }
                    .controlSize(.small)
            }
            if let prompt = store.overlayPrompt, !prompt.isEmpty {
                Text(prompt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Text("Lock axes:")
                    .font(.caption.weight(.semibold))
                lockPill("X", keyPath: \.lockX)
                lockPill("Y", keyPath: \.lockY)
                lockPill("Z", keyPath: \.lockZ)
                Spacer(minLength: 8)
                Text("←↑↓→ nudge 1mm · ⇧ 5mm · ⌃/⌘ 0.1mm · ⌥↑↓ Z")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("Left/Right = X, Up/Down = Y. Hold Option with Up/Down, or use Page Up/Page Down, to move Z. Lock X and Y to move vertically along Z.")
            }
            HStack(spacing: 8) {
                stepper("X", value: overlay.translateX, step: 1, locked: overlay.lockX) { d in store.nudgeOverlay(dx: d) }
                stepper("Y", value: overlay.translateY, step: 1, locked: overlay.lockY) { d in store.nudgeOverlay(dy: d) }
                stepper("Z", value: overlay.translateZ, step: 1, locked: overlay.lockZ) { d in store.nudgeOverlay(dz: d) }
                stepper("RotZ", value: overlay.rotateZ, step: 5) { d in store.updateOverlay { $0.rotateZ += d } }
                stepper("RotX", value: overlay.rotateX, step: 5) { d in store.updateOverlay { $0.rotateX += d } }
                stepper("RotY", value: overlay.rotateY, step: 5) { d in store.updateOverlay { $0.rotateY += d } }
                stepper("Scale", value: overlay.scale, step: 0.05) { d in store.updateOverlay { $0.scale = max(0.01, $0.scale + d) } }
            }
            HStack(spacing: 8) {
                Text(overlay.callText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Send Placement to AI") {
                    Task { await store.sendOverlayPlacement() }
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(store.isSending)
                Button("Subtract Here") {
                    Task { await store.sendOverlayPlacement(operation: "subtract") }
                }
                .controlSize(.small)
                .disabled(store.isSending)
                Button("Union Here") {
                    Task { await store.sendOverlayPlacement(operation: "union") }
                }
                .controlSize(.small)
                .disabled(store.isSending)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(overlaySwiftUIColor(overlay.color), lineWidth: 2))
        .padding(.horizontal, 12)
    }

    private func lockPill(_ axis: String, keyPath: WritableKeyPath<OverlayState, Bool>) -> some View {
        let locked = overlay[keyPath: keyPath]
        return Button {
            store.updateOverlay { $0[keyPath: keyPath].toggle() }
            AIcadSCNView.focusOverlayViewport()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: locked ? "lock.fill" : "lock.open")
                Text(axis)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .foregroundStyle(locked ? Color.white : Color.primary)
            .background(locked ? Color.orange : Color.secondary.opacity(0.15), in: Capsule())
            .overlay(Capsule().stroke(locked ? Color.orange : Color.secondary.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(locked ? axis + " is locked. Click to unlock." : "Lock movement along " + axis)
        .accessibilityLabel(axis + " axis lock")
        .accessibilityValue(locked ? "Locked" : "Unlocked")
    }

    private func stepper(_ label: String, value: Double, step: Double, locked: Bool = false, change: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
            Text(String(format: label == "Scale" ? "%.2f" : "%.1f", value))
                .font(.system(.caption, design: .monospaced))
                .frame(minWidth: 38, alignment: .trailing)
            Stepper("", onIncrement: { if !locked { change(step) } }, onDecrement: { if !locked { change(-step) } })
                .labelsHidden()
                .controlSize(.mini)
                .disabled(locked)
        }
        .opacity(locked ? 0.5 : 1)
        .help(locked ? label + " is locked. Unlock it to move along this axis." : "Adjust " + label)
    }
}

func contactPillColor(_ status: MeshContactStatus) -> Color {
    switch status {
    case .touching: return Color.green
    case .separated: return Color.blue
    case .intersecting: return Color.red
    }
}
