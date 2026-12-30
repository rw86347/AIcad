import XCTest
import AppKit
@testable import AIcad

final class ProofModalTests: XCTestCase {

    private func png(width: Int, height: Int, color: NSColor) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    private func writeTemp(_ data: Data, name: String) throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("aicad-proofmodal-test-\(name)")
        try data.write(to: url)
        return url.path
    }

    private func holes(count: Int, light: String?, bolt: String?) -> [ProofHoleEntry] {
        (1...count).map { i in
            ProofHoleEntry(
                index: i, label: "Hole \(i)", passed: i % 2 == 1, diameterMm: 5.5,
                fastenerName: "M5", daylightPercent: 100, daylightPassed: true,
                boltPassed: i % 2 == 1, boltClearanceMm: 0.25,
                lightImagePath: light, boltImagePath: bolt
            )
        }
    }

    func testNavigationWrapsBetweenFullSheetAndHoles() {
        let content = ProofModalContent(kind: .holeReport, title: "t", sheetPNG: nil, sheetPath: nil, holes: holes(count: 9, light: nil, bolt: nil))
        XCTAssertEqual(content.pageCount, 10)
        XCTAssertEqual(content.pageTitle(0), "Full Sheet (All Holes)")
        XCTAssertEqual(content.pageTitle(1), "Hole #1")
        XCTAssertEqual(content.pageTitle(9), "Hole #9")

        var page = 0
        page = ProofModalNavigation.step(page: page, delta: 1, pageCount: content.pageCount)
        XCTAssertEqual(page, 1)
        for _ in 0..<9 { page = ProofModalNavigation.step(page: page, delta: 1, pageCount: content.pageCount) }
        XCTAssertEqual(page, 0, "Stepping past Hole #9 wraps back to the Full Sheet")
        page = ProofModalNavigation.step(page: page, delta: -1, pageCount: content.pageCount)
        XCTAssertEqual(page, 9, "Stepping back from the Full Sheet wraps to the last hole")
        XCTAssertEqual(ProofModalNavigation.clamp(page: 42, pageCount: content.pageCount), 9)
        XCTAssertEqual(ProofModalNavigation.clamp(page: -3, pageCount: content.pageCount), 0)
    }

    func testSingleImageHasOnePage() {
        let content = ProofModalContent.singleImage(png: png(width: 40, height: 30, color: .blue), title: "Inspection views")
        XCTAssertEqual(content.pageCount, 1)
        XCTAssertNil(content.hole(forPage: 0))
        XCTAssertEqual(ProofModalNavigation.step(page: 0, delta: 1, pageCount: content.pageCount), 0)
        let img = content.image(forPage: 0)
        XCTAssertNotNil(img)
        XCTAssertEqual(img?.representations.first?.pixelsWide, 40)
    }

    func testPerHolePageLoadsLightAndBoltImagesSideBySide() throws {
        let light = try writeTemp(png(width: 520, height: 420, color: .green), name: "light.png")
        let bolt = try writeTemp(png(width: 520, height: 420, color: .gray), name: "bolt.png")
        let sheet = png(width: 300, height: 200, color: .black)
        let content = ProofModalContent(kind: .holeReport, title: "t", sheetPNG: sheet, sheetPath: nil, holes: holes(count: 3, light: light, bolt: bolt))

        let full = content.image(forPage: 0)
        XCTAssertEqual(full?.representations.first?.pixelsWide, 300)

        let holePage = content.image(forPage: 2)
        XCTAssertEqual(holePage?.representations.first?.pixelsWide, 520 + 8 + 520)
        XCTAssertEqual(holePage?.representations.first?.pixelsHigh, 420)
        XCTAssertEqual(content.hole(forPage: 2)?.index, 2)

        // Missing per-hole files fall back to the full sheet instead of showing nothing.
        let missing = ProofModalContent(kind: .holeReport, title: "t", sheetPNG: sheet, sheetPath: nil, holes: holes(count: 2, light: "/nonexistent/a.png", bolt: nil))
        XCTAssertEqual(missing.image(forPage: 1)?.representations.first?.pixelsWide, 300)
    }

    @MainActor
    func testModalStateSelection() {
        let state = ProofModalState.shared
        state.content = ProofModalContent(kind: .holeReport, title: "t", sheetPNG: nil, sheetPath: nil, holes: holes(count: 9, light: nil, bolt: nil))
        state.select(page: 0)
        state.step(1)
        XCTAssertEqual(state.page, 1)
        state.select(page: 7)
        XCTAssertEqual(state.content?.pageTitle(state.page), "Hole #7")
        state.select(page: 99)
        XCTAssertEqual(state.page, 9)
        state.step(1)
        XCTAssertEqual(state.page, 0)
        state.content = nil
    }
}
