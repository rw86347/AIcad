import SwiftUI
import AppKit

/// Classic green-on-black interactive 2D AutoCAD Drawing viewport shown when a 2D Drawing tab is active.
struct Drawing2DViewportView: View {
    @EnvironmentObject var store: CADStore
    let doc: Drawing2DDocument
    let pngData: Data?

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            GeometryReader { geo in
                if let pngData, let nsImage = NSImage(data: pngData) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(scale)
                        .offset(offset)
                        .contentShape(Rectangle())
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    scale = max(0.5, min(10.0, lastScale * value))
                                }
                                .onEnded { _ in lastScale = scale }
                        )
                        .simultaneousGesture(
                            DragGesture()
                                .onChanged { value in
                                    offset = CGSize(
                                        width: lastOffset.width + value.translation.width,
                                        height: lastOffset.height + value.translation.height
                                    )
                                }
                                .onEnded { _ in lastOffset = offset }
                        )
                        .onTapGesture(count: 2) {
                            openZoomModal()
                        }
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 40))
                            .foregroundStyle(.green)
                        Text("Rendering 2D AutoCAD Drawing…")
                            .foregroundStyle(.green)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }

            // Top HUD bar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.3x3.topleft.filled")
                        .foregroundStyle(.green)
                    Text("2D WIRE-EDM")
                        .font(.caption.weight(.bold).monospaced())
                        .foregroundStyle(.green)
                    Text(doc.summaryLine)
                        .font(.caption.monospaced())
                        .foregroundStyle(.cyan)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.5), lineWidth: 1))

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        scale = max(0.5, scale * 0.8); lastScale = scale
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .help("Zoom Out")

                    Button {
                        scale = 1.0; lastScale = 1.0; offset = .zero; lastOffset = .zero
                    } label: {
                        Text("\(Int((scale * 100).rounded()))%")
                            .font(.caption.monospaced())
                    }
                    .help("Reset Zoom")

                    Button {
                        scale = min(10.0, scale * 1.25); lastScale = scale
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .help("Zoom In")

                    Divider().frame(height: 16)

                    Button {
                        openZoomModal()
                    } label: {
                        Label("Zoom Full Screen", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Open 2D drawing in huge zoomable viewer (double-click drawing)")

                    Button {
                        store.exportWireEDMDXFFromUI()
                    } label: {
                        Label("Export Wire-EDM (.dxf)", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .help("Export clean AutoCAD R2000 wire-EDM .dxf file in millimeters")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(6)
                .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.green.opacity(0.4), lineWidth: 1))
            }
            .padding(12)
        }
    }

    private func openZoomModal() {
        guard let pngData else { return }
        store.openProofModal(imagePNG: pngData, title: "\(doc.title) — 2D Wire-EDM Profile")
    }
}
