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
    /// When the internet is on: send ALL traffic through the box's VPN (see VPNProfile),
    /// with a kill switch so nothing leaks if the VPN drops.
    var useVPN: Bool? = nil
    /// Opt-in: share copy and paste between the Mac and this box (off by default).
    var clipboard: Bool? = nil
    /// Text and window size inside the box: nil = automatic (sharp 2x on Retina), 1 = normal, 2 = large.
    var displayScale: Int? = nil
    /// Open the box full screen, like a real computer, when it is turned on.
    var startFullScreen: Bool? = nil
    /// Sound from the box through the Mac's speakers (nil = on).
    var sound: Bool? = nil
    /// The box may use the Mac's microphone. Off by default.
    var microphone: Bool? = nil
    /// Admin rights (sudo) for the desktop user, only in Normal internet mode. Off by default.
    var allowAdmin: Bool? = nil
    /// True once admin rights were ever on for this disk. Anything with admin rights could have
    /// changed the box, so the VPN kill switch is only guaranteed on a box where this never happened.
    var adminEverEnabled: Bool? = nil
    var createdAt = Date()

    var hasSharedFolder: Bool { !projectPath.isEmpty }

    /// What the guest firewall should do: "off" (no network card), "direct", or "vpn".
    /// First-time setup always uses "direct" so apps can be downloaded.
    var netMode: String {
        if setupDone != true { return "direct" }
        if !networkEnabled { return "off" }
        return useVPN == true ? "vpn" : "direct"
    }
}

struct AppChoice: Identifiable {
    let id: String
    let title: String
    let detail: String
    let packages: [String]
}

/// Always built into the Linux disk: XFCE desktop, Firefox, VPN clients, terminal, text editor,
/// Git, Python and Node. These are optional extras, downloaded on the box's first start.
enum AppCatalog {
    static let included = "Desktop, Firefox, VPN support (OpenVPN and WireGuard), terminal, text editor, Git, Python and Node"
    static let all: [AppChoice] = [
        AppChoice(id: "chromium", title: "Chromium browser", detail: "A second web browser", packages: ["chromium"]),
        AppChoice(id: "office", title: "Office (LibreOffice)", detail: "Documents, spreadsheets, slides. Large download.",
                  packages: ["libreoffice-writer", "libreoffice-calc", "libreoffice-impress", "libreoffice-gtk3"]),
        AppChoice(id: "media", title: "Video player (VLC)", detail: "Play videos and music", packages: ["vlc"]),
        AppChoice(id: "mail", title: "Email (Thunderbird)", detail: "Read email inside the box", packages: ["thunderbird"]),
        AppChoice(id: "build", title: "Compilers (build-essential)", detail: "For coding agents that build native code",
                  packages: ["build-essential"]),
    ]
    static let defaultIDs: [String] = []
}

enum AppConfig {
    /// GitHub repository that hosts releases (app + Linux images).
    static let repo = "Zeshan495/MacBox"
    #if arch(arm64)
    static let imageName = "linux-arm64"
    #else
    static let imageName = "linux-amd64"
    #endif
    /// Bump when the disk layout changes so the app fetches the new disk.
    static let imageVersion = 3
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

    static var baseImage: URL { images.appendingPathComponent("linux-base-v\(AppConfig.imageVersion).img") }

    /// Checksum of the installed Linux disk, used to detect disk updates.
    static var baseImageChecksum: URL { images.appendingPathComponent("linux-base.sha256") }

    static func dir(for id: UUID) -> URL {
        sandboxes.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    static func config(for id: UUID) -> URL { dir(for: id).appendingPathComponent("config.json") }
    static func disk(for id: UUID) -> URL { dir(for: id).appendingPathComponent("disk.img") }
    static func efiVars(for id: UUID) -> URL { dir(for: id).appendingPathComponent("efi.vars") }
    static func config(forDisk id: UUID) -> URL { dir(for: id).appendingPathComponent("cfg.iso") }
    static func vpn(for id: UUID) -> URL { dir(for: id).appendingPathComponent("vpn.json") }
    static func seed(for id: UUID) -> URL { dir(for: id).appendingPathComponent("seed.iso") }
    static func audit(for id: UUID) -> URL { dir(for: id).appendingPathComponent("audit.jsonl") }
}
