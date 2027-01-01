import XCTest
import AppKit
import SwiftUI
import simd
@testable import AIcad

@MainActor
final class UndoRedoTests: XCTestCase {
    private var directory: URL!
    private var store: CADStore!
    private var previous: CADStore?
    private var suite: String!
    private var window: NSWindow?

    private let initial = "cube([5, 6, 7]);\n"

    override func setUp() async throws {
        previous = CADStore.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-undo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "aicad-undo-test-\(UUID().uuidString)"
        store = CADStore()
        store.useRecentProjectStore(RecentProjectsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        store.project.fileURL = directory.appendingPathComponent("project.scad")
        store.project.scadCode = initial
        store.pushHistory("Initial")
    }

    override func tearDown() async throws {
        await store.historyRenderTask?.value
        window?.contentView = nil
        window = nil
        CADStore.shared = previous
        store = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    func testMultiStepUndoRedoAndBranchTruncation() async {
        let ai = "sphere(8);\n"
        let external = "cube(12);\n"
        let branch = "cylinder(h: 4, r: 2);\n"

        await store.applyAICode(ai, summary: "AI updated the model", to: store.activeTabID)
        store.editSCADCode("cube(10);\n")
        store.applyExternalSCAD(external)

        store.undo()
        XCTAssertEqual(store.project.scadCode, "cube(10);\n")
        store.undo()
        XCTAssertEqual(store.project.scadCode, ai)
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
        XCTAssertFalse(store.canUndo)

        store.redo()
        XCTAssertEqual(store.project.scadCode, ai)
        store.redo()
        XCTAssertEqual(store.project.scadCode, "cube(10);\n")
        store.redo()
        XCTAssertEqual(store.project.scadCode, external)
        XCTAssertFalse(store.canRedo)

        store.undo()
        store.undo()
        store.editSCADCode(branch)
        XCTAssertEqual(store.history.entries.map(\.scadCode), [initial, ai, branch])
        XCTAssertFalse(store.canRedo)
        store.redo()
        XCTAssertEqual(store.project.scadCode, branch)

        store.jumpToHistory(0)
        XCTAssertEqual(store.project.scadCode, initial)
        store.jumpToHistory(2)
        XCTAssertEqual(store.project.scadCode, branch)
    }

    func testFirstEditInNewProjectAndNewTabCanBeUndone() async {
        store.newProject()
        store.project.fileURL = directory.appendingPathComponent("new.scad")
        store.editSCADCode("cube(3);\n")
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, "")
        store.redo()
        XCTAssertEqual(store.project.scadCode, "cube(3);\n")

        let tab = store.addTab(name: "Second")
        store.editSCADCode("sphere(2);\n")
        XCTAssertEqual(store.activeTabID, tab.id)
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, "")
    }

    func testManualTypingCoalescesAndInvalidCodeCanBeUndone() {
        store.editSCADCode("cube(")
        store.editSCADCode("cube(2")
        store.editSCADCode("cube(20);")
        XCTAssertEqual(store.history.entries.count, 2)
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
        store.redo()
        XCTAssertEqual(store.project.scadCode, "cube(20);")

        store.editSCADCode("cube(20);\nbroken(")
        store.compileError = "Invalid code"
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, "cube(20);")
    }

    func testUnrecordedEditIsCapturedByUndoAndRedo() {
        store.project.scadCode = "cube(9);\n"
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
        store.redo()
        XCTAssertEqual(store.project.scadCode, "cube(9);\n")

        store.undo()
        store.project.scadCode = "sphere(4);\n"
        store.redo()
        XCTAssertEqual(store.project.scadCode, "sphere(4);\n")
        XCTAssertFalse(store.canRedo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
    }

    func testUndoRerendersRestoredGeometry() async throws {
        guard store.settings.resolvedOpenSCADPath != nil else { throw XCTSkip("OpenSCAD not installed") }
        await store.renderCurrent()
        XCTAssertEqual(try XCTUnwrap(store.stats).sizeX, 5, accuracy: 0.01)

        store.applyExternalSCAD("cube([15, 6, 7]);\n")
        await store.renderCurrent()
        XCTAssertEqual(try XCTUnwrap(store.stats).sizeX, 15, accuracy: 0.01)

        store.undo()
        await store.historyRenderTask?.value
        XCTAssertEqual(try XCTUnwrap(store.stats).sizeX, 5, accuracy: 0.01)
        XCTAssertFalse(store.isRendering)

        store.redo()
        // Starting another render before undoing must not leave the newer geometry on screen.
        await store.historyRenderTask?.value
        XCTAssertEqual(try XCTUnwrap(store.stats).sizeX, 15, accuracy: 0.01)

        let stale = Task { @MainActor in await self.store.renderCurrent() }
        await Task.yield()
        store.undo()
        await stale.value
        await store.historyRenderTask?.value
        XCTAssertEqual(store.project.scadCode, initial)
        XCTAssertEqual(try XCTUnwrap(store.stats).sizeX, 5, accuracy: 0.01)
    }

    func testAppearanceVisibilityAndPendingTransformsRestore() async {
        store.selectedPartID = "model"
        store.setPartOpacity(id: "model", alpha: 0.7)
        store.setPartOpacity(id: "model", alpha: 0.4)
        XCTAssertEqual(store.history.entries.count, 2, "A slider movement is one undo step")
        store.setPartColor(id: "model", rgb: [1, 0, 0])
        store.setPartHidden(id: "model", hidden: true)
        store.slideSelectedPart(sign: 1, naturalAxis: .x, step: 2)
        store.slideSelectedPart(sign: 1, naturalAxis: .x, step: 3)
        XCTAssertEqual(store.partTransform(for: "model").dx, 5, accuracy: 0.0001)

        store.undo()
        XCTAssertTrue(store.partTransform(for: "model").isIdentity)
        store.undo()
        XCTAssertFalse(store.isPartHidden("model"))
        store.undo()
        XCTAssertNil(store.partCustomColors["model"])
        store.undo()
        XCTAssertNil(store.partOpacities["model"])
        XCTAssertFalse(store.canUndo)

        for _ in 0..<4 { store.redo() }
        XCTAssertEqual(store.partOpacities["model"], 0.4)
        XCTAssertEqual(store.partCustomColors["model"], [1, 0, 0])
        XCTAssertTrue(store.isPartHidden("model"))
        XCTAssertEqual(store.partTransform(for: "model").dx, 5, accuracy: 0.0001)

        let original = store.activeTabID
        let other = store.addTab(name: "Other")
        XCTAssertEqual(store.activeTabID, other.id)
        XCTAssertNil(store.partCustomColors["model"])
        _ = await store.selectTab(id: original)
        XCTAssertEqual(store.partCustomColors["model"], [1, 0, 0])
        XCTAssertEqual(store.partTransform(for: "model").dx, 5, accuracy: 0.0001)

        store.undo()
        XCTAssertTrue(store.partTransform(for: "model").isIdentity)
    }

    func testAppliedTransformUndoAndRedo() async {
        let ok = await store.applyAffineTransform(.translation(10, 0, 0), toPartID: "model", actionName: "Before moving", partDisplayName: "Cube")
        XCTAssertTrue(ok)
        let moved = store.project.scadCode
        XCTAssertNotEqual(moved, initial)
        XCTAssertTrue(store.canUndo)

        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
        store.redo()
        XCTAssertEqual(store.project.scadCode, moved)
    }

    func testTransformAndDrillOfReferencedTabRestoreBothTabs() async throws {
        let source = try XCTUnwrap(store.upsertTab(from: AIcadAction(action: "create_tab", name: "Source", scad: initial)).id)
        let assembly = "use <parts/source.scad>;\nsource();\n"
        store.applyExternalSCAD(assembly)
        store.writePartModules()

        let ok = await store.applyAffineTransform(.translation(8, 0, 0), toPartID: "part:0", actionName: "Before moving", partDisplayName: "Source")
        XCTAssertTrue(ok)
        func sourceCode() -> String { store.tabs.first(where: { $0.id == source })?.scadCode ?? "" }
        let moved = sourceCode()
        XCTAssertNotEqual(moved, initial)

        store.undo()
        XCTAssertEqual(sourceCode(), initial)
        XCTAssertEqual(store.project.scadCode, assembly)
        await store.historyRenderTask?.value
        XCTAssertTrue(try String(contentsOf: directory.appendingPathComponent("parts/source.scad"), encoding: .utf8).contains("cube([5, 6, 7])"))

        store.redo()
        XCTAssertEqual(sourceCode(), moved)
        await store.historyRenderTask?.value

        _ = await store.selectTab(id: source)
        var drill = DrillHoleDraft()
        drill.point = SIMD3(10, 2, 7)
        drill.normal = SIMD3(0, 0, 1)
        drill.diameter = 2
        let drilled = await store.drillHole(drill)
        XCTAssertTrue(drilled, store.statusText)
        store.flushActiveTab()
        XCTAssertTrue(sourceCode().contains(DrillHoleCode.marker))
        store.undo()
        XCTAssertEqual(sourceCode(), moved)
        store.redo()
        XCTAssertTrue(sourceCode().contains(DrillHoleCode.marker))
    }

    func testLaserDotsAndOverlayRestoreAndChatIsPreserved() async throws {
        _ = await store.placePin(label: "A", x: 1, y: 2, z: 3, normalX: 0, normalY: 0, normalZ: 1, sendToGrok: false)
        let dot = try XCTUnwrap(store.pins.first)
        store.movePlacedPin(id: dot.id, openSCAD: SIMD3(4, 5, 6))
        store.commitPlacedPinMove(id: dot.id)
        store.clearPins()
        XCTAssertTrue(store.pins.isEmpty)

        store.undo()
        XCTAssertEqual(store.pins.first?.x, 4)
        store.undo()
        XCTAssertEqual(store.pins.first?.x, 1)
        store.undo()
        XCTAssertTrue(store.pins.isEmpty)
        store.redo()
        XCTAssertEqual(store.pins.first?.id, dot.id)
        XCTAssertFalse(store.messages.isEmpty)

        let other = try XCTUnwrap(store.upsertTab(from: AIcadAction(action: "create_tab", name: "Overlay", scad: "sphere(3);\n")).id)
        if store.settings.resolvedOpenSCADPath != nil {
            let activated = await store.activateOverlay(tabKey: other.uuidString)
            XCTAssertTrue(activated)
            store.nudgeOverlay(dx: 3, dy: 0, dz: 0)
            XCTAssertEqual(store.overlay?.translateX, 3)
            store.undo()
            XCTAssertEqual(store.overlay?.translateX, 0)
            store.clearOverlay()
            XCTAssertNil(store.overlay)
            store.undo()
            XCTAssertEqual(store.overlay?.tabID, other)
            XCTAssertNotNil(store.overlayMeshSource)
            store.undo()
            XCTAssertNil(store.overlay)
        }
    }

    func testBackgroundAIEditStaysInOriginatingTab() async throws {
        let main = store.activeTabID
        let other = store.addTab(name: "Other")
        store.editSCADCode("sphere(2);\n")
        await store.applyAICode("cube(30);\n", summary: "AI updated the model", to: main)

        XCTAssertEqual(store.activeTabID, other.id)
        XCTAssertEqual(store.project.scadCode, "sphere(2);\n")
        _ = await store.selectTab(id: main)
        XCTAssertEqual(store.project.scadCode, "cube(30);\n")
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
    }

    func testCloseTabCanBeUndoneAndRedone() async throws {
        let main = store.activeTabID
        let other = store.addTab(name: "Closable")
        store.editSCADCode("sphere(2);\n")
        let closed = await store.deleteTab(id: other.id)
        XCTAssertTrue(closed)
        XCTAssertFalse(store.tabs.contains(where: { $0.id == other.id }))
        XCTAssertEqual(store.activeTabID, main)

        store.undo()
        XCTAssertEqual(store.tabs.first(where: { $0.id == other.id })?.scadCode, "sphere(2);\n")
        store.redo()
        XCTAssertFalse(store.tabs.contains(where: { $0.id == other.id }))
    }

    func testSavedAndLegacyHistoryRoundTrip() async throws {
        store.setPartColor(id: "model", rgb: [0, 1, 0])
        store.editSCADCode("cube(11);\n")
        let url = directory.appendingPathComponent("project.scad")
        await store.save(to: url).value
        await store.openFile(at: url).value
        XCTAssertEqual(store.project.scadCode, "cube(11);\n")
        XCTAssertEqual(store.partCustomColors["model"], [0, 1, 0])
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
        store.undo()
        XCTAssertNil(store.partCustomColors["model"])

        let legacy = HistoryEntry(summary: "Old", scadCode: initial, pins: [], importedAsset: nil, messageCount: 0)
        let data = try JSONEncoder().encode(legacy)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["view"])
        XCTAssertEqual(try JSONDecoder().decode(HistoryEntry.self, from: data), legacy)
    }

    func testOpeningProjectRecoversSavedContentMissingFromHistory() async {
        let url = directory.appendingPathComponent("project.scad")
        store.project.scadCode = "cube(42);\n"
        // Simulate a project saved by an older version that did not record IPC edits.
        let context = store.sessionContext(scadFileName: url.lastPathComponent)
        try? store.project.scadCode.write(to: url, atomically: true, encoding: .utf8)
        try? context.write(to: AIcadSessionContext.sidecarURL(for: url))
        await store.openFile(at: url).value
        XCTAssertEqual(store.project.scadCode, "cube(42);\n")
        XCTAssertTrue(store.canUndo)
        store.undo()
        XCTAssertEqual(store.project.scadCode, initial)
    }

    private func key(_ chars: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 6) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: chars, charactersIgnoringModifiers: chars,
            isARepeat: false, keyCode: code
        ))
    }

    private func makeWindow() -> NSWindow {
        _ = NSApplication.shared
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window = w
        return w
    }

    func testKeyboardShortcutsDispatchProjectUndoAndRedo() throws {
        let w = makeWindow()
        let viewport = NSView(frame: w.contentView!.bounds)
        w.contentView!.addSubview(viewport)
        w.makeFirstResponder(viewport)
        let router = UndoCommandRouter.shared

        store.editSCADCode("cube(10);\n")
        XCTAssertNil(router.handleKeyEvent(try key("z", .command), store: store))
        XCTAssertEqual(store.project.scadCode, initial)

        XCTAssertNil(router.handleKeyEvent(try key("Z", [.command, .shift]), store: store))
        XCTAssertEqual(store.project.scadCode, "cube(10);\n")

        XCTAssertNil(router.handleKeyEvent(try key("z", [.command, .capsLock]), store: store))
        XCTAssertEqual(store.project.scadCode, initial)

        XCTAssertNotNil(router.handleKeyEvent(try key("z", []), store: store))
        XCTAssertNotNil(router.handleKeyEvent(try key("s", .command, code: 1), store: store))
        XCTAssertFalse(router.canPerform(redo: false, store: store, window: w))
        XCTAssertTrue(router.canPerform(redo: true, store: store, window: w))
    }

    func testFocusedChatTextUndoIsSeparateFromProjectUndo() throws {
        let w = makeWindow()
        let text = UndoTestTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        text.isEditable = true
        text.allowsUndo = true
        let marker = UndoEditorMarkerView(frame: text.frame)
        marker.kind = .chat
        w.contentView!.addSubview(marker)
        w.contentView!.addSubview(text)
        XCTAssertTrue(w.makeFirstResponder(text))

        store.editSCADCode("cube(10);\n")
        text.testUndoManager.beginUndoGrouping()
        text.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        text.testUndoManager.endUndoGrouping()
        let router = UndoCommandRouter.shared
        router.noteTextChange(text)
        XCTAssertEqual(text.string, "hello")

        XCTAssertEqual(router.perform(redo: false, store: store, window: w), .text)
        XCTAssertEqual(text.string, "")
        XCTAssertEqual(store.project.scadCode, "cube(10);\n")

        XCTAssertEqual(router.perform(redo: true, store: store, window: w), .text)
        XCTAssertEqual(text.string, "hello")

        // After the message is sent, undo in the focused composer changes the project.
        text.string = ""
        router.chatWasSent()
        XCTAssertEqual(router.perform(redo: false, store: store, window: w), .project)
        XCTAssertEqual(store.project.scadCode, initial)

        // The OpenSCAD editor always uses the unified project history.
        marker.kind = .code
        XCTAssertEqual(router.perform(redo: true, store: store, window: w), .project)
        XCTAssertEqual(store.project.scadCode, "cube(10);\n")
    }
}

private final class UndoTestTextView: NSTextView {
    let testUndoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()

    override var undoManager: UndoManager? { testUndoManager }
}
