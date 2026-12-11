import Foundation

/// The Linux disk comes from GitHub already finished (desktop, Firefox, VPN clients, firewall, user "agent";
/// see image/ and scripts/bake-image.sh). The app only builds two tiny read-only disks:
///  - "cidata": used once, and only if the user picked extra apps to install on first start.
///  - "MACBOXCFG": attached on every start; tells the guest firewall which internet mode to enforce.
enum CloudInit {
    /// Extra packages the user picked (empty = nothing to install, box is ready immediately).
    static func extraPackages(for s: SandboxConfig) -> [String] {
        let chosen = Set(s.apps ?? [])
        var seen = Set<String>()
        return AppCatalog.all.filter { chosen.contains($0.id) }
            .flatMap(\.packages)
            .filter { seen.insert($0).inserted }
    }

    static func userData(for s: SandboxConfig) -> String {
        let pkgs = extraPackages(for: s)
        var lines: [String] = [
            "#cloud-config",
            // Mirror the install log to the host so MacBox can show a progress bar.
            "bootcmd:",
            "  - [ sh, -c, \"modprobe virtio_console || true\" ]",
            "  - [ sh, -c, \"(for i in $(seq 1 60); do [ -e /dev/hvc0 ] && break; sleep 1; done; tail -n +1 -F /var/log/cloud-init-output.log > /dev/hvc0 2>/dev/null) </dev/null >/dev/null 2>&1 &\" ]",
            "package_update: true",
            "packages:",
        ]
        lines += pkgs.map { "  - \($0)" }
        let check = pkgs.joined(separator: " ")
        lines += [
            "runcmd:",
            "  - [ sh, -c, \"if dpkg -s \(check) >/dev/null 2>&1; then echo MACBOX_SETUP_COMPLETE > /dev/hvc0; sleep 3; poweroff; else echo MACBOX_SETUP_FAILED > /dev/hvc0; fi\" ]",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    static func makeSeed(for s: SandboxConfig) throws {
        let meta = "instance-id: macbox-\(s.id.uuidString.lowercased())\nlocal-hostname: macbox\n"
        try buildISO(volume: "cidata",
                     files: ["meta-data": meta, "user-data": userData(for: s)],
                     output: Paths.seed(for: s.id))
    }

    /// Tiny disk telling the guest which network mode to enforce, plus the network policy and
    /// (in VPN mode) the prepared VPN files. Rebuilt on every start.
    /// Runs in the background (it may look up VPN server names and runs hdiutil).
    static func makeConfigDisk(for s: SandboxConfig, scale: Int) throws {
        let allowed: Set<String> = ["off", "direct", "vpn"]
        var mode = allowed.contains(s.netMode) ? s.netMode : "off"
        var files = ["policy.sh": PolicyScript.text]
        if mode == "vpn" {
            guard let profile = VPNProfile.load(for: s.id) else {
                throw VPN.Problem("This box is set to use a VPN, but no VPN is set up. Use ⋯ → VPN settings… first.")
            }
            let prepared = try VPN.prepare(profile)
            files.merge(prepared.files) { _, new in new }
        } else if mode != "direct" {
            mode = "off"
        }
        files["mode"] = mode
        // Shared folder: lets the box map it to your Mac user and put Downloads etc. inside it.
        if s.hasSharedFolder {
            files["share"] = s.projectReadOnly ? "ro\n" : "rw\n"
            files["hostuid"] = "\(getuid())\n"
            files["hostgid"] = "\(getgid())\n"
        }
        // Admin only in Normal internet mode, and never for a box meant to use a VPN (not even during setup).
        if mode == "direct", s.allowAdmin == true, s.networkEnabled, s.useVPN != true { files["admin"] = "1\n" }
        files["scale"] = "\(scale == 2 ? 2 : 1)\n"
        try buildISO(volume: "MACBOXCFG", files: files, output: Paths.config(forDisk: s.id))
    }

    /// Builds a small read-only ISO with the given volume label and files.
    private static func buildISO(volume: String, files: [String: String], output: URL) throws {
        let fm = FileManager.default
        let src = output.deletingLastPathComponent().appendingPathComponent("iso-src-\(volume)", isDirectory: true)
        try? fm.removeItem(at: src)
        // Private from the start: these files can hold VPN keys and logins.
        try fm.createDirectory(at: src, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: src) }
        for (name, text) in files {
            guard fm.createFile(atPath: src.appendingPathComponent(name).path, contents: Data(text.utf8),
                                attributes: [.posixPermissions: 0o600]) else {
                throw FolderPolicy.Violation(message: "Could not write \(name) for the setup disk.")
            }
        }
        try? fm.removeItem(at: output)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        // hdiutil appends ".iso" to the output name.
        process.arguments = ["makehybrid", "-o", output.deletingPathExtension().path,
                             "-hfs", "-joliet", "-iso", "-default-volume-name", volume, src.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let outData = pipe.fileHandleForReading.readDataToEndOfFile()   // read before waiting: no pipe deadlock
        process.waitUntilExit()
        guard process.terminationStatus == 0, fm.fileExists(atPath: output.path) else {
            throw FolderPolicy.Violation(message: "Could not create a setup disk (\(volume)): \(String(decoding: outData, as: UTF8.self))")
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    }
}
