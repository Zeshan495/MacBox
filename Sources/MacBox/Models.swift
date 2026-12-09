import Foundation

struct SandboxConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// The ONE host folder shared with the guest. Nothing else is ever shared.
    var projectPath: String
    var projectReadOnly: Bool = false
    var cpus: Int = 2
    var memoryGB: Int = 4
    var diskGB: Int = 20
    /// Off by default. When off, the VM has no network device at all.
    var networkEnabled: Bool = false
    /// Optional installer/live ISO, attached read-only as a USB drive.
    var installerISO: String? = nil
    var createdAt = Date()
}

struct AuditEvent: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    var kind: String
    var detail: String
}

enum Paths {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("MacBox", isDirectory: true)
    }
    static var sandboxes: URL { root.appendingPathComponent("sandboxes", isDirectory: true) }
    static var images: URL { root.appendingPathComponent("images", isDirectory: true) }

    static func dir(for id: UUID) -> URL {
        sandboxes.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    static func config(for id: UUID) -> URL { dir(for: id).appendingPathComponent("config.json") }
    static func disk(for id: UUID) -> URL { dir(for: id).appendingPathComponent("disk.img") }
    static func efiVars(for id: UUID) -> URL { dir(for: id).appendingPathComponent("efi.vars") }
    static func audit(for id: UUID) -> URL { dir(for: id).appendingPathComponent("audit.jsonl") }
}
