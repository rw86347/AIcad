import XCTest
@testable import AIcad

final class TabTests: XCTestCase {
    func testSlugGenerationAndUniqueness() {
        XCTAssertEqual(TabSlug.make(from: "Cat"), "cat")
        XCTAssertEqual(TabSlug.make(from: "Cow minus Cat"), "cow_minus_cat")
        XCTAssertEqual(TabSlug.make(from: "3D bracket"), "part_3d_bracket")
        XCTAssertEqual(TabSlug.make(from: "cube"), "cube_part")
        var taken: Set<String> = []
        let a = TabSlug.unique(for: "Cat", taken: taken); taken.insert(a)
        let b = TabSlug.unique(for: "cat", taken: taken); taken.insert(b)
        let c = TabSlug.unique(for: "Cat!", taken: taken); taken.insert(c)
        XCTAssertEqual([a, b, c], ["cat", "cat_2", "cat_3"])
    }

    func testPartModuleGenerationRewritesAssetAndPartPaths() {
        let code = """
        use <parts/cow.scad>;
        use <parts/cat.scad>
        $fn = 64;
        module imported_part() {
            import("assets/online_cow.stl", convexity = 10);
        }
        difference() {
            cow();
            cat();
        }
        """
        let tab = ProjectTab(name: "Cow minus Cat", slug: "cow_minus_cat", scadCode: code)
        let source = PartModules.moduleSource(for: tab)
        XCTAssertTrue(source.contains("use <cow.scad>;"))
        XCTAssertTrue(source.contains("use <cat.scad>"))
        XCTAssertFalse(source.contains("use <parts/"))
        XCTAssertFalse(source.contains("include <parts/"))
        XCTAssertTrue(source.contains("import(\"../assets/online_cow.stl\""))
        XCTAssertFalse(source.contains("import(\"assets/"))
        XCTAssertTrue(source.contains("module cow_minus_cat() {"))
        let useIndex = source.range(of: "use <cow.scad>;")!.lowerBound
        let moduleIndex = source.range(of: "module cow_minus_cat() {")!.lowerBound
        XCTAssertLessThan(useIndex, moduleIndex)
        XCTAssertTrue(source[moduleIndex...].contains("difference() {"))
    }

    func testV3MultiTabRoundTrip() throws {
        let pin = PinPoint(label: "Top rim", x: 1, y: 2, z: 30, color: "red")
        let asset = ImportedAssetInfo(
            fileName: "online_cow.stl", originalName: "online_cow.obj", originalFormat: "obj",
            rawMinX: -5, rawMinY: -3, rawMinZ: -1, rawMaxX: 5, rawMaxY: 3, rawMaxZ: 2,
            triangleCount: 5804
        )
        var catHistory = HistoryStack()
        for i in 0..<30 {
            catHistory.push(HistoryEntry(summary: "Cat edit \(i)", scadCode: "cube(\(i));", pins: [], importedAsset: nil, messageCount: i))
        }
        _ = catHistory.undo()
        _ = catHistory.undo()
        let cat = ProjectTab(
            name: "Cat", slug: "cat",
            scadCode: "import(\"assets/cat.stl\");\n",
            messages: [ChatMessage(role: .user, text: "Import the cat")],
            pins: [pin], importedAsset: asset, history: catHistory,
            lastStats: RenderStatsSnapshot(sizeX: 10, sizeY: 20, sizeZ: 30, triangleCount: 1234)
        )
        let cow = ProjectTab(name: "Cow", slug: "cow", scadCode: "cow code", importedAsset: asset)
        let diff = ProjectTab(
            name: "Cow minus Cat", slug: "cow_minus_cat",
            scadCode: "use <parts/cow.scad>;\nuse <parts/cat.scad>;\ndifference() { cow(); cat(); }\n",
            messages: [ChatMessage(role: .assistant, text: "Subtracted.", appliedCode: true)]
        )
        let context = AIcadSessionContext(model: "grok", scadFileName: "cat_cow_tabs.scad", activeTabID: diff.id, tabs: [cat, cow, diff])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-tabs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("cat_cow_tabs.aicad.json")
        try context.write(to: url)
        let loaded = try AIcadSessionContext.read(from: url)
        XCTAssertEqual(loaded.version, 3)
        XCTAssertEqual(loaded.tabs.count, 3)
        XCTAssertEqual(loaded.activeTabID, diff.id)
        XCTAssertEqual(loaded.tabs.map(\.slug), ["cat", "cow", "cow_minus_cat"])
        XCTAssertEqual(loaded.tabs[0].messages, cat.messages)
        XCTAssertEqual(loaded.tabs[0].pins, [pin])
        XCTAssertEqual(loaded.tabs[0].importedAsset, asset)
        XCTAssertEqual(loaded.tabs[0].history.entries.count, 30)
        XCTAssertEqual(loaded.tabs[0].history.index, 27)
        XCTAssertEqual(loaded.tabs[0].lastStats?.triangleCount, 1234)
        XCTAssertEqual(loaded.tabs[2].scadCode, diff.scadCode)
        XCTAssertEqual(loaded, context)
        try PartModules.writeAll(loaded.tabs, in: dir)
        let part = try String(contentsOf: dir.appendingPathComponent("parts/cow_minus_cat.scad"), encoding: .utf8)
        XCTAssertTrue(part.contains("module cow_minus_cat() {"))
        XCTAssertTrue(part.contains("use <cow.scad>;"))
    }
}
