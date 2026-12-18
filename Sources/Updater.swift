// Updater.swift — version display, release check and in-app self-update.
//
// Release channel: GitHub Releases carry no zip assets (uploads.github.com is
// blocked from the release host's network — see the release notes); the
// prebuilt zip lives in the jsvisa/homebrew-tap mirror at
// dist/LockKeeper-<version>.zip, the same file the Homebrew cask and
// scripts/install-release.sh download. "Check for updates" queries the
// releases/latest GitHub API and compares semantic versions.
//
// The in-app update mirrors install-release.sh: download the mirrored zip ->
// unzip -> verify the code seal and the version -> arm a detached relauncher
// script -> quit normally (exit 0 keeps the launchd agent quiet) -> the
// relauncher waits for the exit, replaces the bundle with ditto and reopens
// the app. A running executable keeps its inode, so replacing the bundle on
// disk after the process has left it is exactly what the installer script
// does; ditto preserves the code seal.

import AppKit
import Combine
import Foundation

// MARK: - Version parsing (pure logic — covered by UpdaterTests)

enum AppVersion {
    /// Only used when the executable runs without a bundle (`swift run`,
    /// tests, preview renders — no Info.plist to read). Keep in sync with
    /// Resources/Info.plist when bumping the release version.
    static let fallback = "1.4.2"

    /// CFBundleShortVersionString from the running bundle (bundled app), or
    /// the fallback constant for unbundled runs.
    static var current: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String) ?? fallback
    }

    /// Strips a leading v/V and normalizes to dotted integers padded to three
    /// segments ("v1.4" -> "1.4.0"); nil for anything else. The GitHub tags
    /// are "vX.Y.Z" but a bare "1.4" must still parse.
    static func normalized(_ raw: String) -> String? {
        let s = raw.hasPrefix("v") || raw.hasPrefix("V") ? String(raw.dropFirst()) : raw
        // omittingEmptySubsequences: false so "1..4" yields an empty part
        // (Int("") == nil) instead of silently parsing as "1.4".
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        var nums: [Int] = []
        for part in parts {
            guard let n = Int(part), n >= 0 else { return nil }
            nums.append(n)
        }
        while nums.count < 3 { nums.append(0) }
        return nums.map(String.init).joined(separator: ".")
    }

    /// -1 / 0 / 1 comparing dotted versions segment-wise (missing = 0);
    /// nil when either side is not a parseable version.
    static func compare(_ a: String, _ b: String) -> Int? {
        guard let lhs = normalized(a), let rhs = normalized(b) else { return nil }
        let l = lhs.split(separator: ".").map { Int($0)! }
        let r = rhs.split(separator: ".").map { Int($0)! }
        for i in 0..<3 where l[i] != r[i] {
            return l[i] < r[i] ? -1 : 1
        }
        return 0
    }

    /// True only when `candidate` parses and is strictly newer than `current`.
    /// An unparseable tag (renamed release, API garbage) never offers an
    /// update — a false negative costs one missed notice, a false positive
    /// would downgrade or brick the install.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        compare(candidate, current) == 1
    }
}

// MARK: - Updater

@MainActor
final class Updater: ObservableObject {
    /// False in preview renders and unit tests: no network, no subprocesses.
    /// (nonisolated: a process-wide flag toggled once by PreviewRenderer and
    /// the test suite, both single-threaded.)
    nonisolated(unsafe) static var networkingEnabled = true

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(latest: String)
        case downloading
        case installing
        case failed(Failure)
    }

    enum Failure: Error, Equatable {
        case network
        case malformed
        case badResponse(code: Int)
        case badTag(String)
        case notAppBundle
        case notWritable
        case downloadFailed
        case verifyFailed
        case versionMismatch
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var lastChecked: Date?

    private(set) var latestVersion: String?
    private(set) var releasePageURL: URL?

    private var checkTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?
    private var autoCheckDone = false

    nonisolated static let apiURL = URL(string: "https://api.github.com/repos/jsvisa/LockKeeper/releases/latest")!
    nonisolated static let releasesPageURL = URL(string: "https://github.com/jsvisa/LockKeeper/releases/latest")!

    /// The zip mirror: the same artifact the Homebrew cask and
    /// install-release.sh download (release assets cannot be uploaded from
    /// the release host's network).
    nonisolated static func zipURL(version: String) -> URL {
        URL(string: "https://github.com/jsvisa/homebrew-tap/raw/main/dist/LockKeeper-\(version).zip")!
    }

    // MARK: check

    /// Auto-check when the settings window opens: once per run, silent on
    /// failure (never nags; only a manual check surfaces errors).
    func autoCheckIfNeeded() {
        guard Self.networkingEnabled, !autoCheckDone, state == .idle else { return }
        autoCheckDone = true
        check(manual: false)
    }

    func check(manual: Bool = true) {
        guard installTask == nil else { return } // mid-install: don't fight the flow
        state = .checking
        Policy.debugLog("update check: querying releases/latest (\(manual ? "manual" : "auto"))")
        checkTask = Task { [weak self] in
            let outcome = await Self.fetchLatestRelease()
            guard let self else { return }
            switch outcome {
            case .success(let release):
                self.lastChecked = Date()
                Policy.debugLog("update check: latest tag \(release.tag)")
                if let v = AppVersion.normalized(release.tag),
                   AppVersion.isNewer(v, than: AppVersion.current) {
                    self.latestVersion = v
                    self.releasePageURL = release.pageURL.flatMap(URL.init(string:))
                        ?? Self.releasesPageURL
                    self.state = .available(latest: v)
                } else {
                    self.latestVersion = nil
                    self.releasePageURL = nil
                    self.state = .upToDate
                }
            case .failure(let failure):
                Policy.debugLog("update check failed: \(failure)")
                // An automatic background check stays quiet; a button click
                // explains itself.
                self.state = manual ? .failed(failure) : .idle
            }
        }
    }

    private nonisolated static func fetchLatestRelease()
        async -> Result<(tag: String, pageURL: String?), Failure> {
        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 15
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return .failure(.network) }
            guard http.statusCode == 200 else { return .failure(.badResponse(code: http.statusCode)) }
            struct Release: Decodable {
                let tagName: String
                let htmlURL: String?
                enum CodingKeys: String, CodingKey {
                    case tagName = "tag_name"
                    case htmlURL = "html_url"
                }
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard AppVersion.normalized(release.tagName) != nil else {
                return .failure(.badTag(release.tagName))
            }
            return .success((release.tagName, release.htmlURL))
        } catch is DecodingError {
            return .failure(.malformed)
        } catch {
            return .failure(.network)
        }
    }

    // MARK: install

    /// Downloads the new build, verifies it, replaces the running bundle and
    /// relaunches. Reuses the pieces the installer script trusts: the tap
    /// mirror, `unzip`, `codesign -v --strict`, `ditto`.
    func installUpdate() {
        guard case .available(let latest) = state, installTask == nil else { return }
        guard let destination = Self.installedBundleURL() else {
            state = .failed(.notAppBundle)
            return
        }
        guard Self.isWritable(destination) else {
            state = .failed(.notWritable)
            return
        }
        state = .downloading
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("lockkeeper-update-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        installTask = Task { [weak self] in
            let zip = await Self.downloadZip(version: latest, to: work)
            guard let self else { return } // settings closed mid-download: drop quietly
            guard case .success = zip else {
                self.finishInstall(.downloadFailed)
                return
            }
            self.state = .installing
            Policy.debugLog("update: downloaded v\(latest), verifying seal")
            self.continueInstall(work: work, destination: destination, latest: latest)
        }
    }

    /// Verify + swap, as a fresh Task so `[weak self]` is re-captured after
    /// the verify await: a settings window closed during it drops out quietly
    /// instead of quitting a deallocated updater.
    private func continueInstall(work: URL, destination: URL, latest: String) {
        installTask = Task { [weak self] in
            let staged = await Self.extractAndVerify(work: work, expectedVersion: latest)
            guard let self else { return }
            if case .failure(let failure) = staged {
                self.finishInstall(failure)
                return
            }
            guard case .success(let stagedApp) = staged else { return }
            // The relauncher is an orphaned child: it survives our exit,
            // waits for this pid to disappear, swaps the bundle and reopens.
            let pid = ProcessInfo.processInfo.processIdentifier
            guard Self.spawnRelauncher(work: work, stagedApp: stagedApp,
                                       destination: destination, pid: pid) else {
                self.finishInstall(.verifyFailed)
                return
            }
            Policy.debugLog("update: relauncher armed, quitting to install v\(latest)")
            NSApp.terminate(nil) // clean exit 0 -> launchd stays quiet
        }
    }

    private func finishInstall(_ failure: Failure) {
        installTask = nil
        state = .failed(failure)
    }

    /// The .app bundle this process runs from — nil for unbundled runs
    /// (swift run, tests), which cannot self-update.
    private nonisolated static func installedBundleURL() -> URL? {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app", Bundle.main.executableURL != nil else { return nil }
        return url
    }

    private nonisolated static func isWritable(_ bundleURL: URL) -> Bool {
        let fm = FileManager.default
        return fm.isWritableFile(atPath: bundleURL.path)
            && fm.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path)
    }

    private nonisolated static func downloadZip(version: String, to work: URL)
        async -> Result<Void, Failure> {
        var req = URLRequest(url: zipURL(version: version))
        req.timeoutInterval = 120
        do {
            let (fileURL, resp) = try await URLSession.shared.download(for: req)
            guard let http = resp as? HTTPURLResponse else { return .failure(.downloadFailed) }
            guard http.statusCode == 200 else { return .failure(.badResponse(code: http.statusCode)) }
            let dest = work.appendingPathComponent("LockKeeper.zip")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: fileURL, to: dest)
            return .success(())
        } catch {
            Policy.debugLog("update: zip download failed: \(error)")
            return .failure(.downloadFailed)
        }
    }

    /// Unzip + verify: the extracted bundle must carry an intact code seal
    /// and exactly the release version (guards against a stale mirror entry).
    private nonisolated static func extractAndVerify(work: URL, expectedVersion: String)
        async -> Result<URL, Failure> {
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        let zip = work.appendingPathComponent("LockKeeper.zip")
        guard runProcess("/usr/bin/unzip", ["-q", zip.path, "-d", unpacked.path]) else {
            return .failure(.verifyFailed)
        }
        let appURL = unpacked.appendingPathComponent("LockKeeper.app")
        guard let bundle = Bundle(url: appURL), bundle.executableURL != nil else {
            return .failure(.verifyFailed)
        }
        guard runProcess("/usr/bin/codesign", ["-v", "--strict", appURL.path]) else {
            Policy.debugLog("update: code seal invalid, aborting")
            return .failure(.verifyFailed)
        }
        let v = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        guard AppVersion.normalized(v ?? "") == AppVersion.normalized(expectedVersion) else {
            Policy.debugLog("update: mirror zip is v\(v ?? "?"), expected v\(expectedVersion)")
            return .failure(.versionMismatch)
        }
        return .success(appURL)
    }

    /// The relauncher script: waits for the app process to exit (a normal
    /// quit leaves the launchd agent quiet), replaces the bundle with ditto
    /// (preserves the seal, strips any stray quarantine) and reopens the
    /// freshly installed app. The whole script fits bash's first read, so
    /// deleting the work dir on the last line cannot truncate the interpreter.
    nonisolated static func relauncherScript(destination: String, stagedApp: String,
                                             work: String, pid: Int32) -> String {
        """
        #!/bin/bash
        # LockKeeper self-update relauncher (written by Updater.swift).
        while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done
        sleep 0.5
        if rm -rf "\(destination)" && ditto "\(stagedApp)" "\(destination)"; then
            xattr -d com.apple.quarantine "\(destination)" 2>/dev/null || true
            open "\(destination)"
        fi
        rm -rf "\(work)"
        """
    }

    private nonisolated static func spawnRelauncher(work: URL, stagedApp: URL,
                                                    destination: URL, pid: Int32) -> Bool {
        let scriptPath = work.appendingPathComponent("relaunch.sh")
        let script = relauncherScript(destination: destination.path,
                                      stagedApp: stagedApp.path,
                                      work: work.path, pid: pid)
        do {
            try script.write(to: scriptPath, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: scriptPath.path)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [scriptPath.path]
            // Detach: stdio closed so the orphan holds no pipes of ours.
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            return true
        } catch {
            Policy.debugLog("update: relauncher spawn failed: \(error)")
            return false
        }
    }

    private nonisolated static func runProcess(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            Policy.debugLog("update: run \(path) failed: \(error)")
            return false
        }
        p.waitUntilExit()
        let ok = p.terminationStatus == 0
        if !ok { Policy.debugLog("update: \(path) exit=\(p.terminationStatus)") }
        return ok
    }

    // MARK: install-channel hints

    /// True when a Caskroom receipt exists, i.e. Homebrew manages this copy
    /// and `brew upgrade --cask lockkeeper` is the native route. The in-app
    /// update still works (it replaces the bundle in place); the hint only
    /// tells the user the brew path exists.
    static var isHomebrewManaged: Bool {
        let fm = FileManager.default
        return ["/opt/homebrew/Caskroom/lockkeeper", "/usr/local/Caskroom/lockkeeper"]
            .contains { fm.fileExists(atPath: $0) }
    }
}
