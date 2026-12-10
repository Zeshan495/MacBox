import Foundation
import CryptoKit

/// Downloads the prepared Linux disk from the GitHub release, verifies its checksum, and unpacks it,
/// so a non-technical user never needs Terminal.
@MainActor
final class ImageInstaller: NSObject, ObservableObject, URLSessionDownloadDelegate {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case verifying
        case unpacking
        case done
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    private var session: URLSession?
    private var continuation: CheckedContinuation<URL, Error>?

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: Paths.baseImage.path) }

    /// Downloads the disk. With `force`, replaces an installed disk with the newest one
    /// (existing boxes keep their own copy; new boxes use the new disk).
    func install(force: Bool = false) async {
        guard force || !Self.isInstalled else { phase = .done; return }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: Paths.images, withIntermediateDirectories: true)
            let gzURL = URL(string: "\(AppConfig.imageBase)/\(AppConfig.imageName).img.gz")!
            let shaURL = URL(string: "\(AppConfig.imageBase)/\(AppConfig.imageName).img.gz.sha256")!

            phase = .downloading(0)
            let (shaData, shaResponse) = try await URLSession.shared.data(from: shaURL)
            try Self.checkHTTP(shaResponse)
            let expected = String(decoding: shaData, as: UTF8.self)
                .split(whereSeparator: { $0 == " " || $0 == "\n" }).first.map(String.init) ?? ""

            let downloaded = try await download(gzURL)
            defer { try? fm.removeItem(at: downloaded) }

            phase = .verifying
            let actual = try await Task.detached { try Self.sha256(of: downloaded) }.value
            guard !expected.isEmpty, actual.lowercased() == expected.lowercased() else {
                throw FolderPolicy.Violation(message: "The download was damaged (checksum mismatch). Please try again.")
            }

            phase = .unpacking
            let partial = Paths.baseImage.appendingPathExtension("partial")
            try? fm.removeItem(at: partial)
            try await Task.detached { try Self.gunzip(downloaded, to: partial) }.value
            try? fm.removeItem(at: Paths.baseImage)
            try fm.moveItem(at: partial, to: Paths.baseImage)
            // Older disks from previous versions are no longer used.
            for old in (try? fm.contentsOfDirectory(at: Paths.images, includingPropertiesForKeys: nil)) ?? []
            where old.lastPathComponent.hasPrefix("linux-base") && old.pathExtension == "img"
                && old.lastPathComponent != Paths.baseImage.lastPathComponent {
                try? fm.removeItem(at: old)
            }
            // Remember which disk is installed (after the cleanup above, so it isn't removed).
            try? expected.lowercased().write(to: Paths.baseImageChecksum, atomically: true, encoding: .utf8)
            phase = .done
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    // MARK: Helpers

    private static func checkHTTP(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FolderPolicy.Violation(message: "The download is not available yet (server said \(http.statusCode)). Check that a release with the Linux image exists.")
        }
    }

    private func download(_ url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            continuation = cont
            let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session = s
            s.downloadTask(with: url).resume()
        }
    }

    nonisolated private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 4 * 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Unpacks while skipping runs of zeros, so the disk file stays sparse: a 6 GB disk takes
    /// only the space it really uses on your Mac.
    nonisolated private static func gunzip(_ source: URL, to destination: URL) throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        p.arguments = ["-c", source.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let reader = pipe.fileHandleForReading
        var offset: UInt64 = 0
        while true {
            guard let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            let allZero = chunk.withUnsafeBytes { raw in raw.allSatisfy { $0 == 0 } }
            if !allZero {
                try out.seek(toOffset: offset)
                try out.write(contentsOf: chunk)
            }
            offset += UInt64(chunk.count)
        }
        try out.truncate(atOffset: offset)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw FolderPolicy.Violation(message: "Could not unpack the Linux image.")
        }
    }

    // MARK: URLSessionDownloadDelegate

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in self.phase = .downloading(fraction) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this returns, so move it first.
        let kept = FileManager.default.temporaryDirectory.appendingPathComponent("macbox-\(UUID().uuidString).gz")
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw FolderPolicy.Violation(message: "The download is not available yet (server said \(http.statusCode)). Check that a release with the Linux image exists.")
            }
            try FileManager.default.moveItem(at: location, to: kept)
            Task { @MainActor in self.finish(.success(kept)) }
        } catch {
            Task { @MainActor in self.finish(.failure(error)) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { Task { @MainActor in self.finish(.failure(error)) } }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        cont.resume(with: result)
    }
}
