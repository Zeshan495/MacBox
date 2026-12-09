import Foundation

@MainActor
final class SandboxStore: ObservableObject {
    @Published private(set) var sandboxes: [SandboxConfig] = []
    private var runners: [UUID: VMRunner] = [:]

    init() { load() }

    func runner(for id: UUID) -> VMRunner {
        if let r = runners[id] { return r }
        let r = VMRunner()
        runners[id] = r
        return r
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
        s.projectPath = try FolderPolicy.validate(URL(fileURLWithPath: input.projectPath)).path
        try save(s)
        AuditLogger.log(s.id, "sandbox.created",
            "folder=\(s.projectPath) access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(s.networkEnabled)")
        sandboxes.append(s)
    }

    func update(_ s: SandboxConfig) throws {
        guard runner(for: s.id).state == .stopped else { return }
        // The folder is re-validated every time the VM starts, so no check is needed here.
        try save(s)
        AuditLogger.log(s.id, "sandbox.updated",
            "folder=\(s.projectPath) access=\(s.projectReadOnly ? "read-only" : "read-write") network=\(s.networkEnabled)")
        if let i = sandboxes.firstIndex(where: { $0.id == s.id }) { sandboxes[i] = s }
    }

    /// Wipes the guest disk and UEFI state. The project folder on the Mac is NOT touched.
    func reset(_ s: SandboxConfig) {
        guard runner(for: s.id).state == .stopped else { return }
        try? FileManager.default.removeItem(at: Paths.disk(for: s.id))
        try? FileManager.default.removeItem(at: Paths.efiVars(for: s.id))
        AuditLogger.log(s.id, "sandbox.reset", "guest disk and EFI vars deleted")
    }

    func delete(_ s: SandboxConfig) {
        guard runner(for: s.id).state == .stopped else { return }
        try? FileManager.default.removeItem(at: Paths.dir(for: s.id))
        runners[s.id] = nil
        sandboxes.removeAll { $0.id == s.id }
    }

    private func save(_ s: SandboxConfig) throws {
        try FileManager.default.createDirectory(at: Paths.dir(for: s.id), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(s).write(to: Paths.config(for: s.id), options: .atomic)
    }
}
