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
/// only ever gets the devices listed here: disk, optional installer, ONE virtiofs share,
/// graphics/keyboard/pointer, serial console, entropy, and (only if enabled) a NAT network device.
@MainActor
final class VMRunner: NSObject, ObservableObject, VZVirtualMachineDelegate {
    @Published private(set) var state: VMState = .stopped
    @Published private(set) var virtualMachine: VZVirtualMachine?
    @Published private(set) var consoleLog: String = ""
    @Published var lastError: String?
    /// True once the guest reports that first-time setup (desktop + apps) finished.
    @Published var setupComplete = false
    /// True if the guest reported that installing the apps failed (usually no internet).
    @Published private(set) var setupFailed = false
    @Published private(set) var startedAt: Date?
    enum VPNStatus: Equatable { case connecting, connected, problem(String) }
    /// VPN state reported by the box (nil when the box is not using a VPN).
    @Published private(set) var vpnStatus: VPNStatus?
    /// 0...1 while apps are being installed; nil until the guest reports how many packages there are.
    @Published private(set) var setupProgress: Double?
    private var pkgTotal = 0
    private var pkgUnpacked = 0
    private var pkgConfigured = 0
    private var pkgFetched = 0

    private var sandboxID: UUID?
    private var serialOut: Pipe?
    private var serialIn: Pipe?

    // MARK: Lifecycle

    func start(_ s: SandboxConfig) {
        guard state == .stopped || state == .error else { return }
        lastError = nil
        state = .starting
        consoleLog = ""
        setupComplete = false
        setupFailed = false
        startedAt = nil
        vpnStatus = nil
        setupProgress = nil
        pkgTotal = 0; pkgUnpacked = 0; pkgConfigured = 0; pkgFetched = 0
        sandboxID = s.id

        do {
            var shareURL: URL? = nil
            if s.hasSharedFolder {
                shareURL = try FolderPolicy.validate(URL(fileURLWithPath: s.projectPath))
            }
            let config = try buildConfiguration(s, shareURL: shareURL)
            try config.validate()

            let vm = VZVirtualMachine(configuration: config)
            vm.delegate = self
            virtualMachine = vm

            AuditLogger.log(s.id, "vm.start",
                "cpus=\(s.cpus) mem=\(s.memoryGB)GB folder=\(shareURL?.path ?? "none") " +
                "access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(Self.needsNetwork(s) ? "NAT" : "none") mode=\(s.netMode) clipboard=\(s.clipboard == true ? "on" : "off")")

            vm.start { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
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
            fail(error.localizedDescription)
        }
    }

    /// Asks the guest to shut down cleanly (like pressing the power button).
    func requestStop() {
        guard state == .running, let vm = virtualMachine else { return }
        state = .stopping
        log("vm.stop.requested", "graceful")
        do { try vm.requestStop() } catch { fail("Stop request failed: \(error.localizedDescription)") }
    }

    /// Pulls the plug. Always works, may lose unsaved guest data.
    func forceStop() {
        guard let vm = virtualMachine, state == .running || state == .stopping || state == .starting else { return }
        state = .stopping
        log("vm.stop.forced", "kill")
        vm.stop { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.fail("Force stop failed: \(error.localizedDescription)") }
                else { self.didStop() }
            }
        }
    }

    // MARK: Configuration

    /// Network is on if the user allowed it, or during first-time setup (packages must be downloaded).
    static func needsNetwork(_ s: SandboxConfig) -> Bool {
        s.networkEnabled || (s.baseImage != nil && s.setupDone != true)
    }

    private func buildConfiguration(_ s: SandboxConfig, shareURL: URL?) throws -> VZVirtualMachineConfiguration {
        let fm = FileManager.default
        try fm.createDirectory(at: Paths.dir(for: s.id), withIntermediateDirectories: true)

        let config = VZVirtualMachineConfiguration()

        // Resources, clamped to what the host allows.
        config.cpuCount = min(max(s.cpus, VZVirtualMachineConfiguration.minimumAllowedCPUCount),
                              VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        let wanted = UInt64(s.memoryGB) * 1024 * 1024 * 1024
        config.memorySize = min(max(wanted, VZVirtualMachineConfiguration.minimumAllowedMemorySize),
                                VZVirtualMachineConfiguration.maximumAllowedMemorySize)

        // Generic platform + UEFI: works for stock arm64 Linux on Apple Silicon and x86_64 Linux on Intel.
        config.platform = VZGenericPlatformConfiguration()
        let efi = VZEFIBootLoader()
        let varsURL = Paths.efiVars(for: s.id)
        if fm.fileExists(atPath: varsURL.path) {
            efi.variableStore = VZEFIVariableStore(url: varsURL)
        } else {
            efi.variableStore = try VZEFIVariableStore(creatingVariableStoreAt: varsURL)
        }
        config.bootLoader = efi

        // Disk (sparse raw image, private to this sandbox).
        let diskURL = Paths.disk(for: s.id)
        let diskBytes = UInt64(s.diskGB) * 1024 * 1024 * 1024
        if !fm.fileExists(atPath: diskURL.path) {
            do {
                if let base = s.baseImage {
                    guard fm.fileExists(atPath: base) else {
                        throw FolderPolicy.Violation(message: "Prepared Linux image not found. Re-run the install command to download it.")
                    }
                    // On APFS this is an instant copy-on-write clone.
                    try fm.copyItem(at: URL(fileURLWithPath: base), to: diskURL)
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
        if s.baseImage != nil && s.setupDone != true {
            let seed = Paths.seed(for: s.id)
            if !fm.fileExists(atPath: seed.path) { try CloudInit.makeSeed(for: s) }
            storage.append(VZUSBMassStorageDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: seed, readOnly: true)))
        }
        if s.baseImage != nil {
            // Tiny read-only disk that tells the guest firewall which network mode to enforce.
            try CloudInit.makeConfigDisk(for: s)
            storage.append(VZUSBMassStorageDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: Paths.config(forDisk: s.id), readOnly: true)))
        }
        if let iso = s.installerISO {
            let isoURL = URL(fileURLWithPath: iso)
            guard fm.fileExists(atPath: iso) else {
                throw FolderPolicy.Violation(message: "Installer ISO not found: \(iso)")
            }
            let att = try VZDiskImageStorageDeviceAttachment(url: isoURL, readOnly: true)
            storage.append(VZUSBMassStorageDeviceConfiguration(attachment: att))
        }
        config.storageDevices = storage

        // At most ONE shared folder (none at all if the user did not pick one).
        if let shareURL {
            let share = VZVirtioFileSystemDeviceConfiguration(tag: "workspace")
            share.share = VZSingleDirectoryShare(
                directory: VZSharedDirectory(url: shareURL, readOnly: s.projectReadOnly))
            config.directorySharingDevices = [share]
        }

        // Network: no device at all unless explicitly enabled.
        if Self.needsNetwork(s) {
            let net = VZVirtioNetworkDeviceConfiguration()
            net.attachment = VZNATNetworkDeviceAttachment()
            config.networkDevices = [net]
        } else {
            config.networkDevices = []
        }

        // Display + input so any Linux installer / desktop works.
        let gpu = VZVirtioGraphicsDeviceConfiguration()
        let size = Display.scanoutSize(s)
        gpu.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: size.width, heightInPixels: size.height)]
        config.graphicsDevices = [gpu]
        config.keyboards = [VZUSBKeyboardConfiguration()]
        config.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]

        // Serial console, captured for the Log tab.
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
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.appendConsole(text) }
        }

        config.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]

        // Copy and paste: only if the user switched it on for this box.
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
        // Deliberately NOT added: clipboard/SPICE agent, audio, USB passthrough, bridged networking,
        // vsock listeners, or any additional directory shares.
        return config
    }

    // MARK: Delegate

    nonisolated func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        Task { @MainActor in self.didStop() }
    }

    nonisolated func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
        Task { @MainActor in self.fail("VM stopped with error: \(error.localizedDescription)") }
    }

    // MARK: Helpers

    private func didStop() {
        log("vm.stopped", "")
        cleanup()
        state = .stopped
    }

    private func fail(_ message: String) {
        lastError = message
        log("vm.error", message)
        cleanup()
        state = .error
    }

    private func cleanup() {
        serialOut?.fileHandleForReading.readabilityHandler = nil
        serialOut = nil
        serialIn = nil
        virtualMachine = nil
    }

    private func appendConsole(_ text: String) {
        consoleLog.append(text)
        trackSetup(text)
        trackVPN(text)
        if !setupComplete, consoleLog.contains("MACBOX_SETUP_COMPLETE") { setupComplete = true }
        if !setupFailed, text.contains("MACBOX_SETUP_FAILED") { setupFailed = true }
        if consoleLog.count > 200_000 { consoleLog = String(consoleLog.suffix(150_000)) }
    }

    /// Estimates install progress from apt's own output: "N newly installed", then one
    /// "Unpacking" and one "Setting up" line per package.
    private func trackSetup(_ text: String) {
        guard !setupComplete else { return }
        if pkgTotal == 0, let r = text.range(of: #"\d+ newly installed"#, options: .regularExpression) {
            let digits = text[r].prefix { $0.isNumber }
            pkgTotal = Int(digits) ?? 0
        }
        pkgUnpacked += text.components(separatedBy: "Unpacking ").count - 1
        pkgConfigured += text.components(separatedBy: "Setting up ").count - 1
        // apt downloads everything first ("Get:N ..."), then unpacks and configures.
        if pkgTotal > 0, let re = try? NSRegularExpression(pattern: #"Get:(\d+) "#) {
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if let n = Int(ns.substring(with: m.range(at: 1))) { pkgFetched = max(pkgFetched, n) }
            }
        }
        if pkgTotal > 0 {
            let download = min(1.0, Double(pkgFetched) / Double(pkgTotal))
            let install = min(1.0, Double(pkgUnpacked + pkgConfigured) / Double(2 * pkgTotal))
            setupProgress = min(0.98, 0.4 * download + 0.6 * install)
        }
    }

    /// Reads what the box reports about its VPN (OpenVPN's own messages, or MacBox markers).
    private func trackVPN(_ text: String) {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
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
    }

    private func log(_ kind: String, _ detail: String) {
        if let id = sandboxID { AuditLogger.log(id, kind, detail) }
    }
}
