import SwiftUI
import AppKit

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared
    @State private var keyDraft = ""
    @State private var modelDraft = ""
    @State private var pathDraft = ""
    @State private var endpointDraft = ""
    @State private var testResult = ""
    @State private var isTesting = false
    @State private var revealKey = false
    @State private var portDraft = ""

    var body: some View {
        Form {
            Section("Grok API") {
                HStack {
                    if revealKey {
                        TextField("xAI API key", text: $keyDraft)
                    } else {
                        SecureField("xAI API key", text: $keyDraft)
                    }
                    Toggle("Show", isOn: $revealKey)
                        .toggleStyle(.checkbox)
                }
                Text(settings.keyStorageNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("If nothing is saved here, AIcad uses XAI_API_KEY, then ~/.ssh/openai.key, then the Grok key in ~/.ssh/openAI.keys.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Save Key") {
                        settings.saveAPIKey(keyDraft)
                    }
                    Button("Clear Saved Key") {
                        settings.saveAPIKey("")
                        keyDraft = settings.apiKey
                    }
                }

                Picker("Model", selection: $modelDraft) {
                    ForEach(AppSettings.knownModels, id: \.self) { name in
                        Text(name).tag(name)
                    }
                    if !AppSettings.knownModels.contains(modelDraft) && !modelDraft.isEmpty {
                        Text(modelDraft).tag(modelDraft)
                    }
                }
                TextField("Or type a model name", text: $modelDraft)
                Text("grok-4.7 is the default and most capable, but detailed models can take several minutes. For faster replies try grok-4.5 or grok-4.20-0309-non-reasoning.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("API endpoint", text: $endpointDraft)
                Button("Save Model") {
                    settings.saveModel(modelDraft)
                    settings.saveEndpoint(endpointDraft)
                }
            }

            Section("Visual Self-Review") {
                Toggle("Let Grok inspect each new 3D render", isOn: Binding(
                    get: { settings.autoVisualReview },
                    set: { settings.saveAutoVisualReview($0) }
                ))
                Text("After Grok writes a model and it renders, AIcad sends Grok a snapshot. Grok returns improved code only if it sees something worth changing. This happens at most once per prompt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Bell Sound") {
                Toggle("Ring a bell when AIcad is waiting for you", isOn: Binding(
                    get: { UserDefaults.standard.object(forKey: SoundNotifier.defaultsKey) == nil ? true : UserDefaults.standard.bool(forKey: SoundNotifier.defaultsKey) },
                    set: { UserDefaults.standard.set($0, forKey: SoundNotifier.defaultsKey) }
                ))
                Text("The bell rings when Grok asks a question, asks you to place a pin, or finishes an edit and asks if it looks right.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("OpenSCAD") {
                TextField("OpenSCAD binary", text: $pathDraft)
                HStack {
                    Button("Choose…") { chooseBinary() }
                    Button("Auto-detect") {
                        pathDraft = OpenSCADEngine.detectBinary() ?? ""
                        settings.saveOpenSCADPath(pathDraft)
                    }
                    Button("Save Path") {
                        settings.saveOpenSCADPath(pathDraft)
                    }
                    Button(isTesting ? "Testing…" : "Test") {
                        testBinary()
                    }
                    .disabled(isTesting)
                }
                if !testResult.isEmpty {
                    Text(testResult)
                        .font(.caption)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Local IPC") {
                TextField("Port (default 47821)", text: $portDraft)
                Text("AIcad listens only on 127.0.0.1 so local tools can send prompts and read snapshots. AICAD_IPC_PORT overrides this. Restart AIcad after changing the port.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Save Port") {
                    settings.saveIPCPort(Int(portDraft.trimmingCharacters(in: .whitespaces)) ?? 0)
                    portDraft = String(settings.ipcPort)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 460)
        .padding()
        .onAppear {
            settings.reload()
            keyDraft = settings.apiKey
            modelDraft = settings.model
            pathDraft = settings.openSCADPath
            endpointDraft = settings.endpoint
            portDraft = String(settings.ipcPort)
        }
    }

    private func chooseBinary() {
        let panel = NSOpenPanel()
        panel.title = "Choose OpenSCAD"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url {
            var path = url.path
            if path.hasSuffix(".app") {
                path = (path as NSString).appendingPathComponent("Contents/MacOS/OpenSCAD")
            }
            pathDraft = path
            settings.saveOpenSCADPath(path)
        }
    }

    private func testBinary() {
        settings.saveOpenSCADPath(pathDraft)
        let path = settings.resolvedOpenSCADPath
        isTesting = true
        testResult = "Checking…"
        Task {
            defer { isTesting = false }
            guard let path else {
                testResult = "OpenSCAD was not found."
                return
            }
            let version = await OpenSCADEngine.version(of: path)
            let manifold = await OpenSCADEngine.supportsManifold(path)
            testResult = "\(path)\n\(version)\nManifold backend: \(manifold ? "available" : "not available")"
        }
    }
}
