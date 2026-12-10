import Foundation

/// The Linux disk comes from GitHub already finished (desktop, Firefox, Tor, firewall, user "agent";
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

    /// Tiny disk telling the guest which network mode to enforce. Rebuilt on every start.
    static func makeConfigDisk(for s: SandboxConfig) throws {
        let allowed: Set<String> = ["off", "direct", "tor"]
        let mode = allowed.contains(s.netMode) ? s.netMode : "off"
        var files = ["mode": mode, "policy.sh": PolicyScript.text]
        let bridges = cleanBridges(s.torBridges ?? "")
        if !bridges.isEmpty { files["bridges"] = bridges + "\n" }
        try buildISO(volume: "MACBOXCFG", files: files, output: Paths.config(forDisk: s.id))
    }

    /// Keeps only well-formed bridge lines ("obfs4 IP:PORT FINGERPRINT cert=... iat-mode=0" or a
    /// plain "IP:PORT FINGERPRINT"), so nothing else can be injected into Tor's settings.
    static func cleanBridges(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .:=+/_-[]")
        return text.split(whereSeparator: \.isNewline).compactMap { raw -> String? in
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.lowercased().hasPrefix("bridge ") { line = String(line.dropFirst(7)) }
            guard !line.isEmpty,
                  line.unicodeScalars.allSatisfy({ allowed.contains($0) }),
                  line.hasPrefix("obfs4 ") || line.first?.isNumber == true || line.first == "["
            else { return nil }
            return line
        }.joined(separator: "\n")
    }

    /// Builds a small read-only ISO with the given volume label and files.
    private static func buildISO(volume: String, files: [String: String], output: URL) throws {
        let fm = FileManager.default
        let src = output.deletingLastPathComponent().appendingPathComponent("iso-src-\(volume)", isDirectory: true)
        try? fm.removeItem(at: src)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: src) }
        for (name, text) in files {
            try text.write(to: src.appendingPathComponent(name), atomically: true, encoding: .utf8)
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
        process.waitUntilExit()
        guard process.terminationStatus == 0, fm.fileExists(atPath: output.path) else {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw FolderPolicy.Violation(message: "Could not create a setup disk (\(volume)): \(out)")
        }
    }
}
