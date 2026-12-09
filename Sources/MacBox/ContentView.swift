import SwiftUI
import AppKit
import Virtualization

struct ContentView: View {
    @EnvironmentObject var store: SandboxStore
    @State private var selection: UUID?
    @State private var showingCreate = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(store.sandboxes) { s in
                    SidebarRow(sandbox: s, runner: store.runner(for: s.id)).tag(s.id)
                }
            }
            .navigationTitle("Sandboxes")
            .toolbar {
                ToolbarItem {
                    Button { showingCreate = true } label: { Label("New sandbox", systemImage: "plus") }
                }
            }
        } detail: {
            if let id = selection, let s = store.sandboxes.first(where: { $0.id == id }) {
                SandboxDetailView(sandbox: s, runner: store.runner(for: s.id)).id(s.id)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("No sandbox selected").font(.headline)
                    Text("Create one to run an AI agent with access to a single project folder.")
                        .foregroundStyle(.secondary)
                    Button("New sandbox") { showingCreate = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .sheet(isPresented: $showingCreate) {
            CreateSandboxView { new in selection = new.id }
        }
    }
}

struct SidebarRow: View {
    let sandbox: SandboxConfig
    @ObservedObject var runner: VMRunner

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading) {
                Text(sandbox.name)
                Text(runner.state.rawValue).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var color: Color {
        switch runner.state {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error: return .red
        case .stopped: return .gray
        }
    }
}

// MARK: - Create

struct CreateSandboxView: View {
    @EnvironmentObject var store: SandboxStore
    @Environment(\.dismiss) private var dismiss
    var onCreated: (SandboxConfig) -> Void

    @State private var draft = SandboxConfig(name: "My sandbox", projectPath: "")
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create a sandbox").font(.title2.bold())

            TextField("Name", text: $draft.name)

            GroupBox("Project folder (the only thing the agent can see)") {
                HStack {
                    Text(draft.projectPath.isEmpty ? "No folder selected" : draft.projectPath)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(draft.projectPath.isEmpty ? .secondary : .primary)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                }
                Toggle("Read-only", isOn: $draft.projectReadOnly)
            }

            GroupBox("Resources") {
                Stepper("CPU cores: \(draft.cpus)", value: $draft.cpus, in: 1...max(1, ProcessInfo.processInfo.processorCount))
                Stepper("Memory: \(draft.memoryGB) GB", value: $draft.memoryGB, in: 1...32)
                Stepper("Disk: \(draft.diskGB) GB", value: $draft.diskGB, in: 5...200, step: 5)
            }

            GroupBox("Network") {
                Toggle("Allow internet (NAT)", isOn: $draft.networkEnabled)
                Text(draft.networkEnabled
                     ? "Warning: v0.1 has no domain filtering. With this on, the guest can reach the whole internet and your local network."
                     : "Off: the VM has no network device at all.")
                    .font(.caption)
                    .foregroundStyle(draft.networkEnabled ? .orange : .secondary)
            }

            GroupBox("Installer ISO (optional, attached read-only)") {
                HStack {
                    Text(draft.installerISO ?? "None").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Choose…") { chooseISO() }
                    if draft.installerISO != nil { Button("Clear") { draft.installerISO = nil } }
                }
            }

            if let errorText { Text(errorText).foregroundStyle(.red).font(.callout) }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create") { create() }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.projectPath.isEmpty || draft.name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Share this folder"
        if p.runModal() == .OK, let url = p.url {
            do {
                try FolderPolicy.validate(url)
                draft.projectPath = url.path
                errorText = nil
            } catch { errorText = error.localizedDescription }
        }
    }

    private func chooseISO() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.directoryURL = Paths.images
        if p.runModal() == .OK, let url = p.url { draft.installerISO = url.path }
    }

    private func create() {
        do {
            try store.create(draft)   // stores the canonical folder path; id is unchanged
            onCreated(draft)
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

// MARK: - Detail

enum DetailTab: String, CaseIterable { case display = "Display", log = "Serial log", permissions = "Permissions", audit = "Audit" }

struct SandboxDetailView: View {
    @EnvironmentObject var store: SandboxStore
    let sandbox: SandboxConfig
    @ObservedObject var runner: VMRunner
    @State private var tab: DetailTab = .display
    @State private var confirmReset = false
    @State private var confirmDelete = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("", selection: $tab) {
                ForEach(DetailTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).padding(10)

            Group {
                switch tab {
                case .display: displayTab
                case .log: logTab
                case .permissions: permissionsTab
                case .audit: AuditView(sandboxID: sandbox.id, refresh: runner.state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert("Reset sandbox?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { store.reset(sandbox) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Erases everything inside the VM's disk. Your project folder on the Mac is not touched.") }
        .alert("Delete sandbox?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { store.delete(sandbox) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Deletes the VM and its settings. Your project folder on the Mac is not touched.") }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(sandbox.name).font(.title2.bold())
                Text(runner.state.rawValue).foregroundStyle(.secondary)
            }
            Spacer()
            let idle = runner.state == .stopped || runner.state == .error
            Button("Start") { runner.start(sandbox) }.buttonStyle(.borderedProminent).disabled(!idle)
            Button("Stop") { runner.requestStop() }.disabled(runner.state != .running)
            Button("Force stop", role: .destructive) { runner.forceStop() }
                .disabled(!(runner.state == .running || runner.state == .stopping || runner.state == .starting))
            Menu {
                if sandbox.installerISO != nil {
                    Button("Detach installer ISO") {
                        var s = sandbox
                        s.installerISO = nil
                        try? store.update(s)
                    }.disabled(!idle)
                }
                Button("Reset…") { confirmReset = true }.disabled(!idle)
                Button("Delete…", role: .destructive) { confirmDelete = true }.disabled(!idle)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).frame(width: 30)
        }
        .padding()
    }

    private var displayTab: some View {
        ZStack {
            if let vm = runner.virtualMachine {
                VMDisplay(virtualMachine: vm)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "power").font(.largeTitle).foregroundStyle(.secondary)
                    Text("Sandbox is not running").foregroundStyle(.secondary)
                    if let e = runner.lastError { Text(e).foregroundStyle(.red).padding(.horizontal) }
                    if sandbox.installerISO != nil {
                        Text("An installer ISO is attached. After installing Linux to the disk, remove the ISO so the sandbox boots from disk.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 40)
                    }
                }
            }
        }
        .background(Color.black.opacity(0.06))
    }

    private var logTab: some View {
        ScrollView {
            Text(runner.consoleLog.isEmpty ? "No serial output yet." : runner.consoleLog)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
    }

    private var permissionsTab: some View {
        Form {
            LabeledContent("Shared folder", value: sandbox.projectPath)
            LabeledContent("Folder access", value: sandbox.projectReadOnly ? "Read-only" : "Read / write")
            LabeledContent("Internet", value: sandbox.networkEnabled ? "NAT (unfiltered)" : "Blocked (no network device)")
            LabeledContent("Host credentials", value: "Never shared")
            LabeledContent("Clipboard", value: "Disabled")
            LabeledContent("CPU / memory / disk", value: "\(sandbox.cpus) cores / \(sandbox.memoryGB) GB / \(sandbox.diskGB) GB")
            Section("Inside the guest") {
                Text("mkdir -p /mnt/workspace && mount -t virtiofs workspace /mnt/workspace")
                    .font(.system(.body, design: .monospaced)).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Audit

struct AuditView: View {
    let sandboxID: UUID
    let refresh: VMState
    var body: some View {
        let events = AuditLogger.read(sandboxID)
        if events.isEmpty {
            Text("No events yet.").foregroundStyle(.secondary)
        } else {
            List(events) { e in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(e.kind).font(.system(.body, design: .monospaced).bold())
                        Spacer()
                        Text(e.time.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                    }
                    if !e.detail.isEmpty { Text(e.detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }
}

// MARK: - VM display

struct VMDisplay: NSViewRepresentable {
    let virtualMachine: VZVirtualMachine

    func makeNSView(context: Context) -> VZVirtualMachineView {
        let v = VZVirtualMachineView()
        v.virtualMachine = virtualMachine
        v.capturesSystemKeys = true
        return v
    }

    func updateNSView(_ v: VZVirtualMachineView, context: Context) {
        if v.virtualMachine !== virtualMachine { v.virtualMachine = virtualMachine }
    }
}
