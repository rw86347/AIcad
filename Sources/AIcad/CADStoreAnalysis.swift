import Foundation
import simd

/// Cached per-tab feature analysis, keyed by the mesh it was computed from.
struct TabFeatureCacheEntry {
    var mesh: STLMesh
    var summary: MeshFeatureSummary
}

extension CADStore {
    // MARK: - Feature cache

    /// Mesh of a tab if it is already rendered (no compiling).
    func cachedMesh(forTab id: UUID) -> STLMesh? {
        if id == activeTabID { return mesh }
        return tabRuntime[id]?.mesh
    }

    /// Returns cached features for a tab, computing them synchronously if the cache is stale.
    func features(forTab id: UUID, mesh tabMesh: STLMesh) -> MeshFeatureSummary {
        if let entry = featureCache[id], entry.mesh == tabMesh { return entry.summary }
        let summary = MeshFeatureAnalyzer.analyze(mesh: tabMesh)
        featureCache[id] = TabFeatureCacheEntry(mesh: tabMesh, summary: summary)
        return summary
    }

    /// Computes features for a freshly rendered tab mesh off the main thread.
    func scheduleFeatureAnalysis(tabID: UUID, mesh tabMesh: STLMesh?) {
        guard let tabMesh, !tabMesh.triangles.isEmpty else {
            featureCache[tabID] = nil
            return
        }
        if let entry = featureCache[tabID], entry.mesh == tabMesh { return }
        Task.detached(priority: .utility) {
            let summary = MeshFeatureAnalyzer.analyze(mesh: tabMesh)
            await MainActor.run {
                self.featureCache[tabID] = TabFeatureCacheEntry(mesh: tabMesh, summary: summary)
            }
        }
    }

    /// Ensures every tab has a rendered mesh and cached features.
    func prepareAllTabFeatures() async {
        flushActiveTab()
        for tab in tabs {
            if let m = await meshForTab(tab.id) {
                if featureCache[tab.id]?.mesh != m {
                    let summary = await Task.detached(priority: .userInitiated) { MeshFeatureAnalyzer.analyze(mesh: m) }.value
                    featureCache[tab.id] = TabFeatureCacheEntry(mesh: m, summary: summary)
                }
            }
        }
    }

    /// Detected holes/bores/bosses for every tab, for Grok's context.
    func featuresContextText() -> String? {
        flushActiveTab()
        var blocks: [String] = []
        let ordered = tabs.sorted { a, b in
            if a.id == activeTabID { return true }
            if b.id == activeTabID { return false }
            return false
        }
        for tab in ordered {
            guard let m = cachedMesh(forTab: tab.id), !m.triangles.isEmpty else { continue }
            let summary = features(forTab: tab.id, mesh: m)
            guard !summary.features.isEmpty else { continue }
            let label = tab.id == activeTabID ? "\(tab.name)\" (the tab you are editing)" : tab.name
            blocks.append(summary.contextText(tabName: label))
        }
        guard !blocks.isEmpty else { return nil }
        return "Measured mesh features (exact coordinates from plane-sliced circle fitting; use these instead of estimating from the render):\n" + blocks.joined(separator: "\n")
    }

    // MARK: - Overlay contact

    /// Recomputes the live contact report between the active tab and the overlay, off the main thread.
    /// Throttled so rapid drags/nudges never stall the UI; the latest placement always wins.
    func scheduleOverlayContactAnalysis() {
        guard let state = overlay, let overlayMesh = overlayMeshSource, let baseMesh = mesh else {
            overlayContact = nil
            overlayContactKey = nil
            return
        }
        let key = "\(state.tabID)|\(state.translateX)|\(state.translateY)|\(state.translateZ)|\(state.rotateX)|\(state.rotateY)|\(state.rotateZ)|\(state.scale)|\(geometryRevision)|\(overlayRevision)"
        if key == overlayContactKey, overlayContact != nil { return }
        overlayContactKey = key
        if overlayContactRunning {
            overlayContactPending = true
            return
        }
        overlayContactRunning = true
        let placement = MeshPlacement(overlay: state)
        let nameA = activeTabName
        let nameB = state.tabName
        let revision = overlayRevision
        Task.detached(priority: .userInitiated) {
            let report = MeshContactAnalyzer.analyze(meshA: baseMesh, meshB: overlayMesh, placementB: placement, nameA: nameA, nameB: nameB)
            await MainActor.run {
                self.overlayContactRunning = false
                if self.overlay != nil, self.overlayContactKey == key || self.overlayContactPending {
                    self.overlayContact = report
                    _ = revision
                }
                if self.overlayContactPending {
                    self.overlayContactPending = false
                    self.overlayContactKey = nil
                    self.scheduleOverlayContactAnalysis()
                }
            }
        }
    }

    /// Contact report for the current overlay placement, computed now if the cached one is stale.
    func currentOverlayContactReport() -> MeshContactReport? {
        guard let state = overlay, let overlayMesh = overlayMeshSource, let baseMesh = mesh else { return nil }
        return MeshContactAnalyzer.analyze(meshA: baseMesh, meshB: overlayMesh, placementB: MeshPlacement(overlay: state), nameA: activeTabName, nameB: state.tabName)
    }

    /// Full touch/contact report plus the detected holes & bores on BOTH mating faces.
    func matingAnalysisText(report: MeshContactReport, baseTabID: UUID, baseMesh: STLMesh, otherTabID: UUID, otherMesh: STLMesh, placement: MeshPlacement) -> String {
        var lines: [String] = [report.contextText()]
        let baseFeatures = features(forTab: baseTabID, mesh: baseMesh)
        let otherFeatures = features(forTab: otherTabID, mesh: otherMesh).transformed(by: placement)
        let baseSide = baseFeatures.filtered(faceNormal: report.matingNormal)
        let otherSide = otherFeatures.filtered(faceNormal: -report.matingNormal)
        lines.append("")
        lines.append("Detected holes, bores & bosses on the mating face of \"\(report.partAName)\" (coordinates in \"\(report.partAName)\" coordinates):")
        lines.append(featureLines(baseSide, fallback: baseFeatures))
        lines.append("Detected holes, bores & bosses on the mating face of \"\(report.partBName)\" (mapped through its placement into \"\(report.partAName)\" coordinates):")
        lines.append(featureLines(otherSide, fallback: otherFeatures))
        lines.append("Always use these exact measured coordinates when designing adapter plates or mating parts.")
        return lines.joined(separator: "\n")
    }

    private func featureLines(_ side: MeshFeatureSummary, fallback: MeshFeatureSummary) -> String {
        let use = side.features.isEmpty ? fallback : side
        if use.features.isEmpty { return "- none detected" }
        var lines = use.features.map { "- " + $0.line() }
        lines.append(contentsOf: use.boltCircles.map { "- " + $0.line() })
        if side.features.isEmpty { lines.append("(no features face the mating direction exactly; listing all detected features of this part)") }
        return lines.joined(separator: "\n")
    }

    /// Overlay mating analysis for the current overlay, if any.
    func overlayMatingAnalysisText() -> String? {
        guard let state = overlay, let overlayMesh = overlayMeshSource, let baseMesh = mesh else { return nil }
        let placement = MeshPlacement(overlay: state)
        let report = MeshContactAnalyzer.analyze(meshA: baseMesh, meshB: overlayMesh, placementB: placement, nameA: activeTabName, nameB: state.tabName)
        return matingAnalysisText(report: report, baseTabID: activeTabID, baseMesh: baseMesh, otherTabID: state.tabID, otherMesh: overlayMesh, placement: placement)
    }
}
