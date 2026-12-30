import AppKit
import SwiftUI
import SceneKit
import simd

enum LaserColor {
    static let all = ["red", "green", "blue", "yellow", "cyan", "magenta", "orange"]

    static func isSupported(_ value: String) -> Bool {
        all.contains(value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func normalize(_ value: String?) -> String {
        guard let value else { return "red" }
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return all.contains(v) ? v : "red"
    }

    static func next(after current: String) -> String {
        let c = normalize(current)
        let i = all.firstIndex(of: c) ?? 0
        return all[(i + 1) % all.count]
    }

    /// First color is red; each following automatic dot advances through the palette.
    static func nextAutomatic(for pins: [PinPoint]) -> String {
        guard let last = pins.last else { return "red" }
        return next(after: last.color)
    }

    static func rgb(_ name: String) -> SIMD3<Double> {
        switch normalize(name) {
        case "green": return SIMD3(0.05, 1.0, 0.12)
        case "blue": return SIMD3(0.08, 0.32, 1.0)
        case "yellow": return SIMD3(1.0, 0.92, 0.0)
        case "cyan": return SIMD3(0.0, 0.95, 1.0)
        case "magenta": return SIMD3(1.0, 0.05, 0.9)
        case "orange": return SIMD3(1.0, 0.45, 0.0)
        default: return SIMD3(1.0, 0.02, 0.02)
        }
    }

    static func nsColor(_ name: String) -> NSColor {
        let c = rgb(name)
        return NSColor(srgbRed: c.x, green: c.y, blue: c.z, alpha: 1)
    }

    static func swiftUI(_ name: String) -> Color {
        let c = rgb(name)
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z, opacity: 1)
    }

    static func title(_ name: String) -> String {
        normalize(name).capitalized
    }
}

enum PinAxisLock: String, Codable, Equatable, CaseIterable, Sendable {
    case free
    case x
    case y
    case z

    var title: String {
        switch self {
        case .free: return "Free"
        case .x: return "X"
        case .y: return "Y"
        case .z: return "Z"
        }
    }

    static func normalize(_ value: String?) -> PinAxisLock? {
        guard let value else { return nil }
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "free", "none", "all", "": return .free
        case "x": return .x
        case "y": return .y
        case "z": return .z
        default: return nil
        }
    }

    func filter(dx: Double, dy: Double, dz: Double) -> SIMD3<Double> {
        switch self {
        case .free: return SIMD3(dx, dy, dz)
        case .x: return SIMD3(dx, 0, 0)
        case .y: return SIMD3(0, dy, 0)
        case .z: return SIMD3(0, 0, dz)
        }
    }
}

enum PinKeyboard {
    /// Step size in millimeters: default 1.0 mm, Shift = 5.0 mm, Option = 0.2 mm, Cmd/Ctrl = 0.1 mm.
    static func stepSize(modifiers: NSEvent.ModifierFlags) -> Double {
        if modifiers.contains(.shift) {
            return 5.0
        } else if modifiers.contains(.option) {
            return 0.2
        } else if modifiers.contains(.control) || modifiers.contains(.command) {
            return 0.1
        } else {
            return 1.0
        }
    }

    /// Maps arrow / PageUp / PageDown keys to a 3D OpenSCAD delta respecting the active axis lock.
    /// Returns nil for keys that do not nudge the laser dot.
    static func delta(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, axisLock: PinAxisLock) -> SIMD3<Double>? {
        let step = stepSize(modifiers: modifiers)
        switch axisLock {
        case .free:
            switch keyCode {
            case OverlayKeyboard.left: return SIMD3(-step, 0, 0)
            case OverlayKeyboard.right: return SIMD3(step, 0, 0)
            case OverlayKeyboard.up: return SIMD3(0, step, 0)
            case OverlayKeyboard.down: return SIMD3(0, -step, 0)
            case OverlayKeyboard.pageUp: return SIMD3(0, 0, step)
            case OverlayKeyboard.pageDown: return SIMD3(0, 0, -step)
            default: return nil
            }
        case .x:
            switch keyCode {
            case OverlayKeyboard.left, OverlayKeyboard.down: return SIMD3(-step, 0, 0)
            case OverlayKeyboard.right, OverlayKeyboard.up: return SIMD3(step, 0, 0)
            case OverlayKeyboard.pageUp, OverlayKeyboard.pageDown: return SIMD3(0, 0, 0)
            default: return nil
            }
        case .y:
            switch keyCode {
            case OverlayKeyboard.left, OverlayKeyboard.down: return SIMD3(0, -step, 0)
            case OverlayKeyboard.right, OverlayKeyboard.up: return SIMD3(0, step, 0)
            case OverlayKeyboard.pageUp, OverlayKeyboard.pageDown: return SIMD3(0, 0, 0)
            default: return nil
            }
        case .z:
            switch keyCode {
            case OverlayKeyboard.up, OverlayKeyboard.right, OverlayKeyboard.pageUp: return SIMD3(0, 0, step)
            case OverlayKeyboard.down, OverlayKeyboard.left, OverlayKeyboard.pageDown: return SIMD3(0, 0, -step)
            default: return nil
            }
        }
    }
}

enum LaserDotRenderer {
    /// Builds a glowing dot projected onto the surface and oriented along its normal.
    static func crosshairLength(modelRadius: Float) -> Float {
        min(12, max(8, modelRadius * 0.2))
    }

    /// Builds a 3D reticle for a laser dot in open space, such as a hollow bore.
    private static func makeFloatingNode(for pin: PinPoint, placement: ModelCoordinates.Placement, modelRadius: Float) -> SCNNode {
        let group = SCNNode()
        group.name = "laser"
        let local = ModelCoordinates.geometryLocal(fromOpenSCAD: SIMD3(pin.x, pin.y, pin.z), placement: placement)
        group.position = SCNVector3(local.x, local.y, local.z)

        let color = LaserColor.nsColor(pin.color)
        let base = LaserColor.rgb(pin.color)
        let hot = NSColor(
            srgbRed: base.x + (1 - base.x) * 0.55,
            green: base.y + (1 - base.y) * 0.55,
            blue: base.z + (1 - base.z) * 0.55,
            alpha: 1
        )

        func makeMaterial(_ c: NSColor, alpha: CGFloat = 1, xray: Bool = false) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = c.withAlphaComponent(alpha)
            m.emission.contents = c.withAlphaComponent(alpha)
            m.isDoubleSided = true
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = !xray
            m.blendMode = .alpha
            return m
        }

        let reticle = SCNNode()
        reticle.name = "laser-floating-reticle"
        group.addChildNode(reticle)
        let length = CGFloat(crosshairLength(modelRadius: modelRadius))
        let coreRadius = CGFloat(max(0.55, min(1.6, modelRadius * 0.018)))
        let barRadius = max(0.08, coreRadius * 0.16)

        func add(_ geometry: SCNGeometry, name: String, color c: NSColor, alpha: CGFloat = 1,
                 to parent: SCNNode, rotation: SCNVector3 = SCNVector3(0, 0, 0),
                 order: Int = 30, ghost: Bool = true) {
            geometry.materials = [makeMaterial(c, alpha: alpha)]
            let node = SCNNode(geometry: geometry)
            node.name = name
            node.eulerAngles = rotation
            node.renderingOrder = order
            node.castsShadow = false
            parent.addChildNode(node)

            // A faint copy keeps the center visible even when a wall hides the bore.
            if ghost, let copy = geometry.copy() as? SCNGeometry {
                copy.materials = [makeMaterial(c, alpha: alpha * 0.28, xray: true)]
                let hidden = SCNNode(geometry: copy)
                hidden.name = name + "-xray"
                hidden.eulerAngles = rotation
                hidden.renderingOrder = order + 5
                hidden.castsShadow = false
                parent.addChildNode(hidden)
            }
        }

        let core = SCNSphere(radius: coreRadius)
        core.segmentCount = 24
        add(core, name: "laser-core", color: hot, to: reticle, order: 34)

        let halo = SCNSphere(radius: coreRadius * 2.3)
        halo.segmentCount = 24
        add(halo, name: "laser-halo", color: color, alpha: 0.22, to: reticle, order: 32, ghost: false)

        let axes: [(String, SCNVector3)] = [
            ("x", SCNVector3(0, 0, CGFloat.pi / 2)),
            ("y", SCNVector3(0, 0, 0)),
            ("z", SCNVector3(CGFloat.pi / 2, 0, 0))
        ]
        for (axis, rotation) in axes {
            let bar = SCNCylinder(radius: barRadius, height: length * 2)
            bar.radialSegmentCount = 12
            add(bar, name: "laser-crosshair-" + axis, color: color, alpha: 0.95, to: reticle, rotation: rotation, order: 31)
        }

        let ringAnchor = SCNNode()
        ringAnchor.name = "laser-target-ring"
        ringAnchor.constraints = [SCNBillboardConstraint()]
        reticle.addChildNode(ringAnchor)
        let ring = SCNTorus(ringRadius: length * 0.62, pipeRadius: barRadius * 0.85)
        ring.ringSegmentCount = 64
        ring.pipeSegmentCount = 8
        add(ring, name: "laser-ring", color: color, alpha: 0.55, to: ringAnchor,
            rotation: SCNVector3(CGFloat.pi / 2, 0, 0), order: 30)

        if let label = makeLabel(pin.label, color: pin.color, height: coreRadius * 2.1) {
            let anchor = SCNNode()
            anchor.name = "laser-label"
            anchor.position = SCNVector3(0, 0, length * 0.65)
            anchor.constraints = [SCNBillboardConstraint()]
            anchor.addChildNode(label)
            group.addChildNode(anchor)
        }
        addHitSphere(to: group, radius: max(coreRadius * 3.2, 3.8))
        return group
    }

    /// Builds a glowing dot projected onto the surface and oriented along its normal.
    static func makeNode(for pin: PinPoint, placement: ModelCoordinates.Placement, modelRadius: Float, mesh: STLMesh?) -> SCNNode {
        if pin.floating {
            return makeFloatingNode(for: pin, placement: placement, modelRadius: modelRadius)
        }
        let local = ModelCoordinates.geometryLocal(fromOpenSCAD: SIMD3(pin.x, pin.y, pin.z), placement: placement)
        var normal = SIMD3<Float>(Float(pin.normalX), Float(pin.normalY), Float(pin.normalZ))
        let length = simd_length(normal)
        if !length.isFinite || length < 1e-8 {
            normal = SIMD3<Float>(0, 0, 1)
        } else {
            normal /= length
        }
        // Use the actual surface orientation when the dot lies on the mesh.
        if let mesh {
            let p = SIMD3<Float>(Float(pin.x), Float(pin.y), Float(pin.z))
            let tolerance = max(0.25, modelRadius * 0.02)
            var closest = tolerance
            var chosen: SIMD3<Float>?
            for t in mesh.triangles {
                let a = SIMD3<Float>(t.a.x, t.a.y, t.a.z)
                let b = SIMD3<Float>(t.b.x, t.b.y, t.b.z)
                let c = SIMD3<Float>(t.c.x, t.c.y, t.c.z)
                let lo = simd_min(a, simd_min(b, c)) - SIMD3<Float>(repeating: closest)
                let hi = simd_max(a, simd_max(b, c)) + SIMD3<Float>(repeating: closest)
                if any(p .< lo) || any(p .> hi) { continue }
                let cross = simd_cross(b - a, c - a)
                let l = simd_length(cross)
                if l < 1e-10 { continue }
                let d = simd_length(p - closestPoint(p, a, b, c))
                if d < closest || (chosen == nil && d <= closest) {
                    closest = d
                    var n = cross / l
                    if simd_dot(n, normal) < 0 { n = -n }
                    chosen = n
                }
            }
            if let chosen { normal = chosen }
        }

        let helper = abs(normal.z) < 0.9 ? SIMD3<Float>(0, 0, 1) : SIMD3<Float>(1, 0, 0)
        let u = simd_normalize(simd_cross(helper, normal))
        let v = simd_cross(normal, u)

        let group = SCNNode()
        group.name = "laser"
        group.position = SCNVector3(local.x, local.y, local.z)

        let coreRadius = max(0.7, modelRadius * 0.021)
        let haloRadius = coreRadius * 2.8
        let origin = SIMD3<Float>(Float(pin.x), Float(pin.y), Float(pin.z))

        // Keep only nearby triangles so projecting the decal stays fast.
        var nearby: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = []
        if let mesh {
            let reach = haloRadius * 1.6
            let lo = origin - SIMD3<Float>(repeating: reach)
            let hi = origin + SIMD3<Float>(repeating: reach)
            for t in mesh.triangles {
                let a = SIMD3<Float>(t.a.x, t.a.y, t.a.z)
                let b = SIMD3<Float>(t.b.x, t.b.y, t.b.z)
                let c = SIMD3<Float>(t.c.x, t.c.y, t.c.z)
                let tmin = simd_min(a, simd_min(b, c))
                let tmax = simd_max(a, simd_max(b, c))
                if tmin.x > hi.x || tmin.y > hi.y || tmin.z > hi.z || tmax.x < lo.x || tmax.y < lo.y || tmax.z < lo.z { continue }
                nearby.append((a - origin, b - origin, c - origin))
            }
        }

        func surfacePoint(_ x: Float, _ y: Float, lift: Float) -> SIMD3<Float> {
            let flat = u * x + v * y
            let start = flat + normal * haloRadius
            var best: Float?
            for (a, b, c) in nearby {
                let e1 = b - a
                let e2 = c - a
                let d = -normal
                let p = simd_cross(d, e2)
                let det = simd_dot(e1, p)
                if abs(det) < 1e-9 { continue }
                let inv = 1 / det
                let s = start - a
                let bu = simd_dot(s, p) * inv
                if bu < -0.0001 || bu > 1.0001 { continue }
                let q = simd_cross(s, e1)
                let bv = simd_dot(d, q) * inv
                if bv < -0.0001 || bu + bv > 1.0001 { continue }
                let t = simd_dot(e2, q) * inv
                if t >= 0 && t <= haloRadius * 2 {
                    if best == nil || abs(t - haloRadius) < abs(best! - haloRadius) {
                        best = t
                    }
                }
            }
            let hit = best.map { start - normal * $0 } ?? flat
            return hit + normal * lift
        }

        let base = LaserColor.rgb(pin.color)
        let color = LaserColor.nsColor(pin.color)

        func material(_ c: NSColor) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = c
            m.emission.contents = c
            m.isDoubleSided = true
            m.writesToDepthBuffer = false
            m.readsFromDepthBuffer = true
            m.locksAmbientWithDiffuse = false
            return m
        }

        func disc(radius: Float, lift: Float, rings: Int, segments: Int) -> SCNGeometry {
            var positions: [SCNVector3] = []
            var uv: [CGPoint] = []
            var indices: [Int32] = []
            let center = surfacePoint(0, 0, lift: lift)
            positions.append(SCNVector3(center.x, center.y, center.z))
            uv.append(CGPoint(x: 0.5, y: 0.5))
            for r in 1...rings {
                let f = Float(r) / Float(rings)
                for s in 0..<segments {
                    let angle = Float(s) / Float(segments) * 2 * .pi
                    let x = cos(angle) * f
                    let y = sin(angle) * f
                    let p = surfacePoint(x * radius, y * radius, lift: lift)
                    positions.append(SCNVector3(p.x, p.y, p.z))
                    uv.append(CGPoint(x: CGFloat(0.5 + x * 0.5), y: CGFloat(0.5 + y * 0.5)))
                }
            }
            for s in 0..<segments {
                indices.append(contentsOf: [0, Int32(1 + s), Int32(1 + (s + 1) % segments)])
            }
            if rings > 1 {
                for r in 1..<rings {
                    let inner = 1 + (r - 1) * segments
                    let outer = 1 + r * segments
                    for s in 0..<segments {
                        let n = (s + 1) % segments
                        let a = Int32(inner + s), b = Int32(outer + s)
                        let c = Int32(inner + n), d = Int32(outer + n)
                        indices.append(contentsOf: [a, b, c, c, b, d])
                    }
                }
            }
            let normals = [SCNVector3](repeating: SCNVector3(normal.x, normal.y, normal.z), count: positions.count)
            let element = SCNGeometryElement(indices: indices, primitiveType: .triangles)
            return SCNGeometry(sources: [
                SCNGeometrySource(vertices: positions),
                SCNGeometrySource(normals: normals),
                SCNGeometrySource(textureCoordinates: uv)
            ], elements: [element])
        }

        let lift = max(0.08, modelRadius * 0.0025)

        let haloGeometry = disc(radius: haloRadius, lift: lift, rings: 3, segments: 32)
        let haloMaterial = material(color)
        if let image = haloTexture(base) {
            haloMaterial.diffuse.contents = image
            haloMaterial.emission.contents = NSColor.black
            haloMaterial.transparent.contents = NSColor.white
        }
        haloMaterial.blendMode = .alpha
        haloMaterial.transparencyMode = .aOne
        haloGeometry.materials = [haloMaterial]
        let halo = SCNNode(geometry: haloGeometry)
        halo.name = "laser-halo"
        halo.renderingOrder = 10
        halo.castsShadow = false
        group.addChildNode(halo)

        let coreGeometry = disc(radius: coreRadius, lift: lift * 1.6, rings: 2, segments: 32)
        coreGeometry.materials = [material(color)]
        let core = SCNNode(geometry: coreGeometry)
        core.name = "laser-core"
        core.renderingOrder = 11
        core.castsShadow = false
        group.addChildNode(core)

        // A tiny brighter center gives the spot the intense look of a laser.
        let hot = NSColor(
            srgbRed: base.x + (1 - base.x) * 0.55,
            green: base.y + (1 - base.y) * 0.55,
            blue: base.z + (1 - base.z) * 0.55,
            alpha: 1
        )
        let hotGeometry = disc(radius: coreRadius * 0.38, lift: lift * 2.2, rings: 1, segments: 20)
        hotGeometry.materials = [material(hot)]
        let hotNode = SCNNode(geometry: hotGeometry)
        hotNode.name = "laser-hotspot"
        hotNode.renderingOrder = 12
        hotNode.castsShadow = false
        group.addChildNode(hotNode)

        if let label = makeLabel(pin.label, color: pin.color, height: CGFloat(coreRadius * 2.1)) {
            let anchor = SCNNode()
            anchor.name = "laser-label"
            anchor.simdPosition = normal * max(haloRadius, 1)
            anchor.constraints = [SCNBillboardConstraint()]
            anchor.addChildNode(label)
            group.addChildNode(anchor)
        }

        addHitSphere(to: group, radius: CGFloat(max(haloRadius * 1.15, 3.5)))
        return group
    }

    /// Adds a generous invisible hit-test sphere so grabbing a laser dot with the mouse feels effortless.
    private static func addHitSphere(to group: SCNNode, radius: CGFloat) {
        let sphere = SCNSphere(radius: radius)
        sphere.segmentCount = 12
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = NSColor.white
        m.colorBufferWriteMask = []
        m.writesToDepthBuffer = false
        m.readsFromDepthBuffer = false
        sphere.materials = [m]
        let hitNode = SCNNode(geometry: sphere)
        hitNode.name = "pin-hit"
        hitNode.castsShadow = false
        group.addChildNode(hitNode)
    }

    private static func closestPoint(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d5 >= 0 && d6 <= d5 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
            let denominator = (d4 - d3) + (d5 - d6)
            if abs(denominator) < 1e-12 { return b }
            return b + (c - b) * ((d4 - d3) / denominator)
        }
        let denominator = va + vb + vc
        if abs(denominator) < 1e-12 { return a }
        return a + ab * (vb / denominator) + ac * (vc / denominator)
    }

    private static func makeLabel(_ title: String, color: String, height: CGFloat) -> SCNNode? {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let text = title as NSString
        let textSize = text.size(withAttributes: attributes)
        let width = Int(ceil(textSize.width)) + 40
        let pixelHeight = 38
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: pixelHeight,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: width, height: pixelHeight).fill()
        NSColor(calibratedWhite: 0.08, alpha: 0.78).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: width, height: pixelHeight), xRadius: 10, yRadius: 10).fill()
        LaserColor.nsColor(color).setFill()
        NSBezierPath(ovalIn: NSRect(x: 10, y: 13, width: 12, height: 12)).fill()
        text.draw(at: NSPoint(x: 29, y: (CGFloat(pixelHeight) - textSize.height) / 2), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = rep.cgImage else { return nil }

        let plane = SCNPlane(width: height * CGFloat(width) / CGFloat(pixelHeight), height: height)
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.isDoubleSided = true
        material.blendMode = .alpha
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = false
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.position = SCNVector3(plane.width / 2 + height * 0.9, height * 0.8, 0)
        node.renderingOrder = 20
        node.castsShadow = false
        return node
    }

    private static func haloTexture(_ c: SIMD3<Double>) -> CGImage? {
        let size = 128
        var data = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) + 0.5) / Double(size) * 2 - 1
                let dy = (Double(y) + 0.5) / Double(size) * 2 - 1
                let r = sqrt(dx * dx + dy * dy)
                guard r < 1 else { continue }
                let glow = 0.62 * exp(-r * r * 4.0) * (1 - r)
                let ringOffset = (r - 0.72) / 0.055
                let ring = 0.38 * exp(-ringOffset * ringOffset)
                let alpha = min(1, glow + ring)
                let i = (y * size + x) * 4
                data[i] = UInt8(max(0, min(255, c.x * alpha * 255)))
                data[i + 1] = UInt8(max(0, min(255, c.y * alpha * 255)))
                data[i + 2] = UInt8(max(0, min(255, c.z * alpha * 255)))
                data[i + 3] = UInt8(max(0, min(255, alpha * 255)))
            }
        }
        let provider = CGDataProvider(data: Data(data) as CFData)
        guard let provider else { return nil }
        return CGImage(
            width: size, height: size,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

struct LaserColorMenu: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        Menu {
            Button {
                store.selectLaserColor(nil)
            } label: {
                if store.manualLaserChoice == nil {
                    Label("Auto-cycle colors", systemImage: "checkmark")
                } else {
                    Text("Auto-cycle colors")
                }
            }
            Divider()
            ForEach(LaserColor.all, id: \.self) { name in
                Button {
                    store.selectLaserColor(name)
                } label: {
                    Text((store.laserColor == name ? "● " : "") + LaserColor.title(name))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(LaserColor.swiftUI(store.laserColor))
                    .frame(width: 9, height: 9)
                Text(LaserColor.title(store.laserColor))
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(store.awaitingPin)
        .help("Choose a laser color or auto-cycle")
    }
}
