// LoginItem.swift — Start at Login (launchd agent)
//
// The toggle installs/removes a per-user launchd agent in ~/Library/LaunchAgents.
// Using launchd (rather than SMAppService) keeps one mechanism for both login
// start and crash auto-restart (KeepAlive SuccessfulExit=false; a normal quit
// stays quit), and works without a Developer ID signing.

import Darwin
import Foundation

enum LoginItem {
    static let label = "local.lockkeeper"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func install() {
        guard let exe = Bundle.main.executableURL else { return }
        let agents = plistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)

        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe.path],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "Comment": "LockKeeper menubar app: idle-lock scheduler + keep-awake toggle.",
        ]
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0) else { return }
        do {
            try data.write(to: plistURL)
        } catch {
            Policy.debugLog("write LaunchAgents plist failed: \(error)")
            return
        }
        launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
    }

    static func uninstall() {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// When set (preview renderer only), returned by `isEnabled()` instead of
    /// probing the real LaunchAgents directory, so offscreen snapshots do not
    /// depend on the host machine's login-item state.
    static var previewOverrideEnabled: Bool?

    /// True when the agent is loaded or its plist is in place.
    static func isEnabled() -> Bool {
        if let previewOverrideEnabled { return previewOverrideEnabled }
        return FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// launchctl exit status; output goes to the debug log on failure.
    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(),
                             encoding: .utf8) ?? ""
            // "already bootstrapped" is fine when idempotently installing.
            if !msg.contains("already bootstrapped") {
                Policy.debugLog("launchctl \(args.first ?? ""): exit \(p.terminationStatus) \(msg)")
            }
        }
        return p.terminationStatus
    }
}
