import Foundation
import AppKit
import CoreGraphics

/// Classic green-on-black AutoCAD 2D technical drawing renderer.
enum Drawing2DRenderer {

    /// Renders a high-resolution classic green-on-black AutoCAD 2D drawing PNG.
    static func renderPNG(_ doc: Drawing2DDocument, width: Int = 2000, height: Int = 1400) -> Data? {
        let w = max(800, width)
        let h = max(600, height)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)

        let W = CGFloat(w)
        let H = CGFloat(h)

        // 1. Pure black AutoCAD background
        cg.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: W, height: H))

        // Layout regions: left/center drawing area, right hole table & title block
        let margin: CGFloat = 32
        let rightPanelW: CGFloat = min(460, W * 0.25)
        let drawRect = CGRect(
            x: margin + 12,
            y: margin + 12,
            width: W - rightPanelW - margin * 2 - 24,
            height: H - margin * 2 - 24
        )

        // World-to-screen transform (centered in drawRect with room for dimensions)
        let b = doc.bounds
        let partW = max(10.0, b.width)
        let partH = max(10.0, b.height)
        let padMm = max(partW, partH) * 0.34
        let worldW = partW + padMm * 2.0
        let worldH = partH + padMm * 2.0
        let scale = min(drawRect.width / CGFloat(worldW), drawRect.height / CGFloat(worldH))
        let cx = drawRect.midX
        let cy = drawRect.midY
        let worldCenter = b.center

        func toScreen(_ p: Drawing2DPoint) -> CGPoint {
            CGPoint(
                x: cx + CGFloat(p.x - worldCenter.x) * scale,
                y: cy + CGFloat(p.y - worldCenter.y) * scale
            )
        }

        // 2. Subtle dark-green engineering grid
        let gridStepMm: Double = {
            let span = max(partW, partH)
            if span > 300 { return 25.0 }
            if span > 120 { return 10.0 }
            return 5.0
        }()
        let minorStepPx = CGFloat(gridStepMm) * scale
        if minorStepPx >= 10 {
            cg.saveGState()
            cg.clip(to: drawRect)
            let minWorldX = worldCenter.x - Double(drawRect.width * 0.5 / scale)
            let maxWorldX = worldCenter.x + Double(drawRect.width * 0.5 / scale)
            let minWorldY = worldCenter.y - Double(drawRect.height * 0.5 / scale)
            let maxWorldY = worldCenter.y + Double(drawRect.height * 0.5 / scale)
            let startX = floor(minWorldX / gridStepMm) * gridStepMm
            let startY = floor(minWorldY / gridStepMm) * gridStepMm

            var gx = startX
            while gx <= maxWorldX {
                let isMajor = abs(gx.truncatingRemainder(dividingBy: gridStepMm * 5)) < 1e-6
                let sx = cx + CGFloat(gx - worldCenter.x) * scale
                cg.setStrokeColor(isMajor ? CGColor(red: 0.04, green: 0.18, blue: 0.04, alpha: 1) : CGColor(red: 0.02, green: 0.09, blue: 0.02, alpha: 1))
                cg.setLineWidth(isMajor ? 1.0 : 0.7)
                cg.move(to: CGPoint(x: sx, y: drawRect.minY))
                cg.addLine(to: CGPoint(x: sx, y: drawRect.maxY))
                cg.strokePath()
                gx += gridStepMm
            }
            var gy = startY
            while gy <= maxWorldY {
                let isMajor = abs(gy.truncatingRemainder(dividingBy: gridStepMm * 5)) < 1e-6
                let sy = cy + CGFloat(gy - worldCenter.y) * scale
                cg.setStrokeColor(isMajor ? CGColor(red: 0.04, green: 0.18, blue: 0.04, alpha: 1) : CGColor(red: 0.02, green: 0.09, blue: 0.02, alpha: 1))
                cg.setLineWidth(isMajor ? 1.0 : 0.7)
                cg.move(to: CGPoint(x: drawRect.minX, y: sy))
                cg.addLine(to: CGPoint(x: drawRect.maxX, y: sy))
                cg.strokePath()
                gy += gridStepMm
            }
            cg.restoreGState()
        }

        // Outer sheet border
        cg.setStrokeColor(CGColor(red: 0.0, green: 0.55, blue: 0.0, alpha: 0.9))
        cg.setLineWidth(2.0)
        cg.stroke(CGRect(x: margin, y: margin, width: W - margin * 2, height: H - margin * 2))

        // 3. Red datum centerlines through part center
        cg.saveGState()
        cg.setStrokeColor(CGColor(red: 1.0, green: 0.24, blue: 0.20, alpha: 0.82))
        cg.setLineWidth(1.2)
        cg.setLineDash(phase: 0, lengths: [16, 6, 4, 6])
        let extMm = max(partW, partH) * 0.12
        let hStart = toScreen(Drawing2DPoint(b.minX - extMm, worldCenter.y))
        let hEnd = toScreen(Drawing2DPoint(b.maxX + extMm, worldCenter.y))
        cg.move(to: hStart); cg.addLine(to: hEnd); cg.strokePath()
        let vStart = toScreen(Drawing2DPoint(worldCenter.x, b.minY - extMm))
        let vEnd = toScreen(Drawing2DPoint(worldCenter.x, b.maxY + extMm))
        cg.move(to: vStart); cg.addLine(to: vEnd); cg.strokePath()
        cg.restoreGState()

        // 4. Amber/yellow dashed bolt-circle pitch rings (PCD)
        for bc in doc.boltCircles {
            let p = toScreen(bc.center)
            let rPx = CGFloat(bc.pcdMm * 0.5) * scale
            cg.saveGState()
            cg.setStrokeColor(CGColor(red: 1.0, green: 0.84, blue: 0.04, alpha: 0.72))
            cg.setLineWidth(1.3)
            cg.setLineDash(phase: 0, lengths: [10, 5, 3, 5])
            cg.addEllipse(in: CGRect(x: p.x - rPx, y: p.y - rPx, width: rPx * 2, height: rPx * 2))
            cg.strokePath()
            cg.restoreGState()
        }

        // 5. Crisp bright-green CUT_OUTER contour (#00FF00)
        cg.saveGState()
        cg.setStrokeColor(CGColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
        cg.setLineWidth(2.8)
        if let oc = doc.outerCircle {
            let p = toScreen(oc.center)
            let rPx = CGFloat(oc.radiusMm) * scale
            cg.addEllipse(in: CGRect(x: p.x - rPx, y: p.y - rPx, width: rPx * 2, height: rPx * 2))
            cg.strokePath()
        } else if doc.outerContour.count >= 3 {
            let first = toScreen(doc.outerContour[0])
            cg.move(to: first)
            for pt in doc.outerContour.dropFirst() {
                cg.addLine(to: toScreen(pt))
            }
            cg.closePath()
            cg.strokePath()
        }
        cg.restoreGState()

        // 6. Crisp bright-green CUT_INNER holes & bores + red crosshairs
        for hole in doc.holes {
            let p = toScreen(hole.center)
            cg.saveGState()
            cg.setStrokeColor(CGColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
            cg.setLineWidth(2.4)
            if hole.isCircular {
                let rPx = CGFloat(hole.radiusMm) * scale
                cg.addEllipse(in: CGRect(x: p.x - rPx, y: p.y - rPx, width: rPx * 2, height: rPx * 2))
                cg.strokePath()
            } else if let poly = hole.polygon, poly.count >= 3 {
                cg.move(to: toScreen(poly[0]))
                for pt in poly.dropFirst() { cg.addLine(to: toScreen(pt)) }
                cg.closePath()
                cg.strokePath()
            }
            cg.restoreGState()

            // Red crosshair at hole center
            let crossPx = max(7.0, min(16.0, CGFloat(hole.radiusMm) * scale * 0.7))
            cg.saveGState()
            cg.setStrokeColor(CGColor(red: 1.0, green: 0.25, blue: 0.20, alpha: 0.85))
            cg.setLineWidth(1.0)
            cg.move(to: CGPoint(x: p.x - crossPx, y: p.y))
            cg.addLine(to: CGPoint(x: p.x + crossPx, y: p.y))
            cg.move(to: CGPoint(x: p.x, y: p.y - crossPx))
            cg.addLine(to: CGPoint(x: p.x, y: p.y + crossPx))
            cg.strokePath()
            cg.restoreGState()

            // Compact hole index tag next to hole
            let tag = hole.kind == "bore" ? String(format: "Ø%.2f", hole.diameterMm) : "H\(hole.id)"
            let tagColor = hole.kind == "bore" ? NSColor(red: 0.0, green: 0.9, blue: 1.0, alpha: 1.0) : NSColor(red: 1.0, green: 0.92, blue: 0.35, alpha: 1.0)
            let offsetPx: CGFloat = hole.kind == "bore" ? 8 : max(10, CGFloat(hole.radiusMm) * scale + 5)
            drawText(tag, at: CGPoint(x: p.x + offsetPx, y: p.y + 4), size: hole.kind == "bore" ? 16 : 13, color: tagColor, bold: true)
        }

        // 7. Cyan overall width & height dimension lines
        let cyan = CGColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 0.95)
        let cyanNS = NSColor(red: 0.0, green: 0.90, blue: 1.0, alpha: 1.0)
        let pBL = toScreen(Drawing2DPoint(b.minX, b.minY))
        let pTL = toScreen(Drawing2DPoint(b.minX, b.maxY))
        let pTR = toScreen(Drawing2DPoint(b.maxX, b.maxY))

        // Top horizontal width dimension
        let dimTopY = pTL.y + 46
        drawDimLine(cg: cg, from: CGPoint(x: pTL.x, y: dimTopY), to: CGPoint(x: pTR.x, y: dimTopY), extFromA: pTL, extFromB: pTR, color: cyan)
        drawTextCentered(String(format: "%.2f mm", b.width), at: CGPoint(x: (pTL.x + pTR.x) * 0.5, y: dimTopY + 8), size: 17, color: cyanNS, bold: true)

        // Left vertical height dimension
        let dimLeftX = pBL.x - 52
        drawDimLine(cg: cg, from: CGPoint(x: dimLeftX, y: pBL.y), to: CGPoint(x: dimLeftX, y: pTL.y), extFromA: pBL, extFromB: pTL, color: cyan)
        drawTextCentered(String(format: "%.2f mm", b.height), at: CGPoint(x: dimLeftX - 46, y: (pBL.y + pTL.y) * 0.5 - 8), size: 17, color: cyanNS, bold: true)

        // Top-left header banner inside drawing sheet
        drawText(doc.title.uppercased(), at: CGPoint(x: margin + 20, y: H - margin - 42), size: 22, color: NSColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0), bold: true)
        drawText("WIRE-EDM 2D PROFILE  ·  UNITS: MM  ·  SCALE 1:1  ·  THICKNESS: " + String(format: "%.3f mm", doc.thicknessMm),
                 at: CGPoint(x: margin + 20, y: H - margin - 68), size: 14, color: cyanNS, bold: false)

        // 8. Right-side Engineering Panel: Bolt Patterns + Hole Coordinate Table + Title Block
        let panelX = W - margin - rightPanelW
        let panelRect = CGRect(x: panelX, y: margin, width: rightPanelW, height: H - margin * 2)
        cg.setFillColor(CGColor(red: 0.01, green: 0.04, blue: 0.01, alpha: 0.96))
        cg.fill(panelRect)
        cg.setStrokeColor(CGColor(red: 0.0, green: 0.65, blue: 0.0, alpha: 0.95))
        cg.setLineWidth(1.6)
        cg.stroke(panelRect)

        var curY = H - margin - 34
        let greenBright = NSColor(red: 0.0, green: 1.0, blue: 0.0, alpha: 1.0)
        let yellowNS = NSColor(red: 1.0, green: 0.88, blue: 0.25, alpha: 1.0)
        let dimGray = NSColor(red: 0.65, green: 0.85, blue: 0.65, alpha: 1.0)

        drawText("HOLE & BORE SCHEDULE (MM)", at: CGPoint(x: panelX + 16, y: curY), size: 15, color: greenBright, bold: true)
        curY -= 24
        drawText("ID      TYPE     DIA      X          Y", at: CGPoint(x: panelX + 16, y: curY), size: 12, color: cyanNS, bold: true, mono: true)
        curY -= 8
        cg.setStrokeColor(CGColor(red: 0.0, green: 0.45, blue: 0.0, alpha: 0.9))
        cg.setLineWidth(1.0)
        cg.move(to: CGPoint(x: panelX + 14, y: curY))
        cg.addLine(to: CGPoint(x: panelX + rightPanelW - 14, y: curY))
        cg.strokePath()
        curY -= 20

        let maxTableRows = min(doc.holes.count, 26)
        for hole in doc.holes.prefix(maxTableRows) {
            let tag = hole.kind == "bore" ? "BORE" : (hole.kind == "cutout" ? "CUT " : "HOLE")
            let row = "H" + String(hole.id).padding(toLength: 2, withPad: " ", startingAt: 0) + "     " + tag.padding(toLength: 4, withPad: " ", startingAt: 0) + String(format: "   %6.2f  %+7.2f   %+7.2f", hole.diameterMm, hole.center.x, hole.center.y)
            let rowColor = hole.kind == "bore" ? cyanNS : greenBright
            drawText(row, at: CGPoint(x: panelX + 16, y: curY), size: 12, color: rowColor, bold: false, mono: true)
            curY -= 20
        }
        if doc.holes.count > maxTableRows {
            drawText("... +\(doc.holes.count - maxTableRows) more holes in DXF", at: CGPoint(x: panelX + 16, y: curY), size: 12, color: dimGray, bold: false, mono: true)
            curY -= 22
        }

        if !doc.boltCircles.isEmpty {
            curY -= 12
            drawText("DETECTED BOLT CIRCLES", at: CGPoint(x: panelX + 16, y: curY), size: 14, color: yellowNS, bold: true)
            curY -= 22
            for bc in doc.boltCircles {
                drawText("• " + bc.label, at: CGPoint(x: panelX + 16, y: curY), size: 13, color: yellowNS, bold: false, mono: true)
                curY -= 20
            }
        }

        // Bottom-right AutoCAD Title Block
        let tbH: CGFloat = 210
        let tbRect = CGRect(x: panelX, y: margin, width: rightPanelW, height: tbH)
        cg.setFillColor(CGColor(red: 0.0, green: 0.07, blue: 0.0, alpha: 1.0))
        cg.fill(tbRect)
        cg.setStrokeColor(CGColor(red: 0.0, green: 0.85, blue: 0.0, alpha: 1.0))
        cg.setLineWidth(1.6)
        cg.stroke(tbRect)

        var ty = margin + tbH - 30
        drawText("AIcad · WIRE-EDM 2D DRAWING", at: CGPoint(x: panelX + 16, y: ty), size: 15, color: greenBright, bold: true)
        ty -= 24
        drawText("PART: " + doc.sourceTabName, at: CGPoint(x: panelX + 16, y: ty), size: 13, color: cyanNS, bold: true)
        ty -= 22
        drawText(String(format: "SIZE: %.2f × %.2f × %.3f mm", b.width, b.height, doc.thicknessMm), at: CGPoint(x: panelX + 16, y: ty), size: 12, color: greenBright, bold: false, mono: true)
        ty -= 20
        drawText("FORMAT: AutoCAD R2000 (AC1015) · $INSUNITS=4 (MM)", at: CGPoint(x: panelX + 16, y: ty), size: 11, color: dimGray, bold: false, mono: true)
        ty -= 20
        drawText("CUT LAYERS: CUT_OUTER (green) + CUT_INNER (green)", at: CGPoint(x: panelX + 16, y: ty), size: 11, color: greenBright, bold: false, mono: true)
        ty -= 18
        drawText("REF LAYERS: CENTERLINES (red) + DIMENSIONS (cyan)", at: CGPoint(x: panelX + 16, y: ty), size: 11, color: cyanNS, bold: false, mono: true)
        ty -= 22
        drawText("HOLES: \(doc.holes.count) TOTAL  ·  PROFILE: CLOSED", at: CGPoint(x: panelX + 16, y: ty), size: 12, color: yellowNS, bold: true, mono: true)

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func drawDimLine(cg: CGContext, from a: CGPoint, to b: CGPoint, extFromA: CGPoint, extFromB: CGPoint, color: CGColor) {
        cg.saveGState()
        cg.setStrokeColor(color)
        cg.setLineWidth(1.2)
        // Extension lines
        cg.move(to: extFromA); cg.addLine(to: a); cg.strokePath()
        cg.move(to: extFromB); cg.addLine(to: b); cg.strokePath()
        // Main dimension line
        cg.setLineWidth(1.5)
        cg.move(to: a); cg.addLine(to: b); cg.strokePath()
        // Arrowheads
        drawArrowHead(cg: cg, tip: a, toward: b, color: color)
        drawArrowHead(cg: cg, tip: b, toward: a, color: color)
        cg.restoreGState()
    }

    private static func drawArrowHead(cg: CGContext, tip: CGPoint, toward other: CGPoint, color: CGColor) {
        let dx = other.x - tip.x
        let dy = other.y - tip.y
        let len = hypot(dx, dy)
        guard len > 1e-3 else { return }
        let ux = dx / len, uy = dy / len
        let px = -uy, py = ux
        let arrowLen: CGFloat = 11
        let arrowW: CGFloat = 4
        let p1 = CGPoint(x: tip.x + ux * arrowLen + px * arrowW, y: tip.y + uy * arrowLen + py * arrowW)
        let p2 = CGPoint(x: tip.x + ux * arrowLen - px * arrowW, y: tip.y + uy * arrowLen - py * arrowW)
        cg.setFillColor(color)
        cg.move(to: tip); cg.addLine(to: p1); cg.addLine(to: p2); cg.closePath()
        cg.fillPath()
    }

    private static func drawText(_ text: String, at point: CGPoint, size: CGFloat, color: NSColor, bold: Bool, mono: Bool = false) {
        let font: NSFont = mono
            ? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
            : NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        (text as NSString).draw(at: point, withAttributes: attrs)
    }

    private static func drawTextCentered(_ text: String, at center: CGPoint, size: CGFloat, color: NSColor, bold: Bool) {
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let sz = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: center.x - sz.width * 0.5, y: center.y), withAttributes: attrs)
    }
}
