import SwiftUI
import AppKit

@main
struct AIcadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = CADStore()

    var body: some Scene {
        Window("AIcad", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 980, minHeight: 640)
        }
        .defaultSize(width: 1360, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") {
                    NotificationCenter.default.post(name: .aicadNewProject, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Import Model…") {
                    NotificationCenter.default.post(name: .aicadImport, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)

                Button("Open .scad…") {
                    NotificationCenter.default.post(name: .aicadOpen, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)

                Menu("Open Recent") {
                    if store.recentProjects.isEmpty {
                        Button("No Recent Projects") {}
                            .disabled(true)
                    } else {
                        ForEach(store.recentProjects, id: \.self) { path in
                            Button(RecentProjectsStore.menuTitle(for: path, among: store.recentProjects)) {
                                store.openRecentProject(path)
                            }
                        }
                    }
                    Divider()
                    Button("Clear Menu") {
                        store.clearRecentProjects()
                    }
                    .disabled(store.recentProjects.isEmpty)
                }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save .scad") {
                    NotificationCenter.default.post(name: .aicadSave, object: nil)
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Save .scad As…") {
                    NotificationCenter.default.post(name: .aicadSaveAs, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Divider()

                Button("Export STL…") {
                    NotificationCenter.default.post(name: .aicadExportSTL, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])

                Button("Export 3MF…") {
                    NotificationCenter.default.post(name: .aicadExport3MF, object: nil)
                }

                Button("Export Wire-EDM (.dxf)…") {
                    NotificationCenter.default.post(name: .aicadExportDXF, object: nil)
                }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    NotificationCenter.default.post(name: .aicadUndo, object: nil)
                }
                .keyboardShortcut("z", modifiers: .command)

                Button("Redo") {
                    NotificationCenter.default.post(name: .aicadRedo, object: nil)
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                Button(store.showOpenSCADCode ? "Hide OpenSCAD Code" : "Show OpenSCAD Code") {
                    NotificationCenter.default.post(name: .aicadToggleCode, object: nil)
                }
                .keyboardShortcut("c", modifiers: [.command, .option])


                Button("Re-render") {
                    NotificationCenter.default.post(name: .aicadRerender, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        IPCServer.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        IPCServer.shared.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
