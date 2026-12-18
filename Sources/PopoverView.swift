// PopoverView.swift — Control Center-style menu bar popover (320 pt wide,
// light/dark aware, bilingual zh/en).
//
//   [Screen Lock Timer header + status pill]
//   [source subtitle / override countdown]
//   [6 quick-adjust pills -> 1-click temporary override]
//   [override controls row (duration picker + resume)]
//   [display-sleep override note (or amber warning when it failed)]
//   [Keep Awake row + paused badge + duration chips]
//   [footer: Lock Now · Settings · Quit]

import SwiftUI

struct PopoverView: View {
    @ObservedObject var app: AppState
    @ObservedObject var config: Config
    @Environment(\.colorScheme) private var colorScheme

    init(app: AppState) {
        self.app = app
        self.config = app.config
    }

    private let pillValues = [2, 5, 15, 30, 60, 0]

    // Amber TEXT/icons: light on the dark popover, deep on light.
    private var amber: Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.72, blue: 0.24)
            : Color(red: 0.82, green: 0.44, blue: 0.02)
    }

    // Amber FILLED controls: bright fill with dark ink in dark mode, deep
    // fill with white ink in light mode — both clear WCAG contrast.
    private var amberFill: Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.72, blue: 0.24)
            : Color(red: 0.76, green: 0.38, blue: 0.0)
    }
    private var amberInk: Color {
        colorScheme == .dark ? Color.black.opacity(0.88) : Color.white
    }

    var body: some View {
        // `refreshTick` is bumped every second while the popover is visible
        // so the countdown texts below recompute on each tick.
        let _ = app.refreshTick
        let now = app.previewNow ?? Date()
        let overrideMinutes = Policy.activeOverrideMinutes(config: config, now: now)

        VStack(alignment: .leading, spacing: 0) {
            lockSection(now: now, overrideMinutes: overrideMinutes)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 12)
            Divider()
            keepAwakeSection(now: now)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            if !app.sleepBlockers.isEmpty {
                Divider()
                blockersSection(now: now)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            Divider()
            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: 320)
        .background(.background)
        // Escape closes the popover like a native panel (the transient
        // behavior only handles outside clicks).
        .onExitCommand { AppDelegate.shared?.closePopover() }
    }

    // MARK: screen lock timer (hero section)

    private func lockSection(now: Date, overrideMinutes: Int?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                // Shackle mirrors the menu bar glyph language: open when
                // locking is off.
                Image(systemName: app.effectiveMinutes(now: now) == 0 ? "lock.open" : "lock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L10n.t("锁屏计时器", "Screen Lock Timer"))
                    .font(.headline)
                Spacer()
                statusPill(now: now, overrideMinutes: overrideMinutes)
            }

            subtitleText(now: now, overrideMinutes: overrideMinutes)
                .font(.caption)
                .foregroundStyle(.secondary)

            pillGrid(now: now, overrideMinutes: overrideMinutes)

            if overrideMinutes != nil {
                overrideControlsRow
                .transition(.opacity)
            }

            // macOS displaysleep shorter than the lock timer: LockKeeper
            // overrides it automatically and says so in one quiet line. Only
            // when even that failed does the amber warning (with the system
            // settings shortcut) take over.
            if let conflict = app.currentDisplaySleepConflict(now: now) {
                if app.displayOverrideState == .failed {
                    conflictStrip(conflict)
                        .transition(.opacity)
                } else if app.displayOverrideState == .active {
                    overrideNote(conflict)
                        .transition(.opacity)
                }
            }
        }
    }

    private func statusPill(now: Date, overrideMinutes: Int?) -> some View {
        let text: String
        let filled: Bool
        if let override = overrideMinutes {
            // "Temp Off" for a never-lock override — "∞" is
            // ambiguous at pill size, and no inner space keeps it compact.
            text = override == 0
                ? L10n.t("临时不锁", "Temp Off")
                : L10n.t("临时 \(Policy.shortDurationLabel(minutes: override))",
                         "Temp \(Policy.shortDurationLabel(minutes: override))")
            filled = true
        } else {
            let mins = app.effectiveMinutes(now: now)
            text = mins == 0 ? L10n.t("不自动锁屏", "Never")
                             : Policy.idleMinutesLabel(mins)
            filled = false
        }
        return Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(filled ? amberInk : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(filled ? amberFill : Color.primary.opacity(0.08),
                        in: Capsule())
    }

    private func subtitleText(now: Date, overrideMinutes: Int?) -> Text {
        if overrideMinutes != nil {
            let remain: String
            if let exp = config.overrideExpiresAt {
                remain = L10n.t("剩 \(Policy.remainingLabel(until: exp, now: now))",
                                "\(Policy.remainingLabel(until: exp, now: now)) left")
            } else {
                remain = L10n.t("手动恢复", "until resumed")
            }
            if config.enabled {
                // Full label ("20 min"), never the compact "20m";
                // a never-lock schedule reads as the behavior
                // ("never auto-lock"), not a bare picker value ("Never").
                let orig = Policy.lockRuleLabel(app.scheduleMinutes(now: now))
                return Text(L10n.t("日程原为 \(orig) · \(remain)",
                                   "Schedule: \(orig) · \(remain)"))
            }
            return Text(L10n.t("日程已停用 · \(remain)",
                               "Schedule off · \(remain)"))
        }
        if config.enabled {
            let day = Policy.isDaytime(config, date: now)
            let parts: [String]
            if day {
                parts = [L10n.t("白天", "Day"),
                         app.onAC ? L10n.t("接电源", "AC Power") : L10n.t("电池", "Battery")]
            } else {
                parts = [L10n.t("夜间", "Night")]
            }
            return Text(parts.joined(separator: " · ") + " · " + L10n.t("遵循日程", "Schedule"))
        }
        return Text(L10n.t("日程已停用", "Schedule off"))
    }

    // Quick adjust pill grid: 6 equal-width pills in one row. An active
    // override fills its pill amber; a schedule that happens to match gets a
    // subtle outline + dot so schedule vs override stays distinguishable.
    private func pillGrid(now: Date, overrideMinutes: Int?) -> some View {
        HStack(spacing: 6) {
            ForEach(pillValues, id: \.self) { value in
                pillButton(value, now: now, overrideMinutes: overrideMinutes)
            }
        }
    }

    private func pillLabel(_ value: Int) -> String {
        value == 0 ? L10n.t("不锁", "Off") : Policy.shortDurationLabel(minutes: value)
    }

    private func pillButton(_ value: Int, now: Date, overrideMinutes: Int?) -> some View {
        let isSelected = overrideMinutes == value
        let isScheduleMatch = app.scheduleMinutes(now: now) == value
        // The outline + dot mark "this pill equals the schedule" — only
        // meaningful when a schedule is actually driving the timeout.
        let matchesSchedule = config.enabled && overrideMinutes == nil && isScheduleMatch
        return Button {
            if isSelected || isScheduleMatch {
                app.cancelOverride()
            } else {
                app.activateOverride(minutes: value)
            }
        } label: {
            Text(pillLabel(value))
                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundColor(isSelected ? amberInk : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isSelected ? amberFill : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(matchesSchedule && !isSelected
                                      ? Color.secondary.opacity(0.5) : .clear, lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    if matchesSchedule && !isSelected {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 4, height: 4)
                            .offset(x: -3, y: 3)
                    }
                }
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 7)
        .help(pillHelpText(value, isSelected: isSelected,
                           isScheduleMatch: isScheduleMatch,
                           overrideActive: overrideMinutes != nil))
    }

    private func pillHelpText(_ value: Int, isSelected: Bool,
                              isScheduleMatch: Bool, overrideActive: Bool) -> String {
        if isSelected {
            return L10n.t("取消临时覆盖，恢复日程", "Cancel the override and resume the schedule")
        }
        if isScheduleMatch {
            if overrideActive {
                return config.enabled
                    ? L10n.t("恢复日程（\(pillLabel(value))）", "Resume schedule (\(pillLabel(value)))")
                    : L10n.t("取消临时覆盖，恢复不锁屏", "Cancel override (schedule off)")
            }
            return config.enabled
                ? L10n.t("当前日程即为 \(pillLabel(value))", "Already active via schedule")
                : L10n.t("日程已停用（不自动锁屏）", "Schedule is already off")
        }
        if value == 0 {
            return L10n.t("临时不锁屏", "Temporarily never lock")
        }
        return L10n.t("临时锁屏 \(pillLabel(value))", "Temporarily lock after \(pillLabel(value))")
    }

    // Override controls: how long the override lasts + manual resume.
    private var overrideControlsRow: some View {
        HStack(spacing: 8) {
            Text(L10n.t("自动恢复", "Revert"))
                .font(.caption)
                .foregroundStyle(.secondary)
            // Route through app.updateOverrideDuration: picking a preset
            // must re-arm the live override's expiry immediately
            // (2h -> 1h shortens it; -> Manual stops the auto-revert).
            Picker("", selection: Binding(
                get: { config.overrideDurationPreset },
                set: { app.updateOverrideDuration($0) }
            )) {
                ForEach(OverrideDuration.allCases) { d in
                    Text(overrideDurationLabel(d)).tag(d)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: 118)
            Spacer(minLength: 0)
            Button(L10n.t("恢复日程", "Resume")) {
                app.cancelOverride()
            }
            .controlSize(.small)
        }
    }

    private func overrideDurationLabel(_ d: OverrideDuration) -> String {
        switch d {
        case .oneHour: return L10n.t("1 小时", "1h")
        case .twoHours: return L10n.t("2 小时", "2h")
        case .fourHours: return L10n.t("4 小时", "4h")
        case .endOfPeriod: return L10n.t("本时段结束", "End of period")
        case .manual: return L10n.t("手动", "Manual")
        }
    }

    /// Quiet one-line note while LockKeeper is overriding a shorter macOS
    /// displaysleep: informational, not a warning — nothing needs fixing.
    private func overrideNote(_ conflict: DisplaySleepConflict) -> some View {
        let text = conflict.lockMinutes == 0
            ? L10n.t("已覆盖 macOS 的 \(conflict.displaySleepMinutes) 分钟息屏，不锁屏期间保持亮屏",
                     "Overrides macOS \(conflict.displaySleepMinutes) min display sleep (never-lock)")
            : L10n.t("已覆盖 macOS 的 \(conflict.displaySleepMinutes) 分钟息屏，锁屏前保持亮屏",
                     "Overrides macOS \(conflict.displaySleepMinutes) min display sleep until lock")
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.top, 1.5)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// Amber warning for the rare case that the override could not start:
    /// macOS will turn the display off early, so the system setting is the
    /// only fix left.
    private func conflictStrip(_ conflict: DisplaySleepConflict) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(amber)
            VStack(alignment: .leading, spacing: 2) {
                // Line 1: what macOS will do; line 2: which lock setting it
                // beats. Never-lock reads as a setting name, not "0 min".
                Text(L10n.t("macOS 将在 \(conflict.displaySleepMinutes) 分钟后关闭显示器",
                            "macOS turns off the display after \(conflict.displaySleepMinutes) min"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary)
                Text(conflict.lockMinutes == 0
                     ? L10n.t("早于「从不锁屏」设置", "earlier than your never-lock setting")
                     : L10n.t("早于 \(Policy.idleMinutesLabel(conflict.lockMinutes))锁屏",
                              "earlier than the \(Policy.idleMinutesLabel(conflict.lockMinutes)) lock"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(L10n.t("调整", "Fix")) {
                Policy.openLockScreenSettings()
            }
            .font(.caption2.weight(.medium))
            .controlSize(.small)
        }
        .padding(8)
        .background(amber.opacity(colorScheme == .dark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 7))
    }

    // MARK: other apps keeping the Mac awake

    // Red = breaks the lock/turn-off (display holders); amber = informational
    // (system-sleep holders leave locking alone). Both are tinted strips so
    // the section cannot be mistaken for body copy.
    private var red: Color {
        colorScheme == .dark
            ? Color(red: 1.0, green: 0.42, blue: 0.38)
            : Color(red: 0.80, green: 0.12, blue: 0.10)
    }

    /// Names the other processes holding display / idle-sleep assertions,
    /// says what that does to the lock, and offers to quit each one. Capped
    /// so a pile of holders never grows the popover unbounded.
    private func blockersSection(now: Date) -> some View {
        let display = app.displayBlockers
        let system = app.sleepBlockers.filter { $0.kind == .system }
        return VStack(alignment: .leading, spacing: 8) {
            if !display.isEmpty {
                blockerStrip(
                    title: L10n.t("其他应用正让屏幕保持亮着", "Other apps are keeping the display on"),
                    consequence: L10n.t("屏幕不会熄灭，自动锁屏也可能不触发",
                                        "The screen stays on and auto-lock may not fire"),
                    icon: "exclamationmark.octagon.fill", tint: red,
                    blockers: display, now: now)
            }
            if !system.isEmpty {
                blockerStrip(
                    title: L10n.t("其他应用正阻止 Mac 休眠", "Other apps are preventing sleep"),
                    consequence: L10n.t("Mac 不会休眠，锁屏不受影响",
                                        "The Mac won't sleep; locking is unaffected"),
                    icon: "moon.zzz.fill", tint: amber,
                    blockers: system, now: now)
            }
        }
    }

    private func blockerStrip(title: String, consequence: String, icon: String, tint: Color,
                              blockers: [SleepBlocker], now: Date) -> some View {
        let shown = blockers.prefix(4)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(tint)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(consequence)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { _, b in
                HStack(spacing: 6) {
                    Text(b.process)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(b.reason + (b.count > 1 ? " ×\(b.count)" : ""))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(SleepBlockers.heldLabel(since: b.since, now: now))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if b.canTerminate {
                        Button(L10n.t("退出", "Quit")) { AppDelegate.shared?.quitBlocker(b) }
                            .font(.caption2.weight(.medium))
                            .controlSize(.mini)
                            .help(L10n.t("请求 \(b.holderName) 退出以解除占用",
                                         "Ask \(b.holderName) to quit and release the hold"))
                    }
                }
                .help("\(b.holderName) (pid \(b.holderPID)) — \(b.reason)")
            }
            if blockers.count > shown.count {
                Text(L10n.t("另有 \(blockers.count - shown.count) 个", "+\(blockers.count - shown.count) more"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(colorScheme == .dark ? 0.16 : 0.10),
                    in: RoundedRectangle(cornerRadius: 7))
    }

    // MARK: keep awake

    private func keepAwakeSection(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("保持系统唤醒", "Keep Awake"))
                        .font(.headline)
                    Text(L10n.t("后台与网络持续运行，屏幕照常按时锁屏",
                                "Background work & network stay alive; screen still locks"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.t("提示：右键或 Option+点击菜单栏图标可一键切换。",
                                "Tip: Right-click or Option-click the menu bar icon to toggle."))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("", isOn: Binding(
                    get: { config.keepAwake },
                    set: { app.setKeepAwakeEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            }

            if app.keepAwakeState == .paused || app.keepAwakeState == .failed {
                pausedBadge
            }

            if config.keepAwake {
                keepAwakeChips(now: now)
                .transition(.opacity)
            }
        }
    }

    /// Amber status badge for "configured on but not running": `.paused`
    /// (a guard is holding it off) and `.failed` (caffeinate could not be
    /// spawned — say so plainly instead of pretending it works).
    private var pausedBadge: some View {
        let icon: String
        let reason: String
        if app.keepAwakeState == .failed {
            icon = "exclamationmark.triangle.fill"
            reason = L10n.t("防睡眠未生效：caffeinate 未能启动",
                            "Keep-awake not running: caffeinate failed to start")
        } else {
            icon = "bolt.slash.fill"
            if app.pausedLowBattery {
                if let pct = app.batteryPercent {
                    reason = L10n.t("已暂停 · 低电量 \(pct)%", "Paused · low battery (\(pct)%)")
                } else {
                    reason = L10n.t("已暂停 · 低电量", "Paused · low battery")
                }
            } else {
                reason = L10n.t("已暂停 · 息屏且断网", "Paused · display off & offline")
            }
        }
        return HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 9))
            Text(reason)
                .font(.caption2)
        }
        .foregroundStyle(amber)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(amber.opacity(colorScheme == .dark ? 0.16 : 0.10), in: Capsule())
    }

    private func keepAwakeChips(now: Date) -> some View {
        HStack(spacing: 6) {
            ForEach(KeepAwakeDuration.allCases) { d in
                keepAwakeChip(d)
            }
            Spacer(minLength: 0)
            if let exp = config.keepAwakeExpiresAt {
                Text(L10n.t("剩 \(Policy.remainingLabel(until: exp, now: now))",
                            "\(Policy.remainingLabel(until: exp, now: now)) left"))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func keepAwakeChip(_ d: KeepAwakeDuration) -> some View {
        let selected = config.keepAwake && config.keepAwakeDuration == d
        return Button {
            app.setKeepAwakeDuration(d)
        } label: {
            Text(keepAwakeChipLabel(d))
                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundColor(selected ? .white : .primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.06)))
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 12)
    }

    private func keepAwakeChipLabel(_ d: KeepAwakeDuration) -> String {
        switch d {
        case .indefinite: return L10n.t("一直", "Always")
        case .oneHour: return "1h"
        case .twoHours: return "2h"
        case .fiveHours: return "5h"
        case .eightHours: return "8h"
        }
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: 6) {
            Button {
                if let delegate = AppDelegate.shared {
                    delegate.lockNow()
                } else {
                    Policy.lockScreenNow()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text(L10n.t("立即锁屏", "Lock Now"))
                        .font(.caption.weight(.medium))
                    Text("⌃⌘Q")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .hoverHighlight(cornerRadius: 12)
            .help(L10n.t("立即锁定屏幕（也可用系统快捷键 ⌃⌘Q）",
                         "Lock the screen right now (macOS shortcut ⌃⌘Q)"))

            Spacer(minLength: 0)

            footerButton(icon: "gearshape",
                         title: L10n.t("设置…", "Settings…")) {
                AppDelegate.shared?.showSettings()
            }
            footerButton(icon: nil,
                         title: L10n.t("退出", "Quit")) {
                NSApp.terminate(nil)
            }
        }
    }

    /// Subtle popover footer control: secondary text, optional SF Symbol,
    /// soft pill highlight on hover (native popover look, not a blue link).
    private func footerButton(icon: String?, title: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10))
                }
                Text(title)
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
        .hoverHighlight(cornerRadius: 12)
        .help(title)
    }
}

// MARK: - hover highlight

/// Soft overlay highlight while the pointer is over an interactive control
/// (pills, chips, footer buttons) — the standard popover affordance without
/// turning everything into a blue link.
private struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.primary.opacity(hovering ? 0.10 : 0))
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat = 7) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius))
    }
}
