import XCTest
@testable import MacBox

final class FolderPolicyTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("macbox-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func testAcceptsPlainProjectFolder() throws {
        let project = tmp.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        XCTAssertNoThrow(try FolderPolicy.validate(project, home: tmp, systemRoots: []))
    }

    func testRejectsRoot() {
        XCTAssertThrowsError(try FolderPolicy.validate(URL(fileURLWithPath: "/"), home: tmp))
    }

    func testRejectsHomeAndParentOfHome() throws {
        let home = tmp.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderPolicy.validate(home, home: home, systemRoots: []))
        XCTAssertThrowsError(try FolderPolicy.validate(tmp, home: home, systemRoots: []))
    }

    func testRejectsDesktopWholesaleButAllowsSubfolder() throws {
        let home = tmp.appendingPathComponent("home")
        let desktop = home.appendingPathComponent("Desktop")
        let sub = desktop.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderPolicy.validate(desktop, home: home, systemRoots: []))
        XCTAssertNoThrow(try FolderPolicy.validate(sub, home: home, systemRoots: []))
    }

    func testRejectsFolderContainingSSH() throws {
        let project = tmp.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderPolicy.validate(project, home: tmp, systemRoots: []))
    }

    func testRejectsSystemFolders() {
        XCTAssertThrowsError(try FolderPolicy.validate(URL(fileURLWithPath: "/System"), home: tmp))
        XCTAssertThrowsError(try FolderPolicy.validate(URL(fileURLWithPath: "/usr/bin"), home: tmp))
        XCTAssertThrowsError(try FolderPolicy.validate(URL(fileURLWithPath: "/etc"), home: tmp))
        XCTAssertThrowsError(try FolderPolicy.validate(URL(fileURLWithPath: "/private/etc"), home: tmp))
        XCTAssertThrowsError(try FolderPolicy.validate(FileManager.default.temporaryDirectory, home: tmp))
    }

    func testSymlinkIsResolvedBeforeChecking() throws {
        let home = tmp.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let link = tmp.appendingPathComponent("innocent")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        XCTAssertThrowsError(try FolderPolicy.validate(link, home: home, systemRoots: []))
    }

    func testRejectsHomeApplications() throws {
        let home = tmp.appendingPathComponent("home")
        let apps = home.appendingPathComponent("Applications/Tools")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderPolicy.validate(apps, home: home, systemRoots: []))
    }

    func testRejectsFile() throws {
        let file = tmp.appendingPathComponent("a.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try FolderPolicy.validate(file, home: tmp, systemRoots: []))
    }
}
