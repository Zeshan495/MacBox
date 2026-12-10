import Foundation

@MainActor
final class SandboxStore: ObservableObject {
    @Published private(set) var sandboxes: [SandboxConfig] = []
    private var runners: [UUID: VMRunner] = [:]

    init() { load() }

    func runner(for id: UUID) -> VMRunner {
        if let r = runners[id] { return r }
        let r = VMRunner()
        // Handled here, not in a view, so it works even when the box isn't on screen.
        r.onSetupComplete = { [weak self] id in self?.finishSetup(id) }
        r.latestConfig = { [weak self] id in self?.sandboxes.first { $0.id == id } }
        runners[id] = r
        return r
    }

    /// Off, or stopped after a problem: settings can be changed.
    func isIdle(_ id: UUID) -> Bool {
        let r = runner(for: id)
        return (r.state == .stopped || r.state == .error) && r.virtualMachine == nil
    }

    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.sandboxes, withIntermediateDirectories: true)
        let dirs = (try? fm.contentsOfDirectory(at: Paths.sandboxes, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        sandboxes = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")) else { return nil }
            return try? decoder.decode(SandboxConfig.self, from: data)
        }.sorted { $0.createdAt < $1.createdAt }
    }

    func create(_ input: SandboxConfig) throws {
        var s = input
        if s.allowAdmin == true, s.networkEnabled, s.useVPN != true { s.adminEverEnabled = true }
        if input.hasSharedFolder {
            s.projectPath = try FolderPolicy.validate(URL(fileURLWithPath: input.projectPath)).path
        }
        try save(s)
        AuditLogger.log(s.id, "sandbox.created",
            "folder=\(s.hasSharedFolder ? s.projectPath : "none") access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(s.networkEnabled)")
        sandboxes.append(s)
    }

    func update(_ input: SandboxConfig) throws {
        var s = input
        if !isIdle(s.id) {
            // While a box runs, only the "open full screen" preference may change.
            guard var current = sandboxes.first(where: { $0.id == s.id }) else { return }
            current.startFullScreen = s.startFullScreen
            guard current == s else { throw FolderPolicy.Violation(message: "Turn the box off first.") }
        }
        if s.allowAdmin == true, s.networkEnabled, s.useVPN != true { s.adminEverEnabled = true }
        // The folder is re-validated every time the VM starts, so no check is needed here.
        try save(s)
        AuditLogger.log(s.id, "sandbox.updated",
            "folder=\(s.projectPath) access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(s.networkEnabled)")
        if let i = sandboxes.firstIndex(where: { $0.id == s.id }) { sandboxes[i] = s }
    }

    /// Wipes the guest disk and UEFI state. The project folder on the Mac is NOT touched.
    func reset(_ s: SandboxConfig) {
        guard isIdle(s.id) else { return }
        try? FileManager.default.removeItem(at: Paths.disk(for: s.id))
        try? FileManager.default.removeItem(at: Paths.efiVars(for: s.id))
        try? FileManager.default.removeItem(at: Paths.seed(for: s.id))
        if let i = sandboxes.firstIndex(where: { $0.id == s.id }) {
            sandboxes[i].setupDone = (sandboxes[i].apps ?? []).isEmpty ? true : nil   // extras install again on the fresh disk
            sandboxes[i].adminEverEnabled = sandboxes[i].allowAdmin == true ? true : nil  // fresh disk: clean history
            try? save(sandboxes[i])
        }
        AuditLogger.log(s.id, "sandbox.reset", "guest disk and EFI vars deleted")
    }

    func delete(_ s: SandboxConfig) {
        guard isIdle(s.id) else { return }
        try? FileManager.default.removeItem(at: Paths.dir(for: s.id))
        runners[s.id] = nil
        sandboxes.removeAll { $0.id == s.id }
    }

    /// Called when the guest reports that first-time setup finished.
    func finishSetup(_ id: UUID) {
        guard let i = sandboxes.firstIndex(where: { $0.id == id }), sandboxes[i].setupDone != true else { return }
        sandboxes[i].setupDone = true
        try? save(sandboxes[i])
        AuditLogger.log(id, "setup.complete", "apps installed; internet follows the sandbox setting from now on")
    }

    private func save(_ s: SandboxConfig) throws {
        try FileManager.default.createDirectory(at: Paths.dir(for: s.id), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(s).write(to: Paths.config(for: s.id), options: .atomic)
    }
}
