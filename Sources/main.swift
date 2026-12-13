// main.swift — LockKeeper
// Menubar tool: schedules the screensaver idle-lock policy and offers a
// keep-awake toggle (KYA-style).
//
// Policy:
//   daytime (dayStartHour ..< dayEndHour) on AC     -> lock after acIdleMinutes
//   daytime on battery                              -> lock after batteryIdleMinutes
//   otherwise (night)                               -> lock after nightIdleMinutes
//   scheduling disabled                             -> never auto-lock (idleTime 0)
//
// It writes com.apple.screensaver idleTime (per-host) every 30 s when the
// desired value changes, so no separate launchd enforcer is needed.
//
// UI strings are bilingual (zh / en), following the system language.
// Launch with --show-settings to open the settings window at startup
// (used for UI verification).

import AppKit
import SwiftUI
import Combine
import Network

// MARK: - Localization (zh / en, follows system language)

enum L10n {
    static let isZh: Bool = {
        for lang in Locale.preferredLanguages {
            if lang.hasPrefix("zh") { return true }
            if lang.hasPrefix("en") { return false }
        }
        return false
    }()

    static func t(_ zh: String, _ en: String) -> String {
        isZh ? zh : en
    }
}

// MARK: - Config (persisted in the com.lockkeeper defaults domain)

final class Config: ObservableObject {
    static let shared = Config()

    // First-run defaults: owner's standard schedule. Steppers edit the
    // schedule values directly; there is no separate template concept.
    static let presetDayStartHour = 6
    static let presetDayEndHour = 23
    static let presetACIdleMinutes = 20
    static let presetBatteryIdleMinutes = 5
    static let presetNightIdleMinutes = 10
    static let presetLowBatteryThreshold = 10

    @Published var enabled: Bool { didSet { ud.set(enabled, forKey: "enabled") } }
    @Published var keepAwake: Bool { didSet { ud.set(keepAwake, forKey: "keepAwake") } }
    // Pause keep-awake while the screens are asleep AND the network is
    // unreachable, so the Mac can actually idle-sleep when the owner is away.
    @Published var pauseWhenScreensOffOffline: Bool {
        didSet { ud.set(pauseWhenScreensOffOffline, forKey: "pauseWhenScreensOffOffline") }
    }
    // Pause keep-awake while running on battery at or below the threshold
    // (KYA's "battery override"), so a forgotten keep-awake cannot drain
    // the battery flat.
    @Published var stopOnLowBattery: Bool {
        didSet { ud.set(stopOnLowBattery, forKey: "stopOnLowBattery") }
    }
    @Published var lowBatteryThreshold: Int {
        didSet { ud.set(lowBatteryThreshold, forKey: "lowBatteryThreshold") }
    }
    @Published var dayStartHour: Int { didSet { ud.set(dayStartHour, forKey: "dayStartHour") } }
    @Published var dayEndHour: Int { didSet { ud.set(dayEndHour, forKey: "dayEndHour") } }
    @Published var acIdleMinutes: Int { didSet { ud.set(acIdleMinutes, forKey: "acIdleMinutes") } }
    @Published var batteryIdleMinutes: Int { didSet { ud.set(batteryIdleMinutes, forKey: "batteryIdleMinutes") } }
    @Published var nightIdleMinutes: Int { didSet { ud.set(nightIdleMinutes, forKey: "nightIdleMinutes") } }

    private let ud = UserDefaults.standard

    private init() {
        ud.register(defaults: [
            "enabled": true,
            "keepAwake": false,
            "pauseWhenScreensOffOffline": false,
            "stopOnLowBattery": true,
            "lowBatteryThreshold": Self.presetLowBatteryThreshold,
            "dayStartHour": Self.presetDayStartHour,
            "dayEndHour": Self.presetDayEndHour,
            "acIdleMinutes": Self.presetACIdleMinutes,
            "batteryIdleMinutes": Self.presetBatteryIdleMinutes,
            "nightIdleMinutes": Self.presetNightIdleMinutes,
        ])
        // Property observers do not fire during init, so no redundant writes.
        enabled = ud.bool(forKey: "enabled")
        keepAwake = ud.bool(forKey: "keepAwake")
        pauseWhenScreensOffOffline = ud.bool(forKey: "pauseWhenScreensOffOffline")
        stopOnLowBattery = ud.bool(forKey: "stopOnLowBattery")
        lowBatteryThreshold = ud.integer(forKey: "lowBatteryThreshold")
        dayStartHour = ud.integer(forKey: "dayStartHour")
        dayEndHour = ud.integer(forKey: "dayEndHour")
        acIdleMinutes = ud.integer(forKey: "acIdleMinutes")
        batteryIdleMinutes = ud.integer(forKey: "batteryIdleMinutes")
        nightIdleMinutes = ud.integer(forKey: "nightIdleMinutes")
    }
}

// MARK: - Policy (pure logic + shell helpers)

enum Policy {
    static func isDaytime(_ c: Config, date: Date = Date()) -> Bool {
        let h = Calendar.current.component(.hour, from: date)
        let s = c.dayStartHour, e = c.dayEndHour
        // Supports a wrapped window (start > end), e.g. 22:00-06:00.
        return s <= e ? (h >= s && h < e) : (h >= s || h < e)
    }

    // pmset moved from /usr/sbin to /usr/bin on newer macOS; resolve once.
    private static let pmsetPath: String? = ["/usr/bin/pmset", "/usr/sbin/pmset"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Power source and internal battery charge from one `pmset -g batt` call.
    static func readPower() -> (onAC: Bool, batteryPercent: Int?) {
        guard let path = pmsetPath else {
            debugLog("no usable pmset binary found")
            return (false, nil)
        }
        return parseBatt(runCmd(path, ["-g", "batt"]))
    }

    static func onAC() -> Bool {
        readPower().onAC
    }

    /// Parses `pmset -g batt` output (pure, so tests can feed fixtures):
    ///
    ///     Now drawing from 'Battery Power'
    ///      -InternalBattery-0 (id=1234)	92%; discharging; 4:02 remaining present: true
    ///
    /// onAC follows the "Now drawing from" line. batteryPercent is the
    /// internal battery's charge, nil when the Mac has no internal battery
    /// (desktops print no such line; a UPS line is deliberately ignored).
    static func parseBatt(_ output: String) -> (onAC: Bool, batteryPercent: Int?) {
        let onAC = output.contains("AC Power")
        var percent: Int?
        for line in output.split(whereSeparator: \.isNewline)
        where line.contains("InternalBattery") {
            if let r = line.range(of: #"\d{1,3}%"#, options: .regularExpression) {
                percent = Int(line[r].dropLast())
                break
            }
        }
        return (onAC, percent)
    }

    static func idleSeconds(_ c: Config, date: Date = Date()) -> Int {
        idleSeconds(c, onAC: onAC(), date: date)
    }

    // Pure core (no shell-outs) so tests can cover the scheduling matrix.
    static func idleSeconds(_ c: Config, onAC: Bool, date: Date) -> Int {
        guard c.enabled else { return 0 }
        if isDaytime(c, date: date) {
            return (onAC ? c.acIdleMinutes : c.batteryIdleMinutes) * 60
        }
        return c.nightIdleMinutes * 60
    }

    // Low-battery pause (pure): only on battery power with a known internal
    // battery charge at or below the threshold. On AC, or on a Mac without a
    // battery, it never pauses.
    static func lowBatteryPause(onAC: Bool, batteryPercent: Int?,
                                stopOnLowBattery: Bool, lowBatteryThreshold: Int) -> Bool {
        guard stopOnLowBattery, !onAC, let pct = batteryPercent else { return false }
        return pct <= lowBatteryThreshold
    }

    // Keep-awake pause decision (pure, no observers): caffeinate must not run
    // while the screens are asleep AND the network is unreachable, when that
    // pause option is on, nor on battery at or below the low-battery
    // threshold, when that option is on. Any other combination keeps it
    // running, and both options only ever narrow keep-awake (never enable it
    // on their own).
    static func shouldRunCaffeinate(keepAwake: Bool,
                                    pauseWhenScreensOffOffline: Bool,
                                    screensAsleep: Bool,
                                    networkUp: Bool,
                                    onAC: Bool,
                                    batteryPercent: Int?,
                                    stopOnLowBattery: Bool,
                                    lowBatteryThreshold: Int) -> Bool {
        guard keepAwake else { return false }
        if lowBatteryPause(onAC: onAC, batteryPercent: batteryPercent,
                           stopOnLowBattery: stopOnLowBattery,
                           lowBatteryThreshold: lowBatteryThreshold) {
            return false
        }
        guard pauseWhenScreensOffOffline else { return true }
        return !(screensAsleep && !networkUp)
    }

    static func readCurrentIdleSeconds() -> Int {
        let s = runCmd("/usr/bin/defaults",
                       ["-currentHost", "read", "com.apple.screensaver", "idleTime"])
        guard let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return -1 }
        return v
    }

    @discardableResult
    static func writeIdleSeconds(_ sec: Int) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["-currentHost", "write", "com.apple.screensaver",
                       "idleTime", "-int", String(sec)]
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private static func runCmd(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
        } catch {
            Self.debugLog("runCmd(\(path)) failed: \(error)")
            return ""
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            Self.debugLog("runCmd(\(path)) exit=\(p.terminationStatus)")
        }
        return out
    }

    static func debugLog(_ s: String) {
        let line = "\(Date()) \(s)\n"
        guard let d = line.data(using: .utf8) else { return }
        let path = "/tmp/lockkeeper.log"
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            fh.write(d)
        } else {
            try? d.write(to: URL(fileURLWithPath: path))
        }
    }
}

// MARK: - Start at Login (launchd agent)
//
// The toggle installs/removes a per-user launchd agent in ~/Library/LaunchAgents.
// Using launchd (rather than SMAppService) keeps one mechanism for both login
// start and crash auto-restart (KeepAlive SuccessfulExit=false; a normal quit
// stays quit), and works without a Developer ID signing.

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

    /// True when the agent is loaded or its plist is in place.
    static func isEnabled() -> Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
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

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static var shared: AppDelegate?
    let config = Config.shared

    var statusItem: NSStatusItem?
    let menu = NSMenu()
    var statusLine: NSMenuItem?
    var scheduleToggleItem: NSMenuItem?
    var keepAwakeItem: NSMenuItem?
    var lowBatteryItem: NSMenuItem?
    // True while keep-awake is configured on but paused by the low-battery
    // clause; shown in the menu so the checkmark is not misread.
    var pausedForLowBattery = false
    var lastKeepAwakeDecision = ""
    var settingsWindow: NSWindow?
    var lastWritten = -1
    var tickTimer: Timer?
    var keepAwakeProcess: Process?
    // State feeding the keep-awake pause decision (screens sleep/wake via
    // NSWorkspace, network reachability via NWPathMonitor).
    var screensAsleep = false
    var networkUp = true
    var networkMonitor: NWPathMonitor?
    var workspaceObservers = [NSObjectProtocol]()
    var appearanceObservation: NSKeyValueObservation?
    var buttonAppearanceObservation: NSKeyValueObservation?
    var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        menu.delegate = self
        rebuildMenu()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = menu
        item.button?.toolTip = "LockKeeper"
        statusItem = item
        updateIcon()

        lastWritten = Policy.readCurrentIdleSeconds()
        applyPolicy()
        syncKeepAwake()

        // One pmset read per tick feeds both the lock schedule and the
        // low-battery keep-awake pause; syncKeepAwake is idempotent, so the
        // tick also resumes keep-awake once the Mac is plugged in or charged
        // past the threshold.
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            let power = Policy.readPower()
            self?.applyPolicy(onAC: power.onAC)
            self?.syncKeepAwake(power: power)
        }

        // Settings changes converge onto the system within ~250 ms.
        config.objectWillChange
            .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncKeepAwake()
                self?.applyPolicy()
                self?.updateIcon()
            }
            .store(in: &cancellables)

        // Swap glyph palettes when the menu bar appearance changes. Observe
        // the status item button itself (wallpaper tinting can give the bar a
        // dark appearance even when NSApp stays in light mode, and the button's
        // appearance often settles only after it attaches to the status bar).
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: []) {
            [weak self] _, _ in
            DispatchQueue.main.async { self?.updateIcon() }
        }
        buttonAppearanceObservation = item.button?.observe(\.effectiveAppearance, options: []) {
            [weak self] _, _ in
            DispatchQueue.main.async { self?.updateIcon() }
        }
        DispatchQueue.main.async { [weak self] in self?.updateIcon() }

        observeScreensAndWake()

        if CommandLine.arguments.contains("--show-settings") {
            DispatchQueue.main.async { [weak self] in
                self?.showSettings()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers.removeAll()
        networkMonitor?.cancel()
        networkMonitor = nil
        setKeepAwake(false)
        return .terminateNow
    }

    // MARK: keep-awake pause (screens sleep/wake + network reachability)

    // Screens asleep/awake and system wake events re-drive the keep-awake
    // decision. System wake re-syncs without touching the screens flag: in
    // clamshell (lid closed) the system can wake while the display stays off,
    // and the screensDidWake notification still arrives for real wakeups.
    private func observeScreensAndWake() {
        let center = NSWorkspace.shared.notificationCenter
        let sleep = center.addObserver(
            forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.setScreens(asleep: true) }
        let wake = center.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.setScreens(asleep: false) }
        // Session wake: fired for this user's session when the system wakes,
        // so a caffeinate that died during sleep gets respawned on re-sync.
        let systemWake = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.syncKeepAwake() }
        workspaceObservers = [sleep, wake, systemWake]
    }

    private func setScreens(asleep: Bool) {
        guard screensAsleep != asleep else { return }
        screensAsleep = asleep
        Policy.debugLog("screens \(asleep ? "asleep" : "awake")")
        syncKeepAwake()
    }

    // The path monitor runs only while the pause option is on; off, it is
    // canceled so the app stays lean.
    private func updateNetworkMonitor() {
        if config.pauseWhenScreensOffOffline {
            guard networkMonitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let up = path.status == .satisfied
                DispatchQueue.main.async { self?.setNetworkUp(up) }
            }
            monitor.start(queue: DispatchQueue(label: "local.lockkeeper.pathmonitor"))
            networkMonitor = monitor
            Policy.debugLog("network monitor started")
        } else {
            if networkMonitor != nil {
                networkMonitor?.cancel()
                networkMonitor = nil
                Policy.debugLog("network monitor stopped")
            }
            // Reset while the monitor is not running: the decision ignores
            // networkUp when the option is off, so the placeholder is safe.
            networkUp = true
        }
    }

    private func setNetworkUp(_ up: Bool) {
        guard networkUp != up else { return }
        networkUp = up
        Policy.debugLog("network \(up ? "up" : "down")")
        syncKeepAwake()
    }

    // MARK: menu

    func rebuildMenu() {
        menu.removeAllItems()

        let line = NSMenuItem(title: statusText(), action: nil, keyEquivalent: "")
        line.isEnabled = false
        statusLine = line
        menu.addItem(line)

        let schedule = NSMenuItem(
            title: L10n.t("启用自动锁屏调度", "Enable auto-lock schedule"),
            action: #selector(toggleSchedule), keyEquivalent: "")
        schedule.target = self
        schedule.state = config.enabled ? .on : .off
        scheduleToggleItem = schedule
        menu.addItem(schedule)

        menu.addItem(.separator())

        let awake = NSMenuItem(
            title: L10n.t("保持唤醒（系统不睡）", "Keep awake (no system sleep)"),
            action: #selector(toggleKeepAwake), keyEquivalent: "")
        awake.target = self
        awake.state = config.keepAwake ? .on : .off
        keepAwakeItem = awake
        menu.addItem(awake)

        let lowBattery = NSMenuItem(
            title: L10n.t("低电量，防睡眠已暂停", "Low battery — keep-awake paused"),
            action: nil, keyEquivalent: "")
        lowBattery.isEnabled = false
        lowBattery.isHidden = !pausedForLowBattery
        lowBatteryItem = lowBattery
        menu.addItem(lowBattery)

        menu.addItem(.separator())

        let settings = NSMenuItem(
            title: L10n.t("设置…", "Settings…"),
            action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(NSMenuItem(
            title: L10n.t("退出 LockKeeper", "Quit LockKeeper"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        statusLine?.title = statusText()
        scheduleToggleItem?.state = config.enabled ? .on : .off
        keepAwakeItem?.state = config.keepAwake ? .on : .off
        lowBatteryItem?.isHidden = !pausedForLowBattery
        updateIcon()
    }

    func statusText() -> String {
        let mins = Policy.idleSeconds(config) / 60
        guard config.enabled else {
            return L10n.t("调度已暂停：不会自动锁屏", "Scheduling paused: no auto-lock")
        }
        if Policy.isDaytime(config) {
            let pw = Policy.onAC() ? L10n.t("电源", "AC") : L10n.t("电池", "Battery")
            return L10n.t("白天 · \(pw) → 闲置 \(mins) 分钟后锁屏",
                          "Day · \(pw) → lock after \(mins) min idle")
        }
        return L10n.t("夜间 → 闲置 \(mins) 分钟后锁屏",
                      "Night → lock after \(mins) min idle")
    }

    // Menu bar glyphs rendered by scripts/make_icon.swift, shipped in the
    // bundle as colored (non-template) images: glacier-cyan dial accent +
    // neutral structure, one palette per menu bar appearance.
    private static let glyphsDark: [String: NSImage] = [
        "menubar-icon": loadGlyph("menubar-icon"),
        "menubar-icon-fill": loadGlyph("menubar-icon-fill"),
        "menubar-icon-off": loadGlyph("menubar-icon-off"),
        "menubar-icon-fill-off": loadGlyph("menubar-icon-fill-off"),
    ].compactMapValues { $0 }
    private static let glyphsLight: [String: NSImage] = [
        "menubar-icon": loadGlyph("menubar-icon-light"),
        "menubar-icon-fill": loadGlyph("menubar-icon-fill-light"),
        "menubar-icon-off": loadGlyph("menubar-icon-off-light"),
        "menubar-icon-fill-off": loadGlyph("menubar-icon-fill-off-light"),
    ].compactMapValues { $0 }

    private static func loadGlyph(_ name: String) -> NSImage? {
        guard let img = Bundle.main.image(forResource: NSImage.Name(name)) else { return nil }
        img.isTemplate = false
        img.size = NSSize(width: 18, height: 18)
        return img
    }

    // Glyph resource for a state, pure so tests can cover it. The slashed
    // variant communicates "scheduling off" at a glance; the fill variant
    // communicates keep-awake on (priority below the slash).
    static func glyphResourceName(enabled: Bool, keepAwake: Bool) -> String {
        switch (enabled, keepAwake) {
        case (true, false): return "menubar-icon"
        case (true, true): return "menubar-icon-fill"
        case (false, false): return "menubar-icon-off"
        case (false, true): return "menubar-icon-fill-off"
        }
    }

    private func fallbackSymbol(enabled: Bool) -> NSImage? {
        let name = enabled ? "lock.display" : "lock.open.display"
        return NSImage(systemSymbolName: name, accessibilityDescription: "LockKeeper")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
    }

    func updateIcon() {
        let name = Self.glyphResourceName(enabled: config.enabled, keepAwake: config.keepAwake)
        // Colored glyphs carry their own palette, so pick the set that
        // matches the menu bar appearance.
        let set = isDarkBar ? Self.glyphsDark : Self.glyphsLight
        statusItem?.button?.image = set[name]
            ?? Self.glyphsDark[name]
            ?? Self.glyphsLight[name]
            ?? fallbackSymbol(enabled: config.enabled)
    }

    // The status item button's appearance follows the menu bar, so it is the
    // right source for palette switching (wallpaper tinting can make the bar
    // dark even while the system is in light mode).
    private var isDarkBar: Bool {
        let appearance = statusItem?.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: actions

    @objc func toggleSchedule() {
        config.enabled.toggle()
    }

    @objc func toggleKeepAwake() {
        config.keepAwake.toggle()
    }

    @objc func showSettings() {
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 100),
                         styleMask: [.titled, .closable],
                         backing: .buffered,
                         defer: false)
        w.title = L10n.t("LockKeeper 设置", "LockKeeper Settings")
        w.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: SettingsView())
        host.sizingOptions = .preferredContentSize
        w.contentViewController = host
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = w
    }

    func windowWillClose(_ notification: Notification) {
        settingsWindow = nil
    }

    // MARK: enforcement

    func applyPolicy(onAC: Bool? = nil) {
        let desired = onAC.map { Policy.idleSeconds(config, onAC: $0, date: Date()) }
            ?? Policy.idleSeconds(config)
        if desired != lastWritten {
            let ok = Policy.writeIdleSeconds(desired)
            Policy.debugLog("write idleTime \(lastWritten) -> \(desired): \(ok ? "ok" : "FAILED")")
            if ok { lastWritten = desired }
        }
    }

    func syncKeepAwake(power: (onAC: Bool, batteryPercent: Int?)? = nil) {
        updateNetworkMonitor()
        let power = power ?? Policy.readPower()
        let shouldRun = Policy.shouldRunCaffeinate(
            keepAwake: config.keepAwake,
            pauseWhenScreensOffOffline: config.pauseWhenScreensOffOffline,
            screensAsleep: screensAsleep,
            networkUp: networkUp,
            onAC: power.onAC,
            batteryPercent: power.batteryPercent,
            stopOnLowBattery: config.stopOnLowBattery,
            lowBatteryThreshold: config.lowBatteryThreshold)
        pausedForLowBattery = config.keepAwake && Policy.lowBatteryPause(
            onAC: power.onAC, batteryPercent: power.batteryPercent,
            stopOnLowBattery: config.stopOnLowBattery,
            lowBatteryThreshold: config.lowBatteryThreshold)
        let battDesc = power.batteryPercent.map { "\($0)%" } ?? "none"
        let decision = "keep-awake decision: keepAwake=\(config.keepAwake) "
            + "pauseOpt=\(config.pauseWhenScreensOffOffline) "
            + "screensAsleep=\(screensAsleep) networkUp=\(networkUp) "
            + "onAC=\(power.onAC) battery=\(battDesc) "
            + "lowBattOpt=\(config.stopOnLowBattery) threshold=\(config.lowBatteryThreshold)% "
            + "-> \(shouldRun ? "run" : "paused")"
        // The 30 s tick re-evaluates constantly: log only when the inputs
        // or the outcome change, so the debug log stays readable.
        if decision != lastKeepAwakeDecision {
            Policy.debugLog(decision)
            lastKeepAwakeDecision = decision
        }
        setKeepAwake(shouldRun)
    }

    func setKeepAwake(_ on: Bool) {
        if on {
            // A stale handle (caffeinate killed while paused, or it died
            // during a system sleep) must not block respawning via the
            // running-check below: drop it and spawn a fresh caffeinate.
            if let p = keepAwakeProcess {
                if p.isRunning { return }
                keepAwakeProcess = nil
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
            // -i: prevent idle *system* sleep so background work and the
            //     network keep running. Deliberately no -d: on macOS 27+ a
            //     PreventUserIdleDisplaySleep assertion suppresses the
            //     screen saver too, so the idle lock would never fire.
            // -w: exit when LockKeeper exits (crash-safe, no orphan process)
            p.arguments = ["-i", "-w",
                           String(ProcessInfo.processInfo.processIdentifier)]
            do {
                try p.run()
                keepAwakeProcess = p
                Policy.debugLog("caffeinate spawned (pid \(p.processIdentifier))")
            } catch {
                Policy.debugLog("caffeinate spawn failed: \(error)")
            }
        } else {
            if let p = keepAwakeProcess {
                p.terminate()
                Policy.debugLog("caffeinate terminated (pid \(p.processIdentifier))")
            }
            keepAwakeProcess = nil
        }
        updateIcon()
    }
}

// MARK: - Settings window (SwiftUI)

struct SettingsView: View {
    @ObservedObject var c = Config.shared
    @State private var startAtLogin = LoginItem.isEnabled()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(L10n.t("启用自动锁屏调度", "Enable auto-lock schedule"), isOn: $c.enabled)

            Text(L10n.t("时段（其余时间算夜间）", "Active hours (outside = night)"))
                .font(.callout)
                .foregroundStyle(.secondary)
            row(L10n.t("白天开始", "Day starts")) {
                hourStepper(value: $c.dayStartHour)
            }
            row(L10n.t("白天结束", "Day ends")) {
                hourStepper(value: $c.dayEndHour)
            }

            Text(L10n.t("闲置多久后锁屏", "Lock after idle for"))
                .font(.callout)
                .foregroundStyle(.secondary)
            row(L10n.t("白天 · 接电源", "Day · on power")) {
                minuteStepper(value: $c.acIdleMinutes)
            }
            row(L10n.t("白天 · 电池", "Day · on battery")) {
                minuteStepper(value: $c.batteryIdleMinutes)
            }
            row(L10n.t("夜间", "Night")) {
                minuteStepper(value: $c.nightIdleMinutes)
            }

            Divider()

            Toggle(L10n.t("保持唤醒（系统不睡，屏幕照常锁屏）",
                          "Keep awake (system stays awake; screen still locks)"),
                   isOn: $c.keepAwake)

            Toggle(L10n.t("息屏且断网时暂停防睡眠",
                          "Pause keep-awake when display is off and offline"),
                   isOn: $c.pauseWhenScreensOffOffline)
            Text(L10n.t("仅当「保持唤醒」开启时生效：息屏且断网时暂停防睡眠进程，让 Mac 正常睡眠；屏幕唤醒或网络恢复后自动继续。",
                        "Only applies while Keep awake is on: pauses it while the display is asleep and the network is unreachable, so the Mac can actually sleep; resumes when either condition lifts."))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Toggle(L10n.t("低电量时暂停防睡眠", "Pause keep-awake on low battery"),
                   isOn: $c.stopOnLowBattery)
            if c.stopOnLowBattery {
                row(L10n.t("电量阈值", "Battery threshold")) {
                    Stepper(value: $c.lowBatteryThreshold, in: 5...50) {
                        Text(L10n.t("≤ \(c.lowBatteryThreshold)% 时暂停", "≤ \(c.lowBatteryThreshold)%"))
                            .frame(width: 84, alignment: .trailing)
                            .monospacedDigit()
                    }
                }
            }
            Text(L10n.t("仅使用电池且电量 ≤ 阈值时暂停防睡眠，接通电源或电量回升后自动恢复。",
                        "Pauses keep-awake while running on battery at or below the threshold; resumes automatically once plugged in or charged above it."))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Toggle(L10n.t("登录时启动", "Start at Login"), isOn: $startAtLogin)
                .onChange(of: startAtLogin) { on in
                    if on { LoginItem.install() } else { LoginItem.uninstall() }
                    startAtLogin = LoginItem.isEnabled()
                }
            Text(L10n.t("开机自动启动，崩溃后自动重启（launchd）；正常退出后不重启。",
                        "Launches at login and auto-restarts after a crash (launchd). A normal quit stays quit."))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(L10n.t("手动锁屏 Ctrl+Cmd+Q 任何时候都可用。改动立即生效。",
                        "Manual lock with Ctrl+Cmd+Q works anytime. Changes apply immediately."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .frame(width: 160, alignment: .leading)
            Spacer(minLength: 0)
            content()
        }
    }

    private func hourStepper(value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...23) {
            Text(verbatim: String(format: "%d:00", value.wrappedValue))
                .frame(width: 64, alignment: .trailing)
                .monospacedDigit()
        }
    }

    private func minuteStepper(value: Binding<Int>) -> some View {
        Stepper(value: value, in: 1...180) {
            Text(L10n.t("\(value.wrappedValue) 分钟", "\(value.wrappedValue) min"))
                .frame(width: 84, alignment: .trailing)
                .monospacedDigit()
        }
    }
}

// MARK: - entry point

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
if CommandLine.arguments.contains("--show-settings") {
    DispatchQueue.main.async { delegate.showSettings() }
}
app.run()
