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

    private var sandboxID: UUID?
    private var serialOut: Pipe?
    private var serialIn: Pipe?

    // MARK: Lifecycle

    func start(_ s: SandboxConfig) {
        guard state == .stopped || state == .error else { return }
        lastError = nil
        state = .starting
        consoleLog = ""
        sandboxID = s.id

        do {
            let shareURL = try FolderPolicy.validate(URL(fileURLWithPath: s.projectPath))
            let config = try buildConfiguration(s, shareURL: shareURL)
            try config.validate()

            let vm = VZVirtualMachine(configuration: config)
            vm.delegate = self
            virtualMachine = vm

            AuditLogger.log(s.id, "vm.start",
                "cpus=\(s.cpus) mem=\(s.memoryGB)GB folder=\(shareURL.path) " +
                "access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(s.networkEnabled ? "NAT" : "none")")

            vm.start { [weak self] result in
                Task { @MainActor in
                    guard let self else { return }
                    switch result {
                    case .success:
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

    private func buildConfiguration(_ s: SandboxConfig, shareURL: URL) throws -> VZVirtualMachineConfiguration {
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
        if !fm.fileExists(atPath: diskURL.path) {
            fm.createFile(atPath: diskURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: diskURL)
            try handle.truncate(atOffset: UInt64(s.diskGB) * 1024 * 1024 * 1024)
            try handle.close()
        }
        var storage: [VZStorageDeviceConfiguration] = [
            VZVirtioBlockDeviceConfiguration(
                attachment: try VZDiskImageStorageDeviceAttachment(url: diskURL, readOnly: false))
        ]
        if let iso = s.installerISO {
            let isoURL = URL(fileURLWithPath: iso)
            guard fm.fileExists(atPath: iso) else {
                throw FolderPolicy.Violation(message: "Installer ISO not found: \(iso)")
            }
            let att = try VZDiskImageStorageDeviceAttachment(url: isoURL, readOnly: true)
            storage.append(VZUSBMassStorageDeviceConfiguration(attachment: att))
        }
        config.storageDevices = storage

        // The ONE shared folder. Mount in guest: mount -t virtiofs workspace /mnt/workspace
        let share = VZVirtioFileSystemDeviceConfiguration(tag: "workspace")
        share.share = VZSingleDirectoryShare(
            directory: VZSharedDirectory(url: shareURL, readOnly: s.projectReadOnly))
        config.directorySharingDevices = [share]

        // Network: no device at all unless explicitly enabled.
        if s.networkEnabled {
            let net = VZVirtioNetworkDeviceConfiguration()
            net.attachment = VZNATNetworkDeviceAttachment()
            config.networkDevices = [net]
        } else {
            config.networkDevices = []
        }

        // Display + input so any Linux installer / desktop works.
        let gpu = VZVirtioGraphicsDeviceConfiguration()
        gpu.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: 1280, heightInPixels: 800)]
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
        if consoleLog.count > 200_000 { consoleLog = String(consoleLog.suffix(150_000)) }
    }

    private func log(_ kind: String, _ detail: String) {
        if let id = sandboxID { AuditLogger.log(id, kind, detail) }
    }
}
