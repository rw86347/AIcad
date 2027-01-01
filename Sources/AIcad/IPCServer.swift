import Foundation
import Network
import AppKit
import SceneKit
import Metal

// MARK: - Viewport registry

/// Keeps a weak reference to the live SceneKit viewport so the IPC server can snapshot it.
@MainActor
final class ViewportRegistry {
    static let shared = ViewportRegistry()
    weak var view: SCNView?
    weak var coordinator: SceneKitContainer.Coordinator?
}

// MARK: - HTTP types

struct IPCRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

struct IPCResponse {
    var status: Int
    var contentType: String
    var body: Data

    static func json(_ object: Any, status: Int = 200) -> IPCResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        return IPCResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    static func error(_ message: String, status: Int) -> IPCResponse {
        json(["ok": false, "error": message], status: status)
    }

    func serialized() -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 202: reason = "Accepted"
        case 400: reason = "Bad Request"
        case 404: reason = "Not Found"
        case 405: reason = "Method Not Allowed"
        case 409: reason = "Conflict"
        case 500: reason = "Internal Server Error"
        default: reason = "OK"
        }
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n"
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

// MARK: - Server

/// Minimal HTTP/1.1 server bound to 127.0.0.1 only, so local tools can drive AIcad and read snapshots.
final class IPCServer: @unchecked Sendable {
    static let shared = IPCServer()
    static let defaultPort: UInt16 = 47821

    private let queue = DispatchQueue(label: "com.rodgerwilson.aicad.ipc")
    private var listener: NWListener?
    private(set) var port: UInt16 = IPCServer.defaultPort
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    private init() {}

    static func configuredPort() -> UInt16 {
        if let raw = ProcessInfo.processInfo.environment["AICAD_IPC_PORT"], let value = UInt16(raw.trimmingCharacters(in: .whitespaces)), value > 0 {
            return value
        }
        let saved = UserDefaults.standard.integer(forKey: "aicad.ipcPort")
        if saved > 0, saved <= 65535 {
            return UInt16(saved)
        }
        return defaultPort
    }

    func start(port requested: UInt16? = nil) {
        queue.async {
            self.startLocked(port: requested ?? Self.configuredPort())
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for (_, connection) in self.connections {
                connection.cancel()
            }
            self.connections.removeAll()
        }
    }

    private func startLocked(port requested: UInt16) {
        listener?.cancel()
        listener = nil
        guard let nwPort = NWEndpoint.Port(rawValue: requested) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host("127.0.0.1"), port: nwPort)
        do {
            let newListener = try NWListener(using: params)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    NSLog("AIcad IPC listening on 127.0.0.1:\(requested)")
                case .failed(let error):
                    NSLog("AIcad IPC failed: \(error)")
                default:
                    break
                }
            }
            newListener.start(queue: queue)
            listener = newListener
            port = requested
        } catch {
            NSLog("AIcad IPC could not start: \(error)")
        }
    }

    private func accept(_ connection: NWConnection) {
        // Defense in depth: only serve loopback peers.
        if case let .hostPort(host, _) = connection.endpoint {
            let text = "\(host)"
            if !(text.hasPrefix("127.") || text == "::1" || text.hasPrefix("::ffff:127.")) {
                connection.cancel()
                return
            }
        }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.connections[id] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            if let request = Self.parse(buffer) {
                Task {
                    let response = await IPCRouter.route(request)
                    self.send(response, on: connection)
                }
                return
            }
            if buffer.count > 32 << 20 {
                self.send(.error("Request too large", status: 400), on: connection)
                return
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: buffer)
        }
    }

    private func send(_ response: IPCResponse, on connection: NWConnection) {
        connection.send(content: response.serialized(), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Returns a request once headers and the full Content-Length body have arrived.
    static func parse(_ buffer: Data) -> IPCRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = buffer.range(of: separator) else { return nil }
        let headerData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0]).uppercased()
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = range.upperBound
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        if available < length { return nil }
        let bodyEnd = buffer.index(bodyStart, offsetBy: length)
        let body = buffer.subdata(in: bodyStart..<bodyEnd)

        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            let queryString = String(target[target.index(after: q)...])
            for pair in queryString.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                let key = kv[0].removingPercentEncoding ?? kv[0]
                let value = kv.count > 1 ? (kv[1].removingPercentEncoding ?? kv[1]) : ""
                query[key] = value
            }
        }
        if path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return IPCRequest(method: method, path: path, query: query, headers: headers, body: body)
    }
}

// MARK: - Router

enum IPCRouter {
    static func route(_ request: IPCRequest) async -> IPCResponse {
        switch (request.method, request.path) {
        case ("GET", "/health"), ("GET", "/status"), ("GET", "/"):
            return await status()
        case ("GET", "/messages"):
            return await messages()
        case ("POST", "/prompt"):
            return await prompt(request)
        case ("POST", "/ai/stop"):
            return await stopAIEndpoint()
        case ("POST", "/chat/assistant"):
            return await postAssistantMessageEndpoint(request)
        case ("POST", "/scad"):
            return await scad(request)
        case ("POST", "/clear"):
            return await clear()
        case ("POST", "/review"):
            return await review()
        case ("POST", "/save"):
            return await saveFile(request)
        case ("POST", "/open"):
            return await openFile(request)
        case ("GET", "/render.png"):
            return await renderPNG(request)
        case ("POST", "/import"):
            return await importModel(request)
        case ("POST", "/pin"):
            return await pin(request)
        case ("POST", "/pin/confirm"):
            return await pinConfirm(request)
        case ("POST", "/pin/cancel"):
            return await pinCancelPending(request)
        case ("POST", "/pin/nudge"):
            return await pinNudge(request)
        case ("POST", "/pin/align"):
            return await pinAlign(request)
        case ("POST", "/hole/drill"):
            return await holeDrill(request)
        case ("POST", "/overlay"):
            return await overlaySet(request)
        case ("POST", "/overlay/nudge"):
            return await overlayNudge(request)
        case ("POST", "/overlay/clear"):
            return await overlayClear()
        case ("POST", "/overlay/send"):
            return await overlaySend(request)
        case ("POST", "/undo"):
            return await stepHistory(undo: true)
        case ("POST", "/redo"):
            return await stepHistory(undo: false)
        case ("GET", "/history"):
            return await historyList()
        case ("POST", "/history"):
            return await jumpHistory(request)
        case ("POST", "/pins/clear"):
            return await clearPins()
        case ("GET", "/features"):
            return await featuresEndpoint()
        case ("POST", "/analyze/contact"):
            return await analyzeContactEndpoint(request)
        case ("POST", "/analyze/spline"):
            return await analyzeSplineEndpoint(request)
        case ("POST", "/analyze/assembly-fit"):
            return await analyzeAssemblyFitEndpoint(request)
        case ("POST", "/repair/reconstruct-feature"):
            return await reconstructFeatureEndpoint(request)
        case ("POST", "/fit-test"):
            return await fitTestEndpoint(request)
        case ("POST", "/camera/inspect"), ("GET", "/camera/inspect"):
            return await cameraInspectEndpoint(request)
        case ("POST", "/holes/wizard/start"):
            return await holesWizardStartEndpoint(request)
        case ("POST", "/holes/wizard/answer"):
            return await holesWizardAnswerEndpoint(request)
        case ("POST", "/holes/verify"):
            return await holesVerifyEndpoint(request)
        case ("POST", "/proof/modal"), ("GET", "/proof/modal"):
            return await proofModalEndpoint(request)
        case ("POST", "/drawing/2d"):
            return await drawing2DEndpoint(request)
        case ("POST", "/export/dxf"):
            return await exportDXFEndpoint(request)
        case ("POST", "/question/answer"):
            return await questionAnswerEndpoint(request)
        case ("POST", "/question/other"):
            return await questionOtherEndpoint(request)
        case ("POST", "/mockup/answer"):
            return await mockupAnswerEndpoint(request)
        case ("GET", "/parts/opacity"):
            return await partsOpacityGet(request)
        case ("POST", "/parts/opacity"):
            return await partsOpacitySet(request)
        case ("POST", "/parts/appearance"), ("GET", "/parts/appearance"):
            return request.method == "GET" ? await partsOpacityGet(request) : await partsOpacitySet(request)
        case ("POST", "/parts/opacity/reset"):
            return await partsOpacityReset(request)
        case ("POST", "/parts/select"):
            return await partsSelect(request)
        case ("POST", "/part/transform"):
            return await partTransformEndpoint(request)
        case ("GET", "/part/transform"):
            return await partTransformGet()
        case ("POST", "/code/panel"), ("GET", "/code/panel"):
            return await codePanelEndpoint(request)
        case ("GET", "/tabs"):
            return await listTabs()
        case ("POST", "/tabs"):
            return await createTab(request)
        case ("POST", "/actions"):
            return await executeActions(request)
        case ("POST", "/tabs/select"):
            return await selectTab(request)
        case ("POST", "/tabs/rename"):
            return await renameTab(request)
        case ("POST", "/tabs/duplicate"):
            return await duplicateTab(request)
        case ("POST", "/tabs/delete"):
            return await deleteTab(request)
        case (_, "/health"), (_, "/status"), (_, "/messages"), (_, "/prompt"), (_, "/scad"), (_, "/clear"), (_, "/render.png"):
            return .error("Method \(request.method) is not allowed for \(request.path)", status: 405)
        default:
            return .error("Unknown endpoint \(request.path)", status: 404)
        }
    }

    @MainActor
    private static func store() -> CADStore? {
        CADStore.shared
    }

    @MainActor
    private static func statusObject(_ store: CADStore) -> [String: Any] {
        var obj: [String: Any] = [
            "ok": true,
            "app": "AIcad",
            "status": store.statusText,
            "busy": store.isSending || store.isRendering || store.isOpeningProject || store.isRenderingProjectTabs || store.pendingSaveCount > 0,
            "renderingProjectTabs": store.isRenderingProjectTabs,
            "backgroundProgress": store.backgroundProgress,
            "askingGrok": store.isSending,
            "openSCADCodeShown": store.showOpenSCADCode,
            "openSCADCodeInMainWindow": AIcadUILayout.showsOpenSCADCodeInMainWindow,
            "activeTabIsMockup": store.activeTabIsMockup,
            "rendering": store.isRendering,
            "model": store.settings.model,
            "project": store.project.name,
            "openSCADPath": store.settings.resolvedOpenSCADPath ?? NSNull(),
            "hasAPIKey": store.settings.hasAPIKey,
            "messageCount": store.messages.count,
            "scadCode": store.project.scadCode,
            "lastError": (store.compileError ?? store.chatError) ?? NSNull(),
            "compileError": store.compileError ?? NSNull(),
            "chatError": store.chatError ?? NSNull(),
            "ipcPort": Int(IPCServer.shared.port),
            "viewportAttached": ViewportRegistry.shared.view != nil,
            "autoVisualReview": store.settings.autoVisualReview,
            "activeStage": store.activeStage,
            "liveReasoningChars": store.liveReasoning.count,
            "liveReplyChars": store.liveReply.count,
            "awaitingPin": store.awaitingPin,
            "pinPrompt": store.pinPrompt ?? NSNull(),
            "pinColor": store.laserColor,
            "pinPlacementMode": store.pinPlacementMode,
            "pendingPin": store.pendingPin.map(pinObject) ?? NSNull(),
            "pinAxisLock": store.pinAxisLock.rawValue,
            "overlay": store.overlay.map(overlayObject) ?? NSNull(),
            "partTransform": store.partTransformReport(),
            "hiddenParts": store.viewportParts.filter { store.isPartHidden($0.id) }.map(\.name),
            "moveOverlayMode": store.moveOverlayMode,
            "awaitingConfirmation": store.awaitingConfirmation,
            "pins": store.pins.map(pinObject),
            "historyCount": store.historyCount,
            "historyIndex": store.historyIndex,
            "canUndo": store.canUndo,
            "canRedo": store.canRedo,
            "importedAsset": store.importedAsset.map(assetObject) ?? NSNull(),
            "bellEnabled": SoundNotifier.isEnabled,
            "activeTabName": store.activeTabName,
            "activeTabSlug": store.activeTabSlug,
            "activeTabID": store.activeTabID.uuidString,
            "tabCount": store.tabs.count,
            "fitTest": store.lastFitTestReport.map { [
                "overallPass": $0.overallPass,
                "passCount": $0.passCount,
                "failCount": $0.failCount,
                "summaryLine": $0.summaryLine
            ] } as Any,
            "recentProjects": store.recentProjects
        ]
        if let stats = store.stats {
            obj["sizeX"] = stats.sizeX
            obj["sizeY"] = stats.sizeY
            obj["sizeZ"] = stats.sizeZ
            obj["triangleCount"] = stats.triangleCount
            obj["renderSeconds"] = stats.duration
            obj["stlFormat"] = stats.format
        } else {
            obj["sizeX"] = NSNull()
            obj["sizeY"] = NSNull()
            obj["sizeZ"] = NSNull()
            obj["triangleCount"] = NSNull()
        }
        return obj
    }


    static func pinObject(_ pin: PinPoint) -> [String: Any] {
        [
            "id": pin.id.uuidString,
            "label": pin.label,
            "x": pin.x, "y": pin.y, "z": pin.z,
            "normalX": pin.normalX, "normalY": pin.normalY, "normalZ": pin.normalZ,
            "color": pin.color,
            "floating": pin.floating,
            "partID": pin.partID ?? NSNull(),
            "partName": pin.partName ?? NSNull()
        ]
    }

    static func assetObject(_ asset: ImportedAssetInfo) -> [String: Any] {
        [
            "fileName": asset.fileName,
            "originalName": asset.originalName,
            "format": asset.originalFormat,
            "rawMinX": asset.rawMinX, "rawMinY": asset.rawMinY, "rawMinZ": asset.rawMinZ,
            "rawMaxX": asset.rawMaxX, "rawMaxY": asset.rawMaxY, "rawMaxZ": asset.rawMaxZ,
            "sizeX": asset.sizeX, "sizeY": asset.sizeY, "sizeZ": asset.sizeZ,
            "centerX": asset.centerX, "centerY": asset.centerY,
            "triangleCount": asset.triangleCount,
            "normalizedBounds": asset.normalizedBoundsText
        ]
    }

    private static func number(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func waitUntilIdle() async {
        try? await Task.sleep(nanoseconds: 400_000_000)
        for _ in 0..<1200 {
            let busy = await MainActor.run { store()?.isBusy ?? false }
            if !busy { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private static func importModel(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let path = body["path"] as? String, !path.isEmpty else {
            return .error("Body must be JSON with a \"path\" string", status: 400)
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .error("File not found: \(path)", status: 404)
        }
        let info = await MainActor.run { store() }
        guard info != nil else { return .error("AIcad store is not ready", status: 500) }
        let asset = await CADStore.shared?.importModel(from: url)
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            var obj = statusObject(store)
            obj["imported"] = asset != nil
            obj["ok"] = asset != nil && store.compileError == nil
            if let asset { obj["bounds"] = assetObject(asset) }
            return .json(obj, status: asset == nil ? 422 : 200)
        }
    }

    private static func pin(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request),
              let x = number(body["x"]), let y = number(body["y"]), let z = number(body["z"]) else {
            return .error("Body must be JSON with numeric x, y, z", status: 400)
        }
        let label = body["label"] as? String
        let rawPartID = body["partID"] as? String
        let rawPartName = body["partName"] as? String
        let nx = number(body["normalX"]) ?? 0
        let ny = number(body["normalY"]) ?? 0
        let nz = number(body["normalZ"]) ?? 1
        let send = (body["sendToGrok"] as? Bool) ?? false
        let pending = (body["pending"] as? Bool) ?? false
        var snapToSurface = false
        var snapSpecified = false
        if let raw = body["snapToSurface"], !(raw is NSNull) {
            guard AIcadAction.isBoolean(raw), let value = raw as? NSNumber else {
                return .error("snapToSurface must be a boolean", status: 400)
            }
            snapToSurface = value.boolValue
            snapSpecified = true
        }
        if snapSpecified {
            guard [x, y, z].allSatisfy({ $0.isFinite && Float($0).isFinite }) else {
                return .error("x, y, z must be finite coordinates", status: 400)
            }
        }
        var color: String? = nil
        if let raw = body["color"], !(raw is NSNull) {
            guard let value = raw as? String, LaserColor.isSupported(value) else {
                return .error("color must be one of: " + LaserColor.all.joined(separator: ", "), status: 400)
            }
            color = LaserColor.normalize(value)
        }
        guard let store = await MainActor.run(body: { store() }) else {
            return .error("AIcad store is not ready", status: 500)
        }
        let pinColor = color
        var surfacePoint: (point: STLVector, normal: STLVector)? = nil
        if snapToSurface {
            surfacePoint = await MainActor.run {
                store.mesh?.nearestSurfacePoint(to: STLVector(x: Float(x), y: Float(y), z: Float(z)))
            }
            if surfacePoint == nil {
                return .error("Cannot snap the laser dot because the current tab has no rendered surface", status: 409)
            }
        }
        let finalX = surfacePoint.map { Double($0.point.x) } ?? x
        let finalY = surfacePoint.map { Double($0.point.y) } ?? y
        let finalZ = surfacePoint.map { Double($0.point.z) } ?? z
        let finalNX = surfacePoint.map { Double($0.normal.x) } ?? nx
        let finalNY = surfacePoint.map { Double($0.normal.y) } ?? ny
        let finalNZ = surfacePoint.map { Double($0.normal.z) } ?? nz
        let didSnap = snapToSurface
        let explicitFloat = snapSpecified && !snapToSurface
        let floating = await MainActor.run { () -> Bool in
            if didSnap { return false }
            if explicitFloat { return true }
            guard let mesh = store.mesh,
                  [x, y, z].allSatisfy({ $0.isFinite && Float($0).isFinite }),
                  let hit = mesh.nearestSurfacePoint(to: STLVector(x: Float(x), y: Float(y), z: Float(z))) else { return false }
            let dx = Double(hit.point.x) - x
            let dy = Double(hit.point.y) - y
            let dz = Double(hit.point.z) - z
            return (dx * dx + dy * dy + dz * dz).squareRoot() > 0.5
        }
        if pending {
            // Place a live pending dot without committing it, like a mouse click in laser dot mode.
            return await MainActor.run {
                if let pinColor { store.laserColor = pinColor }
                if store.pendingPin == nil, let label, !label.isEmpty { store.pendingPinLabel = label }
                if !store.isPinModeActive { store.pinPlacementMode = true }
                let resolvedPart = store.viewportParts.first(where: { $0.id == rawPartID || (rawPartName != nil && $0.name.lowercased() == rawPartName!.lowercased()) })
                store.setPendingPin(openSCAD: SIMD3(finalX, finalY, finalZ), normal: SIMD3(finalNX, finalNY, finalNZ), label: label, color: pinColor, partID: rawPartID ?? resolvedPart?.id, partName: rawPartName ?? resolvedPart?.name)
                store.pendingPin?.floating = floating
                if floating { store.moveOverlayMode = false }
                var obj = statusObject(store)
                obj["pending"] = true
                if didSnap { obj["snappedToSurface"] = true }
                return .json(obj)
            }
        }
        let resolvedPart = await MainActor.run {
            store.viewportParts.first(where: { $0.id == rawPartID || (rawPartName != nil && $0.name.lowercased() == rawPartName!.lowercased()) })
        }
        let placed = await store.placePin(label: label, x: finalX, y: finalY, z: finalZ, normalX: finalNX, normalY: finalNY, normalZ: finalNZ, sendToGrok: send, color: color, floating: floating, partID: rawPartID ?? resolvedPart?.id, partName: rawPartName ?? resolvedPart?.name)
        return await MainActor.run {
            var obj = statusObject(store)
            obj["pin"] = pinObject(placed)
            if didSnap { obj["snappedToSurface"] = true }
            return .json(obj)
        }
    }

    static func overlayObject(_ o: OverlayState) -> [String: Any] {
        [
            "tabID": o.tabID.uuidString,
            "tabName": o.tabName,
            "tabSlug": o.tabSlug,
            "color": o.color,
            "opacity": o.opacity,
            "translateX": o.translateX, "translateY": o.translateY, "translateZ": o.translateZ,
            "rotateX": o.rotateX, "rotateY": o.rotateY, "rotateZ": o.rotateZ,
            "scale": o.scale,
            "lockX": o.lockX, "lockY": o.lockY, "lockZ": o.lockZ,
            "transform": o.transformText,
            "call": o.callText
        ]
    }

    private static func vector3(_ value: Any?) -> [Double]? {
        if let arr = value as? [Any] {
            let nums = arr.compactMap { number($0) }
            return nums.count == 3 ? nums : nil
        }
        if let d = number(value) { return [d, d, d] }
        return nil
    }

    private static func pinConfirm(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        let force = body["sendToGrok"] as? Bool
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let hasPending = await MainActor.run { store.pendingPin != nil }
        guard hasPending else { return .error("There is no pending laser dot to confirm", status: 409) }
        await store.confirmPendingPin(sendToGrok: force)
        return await MainActor.run { .json(statusObject(store)) }
    }

    private static func pinCancelPending(_ request: IPCRequest) async -> IPCResponse {
        let exitMode = (jsonBody(request)?["exitMode"] as? Bool) ?? false
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            if exitMode {
                store.cancelPinMode()
                store.statusText = "Laser dot placement cancelled"
            } else {
                store.discardPendingPin()
            }
            return .json(statusObject(store))
        }
    }

    private static func overlaySet(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request) else { return .error("Body must be JSON", status: 400) }
        let key = (body["tab"] as? String) ?? (body["slug"] as? String) ?? (body["name"] as? String) ?? (body["id"] as? String)
        guard let key else { return .error("Body must include \"tab\" (name, slug, or id)", status: 400) }
        let color = body["color"] as? String
        let opacity = number(body["opacity"])
        let translate = vector3(body["translate"])
        let rotate = vector3(body["rotate"])
        let scale = number(body["scale"])
        let move = body["moveMode"] as? Bool
        var locks: [String: Bool] = [:]
        for name in ["lockX", "lockY", "lockZ"] {
            guard let value = body[name], !(value is NSNull) else { continue }
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                return .error(name + " must be a boolean", status: 400)
            }
            locks[name] = n.boolValue
        }
        let lockX = locks["lockX"], lockY = locks["lockY"], lockZ = locks["lockZ"]
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let ok = await store.activateOverlay(tabKey: key, color: color, opacity: opacity, translate: translate, rotate: rotate, scale: scale)
        return await MainActor.run {
            if ok, let move { store.moveOverlayMode = move }
            if ok, lockX != nil || lockY != nil || lockZ != nil {
                store.updateOverlay { s in
                    if let lockX { s.lockX = lockX }
                    if let lockY { s.lockY = lockY }
                    if let lockZ { s.lockZ = lockZ }
                }
            }
            var obj = statusObject(store)
            obj["ok"] = ok
            if !ok { obj["error"] = store.chatError ?? "Could not activate overlay" }
            return .json(obj, status: ok ? 200 : 422)
        }
    }

    private static func pinAlign(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        guard let store = await MainActor.run(body: { store() }) else {
            return .error("AIcad store is not ready", status: 500)
        }
        let movingArg = (body["movingPart"] as? String) ?? (body["movingPartID"] as? String)
        let fixedArg = (body["fixedPart"] as? String) ?? (body["fixedPartID"] as? String)
        let matchScale = (body["matchScale"] as? Bool) ?? true

        let resolved: (movingID: String, fixedID: String)? = await MainActor.run {
            let parts = store.viewportParts
            func resolve(_ arg: String?) -> String? {
                guard let arg, !arg.isEmpty else { return nil }
                if let p = parts.first(where: { $0.id == arg || $0.name.lowercased() == arg.lowercased() }) {
                    return p.id
                }
                return arg
            }
            if let m = resolve(movingArg), let f = resolve(fixedArg) {
                return (m, f)
            }
            if let first = store.pairedAlignmentCandidates.first {
                return (first.movingPartID, first.fixedPartID)
            }
            return nil
        }

        guard let resolved else {
            return .error("No matching paired laser dots found to align", status: 400)
        }

        guard let result = await store.applyPairedDotAlignment(
            movingPartID: resolved.movingID,
            fixedPartID: resolved.fixedID,
            matchScale: matchScale
        ) else {
            return .error("Alignment could not be applied", status: 409)
        }

        return .json([
            "ok": true,
            "movingPartID": resolved.movingID,
            "fixedPartID": resolved.fixedID,
            "pairCount": result.pairCount,
            "scale": result.scale,
            "rmsErrorMm": result.rmsErrorMm,
            "maxErrorMm": result.maxErrorMm,
            "determinant": result.determinant,
            "matrix": result.matrix.m
        ])
    }

    private static func pinNudge(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        var deltas: [Double] = []
        for name in ["dx", "dy", "dz"] {
            guard let value = body[name], !(value is NSNull) else {
                deltas.append(0)
                continue
            }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                return .error(name + " must be a finite number", status: 400)
            }
            deltas.append(n.doubleValue)
        }
        let axisLockRaw = body["axisLock"] as? String
        if let axisLockRaw, PinAxisLock.normalize(axisLockRaw) == nil {
            return .error("axisLock must be one of free, x, y, z", status: 400)
        }
        let parsedLock = PinAxisLock.normalize(axisLockRaw)
        let d = deltas
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            guard store.pendingPin != nil else { return .error("There is no pending laser dot to nudge", status: 409) }
            if !store.isPinModeActive { store.pinPlacementMode = true }
            if let parsedLock { store.pinAxisLock = parsedLock }
            if d[0] != 0 || d[1] != 0 || d[2] != 0 {
                store.nudgePendingPin(dx: d[0], dy: d[1], dz: d[2])
            }
            return .json(statusObject(store))
        }
    }

    private static func analyzeSplineEndpoint(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        let tabName = body["tab"] as? String
        guard let store = await MainActor.run(body: { store() }) else {
            return .error("AIcad store is not ready", status: 500)
        }
        guard let result = await store.analyzeSpline(tabName: tabName) else {
            return .error("No rendered 3D mesh available on the requested tab", status: 422)
        }
        return .json(result.jsonObject())
    }

    private static func overlayNudge(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request) else { return .error("Body must be JSON", status: 400) }
        var deltas: [Double] = []
        for name in ["dx", "dy", "dz"] {
            guard let value = body[name], !(value is NSNull) else {
                deltas.append(0)
                continue
            }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                return .error(name + " must be a finite number", status: 400)
            }
            deltas.append(n.doubleValue)
        }
        let d = deltas
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            guard store.overlay != nil else { return .error("No overlay is active", status: 409) }
            store.nudgeOverlay(dx: d[0], dy: d[1], dz: d[2])
            return .json(statusObject(store))
        }
    }

    private static func overlayClear() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            store.clearOverlay()
            return .json(statusObject(store))
        }
    }

    private static func overlaySend(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        let instruction = body["instruction"] as? String
        let operation = (body["operation"] as? String)?.lowercased()
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let has = await MainActor.run { store.overlay != nil }
        guard has else { return .error("No overlay is active", status: 409) }
        await store.sendOverlayPlacement(instruction: instruction, operation: operation)
        await waitUntilIdle()
        return await MainActor.run { .json(statusObject(store)) }
    }

    private static func stepHistory(undo: Bool) async -> IPCResponse {
        let task: Task<Void, Never>? = await MainActor.run {
            guard let store = store() else { return nil }
            store.historyRenderTask = nil
            if undo { store.undo() } else { store.redo() }
            return store.historyRenderTask
        }
        await task?.value
        await waitUntilIdle()
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            return .json(statusObject(store))
        }
    }

    private static func jumpHistory(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let index = number(body["index"]) else {
            return .error("Body must be JSON with an \"index\" number", status: 400)
        }
        let task: Task<Void, Never>? = await MainActor.run {
            guard let store = store() else { return nil }
            store.historyRenderTask = nil
            store.jumpToHistory(Int(index))
            return store.historyRenderTask
        }
        await task?.value
        await waitUntilIdle()
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            return .json(statusObject(store))
        }
    }

    private static func clearPins() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            store.clearPins()
            return .json(statusObject(store))
        }
    }

    private static func historyList() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            let formatter = ISO8601DateFormatter()
            let items: [[String: Any]] = store.history.entries.enumerated().map { i, entry in
                [
                    "index": i,
                    "id": entry.id.uuidString,
                    "timestamp": formatter.string(from: entry.timestamp),
                    "summary": entry.summary,
                    "messageCount": entry.messageCount,
                    "pinCount": entry.pins.count,
                    "scadChars": entry.scadCode.count,
                    "current": i == store.history.index
                ]
            }
            return .json([
                "ok": true,
                "historyIndex": store.history.index,
                "historyCount": store.history.entries.count,
                "canUndo": store.canUndo,
                "canRedo": store.canRedo,
                "history": items
            ])
        }
    }


    // MARK: - Mesh features and contact analysis

    private static func featuresEndpoint() async -> IPCResponse {
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        await store.prepareAllTabFeatures()
        return await MainActor.run {
            var tabsOut: [[String: Any]] = []
            for tab in store.tabs {
                var entry: [String: Any] = ["name": tab.name, "slug": tab.slug, "active": tab.id == store.activeTabID]
                if let m = store.cachedMesh(forTab: tab.id), !m.triangles.isEmpty {
                    let summary = store.features(forTab: tab.id, mesh: m)
                    for (k, v) in summary.jsonObject() { entry[k] = v }
                    entry["text"] = summary.contextText(tabName: tab.name)
                } else {
                    entry["features"] = []
                    entry["note"] = "Tab has no rendered geometry"
                }
                tabsOut.append(entry)
            }
            let active = tabsOut.first { ($0["active"] as? Bool) == true } ?? [:]
            return .json(["ok": true, "activeTab": active, "tabs": tabsOut])
        }
    }

    private static func arr3(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z].map { ($0 * 10000).rounded() / 10000 } }

    private static func analysisVector3(_ value: Any?) -> SIMD3<Double>? {
        guard let arr = value as? [Any], arr.count >= 3 else { return nil }
        let nums = arr.prefix(3).compactMap { ($0 as? NSNumber)?.doubleValue }
        guard nums.count == 3 else { return nil }
        return SIMD3(nums[0], nums[1], nums[2])
    }

    private static func fitTestEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = (try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]) ?? [:]
        let mode = (body["mode"] as? String)?.lowercased()
        let tabName = body["tab"] as? String
        let assembly = body["assembly"] as? String
        let plate = body["plate"] as? String
        let partA = body["partA"] as? String
        let partB = body["partB"] as? String
        let process = body["process"] as? String

        if mode == "assembly" || mode == "single_tab" || mode == "multipart" {
            return await analyzeAssemblyFitEndpoint(request)
        }

        let report: FitTestReport? = await MainActor.run {
            Task {
                await store.runFitTest(
                    assemblyTabName: assembly,
                    plateTabName: plate,
                    partATabName: partA,
                    partBTabName: partB,
                    process: process,
                    appendChatSummary: false
                )
            }
        }.value
        if let report {
            return .json(report.jsonObject())
        }

        // Fallback to single-tab multi-part assembly fit-test when active tab has 2+ parts
        let asmReport: AssemblyFitTestReport? = await MainActor.run {
            Task {
                await store.runAssemblyFitTest(tabName: tabName ?? assembly, appendChatSummary: false)
            }
        }.value
        if let asmReport {
            return .json(asmReport.jsonObject())
        }

        return .error("No multi-part Assembly tab (2+ parts) or 3-tab adapter plate assembly was found.", status: 400)
    }


    private static func holesWizardStartEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let assembly = body["assembly"] as? String
        let plate = body["plate"] as? String
        let partA = body["partA"] as? String
        let partB = body["partB"] as? String
        let wizard: HoleWizardState? = await MainActor.run {
            Task {
                await store.startHoleWizard(
                    assemblyTabName: assembly,
                    plateTabName: plate,
                    partATabName: partA,
                    partBTabName: partB
                )
            }
        }.value
        guard let wizard else {
            return .error("Could not start hole wizard (no Assembly tab with adapter plate and 2 parts, or no holes detected).", status: 400)
        }
        var obj: [String: Any] = [
            "ok": true,
            "totalHoles": wizard.totalHoles,
            "holes": wizard.context.holes.map { $0.jsonObject() }
        ]
        if let current = wizard.currentHole {
            obj["currentHole"] = current.jsonObject()
        }
        return .json(obj)
    }

    private static func holesWizardAnswerEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let important = body["important"] as? Bool
        let holeIndex = body["holeIndex"] as? Int
        let allImportant = (body["allImportant"] as? Bool) ?? false
        let process = body["process"] as? String
        let showModal = (body["showModal"] as? Bool) ?? true
        let outcome: (wizard: HoleWizardState?, report: HoleVerificationReport?) = await MainActor.run {
            Task {
                await store.answerHoleWizard(
                    important: important,
                    holeIndex: holeIndex,
                    allImportant: allImportant,
                    process: process,
                    openModal: showModal
                )
            }
        }.value
        if let report = outcome.report {
            var obj = report.jsonObject()
            obj["ok"] = true
            obj["complete"] = true
            return .json(obj)
        }
        if let wizard = outcome.wizard {
            var obj: [String: Any] = [
                "ok": true,
                "complete": false,
                "totalHoles": wizard.totalHoles,
                "answeredCount": wizard.decisions.count
            ]
            if let current = wizard.currentHole {
                obj["currentHole"] = current.jsonObject()
            }
            return .json(obj)
        }
        return .json(["ok": true, "complete": true, "confirmedCount": 0])
    }

    private static func holesVerifyEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let holeIndices = (body["holeIndices"] as? [Any])?.compactMap { ($0 as? Int) ?? (($0 as? NSNumber)?.intValue) }
        let process = body["process"] as? String
        let postToChat = (body["postToChat"] as? Bool) ?? true
        let showModal = (body["showModal"] as? Bool) ?? true
        let assembly = body["assembly"] as? String
        let plate = body["plate"] as? String
        let partA = body["partA"] as? String
        let partB = body["partB"] as? String
        let report: HoleVerificationReport? = await MainActor.run {
            Task {
                await store.verifyHoles(
                    holeIndices: holeIndices,
                    process: process,
                    postToChat: postToChat,
                    openModal: showModal,
                    assemblyTabName: assembly,
                    plateTabName: plate,
                    partATabName: partA,
                    partBTabName: partB
                )
            }
        }.value
        guard let report else {
            return .error("Could not verify holes (no Assembly tab with adapter plate and 2 parts, or no holes detected).", status: 400)
        }
        var obj = report.jsonObject()
        obj["ok"] = true
        obj["modal"] = await MainActor.run { ProofModalState.shared.statusObject() }
        return .json(obj)
    }

    /// POST /proof/modal {"open": true|false, "page": 0..N, "hole": 1..N, "imagePath": "..."}
    /// GET /proof/modal reports whether the huge zoomable viewer is open and what it shows.
    private static func drawing2DEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { store() }) else {
            return .error("AIcad store is not ready", status: 500)
        }
        let body = jsonBody(request) ?? [:]
        let sourceTab = (body["source_tab"] as? String) ?? (body["sourceTab"] as? String) ?? (body["tab"] as? String)
        let title = body["title"] as? String
        let outputPath = (body["output_path"] as? String) ?? (body["outputPath"] as? String) ?? (body["path"] as? String)
        let exportDXF = (body["export_dxf"] as? Bool) ?? (body["exportDXF"] as? Bool) ?? (outputPath != nil)
        let select = (body["select"] as? Bool) ?? true
        let spec = body["spec"] as? [String: Any]

        guard let result = await store.create2DDrawing(
            sourceTabKey: sourceTab,
            title: title,
            spec: spec,
            select: select,
            autoExportDXF: exportDXF,
            dxfOutputPath: outputPath
        ) else {
            let err = await MainActor.run { store.chatError ?? "Failed to create 2D drawing" }
            return .error(err, status: 422)
        }
        let pngPath = await MainActor.run { store.projectDirectory.appendingPathComponent("2d_drawing_latest.png").path }
        var obj: [String: Any] = [
            "ok": true,
            "tab": result.tab.name,
            "title": result.doc.title,
            "sourceTab": result.doc.sourceTabName,
            "widthMm": result.doc.bounds.width,
            "heightMm": result.doc.bounds.height,
            "thicknessMm": result.doc.thicknessMm,
            "holeCount": result.doc.holes.count,
            "boltCircleCount": result.doc.boltCircles.count,
            "pngPath": pngPath,
            "pngBytes": result.png?.count ?? 0
        ]
        if let p = result.dxfPath { obj["dxfPath"] = p }
        if let s = result.dxfSummary {
            obj["dxfValid"] = s.isValid
            obj["dxfBytes"] = s.byteCount
            obj["dxfLayers"] = s.layers
            obj["dxfOuterEntities"] = s.outerEntityCount
            obj["dxfInnerCircles"] = s.innerCircleCount
            obj["dxfInnerPolylines"] = s.innerPolylineCount
        }
        return .json(obj)
    }

    private static func exportDXFEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { store() }) else {
            return .error("AIcad store is not ready", status: 500)
        }
        let body = jsonBody(request) ?? [:]
        let sourceTab = (body["source_tab"] as? String) ?? (body["sourceTab"] as? String) ?? (body["tab"] as? String)
        let outputPath = (body["output_path"] as? String) ?? (body["outputPath"] as? String) ?? (body["path"] as? String)
        guard let result = await store.exportWireEDMDXF(sourceTabKey: sourceTab, to: outputPath, postToChat: true) else {
            let err = await MainActor.run { store.chatError ?? "Failed to export Wire-EDM DXF" }
            return .error(err, status: 422)
        }
        return .json([
            "ok": true,
            "path": result.path,
            "valid": result.summary.isValid,
            "acadVersion": result.summary.acadVersion,
            "insUnits": result.summary.insUnits,
            "byteCount": result.summary.byteCount,
            "layers": result.summary.layers,
            "outerEntityCount": result.summary.outerEntityCount,
            "innerCircleCount": result.summary.innerCircleCount,
            "innerPolylineCount": result.summary.innerPolylineCount,
            "holeCount": result.doc.holes.count
        ])
    }

    private static func proofModalEndpoint(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        let wantsClose = (body["open"] as? Bool) == false || (body["close"] as? Bool) == true
        let requestedPage: Int? = (body["page"] as? Int) ?? ((body["page"] as? NSNumber)?.intValue)
        let requestedHole: Int? = (body["hole"] as? Int) ?? ((body["hole"] as? NSNumber)?.intValue)
        let page: Int? = requestedPage ?? requestedHole
        let imagePath = body["imagePath"] as? String
        if request.method == "GET" {
            return .json(await MainActor.run { var o = ProofModalState.shared.statusObject(); o["ok"] = true; return o })
        }
        let result: [String: Any] = await MainActor.run {
            let state = ProofModalState.shared
            if wantsClose {
                state.close()
            } else if let imagePath, let data = FileManager.default.contents(atPath: imagePath) {
                state.present(.singleImage(png: data, title: (imagePath as NSString).lastPathComponent, path: imagePath))
            } else if state.isOpen, state.content != nil, let page, body["latest"] == nil {
                state.select(page: page)
                ProofReportWindowController.shared.show()
                state.isOpen = true
            } else if let store = CADStore.shared {
                _ = store.openLatestProofModal(page: page ?? 0)
            }
            var o = state.statusObject()
            o["ok"] = true
            return o
        }
        return .json(result)
    }

    private static func cameraInspectEndpoint(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 503) }
        let views = ViewportSnapshot.parseViews(body)
        let post = (body["postToChat"] as? Bool) ?? false
        let result: CameraInspectResult? = await MainActor.run { store.cameraInspect(views: views, postToChat: post) }
        guard let result else { return .error("Could not capture inspection views (no model rendered or viewport not ready).", status: 400) }
        let format = ((body["format"] as? String) ?? request.query["format"] ?? "json").lowercased()
        if format == "png" {
            return IPCResponse(status: 200, contentType: "image/png", body: result.png)
        }
        let path = await MainActor.run { store.lastInspectionPath }
        var obj: [String: Any] = [
            "ok": true,
            "views": result.views,
            "width": result.width,
            "height": result.height,
            "pngBase64": result.png.base64EncodedString()
        ]
        if let path { obj["path"] = path }
        return .json(obj)
    }

    private static func analyzeContactEndpoint(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        struct Inputs {
            var meshA: STLMesh
            var meshB: STLMesh
            var idA: UUID
            var idB: UUID
            var nameA: String
            var nameB: String
            var placement: MeshPlacement
        }
        let tabAKey = (body["tabA"] as? String) ?? (body["a"] as? String)
        let tabBKey = (body["tabB"] as? String) ?? (body["b"] as? String) ?? (body["tab"] as? String)
        let prepared: (Inputs?, IPCResponse?) = await {
            await store.prepareAllTabFeatures()
            return await MainActor.run { () -> (Inputs?, IPCResponse?) in
                let tabA: ProjectTab?
                if let tabAKey { tabA = store.findTab(tabAKey) } else { tabA = store.activeTab }
                guard let a = tabA else { return (nil, .error("Unknown tabA", status: 404)) }
                let tabB: ProjectTab?
                if let tabBKey {
                    tabB = store.findTab(tabBKey)
                } else if let overlay = store.overlay {
                    tabB = store.tabs.first { $0.id == overlay.tabID }
                } else {
                    tabB = nil
                }
                guard let b = tabB else { return (nil, .error("No overlay is active; specify tabB (and optionally tabA).", status: 409)) }
                guard let meshA = store.cachedMesh(forTab: a.id), let meshB = store.cachedMesh(forTab: b.id) else {
                    return (nil, .error("Both tabs need rendered geometry", status: 422))
                }
                var placement = MeshPlacement.identity
                if tabBKey == nil, let overlay = store.overlay, overlay.tabID == b.id {
                    placement = MeshPlacement(overlay: overlay)
                }
                if let t = analysisVector3(body["translate"]) { placement.translate = t }
                if let r = analysisVector3(body["rotate"]) { placement.rotateDeg = r }
                if let s = (body["scale"] as? NSNumber)?.doubleValue, s > 0 { placement.scale = s }
                return (Inputs(meshA: meshA, meshB: meshB, idA: a.id, idB: b.id, nameA: a.name, nameB: b.name, placement: placement), nil)
            }
        }()
        guard let inputs = prepared.0 else { return prepared.1 ?? .error("Could not analyze contact", status: 500) }
        let report = await Task.detached(priority: .userInitiated) {
            MeshContactAnalyzer.analyze(meshA: inputs.meshA, meshB: inputs.meshB, placementB: inputs.placement, nameA: inputs.nameA, nameB: inputs.nameB)
        }.value
        return await MainActor.run {
            let placement = inputs.placement
            let baseFeatures = store.features(forTab: inputs.idA, mesh: inputs.meshA)
            let otherFeatures = store.features(forTab: inputs.idB, mesh: inputs.meshB).transformed(by: placement)
            let baseSide = baseFeatures.filtered(faceNormal: report.matingNormal)
            let otherSide = otherFeatures.filtered(faceNormal: -report.matingNormal)
            var obj: [String: Any] = ["ok": true]
            obj["contact"] = report.jsonObject()
            obj["matingFaceA"] = ["tab": inputs.nameA, "facing": arr3(report.matingNormal), "features": baseSide.jsonObject()]
            obj["matingFaceB"] = ["tab": inputs.nameB, "facing": arr3(-report.matingNormal), "features": otherSide.jsonObject(), "coordinateSystem": "\(inputs.nameA) coordinates (placement applied)"]
            obj["allFeaturesA"] = baseFeatures.jsonObject()
            obj["allFeaturesB"] = otherFeatures.jsonObject()
            obj["text"] = store.matingAnalysisText(report: report, baseTabID: inputs.idA, baseMesh: inputs.meshA, otherTabID: inputs.idB, otherMesh: inputs.meshB, placement: placement)
            return .json(obj)
        }
    }

    private static func listTabs() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            return .json([
                "ok": true,
                "activeTabID": store.activeTabID.uuidString,
                "activeTabName": store.activeTabName,
                "activeTabSlug": store.activeTabSlug,
                "tabCount": store.tabs.count,
                "tabs": store.tabSummaries()
            ])
        }
    }

    private static func tabKey(_ body: [String: Any]) -> String? {
        for key in ["id", "tab", "name", "slug"] {
            if let value = body[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    private static func createTab(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        let name = body["name"] as? String
        let select = (body["select"] as? Bool) ?? true
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let created: ProjectTab = await MainActor.run {
            let tab = store.addTab(name: name, select: false)
            return tab
        }
        if select {
            await store.selectTab(id: created.id)
        }
        return await MainActor.run {
            var obj = statusObject(store)
            obj["tab"] = store.tabSummaries().first { ($0["id"] as? String) == created.id.uuidString } ?? NSNull()
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    /// Executes create_tab actions locally through the same path as Grok replies.
    private static func executeActions(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let actions = body["actions"] as? [[String: Any]], !actions.isEmpty else {
            return .error("Body must be JSON with a nonempty actions array", status: 400)
        }
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let busy = await MainActor.run { store.isBusy }
        if busy { return .error("AIcad is busy", status: 409) }
        let tick = String(repeating: String(UnicodeScalar(96)), count: 3)
        var blocks: [String] = []
        for action in actions {
            guard let data = try? JSONSerialization.data(withJSONObject: action, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) else {
                return .error("Could not encode action", status: 400)
            }
            blocks.append(tick + "aicad-action" + String(UnicodeScalar(10)) + text + String(UnicodeScalar(10)) + tick)
        }
        let reply = blocks.joined(separator: String(UnicodeScalar(10)))
        let parsed = AIcadActionParser.parse(from: reply)
        guard parsed.count == actions.count, parsed.allSatisfy({ $0.action == "create_tab" || $0.action == "create_mockup" }) else {
            return .error("/actions accepts create_tab and create_mockup actions", status: 400)
        }
        await MainActor.run { store.isSending = true }
        await store.executeTabActions(in: reply, postMessage: (body["postMessage"] as? Bool) ?? false)
        return await MainActor.run {
            store.isSending = false
            let errors = store.tabs.compactMap { tab -> String? in
                store.tabRuntime[tab.id]?.compileError.map { tab.name + ": " + $0 }
            }
            var obj = statusObject(store)
            obj["ok"] = errors.isEmpty
            obj["errors"] = errors
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    private static func selectTab(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let key = tabKey(body) else {
            return .error("Body must be JSON with a tab name, slug, or id", status: 400)
        }
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let id: UUID? = await MainActor.run { store.findTab(key)?.id }
        guard let id else { return .error("No tab matches \(key)", status: 404) }
        await store.selectTab(id: id)
        return await MainActor.run {
            var obj = statusObject(store)
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    private static func renameTab(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let key = tabKey(body),
              let name = (body["newName"] as? String) ?? (body["to"] as? String) ?? ((body["id"] != nil || body["tab"] != nil || body["slug"] != nil) ? body["name"] as? String : nil),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Body must identify the tab and include the new name, e.g. id plus name", status: 400)
        }
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            guard let tab = store.findTab(key) else { return .error("No tab matches \(key)", status: 404) }
            let ok = store.renameTab(id: tab.id, to: name)
            var obj = statusObject(store)
            obj["ok"] = ok
            obj["tabs"] = store.tabSummaries()
            return .json(obj, status: ok ? 200 : 400)
        }
    }

    private static func duplicateTab(_ request: IPCRequest) async -> IPCResponse {
        let body = jsonBody(request) ?? [:]
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let id: UUID? = await MainActor.run {
            if let key = tabKey(body) { return store.findTab(key)?.id }
            return store.activeTabID
        }
        guard let id else { return .error("No matching tab", status: 404) }
        let copy = await MainActor.run { store.duplicateTab(id: id) }
        if let copy, (body["select"] as? Bool) ?? false {
            await store.selectTab(id: copy.id)
        }
        return await MainActor.run {
            var obj = statusObject(store)
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    private static func deleteTab(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let key = tabKey(body) else {
            return .error("Body must be JSON with a tab name, slug, or id", status: 400)
        }
        guard let store = await MainActor.run(body: { store() }) else { return .error("AIcad store is not ready", status: 500) }
        let id: UUID? = await MainActor.run { store.findTab(key)?.id }
        guard let id else { return .error("No tab matches \(key)", status: 404) }
        let count = await MainActor.run { store.tabs.count }
        guard count > 1 else { return .error("A project always keeps at least one tab", status: 409) }
        await store.deleteTab(id: id)
        return await MainActor.run {
            var obj = statusObject(store)
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    private static func status() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            return .json(statusObject(store))
        }
    }

    private static func messages() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            let formatter = ISO8601DateFormatter()
            let list: [[String: Any]] = store.messages.map { message in
                [
                    "id": message.id.uuidString,
                    "role": message.role.rawValue,
                    "text": message.text,
                    "date": formatter.string(from: message.date),
                    "isError": message.isError,
                    "appliedCode": message.appliedCode,
                    "questionPrompt": message.questionPrompt ?? NSNull(),
                    "questionOptions": message.questionOptions ?? NSNull(),
                    "questionAllowsOther": message.questionAllowsOther ?? NSNull(),
                    "selectedOption": message.selectedOption ?? NSNull()
                ]
            }
            return .json(["ok": true, "count": list.count, "messages": list])
        }
    }

    static func jsonBody(_ request: IPCRequest) -> [String: Any]? {
        guard !request.body.isEmpty else { return [:] }
        return (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
    }

    private static func prompt(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request) else { return .error("Body must be a JSON object", status: 400) }
        guard let prompt = (body["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty else {
            return .error("Missing \"prompt\"", status: 400)
        }
        let wait = (body["wait"] as? Bool) ?? true

        let started: Bool = await MainActor.run {
            guard let store = store() else { return false }
            if store.isSending { return false }
            store.messages.append(ChatMessage(role: .user, text: prompt))
            return true
        }
        guard started else { return .error("AIcad is busy with another AI request", status: 409) }

        if !wait {
            Task { @MainActor in
                await CADStore.shared?.askGrok()
            }
            return await MainActor.run {
                var obj = store().map(statusObject) ?? [:]
                obj["accepted"] = true
                return .json(obj, status: 202)
            }
        }

        let before = await MainActor.run { store()?.messages.count ?? 0 }
        await MainActor.run { store()?.isSending = true }
        await CADStore.shared_askGrok()
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            var obj = statusObject(store)
            let replies = store.messages.dropFirst(max(0, before - 1)).filter { $0.role == .assistant }
            let reply = replies.last
            obj["reply"] = reply?.text ?? NSNull()
            obj["appliedCode"] = reply?.appliedCode ?? false
            let failed = (reply?.isError ?? false) || store.compileError != nil
            obj["ok"] = !failed
            return .json(obj, status: failed && (reply?.isError ?? false) ? 502 : 200)
        }
    }

    private static func scad(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let code = body["code"] as? String else {
            return .error("Body must be JSON with a \"code\" string", status: 400)
        }
        await MainActor.run {
            guard let store = store() else { return }
            store.applyExternalSCAD(code)
        }
        await CADStore.shared_render()
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            var obj = statusObject(store)
            obj["ok"] = store.compileError == nil
            return .json(obj)
        }
    }

    private static func clear() async -> IPCResponse {
        await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            store.newProject()
            return .json(statusObject(store))
        }
    }


    private static func review() async -> IPCResponse {
        let started: Bool = await MainActor.run {
            guard let store = store(), !store.isBusy, store.mesh != nil else { return false }
            return true
        }
        guard started else { return .error("Nothing to review, or AIcad is busy", status: 409) }
        await CADStore.shared_review()
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            var obj = statusObject(store)
            obj["messages"] = store.messages.suffix(2).map { ["role": $0.role.rawValue, "text": $0.text] }
            return .json(obj)
        }
    }


    private static func saveFile(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let path = body["path"] as? String, !path.isEmpty else {
            return .error("Body must be JSON with a \"path\" string", status: 400)
        }
        let saving: (Task<Void, Never>?, Bool) = await MainActor.run {
            guard let store = store() else { return (nil, false) }
            return (store.save(to: URL(fileURLWithPath: path)), true)
        }
        guard saving.1 else { return .error("AIcad store is not ready", status: 500) }
        await saving.0?.value
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            var obj = statusObject(store)
            obj["sidecar"] = AIcadSessionContext.sidecarURL(for: URL(fileURLWithPath: path)).path
            return .json(obj)
        }
    }

    private static func openFile(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request), let path = body["path"] as? String, !path.isEmpty else {
            return .error("Body must be JSON with a \"path\" string", status: 400)
        }
        let opening = await MainActor.run { store()?.openFile(at: URL(fileURLWithPath: path)) }
        await opening?.value
        try? await Task.sleep(nanoseconds: 500_000_000)
        for _ in 0..<120 {
            let busy = await MainActor.run {
                guard let current = store() else { return false }
                return current.isRendering || current.isOpeningProject || current.isRenderingProjectTabs
            }
            if !busy { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            return .json(statusObject(store))
        }
    }

    private static func renderPNG(_ request: IPCRequest) async -> IPCResponse {
        let width = request.query["width"].flatMap { Int($0) }
        let height = request.query["height"].flatMap { Int($0) }
        let angle = request.query["angle"]?.lowercased()
        let yaw = request.query["yaw"].flatMap { Double($0) }
        let pitch = request.query["pitch"].flatMap { Double($0) }

        let snapshot: Data? = await MainActor.run {
            ViewportSnapshot.png(width: width, height: height, angle: angle, yaw: yaw, pitch: pitch)
        }
        if let snapshot {
            return IPCResponse(status: 200, contentType: "image/png", body: snapshot)
        }

        // Fallback: render with the OpenSCAD CLI if no viewport is attached.
        let (code, binary) = await MainActor.run { () -> (String, String?) in
            guard let store = store() else { return ("", nil) }
            return (store.project.scadCode, store.settings.resolvedOpenSCADPath)
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("No viewport is attached and there is no model to render", status: 404)
        }
        do {
            let png = try await OpenSCADEngine.renderPNG(scad: code, binary: binary, width: width ?? 1200, height: height ?? 900, angle: angle)
            return IPCResponse(status: 200, contentType: "image/png", body: png)
        } catch {
            return .error("Snapshot failed: \(error.localizedDescription)", status: 500)
        }
    }
}

extension CADStore {
    /// Helpers so the router can call MainActor methods from its async context.
    static func shared_askGrok() async {
        guard let store = await MainActor.run(body: { CADStore.shared }) else { return }
        await store.askGrok()
    }

    static func shared_review() async {
        guard let store = await MainActor.run(body: { CADStore.shared }) else { return }
        await store.visualReview(automatic: false)
    }

    static func shared_render() async {
        guard let store = await MainActor.run(body: { CADStore.shared }) else { return }
        await store.renderCurrent()
        store.recordManualEditIfNeeded()
    }
}

// MARK: - Snapshot

@MainActor
enum ViewportSnapshot {
    static func png(width: Int?, height: Int?, angle: String?, yaw: Double?, pitch: Double?) -> Data? {
        guard let view = ViewportRegistry.shared.view, let scene = view.scene else { return nil }
        let coordinator = ViewportRegistry.shared.coordinator

        let savedPointOfView = view.pointOfView
        let savedTransform = savedPointOfView?.transform
        var tempCamera: SCNNode?

        if angle != nil || yaw != nil || pitch != nil {
            let camera = SCNNode()
            camera.camera = savedPointOfView?.camera?.copy() as? SCNCamera ?? SCNCamera()
            scene.rootNode.addChildNode(camera)
            position(camera, angle: angle, yaw: yaw, pitch: pitch, coordinator: coordinator)
            view.pointOfView = camera
            tempCamera = camera
        }

        let w = max(64, min(width ?? Int(max(view.bounds.width, 1)), 4096))
        let h = max(64, min(height ?? Int(max(view.bounds.height, 1)), 4096))

        var image: NSImage?
        if let device = view.device ?? MTLCreateSystemDefaultDevice() {
            let renderer = SCNRenderer(device: device, options: nil)
            renderer.scene = scene
            renderer.pointOfView = view.pointOfView
            image = renderer.snapshot(atTime: 0, with: CGSize(width: w, height: h), antialiasingMode: .multisampling4X)
        }
        if image == nil {
            image = view.snapshot()
        }

        if let tempCamera {
            view.pointOfView = savedPointOfView
            if let savedPointOfView, let savedTransform {
                savedPointOfView.transform = savedTransform
            }
            tempCamera.removeFromParentNode()
        }

        guard let image else { return nil }
        return pngData(image)
    }

    /// Places a camera around the model. SceneKit is Y-up; the OpenSCAD Z axis points up.
    private static func position(_ camera: SCNNode, angle: String?, yaw: Double?, pitch: Double?, coordinator: SceneKitContainer.Coordinator?) {
        let radius = CGFloat(coordinator?.modelRadius ?? 40)
        let distance = max(80, radius * 3.2)
        let target = SCNVector3(0, CGFloat(coordinator?.modelCenterHeight ?? 0), 0)

        var yawDeg: Double
        var pitchDeg: Double
        switch angle ?? "" {
        case "front": yawDeg = 0; pitchDeg = 0
        case "back": yawDeg = 180; pitchDeg = 0
        case "side", "right": yawDeg = 90; pitchDeg = 0
        case "left": yawDeg = -90; pitchDeg = 0
        case "top": yawDeg = 0; pitchDeg = 89
        case "bottom": yawDeg = 0; pitchDeg = -89
        case "iso", "": yawDeg = 40; pitchDeg = 28
        default: yawDeg = 40; pitchDeg = 28
        }
        if let yaw { yawDeg = yaw }
        if let pitch { pitchDeg = pitch }

        let yawRad = yawDeg * .pi / 180
        let pitchRad = max(-89, min(89, pitchDeg)) * .pi / 180
        // yaw 0 looks from the front, which is OpenSCAD -Y, mapped to SceneKit +Z.
        let x = distance * CGFloat(sin(yawRad) * cos(pitchRad))
        let z = distance * CGFloat(cos(yawRad) * cos(pitchRad))
        let y = CGFloat(target.y) + distance * CGFloat(sin(pitchRad))
        camera.position = SCNVector3(x, y, z)
        camera.look(at: target)
    }

    static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}


// MARK: - Multiple-choice questions, mockup tabs, and the OpenSCAD code panel

extension IPCRouter {
    /// POST /question/answer {"option": "...", "messageID": "<uuid optional>", "optionIndex": 0, "send": true}
    static func questionAnswerEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let messageID = (body["messageID"] as? String).flatMap { UUID(uuidString: $0) }
        let send = (body["send"] as? Bool) ?? true
        var option = (body["option"] as? String) ?? (body["answer"] as? String)
        if option == nil, let idx = body["optionIndex"] as? Int {
            option = await MainActor.run {
                let m = messageID.flatMap { store.questionMessage(id: $0) } ?? store.latestUnansweredQuestion
                guard let opts = m?.questionOptions, idx >= 0, idx < opts.count else { return nil }
                return opts[idx]
            }
        }
        guard let option, !option.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Body must include \"option\" (or a valid \"optionIndex\")", status: 400)
        }
        let busy = await MainActor.run { store.isSending }
        if send && busy { return .error("AIcad is busy with another AI request", status: 409) }
        let ok = await MainActor.run { store.answerQuestion(messageID: messageID, option: option, sendToAI: send) }
        guard ok else { return .error("No open multiple-choice question matches", status: 404) }
        if send {
            let wait = (body["wait"] as? Bool) ?? true
            if wait {
                while await MainActor.run(body: { store.isSending }) {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
        }
        return await MainActor.run {
            var obj = statusObject(store)
            obj["answered"] = option
            return .json(obj)
        }
    }

    /// POST /question/other {"messageID": "<uuid optional>"} — same as clicking "Other…".
    static func questionOtherEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let messageID = (body["messageID"] as? String).flatMap { UUID(uuidString: $0) }
        let id: UUID? = await MainActor.run { messageID ?? store.latestUnansweredQuestion?.id }
        guard let id else { return .error("No open multiple-choice question", status: 404) }
        await MainActor.run { store.beginOtherAnswer(messageID: id) }
        return await MainActor.run { .json(statusObject(store)) }
    }

    /// POST /mockup/answer {"answer": "yes"|"no"|"other", "comments": "...", "tab": "<name|id optional>", "send": true}
    static func mockupAnswerEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let raw = ((body["answer"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let answer: CADStore.MockupAnswer?
        switch raw {
        case "yes", "y", "true": answer = .yes
        case "no", "n", "false": answer = .no
        case "other", "comments": answer = .other
        default: answer = nil
        }
        guard let answer else { return .error("\"answer\" must be yes, no, or other", status: 400) }
        let send = (body["send"] as? Bool) ?? true
        let comments = body["comments"] as? String
        let tabKey = (body["tab"] as? String) ?? (body["tabID"] as? String)
        let tabID: UUID? = await MainActor.run {
            if let tabKey { return store.findTab(tabKey)?.id }
            if store.activeTabIsMockup { return store.activeTabID }
            return store.tabs.first(where: { $0.isMockup })?.id
        }
        guard let tabID else { return .error("No temporary mockup tab is open", status: 404) }
        let busy = await MainActor.run { store.isSending }
        if send && busy { return .error("AIcad is busy with another AI request", status: 409) }
        let ok = await store.answerMockup(tabID: tabID, answer: answer, comments: comments, sendToAI: send)
        guard ok else { return .error("That tab is not a pending mockup", status: 404) }
        return await MainActor.run {
            var obj = statusObject(store)
            obj["tabs"] = store.tabSummaries()
            return .json(obj)
        }
    }

    /// GET/POST /code/panel {"show": true|false} — the View → Show OpenSCAD Code sheet.
    static func codePanelEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        await MainActor.run {
            if let show = body["show"] as? Bool {
                store.showOpenSCADCode = show
            } else if request.method == "POST", body["toggle"] as? Bool == true {
                store.showOpenSCADCode.toggle()
            }
        }
        return await MainActor.run {
            .json([
                "ok": true,
                "openSCADCodeShown": store.showOpenSCADCode,
                "openSCADCodeInMainWindow": AIcadUILayout.showsOpenSCADCodeInMainWindow
            ])
        }
    }
}


// MARK: - Per-part opacity (assembly / overlay views)

extension IPCRouter {
    static func partsOpacityGet(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        return await MainActor.run { .json(store.partOpacityReport()) }
    }

    /// POST /parts/opacity {"part": "Adapter Plate", "alpha": 0.3}  (alpha may also be a percent like 30)
    /// Optional "select": false leaves the current selection unchanged.
    static func partsOpacitySet(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        guard let part = (body["part"] as? String) ?? (body["name"] as? String) ?? (body["id"] as? String) else {
            return .error("Missing part", status: 400)
        }
        let rawAlpha: Double?
        if let d = body["alpha"] as? Double { rawAlpha = d }
        else if let i = body["alpha"] as? Int { rawAlpha = Double(i) }
        else if let d = body["opacity"] as? Double { rawAlpha = d }
        else if let s = body["alpha"] as? String, let d = Double(s.replacingOccurrences(of: "%", with: "")) { rawAlpha = d }
        else { rawAlpha = nil }
        let colorValue = body["color"]
        guard rawAlpha != nil || colorValue != nil else { return .error("Missing alpha or color", status: 400) }
        let select = (body["select"] as? Bool) ?? true
        return await MainActor.run {
            let parts = store.viewportParts
            let keys = store.mesh?.partKeys ?? []
            guard let match = PartOpacity.match(part, in: parts, keys: keys) else {
                return .error("No part named \(part). Parts: \(parts.map(\.name).joined(separator: ", "))", status: 404)
            }
            if let rawAlpha { store.setPartOpacity(id: match.id, alpha: PartOpacity.normalizeInput(rawAlpha)) }
            if let name = colorValue as? String {
                guard let rgb = PartPalette.rgb(named: name) else {
                    return .error("Unknown color \(name). Use a name like Steel Blue, Amber, Emerald, or #RRGGBB.", status: 400)
                }
                store.setPartColor(id: match.id, rgb: rgb)
            } else if let arr = colorValue as? [Double], arr.count >= 3 {
                store.setPartColor(id: match.id, rgb: arr.map { $0 > 1 ? $0 / 255 : $0 })
            } else if let arr = colorValue as? [Any] {
                let nums = arr.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
                if nums.count >= 3 { store.setPartColor(id: match.id, rgb: nums.map { $0 > 1 ? $0 / 255 : $0 }) }
            }
            if select { store.selectViewportPart(id: match.id) }
            return .json(store.partOpacityReport())
        }
    }

    static func partsOpacityReset(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        return await MainActor.run {
            store.resetAllPartOpacities()
            return .json(store.partOpacityReport())
        }
    }

    /// POST /parts/select {"part": "Transmission"} or {"part": null} to deselect.
    static func partsSelect(_ request: IPCRequest) async -> IPCResponse {
        guard let store = await MainActor.run(body: { CADStore.shared }) else {
            return .error("AIcad store is not ready", status: 503)
        }
        let body = jsonBody(request) ?? [:]
        let part = body["part"] as? String
        return await MainActor.run {
            guard let part, !part.isEmpty else {
                store.selectViewportPart(id: nil)
                return .json(store.partOpacityReport())
            }
            let parts = store.viewportParts
            guard let match = PartOpacity.match(part, in: parts, keys: store.mesh?.partKeys ?? []) else {
                return .error("No part named \(part)", status: 404)
            }
            store.selectViewportPart(id: match.id)
            return .json(store.partOpacityReport())
        }
    }

    private static func stopAIEndpoint() async -> IPCResponse {
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            let wasRunning = store.isSending || store.activeAITask != nil || store.grokTask != nil
            store.stopAI(appendNote: wasRunning)
            var obj = statusObject(store)
            obj["stopped"] = wasRunning
            return .json(obj)
        }
    }

    private static func postAssistantMessageEndpoint(_ request: IPCRequest) async -> IPCResponse {
        guard let body = jsonBody(request),
              let text = body["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .error("Body must be JSON with non-empty text", status: 400)
        }
        let sender = body["sender"] as? String
        let tab = body["tab"] as? String
        return await MainActor.run {
            guard let store = store() else { return .error("AIcad store is not ready", status: 500) }
            store.appendExternalAssistantMessage(text: text, sender: sender, tabName: tab)
            var obj = statusObject(store)
            obj["posted"] = true
            return .json(obj)
        }
    }
}
