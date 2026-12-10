import Foundation
import AppKit
import CryptoKit

/// Checks GitHub for a newer MacBox (and a newer Linux disk) and installs it in place.
@MainActor
final class Updater: ObservableObject {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var diskUpdateAvailable = false

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// Short id of the installed Linux disk (first characters of its checksum), if known.
    static var diskVersion: String? {
        guard let sha = try? String(contentsOf: Paths.baseImageChecksum, encoding: .utf8) else { return nil }
        return String(sha.prefix(8))
    }

    private struct Release: Decodable { let tag_name: String }

    func check() async {
        state = .checking
        do {
            let url = URL(string: "https://api.github.com/repos/\(AppConfig.repo)/releases/latest")!
            var req = URLRequest(url: url)
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, resp) = try await URLSession.shared.data(for: req)
            try Self.checkHTTP(resp)
            let latest = try JSONDecoder().decode(Release.self, from: data).tag_name
            let clean = latest.hasPrefix("v") ? String(latest.dropFirst()) : latest
            state = Self.isNewer(clean, than: Self.currentVersion) ? .available(clean) : .upToDate
            await checkDisk()
        } catch {
            state = .failed("Could not check for updates: \(error.localizedDescription)")
        }
    }

    private func checkDisk() async {
        guard ImageInstaller.isInstalled,
              let url = URL(string: "\(AppConfig.imageBase)/\(AppConfig.imageName).img.gz.sha256"),
              let (data, resp) = try? await URLSession.shared.data(from: url),
              (try? Self.checkHTTP(resp)) != nil else { return }
        let remote = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
        let local = (try? String(contentsOf: Paths.baseImageChecksum, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        diskUpdateAvailable = !remote.isEmpty && remote.lowercased() != local.lowercased()
    }

    /// Downloads the new app, verifies it, swaps it in and relaunches.
    func installApp() async {
        state = .installing
        do {
            let fm = FileManager.default
            // Only update a real, installed app that we're allowed to replace.
            let target = Bundle.main.bundleURL
            guard target.pathExtension == "app", !target.path.contains("/AppTranslocation/"),
                  fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
                throw FolderPolicy.Violation(message: "Move MacBox into your Applications folder, open it from there, then update.")
            }
            let base = "https://github.com/\(AppConfig.repo)/releases/latest/download"
            let (zipTmp, zipResp) = try await URLSession.shared.download(from: URL(string: "\(base)/MacBox.zip")!)
            try Self.checkHTTP(zipResp)
            let (shaData, shaResp) = try await URLSession.shared.data(from: URL(string: "\(base)/MacBox.zip.sha256")!)
            try Self.checkHTTP(shaResp)
            let expected = String(decoding: shaData, as: UTF8.self)
                .split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""
            let actual = SHA256.hash(data: try Data(contentsOf: zipTmp)).map { String(format: "%02x", $0) }.joined()
            guard !expected.isEmpty, expected.lowercased() == actual else {
                throw FolderPolicy.Violation(message: "The update download was damaged. Please try again.")
            }

            let work = fm.temporaryDirectory.appendingPathComponent("macbox-update-\(UUID().uuidString)")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try Self.run("/usr/bin/ditto", ["-x", "-k", zipTmp.path, work.path])
            let newApp = work.appendingPathComponent("MacBox.app")
            guard fm.fileExists(atPath: newApp.path) else {
                throw FolderPolicy.Violation(message: "The update did not contain MacBox.app.")
            }

            // The new app must be intact, correctly signed, and really be MacBox.
            try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
            guard let newID = Bundle(url: newApp)?.bundleIdentifier, newID == Bundle.main.bundleIdentifier else {
                throw FolderPolicy.Violation(message: "The update is not a MacBox app.")
            }

            // After we quit: move the old app aside, put the new one in place, and roll back if anything fails.
            let swap = Process()
            swap.executableURL = URL(fileURLWithPath: "/bin/sh")
            swap.arguments = ["-c",
                "sleep 1; rm -rf \"$1.old\"; " +
                "if mv \"$1\" \"$1.old\"; then " +
                "if mv \"$2\" \"$1\"; then rm -rf \"$1.old\"; else mv \"$1.old\" \"$1\"; fi; fi; " +
                "xattr -dr com.apple.quarantine \"$1\" 2>/dev/null; open \"$1\"",
                "sh", target.path, newApp.path]
            try swap.run()
            NSApp.terminate(nil)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: Helpers

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func checkHTTP(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FolderPolicy.Violation(message: "GitHub answered \(http.statusCode).")
        }
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw FolderPolicy.Violation(message: "\(tool) failed while installing the update.")
        }
    }
}
