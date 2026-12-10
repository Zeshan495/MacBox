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
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

    /// Directives that run programs, write files or change how the box is set up.
    static let openVPNBlocked: Set<String> = [
        "up", "down", "script-security", "plugin", "route-up", "route-pre-down", "ipchange",
        "client-connect", "client-disconnect", "learn-address", "tls-verify", "auth-user-pass-verify",
        "management", "management-client", "management-query-passwords", "daemon", "log", "log-append",
        "status", "cd", "chroot", "user", "group", "setenv", "setenv-safe", "writepid", "dev", "dev-type",
        "dev-node", "auth-user-pass", "redirect-gateway", "block-ipv6", "pull-filter", "up-restart",
        "iproute", "tmp-dir", "config", "echo", "syslog", "route-noexec", "ifconfig-noexec", "mlock",
        "persist-tun", "route-nopull", "pull", "auth-nocache", "askpass",
    ]

    static func prepareOpenVPN(_ p: VPNProfile, resolve: Bool, requireLogin: Bool = true) throws -> Prepared {
        var out: [String] = []
        var endpoints: [Endpoint] = []
        var remotes: [(host: String, port: Int?, proto: String?)] = []
        var globalProto = "udp", globalPort = 1194
        var inBlock: String? = nil

        for raw in p.text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let block = inBlock {
                out.append(line)
                if line.lowercased() == "</\(block)>" { inBlock = nil }
                continue
            }
            if line.hasPrefix("<"), line.hasSuffix(">"), !line.hasPrefix("</") {
                inBlock = String(line.dropFirst().dropLast()).lowercased()
                out.append(line)
                continue
            }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            var key = parts[0].lowercased()
            while key.hasPrefix("-") { key.removeFirst() }

            switch key {
            case "remote":
                guard parts.count >= 2 else { continue }
                remotes.append((parts[1], parts.count >= 3 ? Int(parts[2]) : nil, parts.count >= 4 ? parts[3] : nil))
                continue
            case "proto":
                if parts.count >= 2 { globalProto = parts[1] }
            case "port":
                if parts.count >= 2, let n = Int(parts[1]) { globalPort = n }
            case "dev":
                if parts.count >= 2, parts[1].lowercased().hasPrefix("tap") {
                    throw Problem("This VPN uses \"tap\" mode, which MacBox does not support. Ask your VPN service for a \"tun\" file.")
                }
                continue
            default:
                if openVPNBlocked.contains(key) { continue }
            }
            out.append(line)
        }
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
