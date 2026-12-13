// main.swift — LockKeeper entry point.
//
// Menubar tool: schedules the screensaver idle-lock policy (day/night and
// power-source aware, with a 1-click temporary override) and offers a
// keep-awake toggle (KYA-style) so background work keeps running while the
// screen still locks on schedule.
//
// CLI modes:
//   --render-previews <dir>  render offscreen UI snapshots (zh/en, light/dark)
//                            with an isolated ephemeral config, then exit
//   --show-settings          open the settings window at startup (handled
//                            by AppDelegate.applicationDidFinishLaunching)
//
// UI strings are bilingual (zh / en), following the system language.

import AppKit

// Preview rendering happens BEFORE the single-instance guard: it must work
// even while the user's real LockKeeper is running, and it never touches
// user defaults, the screensaver, or caffeinate.
if let idx = CommandLine.arguments.firstIndex(of: "--render-previews"),
   idx + 1 < CommandLine.arguments.count {
    PreviewRenderer.run(outputDir: CommandLine.arguments[idx + 1])
    exit(0)
}

// Single-instance guard: when a second copy starts (e.g. the user opens the
// app manually while the launchd agent already launched it), activate the
// running one and exit cleanly — exit code 0 keeps launchd from restarting us.
let me = NSRunningApplication.current
let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.lockkeeper")
    .filter { $0 != me && !$0.isTerminated }
if let other = running.first {
    other.activate()
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
