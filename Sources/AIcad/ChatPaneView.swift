import SwiftUI
import AppKit

struct ChatPaneView: View {
    @EnvironmentObject var store: CADStore
    @FocusState private var inputFocused: Bool

    private let starters = [
        "Phone stand with 60° tilt",
        "Parametric storage box with lid",
        "M4 mounting bracket"
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messageList
            if store.isSending || store.isRendering {
                ActivityPill(compact: false)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            if let error = store.chatError {
                banner(text: error, color: .red, actionTitle: nil, action: nil)
            }
            if let error = store.compileError {
                banner(text: error, color: .orange, actionTitle: "Ask AI to Fix") {
                    store.askGrokToFix()
                }
            }
            if store.awaitingConfirmation && !store.isBusy {
                HStack(spacing: 10) {
                    Text("Does this look right?")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    Button("Looks Good ✓") { store.confirmLooksGood() }
                        .buttonStyle(.borderedProminent)
                    Button("Undo & Adjust ↩") { store.undoAndAdjust() }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10))
            }
            Divider()
            composer
            Divider()
            codeDrawer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: .aicadFocusChat)) { _ in
            inputFocused = true
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI")
                    .font(.headline)
                Text(store.settings.model)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.isBusy {
                ActivityPill(compact: true)
            } else {
                Toggle("Visual Review", isOn: Binding(
                    get: { store.settings.autoVisualReview },
                    set: { store.settings.saveAutoVisualReview($0) }
                ))
                .toggleStyle(.checkbox)
                .help("After each new render, AI looks at a snapshot and may refine the model once")
                Button("Review Render") {
                    store.reviewRender()
                }
                .controlSize(.small)
                .disabled(store.mesh == nil)
                .help("Ask AI to inspect the current 3D render now")
                Button("Inspect Views") {
                    store.inspectViewsFromUI()
                }
                .controlSize(.small)
                .disabled(store.mesh == nil)
                .help("Capture Top, Bottom, Mating Seam, and Isometric inspection views into the chat")
                Button {
                    if store.lastFitTestReport != nil {
                        store.showFitTestDetailSheet = true
                    } else {
                        store.runFitTestFromUI()
                    }
                } label: {
                    if let r = store.lastFitTestReport {
                        HStack(spacing: 4) {
                            Image(systemName: r.overallPass ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(r.overallPass ? .green : .red)
                            Text(r.overallPass ? "Fit-Test \(r.passCount)/\(r.assertions.count)" : "Fit-Test \(r.failCount) FAIL")
                        }
                    } else {
                        Text("Fit-Test")
                    }
                }
                .controlSize(.small)
                .disabled(store.tabs.count < 3 && store.lastFitTestReport == nil)
                .help(store.lastFitTestReport != nil ? "View Fit-Test report details, re-run, or ask AI to fix" : "Run the GD&T Datum A/B/C Fit-Test Suite (flush mating, coaxial centering, virtual bolts & steel webs)")
                Button {
                    store.startHoleWizardFromUI()
                } label: {
                    if let hv = store.lastHoleVerification {
                        HStack(spacing: 4) {
                            Image(systemName: hv.overallPass ? "light.max" : "exclamationmark.circle.fill")
                                .foregroundStyle(hv.overallPass ? .green : .red)
                            Text("Holes \(hv.passCount)/\(hv.results.count)")
                        }
                    } else {
                        Text("Verify Holes")
                    }
                }
                .controlSize(.small)
                .disabled(store.tabs.count < 3)
                .help("Step through each detected hole [Yes]/[No], run Daylight Ray + 3D Bolt Insertion tests, and render close-up proof images")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if store.messages.isEmpty {
                        emptyState
                    }
                    ForEach(store.messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                    if store.isSending && (!store.liveReasoning.isEmpty || !store.liveReply.isEmpty) {
                        LiveStreamView()
                            .id("aicad-live-stream")
                    }
                }
                .padding(14)
            }
            .onChange(of: store.messages.count) { _, _ in
                if let last = store.messages.last {
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: store.liveReply.count + store.liveReasoning.count) { _, _ in
                if store.isSending {
                    proxy.scrollTo("aicad-live-stream", anchor: .bottom)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Describe the part you want")
                .font(.title3.weight(.semibold))
            Text("AI writes OpenSCAD, and AIcad renders it on the right. Follow-ups like “make it 5 mm taller” edit the current model.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(starters, id: \.self) { prompt in
                    Button(prompt) {
                        store.useStarter(prompt)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(.top, 8)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $store.draft)
                .font(.body)
                .focused($inputFocused)
                .frame(minHeight: 64, maxHeight: 120)
                .background(
                    ChatReturnKeyMonitor(
                        send: { store.sendDraft() }
                    )
                )
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                )


            HStack {
                Text("↩ to send · ⇧↩ newline")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Send") {
                    store.sendDraft()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(store.isSending || store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
    }

    private var codeDrawer: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    store.showCodeDrawer.toggle()
                }
            } label: {
                HStack {
                    Image(systemName: store.showCodeDrawer ? "chevron.down" : "chevron.right")
                    Text("OpenSCAD Code")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(store.project.scadCode.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if store.showCodeDrawer {
                TextEditor(text: $store.project.scadCode)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 160, maxHeight: 280)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor))
                    .onChange(of: store.project.scadCode) { _, _ in
                        store.project.isDirty = true
                    }
                HStack {
                    Spacer()
                    Button("Re-render") {
                        Task { await store.renderCurrent(); store.recordManualEditIfNeeded() }
                    }
                    .disabled(store.isRendering)
                }
                .padding(8)
            }
        }
    }

    private func banner(text: String, color: Color, actionTitle: String?, action: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(color)
            Text(text)
                .font(.caption)
                .textSelection(.enabled)
                .lineLimit(8)
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
                    .disabled(store.isSending)
            }
        }
        .padding(8)
        .background(color.opacity(0.12))
    }
}

/// Shows Grok's live thoughts and the reply as tokens stream in.

/// Handles Return only while the chat composer itself has keyboard focus.
private struct ChatReturnKeyMonitor: NSViewRepresentable {
    var send: () -> Void

    final class MonitorView: NSView {
        var send: (() -> Void)?
        var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event)
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func handle(_ event: NSEvent) -> NSEvent? {
            guard event.keyCode == 36 || event.keyCode == 76,
                  let window, event.window === window, window.attachedSheet == nil,
                  let textView = window.firstResponder as? NSTextView,
                  textView.isEditable, !isHiddenOrHasHiddenAncestor else { return event }

            // The padding around the editor is 6 points. Use the editor's scroll view
            // to distinguish this composer from the OpenSCAD code editor.
            let editor: NSView = textView.enclosingScrollView ?? textView
            let rect = editor.convert(editor.bounds, to: self)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            guard bounds.insetBy(dx: -8, dy: -8).contains(center) else { return event }

            // Let an input method confirm its composed text.
            if textView.hasMarkedText() { return event }

            let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if modifiers == .shift {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return nil
            }
            if modifiers.isEmpty || modifiers == .command {
                if !event.isARepeat { send?() }
                return nil
            }
            return event
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.send = send
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.send = send
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.removeMonitor()
    }
}

private struct LiveStreamView: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !store.liveReasoning.isEmpty {
                DisclosureGroup(isExpanded: $store.showThinking) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(store.liveReasoning)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("thinking-bottom")
                        }
                        .frame(maxHeight: 140)
                        .onChange(of: store.liveReasoning.count) { _, _ in
                            proxy.scrollTo("thinking-bottom", anchor: .bottom)
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(store.liveReply.isEmpty ? "Thinking…" : "Thoughts")
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            if !store.liveReply.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AI · writing…")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(store.liveReply)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

private struct MessageBubble: View {
    @EnvironmentObject var store: CADStore
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 4) {
                Text(message.role == .user ? "You" : "AI")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(message.text)
                    .font(.callout)
                    .textSelection(.enabled)
                if let png = message.imagePNG, let img = NSImage(data: png) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(alignment: .bottomTrailing) {
                            Label("Click to zoom", systemImage: "plus.magnifyingglass")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: Capsule())
                                .foregroundStyle(.white)
                                .padding(6)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            store.openProofModal(for: message)
                        }
                        .help("Open this image in the huge zoomable viewer")
                }
                if message.appliedCode {
                    Label("Model updated", systemImage: "cube")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            if message.role != .user { Spacer(minLength: 36) }
        }
    }

    private var background: Color {
        if message.isError { return Color.red.opacity(0.12) }
        if message.role == .user { return Color.accentColor.opacity(0.16) }
        return Color(nsColor: .controlBackgroundColor)
    }
}
