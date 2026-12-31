import SwiftUI
import AppKit

/// Clickable multiple-choice buttons shown inside an AI chat bubble.
struct QuestionButtonsView: View {
    @EnvironmentObject var store: CADStore
    let message: ChatMessage

    private var answered: Bool { message.selectedOption != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let prompt = message.questionPrompt, !prompt.isEmpty, prompt != message.text {
                Text(prompt)
                    .font(.callout.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(message.questionOptions ?? [], id: \.self) { option in
                let chosen = message.selectedOption == option
                Button {
                    store.answerQuestion(messageID: message.id, option: option)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen ? Color.white : Color.accentColor)
                        Text(option)
                            .font(.callout.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(chosen ? Color.accentColor : Color.accentColor.opacity(answered ? 0.05 : 0.12),
                                in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(chosen ? Color.white : (answered ? Color.secondary : Color.primary))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.accentColor.opacity(answered ? 0.15 : 0.45), lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(answered || store.isSending)
                .help(answered ? "Already answered" : "Send \"\(option)\" to AI")
            }
            if message.questionAllowsOther ?? true {
                if answered {
                    if let selected = message.selectedOption, !(message.questionOptions ?? []).contains(selected) {
                        Label("Other: \(selected)", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        store.beginOtherAnswer(messageID: message.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "pencil")
                            Text("Other…")
                                .font(.callout.weight(.medium))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSending)
                    .help("Type your own answer in the chat box")
                }
            }
            if let selected = message.selectedOption {
                Text("You answered: \(selected)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }
}

/// Inline confirmation banner at the top of a temporary Mockup tab's viewport.
struct MockupConfirmationBanner: View {
    @EnvironmentObject var store: CADStore
    @State private var showComments = false
    @State private var comments = ""
    @FocusState private var commentsFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("MOCKUP")
                    .font(.caption2.weight(.heavy))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange, in: Capsule())
                    .foregroundStyle(.white)
                Text("Is this right?")
                    .font(.headline)
                Spacer(minLength: 8)
                Button("Yes ✓") {
                    Task { await store.answerMockup(answer: .yes) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(store.isSending)
                Button("No ✗") {
                    Task { await store.answerMockup(answer: .no) }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(store.isSending)
                Button("Other comments…") {
                    showComments.toggle()
                    commentsFocused = showComments
                }
                .buttonStyle(.bordered)
                .disabled(store.isSending)
            }
            if showComments {
                HStack(spacing: 8) {
                    TextField("Tell AI what to change about this mockup…", text: $comments)
                        .textFieldStyle(.roundedBorder)
                        .focused($commentsFocused)
                        .onSubmit { sendComments() }
                    Button("Send") { sendComments() }
                        .buttonStyle(.borderedProminent)
                        .disabled(comments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isSending)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func sendComments() {
        let text = comments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        comments = ""
        showComments = false
        Task { await store.answerMockup(answer: .other, comments: text) }
    }
}

/// Sheet opened by View → Show OpenSCAD Code. Shows the current tab's code for reading, editing, and re-rendering.
struct OpenSCADCodeSheet: View {
    @EnvironmentObject var store: CADStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("OpenSCAD Code — \(store.activeTabName)")
                    .font(.headline)
                Spacer()
                Text("\(store.project.scadCode.split(separator: "\n", omittingEmptySubsequences: false).count) lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextEditor(text: Binding(get: { store.project.scadCode }, set: { store.editSCADCode($0) }))
                .background(UndoEditorMarker(kind: .code))
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                .onChange(of: store.project.scadCode) { _, _ in
                    store.project.isDirty = true
                }
            if let error = store.compileError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .lineLimit(6)
            }
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.project.scadCode, forType: .string)
                }
                Spacer()
                Button("Apply & Re-render") {
                    Task { await store.rerenderAndRecordManualEdit() }
                }
                .disabled(store.isRendering)
                Button("Done") {
                    store.showOpenSCADCode = false
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(minWidth: 720, idealWidth: 820, minHeight: 520, idealHeight: 640)
    }
}
