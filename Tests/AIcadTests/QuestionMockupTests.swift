import XCTest
@testable import AIcad

@MainActor
final class QuestionMockupTests: XCTestCase {
    private var directory: URL!
    private var store: CADStore!
    private var previous: CADStore?

    override func setUp() async throws {
        previous = CADStore.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-qm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = CADStore()
        store.project.fileURL = directory.appendingPathComponent("project.scad")
        store.project.scadCode = "cube(5);\n"
    }

    override func tearDown() async throws {
        CADStore.shared = previous
        store = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func block(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        return tick + "aicad-action\n" + String(decoding: data, as: UTF8.self) + "\n" + tick
    }

    // MARK: ask_question

    func testAskQuestionParsesOptionsAndAllowOther() throws {
        let reply = "How should the plate fasten?\n" + (try block([
            "action": "ask_question",
            "prompt": "How should the plate fasten?",
            "options": ["Tapped holes", "Through-bolts with nuts", "Counterbored screws", "Tapped holes"],
            "allowOther": true
        ]))
        let action = try XCTUnwrap(AIcadActionParser.parse(from: reply).first)
        XCTAssertEqual(action.action, "ask_question")
        XCTAssertEqual(action.prompt, "How should the plate fasten?")
        XCTAssertEqual(action.options, ["Tapped holes", "Through-bolts with nuts", "Counterbored screws"])
        XCTAssertEqual(action.allowOther, true)

        let plain = try XCTUnwrap(AIcadActionParser.parse(from: try block(["action": "ask_question"])).first)
        XCTAssertNil(plain.options)
    }

    func testQuestionButtonsAttachAndSelectionIsRecordedOnce() throws {
        store.messages = [
            ChatMessage(role: .user, text: "Make an adapter plate"),
            ChatMessage(role: .assistant, text: "Which fastener style?")
        ]
        let reply = "Which fastener style?\n" + (try block([
            "action": "ask_question", "prompt": "Which fastener style?",
            "options": ["Tapped", "Through-bolt"], "allowOther": false
        ]))
        store.attachQuestionButtons(from: reply, originTabID: store.activeTabID)
        let question = try XCTUnwrap(store.messages.last)
        XCTAssertTrue(question.hasQuestionButtons)
        XCTAssertEqual(question.questionOptions, ["Tapped", "Through-bolt"])
        XCTAssertEqual(question.questionAllowsOther, false)
        XCTAssertNil(question.selectedOption)
        XCTAssertEqual(store.latestUnansweredQuestion?.id, question.id)

        XCTAssertTrue(store.answerQuestion(messageID: question.id, option: "Tapped", sendToAI: false))
        XCTAssertEqual(store.questionMessage(id: question.id)?.selectedOption, "Tapped")
        // A second click on an answered question is ignored.
        XCTAssertFalse(store.answerQuestion(messageID: question.id, option: "Through-bolt", sendToAI: false))
        XCTAssertEqual(store.questionMessage(id: question.id)?.selectedOption, "Tapped")
        XCTAssertNil(store.latestUnansweredQuestion)
        // The active tab keeps the selection for saving with the project.
        XCTAssertEqual(store.tabs.first(where: { $0.id == store.activeTabID })?.messages.last?.selectedOption, "Tapped")
    }

    func testOtherAnswerFromComposerMarksQuestion() throws {
        store.messages = [ChatMessage(role: .assistant, text: "Pick one")]
        let reply = try block(["action": "ask_question", "prompt": "Pick one", "options": ["A", "B"], "allowOther": true])
        store.attachQuestionButtons(from: reply, originTabID: store.activeTabID)
        let id = try XCTUnwrap(store.messages.last?.id)
        store.beginOtherAnswer(messageID: id)
        XCTAssertEqual(store.pendingOtherQuestionID, id)
        store.noteOtherAnswerIfPending("Use M8 dowels")
        XCTAssertEqual(store.questionMessage(id: id)?.selectedOption, "Use M8 dowels")
        XCTAssertNil(store.pendingOtherQuestionID)
    }

    func testQuestionFieldsSurviveSaveAndLoad() throws {
        var m = ChatMessage(role: .assistant, text: "Q", questionPrompt: "Q?", questionOptions: ["A", "B"], questionAllowsOther: true)
        m.selectedOption = "B"
        let data = try JSONEncoder().encode(m)
        let back = try JSONDecoder().decode(ChatMessage.self, from: data)
        XCTAssertEqual(back.questionOptions, ["A", "B"])
        XCTAssertEqual(back.selectedOption, "B")
        // Older saved chats without question fields still decode.
        let legacy = #"{"id":"\#(UUID().uuidString)","role":"assistant","text":"hi","date":0,"isError":false,"appliedCode":false}"#
        let old = try JSONDecoder().decode(ChatMessage.self, from: Data(legacy.utf8))
        XCTAssertFalse(old.hasQuestionButtons)
    }

    // MARK: Mockups

    func testCreateMockupActionOpensBadgedTemporaryTab() async throws {
        let reply = "Here is a mockup.\n" + (try block([
            "action": "create_mockup", "name": "Mockup Orientation", "scad": "cube([10, 10, 2]);", "select": true
        ]))
        let parsed = try XCTUnwrap(AIcadActionParser.parse(from: reply).first)
        XCTAssertEqual(parsed.action, "create_mockup")
        XCTAssertEqual(parsed.isMockup, true)
        await store.executeTabActions(in: reply, postMessage: false)
        let tab = try XCTUnwrap(store.tabs.first(where: { $0.name == "Mockup Orientation" }))
        XCTAssertTrue(tab.isMockup)
        XCTAssertEqual(store.activeTabID, tab.id)
        XCTAssertTrue(store.activeTabIsMockup)
    }

    func testCreateTabWithIsMockupFlagAndYesPromotesIt() async throws {
        let reply = try block(["action": "create_tab", "name": "Mockup Layout", "scad": "cylinder(d = 20, h = 3);", "isMockup": true])
        await store.executeTabActions(in: reply, postMessage: false)
        let tab = try XCTUnwrap(store.tabs.first(where: { $0.name == "Mockup Layout" }))
        XCTAssertTrue(tab.isMockup)
        let ok = await store.answerMockup(tabID: tab.id, answer: .yes, sendToAI: false)
        XCTAssertTrue(ok)
        XCTAssertTrue(store.tabs.contains(where: { $0.id == tab.id }))
        XCTAssertEqual(store.tabs.first(where: { $0.id == tab.id })?.isMockup, false)
        XCTAssertEqual(store.messages.last?.role, .user)
        XCTAssertTrue(store.messages.last?.text.contains("Yes") ?? false)
    }

    func testMockupNoRemovesTemporaryTabAndOtherSendsComments() async throws {
        await store.executeTabActions(in: try block(["action": "create_mockup", "name": "Mockup A", "scad": "cube(3);"]), postMessage: false)
        let a = try XCTUnwrap(store.tabs.first(where: { $0.name == "Mockup A" }))
        let countBefore = store.tabs.count
        let rejected = await store.answerMockup(tabID: a.id, answer: .no, sendToAI: false)
        XCTAssertTrue(rejected)
        XCTAssertFalse(store.tabs.contains(where: { $0.id == a.id }))
        XCTAssertEqual(store.tabs.count, countBefore - 1)
        XCTAssertTrue(store.messages.last?.text.contains("No") ?? false)

        await store.executeTabActions(in: try block(["action": "create_mockup", "name": "Mockup B", "scad": "cube(4);"]), postMessage: false)
        let b = try XCTUnwrap(store.tabs.first(where: { $0.name == "Mockup B" }))
        let commented = await store.answerMockup(tabID: b.id, answer: .other, comments: "Rotate it 90 degrees", sendToAI: false)
        XCTAssertTrue(commented)
        XCTAssertEqual(store.tabs.first(where: { $0.id == b.id })?.isMockup, true)
        XCTAssertTrue(store.messages.last?.text.contains("Rotate it 90 degrees") ?? false)

        // A normal tab is not a mockup and cannot be answered as one.
        let main = try XCTUnwrap(store.tabs.first(where: { !$0.isMockup }))
        let notMockup = await store.answerMockup(tabID: main.id, answer: .yes, sendToAI: false)
        XCTAssertFalse(notMockup)
    }

    func testMockupFlagSurvivesTabEncoding() throws {
        var tab = ProjectTab(name: "Mockup", slug: "mockup")
        tab.isMockup = true
        let back = try JSONDecoder().decode(ProjectTab.self, from: try JSONEncoder().encode(tab))
        XCTAssertTrue(back.isMockup)
    }

    // MARK: Hidden OpenSCAD code

    func testOpenSCADCodeIsHiddenFromMainWindowByDefault() {
        XCTAssertFalse(AIcadUILayout.showsOpenSCADCodeInMainWindow)
        XCTAssertFalse(store.showOpenSCADCode)
        XCTAssertFalse(store.showCodeDrawer)
    }

    func testSystemPromptTeachesMultipleChoiceAndMockups() {
        XCTAssertTrue(GrokService.systemPrompt.contains("MULTIPLE-CHOICE BUTTONS"))
        XCTAssertTrue(GrokService.systemPrompt.contains("\"isMockup\": true") || GrokService.systemPrompt.contains("isMockup"))
    }
}
