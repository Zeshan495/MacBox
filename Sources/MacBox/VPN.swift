import Foundation

/// A VPN set up for one box: an OpenVPN (.ovpn) or WireGuard (.conf) file from the user's VPN
/// service, plus a username and password if the OpenVPN file asks for one.
/// Stored next to the box (readable only by this Mac user), never inside config.json.
struct VPNProfile: Codable, Equatable {
    enum Kind: String, Codable { case openvpn, wireguard }
    var kind: Kind
    var name: String
    var text: String
    var username: String = ""
    var password: String = ""

    var needsLogin: Bool { kind == .openvpn && VPN.mentionsAuthUserPass(text) }
    var kindLabel: String { kind == .openvpn ? "OpenVPN" : "WireGuard" }

    static func load(for id: UUID) -> VPNProfile? {
        guard let data = try? Data(contentsOf: Paths.vpn(for: id)) else { return nil }
        return try? JSONDecoder().decode(VPNProfile.self, from: data)
    }

    func save(for id: UUID) throws {
        let url = Paths.vpn(for: id)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Written to a private temp file first, then moved into place, so the login is never readable by others.
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".vpn-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: try JSONEncoder().encode(self),
                            attributes: [.posixPermissions: 0o600]) else {
            throw VPN.Problem("Could not save the VPN settings.")
        }
        if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) }
        else { try fm.moveItem(at: tmp, to: url) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func remove(for id: UUID) { try? FileManager.default.removeItem(at: Paths.vpn(for: id)) }

    /// Reads a file the user picked and works out what kind of VPN it is.
    static func fromFile(_ url: URL) throws -> VPNProfile {
        let text = try String(contentsOf: url, encoding: .utf8)
        let name = url.deletingPathExtension().lastPathComponent
        let lower = text.lowercased()
        let kind: Kind
        if lower.contains("[interface]") && lower.contains("privatekey") {
            kind = .wireguard
        } else if lower.range(of: #"(?m)^\s*remote\s+"#, options: .regularExpression) != nil {
            kind = .openvpn
        } else {
            throw VPN.Problem("This doesn't look like an OpenVPN (.ovpn) or WireGuard (.conf) file.")
        }
        let p = VPNProfile(kind: kind, name: name, text: text)
        _ = try VPN.prepare(p, resolve: false, requireLogin: false)   // validate now, so problems show up early
        return p
    }
}

/// Turns a VPN file into the files the box needs, made safe:
/// - commands that would run scripts or change system settings are removed,
/// - server names are looked up on the Mac and replaced by addresses, so the box never needs
///   to do a lookup outside the VPN (no leaks), and the kill switch knows exactly which
///   servers it may reach.
enum VPN {
    struct Problem: LocalizedError {
        let message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }

    struct Endpoint: Equatable { let ip: String; let port: Int; let proto: String }

    struct Prepared {
        var files: [String: String]
        var endpoints: [Endpoint]
    }

    static func mentionsAuthUserPass(_ text: String) -> Bool {
        text.range(of: #"(?m)^\s*-{0,2}auth-user-pass\b"#, options: .regularExpression) != nil
    }

    static func prepare(_ p: VPNProfile, resolve: Bool = true, requireLogin: Bool = true) throws -> Prepared {
        switch p.kind {
        case .openvpn: return try prepareOpenVPN(p, resolve: resolve, requireLogin: requireLogin)
        case .wireguard: return try prepareWireGuard(p, resolve: resolve)
        }
    }

    // MARK: OpenVPN

    /// Allowlist: only these OpenVPN settings are kept. Anything else (scripts, plugins, files,
    /// management, routing tricks, ...) is dropped, so a VPN file can never run commands.
    static let openVPNAllowed: Set<String> = [
        "client", "nobind", "proto", "port", "resolv-retry", "connect-retry", "connect-retry-max",
        "connect-timeout", "server-poll-timeout", "persist-key", "cipher", "data-ciphers",
        "data-ciphers-fallback", "ncp-ciphers", "auth", "tls-client", "remote-cert-tls", "remote-cert-ku",
        "remote-cert-eku", "verify-x509-name", "tls-version-min", "tls-version-max", "tls-cipher",
        "tls-ciphersuites", "tls-cert-profile", "tls-groups", "key-direction", "comp-lzo", "compress",
        "allow-compression", "reneg-sec", "reneg-bytes", "verb", "mute", "mute-replay-warnings",
        "explicit-exit-notify", "sndbuf", "rcvbuf", "fast-io", "tun-mtu", "tun-mtu-extra", "link-mtu",
        "mssfix", "fragment", "ping", "ping-restart", "ping-exit", "keepalive", "float", "remote-random",
        "remote-random-hostname", "ns-cert-type", "hand-window", "tls-timeout", "auth-retry",
        "dhcp-option", "route-delay", "push-peer-info", "replay-window",
    ]
    /// Inline blocks that only carry keys and certificates.
    static let openVPNInlineBlocks: Set<String> = [
        "ca", "cert", "key", "tls-auth", "tls-crypt", "tls-crypt-v2", "extra-certs", "pkcs12", "crl-verify", "dh",
    ]

    static func prepareOpenVPN(_ p: VPNProfile, resolve: Bool, requireLogin: Bool = true) throws -> Prepared {
        var out: [String] = []
        var endpoints: [Endpoint] = []
        var remotes: [(host: String, port: Int?, proto: String?)] = []
        var globalProto = "udp", globalPort = 1194
        var inBlock: String? = nil
        let validKey = try NSRegularExpression(pattern: "^[a-z0-9-]+$")
        let validHost = try NSRegularExpression(pattern: "^[A-Za-z0-9.-]+$")
        func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
            re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
        }

        for raw in p.text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let block = inBlock {
                // OpenVPN ends a block at ANY line starting with "</"; only the exact closing tag is accepted.
                if line.hasPrefix("</") {
                    guard line == "</\(block)>" else { throw Problem("The VPN file has a broken <\(block)> section.") }
                    inBlock = nil
                }
                out.append(line)
                continue
            }
            if line.hasPrefix("<") {
                let tag = String(line.dropFirst().dropLast())
                guard line.hasSuffix(">"), !line.hasPrefix("</"), openVPNInlineBlocks.contains(tag) else {
                    throw Problem("The VPN file contains an unsupported section (\(line)).")
                }
                inBlock = tag
                out.append(line)
                continue
            }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            var key = parts[0]
            while key.hasPrefix("-") { key.removeFirst() }
            // Quotes or backslashes in a setting's name could hide a different setting from this check.
            guard matches(validKey, key) else { continue }
            let args = Array(parts.dropFirst())

            switch key {
            case "remote":
                guard let host = args.first else { continue }
                guard matches(validHost, host) else { throw Problem("The VPN server address \"\(host)\" is not valid.") }
                remotes.append((host, args.count >= 2 ? Int(args[1]) : nil, args.count >= 3 ? args[2] : nil))
                continue
            case "proto":
                if let v = args.first { globalProto = v }
            case "port":
                if let v = args.first, let n = Int(v) { globalPort = n }
            case "dev":
                if let v = args.first, v.lowercased().hasPrefix("tap") {
                    throw Problem("This VPN uses \"tap\" mode, which MacBox does not support. Ask your VPN service for a \"tun\" file.")
                }
                continue
            default:
                guard openVPNAllowed.contains(key) else { continue }
            }
            out.append(([key] + args).joined(separator: " "))
        }
        if let block = inBlock { throw Problem("The VPN file's <\(block)> section is not closed.") }
        guard !remotes.isEmpty else { throw Problem("The VPN file has no server address (\"remote\" line).") }

        // Look up server names on the Mac; write one "remote" line per address.
        var remoteLines: [String] = []
        for r in remotes {
            let port = r.port ?? globalPort
            let proto = normalizedProto(r.proto ?? globalProto)
            let ips = resolve ? try resolveIPv4(r.host) : [r.host]
            for ip in ips.prefix(8) {
                remoteLines.append("remote \(ip) \(port) \(proto)")
                endpoints.append(Endpoint(ip: ip, port: port, proto: proto))
            }
        }

        var lines = remoteLines + out
        lines += [
            "dev tun0",
            "redirect-gateway def1",
            "auth-nocache",
            "pull-filter ignore \"route-ipv6\"",
            "pull-filter ignore \"ifconfig-ipv6\"",
        ]
        var files = ["vpn-type": "openvpn"]
        if mentionsAuthUserPass(p.text) {
            guard !p.username.isEmpty || !requireLogin else { throw Problem("This VPN needs your VPN username and password.") }
            lines.append("auth-user-pass /run/macbox/vpn-auth")
            files["vpn-auth"] = "\(p.username)\n\(p.password)\n"
        }
        files["vpn.ovpn"] = lines.joined(separator: "\n") + "\n"
        files["vpn-endpoints"] = endpoints.map { "\($0.ip) \($0.port) \($0.proto)" }.joined(separator: "\n") + "\n"
        return Prepared(files: files, endpoints: endpoints)
    }

    static func normalizedProto(_ p: String) -> String { p.lowercased().hasPrefix("tcp") ? "tcp" : "udp" }

    // MARK: WireGuard

    static let wireGuardKeep: [String: Set<String>] = [
        "interface": ["privatekey", "address", "mtu", "dns"],
        "peer": ["publickey", "presharedkey", "allowedips", "endpoint", "persistentkeepalive"],
    ]

    static func prepareWireGuard(_ p: VPNProfile, resolve: Bool) throws -> Prepared {
        var section = ""
        var out: [String] = []
        var dns: [String] = []
        var endpoints: [Endpoint] = []
        var hasKey = false, hasAddress = false, hasPeer = false

        for raw in p.text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                section = line.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
                guard wireGuardKeep[section] != nil else { throw Problem("Unknown section \(line) in the WireGuard file.") }
                out.append(line)
                if section == "peer" { hasPeer = true }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard wireGuardKeep[section]?.contains(key) == true else { continue }   // drops PostUp etc.

            switch key {
            case "dns":
                dns += value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter(isIPv4)
                continue
            case "address":
                let v4 = ipv4Only(value)
                guard !v4.isEmpty else { continue }
                hasAddress = true
                out.append("Address = \(v4)")
                continue
            case "allowedips":
                let v4 = ipv4Only(value)
                guard !v4.isEmpty else { continue }
                out.append("AllowedIPs = \(v4)")
                continue
            case "endpoint":
                guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else {
                    throw Problem("The WireGuard server address \"\(value)\" is not valid.")
                }
                let host = String(value[..<colon])
                guard !host.hasPrefix("[") else { throw Problem("IPv6 VPN servers are not supported yet.") }
                let ips = resolve ? try resolveIPv4(host) : [host]
                endpoints.append(Endpoint(ip: ips[0], port: port, proto: "udp"))
                out.append("Endpoint = \(ips[0]):\(port)")
                continue
            case "privatekey":
                hasKey = true
            default:
                break
            }
            out.append("\(line[..<eq].trimmingCharacters(in: .whitespaces)) = \(value)")
        }
        guard hasKey, hasAddress, hasPeer, !endpoints.isEmpty else {
            throw Problem("The WireGuard file is missing its key, address or server.")
        }
        guard out.contains(where: { $0.hasPrefix("AllowedIPs") && $0.contains("0.0.0.0/0") }) else {
            throw Problem("This WireGuard file only sends some traffic through the VPN. MacBox needs one that sends everything (AllowedIPs = 0.0.0.0/0); most VPN services offer this as the default.")
        }
        return Prepared(files: [
            "vpn-type": "wireguard",
            "wg0.conf": out.joined(separator: "\n") + "\n",
            "vpn-dns": (dns.isEmpty ? ["1.1.1.1", "9.9.9.9"] : dns).joined(separator: " ") + "\n",
            "vpn-endpoints": endpoints.map { "\($0.ip) \($0.port) \($0.proto)" }.joined(separator: "\n") + "\n",
        ], endpoints: endpoints)
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    static func ipv4Only(_ list: String) -> String {
        list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { isIPv4(String($0.split(separator: "/").first ?? "")) }
            .joined(separator: ", ")
    }

    // MARK: Lookup

    static func resolveIPv4(_ host: String) throws -> [String] {
        if isIPv4(host) { return [host] }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else {
            throw Problem("Could not find the VPN server \"\(host)\". Check your Mac's internet connection.")
        }
        defer { freeaddrinfo(first) }
        var ips: [String] = []
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let ai = cur {
            if let sa = ai.pointee.ai_addr, ai.pointee.ai_family == AF_INET {
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                    let ip = String(cString: buf)
                    if !ips.contains(ip) { ips.append(ip) }
                }
            }
            cur = ai.pointee.ai_next
        }
        guard !ips.isEmpty else { throw Problem("Could not find the VPN server \"\(host)\".") }
        return ips
    }
}
