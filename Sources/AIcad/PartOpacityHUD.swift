import SwiftUI
import AppKit

/// Compact floating card shown when a part is clicked in an assembly or overlay view.
struct PartOpacityHUD: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        if let selected = store.selectedViewportPart {
            let parts = store.viewportParts
            let alpha = store.partOpacity(for: selected.id)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "circle.lefthalf.filled")
                        .foregroundStyle(.cyan)
                    Text("Selected Part")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button {
                        store.selectViewportPart(id: nil)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.plain)
                    .help("Close (keeps each part's opacity and color)")
                }

                HStack(spacing: 6) {
                    Text(selected.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if parts.count > 1 {
                        Menu {
                            ForEach(parts) { part in
                                Button {
                                    store.selectViewportPart(id: part.id)
                                } label: {
                                    let pct = Int((store.partOpacity(for: part.id) * 100).rounded())
                                    Text(part.id == selected.id ? "✓ \(part.name) (\(pct)%)" : "\(part.name) (\(pct)%)")
                                }
                            }
                        } label: {
                            Image(systemName: "chevron.down.circle")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Pick another part, even one hidden inside")
                    }
                    Spacer(minLength: 4)
                    Text("\(Int((alpha * 100).rounded()))%")
                        .font(.system(.callout, design: .monospaced).weight(.semibold))
                        .frame(minWidth: 44, alignment: .trailing)
                }

                if parts.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(parts) { part in
                                let pct = Int((store.partOpacity(for: part.id) * 100).rounded())
                                Button {
                                    store.selectViewportPart(id: part.id)
                                } label: {
                                    Text(pct < 100 ? "\(part.name) · \(pct)%" : part.name)
                                        .font(.caption)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(part.id == selected.id ? Color.cyan.opacity(0.35) : Color.primary.opacity(0.08), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                HStack(spacing: 8) {
                    Text("Opacity")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { store.partOpacity(for: selected.id) },
                            set: { store.setPartOpacity(id: selected.id, alpha: $0) }
                        ),
                        in: PartOpacity.minimum...PartOpacity.maximum
                    )
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    ForEach([1.0, 0.35, 0.15], id: \.self) { preset in
                        Button("\(Int(preset * 100))%") {
                            store.setPartOpacity(id: selected.id, alpha: preset)
                        }
                        .controlSize(.small)
                        .buttonStyle(.bordered)
                    }
                    Spacer(minLength: 4)
                    Button("Reset All") {
                        store.resetAllPartOpacities()
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Restore every part to 100% opacity and its original color")
                }

                HStack(spacing: 6) {
                    Text("Color")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 48, alignment: .leading)
                    ForEach(Array(PartPalette.defaults.prefix(6).enumerated()), id: \.offset) { _, swatch in
                        Button {
                            store.setPartColor(id: selected.id, rgb: swatch.rgb)
                        } label: {
                            Circle()
                                .fill(Color(.sRGB, red: swatch.rgb[0], green: swatch.rgb[1], blue: swatch.rgb[2]))
                                .frame(width: 18, height: 18)
                                .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help(swatch.name)
                    }
                    ColorPicker(
                        "",
                        selection: Binding(
                            get: {
                                let rgb = store.partColorRGB(for: selected.id)
                                return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
                            },
                            set: { newColor in
                                let ns = NSColor(newColor).usingColorSpace(.sRGB) ?? NSColor(newColor)
                                store.setPartColor(id: selected.id, rgb: [Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent)])
                            }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .frame(width: 32)
                    .help("Choose any color for this part")
                    Spacer(minLength: 0)
                }

                PartTransformControls()
                    .environmentObject(store)
            }
            .padding(10)
            .frame(width: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.55), lineWidth: 1))
            .shadow(radius: 6, y: 2)
        }
    }
}
