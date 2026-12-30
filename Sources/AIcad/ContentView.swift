import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: CADStore
    @State private var showHistory = false

    var body: some View {
        VStack(spacing: 0) {
            TabStripView()
            Divider()
            HSplitView {
            ChatPaneView()
                .frame(minWidth: 340, idealWidth: 440, maxWidth: 640)
            Viewport3DView()
                .frame(minWidth: 480)
            }
        }
        .navigationTitle(store.windowTitle)
        .toolbar {
            ToolbarItem(placement: .status) {
                if store.isBusy {
                    ActivityPill(compact: true)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.newProject()
                } label: {
                    Label("New", systemImage: "doc")
                }
                .help("New Project")

                Button {
                    store.openSCADFile()
                } label: {
                    Label("Open", systemImage: "folder")
                }
                .help("Open .scad")

                Button {
                    store.saveSCADFile()
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .help("Save .scad")

                Button {
                    store.importModelPanel()
                } label: {
                    Label("Import Model…", systemImage: "square.and.arrow.down.on.square")
                }
                .help("Import STL, 3MF, OFF, AMF, SVG, DXF, OBJ, PLY, USDZ, GLB, or glTF")

                Button {
                    store.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(!store.canUndo)
                .help("Undo (⌘Z)")

                Button {
                    store.redo()
                } label: {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
                .disabled(!store.canRedo)
                .help("Redo (⇧⌘Z)")

                Button {
                    showHistory.toggle()
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                .help("Jump to any saved version")
                .popover(isPresented: $showHistory) {
                    HistoryPopover()
                        .environmentObject(store)
                }

                Button {
                    store.exportSTL()
                } label: {
                    Label("Export STL", systemImage: "square.and.arrow.up")
                }
                .help("Export STL")
                .disabled(!store.canExport)

                Button {
                    Task { await store.renderCurrent(); store.recordManualEditIfNeeded() }
                } label: {
                    Label("Re-render", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("Re-render")
                .disabled(store.isRendering || !store.canExport)

                Button {
                    store.beginManualPinMode()
                } label: {
                    Label("Laser Dot", systemImage: "smallcircle.filled.circle")
                        .foregroundStyle(store.pinPlacementMode ? LaserColor.swiftUI(store.laserColor) : Color.primary)
                }
                .help("Place a \(LaserColor.title(store.pinPlacementMode ? store.laserColor : (store.manualLaserChoice ?? LaserColor.nextAutomatic(for: store.pins)))) laser dot")
                .disabled(store.mesh == nil)

                SettingsLink {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text(store.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let path = store.settings.resolvedOpenSCADPath {
                    Text(path)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else {
                    Text("OpenSCAD not found")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.bar)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aicadNewProject)) { _ in store.newProject() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadOpen)) { _ in store.openSCADFile() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadSave)) { _ in store.saveSCADFile() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadSaveAs)) { _ in store.saveSCADFile(forcePanel: true) }
        .onReceive(NotificationCenter.default.publisher(for: .aicadExportSTL)) { _ in store.exportSTL() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadExport3MF)) { _ in store.export3MF() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadExportDXF)) { _ in store.exportWireEDMDXFFromUI() }
        .sheet(isPresented: $store.showOpenSCADCode) {
            OpenSCADCodeSheet()
                .environmentObject(store)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aicadToggleCode)) { _ in
            store.showOpenSCADCode.toggle()
        }
        .sheet(isPresented: $store.showFitTestDetailSheet) {
            if let report = store.lastFitTestReport {
                FitTestDetailSheet(report: report)
                    .environmentObject(store)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aicadImport)) { _ in store.importModelPanel() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadUndo)) { _ in store.undo() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadRedo)) { _ in store.redo() }
        .onReceive(NotificationCenter.default.publisher(for: .aicadRerender)) { _ in
            Task { await store.renderCurrent(); store.recordManualEditIfNeeded() }
        }
    }
}


struct HistoryPopover: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("History")
                .font(.headline)
            if store.history.entries.isEmpty {
                Text("No versions yet.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(store.history.entries.enumerated()), id: \.element.id) { index, entry in
                            Button {
                                store.jumpToHistory(index)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.summary)
                                            .font(.callout.weight(index == store.history.index ? .semibold : .regular))
                                        Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if index == store.history.index {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.blue)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(index == store.history.index ? Color.accentColor.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}


/// Native-looking strip of object tabs across the top of the window.
struct TabStripView: View {
    @EnvironmentObject var store: CADStore

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(store.tabs) { tab in
                        TabChip(tab: tab, isActive: tab.id == store.activeTabID)
                    }
                }
                .padding(.horizontal, 8)
            }
            Button {
                store.addTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help("Add object tab")
            .disabled(store.isBusy)
            .padding(.trailing, 8)
        }
        .padding(.vertical, 5)
        .background(.bar)
    }
}

struct TabChip: View {
    @EnvironmentObject var store: CADStore
    let tab: ProjectTab
    let isActive: Bool

    var body: some View {
        HStack(spacing: 6) {
            if store.isSending && store.sendingTabID == tab.id {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
            } else if tab.drawing2D != nil {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.green)
            }
            Text(tab.name)
                .font(.callout.weight(isActive ? .semibold : .regular))
                .lineLimit(1)
            if tab.isMockup {
                Text("MOCKUP")
                    .font(.system(size: 9, weight: .heavy))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
                    .foregroundStyle(.white)
                    .help("Temporary mockup tab — answer \"Is this right?\" above the viewport")
            }
            if store.tabs.count > 1 && isActive {
                Button {
                    Task { await store.deleteTab(id: tab.id) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close tab")
                .disabled(store.isBusy)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(isActive ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isActive ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            store.promptRenameTab(id: tab.id)
        }
        .onTapGesture {
            Task { await store.selectTab(id: tab.id) }
        }
        .contextMenu {
            Button("Rename…") { store.promptRenameTab(id: tab.id) }
            Button("Duplicate") {
                if let copy = store.duplicateTab(id: tab.id) {
                    Task { await store.selectTab(id: copy.id) }
                }
            }
            Divider()
            Button("Close Tab", role: .destructive) {
                Task { await store.deleteTab(id: tab.id) }
            }
            .disabled(store.tabs.count <= 1)
        }
        .help("Object tab \(tab.name) — module \(tab.slug)(). Double-click to rename.")
    }
}
