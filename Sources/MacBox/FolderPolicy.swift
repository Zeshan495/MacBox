import Foundation

/// Refuses folders that would hand the guest far more than "one project".
/// This is enforced on the host before the share is ever created.
enum FolderPolicy {
    struct Violation: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Entries that usually hold secrets. If a chosen project contains one at its top level,
    /// we refuse rather than silently exposing it.
    static let sensitiveNames: [String] = [
        ".ssh", ".aws", ".gnupg", ".config/gcloud", ".kube", ".docker", ".npmrc", ".netrc"
    ]

    /// Locations that can never be shared (checked with and without macOS's "/private" prefix,
    /// because /etc, /var and /tmp are really /private/etc, /private/var and /private/tmp).
    /// Includes places holding programs the Mac runs, like /opt/homebrew, so a box can't swap them.
    static let blockedRoots: [String] = [
        "/System", "/Library", "/usr", "/bin", "/sbin", "/Applications", "/etc", "/var", "/tmp",
        "/private", "/opt", "/cores", "/dev", "/Volumes", "/nix",
    ]

    /// Validates `url` and returns the canonical (symlinks resolved) folder URL.
    /// Callers must share the RETURNED url, not the one they passed in, so a symlink swapped in
    /// after validation cannot redirect the share somewhere else.
    @discardableResult
    static func validate(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                         systemRoots: [String] = blockedRoots) throws -> URL {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let path = canonical.path
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            throw Violation(message: "That path is not a folder.")
        }
        if path == "/" || path == homePath || homePath.hasPrefix(path + "/") {
            throw Violation(message: "Refusing to share your home folder, or a folder that contains it. Pick a single project folder.")
        }
        let wholesale = ["Desktop", "Documents", "Downloads", "Library"].map { homePath + "/" + $0 }
        if wholesale.contains(path) {
            throw Violation(message: "Refusing to share \(canonical.lastPathComponent) wholesale. Pick a project folder inside it.")
        }
        let unprivate = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        // /Volumes itself is blocked, but a folder on an external drive (/Volumes/Drive/Project) is fine.
        let onExternalDrive = unprivate.hasPrefix("/Volumes/") && unprivate.split(separator: "/").count >= 3
        for root in systemRoots where !(root == "/Volumes" && onExternalDrive) {
            if [path, unprivate].contains(where: { $0 == root || $0.hasPrefix(root + "/") }) {
                throw Violation(message: "System locations cannot be shared.")
            }
        }
        // Apps in ~/Applications run on your Mac; a box must not be able to change them.
        if path == homePath + "/Applications" || path.hasPrefix(homePath + "/Applications/") {
            throw Violation(message: "Folders with Mac apps cannot be shared.")
        }
        // Anything inside the home Library or a dot-folder in home (e.g. ~/.ssh itself) is off limits.
        if path.hasPrefix(homePath + "/Library/") {
            throw Violation(message: "Folders inside ~/Library cannot be shared.")
        }
        if path.hasPrefix(homePath + "/.") {
            throw Violation(message: "Hidden folders in your home directory cannot be shared.")
        }
        for name in sensitiveNames {
            if FileManager.default.fileExists(atPath: canonical.appendingPathComponent(name).path) {
                throw Violation(message: "This folder contains \(name), which usually holds credentials. Remove it or choose a different folder.")
            }
        }
        return canonical
    }
}
