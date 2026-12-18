// AppState.swift — observable runtime state feeding the menu bar, the
// popover and the settings window. The delegate updates it; views read it.
// It holds no side effects of its own, so the preview renderer can build a
// fully mocked instance.

import Combine
import Foundation

final class AppState: ObservableObject {
    static let shared = AppState()

    let config: Config

    // Power state (refreshed by the 30 s tick, the IOKit power-source
    // notification, and popover opens).
    @Published var onAC = true
    @Published var batteryPercent: Int?

    // Inputs to the keep-awake pause and display-sleep override decisions.
    @Published var screensAsleep = false
    @Published var screenLocked = false
    @Published var networkUp = true

    // Actual caffeinate process state and the reason it is paused.
    @Published var caffeinateRunning = false
    @Published var pausedLowBattery = false
    @Published var pausedScreensOffline = false

    // macOS displaysleep values per power source (pmset -g custom) and the
    // live state of LockKeeper's automatic display-sleep override.
    @Published var displaySleepAC: Int?
    @Published var displaySleepBattery: Int?
    @Published var displayOverrideState: DisplayOverrideState = .inactive

    // Other processes holding display / idle-sleep assertions (refreshed by
    // the 30 s tick, wake events and popover opens).
    @Published var sleepBlockers: [SleepBlocker] = []

    // Bumped once per second while a popover/settings window is visible, so
    // countdown texts re-render and expire right on time.
    @Published var refreshTick = 0

    // Fixed "now" for offscreen preview renders; nil = real time (the app).
    @Published var previewNow: Date?

    init(config: Config = .shared) {
        self.config = config
    }

    // MARK: derived state

    /// Actual keep-awake runtime state for the icon: configured off, running,
    /// paused by a guard, or configured on but caffeinate not running
    /// (spawn failed / died).
    var keepAwakeState: KeepAwakeRuntimeState {
        guard config.keepAwake else { return .off }
        if pausedLowBattery || pausedScreensOffline { return .paused }
        return caffeinateRunning ? .active : .failed
    }

    /// Whether the auto-lock policy currently writes a non-zero timeout.
    func autoLockActive(now: Date = Date()) -> Bool {
        Policy.effectiveIdleSeconds(config, onAC: onAC, date: now) > 0
    }

    /// Current effective lock timeout in minutes (override or schedule).
    func effectiveMinutes(now: Date = Date()) -> Int {
        Policy.effectiveIdleSeconds(config, onAC: onAC, date: now) / 60
    }

    /// Conflict between the current effective timeout and macOS displaysleep
    /// on the power source currently in use, if any.
    func currentDisplaySleepConflict(now: Date = Date()) -> DisplaySleepConflict? {
        Policy.displaySleepConflict(effectiveMinutes: effectiveMinutes(now: now),
                                    onAC: onAC,
                                    displaySleepAC: displaySleepAC,
                                    displaySleepBattery: displaySleepBattery)
    }

    /// Foreign assertions that keep the display lit — the ones that can stop
    /// the screen from turning off or locking.
    var displayBlockers: [SleepBlocker] {
        sleepBlockers.filter { $0.kind == .display }
    }

    // MARK: derived strings (toolTip, status lines)

    private func lockSourceLabel(now: Date) -> String {
        let day = Policy.isDaytime(config, date: now)
        if day {
            return onAC ? L10n.t("白天 · 接电源", "Day · AC power")
                        : L10n.t("白天 · 电池\(batteryPercent.map { " (\($0)%)" } ?? "")",
                                 "Day · battery\(batteryPercent.map { " (\($0)%)" } ?? "")")
        }
        return L10n.t("夜间", "Night")
    }

    private func lockStatusLine(now: Date) -> String {
        let minutes = effectiveMinutes(now: now)
        if let override = Policy.activeOverrideMinutes(config: config, now: now) {
            let remain: String
            if let exp = config.overrideExpiresAt {
                remain = L10n.t("剩 \(Policy.remainingLabel(until: exp, now: now))",
                                "\(Policy.remainingLabel(until: exp, now: now)) left")
            } else {
                remain = L10n.t("手动恢复", "manual revert")
            }
            let overrideText = override == 0
                ? L10n.t("临时不锁屏", "temporarily never lock")
                : L10n.t("临时 \(Policy.idleMinutesLabel(override))",
                         "temp \(Policy.idleMinutesLabel(override))")
            let orig = config.enabled
                ? L10n.t("日程原为 \(Policy.lockRuleLabel(scheduleMinutes(now: now)))",
                         "Schedule: \(Policy.lockRuleLabel(scheduleMinutes(now: now)))")
                : L10n.t("日程已停用", "Schedule off")
            return L10n.t("锁屏：\(overrideText)（\(orig) · \(remain)）",
                          "Lock: \(overrideText) (\(orig) · \(remain))")
        }
        guard config.enabled else {
            return L10n.t("锁屏：日程已停用，不会自动锁屏", "Lock: schedule off — no auto-lock")
        }
        if minutes == 0 {
            return L10n.t("锁屏：不自动锁定（\(lockSourceLabel(now: now))）",
                          "Lock: never auto-lock (\(lockSourceLabel(now: now)))")
        }
        return L10n.t("锁屏：闲置 \(Policy.idleMinutesLabel(minutes))后锁屏（\(lockSourceLabel(now: now))）",
                      "Lock: after \(Policy.idleMinutesLabel(minutes)) idle (\(lockSourceLabel(now: now)))")
    }

    /// The scheduled (non-override) minutes for the current window/power.
    func scheduleMinutes(now: Date = Date()) -> Int {
        Policy.idleSeconds(config, onAC: onAC, date: now) / 60
    }

    private func keepAwakeStatusLine(now: Date) -> String {
        switch keepAwakeState {
        case .off:
            return L10n.t("保持唤醒：未开启", "Keep awake: off")
        case .active:
            if let exp = config.keepAwakeExpiresAt {
                return L10n.t("保持唤醒：运行中（剩 \(Policy.remainingLabel(until: exp, now: now))）",
                              "Keep awake: running (\(Policy.remainingLabel(until: exp, now: now)) left)")
            }
            return L10n.t("保持唤醒：运行中", "Keep awake: running")
        case .paused:
            if pausedLowBattery {
                if let pct = batteryPercent {
                    return L10n.t("保持唤醒：已暂停 · 低电量 \(pct)%", "Keep awake: paused · low battery (\(pct)%)")
                }
                return L10n.t("保持唤醒：已暂停 · 低电量", "Keep awake: paused · low battery")
            }
            return L10n.t("保持唤醒：已暂停 · 息屏且断网", "Keep awake: paused · display off & offline")
        case .failed:
            return L10n.t("保持唤醒：未运行，caffeinate 启动失败",
                          "Keep awake: not running, caffeinate failed to start")
        }
    }

    /// Rich multi-line toolTip for the status item.
    func toolTipText(now: Date = Date()) -> String {
        var lines = ["LockKeeper", lockStatusLine(now: now), keepAwakeStatusLine(now: now)]
        if let override = displayOverrideStatusLine(now: now) {
            lines.append(override)
        }
        if let blockers = sleepBlockersStatusLine(now: now) {
            lines.append(blockers)
        }
        lines.append(L10n.t("右键或 Option+点击图标：一键切换保持唤醒",
                            "Right-click or Option-click the icon: toggle Keep Awake"))
        return lines.joined(separator: "\n")
    }

    /// Names the other apps keeping the display (or the Mac) awake, so a
    /// screen that never turns off or locks has a visible suspect.
    private func sleepBlockersStatusLine(now: Date) -> String? {
        guard !sleepBlockers.isEmpty else { return nil }
        func names(_ list: [SleepBlocker]) -> String {
            list.prefix(3)
                .map { "\($0.process) (\(SleepBlockers.heldLabel(since: $0.since, now: now)))" }
                .joined(separator: ", ")
                + (list.count > 3 ? " +\(list.count - 3)" : "")
        }
        let display = displayBlockers
        let system = sleepBlockers.filter { $0.kind == .system }
        var parts: [String] = []
        if !display.isEmpty {
            parts.append(L10n.t("保持亮屏：\(names(display))", "Keeping display on: \(names(display))"))
        }
        if !system.isEmpty {
            parts.append(L10n.t("阻止休眠：\(names(system))", "Preventing sleep: \(names(system))"))
        }
        return parts.joined(separator: "\n")
    }

    /// Names the display-sleep override while macOS `displaysleep` is
    /// shorter than the lock timer, so the toolTip never implies the 30-min
    /// timer alone is what keeps the display on.
    private func displayOverrideStatusLine(now: Date) -> String? {
        guard let conflict = currentDisplaySleepConflict(now: now) else { return nil }
        switch displayOverrideState {
        case .inactive:
            return nil
        case .active:
            return L10n.t("显示器：已覆盖 macOS \(conflict.displaySleepMinutes) 分钟息屏",
                          "Display: overriding macOS \(conflict.displaySleepMinutes) min display sleep")
        case .failed:
            return L10n.t("显示器：覆盖未生效，macOS \(conflict.displaySleepMinutes) 分钟后息屏",
                          "Display: override not running, macOS sleeps it after \(conflict.displaySleepMinutes) min")
        }
    }

    // MARK: override + keep-awake timer actions (called from views)

    // Immediate convergence for user actions: pills, chips and toggles take
    // effect on the system at once instead of after the 80 ms debounce (the
    // debounced sink still runs afterwards and is harmless). Optional chain
    // no-ops in previews and tests, where no delegate exists.
    private func syncNow() {
        AppDelegate.shared?.syncNow()
    }

    /// Activates a temporary override immediately, using the configured
    /// duration preset. `minutes == 0` means temporarily never lock.
    /// Choosing the timeout the schedule already produces resumes the
    /// schedule (clearing any active override) instead of creating a
    /// redundant "Temp 30m (Schedule: 30 min)" state.
    func activateOverride(minutes: Int, now: Date = Date()) {
        if minutes == scheduleMinutes(now: now) {
            cancelOverride()
            return
        }
        config.overrideIdleMinutes = minutes
        applyOverrideDuration(now: now)
        Policy.debugLog("override activated: \(minutes) min, expiresAt \(String(describing: config.overrideExpiresAt))")
        syncNow()
    }

    /// Clears an active override after an explicit schedule edit makes the
    /// current schedule match it (never called on power/period transitions,
    /// so unplugging AC never discards a live override).
    func clearOverrideIfMatchingSchedule(now: Date = Date()) {
        guard let active = Policy.activeOverrideMinutes(config: config, now: now),
              active == scheduleMinutes(now: now) else { return }
        cancelOverride()
    }

    /// Changing the revert preset while an override is live re-arms its
    /// expiry immediately (2h -> 1h shortens it, -> Manual clears it);
    /// with no override active it only records the preference.
    func updateOverrideDuration(_ preset: OverrideDuration, now: Date = Date()) {
        config.overrideDurationPreset = preset
        guard config.overrideIdleMinutes != nil else { return }
        applyOverrideDuration(now: now)
        Policy.debugLog("override duration -> \(preset.rawValue), expiresAt \(String(describing: config.overrideExpiresAt))")
        syncNow()
    }

    private func applyOverrideDuration(now: Date) {
        if let hours = config.overrideDurationPreset.hours,
           let exp = Calendar.current.date(byAdding: .hour, value: hours, to: now) {
            config.overrideExpiresAt = exp
        } else if config.overrideDurationPreset == .endOfPeriod {
            config.overrideExpiresAt = Policy.nextPeriodBoundary(config: config, from: now)
        } else {
            config.overrideExpiresAt = nil
        }
    }

    /// Clicking the active pill (or "Resume") returns to the schedule.
    func cancelOverride() {
        guard config.overrideIdleMinutes != nil else { return }
        config.overrideIdleMinutes = nil
        config.overrideExpiresAt = nil
        Policy.debugLog("override cleared -> schedule resumed")
        syncNow()
    }

    /// Clears an override that has passed its expiry (pure decision via
    /// Policy.activeOverrideMinutes; called from the tick timers).
    func expireOverrideIfNeeded(now: Date = Date()) {
        guard config.overrideIdleMinutes != nil,
              Policy.activeOverrideMinutes(config: config, now: now) == nil else { return }
        config.overrideIdleMinutes = nil
        config.overrideExpiresAt = nil
        Policy.debugLog("override expired -> schedule resumed")
    }

    /// Manual keep-awake toggle: turning off always clears the timer.
    func setKeepAwakeEnabled(_ on: Bool, now: Date = Date()) {
        config.keepAwake = on
        if on {
            applyKeepAwakeDuration(now: now)
        } else {
            config.keepAwakeExpiresAt = nil
        }
        Policy.debugLog("keep-awake set \(on) (duration \(config.keepAwakeDuration.rawValue))")
        syncNow()
    }

    /// Choosing a duration chip turns keep-awake on and (re)arms the timer.
    func setKeepAwakeDuration(_ d: KeepAwakeDuration, now: Date = Date()) {
        config.keepAwakeDuration = d
        config.keepAwake = true
        applyKeepAwakeDuration(now: now)
        syncNow()
    }

    private func applyKeepAwakeDuration(now: Date = Date()) {
        if let hours = config.keepAwakeDuration.hours {
            config.keepAwakeExpiresAt = Calendar.current.date(byAdding: .hour, value: hours, to: now)
        } else {
            config.keepAwakeExpiresAt = nil
        }
    }

    /// Turns keep-awake off once its timer has run out.
    func expireKeepAwakeIfNeeded(now: Date = Date()) {
        guard Policy.keepAwakeExpired(expiresAt: config.keepAwakeExpiresAt, now: now) else { return }
        config.keepAwake = false
        config.keepAwakeExpiresAt = nil
        Policy.debugLog("keep-awake timer expired -> turned off")
    }
}
