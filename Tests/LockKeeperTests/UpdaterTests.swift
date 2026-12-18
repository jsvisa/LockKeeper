// UpdaterTests.swift — pure version logic for the settings About section.
// No network, no subprocesses: only parsing, comparison, URLs and the
// relauncher script template are covered here.

import XCTest
@testable import LockKeeper

final class UpdaterTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        Updater.networkingEnabled = false
    }

    // MARK: AppVersion.normalized

    func testNormalizedAcceptsReleaseTags() {
        XCTAssertEqual(AppVersion.normalized("1.4.1"), "1.4.1")
        XCTAssertEqual(AppVersion.normalized("v1.4.2"), "1.4.2")
        XCTAssertEqual(AppVersion.normalized("V2.0"), "2.0.0")
        XCTAssertEqual(AppVersion.normalized("1.4"), "1.4.0")
        XCTAssertEqual(AppVersion.normalized("3"), "3.0.0")
    }

    func testNormalizedRejectsGarbage() {
        XCTAssertNil(AppVersion.normalized(""))
        XCTAssertNil(AppVersion.normalized("v"))
        XCTAssertNil(AppVersion.normalized("1.4.x"))
        XCTAssertNil(AppVersion.normalized("1..4"))
        XCTAssertNil(AppVersion.normalized("1.4.1.1"))
        XCTAssertNil(AppVersion.normalized("latest"))
        XCTAssertNil(AppVersion.normalized("-1.2.3"))
    }

    // MARK: AppVersion.compare

    func testCompareOrdersSemver() {
        XCTAssertEqual(AppVersion.compare("1.4.1", "1.4.1"), 0)
        XCTAssertEqual(AppVersion.compare("1.4.2", "1.4.1"), 1)
        XCTAssertEqual(AppVersion.compare("1.4.1", "1.4.2"), -1)
        XCTAssertEqual(AppVersion.compare("1.5", "1.4.9"), 1)
        XCTAssertEqual(AppVersion.compare("2.0.0", "1.9.9"), 1)
        XCTAssertEqual(AppVersion.compare("1.4.1", "v1.4.1"), 0)
        // Missing segments compare as zero.
        XCTAssertEqual(AppVersion.compare("1.4", "1.4.0"), 0)
        XCTAssertEqual(AppVersion.compare("1.4", "1.4.1"), -1)
        // A patch-level bump must not look smaller than a two-segment tag.
        XCTAssertEqual(AppVersion.compare("1.10.0", "1.9.9"), 1)
    }

    func testCompareRejectsUnparseableSides() {
        XCTAssertNil(AppVersion.compare("1.4.1", "nonsense"))
        XCTAssertNil(AppVersion.compare("garbage", "1.4.1"))
    }

    // MARK: update decision

    func testNewerVersionDecision() {
        XCTAssertTrue(AppVersion.isNewer("1.4.2", than: "1.4.1"))
        XCTAssertTrue(AppVersion.isNewer("v1.5.0", than: "1.4.1"))
        XCTAssertFalse(AppVersion.isNewer("1.4.1", than: "1.4.1"))
        XCTAssertFalse(AppVersion.isNewer("1.4.0", than: "1.4.1"))
        // An unparseable tag must never offer an update (a false positive
        // would overwrite the install with whatever the zip happens to be).
        XCTAssertFalse(AppVersion.isNewer("garbage", than: "1.4.1"))
    }

    // MARK: URLs

    func testZipMirrorURLMatchesReleaseChannel() {
        // The mirror is the same artifact the cask and install-release.sh
        // download; release assets cannot be uploaded from that network.
        XCTAssertEqual(
            Updater.zipURL(version: "1.4.2").absoluteString,
            "https://github.com/jsvisa/homebrew-tap/raw/main/dist/LockKeeper-1.4.2.zip")
        XCTAssertEqual(
            Updater.zipURL(version: "1.4.2"),
            URL(string: "https://github.com/jsvisa/homebrew-tap/raw/main/dist/LockKeeper-1.4.2.zip")!)
    }

    // MARK: relauncher script

    func testRelauncherScriptWaitsThenSwapsAndReopens() {
        let script = Updater.relauncherScript(
            destination: "/Applications/LockKeeper.app",
            stagedApp: "/var/folders/xx/T/lockkeeper-update-1/unpacked/LockKeeper.app",
            work: "/var/folders/xx/T/lockkeeper-update-1",
            pid: 4242)
        // Waits for the app to exit (a normal quit keeps launchd quiet).
        XCTAssertTrue(script.contains("while kill -0 4242"))
        // Replaces the bundle with ditto (preserves the code seal).
        XCTAssertTrue(script.contains("rm -rf \"/Applications/LockKeeper.app\""))
        XCTAssertTrue(script.contains("ditto \"/var/folders/xx/T/lockkeeper-update-1/unpacked/LockKeeper.app\" \"/Applications/LockKeeper.app\""))
        // Strays quarantine defensively, then relaunches.
        XCTAssertTrue(script.contains("xattr -d com.apple.quarantine"))
        XCTAssertTrue(script.contains("open \"/Applications/LockKeeper.app\""))
        // Cleans up its own temp dir last.
        XCTAssertTrue(script.hasSuffix("rm -rf \"/var/folders/xx/T/lockkeeper-update-1\""))
    }
}
