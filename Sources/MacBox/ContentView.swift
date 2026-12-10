import SwiftUI
import AppKit
import Virtualization

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var store: SandboxStore
    @StateObject private var installer = ImageInstaller()
    @StateObject private var updater = Updater()
    @State private var selection: UUID?
    @State private var showingCreate = false

    var body: some View {
        if !ImageInstaller.isInstalled && installer.phase != .done {
            GetReadyView(installer: installer)
        } else {
            NavigationSplitView {
                List(selection: $selection) {
                    ForEach(store.sandboxes) { s in
                        SidebarRow(sandbox: s, runner: store.runner(for: s.id)).tag(s.id)
                    }
                }
                .navigationTitle("My safe boxes")
                .safeAreaInset(edge: .bottom) {
                    UpdateFooter(updater: updater, installer: installer,
                                 anyRunning: { store.sandboxes.contains { let st = store.runner(for: $0.id).state; return st != .stopped && st != .error } })
                }
                .toolbar {
                    ToolbarItem {
                        Button { showingCreate = true } label: { Label("New safe box", systemImage: "plus") }
                    }
                }
            } detail: {
                if let id = selection, let s = store.sandboxes.first(where: { $0.id == id }) {
                    SandboxDetailView(sandbox: s, runner: store.runner(for: s.id)).id(s.id)
                } else {
                    WelcomeView { showingCreate = true }
                }
            }
            .sheet(isPresented: $showingCreate) {
                CreateSandboxView { new in selection = new.id }
            }
            .onAppear { if selection == nil { selection = store.sandboxes.first?.id } }
            .task { await updater.check() }
        }
    }
}

// MARK: - Version and updates

struct UpdateFooter: View {
    @ObservedObject var updater: Updater
    @ObservedObject var installer: ImageInstaller
    /// Checked at click time, so a running box is never killed by an update.
    let anyRunning: () -> Bool
    @State private var updatingDisk = false
    @State private var mustStopBoxes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            switch updater.state {
            case .available(let v):
                Label("MacBox \(v) is available", systemImage: "arrow.down.circle.fill")
                    .font(.callout.bold()).foregroundStyle(.tint)
                Button("Update now") {
                    if anyRunning() { mustStopBoxes = true } else { Task { await updater.installApp() } }
                }.buttonStyle(.borderedProminent)
                if mustStopBoxes { Text("Turn off your boxes first, then click Update now.").font(.caption).foregroundStyle(.orange) }
            case .installing:
                ProgressView("Updating… MacBox will reopen").font(.caption)
            case .failed(let msg):
                Text(msg).font(.caption).foregroundStyle(.orange).lineLimit(3)
                Button("Try again") { Task { await updater.check() } }.font(.caption)
            case .checking:
                Text("Checking for updates…").font(.caption).foregroundStyle(.secondary)
            case .upToDate, .idle:
                Button("Check for updates") { Task { await updater.check() } }
                    .buttonStyle(.link).font(.caption)
            }

            if updatingDisk {
                switch installer.phase {
                case .downloading(let f):
                    ProgressView(value: f) { Text("New Linux disk… \(Int(f * 100))%").font(.caption) }
                case .verifying, .unpacking:
                    ProgressView("Preparing the new disk…").font(.caption)
                case .failed(let m):
                    Text(m).font(.caption).foregroundStyle(.orange)
                default:
                    EmptyView()
                }
            } else if updater.diskUpdateAvailable {
                Text("A newer Linux disk is available. New boxes will use it; existing boxes are not changed.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Download new Linux disk") {
                    updatingDisk = true
                    Task {
                        await installer.install(force: true)
                        updatingDisk = false
                        await updater.check()
                    }
                }.font(.caption)
            }

            Text("MacBox \(Updater.currentVersion)" + (Updater.diskVersion.map { " · Linux disk \($0)" } ?? ""))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

// MARK: - First run: download the Linux disk

struct GetReadyView: View {
    @ObservedObject var installer: ImageInstaller

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill").font(.system(size: 56)).foregroundStyle(.tint)
            Text("Welcome to MacBox").font(.largeTitle.bold())
            Text("MacBox gives you a private computer inside your Mac. Anything you run in it is locked away from your own files, passwords and accounts.")
                .multilineTextAlignment(.center).frame(maxWidth: 460).foregroundStyle(.secondary)

            switch installer.phase {
            case .idle:
                Button("Get started") { Task { await installer.install() } }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Text("One-time download of a ready-made Linux desktop, about 1 GB. After that, new boxes open in about a minute.").font(.caption).foregroundStyle(.secondary)
            case .downloading(let f):
                ProgressView(value: f) { Text("Downloading… \(Int(f * 100))%") }.frame(width: 320)
            case .verifying:
                ProgressView("Checking the download…")
            case .unpacking:
                ProgressView("Getting things ready…")
            case .done:
                Text("Ready!")
            case .failed(let message):
                Text(message).foregroundStyle(.red).multilineTextAlignment(.center).frame(maxWidth: 460)
                Button("Try again") { Task { await installer.install() } }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct WelcomeView: View {
    var onCreate: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "shippingbox.fill").font(.system(size: 52)).foregroundStyle(.tint)
            Text("Make your first safe box").font(.title.bold())
            Text("A safe box is a separate computer that lives inside this window. Open websites, run apps or try risky files there. If anything goes wrong, erase the box and your Mac is untouched.")
                .multilineTextAlignment(.center).frame(maxWidth: 460).foregroundStyle(.secondary)
            Button("Create a safe box", action: onCreate)
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                Text(statusText(runner.state)).font(.caption).foregroundStyle(.secondary)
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

func internetHelp(_ choice: CreateSandboxView.InternetChoice) -> String {
    switch choice {
    case .off:
        return "The box is completely cut off from the internet. Web apps will not work."
    case .normal:
        return "Needed for websites and email. The box can reach the internet but still cannot see your Mac's files."
    case .tor:
        return "Everything the box sends goes through the Tor network, which hides your location from websites. It is slower, and some sites block Tor. Logging in to your own accounts still reveals who you are."
    }
}

func statusText(_ state: VMState) -> String {
    switch state {
    case .stopped: return "Off"
    case .starting: return "Starting…"
    case .running: return "On"
    case .stopping: return "Shutting down…"
    case .error: return "Problem"
    }
}

// MARK: - Create

struct CreateSandboxView: View {
    @EnvironmentObject var store: SandboxStore
    @Environment(\.dismiss) private var dismiss
    var onCreated: (SandboxConfig) -> Void

    enum Power: String, CaseIterable { case light = "Light", standard = "Standard" }

    @State private var name = "My safe box"
    @State private var chosenApps: Set<String> = Set(AppCatalog.defaultIDs)
    @State private var folderPath = ""
    @State private var readOnly = false
    enum InternetChoice: String, CaseIterable { case off = "Off", normal = "Normal", tor = "Through Tor" }
    @State private var internet: InternetChoice = .normal
    @State private var power: Power = .standard
    @State private var clipboard = false
    @State private var errorText: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("New safe box").font(.title.bold())

                TextField("Name", text: $name).textFieldStyle(.roundedBorder)

                section("1. Apps") {
                    Label("Included: \(AppCatalog.included).", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout)
                    Text("Optional extras (downloaded the first time the box starts):")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(AppCatalog.all) { app in
                        Toggle(isOn: Binding(
                            get: { chosenApps.contains(app.id) },
                            set: { on in if on { chosenApps.insert(app.id) } else { chosenApps.remove(app.id) } }
                        )) {
                            VStack(alignment: .leading) {
                                Text(app.title)
                                Text(app.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                section("2. Share a folder from your Mac?") {
                    if folderPath.isEmpty {
                        Label("Nothing is shared. The box cannot see any of your files. (Most secure)", systemImage: "checkmark.shield")
                            .foregroundStyle(.green)
                        Button("Share one folder…") { chooseFolder() }
                    } else {
                        Label(folderPath, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                        Toggle("Box can look but not change (read-only)", isOn: $readOnly)
                        Button("Don't share anything") { folderPath = "" }
                    }
                }

                section("3. Internet") {
                    Picker("", selection: $internet) {
                        ForEach(InternetChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(internetHelp(internet)).font(.caption)
                        .foregroundStyle(internet == .off ? Color.secondary : Color.orange)
                    Text("The first-time setup always uses the normal internet briefly to install your apps.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("4. Copy and paste") {
                    Toggle("Allow copy and paste between my Mac and the box", isOn: $clipboard)
                    Text(clipboard
                         ? "Anything you copy on your Mac can be pasted in the box, and the box can put text on your Mac's clipboard. Only use this for boxes you trust."
                         : "Off: nothing on your Mac's clipboard (like passwords) can reach the box. (Most secure)")
                        .font(.caption).foregroundStyle(clipboard ? .orange : .secondary)
                }

                section("5. Speed") {
                    Picker("", selection: $power) {
                        ForEach(Power.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(power == .light ? "Uses less of your Mac. Good for simple tasks." : "Smoother for browsers and office apps.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if let errorText { Text(errorText).foregroundStyle(.red).font(.callout) }

                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                    Button("Create") { create() }
                        .buttonStyle(.borderedProminent)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(24)
        }
        .frame(width: 540, height: 640)
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Share this folder"
        p.message = "Pick ONE folder to share with the box. Click the folder once so it is highlighted."
        if p.runModal() == .OK, let url = p.url {
            do {
                folderPath = try FolderPolicy.validate(url).path
                errorText = nil
            } catch { errorText = error.localizedDescription }
        }
    }

    private func create() {
        let cores = ProcessInfo.processInfo.processorCount
        let ramGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        var s = SandboxConfig(name: name.trimmingCharacters(in: .whitespaces), projectPath: folderPath)
        s.projectReadOnly = readOnly
        s.networkEnabled = internet != .off
        s.torMode = internet == .tor
        s.clipboard = clipboard
        s.baseImage = Paths.baseImage.path
        s.apps = AppCatalog.all.map(\.id).filter { chosenApps.contains($0) }
        // No extras: the disk is already finished, so the box is ready on its very first start.
        s.setupDone = (s.apps ?? []).isEmpty ? true : nil
        switch power {
        case .light:
            s.cpus = min(2, cores); s.memoryGB = 2
        case .standard:
            s.cpus = max(2, min(4, cores / 2)); s.memoryGB = ramGB >= 16 ? 6 : 4
        }
        do {
            try store.create(s)
            onCreated(s)
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

// MARK: - Detail

enum DetailTab: String, CaseIterable { case screen = "Screen", safety = "Safety", activity = "Activity" }

struct SandboxDetailView: View {
    @EnvironmentObject var store: SandboxStore
    let sandbox: SandboxConfig
    @ObservedObject var runner: VMRunner
    @State private var tab: DetailTab = .screen
    @State private var confirmReset = false
    @State private var confirmDelete = false
    @State private var restartAfterSetup = false
    @State private var errorText: String?
    @State private var showingBridges = false
    @State private var bridgesDraft = ""

    private var idle: Bool { runner.state == .stopped || runner.state == .error }
    private var firstRun: Bool { sandbox.baseImage != nil && sandbox.setupDone != true }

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
                case .screen: screenTab
                case .safety: safetyTab
                case .activity: activityTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: runner.setupComplete) { done in
            if done {
                store.finishSetup(sandbox.id)
                restartAfterSetup = true
            }
        }
        .onChange(of: runner.state) { newState in
            if newState == .stopped && restartAfterSetup {
                restartAfterSetup = false
                Task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if let s = store.sandboxes.first(where: { $0.id == sandbox.id }) { runner.start(s) }
                }
            }
        }
        .sheet(isPresented: $showingBridges) { bridgesSheet }
        .alert("Erase this box and start fresh?", isPresented: $confirmReset) {
            Button("Erase", role: .destructive) { store.reset(sandbox) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Everything inside the box is removed and it is set up again. Your Mac and any shared folder are not touched.") }
        .alert("Delete this box?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { store.delete(sandbox) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The box and everything inside it is deleted. Your Mac and any shared folder are not touched.") }
    }

    // MARK: Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(sandbox.name).font(.title2.bold())
                Text(statusText(runner.state)).foregroundStyle(.secondary)
            }
            Spacer()
            if idle {
                Button(firstRun ? "Set up and start" : "Turn on") { runner.start(sandbox) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button("Turn off") { runner.requestStop() }.disabled(runner.state != .running)
                Button("Force off", role: .destructive) { runner.forceStop() }
            }
            Menu {
                Menu("Internet") {
                    Button((!sandbox.networkEnabled ? "✓ " : "") + "Off (most secure)") { setInternet(.off) }
                    Button((sandbox.networkEnabled && sandbox.torMode != true ? "✓ " : "") + "Normal") { setInternet(.normal) }
                    Button((sandbox.networkEnabled && sandbox.torMode == true ? "✓ " : "") + "Through Tor") { setInternet(.tor) }
                }.disabled(!idle)
                Button((sandbox.clipboard == true ? "✓ " : "") + "Allow copy and paste") {
                    var s = sandbox
                    s.clipboard = !(s.clipboard ?? false)
                    try? store.update(s)
                }.disabled(!idle)
                Button("Tor bridges…") {
                    bridgesDraft = sandbox.torBridges ?? ""
                    showingBridges = true
                }.disabled(!idle)
                Button("Share a different folder…") { chooseFolder() }.disabled(!idle)
                if sandbox.hasSharedFolder {
                    Button("Stop sharing my folder") {
                        var s = sandbox
                        s.projectPath = ""
                        try? store.update(s)
                    }.disabled(!idle)
                    Button("Show shared folder in Finder") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: sandbox.projectPath))
                    }
                }
                Divider()
                Button("Erase and start fresh…") { confirmReset = true }.disabled(!idle)
                Button("Delete…", role: .destructive) { confirmDelete = true }.disabled(!idle)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).frame(width: 30)
        }
        .padding()
    }

    // MARK: Tabs

    private var screenTab: some View {
        VStack(spacing: 0) {
            if runner.state == .running && firstRun && runner.setupFailed {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Setup could not finish. The box could not download its apps, usually because there is no internet connection.",
                          systemImage: "exclamationmark.triangle.fill").font(.callout.bold()).foregroundStyle(.red)
                    Text("Check your Mac's internet, then choose Force off, then the ⋯ menu, then \"Erase and start fresh\", and set up again.")
                        .font(.caption)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.12))
            } else if runner.state == .running && firstRun {
                VStack(alignment: .leading, spacing: 6) {
                    if let p = runner.setupProgress {
                        ProgressView(value: p) { Text("Installing your extra apps… \(Int(p * 100))%").font(.callout.bold()) }
                    } else {
                        ProgressView { Text("Downloading and preparing… (the percentage appears soon)").font(.callout.bold()) }
                    }
                    if let started = runner.startedAt {
                        TimelineView(.periodic(from: .now, by: 15)) { ctx in
                            Text("Running for \(Int(ctx.date.timeIntervalSince(started) / 60)) min")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("This only happens once, for the extra apps you picked. The box restarts by itself when done. Please keep MacBox open.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.15))
            }
            if runner.state == .running && sandbox.netMode == "tor" {
                torBanner
            }
            ZStack {
                if let vm = runner.virtualMachine {
                    VMDisplay(virtualMachine: vm)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "power").font(.largeTitle).foregroundStyle(.secondary)
                        Text("This box is off.").foregroundStyle(.secondary)
                        Text(firstRun ? "Click \"Set up and start\" to begin." : "Click \"Turn on\". The desktop appears in about a minute.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let e = runner.lastError ?? errorText {
                            Text(e).foregroundStyle(.red).multilineTextAlignment(.center).padding(.horizontal, 40)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.06))
        }
    }

    @ViewBuilder
    private var torBanner: some View {
        let p = runner.torProgress
        VStack(alignment: .leading, spacing: 6) {
            if p == 100 {
                Label("Connected through Tor", systemImage: "checkmark.shield.fill")
                    .font(.callout.bold()).foregroundStyle(.green)
            } else {
                ProgressView(value: Double(p ?? 0), total: 100) {
                    Text(p == nil ? "Starting Tor…" : "Connecting to Tor… \(p!)%").font(.callout.bold())
                }
                if let w = runner.torWarning {
                    Text("Tor says: \(w)").font(.caption).foregroundStyle(.orange).lineLimit(2)
                }
                if let started = runner.startedAt {
                    TimelineView(.periodic(from: .now, by: 15)) { ctx in
                        if ctx.date.timeIntervalSince(started) > 120 {
                            Text("Taking a while? Your internet provider may block Tor. Turn the box off, then use ⋯ → Tor bridges… to add bridges.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background((p == 100 ? Color.green : Color.purple).opacity(0.10))
    }

    private var bridgesSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tor bridges").font(.title2.bold())
            Text("If Tor cannot connect, your network may block it. Bridges are hidden entry points that help.")
                .foregroundStyle(.secondary)
            Text("1. On your Mac, open bridges.torproject.org\n2. Choose \"obfs4\" and copy the bridge lines\n3. Paste them below (one per line) and click Save")
                .font(.callout)
            TextEditor(text: $bridgesDraft)
                .font(.system(.caption, design: .monospaced))
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            let kept = CloudInit.cleanBridges(bridgesDraft).split(separator: "\n").count
            Text(kept == 0 ? "No valid bridge lines yet. Leave empty to connect to Tor directly." : "\(kept) valid bridge line(s).")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Remove bridges") { bridgesDraft = "" }
                Spacer()
                Button("Cancel") { showingBridges = false }
                Button("Save") {
                    var s = sandbox
                    let cleaned = CloudInit.cleanBridges(bridgesDraft)
                    s.torBridges = cleaned.isEmpty ? nil : cleaned
                    try? store.update(s)
                    showingBridges = false
                }.buttonStyle(.borderedProminent)
            }
        }
        .padding(20).frame(width: 520)
    }

    private var safetyTab: some View {
        Form {
            Section("What this box can do") {
                row("folder", "Your files",
                    sandbox.hasSharedFolder
                    ? "Only this folder: \(sandbox.projectPath) (\(sandbox.projectReadOnly ? "look only" : "look and change"))"
                    : "Nothing. It cannot see any of your files.",
                    good: !sandbox.hasSharedFolder)
                row("network", "Internet",
                    !sandbox.networkEnabled ? "Off. Completely cut off."
                    : sandbox.torMode == true ? "Through Tor. Everything is routed over the Tor network; nothing can bypass it, and the box has no administrator rights to change that."
                    : "Normal. It can reach websites, but cannot see your Mac.",
                    good: !sandbox.networkEnabled || sandbox.torMode == true)
                row("key", "Your passwords and accounts", "Never shared.", good: true)
                row("doc.on.clipboard", "Copy and paste",
                    sandbox.clipboard == true ? "Shared with your Mac. Turn off from the ⋯ menu when you don't need it." : "Not shared between your Mac and the box.",
                    good: sandbox.clipboard != true)
                row("cpu", "Power", "\(sandbox.cpus) cores, \(sandbox.memoryGB) GB memory, \(sandbox.diskGB) GB space", good: true)
            }
            if sandbox.hasSharedFolder {
                Section("Where your shared folder appears inside the box") {
                    Text("In the box, open the Shared folder in your home folder.")
                }
            }
            Section("Good to know") {
                Text("Nothing inside the box can reach the rest of your Mac. Virtual machines are very strong protection, but no software is perfect, so keep macOS up to date.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ icon: String, _ title: String, _ text: String, good: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: icon).frame(width: 24).foregroundStyle(good ? .green : .orange)
            VStack(alignment: .leading) {
                Text(title).bold()
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var activityTab: some View {
        VStack(spacing: 0) {
            AuditView(sandboxID: sandbox.id, refresh: runner.state)
            Divider()
            DisclosureGroup("Technical log") {
                ScrollView {
                    Text(runner.consoleLog.isEmpty ? "Nothing yet." : runner.consoleLog)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 120)
            }.padding(10)
        }
    }

    private func setInternet(_ choice: CreateSandboxView.InternetChoice) {
        var s = sandbox
        s.networkEnabled = choice != .off
        s.torMode = choice == .tor
        try? store.update(s)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Share this folder"
        p.message = "Pick ONE folder to share with the box. Click the folder once so it is highlighted."
        if p.runModal() == .OK, let url = p.url {
            do {
                var s = sandbox
                s.projectPath = try FolderPolicy.validate(url).path
                try store.update(s)
                errorText = nil
            } catch { errorText = error.localizedDescription }
        }
    }
}

// MARK: - Audit

struct AuditView: View {
    let sandboxID: UUID
    let refresh: VMState
    var body: some View {
        let events = AuditLogger.read(sandboxID)
        if events.isEmpty {
            Text("Nothing has happened yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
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
        if #available(macOS 14.0, *) { v.automaticallyReconfiguresDisplay = true }
        return v
    }

    func updateNSView(_ v: VZVirtualMachineView, context: Context) {
        if v.virtualMachine !== virtualMachine { v.virtualMachine = virtualMachine }
    }
}
