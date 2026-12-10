import Foundation

/// Builds the tiny "cidata" disk that cloud-init reads on first boot of the prepared Linux image.
/// It creates an auto-login desktop user, installs the chosen apps, mounts the shared folder (if any)
/// at ~/Shared, and finally tells MacBox "setup complete" over the serial console and powers off.
/// It contains no secrets and nothing from the host.
enum CloudInit {
    static func userData(for s: SandboxConfig) -> String {
        let chosen = Set(s.apps ?? AppCatalog.defaultIDs)
        var packages = ["xserver-xorg-core", "xserver-xorg-input-libinput", "xfce4", "lightdm", "lightdm-gtk-greeter",
                        "xfce4-terminal", "mousepad", "dbus-x11", "dbus-user-session", "libpam-systemd",
                        "fonts-dejavu", "ca-certificates", "tor", "iptables"]
        for app in AppCatalog.all where chosen.contains(app.id) {
            packages.append(contentsOf: app.packages)
        }
        // Keep order, drop duplicates.
        var seen = Set<String>()
        packages = packages.filter { seen.insert($0).inserted }

        var lines: [String] = [
            "#cloud-config",
            "hostname: macbox",
            "bootcmd:",
            "  - [ sh, -c, \"modprobe virtio_console || true\" ]",
            "  - [ sh, -c, \"(for i in $(seq 1 60); do [ -e /dev/hvc0 ] && break; sleep 1; done; tail -n +1 -F /var/log/cloud-init-output.log > /dev/hvc0 2>/dev/null) </dev/null >/dev/null 2>&1 &\" ]",
            "users:",
            "  - name: agent",
            "    gecos: MacBox user",
            "    shell: /bin/bash",
            "    groups: [sudo]",
            "    sudo: ALL=(ALL) NOPASSWD:ALL",
            "    lock_passwd: false",
            "    plain_text_passwd: macbox",
            "ssh_pwauth: false",
            "package_update: true",
            "packages:",
        ]
        lines += packages.map { "  - \($0)" }
        // Always present (nofail), so a folder can be shared later without redoing setup.
        lines += [
            "mounts:",
            "  - [ workspace, /home/agent/Shared, virtiofs, \"defaults,nofail\", \"0\", \"0\" ]",
        ]
        lines += [
            "write_files:",
            "  - path: /etc/apt/apt.conf.d/99macbox",
            "    content: |",
            "      APT::Install-Recommends \"false\";",
            "      APT::Install-Suggests \"false\";",
            "      Acquire::Retries \"3\";",
            "      Acquire::http::Timeout \"30\";",
            "      Acquire::https::Timeout \"30\";",
            "      Acquire::ForceIPv4 \"true\";",
            "  - path: /etc/lightdm/lightdm.conf.d/50-macbox.conf",
            "    content: |",
            "      [Seat:*]",
            "      autologin-user=agent",
            "      autologin-user-timeout=0",
            "      user-session=xfce",
            "  - path: /usr/local/sbin/macbox-net",
            "    permissions: '0755'",
            "    content: |",
        ]
        lines += indent(netScript, 6)
        lines += [
            "  - path: /etc/systemd/system/macbox-net.service",
            "    content: |",
        ]
        lines += indent(netUnit, 6)
        lines += [
            "  - path: /etc/macbox/torrc",
            "    content: |",
        ]
        lines += indent(torrc, 6)
        lines += [
            "runcmd:",
            "  - [ sh, -c, \"cp /etc/macbox/torrc /etc/tor/torrc\" ]",
            "  - [ sh, -c, \"systemctl disable --now tor tor@default || true\" ]",
            "  - [ systemctl, daemon-reload ]",
            "  - [ systemctl, enable, macbox-net.service ]",
            "  - [ systemctl, set-default, graphical.target ]",
            "  - [ sh, -c, \"modprobe virtiofs || true\" ]",
            "  - [ sh, -c, \"mount -a || true\" ]",
            "  - [ sh, -c, \"modprobe virtio_console || true\" ]",
            "  - [ sh, -c, \"if dpkg -s xfce4 lightdm >/dev/null 2>&1; then echo MACBOX_SETUP_COMPLETE > /dev/hvc0; sleep 3; poweroff; else echo MACBOX_SETUP_FAILED > /dev/hvc0; fi\" ]",
        ]
        return lines.joined(separator: "\n") + "\n"
    }


    private static func indent(_ text: String, _ n: Int) -> [String] {
        let pad = String(repeating: " ", count: n)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { pad + $0 }
    }

    /// Runs on EVERY boot, before networking. Reads the mode from a tiny read-only disk the host
    /// attaches (label MACBOXCFG). If that disk is missing or unreadable, it fails CLOSED (no network).
    static let netScript = #"""
#!/bin/sh
MODE=locked
DEV=""
i=0
while [ "$i" -lt 30 ]; do
  DEV="$(blkid -L MACBOXCFG 2>/dev/null || true)"
  [ -n "$DEV" ] && break
  i=$((i+1)); sleep 1
done
if [ -n "$DEV" ]; then
  mkdir -p /run/macboxcfg
  if mount -o ro "$DEV" /run/macboxcfg 2>/dev/null; then
    [ -f /run/macboxcfg/mode ] && MODE="$(tr -dc 'a-z' < /run/macboxcfg/mode)"
    umount /run/macboxcfg 2>/dev/null || true
  fi
fi

reset() {
  for t in iptables ip6tables; do
    $t -P INPUT ACCEPT; $t -P OUTPUT ACCEPT; $t -P FORWARD ACCEPT
    $t -F; $t -X
  done
  iptables -t nat -F
  ip6tables -t nat -F 2>/dev/null || true
}
sudo_off() {
  if [ -f /etc/sudoers.d/90-cloud-init-users ]; then
    mkdir -p /var/lib/macbox
    mv /etc/sudoers.d/90-cloud-init-users /var/lib/macbox/sudoers-agent
  fi
}
sudo_on() {
  if [ -f /var/lib/macbox/sudoers-agent ]; then
    mv /var/lib/macbox/sudoers-agent /etc/sudoers.d/90-cloud-init-users
  fi
}
base_rules() {
  iptables -A INPUT -i lo -j ACCEPT
  iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  iptables -A INPUT -p udp --sport 67 --dport 68 -j ACCEPT
  iptables -A OUTPUT -o lo -j ACCEPT
  iptables -A OUTPUT -p udp --sport 68 --dport 67 -j ACCEPT
  iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  ip6tables -A INPUT -i lo -j ACCEPT
  ip6tables -A OUTPUT -o lo -j ACCEPT
}

case "$MODE" in
  direct)
    reset
    sudo_on
    systemctl stop tor@default 2>/dev/null || true
    ;;
  tor)
    reset
    TORUID="$(id -u debian-tor)"
    iptables -t nat -A OUTPUT -m owner --uid-owner "$TORUID" -j RETURN
    iptables -t nat -A OUTPUT -p udp --dport 53 -j REDIRECT --to-ports 5353
    iptables -t nat -A OUTPUT -o lo -j RETURN
    iptables -t nat -A OUTPUT -p tcp --syn -j REDIRECT --to-ports 9040
    base_rules
    iptables -A OUTPUT -m owner --uid-owner "$TORUID" -j ACCEPT
    iptables -P INPUT DROP; iptables -P OUTPUT DROP; iptables -P FORWARD DROP
    ip6tables -P INPUT DROP; ip6tables -P OUTPUT DROP; ip6tables -P FORWARD DROP
    sudo_off
    systemctl start --no-block tor@default
    ;;
  *)
    reset
    base_rules
    iptables -P INPUT DROP; iptables -P OUTPUT DROP; iptables -P FORWARD DROP
    ip6tables -P INPUT DROP; ip6tables -P OUTPUT DROP; ip6tables -P FORWARD DROP
    ;;
esac
exit 0
"""#

    static let netUnit = #"""
[Unit]
Description=MacBox network policy
DefaultDependencies=no
After=local-fs.target systemd-udevd.service
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/macbox-net

[Install]
WantedBy=sysinit.target
"""#

    static let torrc = #"""
SocksPort 9050
TransPort 127.0.0.1:9040
DNSPort 127.0.0.1:5353
AutomapHostsOnResolve 1
VirtualAddrNetworkIPv4 10.192.0.0/10
ClientOnly 1
Log notice syslog
"""#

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

    /// Tiny disk telling the guest which network mode to enforce. Rebuilt on every start.
    static func makeConfigDisk(for s: SandboxConfig) throws {
        let allowed: Set<String> = ["off", "direct", "tor"]
        let mode = allowed.contains(s.netMode) ? s.netMode : "off"
        try buildISO(volume: "MACBOXCFG", files: ["mode": mode], output: Paths.config(forDisk: s.id))
    }

    static func makeSeed(for s: SandboxConfig) throws {
        let id = s.id
        let fm = FileManager.default
        let dir = Paths.dir(for: id)
        let src = dir.appendingPathComponent("cidata-src", isDirectory: true)
        try? fm.removeItem(at: src)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: src) }

        let meta = "instance-id: macbox-\(id.uuidString.lowercased())\nlocal-hostname: macbox\n"
        try meta.write(to: src.appendingPathComponent("meta-data"), atomically: true, encoding: .utf8)
        try userData(for: s).write(to: src.appendingPathComponent("user-data"), atomically: true, encoding: .utf8)

        try? fm.removeItem(at: Paths.seed(for: id))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        // hdiutil appends ".iso" to the output name. The volume label must be "cidata".
        process.arguments = ["makehybrid", "-o", dir.appendingPathComponent("seed").path,
                             "-hfs", "-joliet", "-iso", "-default-volume-name", "cidata", src.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, fm.fileExists(atPath: Paths.seed(for: id).path) else {
            let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw FolderPolicy.Violation(message: "Could not create the first-boot setup disk: \(out)")
        }
    }
}
