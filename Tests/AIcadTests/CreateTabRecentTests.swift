import XCTest
@testable import AIcad

@MainActor
final class CreateTabRecentTests: XCTestCase {
    private var directory: URL!
    private var store: CADStore!
    private var previous: CADStore?
    private var suite: String!

    override func setUp() async throws {
        previous = CADStore.shared
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-create-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        suite = "aicad-test-\(UUID().uuidString)"
        store = CADStore()
        store.useRecentProjectStore(RecentProjectsStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        store.project.fileURL = directory.appendingPathComponent("project.scad")
        store.project.scadCode = "cube(5);\n"
        store.pushHistory("Initial")
    }

    override func tearDown() async throws {
        CADStore.shared = previous
        store = nil
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }

    private func block(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        return tick + "aicad-action\n" + String(decoding: data, as: UTF8.self) + "\n" + tick
    }

    private func part(_ slug: String) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("parts/\(slug).scad"), encoding: .utf8)
    }

    func testMultipleCreateTabBlocksParseAndExecuteInOrder() async throws {
        let assembly = "use <parts/main.scad>;\nuse <parts/adapter_plate.scad>;\nmain();\nadapter_plate();\n"
        let reply = try block(["action": "create_tab", "name": "Adapter Plate", "scad": "cube([10, 10, 9.525]);", "select": false])
            + "\n" + (try block(["action": "create_tab", "name": "Assembly", "scad": assembly]))
        let actions = AIcadActionParser.parse(from: reply)
        XCTAssertEqual(actions.map(\.action), ["create_tab", "create_tab"])
        XCTAssertEqual(actions.map(\.name), ["Adapter Plate", "Assembly"])
        XCTAssertEqual(actions[0].select, false)
        XCTAssertNil(actions[1].select)
        XCTAssertNil(GrokService.extractOpenSCAD(from: reply))

        await store.executeTabActions(in: reply)

        XCTAssertEqual(store.tabs.map(\.name), ["Main", "Adapter Plate", "Assembly"])
        XCTAssertEqual(store.activeTabName, "Assembly")
        XCTAssertEqual(store.tabs[0].scadCode, "cube(5);\n")
        XCTAssertTrue(try part("adapter_plate").contains("module adapter_plate()"))
        XCTAssertTrue(try part("assembly").contains("use <adapter_plate.scad>;"))
        let text = try XCTUnwrap(store.tabs[0].messages.last?.text)
        let first = try XCTUnwrap(text.range(of: "I created the Adapter Plate tab."))
        let second = try XCTUnwrap(text.range(of: "I created the Assembly tab."))
        XCTAssertLessThan(first.lowerBound, second.lowerBound)
        XCTAssertFalse(text.contains("aicad-action"))
        XCTAssertEqual(store.messages.last?.text, text)
        if OpenSCADEngine.detectBinary() != nil {
            XCTAssertNil(store.compileError)
            XCTAssertNotNil(store.mesh)
            XCTAssertNotNil(store.tabs[1].lastStats)
        }

        let reversed = try block(["action": "create_tab", "name": "Second", "scad": "cube(1);", "select": false])
            + "\n" + (try block(["action": "create_tab", "name": "First", "scad": "cube(2);", "select": false]))
        let active = store.activeTabID
        await store.executeTabActions(in: "Two background tabs.\n" + reversed, render: false)
        XCTAssertEqual(store.activeTabID, active)
        XCTAssertEqual(Array(store.tabs.suffix(2)).map(\.name), ["Second", "First"])
    }

    func testCreateTabCreatesAndUpsertsExistingTabWithUndo() async throws {
        let create = AIcadAction(action: "create_tab", name: "Adapter Plate", scad: "cube(10);\n", select: false)
        let created = store.upsertTab(from: create)
        let id = try XCTUnwrap(created.id)
        XCTAssertEqual(created, .created(id))
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.tabs[1].history.entries.count, 1)

        store.tabs[1].pins = [PinPoint(label: "Reference", x: 1, y: 2, z: 3)]
        let update = AIcadAction(action: "create_tab", name: "adapter PLATE", scad: "cube(20);\n")
        XCTAssertEqual(store.upsertTab(from: update), .updated(id))
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.tabs[1].name, "Adapter Plate")
        XCTAssertEqual(store.tabs[1].scadCode, "cube(20);\n")
        XCTAssertEqual(store.tabs[1].pins.count, 1)
        XCTAssertEqual(store.tabs[1].history.entries.map(\.scadCode), ["cube(10);\n", "cube(20);\n"])
        await BackgroundWork.waitForProjectIO()
        XCTAssertTrue(try part("adapter_plate").contains("cube(20);"))
        XCTAssertFalse(try part("adapter_plate").contains("cube(10);"))

        let slugMatch = AIcadAction(action: "create_tab", name: "adapter_plate", scad: "cube(30);", select: true)
        XCTAssertEqual(store.upsertTab(from: slugMatch), .updated(id))

        let activeUpdate = try block(["action": "create_tab", "name": "MAIN", "scad": "sphere(3);"])
        await store.executeTabActions(in: activeUpdate, render: false)
        XCTAssertEqual(store.activeTabName, "Main")
        XCTAssertEqual(store.project.scadCode, "sphere(3);\n")
        XCTAssertEqual(store.history.entries.map(\.scadCode), ["cube(5);\n", "sphere(3);\n"])
        let restored = store.history.undo()
        XCTAssertEqual(restored?.scadCode, "cube(5);\n")

        if case .failed = store.upsertTab(from: AIcadAction(action: "create_tab", name: "  ")) {} else {
            XCTFail("An empty tab name should fail")
        }
        XCTAssertEqual(store.tabs.count, 2)
    }

    func testCreateTabSupportsAlternativeJSONAndMultilineCode() throws {
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        let array = tick + "aicad-action\n[{\"action\":\"create_tab\",\"name\":\"A\",\"scad\":\"cube(1);\"},{\"action\":\"create_tab\",\"name\":\"B\",\"scad\":\"cube(2);\"}]\n" + tick
        XCTAssertEqual(AIcadActionParser.parse(from: array).map(\.name), ["A", "B"])

        let literal = tick + "aicad-action\n{\"action\":\"create_tab\",\"name\":\"C\",\"scad\":\"$fn=32;\ncube(3);\"}\n" + tick
        XCTAssertEqual(AIcadActionParser.parse(from: literal).first?.scad, "$fn=32;\ncube(3);")

        let fallback = store.assistantMessage(for: array)
        XCTAssertTrue(fallback.contains("A tab"))
        XCTAssertTrue(fallback.contains("B tab"))
        XCTAssertTrue(GrokService.systemPrompt.contains("create_tab"))
    }

    func testRecentProjectsDeduplicateOrderCapAndClear() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let recent = RecentProjectsStore(defaults: defaults)
        XCTAssertTrue(recent.paths.isEmpty)
        for i in 0..<15 {
            recent.record(directory.appendingPathComponent("project\(i).scad"))
        }
        XCTAssertEqual(recent.paths.count, 12)
        XCTAssertEqual(URL(fileURLWithPath: recent.paths[0]).lastPathComponent, "project14.scad")
        XCTAssertEqual(URL(fileURLWithPath: recent.paths[11]).lastPathComponent, "project3.scad")

        let duplicate = directory.appendingPathComponent("project8.scad")
        recent.record(duplicate)
        recent.record(directory.appendingPathComponent("nested/../project8.scad"))
        XCTAssertEqual(recent.paths.count, 12)
        XCTAssertEqual(recent.paths.first, RecentProjectsStore.normalize(duplicate.path))
        XCTAssertEqual(recent.paths.filter { $0 == recent.paths[0] }.count, 1)

        let reloaded = RecentProjectsStore(defaults: defaults)
        XCTAssertEqual(reloaded.paths, recent.paths)
        XCTAssertEqual(defaults.stringArray(forKey: "aicad.recentProjectPaths"), recent.paths)

        let a = "/tmp/one/same.scad"
        let b = "/tmp/two/same.scad"
        let c = "/tmp/two/unique.scad"
        XCTAssertEqual(RecentProjectsStore.menuTitle(for: c, among: [a, b, c]), "unique.scad")
        XCTAssertTrue(RecentProjectsStore.menuTitle(for: a, among: [a, b, c]).contains("one"))
        XCTAssertTrue(RecentProjectsStore.menuTitle(for: b, among: [a, b, c]).contains("two"))

        store.useRecentProjectStore(recent)
        store.clearRecentProjects()
        XCTAssertTrue(store.recentProjects.isEmpty)
        XCTAssertTrue(RecentProjectsStore(defaults: defaults).paths.isEmpty)
    }

    func testSuccessfulOpenAndSaveRecordRecentProjects() async throws {
        let a = directory.appendingPathComponent("a.scad")
        let b = directory.appendingPathComponent("b.scad")
        await store.save(to: a).value
        XCTAssertEqual(store.recentProjects, [RecentProjectsStore.normalize(a.path)])

        try "cube(2);\n".write(to: b, atomically: true, encoding: .utf8)
        await store.openFile(at: b).value
        XCTAssertEqual(store.recentProjects, [b, a].map { RecentProjectsStore.normalize($0.path) })

        store.openRecentProject(a.path)
        await store.projectLoadTask?.value
        XCTAssertEqual(store.project.name, "a")
        XCTAssertEqual(store.recentProjects, [a, b].map { RecentProjectsStore.normalize($0.path) })

        let before = store.recentProjects
        await store.openFile(at: directory.appendingPathComponent("missing.scad")).value
        XCTAssertEqual(store.recentProjects, before)
        await store.save(to: directory.appendingPathComponent("missing-folder/fail.scad")).value
        XCTAssertEqual(store.recentProjects, before)
    }

    func testOverlayClearsAndSourcePartIsPreservedWhenCombining() async throws {
        let transmission = store.addTab(name: "Transmission", select: false)
        let t = try XCTUnwrap(store.tabs.firstIndex(where: { $0.id == transmission.id }))
        store.tabs[t].scadCode = "cube(2);\n"
        let activated = await store.activateOverlay(tabKey: "transmission")
        if OpenSCADEngine.detectBinary() != nil {
            XCTAssertTrue(activated)
            XCTAssertNotNil(store.overlay)
        }
        store.moveOverlayMode = true
        if OpenSCADEngine.detectBinary() != nil { XCTAssertNotNil(store.overlay) }

        let combined = "use <parts/transmission.scad>;\ncube(5);\ntransmission();\n"
        XCTAssertTrue(store.wouldPolluteSourcePart(combined))
        XCTAssertFalse(store.wouldPolluteSourcePart("cube(6);"))
        XCTAssertFalse(store.wouldPolluteSourcePart("// use <parts/transmission.scad>;\ncube(6);"))
        XCTAssertFalse(store.wouldPolluteSourcePart(combined, existingCode: combined))

        let redirected = store.redirectCombinedCode(combined, replyText: "Combined.")
        await store.executeTabActions(in: redirected, render: false)
        XCTAssertEqual(store.tabs[0].scadCode, "cube(5);\n")
        XCTAssertEqual(store.tabs.map(\.name), ["Main", "Transmission", "Assembly"])
        XCTAssertEqual(store.activeTabName, "Assembly")
        XCTAssertNil(store.overlay)
        XCTAssertNil(store.overlayMeshSource)
        XCTAssertFalse(store.moveOverlayMode)

        let direct = try block(["action": "create_tab", "name": "Main", "scad": combined])
        await store.executeTabActions(in: direct, render: false)
        XCTAssertEqual(store.tabs[0].scadCode, "cube(5);\n")
        XCTAssertTrue(GrokService.systemPrompt.contains("NEVER pollute source tabs"))
    }

    func testOpenSCADColorsRenderInSeparateGroups() async throws {
        let code = """
        $fn = 32;
        module part() { cube(2); }
        color("SteelBlue") part();
        color("Orange") translate([2, 0, 0]) part();
        color([0.2, 0.8, 0.2]) translate([4, 0, 0]) part();
        """
        let sources = OpenSCADColors.sources(for: code)
        XCTAssertEqual(sources.count, 3)
        XCTAssertTrue(OpenSCADColors.sources(for: "cube(2);").isEmpty)
        guard let binary = OpenSCADEngine.detectBinary() else { return }
        let result = try await OpenSCADEngine.compile(scad: code, binary: binary, assetsDirectory: directory.appendingPathComponent("assets"))
        let colors = try XCTUnwrap(result.mesh.triangleColors)
        XCTAssertEqual(colors.count, result.mesh.triangles.count)
        XCTAssertEqual(Set(colors.compactMap { $0 }).count, 3)
        XCTAssertEqual(STLParser.makeGeometry(from: result.mesh).materials.count, 3)
    }
}
