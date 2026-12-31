import Foundation
import AppKit
import UniformTypeIdentifiers

extension CADStore {

    /// Opens the huge zoomable proof modal for any standalone PNG image (such as a 2D AutoCAD drawing).
    func openProofModal(imagePNG: Data, title: String, path: String? = nil) {
        ProofModalState.shared.present(.singleImage(png: imagePNG, title: title, path: path))
    }

    /// Resolves the best 3D plate tab to extract a 2D drawing / wire-EDM DXF from.
    func resolvePlateTabFor2D(named key: String?) -> ProjectTab? {
        if let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            if let exact = findTab(key), exact.drawing2D == nil {
                return exact
            }
        }
        if let active = activeTab, active.drawing2D == nil,
           !active.name.lowercased().contains("assembly"),
           !active.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return active
        }
        if let plate = tabs.first(where: {
            $0.drawing2D == nil &&
            !$0.name.lowercased().contains("assembly") &&
            ($0.name.lowercased().contains("adapter") ||
             $0.name.lowercased().contains("plate") ||
             $0.name.lowercased().contains("adaptor") ||
             $0.name.lowercased().contains("bracket") ||
             $0.name.lowercased().contains("flange"))
        }) {
            return plate
        }
        return tabs.first(where: { $0.drawing2D == nil && !$0.name.lowercased().contains("assembly") && !$0.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
    }

    /// Compiles/fetches the 3D mesh of a tab without disturbing the currently viewed tab.
    private func compileMeshFor2D(tab: ProjectTab) async -> STLMesh? {
        if tab.id == activeTabID, let m = mesh { return m }
        if let m = tabRuntime[tab.id]?.mesh { return m }
        guard !tab.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            writePartModules()
            let binary = settings.resolvedOpenSCADPath
            let res = try await OpenSCADEngine.compile(scad: tab.scadCode, binary: binary, assetsDirectory: assetsDirectory)
            var rt = tabRuntime[tab.id] ?? TabRuntimeState()
            rt.mesh = res.mesh
            rt.stats = RenderStats(
                sizeX: Double(res.mesh.bounds.sizeX),
                sizeY: Double(res.mesh.bounds.sizeY),
                sizeZ: Double(res.mesh.bounds.sizeZ),
                triangleCount: res.mesh.triangleCount,
                duration: res.duration,
                format: res.mesh.format.rawValue,
                minX: Double(res.mesh.bounds.minX), minY: Double(res.mesh.bounds.minY), minZ: Double(res.mesh.bounds.minZ),
                maxX: Double(res.mesh.bounds.maxX), maxY: Double(res.mesh.bounds.maxY), maxZ: Double(res.mesh.bounds.maxZ)
            )
            tabRuntime[tab.id] = rt
            return res.mesh
        } catch {
            return nil
        }
    }

    /// Extracts a 2D AutoCAD wire-EDM drawing from a 3D plate tab (or explicit JSON spec),
    /// creates/updates the "2D Drawing" tab, renders the green-on-black AutoCAD PNG, and optionally exports DXF.
    @discardableResult
    func create2DDrawing(
        sourceTabKey: String? = nil,
        title: String? = nil,
        spec: [String: Any]? = nil,
        select: Bool = true,
        autoExportDXF: Bool = false,
        dxfOutputPath: String? = nil,
        originTabID: UUID? = nil
    ) async -> (tab: ProjectTab, doc: Drawing2DDocument, png: Data?, dxfPath: String?, dxfSummary: DXFValidationSummary?)? {
        flushActiveTab()

        var doc: Drawing2DDocument
        if let spec, !spec.isEmpty {
            doc = Drawing2DExtractor.fromJSONSpec(spec, defaultTitle: title ?? "2D Drawing")
        } else {
            guard let plateTab = resolvePlateTabFor2D(named: sourceTabKey) else {
                chatError = "No 3D plate tab found to extract a 2D drawing from."
                return nil
            }
            guard let plateMesh = await compileMeshFor2D(tab: plateTab) else {
                chatError = "Could not compile \(plateTab.name) to extract its 2D profile."
                return nil
            }
            let docTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
                : "\(plateTab.name) — 2D Wire-EDM Profile"
            doc = Drawing2DExtractor.extract(from: plateMesh, title: docTitle, sourceTabName: plateTab.name)
        }

        var exportedPath: String? = nil
        var dxfSummary: DXFValidationSummary? = nil
        if autoExportDXF || (dxfOutputPath?.isEmpty == false) {
            let outURL = defaultDXFURL(for: doc, explicitPath: dxfOutputPath)
            if let result = writeDXFFile(doc: doc, to: outURL) {
                exportedPath = result.path
                dxfSummary = result.summary
                doc.dxfPath = result.path
            }
        }

        let png = await Task.detached(priority: .userInitiated) { Drawing2DRenderer.renderPNG(doc) }.value
        let tabName = "2D Drawing"
        let tabIndex: Int
        if let existing = tabs.firstIndex(where: { $0.drawing2D != nil || $0.name.caseInsensitiveCompare(tabName) == .orderedSame }) {
            let isActiveDrawing = tabs[existing].id == activeTabID
            if isActiveDrawing {
                prepareHistoryChange()
            } else {
                ensureInactiveHistoryBaseline(existing)
            }
            tabs[existing].drawing2D = doc
            tabs[existing].scadCode = "// 2D AutoCAD Wire-EDM Drawing extracted from \(doc.sourceTabName)\n"
            if isActiveDrawing {
                project.scadCode = tabs[existing].scadCode
                activeDrawing2D = doc
                activeDrawing2DPNG = png
                pushHistory("Updated 2D drawing")
            } else {
                let tab = tabs[existing]
                var entry = HistoryEntry(summary: "Updated 2D drawing", scadCode: tab.scadCode, pins: tab.pins, importedAsset: tab.importedAsset, messageCount: tab.messages.count)
                var view = tabRuntime[tab.id]?.historyView ?? tab.history.current?.view ?? HistoryViewState()
                view.drawing = doc
                entry.view = view
                tabs[existing].history.push(entry)
                if tabRuntime[tab.id] != nil { tabRuntime[tab.id]?.historyView = view }
                UndoCommandRouter.shared.noteProjectChange()
            }
            tabIndex = existing
        } else {
            let slug = TabSlug.unique(for: tabName, taken: Set(tabs.map(\.slug)))
            var newTab = ProjectTab(
                name: tabName,
                slug: slug,
                scadCode: "// 2D AutoCAD Wire-EDM Drawing extracted from \(doc.sourceTabName)\n"
            )
            newTab.drawing2D = doc
            tabs.append(newTab)
            tabIndex = tabs.count - 1
        }

        let drawingTab = tabs[tabIndex]
        var rt = tabRuntime[drawingTab.id] ?? TabRuntimeState()
        rt.drawing2DPNG = png
        rt.renderedPartsRevision = partsRevision
        tabRuntime[drawingTab.id] = rt
        project.isDirty = true

        if let png {
            let pngURL = projectDirectory.appendingPathComponent("2d_drawing_latest.png")
            try? png.write(to: pngURL, options: .atomic)
        }

        if select {
            _ = await selectTab(id: drawingTab.id)
        } else if activeTabID == drawingTab.id {
            activeDrawing2D = doc
            activeDrawing2DPNG = png
        }

        var summaryLines: [String] = [
            "Created 2D AutoCAD Wire-EDM Drawing for **\(doc.sourceTabName)**: \(doc.summaryLine)"
        ]
        for bc in doc.boltCircles {
            summaryLines.append("• Bolt pattern: \(bc.label)")
        }
        if let exportedPath, let dxfSummary {
            summaryLines.append("Exported Wire-EDM AutoCAD R2000 DXF (`AC1015`, mm) → `\(exportedPath)` (\(dxfSummary.byteCount) bytes · CUT_OUTER: \(dxfSummary.outerEntityCount) · CUT_INNER: \(dxfSummary.innerCircleCount) circles, \(dxfSummary.innerPolylineCount) polylines).")
        }
        let msg = ChatMessage(role: .assistant, text: summaryLines.joined(separator: "\n"), imagePNG: png)
        appendMessage(msg, to: originTabID ?? activeTabID)
        if let originTabID, originTabID != drawingTab.id {
            appendMessage(msg, to: drawingTab.id)
        }
        statusText = exportedPath != nil ? "Created 2D Drawing & exported Wire-EDM DXF" : "Created 2D Drawing (\(doc.summaryLine))"
        return (drawingTab, doc, png, exportedPath, dxfSummary)
    }

    /// Exports a wire-EDM AutoCAD R2000 .dxf file directly to disk (used by AI actions and IPC).
    @discardableResult
    func exportWireEDMDXF(
        sourceTabKey: String? = nil,
        to explicitPath: String? = nil,
        postToChat: Bool = true,
        originTabID: UUID? = nil
    ) async -> (path: String, summary: DXFValidationSummary, doc: Drawing2DDocument)? {
        flushActiveTab()
        var doc: Drawing2DDocument?
        if let key = sourceTabKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
           let t = findTab(key) {
            if let existing = t.drawing2D {
                doc = existing
            } else if let m = await compileMeshFor2D(tab: t) {
                doc = Drawing2DExtractor.extract(from: m, title: "\(t.name) — 2D Wire-EDM Profile", sourceTabName: t.name)
            }
        }
        if doc == nil, let activeDoc = activeDrawing2D {
            doc = activeDoc
        }
        if doc == nil, let existing2D = tabs.first(where: { $0.drawing2D != nil })?.drawing2D {
            doc = existing2D
        }
        if doc == nil, let plateTab = resolvePlateTabFor2D(named: sourceTabKey),
           let m = await compileMeshFor2D(tab: plateTab) {
            doc = Drawing2DExtractor.extract(from: m, title: "\(plateTab.name) — 2D Wire-EDM Profile", sourceTabName: plateTab.name)
        }

        guard var resolvedDoc = doc else {
            chatError = "No 2D drawing or 3D plate available to export as Wire-EDM DXF."
            return nil
        }

        let outURL = defaultDXFURL(for: resolvedDoc, explicitPath: explicitPath)
        guard let result = writeDXFFile(doc: resolvedDoc, to: outURL) else {
            return nil
        }
        resolvedDoc.dxfPath = result.path
        if let i = tabs.firstIndex(where: { $0.drawing2D != nil }) {
            tabs[i].drawing2D = resolvedDoc
            if activeTabID == tabs[i].id { activeDrawing2D = resolvedDoc }
        }

        statusText = "Exported Wire-EDM DXF → \(outURL.lastPathComponent)"
        if postToChat {
            let text = "Exported Wire-EDM AutoCAD R2000 DXF (`AC1015`, `$INSUNITS=4` mm) to `\(result.path)` (\(result.summary.byteCount) bytes · layers: \(result.summary.layers.joined(separator: ", ")) · CUT_OUTER: \(result.summary.outerEntityCount) · CUT_INNER: \(result.summary.innerCircleCount) circles, \(result.summary.innerPolylineCount) polylines)."
            appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID ?? activeTabID)
        }
        return (result.path, result.summary, resolvedDoc)
    }

    /// Interactive File -> Export Wire-EDM (.dxf)... menu & toolbar button.
    func exportWireEDMDXFFromUI() {
        let defaultName = (activeDrawing2D?.sourceTabName ?? resolvePlateTabFor2D(named: nil)?.name ?? project.name)
            .replacingOccurrences(of: " ", with: "_")
            .lowercased() + "_wire_edm.dxf"
        let panel = NSSavePanel()
        panel.title = "Export Wire-EDM AutoCAD R2000 (.dxf)"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = defaultName
        if let dxfType = UTType(filenameExtension: "dxf") {
            panel.allowedContentTypes = [dxfType]
        }
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            _ = await exportWireEDMDXF(to: url.path, postToChat: true)
        }
    }

    private func defaultDXFURL(for doc: Drawing2DDocument, explicitPath: String?) -> URL {
        if let explicitPath = explicitPath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitPath.isEmpty {
            let expanded = (explicitPath as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") {
                return URL(fileURLWithPath: expanded)
            }
            return projectDirectory.appendingPathComponent(expanded)
        }
        let slug = TabSlug.make(from: doc.sourceTabName)
        let fileName = "\(slug)_wire_edm.dxf"
        return projectDirectory.appendingPathComponent(fileName)
    }

    private func writeDXFFile(doc: Drawing2DDocument, to url: URL) -> (path: String, summary: DXFValidationSummary)? {
        let dxf = WireEDMDXFWriter.write(doc)
        let summary = WireEDMDXFWriter.validate(dxf)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try dxf.write(to: url, atomically: true, encoding: .utf8)
            return (url.path, summary)
        } catch {
            chatError = "Could not write DXF to \(url.path): \(error.localizedDescription)"
            return nil
        }
    }

    func handleCreate2DDrawingAction(_ action: AIcadAction, originTabID: UUID? = nil) async {
        _ = await create2DDrawing(
            sourceTabKey: action.sourceTab ?? action.plate ?? action.tab,
            title: action.title ?? action.name,
            spec: action.drawingSpec,
            select: action.select ?? true,
            autoExportDXF: action.exportDXF ?? userAskedForEDMExport(),
            dxfOutputPath: action.outputPath,
            originTabID: originTabID
        )
    }

    func handleExportEDMDXFAction(_ action: AIcadAction, originTabID: UUID? = nil) async {
        _ = await exportWireEDMDXF(
            sourceTabKey: action.sourceTab ?? action.plate ?? action.tab,
            to: action.outputPath,
            postToChat: true,
            originTabID: originTabID
        )
    }
}

extension CADStore {
    /// True when the latest user request asks to export DXF / wire-EDM / EDM format.
    func userAskedForEDMExport() -> Bool {
        let text = (lastUserRequest + " " + lastUserRequestForCurrentTab).lowercased()
        return text.contains("dxf") || text.contains("edm") || text.contains("wire-edm") || text.contains("wire edm")
    }
}
