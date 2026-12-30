import Foundation
import AppKit

/// Layout flags shared by the views and unit tests.
enum AIcadUILayout {
    /// The OpenSCAD code editor is never shown inside the main window; it lives in
    /// the sheet opened by View → Show OpenSCAD Code (⌥⌘C).
    static let showsOpenSCADCodeInMainWindow = false
}

extension CADStore {
    /// create_tab, or create_mockup (a temporary mockup tab).
    static func isTabCreationAction(_ action: AIcadAction) -> Bool {
        action.action == "create_tab" || action.action == "create_mockup"
    }

    // MARK: - Multiple-choice questions

    /// Attaches the buttons of an AI ask_question action (with options) to the assistant
    /// message that the reply produced on the originating tab.
    func attachQuestionButtons(from replyText: String, originTabID: UUID) {
        let actions = AIcadActionParser.parse(from: replyText)
        guard let question = actions.last(where: { $0.action == "ask_question" }),
              let options = question.options, !options.isEmpty else { return }
        flushActiveTab()
        let prompt = AIcadAction.cleaned(question.prompt) ?? AIcadAction.cleaned(question.label)
        let allowOther = question.allowOther ?? true

        func apply(_ message: inout ChatMessage) {
            message.questionPrompt = prompt
            message.questionOptions = options
            message.questionAllowsOther = allowOther
            message.selectedOption = nil
        }

        if originTabID == activeTabID {
            if let i = messages.lastIndex(where: { $0.role == .assistant && !$0.isError }) {
                apply(&messages[i])
            } else {
                messages.append(ChatMessage(role: .assistant, text: prompt ?? "Please choose an option:"))
                apply(&messages[messages.count - 1])
            }
            if let t = tabs.firstIndex(where: { $0.id == originTabID }) { tabs[t].messages = messages }
        } else if let t = tabs.firstIndex(where: { $0.id == originTabID }) {
            if let i = tabs[t].messages.lastIndex(where: { $0.role == .assistant && !$0.isError }) {
                apply(&tabs[t].messages[i])
            } else {
                var m = ChatMessage(role: .assistant, text: prompt ?? "Please choose an option:")
                apply(&m)
                tabs[t].messages.append(m)
            }
        }
        awaitingConfirmation = false
        statusText = "AI is asking a question — click an answer"
    }

    /// Finds a question message by id across the active chat and all tabs.
    func questionMessage(id: UUID) -> ChatMessage? {
        if let m = messages.first(where: { $0.id == id }) { return m }
        for tab in tabs {
            if let m = tab.messages.first(where: { $0.id == id }) { return m }
        }
        return nil
    }

    /// The most recent unanswered multiple-choice question in the active chat.
    var latestUnansweredQuestion: ChatMessage? {
        messages.last(where: { $0.hasQuestionButtons && $0.selectedOption == nil })
    }

    private func setSelectedOption(_ option: String, messageID: UUID) {
        if let i = messages.firstIndex(where: { $0.id == messageID }) {
            messages[i].selectedOption = option
        }
        flushActiveTab()
        for t in tabs.indices {
            if let i = tabs[t].messages.firstIndex(where: { $0.id == messageID }) {
                tabs[t].messages[i].selectedOption = option
            }
        }
        if let tab = tabs.first(where: { $0.id == activeTabID }) { messages = tab.messages }
    }

    /// Records the user's choice on the question message and sends it to AI as the user's reply.
    /// Returns false when the message is not an open question or AI is busy.
    @discardableResult
    func answerQuestion(messageID: UUID?, option: String, sendToAI: Bool = true) -> Bool {
        let trimmed = option.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let target: ChatMessage?
        if let messageID {
            target = questionMessage(id: messageID)
        } else {
            target = latestUnansweredQuestion
        }
        guard let message = target, message.hasQuestionButtons else { return false }
        guard message.selectedOption == nil else { return false }
        if sendToAI && isSending { return false }
        setSelectedOption(trimmed, messageID: message.id)
        guard sendToAI else {
            statusText = "Answered: \(trimmed)"
            return true
        }
        let promptText = message.questionPrompt.map { "\($0) → " } ?? ""
        messages.append(ChatMessage(role: .user, text: "\(promptText)\(trimmed)"))
        flushActiveTab()
        statusText = "Sent answer to AI: \(trimmed)"
        Task { await askGrok() }
        return true
    }

    /// "Other…" on a question: focus the composer so the user can type a custom answer.
    func beginOtherAnswer(messageID: UUID) {
        pendingOtherQuestionID = messageID
        statusText = "Type your own answer and press ↩"
        NotificationCenter.default.post(name: .aicadFocusChat, object: nil)
    }

    /// Called by sendDraft: if the user is answering a question with "Other…", mark it answered.
    func noteOtherAnswerIfPending(_ text: String) {
        guard let id = pendingOtherQuestionID else { return }
        pendingOtherQuestionID = nil
        if let m = questionMessage(id: id), m.selectedOption == nil {
            setSelectedOption(text, messageID: id)
        }
    }

    // MARK: - Temporary mockup tabs

    var activeTabIsMockup: Bool {
        tabs.first(where: { $0.id == activeTabID })?.isMockup ?? false
    }

    /// Marks tabs created by mockup actions. Called from executeTabActions.
    func markMockup(tabID: UUID, isMockup: Bool) {
        guard let i = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[i].isMockup = isMockup
    }

    enum MockupAnswer: String {
        case yes, no, other
    }

    /// Handles the "Is this right?" banner on a temporary mockup tab.
    /// - yes: promotes the mockup to a normal tab and tells AI it was approved.
    /// - no: removes the temporary mockup tab and asks AI to revise.
    /// - other: sends the typed comments to AI (mockup stays until AI revises it).
    @discardableResult
    func answerMockup(tabID: UUID? = nil, answer: MockupAnswer, comments: String? = nil, sendToAI: Bool = true) async -> Bool {
        flushActiveTab()
        let id = tabID ?? activeTabID
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isMockup else { return false }
        if sendToAI && isSending { return false }
        let name = tabs[index].name
        let note = comments?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var reply: String

        switch answer {
        case .yes:
            tabs[index].isMockup = false
            reply = "Mockup \"\(name)\": Yes ✓ — this is right. Keep it as a normal tab and continue."
            if !note.isEmpty { reply += " Comments: \(note)" }
            statusText = "Mockup \(name) approved"
        case .no:
            if tabs.count > 1 {
                let wasActive = activeTabID == id
                tabs.remove(at: index)
                tabRuntime[id] = nil
                partsRevision += 1
                if wasActive {
                    let next = tabs[min(index, tabs.count - 1)]
                    activeTabID = next.id
                    loadActiveTab()
                }
                writePartModules()
                if wasActive { await renderCurrent() }
            } else {
                tabs[index].isMockup = false
            }
            project.isDirty = true
            reply = "Mockup \"\(name)\": No ✗ — this is not right. Please revise the mockup."
            if !note.isEmpty { reply += " Comments: \(note)" }
            statusText = "Mockup \(name) rejected"
        case .other:
            guard !note.isEmpty else {
                mockupCommentTabID = id
                statusText = "Type your comments about the mockup and press ↩"
                NotificationCenter.default.post(name: .aicadFocusChat, object: nil)
                return true
            }
            reply = "Mockup \"\(name)\" — comments: \(note)"
            statusText = "Sent mockup comments to AI"
        }

        mockupCommentTabID = nil
        messages.append(ChatMessage(role: .user, text: reply))
        flushActiveTab()
        if sendToAI {
            await askGrok()
        }
        return true
    }

    /// Called by sendDraft: comments typed after "Other comments…" go to the mockup as feedback.
    func consumeMockupCommentIfPending(_ text: String) -> Bool {
        guard let id = mockupCommentTabID else { return false }
        mockupCommentTabID = nil
        guard tabs.contains(where: { $0.id == id && $0.isMockup }) else { return false }
        Task { await answerMockup(tabID: id, answer: .other, comments: text, sendToAI: true) }
        return true
    }
}
