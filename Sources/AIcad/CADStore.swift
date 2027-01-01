import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class CADStore: ObservableObject {
    @Published var project = CADProjectState()
    @Published var messages: [ChatMessage] = []
    @Published var draft: String = ""
    @Published var isSending = false
    @Published var isRendering = false
    @Published var chatError: String?
    @Published var compileError: String?
    @Published var stats: RenderStats?
    @Published var mesh: STLMesh?
    /// Per-part opacity for assembly / overlay views, keyed by ViewportPart.id.
    @Published var partOpacities: [String: Double] = [:]
    /// Part currently selected by clicking in the 3D viewport.
    @Published var selectedPartID: String?
    @Published var partOpacityRevision = 0
    /// Custom per-part colors chosen in the Part Appearance HUD, keyed by ViewportPart.id (RGB 0...1).
    @Published var partCustomColors: [String: [Double]] = [:]
    /// Pending live GPU move/rotate/resize per viewport part id (cleared once applied to code).
    @Published var partTransforms: [String: PartTransformOverride] = [:]
    @Published var partTransformMode: PartTransformMode = .slide
    @Published var partTransformAxis: PartAxis = .free
    @Published var partTransformRevision = 0
    /// Parts hidden with the side Parts list eye toggle (kept across laser-dot placement mode).
    @Published var hiddenPartIDs: Set<String> = []
    @Published var geometryRevision = 0
    @Published var wireframe = false
    @Published var cameraResetToken = 0
    @Published var showCodeDrawer = false
    /// View → Show OpenSCAD Code sheet (the code is hidden from the main window by default).
    @Published var showOpenSCADCode = false
    /// Question whose "Other…" button was clicked; the next composer send answers it.
    var pendingOtherQuestionID: UUID?
    /// Mockup tab whose "Other comments…" was clicked; the next composer send is its feedback.
    var mockupCommentTabID: UUID?
    /// Text of the most recent AI reply, used to attach multiple-choice question buttons.
    var lastAIReplyText: String?
    @Published var statusText = "Ready"
    @Published var lastLog = ""
    /// When the current Grok/OpenSCAD activity started, for the live elapsed timer.
    @Published var activityStartDate: Date?
    /// Ticks once a second while AI or a render is running, so the activity label can show elapsed time without TimelineView.
    @Published var activityClock: Date = Date()
    private var activityClockTask: Task<Void, Never>?
    /// Human-readable label for what AIcad is doing right now.
    @Published var activeStage: String = ""
    /// Live reasoning tokens streamed from Grok while it thinks.
    @Published var liveReasoning: String = ""
    /// Live reply tokens streamed from Grok as they arrive.
    @Published var liveReply: String = ""
    @Published var showThinking: Bool = true

    // Import, pins, confirmation, and infinite undo.
    @Published var pins: [PinPoint] = []
    @Published var pinRevision = 0
    @Published var pinPlacementMode = false
    @Published var awaitingPin = false
    @Published var pinPrompt: String?
    @Published var pendingPinLabel: String?
    @Published var laserColor: String = "red"
    /// Laser dot placed on the model but not yet confirmed with Done ✓. Never sent to Grok until confirmed.
    @Published var pendingPin: PinPoint?
    @Published var pendingPinRevision = 0
    @Published var pinAxisLock: PinAxisLock = .free
    /// Non-nil when editing an already-placed laser dot in the Fine-Tune & Name modal.
    @Published var editingPinID: UUID?
    /// Floating translucent modal for naming, coloring, and fine-tuning a laser dot.
    @Published var showPinFineTuneModal = false
    /// Step size (mm) for the fine-tune modal +/- buttons.
    @Published var pinFineTuneStep: Double = 0.5
    /// Right-click modal mode: Set Pin / Laser Dot vs Drill a Hole.
    @Published var rightClickMode: DrillHoleCode.Mode = .pin
    @Published var drillDraft: DrillHoleDraft?
    @Published var drillPreviewRevision = 0
    var drillUndoNeedsAfterSnapshot = false
    /// Whether 1-click paired-dot alignment also scales the moving part (when >= 2 pairs).
    @Published var alignMatchScale: Bool = true
    var grokReviewPinID: UUID?
    /// Overlay of another tab shown translucently in the active viewport.
    @Published var overlay: OverlayState?
    var overlayMeshSource: STLMesh?
    @Published var overlayRevision = 0
    /// Live touch/contact report between the active tab and the overlay.
    @Published var overlayContact: MeshContactReport?
    var overlayContactKey: String?
    var overlayContactRunning = false
    var overlayContactPending = false
    /// Detected holes/bores/bosses per tab.
    var featureCache: [UUID: TabFeatureCacheEntry] = [:]
    @Published var overlayPrompt: String?
    /// When true, dragging in the viewport moves the overlay instead of orbiting the camera.
    @Published var moveOverlayMode = false
    /// nil means manual laser dots auto-cycle through the palette.
    @Published var manualLaserChoice: String?
    @Published var awaitingConfirmation = false
    @Published var importedAsset: ImportedAssetInfo?
    @Published var history = HistoryStack()
    @Published var contactSheetPNG: Data?
    /// All object tabs in this project. The live properties above mirror the active tab.
    @Published var tabs: [ProjectTab] = []
    @Published var activeTabID = UUID()
    @Published var recentProjects: [String] = []
    var recentProjectStore = RecentProjectsStore()
    var tabRuntime: [UUID: TabRuntimeState] = [:]
    /// Incremented whenever any tab's code changes, so tabs that reuse parts re-render.
    var partsRevision = 0
    var untitledDirectory: URL?
    /// Set while undo/redo/history jumps re-render, so those renders are not recorded again.
    var suppressHistory = false
    var historyCoalescingKey: String?
    var historyCoalescingEntryID: UUID?
    var historyCoalescingTime = Date.distantPast
    var historyGestureActive = false
    var historyRenderTask: Task<Void, Never>?
    var historyOverlayMeshes: [UUID: STLMesh] = [:]

    @Published var sendingTabID: UUID?
    @Published var activeDrawing2D: Drawing2DDocument?
    @Published var activeDrawing2DPNG: Data?
    @Published var showFitTestDetailSheet = false
    @Published var lastFitTestReport: FitTestReport?
    @Published var lastAssemblyFitReport: AssemblyFitTestReport?
    @Published var showCollisionOverlay = false
    @Published var collisionOverlayRevision = 0
    @Published var lastFeatureReconstruction: FeatureReconstructionResult?
    @Published var isRunningFeatureReconstruct = false
    var lastInspectionPNG: Data?
    var lastInspectionPath: String?
    /// Hole verification report attached to each chat proof-sheet thumbnail (keyed by message id).
    var chatHoleReports: [UUID: (report: HoleVerificationReport, sheetPNG: Data?)] = [:]
    @Published var isRunningFitTest = false
    @Published var holeWizard: HoleWizardState?
    @Published var lastHoleVerification: HoleVerificationReport?
    @Published var isRunningHoleVerification = false

    var activeAITask: Task<Void, Never>?
    var aiRunToken = UUID()
    var grokTask: Task<GrokReply, Error>?
    var cancelRequested = false
    @Published var isCoordinatingWithGrokBot = false

    var isBusy: Bool { isSending || isRendering || isOpeningProject || isRenderingProjectTabs || pendingSaveCount > 0 || isRunningFitTest || isRunningHoleVerification || isRunningFeatureReconstruct }

    let settings = AppSettings.shared

    /// The live store used by the window, shared with the local IPC server.
    static weak var shared: CADStore?

    init() {
        CADStore.shared = self
        recentProjects = recentProjectStore.paths
        resetTabs()
    }

    var renderGeneration = 0
    @Published var isOpeningProject = false
    @Published var isRenderingProjectTabs = false
    @Published var pendingSaveCount = 0
    @Published var backgroundProgress = ""
    var projectBatchCancelled = false
    var batchCancelTask: Task<Void, Never>?
    var projectSession = UUID()
    var projectLoadTask: Task<Void, Never>?
    var projectLoadToken = UUID()
    var projectRenderTask: Task<Void, Never>?
    var projectBatchToken = UUID()
    var saveTokens: [UUID] = []

    var windowTitle: String {
        let dirty = project.isDirty ? " — Edited" : ""
        return "AIcad — \(project.name)\(dirty)"
    }

    var canExport: Bool {
        !project.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func newProject() {
        invalidateProjectOperations()
        resetTabs()
        resetPartOpacityForTabChange()
        historyOverlayMeshes = [:]
        breakHistoryCoalescing()
        project = CADProjectState()
        messages = []
        draft = ""
        chatError = nil
        compileError = nil
        stats = nil
        mesh = nil
        geometryRevision += 1
        lastLog = ""
        statusText = "New project"
        pins = []
        pinRevision += 1
        importedAsset = nil
        contactSheetPNG = nil
        history.reset()
        awaitingPin = false
        awaitingConfirmation = false
        pinPlacementMode = false
        pinPrompt = nil
        untitledDirectory = nil
        pendingPin = nil
        pendingPinRevision += 1
        lastAssemblyFitReport = nil
        showCollisionOverlay = false
        collisionOverlayRevision += 1
        lastFeatureReconstruction = nil
        overlay = nil
        overlayMeshSource = nil
        overlayRevision += 1
        moveOverlayMode = false
    }

    func openSCADFile() {
        let panel = NSOpenPanel()
        panel.title = "Open OpenSCAD File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = scadTypes()
        panel.allowsOtherFileTypes = true
        if let json = UTType(filenameExtension: "json") {
            panel.allowedContentTypes = scadTypes() + [json]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openFile(at: url)
    }

    /// Opens a .scad file, or a .aicad.json sidecar (which opens its matching .scad).
    /// Restores the saved chat history from <stem>.aicad.json when it exists.
    @discardableResult
    func openFile(at selected: URL) -> Task<Void, Never> {
        let (url, _) = LoadedProject.locations(for: selected)
        let token = UUID()
        projectLoadToken = token
        isOpeningProject = true
        setBackgroundProgress("Preparing project files… Loading \(url.lastPathComponent)")
        let reading = BackgroundWork.submit { try LoadedProject.read(selected) }
        let task = Task { @MainActor [weak self] in
            let result: Result<LoadedProject, Error>
            do { result = .success(try await reading.value()) }
            catch { result = .failure(error) }
            guard let self, self.projectLoadToken == token, self.isOpeningProject else { return }
            switch result {
            case .success(let loaded):
                self.applyLoadedProject(loaded)
            case .failure(let error):
                self.isOpeningProject = false
                self.finishBackgroundProgress()
                self.chatError = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
                self.statusText = "Could not open \(url.lastPathComponent)"
            }
        }
        projectLoadTask = task
        return task
    }

    func invalidateProjectOperations() {
        projectSession = UUID()
        projectLoadToken = UUID()
        projectBatchToken = UUID()
        projectLoadTask?.cancel()
        projectLoadTask = nil
        projectRenderTask?.cancel()
        projectRenderTask = nil
        batchCancelTask?.cancel()
        batchCancelTask = nil
        projectBatchCancelled = false
        isOpeningProject = false
        isRenderingProjectTabs = false
        renderGeneration += 1
        isRendering = false
        backgroundProgress = ""
        if !isSending {
            activeStage = ""
            activityStartDate = nil
        }
    }

    private func applyLoadedProject(_ loaded: LoadedProject) {
        invalidateProjectOperations()
        let url = loaded.url
        let text = loaded.text
            project.fileURL = url
            project.name = url.deletingPathExtension().lastPathComponent
            project.isDirty = false
            chatError = nil
            compileError = nil
            untitledDirectory = nil
            tabRuntime = [:]
            partsRevision += 1

            let sidecar = loaded.sidecar
            var restoredTabs = false
            if let loadedContext = loaded.context {
                do {
                    let context = try loadedContext.get()
                    var loaded = context.tabs
                    // A sidecar written before tabs existed has no code inside the tab; use the .scad file.
                    if loaded.count == 1, loaded[0].scadCode.isEmpty {
                        loaded[0].scadCode = text
                    }
                    tabs = loaded
                    activeTabID = loaded.contains(where: { $0.id == context.activeTabID }) ? context.activeTabID : loaded[0].id
                    restoredTabs = true
                    let messageTotal = loaded.reduce(0) { $0 + $1.messages.count }
                    statusText = "Opened \(url.lastPathComponent) and restored \(loaded.count) tab\(loaded.count == 1 ? "" : "s") (\(messageTotal) chat messages) from \(sidecar.lastPathComponent)"
                } catch {
                    statusText = "Opened \(url.lastPathComponent), but could not read \(sidecar.lastPathComponent): \(error.localizedDescription)"
                }
            } else {
                statusText = "Opened \(url.lastPathComponent)"
            }
            if !restoredTabs {
                let name = url.deletingPathExtension().lastPathComponent
                let tab = ProjectTab(name: "Main", slug: "main", scadCode: text)
                _ = name
                tabs = [tab]
                activeTabID = tab.id
            }
            for i in tabs.indices where tabs[i].history.entries.isEmpty {
                tabs[i].history.push(HistoryEntry(summary: "Opened \(url.lastPathComponent)", scadCode: tabs[i].scadCode, pins: tabs[i].pins, importedAsset: tabs[i].importedAsset, messageCount: tabs[i].messages.count))
            }
            for i in tabs.indices {
                var stack = tabs[i].history
                if stack.entries.isEmpty {
                    stack.index = -1
                } else {
                    stack.index = min(max(stack.index, 0), stack.entries.count - 1)
                }
                if let current = stack.current,
                   current.scadCode != tabs[i].scadCode || current.pins != tabs[i].pins || current.importedAsset != tabs[i].importedAsset {
                    var recovered = HistoryEntry(summary: "Recovered saved changes", scadCode: tabs[i].scadCode, pins: tabs[i].pins, importedAsset: tabs[i].importedAsset, messageCount: tabs[i].messages.count)
                    recovered.view = current.view
                    stack.push(recovered)
                }
                tabs[i].history = stack
            }
            historyOverlayMeshes = [:]
            breakHistoryCoalescing()
            loadActiveTab()
            if let lastUser = messages.last(where: { $0.role == .user && !$0.text.hasPrefix("Visual review") && !$0.text.hasPrefix("Review Render") }) {
                lastUserRequest = lastUser.text
            }
            pinRevision += 1
            recordRecentProject(url)
            isOpeningProject = false
            let session = projectSession
            isRenderingProjectTabs = true
            setBackgroundProgress("Preparing project files…")
            projectRenderTask = Task { @MainActor [weak self] in
                guard let self, self.projectSession == session else { return }
                await self.renderAllTabs()
                guard self.projectSession == session, !Task.isCancelled else { return }
                if self.importedAsset != nil { await self.makeContactSheet() }
            }
    }

    func saveSCADFile(forcePanel: Bool = false) {
        if !forcePanel, let url = project.fileURL {
            writeSCAD(to: url)
            return
        }
        let panel = NSSavePanel()
        panel.title = "Save OpenSCAD File"
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = project.name == "Untitled" ? "model.scad" : "\(project.name).scad"
        panel.allowedContentTypes = scadTypes()
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        writeSCAD(to: url)
    }

    @discardableResult
    private func writeSCAD(to url: URL) -> Task<Void, Never> {
        if hasUnrecordedHistoryChange { pushHistory("Manual code edit") }
        breakHistoryCoalescing()
        let previousAssets = assetsDirectory
        let previousFileURL = project.fileURL
        let previousName = project.name
        let code = project.scadCode
        project.fileURL = url
        project.name = url.deletingPathExtension().lastPathComponent
        project.isDirty = false
        flushActiveTab()
        let snapshot = tabs
        let sidecar = AIcadSessionContext.sidecarURL(for: url)
        let context = sessionContext(scadFileName: url.lastPathComponent)
        let session = projectSession
        let token = UUID()
        saveTokens.append(token)
        pendingSaveCount += 1
        if !isRendering && !isRenderingProjectTabs && !isOpeningProject {
            setBackgroundProgress("Saving \(url.lastPathComponent)…")
        }

        struct SaveResult {
            var primaryError: Error?
            var partsError: Error?
            var contextError: Error?
            var succeeded: Bool { primaryError == nil && partsError == nil && contextError == nil }
        }
        let operation = BackgroundWork.submit { () -> SaveResult in
            var result = SaveResult()
            do {
                try code.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                result.primaryError = error
                return result
            }
            CADStore.copySavedAssets(from: previousAssets, beside: url)
            do { try PartModules.writeAll(snapshot, in: url.deletingLastPathComponent()) }
            catch { result.partsError = error }
            do { try context.write(to: sidecar) }
            catch { result.contextError = error }
            return result
        }
        return Task { @MainActor in
            let result: SaveResult
            do { result = try await operation.value() }
            catch { result = SaveResult(primaryError: error) }
            self.saveTokens.removeAll { $0 == token }
            self.pendingSaveCount -= 1
            if result.succeeded { self.recordRecentProject(url) }

            let current = self.projectSession == session && self.project.fileURL == url
            let latest = self.saveTokens.isEmpty
            if current && latest {
                if let error = result.primaryError {
                    // Restore the previous location only when the primary file could not be saved.
                    if previousFileURL != url {
                        self.project.fileURL = previousFileURL
                        self.project.name = previousName
                        self.partsRevision += 1
                    }
                    self.project.isDirty = true
                    self.chatError = "Could not save: \(error.localizedDescription)"
                    self.statusText = "Could not save \(url.lastPathComponent)"
                } else {
                    if let error = result.partsError {
                        self.chatError = "Saved \(url.lastPathComponent), but could not write parts/: \(error.localizedDescription)"
                    }
                    if let error = result.contextError {
                        self.chatError = "Saved \(url.lastPathComponent), but could not save context: \(error.localizedDescription)"
                    } else {
                        self.statusText = "Saved \(url.lastPathComponent) and context \(sidecar.lastPathComponent)"
                    }
                }
            }
            self.finishBackgroundProgress()
        }
    }

    /// Saves the .scad and its sidecar to a given URL without showing a panel.
    @discardableResult
    func save(to url: URL) -> Task<Void, Never> {
        writeSCAD(to: url)
    }

    func sessionContext(scadFileName: String) -> AIcadSessionContext {
        flushActiveTab()
        return AIcadSessionContext(
            model: settings.model,
            scadFileName: scadFileName,
            activeTabID: activeTabID,
            tabs: tabs
        )
    }

    func exportSTL() {
        export(extension: "stl", title: "Export STL")
    }

    func export3MF() {
        export(extension: "3mf", title: "Export 3MF")
    }

    private func export(extension ext: String, title: String) {
        guard canExport else {
            chatError = "There is no model to export yet."
            return
        }
        let panel = NSSavePanel()
        panel.title = title
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(project.name).\(ext)"
        if let type = UTType(filenameExtension: ext) {
            panel.allowedContentTypes = [type]
        }
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let code = project.scadCode
        let binary = settings.resolvedOpenSCADPath
        statusText = "Exporting \(url.lastPathComponent)…"
        Task {
            do {
                _ = try await OpenSCADEngine.export(scad: code, binary: binary, to: url, assetsDirectory: assetsDirectory)
                statusText = "Exported \(url.lastPathComponent)"
            } catch {
                compileError = error.localizedDescription
                statusText = "Export failed"
            }
        }
    }

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        UndoCommandRouter.shared.chatWasSent()
        if isSending {
            stopAI(appendNote: false)
        }
        if consumeMockupCommentIfPending(text) { return }
        noteOtherAnswerIfPending(text)
        messages.append(ChatMessage(role: .user, text: text))
        startAITask { await self.askGrok() }
    }

    func useStarter(_ prompt: String) {
        draft = prompt
        sendDraft()
    }

    func askGrokToFix() {
        guard let error = compileError, !error.isEmpty else { return }
        if isSending { stopAI(appendNote: false) }
        let prompt = """
        OpenSCAD failed to compile the current model. Fix the code and return the full corrected model.

        Compiler output:
        \(error)
        """
        messages.append(ChatMessage(role: .user, text: prompt))
        startAITask { await self.askGrok() }
    }

    var pendingReasoning = ""
    var pendingReply = ""
    var streamFlushScheduled = false

    func appendReasoning(_ delta: String) {
        guard isSending else { return }
        pendingReasoning += delta
        scheduleStreamFlush()
    }

    func appendReply(_ delta: String) {
        guard isSending else { return }
        pendingReply += delta
        scheduleStreamFlush()
    }

    private func scheduleStreamFlush() {
        guard !streamFlushScheduled else { return }
        streamFlushScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            self?.flushStreamBuffers()
        }
    }

    func flushStreamBuffers() {
        streamFlushScheduled = false
        guard isSending else {
            pendingReasoning = ""
            pendingReply = ""
            return
        }
        if !pendingReasoning.isEmpty {
            liveReasoning += pendingReasoning
            pendingReasoning = ""
            if activeStage.hasPrefix("Asking AI") {
                activeStage = "AI is thinking (\(settings.model))…"
            }
        }
        if !pendingReply.isEmpty {
            liveReply += pendingReply
            pendingReply = ""
            let stage = "AI is writing the reply (\(settings.model))…"
            if activeStage != stage {
                activeStage = stage
                statusText = stage
            }
        }
    }

    func beginStage(_ stage: String) {
        if activityStartDate == nil || activeStage != stage {
            activityStartDate = Date()
            activityClock = Date()
        }
        activeStage = stage
        statusText = stage
        startActivityClock()
    }

    func setBackgroundProgress(_ message: String) {
        backgroundProgress = message
        if activityStartDate == nil {
            activityStartDate = Date()
            activityClock = Date()
        }
        if !isSending {
            activeStage = message
            statusText = message
        }
        startActivityClock()
    }

    func finishBackgroundProgress() {
        if isOpeningProject || isRenderingProjectTabs || isRendering {
            if !backgroundProgress.isEmpty && !isSending { activeStage = backgroundProgress }
            return
        }
        if pendingSaveCount > 0 {
            setBackgroundProgress("Saving project files…")
            return
        }
        backgroundProgress = ""
        endActivity()
    }

    private func startActivityClock() {
        guard activityClockTask == nil else { return }
        activityClockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.isSending && !self.isRendering && !self.isOpeningProject && !self.isRenderingProjectTabs && self.pendingSaveCount == 0 && !self.isRunningFitTest && !self.isRunningHoleVerification {
                    self.activityClockTask = nil
                    return
                }
                self.activityClock = Date()
            }
        }
    }

    func endActivity() {
        if !isSending && !isRendering {
            if isOpeningProject || isRenderingProjectTabs || pendingSaveCount > 0 {
                if !backgroundProgress.isEmpty { activeStage = backgroundProgress }
                return
            }
            activityStartDate = nil
            activeStage = ""
        }
    }

    /// Stops the current AI request or OpenSCAD render.
    func cancelCurrentOperation() {
        guard isBusy else { return }
        if isSending || activeAITask != nil || grokTask != nil {
            stopAI(appendNote: true)
            return
        }
        if isOpeningProject {
            projectLoadToken = UUID()
            projectLoadTask?.cancel()
            projectLoadTask = nil
            isOpeningProject = false
            backgroundProgress = ""
            endActivity()
            statusText = "Opening project cancelled"
            return
        }
        if isRenderingProjectTabs {
            projectBatchCancelled = true
            batchCancelTask?.cancel()
        }
        cancelRequested = true
        OpenSCADProcessRegistry.shared.cancelAll()
        statusText = "Cancelling…"
    }

    /// The most recent user request, used to judge fidelity during visual review.
    var lastUserRequest: String = ""

    func askGrok() async {
        let questionOriginTabID = activeTabID
        lastAIReplyText = nil
        await performMultiStepAgentRequest()
        if !cancelRequested, let replyText = lastAIReplyText {
            attachQuestionButtons(from: replyText, originTabID: questionOriginTabID)
        }
        lastAIReplyText = nil
    }

    private func performAskGrokRequest() async {
        let originTabID = activeTabID
        let originTabName = activeTabName
        if let lastUser = messages.last(where: { $0.role == .user }) {
            lastUserRequest = lastUser.text
        }
        isSending = true
        sendingTabID = originTabID
        cancelRequested = false
        chatError = nil
        beginStage("Asking AI (\(settings.model))…")
        defer {
            isSending = false
            sendingTabID = nil
            grokTask = nil
            liveReasoning = ""
            liveReply = ""
            endActivity()
        }

        let key = settings.effectiveAPIKey
        let model = settings.model
        let endpoint = settings.endpoint
        let history = messages
        let current = project.scadCode
        let contextSnapshot = grokContextText()
        let contactSheetSnapshot = contactSheetPNG

        do {
            liveReasoning = ""
            liveReply = ""
            let task = Task.detached(priority: .userInitiated) {
                try await GrokService.complete(
                    apiKey: key,
                    model: model,
                    endpoint: endpoint,
                    history: history,
                    currentSCAD: current,
                    onReasoningDelta: { delta in
                        Task { @MainActor in
                            CADStore.shared?.appendReasoning(delta)
                        }
                    },
                    onContentDelta: { delta in
                        Task { @MainActor in
                            CADStore.shared?.appendReply(delta)
                        }
                    },
                    contextText: contextSnapshot,
                    contextImagePNG: contactSheetSnapshot
                )
            }
            grokTask = task
            let reply = try await task.value
            lastAIReplyText = reply.text
            let allActions = AIcadActionParser.parse(from: reply.text)
            let splineActionNames: Set<String> = ["find_spline", "ct_scan", "scan_spline", "analyze_spline", "detect_spline"]
            if let splineAction = allActions.first(where: { splineActionNames.contains($0.action) }), !cancelRequested {
                let text = assistantMessage(for: reply.text, appliedCode: false)
                if !text.isEmpty {
                    appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                }
                await handleFindSplineAction(splineAction, originTabID: originTabID)
                return
            }
            if !cancelRequested,
               allActions.isEmpty,
               reply.scadCode == nil,
               mesh != nil,
               Self.shouldAutoRunSplineScan(userPrompt: lastUserRequestForCurrentTab, assistantReply: reply.text) {
                let text = assistantMessage(for: reply.text, appliedCode: false)
                if !text.isEmpty {
                    appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                }
                await handleFindSplineAction(AIcadAction(action: "find_spline"), originTabID: originTabID)
                return
            }
            let has2DAction = allActions.contains { $0.action == "create_2d_drawing" || $0.action == "export_edm_dxf" }
            if has2DAction && !allActions.contains(where: { Self.isTabCreationAction($0) }) {
                let text = assistantMessage(for: reply.text, appliedCode: false)
                if !text.isEmpty {
                    appendMessage(ChatMessage(role: .assistant, text: text), to: originTabID)
                }
                for act in allActions where !cancelRequested {
                    if act.action == "create_2d_drawing" {
                        await handleCreate2DDrawingAction(act, originTabID: originTabID)
                    } else if act.action == "export_edm_dxf" {
                        await handleExportEDMDXFAction(act, originTabID: originTabID)
                    }
                }
                if !cancelRequested { SoundNotifier.ring() }
                return
            }
            if !cancelRequested, let code = reply.scadCode,
               wouldPolluteSourcePart(code),
               !lastUserRequestForCurrentTab.contains("Subtract the ") {
                let redirected = redirectCombinedCode(code, replyText: reply.text)
                await executeTabActions(in: redirected, originTabID: originTabID, isCancelled: { self.cancelRequested })
                if !cancelRequested { SoundNotifier.ring() }
                return
            }

            if AIcadActionParser.parse(from: reply.text).contains(where: { Self.isTabCreationAction($0) }) {
                if cancelRequested || Task.isCancelled {
                    messages.append(ChatMessage(role: .assistant, text: "Cancelled."))
                    return
                }
                var appliedCode = false
                if let code = reply.scadCode {
                    await applyAICode(code, summary: "AI updated the model", to: originTabID)
                    appliedCode = true
                }
                await executeTabActions(in: reply.text, appliedCode: appliedCode, originTabID: originTabID, isCancelled: { self.cancelRequested })
                if !cancelRequested, let cam = AIcadActionParser.parse(from: reply.text).first(where: { $0.action == "camera_inspect" }) {
                    handleCameraInspect(cam)
                }
                if !cancelRequested, let vh = AIcadActionParser.parse(from: reply.text).first(where: { $0.action == "verify_holes" }) {
                    await handleVerifyHolesAction(vh)
                }
                for act in AIcadActionParser.parse(from: reply.text) where !cancelRequested {
                    if act.action == "create_2d_drawing" {
                        await handleCreate2DDrawingAction(act, originTabID: originTabID)
                    } else if act.action == "export_edm_dxf" {
                        await handleExportEDMDXFAction(act, originTabID: originTabID)
                    }
                }
                if !cancelRequested {
                    await runAutoFitTestLoop(maxPasses: 2)
                }
                if !cancelRequested { SoundNotifier.ring() }
                return
            }

            let actions = AIcadActionParser.parse(from: reply.text)
            let wantsPlacedPin = actions.contains { $0.action == "place_pin" }
            let wantsPin = actions.contains { $0.action == "request_pin" } && !wantsPlacedPin
            let wantsOverlay = actions.contains { $0.action == "overlay_tab" }
            if let code = reply.scadCode, !wantsPin {
                let message = ChatMessage(role: .assistant, text: assistantMessage(for: reply.text, appliedCode: true), appliedCode: true)
                appendMessage(message, to: originTabID)
                await applyAICode(code, summary: "AI updated the model", to: originTabID)
                statusText = activeTabID == originTabID ? "AI updated the model" : "AI updated \(originTabName)"
                if wantsPlacedPin {
                    if !cancelRequested {
                        if wantsOverlay { await handleOverlayActions(in: reply.text) }
                        if let i = messages.firstIndex(where: { $0.id == message.id }) {
                            messages[i].text = assistantMessage(for: reply.text, appliedCode: true)
                        }
                        handleActions(in: reply.text, appliedCode: true)
                    }
                    return
                }
                if settings.autoVisualReview, compileError == nil, mesh != nil, !cancelRequested {
                    await visualReview(automatic: true)
                }
                if !cancelRequested {
                    awaitingConfirmation = true
                    SoundNotifier.ring()
                }
                if wantsOverlay, !cancelRequested {
                    await handleOverlayActions(in: reply.text)
                }
            } else {
                appendMessage(ChatMessage(role: .assistant, text: assistantMessage(for: reply.text)), to: originTabID)
                statusText = activeTabID == originTabID ? "AI replied" : "AI replied on \(originTabName)"
                if wantsPlacedPin && wantsOverlay {
                    await handleOverlayActions(in: reply.text)
                }
                handleActions(in: reply.text, appliedCode: false)
                if let fitAction = actions.first(where: { $0.action == "run_fit_test" }), !cancelRequested {
                    await runFitTest(
                        assemblyTabName: fitAction.assembly,
                        plateTabName: fitAction.plate,
                        partATabName: fitAction.partA,
                        partBTabName: fitAction.partB,
                        process: fitAction.process,
                        appendChatSummary: true
                    )
                }
                if let cam = actions.first(where: { $0.action == "camera_inspect" }), !cancelRequested {
                    handleCameraInspect(cam)
                }
                if let vh = actions.first(where: { $0.action == "verify_holes" }), !cancelRequested {
                    await handleVerifyHolesAction(vh)
                }
                if wantsPlacedPin && wantsOverlay {
                    moveOverlayMode = false
                }
            }
        } catch {
            if cancelRequested || error is CancellationError || (error as? URLError)?.code == .cancelled {
                appendMessage(ChatMessage(role: .assistant, text: "Cancelled."), to: originTabID)
                statusText = "Cancelled"
                chatError = nil
                return
            }
            let message = error.localizedDescription
            if activeTabID == originTabID { chatError = message }
            appendMessage(ChatMessage(role: .assistant, text: message, isError: true), to: originTabID)
            statusText = "AI request failed"
        }
    }


    /// Manual "Review Render" button.
    func reviewRender() {
        guard !isBusy else { return }
        guard mesh != nil, !project.scadCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            chatError = "Render a model before asking AI to review it."
            return
        }
        Task { await visualReview(automatic: false) }
    }

    /// Captures the 3D viewport and asks Grok to inspect the rendered model.
    /// Applies and re-renders improved code only if Grok returns a new OpenSCAD block.
    func visualReview(automatic: Bool) async {
        guard mesh != nil else { return }
        isSending = true
        cancelRequested = false
        beginStage("AI inspecting 3D render…")
        defer {
            isSending = false
            grokTask = nil
            liveReasoning = ""
            liveReply = ""
            endActivity()
        }

        // Let SwiftUI push the latest mesh into the SceneKit view before snapshotting.
        try? await Task.sleep(nanoseconds: 400_000_000)
        // Multi-angle inspection sheet (Top, Bottom, Mating Seam, Isometric) so alignment is visible from above and below.
        let sheet = ViewportSnapshot.inspect(views: CameraInspectView.defaultSheet, width: 1200, height: 900)
        var image = sheet?.png ?? ViewportSnapshot.png(width: 800, height: 600, angle: "iso", yaw: nil, pitch: nil)
        if image == nil {
            image = try? await OpenSCADEngine.renderPNG(
                scad: project.scadCode,
                binary: settings.resolvedOpenSCADPath,
                width: 800,
                height: 600,
                angle: "iso"
            )
        }
        guard let image else {
            statusText = "Could not capture a render to review"
            return
        }

        let dims = stats?.dimensionsText ?? "unknown"
        let triangles = stats.map { String($0.triangleCount) } ?? "unknown"
        let userRequests = messages.filter { $0.role == .user && !$0.isError && !$0.text.hasPrefix("Visual review:") && !$0.text.hasPrefix("Review Render:") }.map { $0.text }
        let combined = Array(userRequests.suffix(8)).joined(separator: "\n\nFollow-up request: \n")
        let request = !combined.isEmpty ? combined : (lastUserRequest.isEmpty ? "(not recorded; judge the model on its own merits)" : lastUserRequest)
        let prompt = """
        Visual self-review. The attached image is a 4-panel inspection sheet of the 3D model produced by the current OpenSCAD code: TOP (looking straight down), BOTTOM (looking straight up), MATING SEAM (close-up of the joint), and ISOMETRIC. For assemblies, use TOP and BOTTOM to check that every bolt hole lines up and that no ear, rib, or housing clips a hole; you can request other angles with the camera_inspect action.

        Original user request:
        \(request)

        Rendered dimensions: \(dims). Triangles: \(triangles).

        Look carefully at the rendered result of your code. Before deciding anything, explicitly verify every requested silhouette feature against the user's request and the current OpenSCAD code:
        - base (flat, resting on the build plate),
        - body swell or width,
        - neck or waist,
        - flare, rim, and lip,
        - holes, openings, and cutouts,
        - proportions and overall dimensions,
        - smoothness (no visible stepping, faceting, banding, or unintended straight edges),
        - disconnected, floating, or missing geometry, and whether it is a single closed, usable, 3D-printable solid with a solid base and adequate walls.
        Check each feature that applies, one by one. If a feature is defined in the code but is not visible in the render, confirm that it is actually included in the final geometry.
        
                If this is a mating part or an assembly, check the central bore clearance, ALL mounting holes for BOTH mating parts, the requested thickness, edge and web clearance, and rotational clocking. For an assembly, verify that the parts meet face-to-face and that the holes on BOTH sides align with their flanges. Never merge mating parts into a single-part source tab. If uncertain about hidden or imported geometry, do not guess; identify what needs confirmation.

        If anything is missing, incorrect, or worth improving, reply with a short critique naming the problem and the FULL improved model in one openscad code block.
        Only if you have verified every requested feature and all of them match, briefly confirm the features you checked, say that it looks good, and do NOT output any code block.
        """

        messages.append(ChatMessage(role: .user, text: automatic ? "Visual review: AI is inspecting the 3D render." : "Review Render: please inspect the current 3D render."))

        let key = settings.effectiveAPIKey
        let model = settings.model
        let endpoint = settings.endpoint
        let history = messages
        let current = project.scadCode
        liveReasoning = ""
        liveReply = ""

        do {
            let task = Task.detached(priority: .userInitiated) {
                try await GrokService.complete(
                    apiKey: key,
                    model: model,
                    endpoint: endpoint,
                    history: history,
                    currentSCAD: current,
                    onReasoningDelta: { delta in
                        Task { @MainActor in CADStore.shared?.appendReasoning(delta) }
                    },
                    onContentDelta: { delta in
                        Task { @MainActor in CADStore.shared?.appendReply(delta) }
                    },
                    reviewImagePNG: image,
                    reviewPrompt: prompt,
                    contextText: self.grokContextText()
                )
            }
            grokTask = task
            let reply = try await task.value
            lastAIReplyText = reply.text
            if !cancelRequested, let code = reply.scadCode,
               wouldPolluteSourcePart(code),
               !lastUserRequestForCurrentTab.contains("Subtract the ") {
                let redirected = redirectCombinedCode(code, replyText: reply.text)
                await executeTabActions(in: redirected, isCancelled: { self.cancelRequested })
                if !cancelRequested { SoundNotifier.ring() }
                return
            }

            if !cancelRequested, AIcadActionParser.parse(from: reply.text).contains(where: { Self.isTabCreationAction($0) }) {
                var appliedCode = false
                if let code = reply.scadCode, code.trimmingCharacters(in: .whitespacesAndNewlines) != current.trimmingCharacters(in: .whitespacesAndNewlines) {
                    prepareHistoryChange()
                    project.scadCode = code.hasSuffix("\n") ? code : code + "\n"
                    clearOverlay(recordHistory: false)
                    project.isDirty = true
                    appliedCode = true
                    pushHistory("Visual review refinement")
                    await renderCurrent()
                }
                await executeTabActions(in: reply.text, appliedCode: appliedCode, isCancelled: { self.cancelRequested })
                return
            }
            if let code = reply.scadCode, code.trimmingCharacters(in: .whitespacesAndNewlines) != current.trimmingCharacters(in: .whitespacesAndNewlines) {
                prepareHistoryChange()
                project.scadCode = code.hasSuffix("\n") ? code : code + "\n"
                clearOverlay(recordHistory: false)
                project.isDirty = true
                let message = ChatMessage(role: .assistant, text: assistantMessage(for: reply.text, appliedCode: true), appliedCode: true)
                messages.append(message)
                statusText = "AI refined the model after visual review"
                isSending = false
                pushHistory("Visual review refinement")
                await renderCurrent()
                if !cancelRequested, let pin = AIcadActionParser.parse(from: reply.text).first(where: { $0.action == "place_pin" }) {
                    if let i = messages.firstIndex(where: { $0.id == message.id }) {
                        messages[i].text = assistantMessage(for: reply.text, appliedCode: true)
                    }
                    placeProposedPin(pin)
                }
            } else {
                messages.append(ChatMessage(role: .assistant, text: assistantMessage(for: reply.text, emptyFallback: "I finished reviewing the model.")))
                statusText = "Visual review complete"
                if !cancelRequested, let pin = AIcadActionParser.parse(from: reply.text).first(where: { $0.action == "place_pin" }) {
                    placeProposedPin(pin)
                }
            }
            if !cancelRequested {
                attachQuestionButtons(from: reply.text, originTabID: activeTabID)
            }
        } catch {
            if cancelRequested || error is CancellationError || (error as? URLError)?.code == .cancelled {
                messages.append(ChatMessage(role: .assistant, text: "Visual review cancelled."))
                statusText = "Cancelled"
                return
            }
            let message = "Visual review failed: \(error.localizedDescription)"
            chatError = message
            messages.append(ChatMessage(role: .assistant, text: message, isError: true))
            statusText = "Visual review failed"
        }
    }

    func renderCurrent() async {
        let code = project.scadCode
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            mesh = nil
            stats = nil
            compileError = nil
            geometryRevision += 1
            flushActiveTab()
            return
        }
        partsRevision += 1
        let renderedTabID = activeTabID
        let renderedTabName = activeTabName
        let assets = assetsDirectory
        renderGeneration += 1
        let generation = renderGeneration
        isRendering = true
        beginStage("Preparing project files…")
        let pendingWrite = writePartModules()
        let configuredBinary = settings.openSCADPath
        defer {
            if generation == renderGeneration {
                isRendering = false
                endActivity()
            }
        }
        do {
            _ = try? await pendingWrite.value()
            let binary = try await BackgroundWork.run { OpenSCADEngine.resolveBinary(configured: configuredBinary) }
            guard generation == renderGeneration, renderedTabID == activeTabID else { return }
            let result = try await RenderProgress.$handler.withValue({ [weak self] stage in
                await MainActor.run {
                    guard let self, self.renderGeneration == generation else { return }
                    if self.isSending {
                        self.activeStage = "Rendering \(renderedTabName) · " + stage
                    } else {
                        let message = "Rendering \(renderedTabName) · " + stage
                        self.activeStage = message
                        self.statusText = message
                    }
                }
            }, operation: {
                try await OpenSCADEngine.compile(scad: code, binary: binary, assetsDirectory: assets)
            })
            guard generation == renderGeneration, renderedTabID == activeTabID else { return }
            mesh = result.mesh
            stats = RenderStats(
                sizeX: Double(result.mesh.bounds.sizeX),
                sizeY: Double(result.mesh.bounds.sizeY),
                sizeZ: Double(result.mesh.bounds.sizeZ),
                triangleCount: result.mesh.triangleCount,
                duration: result.duration,
                format: result.mesh.format.rawValue,
                minX: Double(result.mesh.bounds.minX), minY: Double(result.mesh.bounds.minY), minZ: Double(result.mesh.bounds.minZ),
                maxX: Double(result.mesh.bounds.maxX), maxY: Double(result.mesh.bounds.maxY), maxZ: Double(result.mesh.bounds.maxZ)
            )
            lastLog = result.log
            compileError = nil
            geometryRevision += 1
            cameraResetToken += 1
            let backend = result.usedManifold ? "Manifold" : "CGAL"
            statusText = "Rendered \(result.mesh.triangleCount) triangles in \(stats?.durationText ?? "") (\(backend))"
            markRendered()
            flushActiveTab()
            scheduleFeatureAnalysis(tabID: renderedTabID, mesh: result.mesh)
            scheduleOverlayContactAnalysis()
        } catch {
            guard generation == renderGeneration, renderedTabID == activeTabID else { return }
            if error is CancellationError {
                compileError = nil
                statusText = "Render cancelled"
                return
            }
            if case OpenSCADError.cancelled = error {
                compileError = nil
                statusText = "Render cancelled"
                return
            }
            compileError = error.localizedDescription
            statusText = "OpenSCAD compile failed"
        }
    }

    func resetCamera() {
        cameraResetToken += 1
    }

    private func scadTypes() -> [UTType] {
        if let scad = UTType(filenameExtension: "scad") {
            return [scad, .plainText, .text]
        }
        return [.plainText, .text]
    }
}

extension Notification.Name {
    static let aicadNewProject = Notification.Name("aicad.newProject")
    static let aicadOpen = Notification.Name("aicad.open")
    static let aicadSave = Notification.Name("aicad.save")
    static let aicadSaveAs = Notification.Name("aicad.saveAs")
    static let aicadExportSTL = Notification.Name("aicad.exportSTL")
    static let aicadExport3MF = Notification.Name("aicad.export3MF")
    static let aicadExportDXF = Notification.Name("aicad.exportDXF")
    static let aicadRerender = Notification.Name("aicad.rerender")
}
