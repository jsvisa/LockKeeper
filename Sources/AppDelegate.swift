// AppDelegate.swift — status item, popover, timers and enforcement.
//
// Enforcement loop:
//   - 30 s tick: re-read power, expire override/keep-awake timers, apply
//     the effective idle policy and re-sync caffeinate.
//   - IOKit power-source notification: immediate (<100 ms) refresh when AC
//     is plugged in or removed, in addition to the 30 s tick.
//   - 1 s UI tick: only while the popover or settings window is visible, so
//     countdowns stay fresh; expiry checks run there too.
//   - display-sleep override: re-evaluated on every tick and config/power/
//     screen change, plus one fine-grained timer that fires exactly when
//     idle time reaches the lock target (see DisplayOverrideController).
//   - Config changes converge within ~80 ms via a debounced sink.
//
// Concurrency: every slow subprocess (pmset probes ~120-150 ms each,
// `defaults write` ~125 ms) runs on the serial `sysQueue`, never on the
// main thread — clicks open the popover/settings instantly and the probe
// results land via DispatchQueue.main.async. Probes coalesce (one rerun
// request while one is in flight), so nothing user-facing queues up.

import AppKit
import Combine
import IOKit.ps
import IOKit.pwr_mgt
import Network
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static var shared: AppDelegate?

    let config = Config.shared
    let appState = AppState.shared

    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var popoverLastClosedAt: Date?
    var settingsWindow: NSWindow?
    var lastWritten = -1
    var tickTimer: Timer?
    var uiTimer: Timer?
    var keepAwakeProcess: Process?
    var powerSourceRLS: CFRunLoopSource?
    // Serial queue for the slow system probes (~120-150 ms per pmset /
    // defaults subprocess): nothing user-facing waits on them anymore.
    // `lastWritten` is owned by this queue after launch seeding.
    private let sysQueue = DispatchQueue(label: "local.lockkeeper.sys", qos: .userInitiated)
    // Main-thread coalescing for system probes: while one probe is in
    // flight, further calls only request a rerun, so a power change that
    // lands mid-probe is re-probed right after instead of being lost.
    private var probeInFlight = false
    private var probeNeedsRerun = false
    // State feeding the keep-awake pause decision (screens sleep/wake via
    // NSWorkspace, network reachability via NWPathMonitor).
    var networkMonitor: NWPathMonitor?
    var workspaceObservers = [NSObjectProtocol]()
    var lockScreenObservers = [NSObjectProtocol]()
    var appearanceObservation: NSKeyValueObservation?
    var buttonAppearanceObservation: NSKeyValueObservation?
    var cancellables = Set<AnyCancellable>()
    // Idle-gated display-sleep override and the fine-grained timer that
    // re-evaluates it when idle time is about to reach the lock target.
    private lazy var displayOverride = DisplayOverrideController(
        environment: .live(log: { Policy.debugLog($0) }))
    private var displayOverrideTimer: Timer?
    private var displayOverrideFireAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self

        setupStatusItem()
        setupPopover()

        // Read the real machine state BEFORE enforcing anything: onAC
        // defaults to a guess until pmset answers, and stale timers
        // persisted from a previous run must expire before their values
        // leak into the first policy write.
        expireTimers()
        appState.screensAsleep = Policy.areScreensAsleep()
        refreshPower()
        appState.clearOverrideIfMatchingSchedule()
        refreshDisplaySleep()
        // Seed from the system's live idle value so the first applyPolicy
        // only writes when we actually differ (a failed read keeps the -1
        // sentinel and forces the write, same as before).
        lastWritten = Policy.readCurrentIdleSeconds()
        applyPolicy(onAC: appState.onAC)
        syncKeepAwake(power: (appState.onAC, appState.batteryPercent))
        syncDisplayOverride()
        refreshSleepBlockers()
        updateIcon()

        // One async probe per tick feeds both the lock schedule and the
        // low-battery keep-awake pause; the completion re-applies policy,
        // re-syncs caffeinate and re-evaluates the display-sleep override
        // (all idempotent), so the tick also resumes keep-awake once the
        // Mac is plugged in or charged past the threshold. No subprocess
        // ever runs on the main thread here.
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.expireTimers()
            self?.refreshSystemStateAsync(reapplyPolicy: true)
        }

        // Settings changes converge onto the system within ~80 ms; the
        // short debounce keeps pickers from thrashing pmset while still
        // feeling instantaneous in the menu bar.
        config.objectWillChange
            .debounce(for: .milliseconds(80), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.syncKeepAwake()
                self.applyPolicy()
                self.syncDisplayOverride()
                self.refreshSleepBlockers()
                self.updateIcon()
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
        buttonAppearanceObservation = statusItem?.button?.observe(\.effectiveAppearance, options: []) {
            [weak self] _, _ in
            DispatchQueue.main.async { self?.updateIcon() }
        }
        DispatchQueue.main.async { [weak self] in self?.updateIcon() }

        observeScreensAndWake()
        observeLockScreen()
        armPowerSourceNotification()

        if CommandLine.arguments.contains("--show-settings") {
            DispatchQueue.main.async { [weak self] in self?.showSettings() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { center.removeObserver($0) }
        workspaceObservers.removeAll()
        lockScreenObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        lockScreenObservers.removeAll()
        networkMonitor?.cancel()
        networkMonitor = nil
        if let rls = powerSourceRLS {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), rls, .commonModes)
            CFRunLoopSourceInvalidate(rls)
            powerSourceRLS = nil
        }
        displayOverrideTimer?.invalidate()
        displayOverrideTimer = nil
        displayOverride.stop(reason: "quit")
        setKeepAwake(false)
        return .terminateNow
    }

    // MARK: status item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = item.button else { statusItem = item; return }
        button.action = #selector(statusItemClicked)
        button.target = self
        // Both events route through one action so Option+left click and
        // right click can toggle keep-awake without opening the popover.
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "LockKeeper"
        statusItem = item
        updateIcon()
    }

    @objc func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.option) {
            // Classic KYA ergonomics: instant keep-awake toggle (the action
            // converges the system itself via syncNow).
            appState.setKeepAwakeEnabled(!config.keepAwake)
        } else {
            togglePopover()
        }
    }

    /// Immediate convergence after a user action (popover pills and chips,
    /// Settings Resume, the Option-click toggle): same steps as the 80 ms
    /// debounced config sink, but without the wait.
    func syncNow() {
        syncKeepAwake()
        applyPolicy()
        syncDisplayOverride()
        updateIcon()
    }

    // MARK: popover

    private func setupPopover() {
        popover.behavior = .transient
        // Track the SwiftUI content size so the popover grows/shrinks with
        // the override controls and keep-awake chips instead of clipping.
        let host = NSHostingController(rootView: PopoverView(app: appState))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        let center = NotificationCenter.default
        center.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) {
            [weak self] _ in
            self?.popoverLastClosedAt = Date()
            self?.updateUITimerLifecycle()
        }
        center.addObserver(forName: NSPopover.willShowNotification, object: popover, queue: .main) {
            [weak self] _ in
            self?.updateUITimerLifecycle()
        }
    }

    func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // A transient popover closes on the very click that toggles it: the
        // click arrives here only after the popover is already gone, so a
        // show right after a close would reopen it. Swallow that click.
        if let closed = popoverLastClosedAt, Date().timeIntervalSince(closed) < 0.3 {
            return
        }
        // Open with zero subprocess lag: the pmset probes used to cost
        // ~250 ms of click-to-popover delay. The async probe re-applies
        // policy, so a power source that changed while closed is caught.
        expireTimers()
        refreshSleepBlockers()
        updateIcon()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        refreshSystemStateAsync(reapplyPolicy: true)
    }

    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    // MARK: 1 s UI tick (only while popover/settings visible)

    private func updateUITimerLifecycle() {
        let needed = popover.isShown || settingsWindow?.isVisible == true
        if needed && uiTimer == nil {
            uiTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.uiTick()
            }
        } else if !needed && uiTimer != nil {
            uiTimer?.invalidate()
            uiTimer = nil
        }
    }

    private func uiTick() {
        expireTimers()
        appState.refreshTick += 1
        updateIcon()
    }

    /// Override and keep-awake timers expire on any tick path (30 s tick or
    /// 1 s UI tick), so reverting never lags behind the scheduled moment.
    private func expireTimers() {
        appState.expireOverrideIfNeeded()
        appState.expireKeepAwakeIfNeeded()
    }

    // MARK: settings window

    func showSettings() {
        closePopover()
        // Zero-subprocess open (same as togglePopover): the async probe
        // refreshes power/display-sleep right after the window is up.
        defer { refreshSystemStateAsync(reapplyPolicy: true) }
        if let w = settingsWindow {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            updateUITimerLifecycle()
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 740),
                         styleMask: [.titled, .closable, .resizable],
                         backing: .buffered,
                         defer: false)
        w.title = L10n.t("LockKeeper 设置", "LockKeeper Settings")
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 500, height: 520)
        // Width is fixed at 500 (the 84 pt label column and the alignment
        // targets depend on it); height is free so nothing gets clipped.
        w.maxSize = NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude)
        // The window size is managed here, not by the hosting controller:
        // open at the content's natural height clamped to a 13" screen
        // (~740 pt) and let the grouped form scroll when it is taller.
        let host = NSHostingController(rootView: SettingsView(app: appState))
        host.sizingOptions = []
        w.contentViewController = host
        let natural = host.view.fittingSize
        let height = min(max(ceil(natural.height), 520), 740)
        w.setContentSize(NSSize(width: 500, height: height))
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = w
        updateUITimerLifecycle()
    }

    func windowWillClose(_ notification: Notification) {
        settingsWindow = nil
        updateUITimerLifecycle()
    }

    // MARK: power notifications (IOKit.ps)

    /// `IOPSNotificationCreateRunLoopSource` returns a PERSISTENT source:
    /// it keeps delivering plug/unplug events until invalidated, so arm it
    /// exactly once at launch and never tear it down from inside the
    /// callback (re-creating a source per event both drops notifications
    /// fired between re-arms and churns the run loop).
    func armPowerSourceNotification() {
        guard powerSourceRLS == nil else { return }
        let callback: IOPowerSourceCallbackType = { userData in
            guard let ud = userData else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(ud).takeUnretainedValue()
            DispatchQueue.main.async { delegate.powerSourcesChanged() }
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource(callback, ctx)?.takeRetainedValue() else {
            Policy.debugLog("IOPSNotificationCreateRunLoopSource returned nil")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSourceRLS = source
    }

    func powerSourcesChanged() {
        // The probe re-reads pmset off the main thread, re-applies the policy
        // for the new power source and re-syncs caffeinate.
        expireTimers()
        refreshSystemStateAsync(reapplyPolicy: true)
    }

    // Synchronous reads, used ONLY for launch seeding: lastWritten must be
    // set before any sysQueue work begins, so the first applyPolicy knows
    // whether the system idleTime already matches. Everywhere else uses
    // refreshSystemStateAsync.
    private func refreshPower() {
        let power = Policy.readPower()
        appState.onAC = power.onAC
        appState.batteryPercent = power.batteryPercent
    }

    private func refreshDisplaySleep() {
        let ds = Policy.readDisplaySleep()
        appState.displaySleepAC = ds.acMinutes
        appState.displaySleepBattery = ds.batteryMinutes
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
        // so a caffeinate that died during sleep gets respawned on re-sync;
        // the async probe picks up any power/source changes from sleep.
        let systemWake = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.syncKeepAwake()
            self.updateIcon()
            self.refreshSystemStateAsync(reapplyPolicy: true)
        }
        workspaceObservers = [sleep, wake, systemWake]
    }

    private func setScreens(asleep: Bool) {
        guard appState.screensAsleep != asleep else { return }
        appState.screensAsleep = asleep
        Policy.debugLog("screens \(asleep ? "asleep" : "awake")")
        syncKeepAwake()
        syncDisplayOverride()
        updateIcon()
    }

    /// Lock Now (popover footer): drop the display-sleep override first so
    /// the lock screen's display dims and sleeps normally, then lock. The
    /// next evaluation sees the locked session and keeps the override off.
    func lockNow() {
        displayOverrideTimer?.invalidate()
        displayOverrideTimer = nil
        displayOverrideFireAt = nil
        displayOverride.stop(reason: "Lock Now")
        Policy.lockScreenNow()
        closePopover()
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
            appState.networkUp = true
        }
    }

    private func setNetworkUp(_ up: Bool) {
        guard appState.networkUp != up else { return }
        appState.networkUp = up
        Policy.debugLog("network \(up ? "up" : "down")")
        syncKeepAwake()
        updateIcon()
    }

    // MARK: menu bar icon

    // Menu bar glyphs rendered by scripts/make_icon.swift, shipped in the
    // bundle as colored (non-template) images: shackle = auto-lock axis,
    // body colour + bolt = actual keep-awake runtime state; one palette per
    // menu bar appearance.
    private static let glyphNames = [
        "menubar-icon-locked-off", "menubar-icon-locked-active", "menubar-icon-locked-paused",
        "menubar-icon-unlocked-off", "menubar-icon-unlocked-active", "menubar-icon-unlocked-paused",
    ]
    private static let glyphsDark: [String: NSImage] = loadGlyphs(light: false)
    private static let glyphsLight: [String: NSImage] = loadGlyphs(light: true)

    private static func loadGlyphs(light: Bool) -> [String: NSImage] {
        var out: [String: NSImage] = [:]
        for name in glyphNames {
            let suffix = light ? "-light" : ""
            guard let img = Bundle.main.image(forResource: NSImage.Name(name + suffix)) else {
                continue
            }
            img.isTemplate = false
            img.size = NSSize(width: 18, height: 18)
            out[name] = img
        }
        return out
    }

    /// Glyph resource for a state, pure so tests can cover it. The closed
    /// shackle communicates "auto-lock on"; the body colour + bolt
    /// communicates the actual keep-awake runtime state. `.failed` reuses
    /// the `.paused` glyph (both mean "configured on but not running").
    static func glyphResourceName(autoLockActive: Bool, state: KeepAwakeRuntimeState) -> String {
        let lock = autoLockActive ? "locked" : "unlocked"
        let kind: String
        switch state {
        case .off: kind = "off"
        case .active: kind = "active"
        case .paused, .failed: kind = "paused"
        }
        return "menubar-icon-\(lock)-\(kind)"
    }

    private func fallbackSymbol(autoLockActive: Bool, state: KeepAwakeRuntimeState) -> NSImage? {
        let name: String
        switch (autoLockActive, state) {
        case (true, .off): name = "lock.display"
        case (true, .active): name = "lock.fill"
        case (true, .paused), (true, .failed): name = "lock.badge.clock"
        case (false, .off): name = "lock.open.display"
        case (false, .active): name = "lock.open.fill"
        case (false, .paused), (false, .failed): name = "lock.badge.clock"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: "LockKeeper")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
    }

    // Signature of the last rendered status item; updateIcon is a no-op when
    // nothing changed, so frequent calls (30 s tick, popover opens) never
    // flicker or reset the button. isDark is part of the signature: with the
    // timer label hidden, glyph and colorKey alone cannot distinguish the
    // menu bar's dark vs light glyph palettes.
    private var lastIconSignature: (glyph: String, isDark: Bool, title: String, colorKey: String,
                                     toolTip: String, badge: BlockerBadge?)?

    func updateIcon() {
        guard let button = statusItem?.button else { return }
        let now = Date()
        let effMinutes = appState.effectiveMinutes(now: now)
        let autoLockActive = effMinutes > 0
        let state = appState.keepAwakeState
        let name = Self.glyphResourceName(autoLockActive: autoLockActive, state: state)
        // Colored glyphs carry their own palette, so pick the set that
        // matches the menu bar appearance.
        let isDark = isDarkBar
        let set = isDark ? Self.glyphsDark : Self.glyphsLight

        var title = ""
        var colorKey = "none"
        if config.showTimerInMenuBar {
            title = " " + Policy.shortDurationLabel(minutes: effMinutes)
            // Amber while a temporary override is active so the user never
            // forgets it; crisp adaptive monochrome on the normal schedule.
            let overrideActive = Policy.activeOverrideMinutes(config: config, now: now) != nil
            colorKey = (isDark ? "dark" : "light") + (overrideActive ? "+override" : "")
        }
        let toolTip = appState.toolTipText(now: now)
        // Before the signature check: a stuck tooltip must go away even when
        // nothing about the icon changed.
        StatusToolTip.update(button, text: toolTip)

        // Amber dot while another app keeps the display lit: that is what
        // stops the screen from turning off or locking, and the one thing
        // LockKeeper's own timer cannot fix.
        let badge = BlockerBadge.forBlockers(appState.sleepBlockers)
        let signature = (glyph: name, isDark: isDark, title: title, colorKey: colorKey,
                         toolTip: toolTip, badge: badge)
        if let last = lastIconSignature, last == signature { return }
        lastIconSignature = signature

        let base = set[name]
            ?? Self.glyphsDark[name]
            ?? Self.glyphsLight[name]
            ?? fallbackSymbol(autoLockActive: autoLockActive, state: state)
        button.image = badge.flatMap { b in base.map { Self.badged($0, dark: isDark, kind: b) } } ?? base

        button.imagePosition = config.showTimerInMenuBar ? .imageLeading : .imageOnly
        if config.showTimerInMenuBar {
            let overrideActive = colorKey.hasSuffix("+override")
            let color: NSColor = overrideActive
                ? (isDark ? NSColor(srgbRed: 0.98, green: 0.72, blue: 0.24, alpha: 1)
                          : NSColor(srgbRed: 0.82, green: 0.44, blue: 0.02, alpha: 1))
                : (isDark ? NSColor.white.withAlphaComponent(0.92)
                          : NSColor.black.withAlphaComponent(0.88))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: color,
            ]
            button.attributedTitle = NSAttributedString(string: title, attributes: attrs)
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }
    }

    /// Copy of a menu bar glyph with a badge at its top-right. Display
    /// holders get a red "!" dot: red, not amber, because amber already means
    /// "temporary override" in this icon, and this signal means the lock may
    /// not engage at all. System-sleep-only holders get a small grey dot —
    /// present, but they leave locking alone. The glyph body keeps its own
    /// colour; it encodes the keep-awake state.
    static func badged(_ image: NSImage, dark: Bool, kind: BlockerBadge) -> NSImage {
        let size = image.size
        let out = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            let d: CGFloat = kind == .display ? 9 : 6
            let dot = NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)
            // A ring in the bar colour separates the dot from the glyph.
            (dark ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.2, alpha: 1)
                  : NSColor(srgbRed: 0.91, green: 0.92, blue: 0.94, alpha: 1)).setFill()
            NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
            switch kind {
            case .display:
                NSColor(srgbRed: 0.96, green: 0.23, blue: 0.20, alpha: 1).setFill()
                NSBezierPath(ovalIn: dot).fill()
                let bang = NSAttributedString(string: "!", attributes: [
                    .font: NSFont.systemFont(ofSize: d * 0.8, weight: .heavy),
                    .foregroundColor: NSColor.white,
                ])
                let sz = bang.size()
                bang.draw(at: NSPoint(x: dot.midX - sz.width / 2, y: dot.midY - sz.height / 2))
            case .system:
                (dark ? NSColor.white.withAlphaComponent(0.6) : NSColor.black.withAlphaComponent(0.45)).setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        out.isTemplate = false
        return out
    }

    /// Popover "Quit" on a blocker row. Always confirmed: it can end
    /// someone's unsaved work or a running tool, and the user may not have
    /// started it. Graceful quit only — never a force-kill.
    func quitBlocker(_ blocker: SleepBlocker) {
        closePopover()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        // The process that gets the quit request is the assertion holder,
        // which for a helper like `caffeinate` is not the app it works for.
        let target = blocker.holderName
        let onBehalf = target == blocker.process ? ""
            : L10n.t("（为 \(blocker.process) 启动）", " (started for \(blocker.process))")
        alert.messageText = L10n.t("退出 \(target)\(onBehalf)？", "Quit \(target)\(onBehalf)?")
        alert.informativeText = L10n.t(
            "它正通过「\(blocker.reason)」让\(blocker.kind == .display ? "屏幕保持亮着" : "Mac 无法休眠")。退出后该占用会解除，但它正在做的事会中断；应用可能会先询问是否保存。",
            "It is holding “\(blocker.reason)”, which keeps \(blocker.kind == .display ? "the screen on" : "the Mac from sleeping"). Quitting releases it, but interrupts whatever it is doing; the app may ask to save first.")
        alert.addButton(withTitle: L10n.t("退出", "Quit"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let sent = SleepBlockers.requestQuit(blocker)
        Policy.debugLog("quit blocker \(blocker.process) holder pid \(blocker.holderPID): "
                        + (sent ? "requested" : "not permitted"))
        // Give the process a moment to exit, then re-read what is left.
        for delay in [1.0, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshSleepBlockers()
                self?.updateIcon()
            }
        }
    }

    // The status item button's appearance follows the menu bar, so it is the
    // right source for palette switching (wallpaper tinting can make the bar
    // dark even while the system is in light mode).
    private var isDarkBar: Bool {
        let appearance = statusItem?.button?.effectiveAppearance ?? NSApp.effectiveAppearance
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: enforcement

    func applyPolicy(onAC: Bool? = nil) {
        // The desired value is derived on the main thread (config + state are
        // main-thread owned); the ~125 ms `defaults` subprocess runs on the
        // serial sysQueue, so writes strictly preserve click order and the
        // main thread never blocks. lastWritten is read/written ONLY on
        // sysQueue after the launch seeding. A failed write keeps the old
        // lastWritten so the next tick retries automatically.
        let ac = onAC ?? appState.onAC
        let desired = Policy.effectiveIdleSeconds(config, onAC: ac, date: Date())
        sysQueue.async { [weak self] in
            guard let self else { return }
            guard desired != self.lastWritten else { return }
            let ok = Policy.writeIdleSeconds(desired)
            Policy.debugLog("write idleTime \(self.lastWritten) -> \(desired): \(ok ? "ok" : "FAILED")")
            if ok { self.lastWritten = desired }
        }
    }

    /// Power + display-sleep probe without blocking the main thread: the
    /// ~250 ms of pmset subprocesses run on sysQueue, results land back on
    /// the main thread, and rapid calls coalesce (a call while a probe is
    /// in flight only requests one rerun, so a power change that lands
    /// mid-probe is re-probed right after instead of being lost).
    func refreshSystemStateAsync(reapplyPolicy: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        if probeInFlight {
            probeNeedsRerun = true
            return
        }
        probeInFlight = true
        sysQueue.async { [weak self] in
            guard let self else { return }
            let power = Policy.readPower()
            let ds = Policy.readDisplaySleep()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.appState.onAC = power.onAC
                self.appState.batteryPercent = power.batteryPercent
                self.appState.displaySleepAC = ds.acMinutes
                self.appState.displaySleepBattery = ds.batteryMinutes
                self.expireTimers()
                if reapplyPolicy {
                    self.applyPolicy(onAC: power.onAC)
                    self.syncKeepAwake(power: power)
                }
                self.syncDisplayOverride()
                self.refreshSleepBlockers()
                self.updateIcon()
                self.probeInFlight = false
                if self.probeNeedsRerun {
                    self.probeNeedsRerun = false
                    self.refreshSystemStateAsync(reapplyPolicy: true)
                }
            }
        }
    }

    /// Re-reads which other processes hold display / idle-sleep assertions.
    /// In-process IOKit read (no subprocess), so it is safe on the main
    /// thread; only publishes when the list actually changed.
    func refreshSleepBlockers() {
        dispatchPrecondition(condition: .onQueue(.main))
        let found = config.showSleepBlockers ? SleepBlockers.current() : []
        if found != appState.sleepBlockers {
            appState.sleepBlockers = found
            if !found.isEmpty {
                Policy.debugLog("sleep blockers: "
                    + found.map { "\($0.process)[\($0.kind == .display ? "display" : "system")] \($0.reason)" }
                        .joined(separator: "; "))
            }
        }
    }

    func syncKeepAwake(power: (onAC: Bool, batteryPercent: Int?)? = nil) {
        updateNetworkMonitor()
        // Defaults to the cached state (kept fresh by launch, IOKit power
        // notifications, the async probe and wake events): shelling out to
        // pmset here would put ~120 ms back on the main thread. The spawned
        // caffeinate itself only forks/execs (no wait), so this stays instant.
        let p: (onAC: Bool, batteryPercent: Int?) =
            power ?? (onAC: appState.onAC, batteryPercent: appState.batteryPercent)
        let shouldRun = Policy.shouldRunCaffeinate(
            keepAwake: config.keepAwake,
            pauseWhenScreensOffOffline: config.pauseWhenScreensOffOffline,
            screensAsleep: appState.screensAsleep,
            networkUp: appState.networkUp,
            onAC: p.onAC,
            batteryPercent: p.batteryPercent,
            stopOnLowBattery: config.stopOnLowBattery,
            lowBatteryThreshold: config.lowBatteryThreshold)
        let lowBattery = Policy.lowBatteryPause(
            onAC: p.onAC, batteryPercent: p.batteryPercent,
            stopOnLowBattery: config.stopOnLowBattery,
            lowBatteryThreshold: config.lowBatteryThreshold)
        appState.pausedLowBattery = config.keepAwake && lowBattery
        appState.pausedScreensOffline = config.keepAwake
            && config.pauseWhenScreensOffOffline
            && appState.screensAsleep && !appState.networkUp
        let battDesc = p.batteryPercent.map { "\($0)%" } ?? "none"
        let decision = "keep-awake decision: keepAwake=\(config.keepAwake) "
            + "pauseOpt=\(config.pauseWhenScreensOffOffline) "
            + "screensAsleep=\(appState.screensAsleep) networkUp=\(appState.networkUp) "
            + "onAC=\(p.onAC) battery=\(battDesc) "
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
    var lastKeepAwakeDecision = ""

    func setKeepAwake(_ on: Bool) {
        if on {
            // A stale handle (caffeinate killed while paused, or it died
            // during a system sleep) must not block respawning via the
            // running-check below: drop it and spawn a fresh caffeinate.
            if let p = keepAwakeProcess {
                if p.isRunning {
                    appState.caffeinateRunning = true
                    return
                }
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
                // caffeinateRunning always mirrors the real process state
                // (set here, never pre-assigned by callers).
                appState.caffeinateRunning = true
                Policy.debugLog("caffeinate spawned (pid \(p.processIdentifier))")
            } catch {
                keepAwakeProcess = nil
                appState.caffeinateRunning = false
                Policy.debugLog("caffeinate spawn failed: \(error)")
            }
        } else {
            if let p = keepAwakeProcess {
                p.terminate()
                Policy.debugLog("caffeinate terminated (pid \(p.processIdentifier))")
            }
            keepAwakeProcess = nil
            appState.caffeinateRunning = false
        }
        updateIcon()
    }

    // MARK: display-sleep override

    /// Re-evaluates the idle-gated `PreventUserIdleDisplaySleep` override
    /// (see DisplayOverrideController) and mirrors its outcome into the
    /// observable state the popover, Settings and toolTip read.
    func syncDisplayOverride() {
        dispatchPrecondition(condition: .onQueue(.main))
        displayOverride.evaluate(
            effectiveIdleSeconds: Policy.effectiveIdleSeconds(config, onAC: appState.onAC, date: Date()),
            displaySleepMinutes: appState.onAC ? appState.displaySleepAC : appState.displaySleepBattery,
            screensAsleep: appState.screensAsleep)
        if appState.displayOverrideState != displayOverride.state {
            appState.displayOverrideState = displayOverride.state
        }
        if appState.screenLocked != displayOverride.screenIsLocked {
            appState.screenLocked = displayOverride.screenIsLocked
        }
        scheduleDisplayOverrideRecheck(displayOverride.recheckIn)
    }

    /// Arms the one-shot timer for the controller's next re-evaluation.
    /// The 30 s tick re-derives the same deadline (last input + lock target)
    /// every time, so a timer already aiming at that moment is kept and
    /// nothing is churned; only a genuinely different deadline reschedules.
    private func scheduleDisplayOverrideRecheck(_ delay: TimeInterval?) {
        guard let delay else {
            if let timer = displayOverrideTimer {
                timer.invalidate()
                displayOverrideTimer = nil
                displayOverrideFireAt = nil
            }
            return
        }
        let fireAt = Date().addingTimeInterval(delay)
        if let existing = displayOverrideFireAt,
           abs(existing.timeIntervalSince(fireAt)) <= 0.25 {
            return
        }
        displayOverrideTimer?.invalidate()
        // Common run-loop modes: the lock must fire on time even while a
        // menu is tracking or the mouse button is held down.
        let timer = Timer(timeInterval: delay, target: self,
                          selector: #selector(displayOverrideTimerFired),
                          userInfo: nil, repeats: false)
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        displayOverrideTimer = timer
        displayOverrideFireAt = fireAt
    }

    @objc private func displayOverrideTimerFired() {
        displayOverrideTimer = nil
        displayOverrideFireAt = nil
        syncDisplayOverride()
        updateIcon()
    }

    /// The lock screen posts distributed notifications on both transitions.
    /// They only make the override react promptly — drop the assertion the
    /// instant the user locks with ⌃⌘Q, pick it up again right after the
    /// password — the 30 s tick covers any lock/unlock they miss.
    private func observeLockScreen() {
        let center = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true),
                               ("com.apple.screenIsUnlocked", false)] {
            let observer = center.addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Policy.debugLog("screen \(locked ? "locked" : "unlocked") notification")
                self.syncDisplayOverride()
                self.updateIcon()
            }
            lockScreenObservers.append(observer)
        }
    }
}
