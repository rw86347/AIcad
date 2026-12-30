import Foundation
import AppKit
import SceneKit

/// A requested inspection camera.
struct CameraInspectView: Sendable, Equatable {
    var name: String
    var yawDeg: Double? = nil
    var pitchDeg: Double? = nil
    var zoom: Double? = nil

    static let defaultSheet: [CameraInspectView] = [
        CameraInspectView(name: "top"),
        CameraInspectView(name: "bottom"),
        CameraInspectView(name: "seam_closeup"),
        CameraInspectView(name: "iso")
    ]

    var label: String {
        switch name {
        case "top": return "TOP"
        case "bottom": return "BOTTOM"
        case "seam_closeup", "seam": return "MATING SEAM"
        case "iso": return "ISOMETRIC"
        case "custom": return String(format: "CUSTOM yaw %.0f° pitch %.0f°", yawDeg ?? 40, pitchDeg ?? 28)
        default: return name.uppercased()
        }
    }

    static let knownNames: Set<String> = ["top", "bottom", "front", "back", "left", "right", "side", "iso", "isometric", "seam_closeup", "seam", "custom"]
}

struct CameraInspectResult {
    var png: Data
    var views: [String]
    var width: Int
    var height: Int
}

@MainActor extension ViewportSnapshot {
    /// Renders one inspection view (does not disturb the user's camera: uses a temporary camera).
    @MainActor
    static func inspectImage(_ v: CameraInspectView, width: Int, height: Int) -> NSImage? {
        guard let view = ViewportRegistry.shared.view, let scene = view.scene else { return nil }
        let coordinator = ViewportRegistry.shared.coordinator
        let savedPointOfView = view.pointOfView
        let savedTransform = savedPointOfView?.transform

        let camera = SCNNode()
        let cam = (savedPointOfView?.camera?.copy() as? SCNCamera) ?? SCNCamera()
        let rad = Double(coordinator?.modelRadius ?? 40)
        cam.zNear = max(0.5, rad * 0.02)
        cam.zFar = max(2000, rad * 40)
        camera.camera = cam
        scene.rootNode.addChildNode(camera)
        positionInspection(camera, v, coordinator: coordinator)

        var image: NSImage?
        if let device = view.device ?? MTLCreateSystemDefaultDevice() {
            let renderer = SCNRenderer(device: device, options: nil)
            renderer.scene = scene
            renderer.pointOfView = camera
            image = renderer.snapshot(atTime: 0, with: CGSize(width: width, height: height), antialiasingMode: .multisampling4X)
        }
        camera.removeFromParentNode()
        view.pointOfView = savedPointOfView
        if let savedPointOfView, let savedTransform { savedPointOfView.transform = savedTransform }
        return image
    }

    @MainActor
    private static func positionInspection(_ camera: SCNNode, _ v: CameraInspectView, coordinator: SceneKitContainer.Coordinator?) {
        let radius = CGFloat(coordinator?.modelRadius ?? 40)
        var distance = max(80, radius * 3.2)
        let target = SCNVector3(0, CGFloat(coordinator?.modelCenterHeight ?? 0), 0)
        var yawDeg: Double
        var pitchDeg: Double
        var zoom = v.zoom ?? 1.0
        switch v.name {
        case "front": yawDeg = 0; pitchDeg = 0
        case "back": yawDeg = 180; pitchDeg = 0
        case "side", "right": yawDeg = 90; pitchDeg = 0
        case "left": yawDeg = -90; pitchDeg = 0
        case "top": yawDeg = 0; pitchDeg = 89.5
        case "bottom": yawDeg = 0; pitchDeg = -89.5
        case "seam_closeup", "seam":
            yawDeg = 35; pitchDeg = 6
            if v.zoom == nil { zoom = 2.1 }
        case "custom": yawDeg = 40; pitchDeg = 28
        default: yawDeg = 40; pitchDeg = 28
        }
        if let y = v.yawDeg { yawDeg = y }
        if let p = v.pitchDeg { pitchDeg = p }
        if zoom.isFinite, zoom > 0.05 { distance = distance / CGFloat(min(zoom, 20)) }

        let yawRad = yawDeg * .pi / 180
        let pitchRad = max(-89.5, min(89.5, pitchDeg)) * .pi / 180
        let x = distance * CGFloat(sin(yawRad) * cos(pitchRad))
        let z = distance * CGFloat(cos(yawRad) * cos(pitchRad))
        let y = CGFloat(target.y) + distance * CGFloat(sin(pitchRad))
        camera.position = SCNVector3(x, y, z)
        camera.look(at: target)
    }

    /// Builds an inspection image: a single view, or a labeled contact sheet (2 columns) for several views.
    @MainActor
    static func inspect(views requested: [CameraInspectView], width: Int = 1200, height: Int = 900) -> CameraInspectResult? {
        let views = requested.isEmpty ? CameraInspectView.defaultSheet : requested
        if views.count == 1 {
            guard let img = inspectImage(views[0], width: width, height: height) else { return nil }
            let sheet = NSImage(size: NSSize(width: width, height: height))
            sheet.lockFocus()
            NSColor(calibratedWhite: 0.12, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            img.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            drawLabel(views[0].label, in: NSRect(x: 0, y: 0, width: width, height: height))
            sheet.unlockFocus()
            guard let png = exactPixelPNG(sheet, width: width, height: height) else { return nil }
            return CameraInspectResult(png: png, views: [views[0].label], width: width, height: height)
        }
        let cols = 2
        let rows = Int(ceil(Double(views.count) / Double(cols)))
        let cellW = width / cols
        let cellH = height / rows
        var tiles: [(CameraInspectView, NSImage)] = []
        for v in views {
            guard let img = inspectImage(v, width: cellW * 2, height: cellH * 2) else { return nil }
            tiles.append((v, img))
        }
        let sheet = NSImage(size: NSSize(width: width, height: height))
        sheet.lockFocus()
        NSColor(calibratedWhite: 0.08, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (i, tile) in tiles.enumerated() {
            let col = i % cols
            let row = i / cols
            // AppKit origin is bottom-left; first view goes top-left.
            let rect = NSRect(x: col * cellW, y: height - (row + 1) * cellH, width: cellW, height: cellH).insetBy(dx: 3, dy: 3)
            tile.1.draw(in: rect)
            NSColor(calibratedWhite: 0.55, alpha: 1).setStroke()
            let border = NSBezierPath(rect: rect)
            border.lineWidth = 2
            border.stroke()
            drawLabel(tile.0.label, in: rect)
        }
        sheet.unlockFocus()
        guard let png = exactPixelPNG(sheet, width: width, height: height) else { return nil }
        return CameraInspectResult(png: png, views: tiles.map { $0.0.label }, width: width, height: height)
    }

    @MainActor
    private static func drawLabel(_ text: String, in rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: max(14, rect.height * 0.055)),
            .foregroundColor: NSColor.white
        ]
        let str = NSAttributedString(string: "  " + text + "  ", attributes: attrs)
        let size = str.size()
        let bg = NSRect(x: rect.minX + 8, y: rect.maxY - size.height - 12, width: size.width, height: size.height + 6)
        NSColor(calibratedWhite: 0, alpha: 0.62).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 5, yRadius: 5).fill()
        str.draw(at: NSPoint(x: bg.minX, y: bg.minY + 3))
    }

    /// Parses views from an IPC body or action: {views:[...]}, {view:"top"}, or custom yaw/pitch/zoom.
    nonisolated static func parseViews(_ body: [String: Any]) -> [CameraInspectView] {
        func num(_ v: Any?) -> Double? {
            if let d = v as? Double { return d }
            if let i = v as? Int { return Double(i) }
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s) }
            return nil
        }
        func one(_ item: Any) -> CameraInspectView? {
            if let s = item as? String {
                let n = s.lowercased().trimmingCharacters(in: .whitespaces)
                guard CameraInspectView.knownNames.contains(n) else { return nil }
                return CameraInspectView(name: n == "isometric" ? "iso" : n)
            }
            if let d = item as? [String: Any] {
                var v = one((d["view"] as? String) ?? (d["name"] as? String) ?? "custom") ?? CameraInspectView(name: "custom")
                v.yawDeg = num(d["yawDeg"]) ?? num(d["yaw"])
                v.pitchDeg = num(d["pitchDeg"]) ?? num(d["pitch"])
                v.zoom = num(d["zoom"]) ?? num(d["zoomFactor"])
                return v
            }
            return nil
        }
        if let arr = body["views"] as? [Any] {
            let parsed = arr.compactMap(one)
            if !parsed.isEmpty { return parsed }
        }
        if body["view"] != nil || body["yawDeg"] != nil || body["pitchDeg"] != nil || body["yaw"] != nil || body["pitch"] != nil {
            if let v = one(body) { return [v] }
        }
        return CameraInspectView.defaultSheet
    }
}

extension CADStore {
    /// Captures inspection views and attaches the image to the chat for manual inspection.
    @discardableResult
    func cameraInspect(views: [CameraInspectView], postToChat: Bool = true, saveCopy: Bool = true) -> CameraInspectResult? {
        guard mesh != nil else {
            statusText = "Render a model before inspecting views"
            return nil
        }
        guard let result = ViewportSnapshot.inspect(views: views) else {
            statusText = "Could not capture inspection views"
            return nil
        }
        var savedPath: String? = nil
        if saveCopy {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AIcad-inspections", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("inspection_\(Int(Date().timeIntervalSince1970)).png")
            if (try? result.png.write(to: url)) != nil { savedPath = url.path }
        }
        lastInspectionPNG = result.png
        lastInspectionPath = savedPath
        if postToChat {
            var text = "Inspection views: " + result.views.joined(separator: " · ")
            if let savedPath { text += "\nSaved: \(savedPath)" }
            messages.append(ChatMessage(role: .assistant, text: text, imagePNG: result.png))
        }
        statusText = "Captured inspection views: " + result.views.joined(separator: ", ")
        return result
    }

    func inspectViewsFromUI() {
        cameraInspect(views: CameraInspectView.defaultSheet)
    }
}

extension ViewportSnapshot {
    /// PNG at exactly width x height pixels (Retina snapshots otherwise come out at 2x).
    @MainActor
    static func exactPixelPNG(_ image: NSImage, width: Int, height: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return pngData(image) }
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
