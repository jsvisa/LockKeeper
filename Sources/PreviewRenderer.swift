// PreviewRenderer.swift — offscreen UI snapshot mode (`--render-previews`).
//
// Runs before the single-instance guard with an isolated InMemoryDefaults
// store per fixture (nothing touches the user's real defaults, the debug
// log, the screensaver, or caffeinate) and a mocked AppState. Views render
// through NSHostingView with an explicit aqua/darkAqua appearance at 2x, so
// native controls (Picker, Toggle, .formStyle(.grouped)) look exactly like
// the live runtime.

import AppKit
import SwiftUI

enum PreviewRenderer {
    static func run(outputDir: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: outputDir, withIntermediateDirectories: true)
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        // Never write to /tmp/lockkeeper.log — the user's real app uses it.
        Policy.logSink = { _ in }
        // Deterministic login-item toggle (the real machine's LaunchAgents
        // state must not leak into the snapshots).
        LoginItem.previewOverrideEnabled = true
        // No network or update flow from a snapshot render: the About row
        // stays in its "never checked" state.
        Updater.networkingEnabled = false

        // Popover: base, override, and edge-case variants.
        renderPopover(lang: true, dark: false, variant: .base,
                      to: "\(outputDir)/popover-zh-light.png")
        renderPopover(lang: true, dark: true, variant: .base,
                      to: "\(outputDir)/popover-zh-dark.png")
        renderPopover(lang: false, dark: false, variant: .base,
                      to: "\(outputDir)/popover-en-light.png")
        renderPopover(lang: false, dark: true, variant: .base,
                      to: "\(outputDir)/popover-en-dark.png")
        renderPopover(lang: true, dark: false, variant: .overrideActive,
                      to: "\(outputDir)/popover-override-zh-light.png")
        renderPopover(lang: false, dark: true, variant: .overrideActive,
                      to: "\(outputDir)/popover-override-en-dark.png")
        renderPopover(lang: true, dark: false, variant: .blockers,
                      to: "\(outputDir)/popover-blockers-zh-light.png")
        renderPopover(lang: false, dark: true, variant: .blockers,
                      to: "\(outputDir)/popover-blockers-en-dark.png")
        renderPopover(lang: false, dark: false, variant: .blockersSystemOnly,
                      to: "\(outputDir)/popover-blockers-system-en-light.png")
        renderPopover(lang: true, dark: false, variant: .scheduleOff,
                      to: "\(outputDir)/popover-schedule-off-zh-light.png")
        renderPopover(lang: false, dark: false, variant: .scheduleOff,
                      to: "\(outputDir)/popover-schedule-off-en-light.png")
        renderPopover(lang: true, dark: false, variant: .overrideOff,
                      to: "\(outputDir)/popover-override-off-zh-light.png")
        renderPopover(lang: false, dark: false, variant: .overrideOff,
                      to: "\(outputDir)/popover-override-off-en-light.png")

        // Settings window exactly as it opens (500×740 pt, top of scroll).
        renderSettingsWindow(lang: true, dark: false,
                             to: "\(outputDir)/settings-window-zh-light.png")
        renderSettingsWindow(lang: true, dark: true,
                             to: "\(outputDir)/settings-window-zh-dark.png")
        renderSettingsWindow(lang: false, dark: false,
                             to: "\(outputDir)/settings-window-en-light.png")
        renderSettingsWindow(lang: false, dark: true,
                             to: "\(outputDir)/settings-window-en-dark.png")

        // Full-page settings in both languages & appearances.
        renderSettings(lang: true, dark: false,
                       to: "\(outputDir)/settings-zh-light.png")
        renderSettings(lang: true, dark: true,
                       to: "\(outputDir)/settings-zh-dark.png")
        renderSettings(lang: false, dark: false,
                       to: "\(outputDir)/settings-en-light.png")
        renderSettings(lang: false, dark: true,
                       to: "\(outputDir)/settings-en-dark.png")

        // Menu bar strips with the real status-item look.
        renderMenuBarStrip(dark: true, to: "\(outputDir)/menubar-strip-dark.png")
        renderMenuBarStrip(dark: false, to: "\(outputDir)/menubar-strip-light.png")

        L10n.overrideLanguage = nil
        LoginItem.previewOverrideEnabled = nil
        Updater.networkingEnabled = true
        print("previews written to \(outputDir)")
    }

    // MARK: ephemeral fixtures

    /// Schedule defaults (20/5/10, day 06:00–23:00), keep-awake running with
    /// a timed 2h session — the everyday popover. Each fixture gets a FRESH
    /// InMemoryDefaults store, so cross-fixture leakage is impossible by
    /// construction. Timer expiries are anchored to the deterministic 14:30
    /// `previewNow`, so countdowns render "1h 58m" no matter when the
    /// script runs.
    private static func baseConfig() -> Config {
        let c = Config(defaults: InMemoryDefaults())
        c.enabled = true
        c.dayStartHour = 6
        c.dayEndHour = 23
        c.acIdleMinutes = 20
        c.batteryIdleMinutes = 5
        c.nightIdleMinutes = 10
        c.keepAwake = true
        c.keepAwakeDuration = .twoHours
        c.keepAwakeExpiresAt = previewNow().addingTimeInterval(118 * 60)
        c.showTimerInMenuBar = true
        return c
    }

    /// 2-minute temporary override active (2h preset), keep-awake paused on
    /// low battery (8%), and a macOS displaysleep shorter than every lock
    /// rule — overridden automatically, so the popover carries the quiet
    /// override note. The "weird but honest" popover state.
    private static func overrideConfig() -> Config {
        let c = baseConfig()
        c.overrideIdleMinutes = 2
        c.overrideDurationPreset = .twoHours
        c.overrideExpiresAt = previewNow().addingTimeInterval(118 * 60)
        return c
    }

    /// Which popover state to render.
    private enum PopoverVariant {
        case base          // everyday popover, keep-awake running
        case overrideActive // 2-min override + paused badge + display-sleep override note
        case scheduleOff   // schedule disabled (Enable toggle off)
        case overrideOff   // live never-lock override, Manual revert
        case blockers      // other apps keeping the display / system awake
        case blockersSystemOnly // only system-sleep holders (lock unaffected)
    }

    private static func renderPopover(lang: Bool, dark: Bool,
                                      variant: PopoverVariant, to path: String) {
        L10n.overrideLanguage = lang
        let config: Config
        let app: AppState
        switch variant {
        case .base:
            config = baseConfig()
            app = AppState(config: config)
            app.batteryPercent = nil
            app.caffeinateRunning = true
        case .overrideActive:
            config = overrideConfig()
            app = AppState(config: config)
            app.batteryPercent = 8
            app.pausedLowBattery = true
            app.caffeinateRunning = false
            app.displaySleepAC = 1
            app.displayOverrideState = .active // overridden automatically -> no warning strip
        case .scheduleOff:
            config = baseConfig()
            config.enabled = false
            app = AppState(config: config)
            app.batteryPercent = nil
            app.caffeinateRunning = true
        case .blockers:
            config = baseConfig()
            app = AppState(config: config)
            app.batteryPercent = nil
            app.caffeinateRunning = true
            let now = previewNow()
            app.sleepBlockers = [
                SleepBlocker(pid: 52548, holderPID: 52548, holderName: "Orca", canTerminate: true,
                             process: "Orca", kind: .display, reason: "Capturing",
                             since: now.addingTimeInterval(-7.5 * 3600), count: 2),
                SleepBlocker(pid: 4321, holderPID: 4321, holderName: "zoom.us", canTerminate: true,
                             process: "zoom.us", kind: .display,
                             reason: "Zoom meeting", since: now.addingTimeInterval(-42 * 60), count: 1),
                SleepBlocker(pid: 4000, holderPID: 9000, holderName: "caffeinate", canTerminate: true,
                             process: "Terminal", kind: .system,
                             reason: "caffeinate command-line tool",
                             since: now.addingTimeInterval(-29 * 3600), count: 1),
            ]
        case .blockersSystemOnly:
            config = baseConfig()
            app = AppState(config: config)
            app.batteryPercent = nil
            app.caffeinateRunning = true
            app.sleepBlockers = [
                SleepBlocker(pid: 52548, holderPID: 9000, holderName: "caffeinate", canTerminate: true,
                             process: "Orca", kind: .system,
                             reason: "caffeinate command-line tool",
                             since: previewNow().addingTimeInterval(-15 * 60), count: 1),
            ]
        case .overrideOff:
            config = baseConfig()
            config.overrideIdleMinutes = 0
            config.overrideDurationPreset = .manual
            config.overrideExpiresAt = nil // Manual: no countdown anywhere
            app = AppState(config: config)
            app.batteryPercent = nil
            app.caffeinateRunning = true
            // displaySleepAC stays nil: no display-sleep override note here.
        }
        app.previewNow = previewNow()
        app.onAC = true
        renderView(dark: dark, to: path) { PopoverView(app: app) }
    }

    /// Shared AppState fixture for both settings snapshots (full-page and
    /// window-framed): keep-awake on indefinitely, both guards enabled,
    /// a conflicting 5-min AC displaysleep, daytime on AC at the fixed
    /// 14:30 so the day-on-AC row shows the Active pill.
    private static func settingsFixture() -> AppState {
        let config = baseConfig()
        config.keepAwakeExpiresAt = nil
        config.keepAwakeDuration = .indefinite
        config.pauseWhenScreensOffOffline = true
        config.stopOnLowBattery = true
        config.lowBatteryThreshold = 10
        let app = AppState(config: config)
        app.previewNow = previewNow()
        app.onAC = true
        app.batteryPercent = nil
        app.caffeinateRunning = true
        app.displaySleepAC = 5 // overridden automatically by LockKeeper
        app.displaySleepBattery = nil
        app.displayOverrideState = .active
        return app
    }

    private static func renderSettings(lang: Bool, dark: Bool, to path: String) {
        L10n.overrideLanguage = lang
        renderView(dark: dark, to: path) { SettingsView(app: settingsFixture()) }
    }

    /// The settings window exactly as it opens: fixed 500×740 pt with the
    /// grouped form scrolled to the top.
    private static func renderSettingsWindow(lang: Bool, dark: Bool, to path: String) {
        L10n.overrideLanguage = lang
        renderViewFixed(size: NSSize(width: 500, height: 740), dark: dark, to: path) {
            SettingsView(app: settingsFixture())
        }
    }

    /// Fixed 14:30 so snapshots are deterministic: daytime AC rules active,
    /// needle inside the day span, regardless of when the script runs.
    private static func previewNow() -> Date {
        Calendar.current.date(bySettingHour: 14, minute: 30, second: 0, of: Date())!
    }

    // MARK: generic offscreen SwiftUI rendering

    /// Renders at an exact point size (no fitting) — used for the settings
    /// window snapshot, which is a fixed 500×740 frame with internal scroll.
    private static func renderViewFixed<V: View>(size: NSSize, dark: Bool, to path: String,
                                                 scale: CGFloat = 2,
                                                 @ViewBuilder makeView: () -> V) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: makeView())
        host.appearance = appearance
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = size
        host.cacheDisplay(in: NSRect(origin: .zero, size: size), to: rep)
        writePNG(rep, to: path)
    }

    /// Measures the view with a probe hosting view, then renders at `scale`
    /// via cacheDisplay with the requested appearance.
    private static func renderView<V: View>(dark: Bool, to path: String,
                                            scale: CGFloat = 2,
                                            @ViewBuilder makeView: () -> V) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let probe = NSHostingView(rootView: makeView())
        probe.appearance = appearance
        probe.layoutSubtreeIfNeeded()
        var size = probe.fittingSize
        if size.width < 1 || size.height < 1 {
            size = NSSize(width: 320, height: 420)
        }
        // A little bottom padding so grouped-form rows are never clipped.
        size.height += 2

        let host = NSHostingView(rootView: makeView())
        host.appearance = appearance
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * scale),
            pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = NSSize(width: size.width, height: size.height)
        // cacheDisplay maps points (rep.size) onto the 2x pixel grid itself.
        host.cacheDisplay(in: NSRect(origin: .zero, size: size), to: rep)
        writePNG(rep, to: path)
    }

    // MARK: menu bar strips

    /// Five realistic status-item segments covering the full 2-axis state
    /// matrix (schedule on/off × keep-awake off/active/paused), drawn on a
    /// real menu bar background:
    ///   locked-off +20m   schedule on, keep-awake off
    ///   locked-active +20m  caffeinate running, timer label neutral
    ///   locked-active +2m   override countdown, label amber (override axis)
    ///   unlocked-active +∞  locking never, caffeinate still running
    ///   locked-paused +20m  configured on but paused by the low-battery guard
    private static func renderMenuBarStrip(dark: Bool, to path: String) {
        let barHeight: CGFloat = 24
        let scale: CGFloat = 2
        let segmentWidth: CGFloat = 118
        let count: CGFloat = 7
        let width = segmentWidth * count

        let suffix = dark ? "" : "-light"
        let segments: [(glyph: String, label: String, amber: Bool, badge: BlockerBadge?)] = [
            (glyph: "menubar-icon-locked-off" + suffix, label: "20m", amber: false, badge: nil),
            (glyph: "menubar-icon-locked-active" + suffix, label: "20m", amber: false, badge: nil),
            (glyph: "menubar-icon-locked-active" + suffix, label: "2m", amber: true, badge: nil),
            (glyph: "menubar-icon-unlocked-active" + suffix, label: "∞", amber: false, badge: nil),
            (glyph: "menubar-icon-locked-paused" + suffix, label: "20m", amber: false, badge: nil),
            // Another app keeps the display lit (amber dot on the glyph).
            (glyph: "menubar-icon-locked-active" + suffix, label: "20m", amber: false, badge: .display),
            // Only a system-sleep holder (e.g. a script's caffeinate): grey dot.
            (glyph: "menubar-icon-locked-active" + suffix, label: "20m", amber: false, badge: .system),
        ]

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(width * scale),
            pixelsHigh: Int(barHeight * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .calibratedRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return }
        rep.size = NSSize(width: width, height: barHeight)

        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current = ctx
        if let ctx {
            let cg = ctx.cgContext
            let barColor = dark
                ? CGColor(srgbRed: 0x23 / 255.0, green: 0x27 / 255.0, blue: 0x32 / 255.0, alpha: 1)
                : CGColor(srgbRed: 0xE8 / 255.0, green: 0xEA / 255.0, blue: 0xF0 / 255.0, alpha: 1)
            cg.setFillColor(barColor)
            cg.fill(CGRect(x: 0, y: 0, width: width, height: barHeight))

            let textColor = dark
                ? NSColor.white.withAlphaComponent(0.92)
                : NSColor.black.withAlphaComponent(0.88)
            let amberColor = dark
                ? NSColor(srgbRed: 0.98, green: 0.72, blue: 0.24, alpha: 1)
                : NSColor(srgbRed: 0.82, green: 0.44, blue: 0.02, alpha: 1)

            for (i, segment) in segments.enumerated() {
                let originX = CGFloat(i) * segmentWidth
                // Icon vertically centered at 18x18 pt, like the status item.
                if let img = Bundle.main.image(forResource: NSImage.Name(segment.glyph)) {
                    img.isTemplate = false
                    img.size = NSSize(width: 18, height: 18)
                    let iconRect = CGRect(x: originX + 14, y: (barHeight - 18) / 2,
                                          width: 18, height: 18)
                    (segment.badge.map { AppDelegate.badged(img, dark: dark, kind: $0) } ?? img).draw(in: iconRect)
                }
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: segment.amber ? amberColor : textColor,
                ]
                let text = NSAttributedString(string: " " + segment.label, attributes: attrs)
                let ts = text.size()
                let ty = (barHeight - ts.height) / 2 + 1
                text.draw(at: NSPoint(x: originX + 14 + 18 + 2, y: ty))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        writePNG(rep, to: path)
    }

    private static func writePNG(_ rep: NSBitmapImageRep, to path: String) {
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("wrote \(path)")
        } catch {
            print("failed to write \(path): \(error)")
        }
    }
}
