import XCTest
import Combine
@testable import AIcad

final class BackgroundRenderingTests: XCTestCase {
    private var root: URL!
    private var project: URL!
    private var assets: URL!
    private var work: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-background-test-\(UUID().uuidString)", isDirectory: true)
        project = root.appendingPathComponent("project", isDirectory: true)
        assets = project.appendingPathComponent("assets", isDirectory: true)
        work = root.appendingPathComponent("work", isDirectory: true)
        for dir in [assets!, project.appendingPathComponent("parts"), work!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func put(_ relative: String, _ text: String = "") throws {
        let url = project.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func exists(_ relative: String, in directory: URL) -> Bool {
        var info = stat()
        return lstat(directory.appendingPathComponent(relative).path, &info) == 0
    }

    private func assertLink(_ relative: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: work.appendingPathComponent(relative).path)
        XCTAssertEqual(URL(fileURLWithPath: target).standardizedFileURL.path,
                       project.appendingPathComponent(relative).standardizedFileURL.path, file: file, line: line)
    }

    func testSelectiveStagingUsesSymlinksAndSkipsScratchAndUnrelatedFiles() throws {
        let included = [
            "assets/shape.svg", "assets/nested/mesh.stl", "parts/part.scad",
            "top.scad", "top.stl", "top.dxf", "top.svg", "top.obj",
            "top.3mf", "top.off", "top.amf"
        ]
        for path in included { try put(path, "content") }
        let skipped = [
            ".backup-old/secret.stl", ".hidden.scad", "pcb/board.stl", "renders/render.stl",
            "debug/test.scad", "compact/test.scad", "preview.png", "photo.jpg", "manual.pdf",
            "run.log", "project.aicad.json", "parts/compact/deep/old.scad", "parts/debug/x.scad",
            "parts/renders/x.stl", "assets/.backup/x.stl", "assets/pcb/x.stl",
            "assets/photo.PNG", "assets/image.jpg", "assets/notes.txt", "assets/export.pdf",
            "parts/verify.py", "model.scad", "model.stl"
        ]
        for path in skipped { try put(path, "original") }
        try "current source".write(to: work.appendingPathComponent("model.scad"), atomically: true, encoding: .utf8)

        let start = Date()
        OpenSCADEngine.copyAssets(assets, into: work)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)

        for path in included { try assertLink(path) }
        for path in skipped where path != "model.scad" {
            XCTAssertFalse(exists(path, in: work), "Unexpected staged file: \(path)")
        }
        for directory in [".backup-old", "pcb", "renders", "debug", "compact", "parts/compact", "parts/debug", "parts/renders", "assets/.backup"] {
            XCTAssertFalse(exists(directory, in: work), "Unexpected staged directory: \(directory)")
        }
        XCTAssertEqual(try String(contentsOf: work.appendingPathComponent("model.scad"), encoding: .utf8), "current source")

        try FileManager.default.removeItem(at: work)
        for path in included {
            XCTAssertEqual(try String(contentsOf: project.appendingPathComponent(path), encoding: .utf8), "content")
        }
    }

    func testStagingCopiesFilesWhenSymbolicLinkCreationFailsAndHandlesCycles() throws {
        try put("assets/shape.svg", "<svg/>")
        try put("parts/part.scad", "module part() { cube(1); }")
        struct LinkError: Error {}
        OpenSCADEngine.copyAssets(assets, into: work, source: "", createLink: { _, _ in throw LinkError() })
        for path in ["assets/shape.svg", "parts/part.scad"] {
            let url = work.appendingPathComponent(path)
            XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: url.path))
            XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: project.appendingPathComponent(path)))
        }

        try FileManager.default.createSymbolicLink(at: assets.appendingPathComponent("cycle"), withDestinationURL: assets)
        try put("assets/height.png", "image")
        try put("assets/unused.png", "image")
        OpenSCADEngine.copyAssets(assets, into: work, source: "surface(\"assets/height.png\");")
        try assertLink("assets/shape.svg")
        try assertLink("assets/height.png")
        XCTAssertFalse(exists("assets/unused.png", in: work))
    }

    func testCompiledModelPreservesAssetAndPartImportsAndReportsStages() async throws {
        guard let binary = OpenSCADEngine.detectBinary() else { throw XCTSkip("OpenSCAD is not installed") }
        try put("assets/shape.svg", #"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#)
        try put("parts/plate.scad", "module plate() { linear_extrude(3) import(\"../assets/shape.svg\"); }")
        try put("parts/compact/ignored.png", "ignored")
        try put("root.scad", "module root_cube() { translate([0,0,0]) cube(1); }")
        let recorder = ProgressRecorder()
        let source = """
        use <parts/plate.scad>;
        use <root.scad>;
        plate();
        linear_extrude(2) translate([12,0]) import("assets/shape.svg");
        root_cube();
        """
        let result = try await RenderProgress.$handler.withValue({ message in
            await recorder.append(message)
        }, operation: {
            try await OpenSCADEngine.compile(scad: source, binary: binary, assetsDirectory: assets, preserveColors: false)
        })
        XCTAssertFalse(result.mesh.triangles.isEmpty)
        XCTAssertFalse(result.log.localizedCaseInsensitiveContains("Can't open"), result.log)
        XCTAssertGreaterThan(result.mesh.bounds.sizeX, 20)
        XCTAssertEqual(result.mesh.bounds.sizeZ, 3, accuracy: 0.01)
        let stages = await recorder.values
        XCTAssertTrue(stages.contains("Staging assets…"))
        XCTAssertTrue(stages.contains("Rendering with OpenSCAD…"))
        XCTAssertTrue(stages.contains("Loading rendered 3D model…"))
    }

    @MainActor
    func testBackgroundQueuesLeaveMainActorResponsiveAndPreserveWriteOrder() async throws {
        let gate = DispatchSemaphore(value: 0)
        let first = BackgroundWork.submit { () -> Bool in
            _ = gate.wait(timeout: .now() + 5)
            return Thread.isMainThread
        }
        let directory = project!
        let tabs = [ProjectTab(name: "First", slug: "first", scadCode: "cube(1);")]
        let second = BackgroundWork.submit { () -> Bool in
            try PartModules.writeAll(tabs, in: directory)
            return Thread.isMainThread
        }

        // The main actor must continue running while project I/O is blocked.
        await Task.yield()
        XCTAssertTrue(Thread.isMainThread)
        let stagingWasMain = try await BackgroundWork.run { Thread.isMainThread }
        XCTAssertFalse(stagingWasMain)
        gate.signal()
        let firstWasMain = try await first.value()
        let secondWasMain = try await second.value()
        XCTAssertFalse(firstWasMain)
        XCTAssertFalse(secondWasMain)
        await BackgroundWork.waitForProjectIO()
        let content = try String(contentsOf: project.appendingPathComponent("parts/first.scad"), encoding: .utf8)
        XCTAssertTrue(content.contains("cube(1);"))
    }

    @MainActor
    func testAsyncOpenSaveAndActiveTabRenderFirst() async throws {
        let previous = CADStore.shared
        let suite = "aicad-background-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = CADStore()
        store.useRecentProjectStore(RecentProjectsStore(defaults: defaults))
        defer {
            store.newProject()
            CADStore.shared = previous
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let first = ProjectTab(name: "First", slug: "first", scadCode: "cube(1);")
        let second = ProjectTab(name: "Active", slug: "active", scadCode: "cube(2);")
        let third = ProjectTab(name: "Last", slug: "last", scadCode: "cube(3);")
        let url = project.appendingPathComponent("project.scad")
        try second.scadCode.write(to: url, atomically: true, encoding: .utf8)
        let context = AIcadSessionContext(model: "", scadFileName: "project.scad", activeTabID: second.id, tabs: [first, second, third])
        try context.write(to: AIcadSessionContext.sidecarURL(for: url))

        var stages: [String] = []
        var activeShownDuringBackgroundRender = false
        var callbacksOnMain = true
        let subscription = store.$backgroundProgress.sink { value in
            if !value.isEmpty { stages.append(value) }
        }
        let meshSubscription = store.$mesh.sink { value in
            if !Thread.isMainThread { callbacksOnMain = false }
            if let value, abs(value.bounds.sizeX - 2) < 0.01, store.isRenderingProjectTabs,
               store.tabRuntime[first.id]?.mesh == nil {
                activeShownDuringBackgroundRender = true
            }
        }
        defer {
            subscription.cancel()
            meshSubscription.cancel()
        }

        let opening = store.openFile(at: url)
        XCTAssertTrue(store.isOpeningProject)
        XCTAssertTrue(store.activeStage.hasPrefix("Preparing project files"))
        await opening.value
        XCTAssertEqual(store.tabs.count, 3)
        XCTAssertEqual(store.activeTabID, second.id)
        await store.projectRenderTask?.value

        let firstIndex = try XCTUnwrap(stages.firstIndex(where: { $0.hasPrefix("Rendering tab 1/3: Active") }))
        let secondIndex = try XCTUnwrap(stages.firstIndex(where: { $0.hasPrefix("Rendering tab 2/3: First") }))
        let thirdIndex = try XCTUnwrap(stages.firstIndex(where: { $0.hasPrefix("Rendering tab 3/3: Last") }))
        XCTAssertLessThan(firstIndex, secondIndex)
        XCTAssertLessThan(secondIndex, thirdIndex)
        XCTAssertTrue(callbacksOnMain)
        XCTAssertFalse(store.isRenderingProjectTabs)
        XCTAssertEqual(store.backgroundProgress, "")

        if OpenSCADEngine.detectBinary() != nil {
            XCTAssertTrue(activeShownDuringBackgroundRender)
            XCTAssertTrue(stages.contains(where: { $0.contains("Staging assets…") }))
            XCTAssertNotNil(store.tabRuntime[first.id]?.mesh)
            XCTAssertNotNil(store.tabRuntime[third.id]?.mesh)
        }

        let saved = root.appendingPathComponent("saved/project.scad")
        try FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        await store.save(to: saved).value
        XCTAssertEqual(try String(contentsOf: saved, encoding: .utf8), second.scadCode)
        XCTAssertEqual(try AIcadSessionContext.read(from: AIcadSessionContext.sidecarURL(for: saved)).tabs.count, 3)

        let old = store.openFile(at: url)
        let latest = store.openFile(at: saved)
        await old.value
        await latest.value
        XCTAssertEqual(store.project.fileURL, saved)
        await store.projectRenderTask?.value
    }
}

private actor ProgressRecorder {
    var values: [String] = []
    func append(_ value: String) { values.append(value) }
}
