import XCTest
@testable import MacBox

final class PolicyScriptTests: XCTestCase {
    /// The policy embedded in the app must match image/policy/policy.sh exactly.
    func testEmbeddedPolicyMatchesFile() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("image/policy/policy.sh"), encoding: .utf8)
        XCTAssertEqual(PolicyScript.text + "\n", file)
    }

    func testBridgeCleaning() {
        let input = """
        Bridge obfs4 192.0.2.10:443 0123456789ABCDEF0123456789ABCDEF01234567 cert=abc+/= iat-mode=0
        obfs4 198.51.100.7:9001 89ABCDEF0123456789ABCDEF0123456789ABCDEF cert=xyz iat-mode=0
        ExitNodes {us}
        obfs4 1.2.3.4:5 FP cert=a;rm -rf /
        """
        let out = CloudInit.cleanBridges(input).split(separator: "\n")
        XCTAssertEqual(out.count, 2)
        XCTAssertTrue(out.allSatisfy { $0.hasPrefix("obfs4 ") })
    }
}

@MainActor
final class UpdaterTests: XCTestCase {
    func testVersionCompare() {
        XCTAssertTrue(Updater.isNewer("0.6.0", than: "0.5.0"))
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.9.9"))
        XCTAssertTrue(Updater.isNewer("1.0", than: "0.99.1"))
        XCTAssertFalse(Updater.isNewer("0.5.0", than: "0.5.0"))
        XCTAssertFalse(Updater.isNewer("0.4.9", than: "0.5.0"))
    }
}
