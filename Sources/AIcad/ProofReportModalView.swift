import SwiftUI
import AppKit

// MARK: - Huge zoomable window (~90% of the visible screen)

@MainActor
final class ProofReportWindowController: NSObject, NSWindowDelegate {
    static let shared = ProofReportWindowController()

    private var window: NSWindow?
    private var keyMonitor: Any?

    var isVisible: Bool { window?.isVisible ?? false }
    var windowFrame: NSRect? { window?.frame }

    private override init() { super.init() }

    static func targetFrame(on screen: NSScreen?) -> NSRect {
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = visible.width * 0.90
        let h = visible.height * 0.90
        return NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h)
    }

    func show() {
        let mainWindow = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0 !== window })
        let screen = mainWindow?.screen ?? NSScreen.main
        if window == nil {
            let win = NSWindow(
                contentRect: Self.targetFrame(on: screen),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "AIcad Proof & Inspection Viewer"
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 640, height: 420)
            win.delegate = self
            win.contentView = NSHostingView(rootView: ProofReportModalView(state: ProofModalState.shared))
            win.setFrameAutosaveName("AIcadProofReportWindow")
            window = win
        }
        guard let window else { return }
        window.setFrame(Self.targetFrame(on: screen ?? window.screen), display: true)
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.orderOut(nil)
        removeKeyMonitor()
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        ProofModalState.shared.isOpen = false
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            let state = ProofModalState.shared
            switch event.keyCode {
            case 53: // Esc
                state.close()
                return nil
            case 123: // Left
                state.step(-1)
                return nil
            case 124: // Right
                state.step(1)
                return nil
            default:
                break
            }
            guard mods.isEmpty || mods == .command else { return event }
            switch event.charactersIgnoringModifiers ?? "" {
            case "+", "=":
                state.zoom(.multiply(1.25))
                return nil
            case "-", "_":
                state.zoom(.multiply(0.8))
                return nil
            case "0":
                state.zoom(.fit)
                return nil
            case "1":
                state.zoom(.set(1.0))
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

// MARK: - Native zoom / pan canvas (NSScrollView magnification)

final class ProofZoomScrollView: NSScrollView {
    var onMagnificationChange: ((CGFloat) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        // Scroll wheel zooms around the cursor; drag pans.
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 3
        guard abs(delta) > 0.001 else { return }
        let factor = exp(delta * 0.01)
        let target = min(maxMagnification, max(minMagnification, magnification * factor))
        let point = contentView.convert(event.locationInWindow, from: nil)
        setMagnification(target, centeredAt: point)
        onMagnificationChange?(magnification)
    }

    override func magnify(with event: NSEvent) {
        super.magnify(with: event)
        onMagnificationChange?(magnification)
    }

    override func smartMagnify(with event: NSEvent) {
        super.smartMagnify(with: event)
        onMagnificationChange?(magnification)
    }
}

final class ProofPanImageView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDragged(with event: NSEvent) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        origin.x -= event.deltaX / scroll.magnification
        origin.y += event.deltaY / scroll.magnification
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.openHand.set()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

struct ProofZoomCanvas: NSViewRepresentable {
    var image: NSImage?
    /// Changes whenever the displayed page changes, so the view refits.
    var pageKey: String
    var command: ProofZoomCommand?
    var onZoom: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ProofZoomScrollView {
        let scroll = ProofZoomScrollView()
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.05
        scroll.maxMagnification = 16.0
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = NSColor(calibratedWhite: 0.07, alpha: 1)
        scroll.usesPredominantAxisScrolling = false

        let imageView = ProofPanImageView()
        imageView.imageScaling = .scaleAxesIndependently
        imageView.imageAlignment = .alignCenter
        imageView.wantsLayer = true
        imageView.layer?.magnificationFilter = .nearest
        scroll.documentView = imageView

        let coordinator = context.coordinator
        scroll.onMagnificationChange = { [weak coordinator] mag in
            coordinator?.report(mag)
        }
        coordinator.scroll = scroll
        coordinator.imageView = imageView
        coordinator.onZoom = onZoom
        return scroll
    }

    func updateNSView(_ scroll: ProofZoomScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onZoom = onZoom
        if coordinator.pageKey != pageKey || coordinator.image !== image {
            coordinator.pageKey = pageKey
            coordinator.image = image
            coordinator.setImage(image)
            DispatchQueue.main.async { coordinator.fit() }
        }
        if let command, coordinator.lastCommandID != command.id {
            coordinator.lastCommandID = command.id
            let kind = command.kind
            DispatchQueue.main.async { coordinator.apply(kind) }
        }
    }

    @MainActor
    final class Coordinator {
        weak var scroll: ProofZoomScrollView?
        weak var imageView: ProofPanImageView?
        var image: NSImage?
        var pageKey: String = ""
        var lastCommandID: UUID?
        var onZoom: ((Double) -> Void)?
        /// Magnification at which the image fits the visible area.
        var fitMagnification: CGFloat = 1

        func report(_ mag: CGFloat) {
            guard fitMagnification > 0 else { return }
            let pct = Double(mag / fitMagnification) * 100
            DispatchQueue.main.async { self.onZoom?(pct) }
        }

        func setImage(_ image: NSImage?) {
            guard let imageView else { return }
            imageView.image = image
            let size = Self.pixelSize(image)
            imageView.frame = NSRect(origin: .zero, size: size)
        }

        static func pixelSize(_ image: NSImage?) -> NSSize {
            guard let image else { return NSSize(width: 10, height: 10) }
            if let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                return NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            }
            return image.size
        }

        func fit() {
            guard let scroll, let imageView else { return }
            scroll.layoutSubtreeIfNeeded()
            let visible = scroll.contentView.bounds.size
            let doc = imageView.frame.size
            guard doc.width > 0, doc.height > 0, visible.width > 0, visible.height > 0 else { return }
            // contentView bounds are in magnified units; use the unmagnified clip size.
            let clipSize = scroll.contentSize
            let fit = min(clipSize.width / doc.width, clipSize.height / doc.height)
            fitMagnification = max(0.0001, fit)
            scroll.magnification = fitMagnification
            centerDocument()
            report(scroll.magnification)
        }

        func centerDocument() {
            guard let scroll, let imageView else { return }
            let clip = scroll.contentView
            let docSize = imageView.frame.size
            let visible = clip.bounds.size
            let origin = NSPoint(
                x: (docSize.width - visible.width) / 2,
                y: (docSize.height - visible.height) / 2
            )
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }

        func apply(_ kind: ProofZoomCommand.Kind) {
            guard let scroll else { return }
            switch kind {
            case .fit:
                fit()
                return
            case .set(let relative):
                scroll.magnification = min(scroll.maxMagnification, max(scroll.minMagnification, fitMagnification * CGFloat(relative)))
            case .multiply(let factor):
                scroll.magnification = min(scroll.maxMagnification, max(scroll.minMagnification, scroll.magnification * CGFloat(factor)))
            }
            centerDocument()
            report(scroll.magnification)
        }
    }
}

// MARK: - Modal content

struct ProofReportModalView: View {
    @ObservedObject var state: ProofModalState
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            if let content = state.content, let hole = content.hole(forPage: state.page) {
                holeMetricsBar(hole)
                Divider()
            }
            ProofZoomCanvas(
                image: image,
                pageKey: pageKey,
                command: state.zoomCommand,
                onZoom: { pct in state.zoomPercent = pct }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let content = state.content, content.kind == .holeReport {
                Divider()
                filmstrip(content)
            }
        }
        .background(Color(nsColor: NSColor(calibratedWhite: 0.10, alpha: 1)))
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onAppear { reloadImage() }
        .onChange(of: state.page) { _, _ in reloadImage() }
        .onChange(of: state.content) { _, _ in reloadImage() }
    }

    private var pageKey: String {
        "\(state.content?.title ?? "")#\(state.page)#\(state.content?.sheetPNG?.count ?? 0)"
    }

    private func reloadImage() {
        image = state.content?.image(forPage: state.page)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(state.content?.pageTitle(state.page) ?? "Proof Viewer")
                    .font(.title3.weight(.semibold))
                if let content = state.content, content.kind == .holeReport {
                    Text(content.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if let content = state.content, content.kind == .holeReport, content.holes.count > 0 {
                Button { state.step(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous (←)")
                Text("\(state.page + 1) / \(content.pageCount)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button { state.step(1) } label: { Image(systemName: "chevron.right") }
                    .help("Next (→)")
                Divider().frame(height: 20)
            }
            Button("Fit") { state.zoom(.fit) }
                .help("Fit to window (0)")
            Button("100%") { state.zoom(.set(1.0)) }
                .help("Fit size (1)")
            Button("200%") { state.zoom(.set(2.0)) }
            Button("400%") { state.zoom(.set(4.0)) }
            Button { state.zoom(.multiply(0.8)) } label: { Image(systemName: "minus.magnifyingglass") }
                .help("Zoom out (−)")
            Button { state.zoom(.multiply(1.25)) } label: { Image(systemName: "plus.magnifyingglass") }
                .help("Zoom in (+)")
            Text(String(format: "%.0f%%", state.zoomPercent))
                .font(.callout.monospacedDigit().weight(.semibold))
                .frame(minWidth: 56, alignment: .trailing)
            Divider().frame(height: 20)
            Button("Close") { state.close() }
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func holeMetricsBar(_ hole: ProofHoleEntry) -> some View {
        HStack(spacing: 14) {
            badge(hole.passed ? "PASS" : "FAIL", passed: hole.passed)
            Text("Hole #\(hole.index) · \(hole.label)")
                .font(.headline)
            Text(String(format: "⌀ %.2f mm", hole.diameterMm))
                .font(.callout.monospacedDigit())
            badge(String(format: "Light %@ %.0f%%", hole.daylightPassed ? "PASS" : "FAIL", hole.daylightPercent), passed: hole.daylightPassed)
            badge(String(format: "Bolt %@ · %@ · clearance %+.2f mm", hole.boltPassed ? "PASS" : "FAIL", hole.fastenerName, hole.boltClearanceMm), passed: hole.boltPassed)
            Spacer()
            Text("Left: Daylight Ray Test   ·   Right: 3D Bolt Insertion Test")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func badge(_ text: String, passed: Bool) -> some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(passed ? Color.green.opacity(0.75) : Color.red.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
    }

    private func filmstrip(_ content: ProofModalContent) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 8) {
                    filmItem(page: 0, title: "Full Sheet (All Holes)", thumb: content.sheetPNG.flatMap { NSImage(data: $0) }, passed: nil)
                    ForEach(Array(content.holes.enumerated()), id: \.offset) { i, hole in
                        filmItem(
                            page: i + 1,
                            title: "Hole #\(hole.index)",
                            thumb: hole.lightImagePath.flatMap { NSImage(contentsOfFile: $0) },
                            passed: hole.passed
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .onChange(of: state.page) { _, p in
                withAnimation { proxy.scrollTo(p, anchor: .center) }
            }
        }
        .frame(height: 118)
    }

    private func filmItem(page: Int, title: String, thumb: NSImage?, passed: Bool?) -> some View {
        let selected = state.page == page
        return Button {
            state.select(page: page)
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.black.opacity(0.35))
                    if let thumb {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                }
                .frame(width: 120, height: 76)
                HStack(spacing: 4) {
                    if let passed {
                        Image(systemName: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(passed ? .green : .red)
                    }
                    Text(title)
                        .font(.caption.weight(selected ? .semibold : .regular))
                }
            }
            .padding(4)
            .background(selected ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .id(page)
    }
}
