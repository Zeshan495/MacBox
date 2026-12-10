import Foundation

struct SandboxConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// The ONE host folder shared with the guest. Nothing else is ever shared.
    var projectPath: String
    var projectReadOnly: Bool = false
    var cpus: Int = 2
    var memoryGB: Int = 4
    var diskGB: Int = 32
    /// Off by default. When off, the VM has no network device at all.
    var networkEnabled: Bool = false
    /// Optional installer/live ISO, attached read-only as a USB drive.
    var installerISO: String? = nil
    /// Prepared Linux disk image to clone on first start (see scripts/install.sh). nil = blank disk.
    var baseImage: String? = nil
    /// Apps (see AppCatalog) installed during first-time setup.
    var apps: [String]? = nil
    /// Set once first-time setup has finished.
    var setupDone: Bool? = nil
    /// When the internet is on: send ALL traffic through the Tor network.
    var torMode: Bool? = nil
    var createdAt = Date()

    var hasSharedFolder: Bool { !projectPath.isEmpty }

    /// What the guest firewall should do: "off" (no network card), "direct", or "tor".
    /// First-time setup always uses "direct" so apps can be downloaded.
    var netMode: String {
        if setupDone != true { return "direct" }
        if !networkEnabled { return "off" }
        return torMode == true ? "tor" : "direct"
    }
}

struct AppChoice: Identifiable {
    let id: String
    let title: String
    let detail: String
    let packages: [String]
}

enum AppCatalog {
    static let all: [AppChoice] = [
        AppChoice(id: "firefox", title: "Web browser (Firefox)", detail: "Browse the web safely inside the box", packages: ["firefox-esr"]),
        AppChoice(id: "chromium", title: "Web browser (Chromium)", detail: "A second browser", packages: ["chromium"]),
        AppChoice(id: "office", title: "Office (LibreOffice)", detail: "Documents, spreadsheets, slides (large download)", packages: ["libreoffice"]),
        AppChoice(id: "media", title: "Video player (VLC)", detail: "Play videos and music", packages: ["vlc"]),
        AppChoice(id: "mail", title: "Email (Thunderbird)", detail: "Read email in the box", packages: ["thunderbird"]),
        AppChoice(id: "dev", title: "Developer tools", detail: "Git, Python, Node and build tools for AI coding agents",
                  packages: ["git", "curl", "python3", "python3-pip", "python3-venv", "nodejs", "npm", "build-essential"]),
    ]
    static let defaultIDs = ["firefox"]
}

enum AppConfig {
    /// GitHub repository that hosts releases (app + Linux images).
    static let repo = "Zeshan495/MacBox"
    #if arch(arm64)
    static let imageName = "linux-arm64"
    #else
    static let imageName = "linux-amd64"
    #endif
    static var imageBase: String { "https://github.com/\(repo)/releases/latest/download" }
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

    static var baseImage: URL { images.appendingPathComponent("linux-base.img") }

    static func dir(for id: UUID) -> URL {
        sandboxes.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    static func config(for id: UUID) -> URL { dir(for: id).appendingPathComponent("config.json") }
    static func disk(for id: UUID) -> URL { dir(for: id).appendingPathComponent("disk.img") }
    static func efiVars(for id: UUID) -> URL { dir(for: id).appendingPathComponent("efi.vars") }
    static func config(forDisk id: UUID) -> URL { dir(for: id).appendingPathComponent("cfg.iso") }
    static func seed(for id: UUID) -> URL { dir(for: id).appendingPathComponent("seed.iso") }
    static func audit(for id: UUID) -> URL { dir(for: id).appendingPathComponent("audit.jsonl") }
}
