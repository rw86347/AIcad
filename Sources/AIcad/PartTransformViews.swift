import SwiftUI
import AppKit

private struct PillButton: View {
    var title: String
    var active: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? Color.cyan.opacity(0.4) : Color.primary.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Compact Move / Rotate / Resize controls inside the selected-part HUD.
struct PartTransformControls: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        let t = store.selectedPartTransform
        let mode = store.partTransformMode
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 4) {
                Text("Transform")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 58, alignment: .leading)
                ForEach(PartTransformMode.allCases, id: \.self) { m in
                    PillButton(title: m.title, active: mode == m) {
                        store.setPartTransformMode(m)
                        AIcadSCNView.focusOverlayViewport()
                    }
                    .help(Self.modeHelp(m))
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 4) {
                Text("Axis")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 58, alignment: .leading)
                if mode == .slide {
                    ForEach(PartAxis.allCases, id: \.self) { axis in
                        PillButton(title: axis.title, active: store.partTransformAxis == axis) {
                            store.setPartTransformAxis(axis)
                            AIcadSCNView.focusOverlayViewport()
                        }
                    }
                } else if mode == .rotate {
                    ForEach(PartAxis.allCases, id: \.self) { axis in
                        PillButton(title: axis.title, active: store.partTransformAxis == axis) {
                            store.setPartTransformAxis(axis)
                            AIcadSCNView.focusOverlayViewport()
                        }
                    }
                    Spacer(minLength: 4)
                    Button("-90°") { store.rotateSelectedPart(degrees: -90) }
                        .controlSize(.small)
                    Button("+90°") { store.rotateSelectedPart(degrees: 90) }
                        .controlSize(.small)
                } else {
                    Button("-10%") { store.resizeSelectedPart(factor: 1 / 1.10) }
                        .controlSize(.small)
                    Button("+10%") { store.resizeSelectedPart(factor: 1.10) }
                        .controlSize(.small)
                    Text(String(format: "%.3f×", t.scale))
                        .font(.system(.caption, design: .monospaced))
                }
                Spacer(minLength: 0)
            }
            Text(t.readout)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(t.isIdentity ? Color.secondary : Color.cyan)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(hint(mode))
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if !t.isIdentity {
                HStack(spacing: 6) {
                    Button("Apply to Code ✓") {
                        Task { await store.applySelectedPartTransform() }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .help("Write this move/rotate/resize into the OpenSCAD code (undoable with ⌘Z)")
                    Button("Reset Transform") {
                        store.resetSelectedPartTransform()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Undo the pending move/rotate/resize (keeps opacity and color)")
                    Spacer(minLength: 0)
                }
            }
        }
    }

    static func modeHelp(_ m: PartTransformMode) -> String {
        switch m {
        case .slide: return "Slide with arrow keys (M)"
        case .rotate: return "Rotate with arrow keys (R)"
        case .resize: return "Resize with arrow keys (S)"
        }
    }

    private func hint(_ mode: PartTransformMode) -> String {
        switch mode {
        case .slide: return "Drag part or arrows · PgUp/PgDn = Z · 1 mm (⇧ 5, ⌥ 0.2, ⌘ 0.1) · M/R/S mode · X/Y/Z/F axis"
        case .rotate: return "Drag part or ←/→ · 5° (⇧ 15°, ⌥ 1°, ⌘ 90°) · [ ] = ∓90° · X/Y/Z/Free axis"
        case .resize: return "Drag part or ↑/→/+ grow · ↓/←/- shrink · 5% (⇧ 10%, ⌥ 1%, ⌘ 0.5%) around part center"
        }
    }
}

/// Side strip listing assembly parts with eye Hide/Show toggles. Stays clickable during laser-dot placement.
struct PartsVisibilityPanel: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        let parts = store.viewportParts
        if parts.count >= 2, store.activeDrawing2D == nil {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Parts")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if store.anyPartHidden {
                        Button("Show All") { store.showAllParts() }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                    }
                }
                ForEach(parts) { part in
                    let hidden = store.isPartHidden(part.id)
                    HStack(spacing: 6) {
                        Button {
                            store.togglePartHidden(id: part.id)
                        } label: {
                            Image(systemName: hidden ? "eye.slash" : "eye")
                                .foregroundStyle(hidden ? Color.secondary : Color.cyan)
                                .frame(width: 18)
                        }
                        .buttonStyle(.plain)
                        .help(hidden ? "Show \(part.name)" : "Hide \(part.name) (laser-dot clicks pass through hidden parts)")
                        Button {
                            store.selectViewportPart(id: part.id)
                        } label: {
                            Text(part.name)
                                .font(.caption)
                                .strikethrough(hidden)
                                .foregroundStyle(hidden ? Color.secondary : (part.id == store.selectedPartID ? Color.cyan : Color.primary))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 0)
                    }
                }
                if store.isPinModeActive {
                    Text("Hidden parts let laser clicks reach the part behind.")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(8)
            .frame(width: 170)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.15), lineWidth: 1))
            .shadow(radius: 4, y: 2)
        }
    }
}
