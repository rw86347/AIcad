import Foundation
import AppKit
import SwiftUI
import Combine

// MARK: - Proof / inspection modal content model (UI-independent, unit tested)

/// One confirmed hole's proof close-ups and metrics, as shown in the zoomable modal.
struct ProofHoleEntry: Identifiable, Equatable {
    var id: Int { index }
    var index: Int
    var label: String
    var passed: Bool
    var diameterMm: Double
    var fastenerName: String
    var daylightPercent: Double
    var daylightPassed: Bool
    var boltPassed: Bool
    var boltClearanceMm: Double
    var boltDetail: String
    var lightImagePath: String?
    var boltImagePath: String?

    init(
        index: Int,
        label: String,
        passed: Bool,
        diameterMm: Double,
        fastenerName: String,
        daylightPercent: Double,
        daylightPassed: Bool,
        boltPassed: Bool,
        boltClearanceMm: Double,
        boltDetail: String = "",
        lightImagePath: String?,
        boltImagePath: String?
    ) {
        self.index = index
        self.label = label
        self.passed = passed
        self.diameterMm = diameterMm
        self.fastenerName = fastenerName
        self.daylightPercent = daylightPercent
        self.daylightPassed = daylightPassed
        self.boltPassed = boltPassed
        self.boltClearanceMm = boltClearanceMm
        self.boltDetail = boltDetail
        self.lightImagePath = lightImagePath
        self.boltImagePath = boltImagePath
    }

    init(result: HoleVerificationResult) {
        self.init(
            index: result.hole.index,
            label: result.hole.label,
            passed: result.passed,
            diameterMm: result.hole.plateHoleDiameterMm ?? result.hole.partHoleDiameterMm,
            fastenerName: result.bolt.fastenerName,
            daylightPercent: result.daylight.daylightPercent,
            daylightPassed: result.daylight.passed,
            boltPassed: result.bolt.passed,
            boltClearanceMm: result.bolt.minClearanceMm,
            boltDetail: result.bolt.detail,
            lightImagePath: result.lightImagePath,
            boltImagePath: result.boltImagePath
        )
    }
}

/// What the huge zoomable modal is showing.
struct ProofModalContent: Equatable {
    enum Kind: Equatable {
        case holeReport
        case singleImage
    }

    var kind: Kind
    var title: String
    /// Full contact sheet (hole report) or the single image (inspection sheet / render).
    var sheetPNG: Data?
    var sheetPath: String?
    var holes: [ProofHoleEntry]

    static func holeReport(report: HoleVerificationReport, sheetPNG: Data?) -> ProofModalContent {
        var png = sheetPNG
        if png == nil, let path = report.contactSheetPath {
            png = FileManager.default.contents(atPath: path)
        }
        return ProofModalContent(
            kind: .holeReport,
            title: report.summaryLine,
            sheetPNG: png,
            sheetPath: report.contactSheetPath,
            holes: report.results.map { ProofHoleEntry(result: $0) }
        )
    }

    static func singleImage(png: Data, title: String, path: String? = nil) -> ProofModalContent {
        ProofModalContent(kind: .singleImage, title: title, sheetPNG: png, sheetPath: path, holes: [])
    }

    /// Pages: 0 = Full Sheet, 1...N = Hole #1...#N (in report order).
    var pageCount: Int {
        kind == .holeReport ? holes.count + 1 : 1
    }

    func pageTitle(_ page: Int) -> String {
        if kind == .singleImage { return title }
        if page <= 0 || page > holes.count { return "Full Sheet (All Holes)" }
        return "Hole #\(holes[page - 1].index)"
    }

    func hole(forPage page: Int) -> ProofHoleEntry? {
        guard kind == .holeReport, page >= 1, page <= holes.count else { return nil }
        return holes[page - 1]
    }

    /// Loads the image shown for a page. Per-hole pages compose that hole's full-resolution
    /// Light Test and 3D Bolt Test side-by-side; falls back to the sheet if files are missing.
    func image(forPage page: Int) -> NSImage? {
        if let hole = hole(forPage: page) {
            let light = hole.lightImagePath.flatMap { NSImage(contentsOfFile: $0) }
            let bolt = hole.boltImagePath.flatMap { NSImage(contentsOfFile: $0) }
            if let composed = ProofImageComposer.sideBySide(light: light, bolt: bolt) {
                return composed
            }
        }
        if let sheetPNG, let img = NSImage(data: sheetPNG) { return img }
        if let sheetPath, let img = NSImage(contentsOfFile: sheetPath) { return img }
        return nil
    }
}

enum ProofImageComposer {
    /// Places two images side-by-side at their native pixel resolution.
    static func sideBySide(light: NSImage?, bolt: NSImage?) -> NSImage? {
        let images = [light, bolt].compactMap { $0 }
        guard !images.isEmpty else { return nil }
        if images.count == 1 { return images[0] }
        func pixels(_ img: NSImage) -> (Int, Int) {
            if let rep = img.representations.first, rep.pixelsWide > 0 {
                return (rep.pixelsWide, rep.pixelsHigh)
            }
            return (Int(img.size.width), Int(img.size.height))
        }
        let sizes = images.map(pixels)
        let gap = 8
        let totalW = sizes.map(\.0).reduce(0, +) + gap * (images.count - 1)
        let totalH = sizes.map(\.1).max() ?? 1
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: totalW, pixelsHigh: totalH,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: totalW, height: totalH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(calibratedWhite: 0.08, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: totalW, height: totalH).fill()
        var x = 0
        for (img, size) in zip(images, sizes) {
            img.draw(in: NSRect(x: x, y: (totalH - size.1) / 2, width: size.0, height: size.1))
            x += size.0 + gap
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: totalW, height: totalH))
        out.addRepresentation(rep)
        return out
    }
}

/// Pure navigation between Full Sheet and Hole #1…#N.
enum ProofModalNavigation {
    static func step(page: Int, delta: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let next = page + delta
        if next < 0 { return pageCount - 1 }
        if next >= pageCount { return 0 }
        return next
    }

    static func clamp(page: Int, pageCount: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        return min(max(0, page), pageCount - 1)
    }
}

/// Zoom commands issued by the modal toolbar / keyboard and applied by the scroll view.
struct ProofZoomCommand: Equatable {
    enum Kind: Equatable {
        case fit
        case set(Double)
        case multiply(Double)
    }
    var id = UUID()
    var kind: Kind
}

@MainActor
final class ProofModalState: ObservableObject {
    static let shared = ProofModalState()

    @Published var content: ProofModalContent?
    @Published var page: Int = 0
    @Published var zoomPercent: Double = 100
    @Published var zoomCommand: ProofZoomCommand? = nil
    @Published var isOpen: Bool = false

    private init() {}

    var pageCount: Int { content?.pageCount ?? 1 }

    func present(_ content: ProofModalContent, page: Int = 0) {
        self.content = content
        self.page = ProofModalNavigation.clamp(page: page, pageCount: content.pageCount)
        ProofReportWindowController.shared.show()
        isOpen = true
    }

    func close() {
        ProofReportWindowController.shared.close()
        isOpen = false
    }

    func step(_ delta: Int) {
        page = ProofModalNavigation.step(page: page, delta: delta, pageCount: pageCount)
    }

    func select(page newPage: Int) {
        page = ProofModalNavigation.clamp(page: newPage, pageCount: pageCount)
    }

    func zoom(_ kind: ProofZoomCommand.Kind) {
        zoomCommand = ProofZoomCommand(kind: kind)
    }

    func statusObject() -> [String: Any] {
        var obj: [String: Any] = [
            "open": isOpen && ProofReportWindowController.shared.isVisible,
            "page": page,
            "pageCount": pageCount,
            "zoomPercent": (zoomPercent * 10).rounded() / 10
        ]
        if let content {
            obj["kind"] = content.kind == .holeReport ? "holeReport" : "singleImage"
            obj["title"] = content.title
            obj["pageTitle"] = content.pageTitle(page)
            obj["holeCount"] = content.holes.count
            if let p = content.sheetPath { obj["sheetPath"] = p }
        }
        if let frame = ProofReportWindowController.shared.windowFrame {
            obj["windowFrame"] = [frame.origin.x, frame.origin.y, frame.width, frame.height].map { Double($0) }
        }
        if let screen = NSScreen.main?.visibleFrame {
            obj["screenVisibleFrame"] = [screen.origin.x, screen.origin.y, screen.width, screen.height].map { Double($0) }
        }
        return obj
    }
}
