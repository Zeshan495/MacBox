import SwiftUI
import AppKit
import Virtualization

// MARK: - Root

struct ContentView: View {
    @EnvironmentObject var store: SandboxStore
    @StateObject private var installer = ImageInstaller()
    @StateObject private var updater = Updater()
    @EnvironmentObject var ui: UIState
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var selection: UUID?
    @State private var showingCreate = false

    var body: some View {
        if !ImageInstaller.isInstalled && installer.phase != .done {
            GetReadyView(installer: installer)
        } else {
            NavigationSplitView(columnVisibility: $columns) {
                List(selection: $selection) {
                    Section("Safe boxes") {
                        ForEach(store.sandboxes) { s in
                            SidebarRow(sandbox: s, runner: store.runner(for: s.id)).tag(s.id)
                        }
                    }
                }
                .listStyle(.sidebar)
                .navigationTitle("MacBox")
                .navigationSplitViewColumnWidth(min: 230, ideal: 260)
                .safeAreaInset(edge: .top) {
                    Button { showingCreate = true } label: {
                        Label("New safe box", systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 4)
                }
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
            .onAppear { KeyShortcuts.install() }
            .onChange(of: ui.immersive) { on in withAnimation { columns = on ? .detailOnly : .all } }
            .toolbar(ui.immersive ? .hidden : .visible, for: .windowToolbar)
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
        VStack(alignment: .leading, spacing: 8) {
            switch updater.state {
            case .available(let v):
                Notice(kind: .info, icon: "arrow.down.circle.fill", title: "MacBox \(v) is available") {
                    Button("Update now") {
                        if anyRunning() { mustStopBoxes = true } else { Task { await updater.installApp() } }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small).padding(.top, 2)
                }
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

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "checkmark.shield").foregroundStyle(.secondary)
                Text("MacBox \(Updater.currentVersion)" + (Updater.diskVersion.map { " · disk \($0)" } ?? ""))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }
}

// MARK: - First run: download the Linux disk

struct GetReadyView: View {
    @ObservedObject var installer: ImageInstaller

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 104, height: 104)
                    Text("Welcome to MacBox").font(.system(size: 34, weight: .bold))
                    Text("A private computer inside your Mac. Anything you run in it stays locked away from your files, passwords and accounts.")
                        .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 540)
                }
                HStack(alignment: .top, spacing: 12) {
                    FeatureTile(icon: "lock.shield", title: "Walled off", text: "Each box is a separate virtual machine. It can't see your Mac.")
                    FeatureTile(icon: "network.badge.shield.half.filled", title: "Your internet rules", text: "Off, normal, or only through your VPN with a kill switch.")
                    FeatureTile(icon: "arrow.counterclockwise", title: "Erase anytime", text: "Something went wrong? Erase the box. Your Mac is untouched.")
                }
                .frame(maxWidth: 760)

                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        switch installer.phase {
                        case .idle:
                            Text("Get the Linux desktop").font(.headline)
                            Text("One-time download, about 1 GB. After that, new boxes open in about a minute.")
                                .font(.callout).foregroundStyle(.secondary)
                            Button { Task { await installer.install() } } label: {
                                Label("Get started", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(PrimaryButtonStyle()).padding(.top, 4)
                        case .downloading(let f):
                            Text("Downloading the Linux desktop…").font(.headline)
                            ProgressView(value: f)
                            Text("\(Int(f * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        case .verifying:
                            Text("Checking the download…").font(.headline)
                            ProgressView()
                        case .unpacking:
                            Text("Getting things ready…").font(.headline)
                            ProgressView()
                        case .done:
                            Label("Ready", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                        case .failed(let message):
                            Notice(kind: .problem, icon: "exclamationmark.triangle.fill", title: "The download didn't finish", message: message)
                            Button("Try again") { Task { await installer.install() } }.buttonStyle(PrimaryButtonStyle())
                        }
                    }
                }
                .frame(maxWidth: 520)
            }
            .padding(48)
            .frame(maxWidth: .infinity)
        }
    }
}

struct WelcomeView: View {
    var onCreate: () -> Void
    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
                    Text("Create your first safe box").font(.system(size: 30, weight: .bold))
                    Text("A safe box is a separate computer inside this window. Browse, run apps, try risky files or let an AI agent work, without risking your Mac.")
                        .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 560)
                }
                Button(action: onCreate) { Label("Create a safe box", systemImage: "plus") }
                    .buttonStyle(PrimaryButtonStyle())
                HStack(alignment: .top, spacing: 12) {
                    FeatureTile(icon: "folder.badge.minus", title: "Nothing shared by default", text: "Share one folder only if you want to. Your passwords and keys never go in.")
                    FeatureTile(icon: "arrow.up.left.and.arrow.down.right", title: "Feels like a real computer", text: "Full screen, sharp text, and Mac shortcuts like Cmd+C and Cmd+V.")
                    FeatureTile(icon: "sparkles", title: "Ready for AI agents", text: "Python, Node and Git are already installed for coding agents.")
                }
                .frame(maxWidth: 760)
            }
            .padding(48)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SidebarRow: View {
    let sandbox: SandboxConfig
    @ObservedObject var runner: VMRunner

    var body: some View {
        HStack(spacing: 10) {
            BoxIcon(state: runner.state, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(sandbox.name).font(.body.weight(.medium)).lineLimit(1)
                HStack(spacing: 4) {
                    Circle().fill(Theme.color(for: runner.state)).frame(width: 6, height: 6)
                    Text(statusText(runner.state))
                    Text("·")
                    Image(systemName: !sandbox.networkEnabled ? "wifi.slash" : (sandbox.useVPN == true ? "lock.shield" : "globe"))
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

func internetHelp(_ choice: CreateSandboxView.InternetChoice) -> String {
    switch choice {
    case .off:
        return "The box is completely cut off from the internet. Web apps will not work."
    case .normal:
        return "Needed for websites and email. The box can reach the internet but still cannot see your Mac's files."
    case .vpn:
        return "Everything the box sends goes through your VPN. Kill switch: if the VPN drops, the box has no internet at all, so your real connection never leaks."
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
    enum InternetChoice: String, CaseIterable { case off = "Off", normal = "Normal", vpn = "Through VPN" }
    @State private var internet: InternetChoice = .normal
    @State private var vpnProfile: VPNProfile?
    @State private var power: Power = .standard
    @State private var clipboard = false
    @State private var sound = true
    @State private var microphone = false
    @State private var startFullScreen = true
    @State private var allowAdmin = false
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

                section("Admin rights") {
                    Toggle("Allow admin rights (sudo) inside the box", isOn: $allowAdmin)
                        .disabled(internet != .normal)
                    Text(internet != .normal
                         ? "Only available with Normal internet. Boxes with no internet or a VPN never get admin rights."
                         : allowAdmin
                         ? "Needed to install more Linux software with sudo. Programs in the box could then change its settings, so a box that ever had admin rights can't fully guarantee the VPN kill switch."
                         : "Off: programs in the box can't change system settings. (Most secure)")
                        .font(.caption).foregroundStyle(allowAdmin ? .orange : .secondary)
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
                        .foregroundStyle(internet == .normal ? Color.orange : Color.secondary)
                    if internet == .vpn {
                        VPNEditor(profile: $vpnProfile)
                    }
                    Text("If you pick optional extra apps, the first start uses the normal internet briefly to download them.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("Sound") {
                    Toggle("Play sound through my Mac's speakers", isOn: $sound)
                    Toggle("Allow the microphone", isOn: $microphone)
                    Text(microphone
                         ? "Apps in the box can hear you. macOS will ask for permission the first time."
                         : "The box can't hear you. (Most private)")
                        .font(.caption).foregroundStyle(microphone ? .orange : .secondary)
                }

                section("4. Copy and paste") {
                    Toggle("Allow copy and paste between my Mac and the box", isOn: $clipboard)
                    Text(clipboard
                         ? "Anything you copy on your Mac can be pasted in the box, and the box can put text on your Mac's clipboard. Only use this for boxes you trust."
                         : "Off: nothing on your Mac's clipboard (like passwords) can reach the box. (Most secure)")
                        .font(.caption).foregroundStyle(clipboard ? .orange : .secondary)
                }

                section("5. Screen") {
                    Toggle("Open full screen when turned on, like a real computer", isOn: $startFullScreen)
                    Text("Exit any time with Ctrl+Cmd+F, or move the pointer to the top of the screen.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                section("6. Speed") {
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
        s.useVPN = internet == .vpn
        s.clipboard = clipboard
        s.sound = sound
        s.microphone = microphone
        s.startFullScreen = startFullScreen
        if internet == .vpn {
            guard let vpn = vpnProfile else { errorText = "Import your VPN file first (step 3)."; return }
            if vpn.needsLogin && vpn.username.isEmpty { errorText = "Enter your VPN username and password (step 3)."; return }
        }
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
            s.allowAdmin = allowAdmin && internet == .normal
            // Save the VPN first, so a failure can't leave a half-made box behind.
            if internet == .vpn, let vpn = vpnProfile { try vpn.save(for: s.id) }
            do {
                try store.create(s)
            } catch {
                // Don't leave a VPN login behind in a box that was never created.
                VPNProfile.remove(for: s.id)
                if !FileManager.default.fileExists(atPath: Paths.config(for: s.id).path) {
                    try? FileManager.default.removeItem(at: Paths.dir(for: s.id))
                }
                throw error
            }
            onCreated(s)
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

// MARK: - Detail

enum DetailTab: String, CaseIterable {
    case screen = "Screen", safety = "Safety", activity = "Activity"
    var icon: String {
        switch self {
        case .screen: return "display"
        case .safety: return "checkmark.shield"
        case .activity: return "list.bullet.rectangle"
        }
    }
}

struct SandboxDetailView: View {
    @EnvironmentObject var store: SandboxStore
    let sandbox: SandboxConfig
    @ObservedObject var runner: VMRunner
    @State private var tab: DetailTab = .screen
    @State private var confirmReset = false
    @State private var confirmDelete = false
    @State private var errorText: String?
    @State private var showingVPN = false
    @State private var vpnDraft: VPNProfile?
    @EnvironmentObject var ui: UIState
    @State private var showFullScreenHint = false
    @State private var exitHover = false

    private var idle: Bool { (runner.state == .stopped || runner.state == .error) && runner.virtualMachine == nil }
    private var firstRun: Bool { sandbox.baseImage != nil && sandbox.setupDone != true }

    var body: some View {
        Group {
            if ui.immersive, let vm = runner.virtualMachine {
                immersiveScreen(vm)
            } else {
                normalLayout
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BoxScreenView.toggleFullScreenNotification)) { note in
            // nil = sent by the app-wide shortcut, meaning "the box on screen now".
            guard note.object == nil || (note.object as AnyObject?) === runner.virtualMachine else { return }
            if ui.immersive { exitFullScreen() } else if runner.state == .running { enterFullScreen() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            if ui.immersive { ui.immersive = false }
        }
        .onChange(of: runner.state) { newState in
            if newState == .running, sandbox.startFullScreen == true, !firstRun, !ui.immersive { enterFullScreen() }
            if newState != .running, ui.immersive { exitFullScreen() }
        }
    }

    // MARK: Full screen

    private func enterFullScreen() {
        guard runner.virtualMachine != nil else { return }
        ui.immersive = true
        Display.setWindowFullScreen(true)
    }

    private func exitFullScreen() {
        ui.immersive = false
        Display.setWindowFullScreen(false)
    }

    /// Only the box's screen, filling the whole display. Move the pointer to the top edge to
    /// reveal the bar with Paste and Exit full screen, or press Ctrl+Cmd+F.
    private func immersiveScreen(_ vm: VZVirtualMachine) -> some View {
        // The box's screen starts below any Mac bar, so nothing at the top of the box is covered.
        ZStack {
            VMDisplay(virtualMachine: vm, sharesClipboard: sandbox.clipboard == true)
            VStack {
                if showFullScreenHint {
                    Text("Leave full screen: Ctrl+Cmd+F or the button at the bottom right · Cmd+C / Cmd+V copy and paste like on a Mac")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 24)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
                Spacer()
                HStack(alignment: .bottom) {
                    if sandbox.netMode == "vpn", runner.vpnStatus != .connected {
                        vpnBanner.frame(maxWidth: 520).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    Spacer()
                    // Always-available way out, no keyboard needed.
                    Button { exitFullScreen() } label: {
                        Label("Exit full screen", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .opacity(exitHover ? 1 : 0.45)
                    .onHover { exitHover = $0 }
                    .help("Exit full screen (Ctrl+Cmd+F)")
                }.padding(16)
            }
        }
        .background(Color.black)
        .navigationTitle(sandbox.name)
        .onAppear {
            showFullScreenHint = true
            Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                withAnimation { showFullScreenHint = false }
            }
        }
    }

    private var normalLayout: some View {
        VStack(spacing: 0) {
            header
            HStack {
                Picker("", selection: $tab) {
                    ForEach(DetailTab.allCases, id: \.self) { t in
                        Label(t.rawValue, systemImage: t.icon).tag(t)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                Spacer()
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()

            Group {
                switch tab {
                case .screen: screenTab
                case .safety: safetyTab
                case .activity: activityTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showingVPN) { vpnSheet }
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
        HStack(alignment: .center, spacing: 12) {
            BoxIcon(state: runner.state, size: 44)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(sandbox.name).font(.title2.weight(.bold)).lineLimit(1)
                    StatusPill(state: runner.state)
                }
                BoxChips(sandbox: sandbox)
            }
            Spacer()
            if idle {
                Button { runner.start(sandbox) } label: {
                    Label(firstRun ? "Set up and start" : "Turn on", systemImage: "power")
                }
                .buttonStyle(PrimaryButtonStyle())
            } else if runner.state == .starting {
                ProgressView().controlSize(.small)
                Text("Starting…").foregroundStyle(.secondary)
            } else {
                Button {
                    NotificationCenter.default.post(name: BoxScreenView.typeClipboardNotification, object: runner.virtualMachine)
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                .help("Types your Mac's clipboard into the box (Option+Cmd+V)")
                .disabled(runner.state != .running)
                Button { enterFullScreen() } label: {
                    Label("Full screen", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderedProminent)
                .help("Use the box full screen, like a real computer (exit with Ctrl+Cmd+F)")
                .disabled(runner.state != .running)
                Button("Turn off") { runner.requestStop() }.disabled(runner.state != .running)
                Button("Force off", role: .destructive) { runner.forceStop() }
                    .disabled(runner.virtualMachine?.canStop != true)
            }
            Menu {
                Menu("Internet") {
                    Button((!sandbox.networkEnabled ? "✓ " : "") + "Off (most secure)") { setInternet(.off) }
                    Button((sandbox.networkEnabled && sandbox.useVPN != true ? "✓ " : "") + "Normal") { setInternet(.normal) }
                    Button((sandbox.networkEnabled && sandbox.useVPN == true ? "✓ " : "") + "Through VPN") {
                        if VPNProfile.load(for: sandbox.id) == nil { openVPNSettings() } else { setInternet(.vpn) }
                    }
                }.disabled(!idle)
                Button((sandbox.sound != false ? "✓ " : "") + "Sound") {
                    var s = sandbox
                    s.sound = sandbox.sound == false
                    try? store.update(s)
                }.disabled(!idle)
                Button((sandbox.microphone == true ? "✓ " : "") + "Allow the microphone") {
                    var s = sandbox
                    s.microphone = !(s.microphone ?? false)
                    try? store.update(s)
                }.disabled(!idle)
                Button((sandbox.clipboard == true ? "✓ " : "") + "Allow copy and paste") {
                    var s = sandbox
                    s.clipboard = !(s.clipboard ?? false)
                    try? store.update(s)
                }.disabled(!idle)
                Button("VPN settings…") { openVPNSettings() }.disabled(!idle)
                Menu("Screen size") {
                    Button((sandbox.displayScale == nil ? "✓ " : "") + "Automatic (sharp on Retina)") { setScale(nil) }
                    Button((sandbox.displayScale == 1 ? "✓ " : "") + "Normal") { setScale(1) }
                    Button((sandbox.displayScale == 2 ? "✓ " : "") + "Large") { setScale(2) }
                }.disabled(!idle)
                Button((sandbox.allowAdmin == true ? "✓ " : "") + "Allow admin rights (sudo, Normal internet only)") {
                    var s = sandbox
                    s.allowAdmin = !(s.allowAdmin ?? false)
                    try? store.update(s)
                }.disabled(!idle || sandbox.useVPN == true)
                Button((sandbox.startFullScreen == true ? "✓ " : "") + "Open full screen when turned on") {
                    var s = sandbox
                    s.startFullScreen = !(s.startFullScreen ?? false)
                    try? store.update(s)
                }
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
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 34)
            .help("Box settings")
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
    }

    // MARK: Tabs

    private var screenTab: some View {
        VStack(spacing: 0) {
            if runner.state == .running && firstRun && runner.setupFailed {
                Notice(kind: .problem, icon: "exclamationmark.triangle.fill",
                       title: "Setup could not finish",
                       message: "The box couldn't download its apps, usually because there's no internet. Check your Mac's connection, then Force off, ⋯ → Erase and start fresh, and set up again.")
                    .padding(.horizontal, 16).padding(.top, 12)
            } else if runner.state == .running && firstRun {
                Notice(kind: .info, icon: "arrow.down.circle", title: "Installing your extra apps") {
                    if let p = runner.setupProgress {
                        ProgressView(value: p) { Text("\(Int(p * 100))%").font(.caption.monospacedDigit()) }
                    } else {
                        ProgressView { Text("Downloading and preparing… the percentage appears soon").font(.caption) }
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
                .padding(.horizontal, 16).padding(.top, 12)
            }
            if runner.state == .running && sandbox.netMode == "vpn" {
                vpnBanner.padding(.horizontal, 16).padding(.top, 12)
            }
            ZStack {
                if let vm = runner.virtualMachine {
                    VMDisplay(virtualMachine: vm, sharesClipboard: sandbox.clipboard == true)
                } else {
                    VStack(spacing: 16) {
                        ZStack {
                            Circle().fill(Theme.accent.opacity(0.10)).frame(width: 120, height: 120)
                            BoxIcon(state: runner.state, size: 64)
                        }
                        Text(runner.state == .starting ? "Starting \(sandbox.name)…" : "\(sandbox.name) is off")
                            .font(.title2.weight(.semibold))
                        Text(firstRun ? "Click Set up and start. Your extra apps install once, then the desktop appears."
                                      : "Turn it on and the desktop appears in about a minute.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                        if idle {
                            Button { runner.start(sandbox) } label: {
                                Label(firstRun ? "Set up and start" : "Turn on", systemImage: "power")
                            }
                            .buttonStyle(PrimaryButtonStyle())
                        } else if runner.state == .starting {
                            ProgressView().controlSize(.regular)
                        }
                        if let e = runner.lastError ?? errorText {
                            Notice(kind: .problem, icon: "exclamationmark.triangle.fill", title: "Something went wrong", message: e)
                                .frame(maxWidth: 480)
                        }
                    }
                    .padding(32)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(runner.virtualMachine == nil ? Color(nsColor: .windowBackgroundColor) : Color.black)
        }
    }

    @ViewBuilder
    private var vpnBanner: some View {
        let name = VPNProfile.load(for: sandbox.id)?.name ?? "VPN"
        switch runner.vpnStatus {
        case .connected:
            Notice(kind: .success, icon: "lock.shield.fill", title: "Connected through \(name)")
        case .problem(let msg):
            Notice(kind: .problem, icon: "exclamationmark.triangle.fill", title: "VPN problem", message: msg)
        default:
            Notice(kind: .info, icon: "lock.shield", title: "Connecting to \(name)…",
                   message: "The box has no internet until the VPN is up.")
        }
    }

    private var vpnSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("VPN settings").font(.title2.bold())
            VPNEditor(profile: $vpnDraft)
            if sandbox.adminEverEnabled == true {
                Text("Admin rights were switched on for this box before. Anything that ran with admin rights could have changed the box, so the kill switch can't be guaranteed here. For full protection, erase this box (⋯ → Erase and start fresh) with admin rights off, or use a new box.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                if VPNProfile.load(for: sandbox.id) != nil {
                    Button("Remove VPN", role: .destructive) {
                        VPNProfile.remove(for: sandbox.id)
                        if sandbox.useVPN == true { setInternet(.normal) }
                        showingVPN = false
                    }
                }
                Spacer()
                Button("Cancel") { showingVPN = false }
                Button("Save and use VPN") {
                    guard let v = vpnDraft else { return }
                    do {
                        try v.save(for: sandbox.id)
                        setInternet(.vpn)
                        showingVPN = false
                    } catch { errorText = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .disabled(vpnDraft == nil || (vpnDraft!.needsLogin && vpnDraft!.username.isEmpty))
            }
        }
        .padding(20).frame(width: 540)
    }

    private func openVPNSettings() {
        vpnDraft = VPNProfile.load(for: sandbox.id)
        showingVPN = true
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
                    : sandbox.useVPN == true ? "Through your VPN (\(VPNProfile.load(for: sandbox.id)?.name ?? "not set up")). Kill switch on: if the VPN drops, nothing gets out, and the box has no administrator rights to change that."
                    : "Normal. It can reach websites, but cannot see your Mac.",
                    good: !sandbox.networkEnabled || sandbox.useVPN == true)
                row("key", "Your passwords and accounts", "Never shared.", good: true)
                row("person.badge.key", "Admin rights inside the box",
                    sandbox.allowAdmin == true
                    ? "On (only in Normal internet mode). Programs in the box can change system settings."
                    : "Off. Programs in the box can't change system settings.",
                    good: sandbox.allowAdmin != true)
                if sandbox.useVPN == true, sandbox.adminEverEnabled == true {
                    Text("Admin rights were switched on for this box before, so a program could have changed it. For a guaranteed VPN kill switch, use ⋯ → Erase and start fresh with admin rights off.")
                        .font(.caption).foregroundStyle(.orange)
                }
                row("speaker.wave.2", "Sound",
                    (sandbox.sound != false ? "Plays through your Mac's speakers." : "Off.")
                    + (sandbox.microphone == true ? " The microphone is on: apps in the box can hear you." : " No microphone."),
                    good: sandbox.microphone != true)
                row("doc.on.clipboard", "Copy and paste",
                    sandbox.clipboard == true ? "Shared both ways with your Mac. Turn off from the ⋯ menu when you don't need it." : "The box can't read your clipboard. Cmd+V still types your clipboard into the box, only when you press it.",
                    good: sandbox.clipboard != true)
                row("cpu", "Power", "\(sandbox.cpus) cores, \(sandbox.memoryGB) GB memory, \(sandbox.diskGB) GB space", good: true)
            }
            if sandbox.hasSharedFolder {
                Section("Where your shared folder appears inside the box") {
                    Text(sandbox.projectReadOnly
                         ? "In the box, open the Shared folder in your home folder. It's read-only, so downloads stay inside the box."
                         : "In the box, open the Shared folder in your home folder. Downloads, Documents, Pictures, Music and Videos are saved there too, so they land in \(URL(fileURLWithPath: sandbox.projectPath).lastPathComponent) on your Mac.")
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

    private func setScale(_ v: Int?) {
        var s = sandbox
        s.displayScale = v
        try? store.update(s)
    }

    private func setInternet(_ choice: CreateSandboxView.InternetChoice) {
        var s = sandbox
        s.networkEnabled = choice != .off
        s.useVPN = choice == .vpn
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
    var sharesClipboard = false

    func makeNSView(context: Context) -> BoxScreenView {
        let v = BoxScreenView()
        v.sharesClipboard = sharesClipboard
        v.virtualMachine = virtualMachine
        v.capturesSystemKeys = true
        if #available(macOS 14.0, *) { v.automaticallyReconfiguresDisplay = true }
        DispatchQueue.main.async { [weak v] in v?.window?.makeFirstResponder(v) }   // typing works without a click
        return v
    }

    func updateNSView(_ v: BoxScreenView, context: Context) {
        v.sharesClipboard = sharesClipboard
        if v.virtualMachine !== virtualMachine { v.virtualMachine = virtualMachine }
    }
}

// MARK: - VPN editor

/// Import a VPN file (.ovpn or .conf) and, if needed, enter the VPN login.
struct VPNEditor: View {
    @Binding var profile: VPNProfile?
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let p = profile {
                Label("\(p.name) (\(p.kindLabel))", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                if p.needsLogin {
                    TextField("VPN username", text: Binding(
                        get: { profile?.username ?? "" }, set: { profile?.username = $0 }))
                        .textFieldStyle(.roundedBorder)
                    SecureField("VPN password", text: Binding(
                        get: { profile?.password ?? "" }, set: { profile?.password = $0 }))
                        .textFieldStyle(.roundedBorder)
                    Text("This is your VPN service's login (often a special \"manual setup\" username, not your email).")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Use a different VPN file…") { importFile() }
            } else {
                Button("Import VPN file (.ovpn or .conf)…") { importFile() }
                    .buttonStyle(.borderedProminent)
                Text("Works with OpenVPN and WireGuard. Most VPN services offer these files under \"manual setup\" or \"router setup\"; company VPNs often use OpenVPN.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let errorText { Text(errorText).font(.caption).foregroundStyle(.red) }
        }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the .ovpn (OpenVPN) or .conf (WireGuard) file from your VPN service."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var p = try VPNProfile.fromFile(url)
            if let old = profile, old.kind == p.kind { p.username = old.username; p.password = old.password }
            profile = p
            errorText = nil
        } catch { errorText = error.localizedDescription }
    }
}
