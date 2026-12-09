import Foundation

/// Append-only JSON-lines audit trail per sandbox. Never records file contents or secrets.
enum AuditLogger {
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    static func log(_ sandbox: UUID, _ kind: String, _ detail: String) {
        let event = AuditEvent(kind: kind, detail: detail)
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A)
        let url = Paths.audit(for: sandbox)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    static func read(_ sandbox: UUID, limit: Int = 200) -> [AuditEvent] {
        guard let text = try? String(contentsOf: Paths.audit(for: sandbox), encoding: .utf8) else { return [] }
        let events = text.split(separator: "\n").compactMap {
            try? decoder.decode(AuditEvent.self, from: Data($0.utf8))
        }
        return Array(events.suffix(limit).reversed())
    }
}
