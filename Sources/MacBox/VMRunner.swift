import Foundation
import Virtualization

enum VMState: String {
    case stopped = "Stopped"
    case starting = "Starting"
    case running = "Running"
    case stopping = "Stopping"
    case error = "Error"
}

/// Owns one VZVirtualMachine. The configuration is built from scratch on every start, so the guest
/// only ever gets the devices listed here: disk, setup/config disks (read-only), at most ONE
/// virtiofs share, graphics/keyboard/pointer, serial console, entropy, a NAT network device only
/// if internet is allowed, and a clipboard channel only if the user switched it on.
@MainActor
final class VMRunner: NSObject, ObservableObject, VZVirtualMachineDelegate {
    @Published private(set) var state: VMState = .stopped
    @Published private(set) var virtualMachine: VZVirtualMachine?
    @Published private(set) var consoleLog: String = ""
    @Published var lastError: String?
    /// True once the guest reports that first-time setup (extra apps) finished.
    @Published private(set) var setupComplete = false
    /// True if the guest reported that installing the apps failed (usually no internet).
    @Published private(set) var setupFailed = false
    @Published private(set) var startedAt: Date?
    enum VPNStatus: Equatable { case connecting, connected, problem(String) }
    /// VPN state reported by the box (nil when the box is not using a VPN).
    @Published private(set) var vpnStatus: VPNStatus?
    /// 0...1 while apps are being installed; nil until the guest reports how many packages there are.
    @Published private(set) var setupProgress: Double?

    /// Set by the store: called once when first-time setup finishes (even if no window shows this box).
    var onSetupComplete: ((UUID) -> Void)?
    /// Set by the store: returns the latest settings for a box (used to restart after setup).
    var latestConfig: ((UUID) -> SandboxConfig?)?

    private var pkgTotal = 0
    private var pkgUnpacked = 0
    private var pkgConfigured = 0
    private var pkgFetched = 0
    private var lineBuffer = ""
    private var restartAfterStop = false
    private var sandboxID: UUID?
    private var serialOut: Pipe?
    private var serialIn: Pipe?

    // MARK: Lifecycle

    func start(_ s: SandboxConfig) {
        // Never start a second VM on the same disk.
        guard state == .stopped || state == .error, virtualMachine == nil else { return }
        restartAfterStop = false
        lastError = nil
        state = .starting
        consoleLog = ""
        lineBuffer = ""
        setupComplete = false
        setupFailed = false
        startedAt = nil
        vpnStatus = nil
        setupProgress = nil
        pkgTotal = 0; pkgUnpacked = 0; pkgConfigured = 0; pkgFetched = 0
        sandboxID = s.id

        // Read screen info on the main thread, then do the slow parts (VPN server lookups,
        // building the small disks with hdiutil) in the background so the app never freezes.
        let scale = Display.guestScale(s)
        let size = Display.scanoutSize(s)
        let needsSeed = s.baseImage != nil && s.setupDone != true
        Task { @MainActor in
            do {
                var shareURL: URL? = nil
                if s.hasSharedFolder {
                    shareURL = try FolderPolicy.validate(URL(fileURLWithPath: s.projectPath))
                }
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: Paths.dir(for: s.id), withIntermediateDirectories: true)
                    if s.baseImage != nil { try CloudInit.makeConfigDisk(for: s, scale: scale) }
                    if needsSeed, !FileManager.default.fileExists(atPath: Paths.seed(for: s.id).path) {
                        try CloudInit.makeSeed(for: s)
                    }
                }.value
                guard self.state == .starting else { return }

                let config = try self.buildConfiguration(s, shareURL: shareURL, size: size, needsSeed: needsSeed)
                try config.validate()
                let vm = VZVirtualMachine(configuration: config)
                vm.delegate = self
                self.virtualMachine = vm

                AuditLogger.log(s.id, "vm.start",
                    "cpus=\(s.cpus) mem=\(s.memoryGB)GB folder=\(shareURL?.path ?? "none") " +
                    "access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(Self.needsNetwork(s) ? "NAT" : "none") " +
                    "mode=\(s.netMode) clipboard=\(s.clipboard == true ? "on" : "off")")

                vm.start { [weak self, weak vm] result in
                    Task { @MainActor in
                        guard let self, let vm, self.virtualMachine === vm else { return }   // ignore stale callbacks
                        switch result {
                        case .success:
                            self.startedAt = Date()
                            self.state = .running
                        case .failure(let error):
                            self.fail("Failed to start: \(error.localizedDescription)")
                        }
                    }
                }
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    /// Asks the guest to shut down cleanly (like pressing the power button).
    func requestStop() {
        guard state == .running, let vm = virtualMachine, vm.canRequestStop else { return }
        state = .stopping
        log("vm.stop.requested", "graceful")
        do { try vm.requestStop() } catch {
            state = .running   // still running; the user can force it off
            lastError = "Turn off request failed: \(error.localizedDescription)"
        }
    }

    /// Pulls the plug. May lose unsaved work inside the box.
    func forceStop() {
        guard let vm = virtualMachine, vm.canStop else { return }
        state = .stopping
        log("vm.stop.forced", "kill")
        vm.stop { [weak self, weak vm] error in
            Task { @MainActor in
                guard let self, let vm, self.virtualMachine === vm else { return }
                if let error {
                    self.lastError = "Force off failed: \(error.localizedDescription)"
                    if vm.state == .running { self.state = .running }
                    else if vm.state == .stopped || vm.state == .error { self.didStop() }
                } else {
                    self.didStop()
                }
            }
        }
    }

    // MARK: Configuration

    /// Network is on if the user allowed it, or during first-time setup (extra apps are downloaded).
    static func needsNetwork(_ s: SandboxConfig) -> Bool {
        s.networkEnabled || (s.baseImage != nil && s.setupDone != true)
    }

    private func buildConfiguration(_ s: SandboxConfig, shareURL: URL?, size: (width: Int, height: Int),
                                    needsSeed: Bool) throws -> VZVirtualMachineConfiguration {
        let fm = FileManager.default
        let config = VZVirtualMachineConfiguration()

        // Resources, clamped to what the host allows.
        config.cpuCount = min(max(s.cpus, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
                              VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        let wanted = UInt64(s.memoryGB) * 1024 * 1024 * 1024
        config.memorySize = min(max(wanted, VZVirtualMachineConfiguration.minimumAllowedMemorySize),
                                VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        // Generic platform + UEFI: stock arm64 Linux on Apple Silicon, x86_64 Linux on Intel.
        config.platform = VZGenericPlatformConfiguration()
        let efi = VZEFIBootLoader()
        let varsURL = Paths.efiVars(for: s.id)
        if fm.fileExists(atPath: varsURL.path) {
            efi.variableStore = VZEFIVariableStore(url: varsURL)
        } else {
            efi.variableStore = try VZEFIVariableStore(creatingVariableStoreAt: varsURL)
        }
        config.bootLoader = efi

        // Disk (sparse raw image, private to this box).
        let diskURL = Paths.disk(for: s.id)
        let diskBytes = UInt64(s.diskGB) * 1024 * 1024 * 1024
        if !fm.fileExists(atPath: diskURL.path) {
            do {
                if let base = s.baseImage {
                    // A box made with an older version may point at a disk that has since been replaced.
                    let source = fm.fileExists(atPath: base) ? base : Paths.baseImage.path
                    guard fm.fileExists(atPath: source) else {
                        throw FolderPolicy.Violation(message: "The Linux disk is missing. Click \"Download new Linux disk\" in the sidebar.")
                    }
                    try fm.copyItem(at: URL(fileURLWithPath: source), to: diskURL)   // instant clone on APFS
                } else {
                    fm.createFile(atPath: diskURL.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: diskURL)
                let current = try handle.seekToEnd()
                if diskBytes > current { try handle.truncate(atOffset: diskBytes) }
                try handle.close()
            } catch {
                try? fm.removeItem(at: diskURL)
                throw error
            }
        }
        var storage: [VZStorageDeviceConfiguration] = [
            VZVirtioBlockDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false))
        ]
        if needsSeed {
            storage.append(VZUSBMassStorageDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: Paths.seed(for: s.id), readOnly: true)))
        }
        if s.baseImage != nil {
            // Tiny read-only disk with the network policy and mode for this start.
            storage.append(VZUSBMassStorageDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: Paths.config(forDisk: s.id), readOnly: true)))
        }
        if let iso = s.installerISO {
            guard fm.fileExists(atPath: iso) else {
                throw FolderPolicy.Violation(message: "Installer ISO not found: \(iso)")
            }
            storage.append(VZUSBMassStorageDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: iso), readOnly: true)))
        }
        config.storageDevices = storage

        // At most ONE shared folder (none at all if the user did not pick one).
        if let shareURL {
            let share = VZVirtioFileSystemDeviceConfiguration(tag: "workspace")
            share.share = VZSingleDirectoryShare(
                directory: VZSharedDirectory(url: shareURL, readOnly: s.projectReadOnly))
            config.directorySharingDevices = [share]
        }

        // Network: no device at all unless internet is allowed.
        if Self.needsNetwork(s) {
            let net = VZVirtioNetworkDeviceConfiguration()
            net.attachment = VZNATNetworkDeviceAttachment()
            config.networkDevices = [net]
        } else {
            config.networkDevices = []
        }

        // Display + input.
        let gpu = VZVirtioGraphicsDeviceConfiguration()
        gpu.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: size.width, heightInPixels: size.height)]
        config.graphicsDevices = [gpu]
        config.keyboards = [VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]

        // Serial console: status messages from the box (progress, VPN state).
        let input = Pipe(), output = Pipe()
        serialIn = input
        serialOut = output
        let serial = VZVirtioConsoleDeviceSerialPortConfiguration()
        serial.attachment = VZFileHandleSerialPortAttachment(
            fileHandleForReading: input.fileHandleForReading,
            fileHandleForWriting: output.fileHandleForWriting)
        config.serialPorts = [serial]
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)   // never drops a chunk
            Task { @MainActor in self?.appendConsole(text) }
        }

        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        // Sound: speakers on unless switched off; microphone only if switched on.
        if s.sound != false || s.microphone == true {
            let audio = VZVirtioSoundDeviceConfiguration()
            var streams: [VZVirtioSoundDeviceStreamConfiguration] = []
            if s.sound != false {
                let out = VZVirtioSoundDeviceOutputStreamConfiguration()
                out.sink = VZHostAudioOutputStreamSink()
                streams.append(out)
            }
            if s.microphone == true {
                let input = VZVirtioSoundDeviceInputStreamConfiguration()
                input.source = VZHostAudioInputStreamSource()
                streams.append(input)
            }
            audio.streams = streams
            config.audioDevices = [audio]
        }

        // Two-way copy and paste: only if the user switched it on for this box.
        if s.clipboard == true {
            let console = VZVirtioConsoleDeviceConfiguration()
            let port = VZVirtioConsolePortConfiguration()
            port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
            let spice = VZSpiceAgentPortAttachment()
            spice.sharesClipboard = true
            port.attachment = spice
            console.ports[0] = port
            config.consoleDevices = [console]
        }
        // Deliberately NOT added: USB passthrough, bridged networking, vsock listeners,
        // or any additional directory shares.
        return config
    }

    // MARK: Delegate

    nonisolated func guestDidStop(_ vm: VZVirtualMachine) {
        Task { @MainActor in
            guard self.virtualMachine === vm else { return }
            self.didStop()
        }
    }

    nonisolated func virtualMachine(_ vm: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor in
            guard self.virtualMachine === vm else { return }
            self.fail("The box stopped with an error: \(error.localizedDescription)")
        }
    }

    // MARK: Helpers

    private func didStop() {
        log("vm.stopped", "")
        cleanup()
        state = .stopped
        if restartAfterStop, let id = sandboxID {
            restartAfterStop = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let s = self.latestConfig?(id) { self.start(s) }
            }
        }
    }

    private func fail(_ message: String) {
        restartAfterStop = false
        lastError = message
        log("vm.error", message)
        // Only forget the VM if it is really gone; never orphan a running one.
        if let vm = virtualMachine, vm.state != .stopped, vm.state != .error {
            state = .error
            return
        }
        cleanup()
        state = .error
    }

    private func cleanup() {
        serialOut?.fileHandleForReading.readabilityHandler = nil
        serialOut = nil
        serialIn = nil
        virtualMachine = nil
        // The config disk can hold VPN keys; don't leave it lying around.
        if let id = sandboxID { try? FileManager.default.removeItem(at: Paths.config(forDisk: id)) }
    }

    // MARK: Messages from the box

    private func appendConsole(_ text: String) {
        consoleLog.append(text)
        if consoleLog.utf8.count > 200_000 { consoleLog = String(consoleLog.suffix(100_000)) }
        // Process complete lines only, so markers split across chunks are never missed.
        lineBuffer.append(text)
        var lines = lineBuffer.components(separatedBy: "\n")
        lineBuffer = lines.removeLast()
        if lineBuffer.utf8.count > 8_192 { lineBuffer = "" }
        for line in lines { handleLine(line) }
    }

    private func handleLine(_ line: String) {
        if !setupComplete, line.contains("MACBOX_SETUP_COMPLETE") {
            setupComplete = true
            restartAfterStop = true          // the box powers off after setup; turn it back on
            if let id = sandboxID { onSetupComplete?(id) }
        }
        if !setupFailed, line.contains("MACBOX_SETUP_FAILED") { setupFailed = true }
        trackSetup(line)
        trackVPN(line)
    }

    /// Estimates install progress from apt's output: "N newly installed", "Get:N", then one
    /// "Unpacking" and one "Setting up" line per package.
    private func trackSetup(_ line: String) {
        guard !setupComplete else { return }
        if pkgTotal == 0, let r = line.range(of: #"\d+ newly installed"#, options: .regularExpression) {
            pkgTotal = Int(line[r].prefix { $0.isNumber }) ?? 0
        }
        if line.contains("Unpacking ") { pkgUnpacked += 1 }
        if line.contains("Setting up ") { pkgConfigured += 1 }
        if pkgTotal > 0, let r = line.range(of: #"Get:\d+ "#, options: .regularExpression),
           let n = Int(line[r].dropFirst(4).prefix { $0.isNumber }) {
            pkgFetched = max(pkgFetched, n)
        }
        if pkgTotal > 0 {
            let download = min(1.0, Double(pkgFetched) / Double(pkgTotal))
            let install = min(1.0, Double(pkgUnpacked + pkgConfigured) / Double(2 * pkgTotal))
            setupProgress = min(0.98, 0.4 * download + 0.6 * install)
        }
    }

    /// Reads what the box reports about its VPN (OpenVPN's own messages, or MacBox markers).
    private func trackVPN(_ line: String) {
        if line.contains("MACBOX_VPN connecting") {
            if vpnStatus == nil { vpnStatus = .connecting }
        } else if line.contains("MACBOX_VPN connected") || line.contains("Initialization Sequence Completed") {
            vpnStatus = .connected
        } else if line.contains("MACBOX_VPN waiting"), vpnStatus == .connected {
            vpnStatus = .problem("The VPN server stopped answering. Your box has no internet until it reconnects (kill switch).")
        } else if line.contains("AUTH_FAILED") {
            vpnStatus = .problem("The VPN rejected the username or password. Check them in ⋯ → VPN settings…")
        } else if line.contains("MACBOX_VPN error=old-disk") {
            vpnStatus = .problem("This box was made from an older Linux disk without VPN support. Download the new Linux disk (sidebar) and create a new box.")
        } else if line.contains("MACBOX_VPN error=") {
            vpnStatus = .problem("The VPN could not start. Check the VPN file in ⋯ → VPN settings…")
        } else if vpnStatus != .connected,
                  line.contains("TLS Error") || line.contains("Connection timed out") || line.contains("Connection refused") {
            vpnStatus = .problem("Can't reach the VPN server. It may be down, or your network may block VPNs. Try another server file.")
        }
    }

    private func log(_ kind: String, _ detail: String) {
        if let id = sandboxID { AuditLogger.log(id, kind, detail) }
    }
}
