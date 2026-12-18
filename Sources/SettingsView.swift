// SettingsView.swift — settings window (500 pt, grouped form, zh/en).
//
// Sections: live status banner (+ display-sleep override banner), auto-lock
// schedule (scenario presets, 24-hour day/night bar, whole-hour daytime
// window, curated idle pickers), keep awake (guards + battery threshold),
// general (menu bar timer, start at login), and about (running version +
// update check/install via Updater). The natural height of all five sections
// exceeds most screens; the window hosts this view with a clamped height and
// the grouped form scrolls inside.

import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var app: AppState
    @ObservedObject var config: Config
    @State private var startAtLogin = LoginItem.isEnabled()
    // Version display + update check (auto-checks once on window open).
    @StateObject private var updater = Updater()

    init(app: AppState = .shared) {
        self.app = app
        self.config = app.config
    }

    var body: some View {
        // Refreshed every second while the window is visible (countdowns,
        // the day/night "now" marker, the active-row pill).
        let _ = app.refreshTick
        let now = app.previewNow ?? Date()
        let overrideActive = Policy.activeOverrideMinutes(config: config, now: now) != nil

        Form {
            Section(L10n.t("当前状态", "Current Status")) {
                liveStatus(now: now)
                conflictBanners(now: now)
            }

            Section(L10n.t("自动锁屏日程", "Auto-Lock Schedule")) {
                scheduleSection(now: now, overrideActive: overrideActive)
            }

            Section(L10n.t("保持系统唤醒", "Keep Awake")) {
                keepAwakeSection
            }

            Section(L10n.t("通用", "General")) {
                generalSection
            }

            Section(L10n.t("关于", "About")) {
                aboutSection
            }
        }
        .formStyle(.grouped)
        .onAppear { updater.autoCheckIfNeeded() }
        // Width fixed; height is managed by the hosting window (clamped to
        // the screen) and the form scrolls when the content is taller.
        .frame(width: 500)
        // If an explicit schedule edit makes the active schedule equal the
        // live temporary override, drop the now-redundant override.
        .onChange(of: config.enabled) { _ in app.clearOverrideIfMatchingSchedule() }
        .onChange(of: config.acIdleMinutes) { _ in app.clearOverrideIfMatchingSchedule() }
        .onChange(of: config.batteryIdleMinutes) { _ in app.clearOverrideIfMatchingSchedule() }
        .onChange(of: config.nightIdleMinutes) { _ in app.clearOverrideIfMatchingSchedule() }
    }

    // MARK: section 1 — live status banner

    @ViewBuilder
    private func liveStatus(now: Date) -> some View {
        let override = Policy.activeOverrideMinutes(config: config, now: now)
        HStack(alignment: .top, spacing: 8) {
            Text(L10n.t("自动锁屏", "Auto-lock"))
                .font(.callout.weight(.medium))
                .frame(width: 84, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let override {
                    Text(overrideStatusLine(now: now, override: override))
                        .foregroundStyle(amber)
                } else if config.enabled {
                    statusLineText(now: now)
                } else {
                    Text(L10n.t("已停用，不会自动锁屏", "Disabled — no auto-lock"))
                }
            }
            .font(.callout)
            Spacer(minLength: 0)
            if override != nil {
                Button(L10n.t("恢复日程", "Resume schedule")) {
                    app.cancelOverride()
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)

        HStack(alignment: .top, spacing: 8) {
            Text(L10n.t("保持唤醒", "Keep awake"))
                .font(.callout.weight(.medium))
                .frame(width: 84, alignment: .leading)
            Text(keepAwakeStatusText(now: now))
                .font(.callout)
                .foregroundStyle(app.keepAwakeState == .paused || app.keepAwakeState == .failed ? amber : .primary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
    }

    /// Schedule line without an override: an active rule reads
    /// "Lock after 20 min idle · day · AC power"; a configured `0` (Never)
    /// must say so explicitly instead of an implied infinite timeout.
    private func statusLineText(now: Date) -> Text {
        let minutes = app.effectiveMinutes(now: now)
        let source = sourceText(now: now)
        if minutes == 0 {
            return Text(L10n.t("不自动锁屏（\(source)）",
                               "Never auto-lock · \(source)"))
        }
        return Text(L10n.t("闲置 \(Policy.idleMinutesLabel(minutes))后锁屏（\(source)）",
                           "Lock after \(Policy.idleMinutesLabel(minutes)) idle · \(source)"))
    }

    /// Live-banner line for an active override ("Temp 2 min (was 20 min) · 1h 58m left").
    private func overrideStatusLine(now: Date, override: Int) -> String {
        let remain: String
        if let exp = config.overrideExpiresAt {
            remain = L10n.t("剩 \(Policy.remainingLabel(until: exp, now: now))",
                            "\(Policy.remainingLabel(until: exp, now: now)) left")
        } else {
            remain = L10n.t("手动恢复", "manual revert")
        }
        let orig = config.enabled
            ? L10n.t("原 \(Policy.lockRuleLabel(app.scheduleMinutes(now: now)))",
                     "schedule \(Policy.lockRuleLabel(app.scheduleMinutes(now: now)))")
            : L10n.t("日程已停用", "schedule off")
        let overrideText = override == 0
            ? L10n.t("临时不锁屏", "Temp never-lock")
            : L10n.t("临时 \(Policy.idleMinutesLabel(override))",
                     "Temp \(Policy.idleMinutesLabel(override))")
        return L10n.t("\(overrideText)（\(orig)）· \(remain)",
                      "\(overrideText) (\(orig)) · \(remain)")
    }

    private func sourceText(now: Date) -> String {
        let day = Policy.isDaytime(config, date: now)
        let period = day ? L10n.t("白天", "Day") : L10n.t("夜间", "Night")
        var power = ""
        if day {
            power = app.onAC ? L10n.t("接电源", "AC") : L10n.t("电池", "Battery")
            if !app.onAC, let pct = app.batteryPercent {
                power += " \(pct)%"
            }
        }
        return power.isEmpty ? period : "\(period) · \(power)"
    }

    private func keepAwakeStatusText(now: Date) -> String {
        switch app.keepAwakeState {
        case .off:
            return L10n.t("未开启", "Not running")
        case .active:
            if let exp = config.keepAwakeExpiresAt {
                return L10n.t("运行中 · 剩 \(Policy.remainingLabel(until: exp, now: now))",
                              "Running · \(Policy.remainingLabel(until: exp, now: now)) left")
            }
            return L10n.t("运行中 · 一直", "Running · always")
        case .paused:
            // " · " separator, no nested parentheses.
            if app.pausedLowBattery {
                if let pct = app.batteryPercent {
                    return L10n.t("已暂停 · 低电量 \(pct)%", "Paused · low battery (\(pct)%)")
                }
                return L10n.t("已暂停 · 低电量", "Paused · low battery")
            }
            return L10n.t("已暂停 · 息屏且断网", "Paused · display off & offline")
        case .failed:
            return L10n.t("未运行（caffeinate 启动失败）", "Not running (caffeinate failed to start)")
        }
    }

    // Displaysleep status cards: one per (power source, displaysleep) pair
    // shorter than a lock rule. By default LockKeeper overrides macOS
    // displaysleep automatically via an idle-gated IOKit assertion (shown as
    // a calm informational note); only if acquiring that assertion fails on
    // the active power source does it fall back to an amber warning + Open.
    @ViewBuilder
    private func conflictBanners(now: Date) -> some View {
        let conflicts = Policy.summarizedDisplaySleepConflicts(
            config: config,
            overrideMinutes: Policy.activeOverrideMinutes(config: config, now: now),
            onAC: app.onAC,
            displaySleepAC: app.displaySleepAC,
            displaySleepBattery: app.displaySleepBattery)
        ForEach(conflicts, id: \.self) { conflict in
            if app.displayOverrideState == .failed && conflict.onAC == app.onAC {
                failedConflictBanner(conflict)
            } else {
                autoOverrideInfoBanner(conflict)
            }
        }
    }

    private func autoOverrideInfoBanner(_ conflict: DisplaySleepConflict) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(autoOverrideBannerTitle(conflict))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Text(autoOverrideBannerDetail(conflict))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    private func failedConflictBanner(_ conflict: DisplaySleepConflict) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(amber)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(conflictBannerTitle(conflict))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.t("自动覆盖未能生效。请在系统设置的「锁定屏幕」中调大「关闭显示器」的时间，并把「要求密码」设为「立即」。",
                            "Automatic override could not start. Raise “Turn Display Off” in System Settings › Lock Screen, and set “Require password” to immediately."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(L10n.t("打开设置", "Open")) {
                Policy.openLockScreenSettings()
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private func autoOverrideBannerTitle(_ conflict: DisplaySleepConflict) -> String {
        let prefix = conflict.onAC ? L10n.t("接电源时", "On AC power")
                                   : L10n.t("使用电池时", "On battery")
        return L10n.t("\(prefix)，macOS 设为 \(conflict.displaySleepMinutes) 分钟关闭显示器，LockKeeper 会自动覆盖。",
                      "\(prefix), macOS sleeps the display after \(conflict.displaySleepMinutes) min — overridden automatically.")
    }

    private func autoOverrideBannerDetail(_ conflict: DisplaySleepConflict) -> String {
        if conflict.lockMinutes == 0 {
            return L10n.t("「从不锁屏」生效期间显示器会保持亮屏（直到你手动锁屏）。",
                          "The display stays on while never-lock is active (until you lock manually).")
        }
        let dur = Policy.idleMinutesLabel(conflict.lockMinutes)
        return L10n.t("显示器会保持亮屏直到 \(dur)锁屏触发（播放视频或会议时不打断）。",
                      "Stays on until the \(dur) lock fires (never interrupts video or meetings).")
    }

    private func conflictBannerTitle(_ conflict: DisplaySleepConflict) -> String {
        let prefix: String
        if conflict.onAC {
            prefix = L10n.t("接电源时", "On AC power")
        } else {
            prefix = L10n.t("使用电池时", "On battery")
        }
        let lockText: String
        if conflict.lockMinutes == 0 {
            lockText = L10n.t("「从不锁屏」设置", "your never-lock setting")
        } else {
            lockText = L10n.t("\(Policy.idleMinutesLabel(conflict.lockMinutes))锁屏",
                              "the \(Policy.idleMinutesLabel(conflict.lockMinutes)) lock")
        }
        return L10n.t("\(prefix)，macOS 将在 \(conflict.displaySleepMinutes) 分钟后关闭显示器，早于 \(lockText)。",
                      "\(prefix), macOS turns off the display after \(conflict.displaySleepMinutes) min — earlier than \(lockText).")
    }

    private var amber: Color {
        colorScheme == .dark
            ? Color(red: 0.98, green: 0.72, blue: 0.24)
            : Color(red: 0.82, green: 0.44, blue: 0.02)
    }

    /// Active pill ink: plain accent is too dark against the tinted capsule
    /// in dark mode, so blend 35 % white into it; light mode keeps accent.
    private var activePillText: Color {
        colorScheme == .dark
            ? Color(nsColor: NSColor.controlAccentColor
                .blended(withFraction: 0.35, of: .white) ?? .controlAccentColor)
            : Color.accentColor
    }
    @Environment(\.colorScheme) private var colorScheme

    // MARK: section 2 — auto-lock schedule

    @ViewBuilder
    private func scheduleSection(now: Date, overrideActive: Bool) -> some View {
        Toggle(L10n.t("启用自动锁屏日程", "Enable auto-lock schedule"), isOn: $config.enabled)

        presetCards

        DayNightBar(start: config.dayStartHour, end: config.dayEndHour, now: now)
            .opacity(config.enabled ? 1 : 0.45)
            .disabled(!config.enabled)

        daytimeWindowRow

        // While a temporary override governs, no schedule row is in charge:
        // the Active pill would lie, so it is suppressed.
        idlePickerRow(title: L10n.t("白天 · 接电源", "Day · AC power"),
                      binding: $config.acIdleMinutes,
                      isActiveRow: config.enabled && !overrideActive
                          && Policy.isDaytime(config, date: now) && app.onAC)
        idlePickerRow(title: L10n.t("白天 · 电池", "Day · battery"),
                      binding: $config.batteryIdleMinutes,
                      isActiveRow: config.enabled && !overrideActive
                          && Policy.isDaytime(config, date: now) && !app.onAC)
        idlePickerRow(title: L10n.t("夜间", "Night"),
                      binding: $config.nightIdleMinutes,
                      isActiveRow: config.enabled && !overrideActive
                          && !Policy.isDaytime(config, date: now))
    }

    private var presetCards: some View {
        let matched = Policy.scenarioPreset(matching: config)
        return HStack(spacing: 8) {
            ForEach(Policy.scenarioPresets, id: \.id) { preset in
                presetCard(preset, selected: matched?.id == preset.id)
            }
        }
    }

    private func presetCard(_ preset: ScenarioPreset, selected: Bool) -> some View {
        Button {
            config.acIdleMinutes = preset.ac
            config.batteryIdleMinutes = preset.battery
            config.nightIdleMinutes = preset.night
            config.enabled = true
        } label: {
            // One line per rule so no language ever truncates mid-term.
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.t(preset.zhName, preset.enName))
                    .font(.callout.weight(.semibold))
                Text(L10n.t("电源 \(Policy.shortDurationLabel(minutes: preset.ac))",
                            "AC \(Policy.shortDurationLabel(minutes: preset.ac))"))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(L10n.t("电池 \(Policy.shortDurationLabel(minutes: preset.battery))",
                            "Batt \(Policy.shortDurationLabel(minutes: preset.battery))"))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(L10n.t("夜间 \(Policy.shortDurationLabel(minutes: preset.night))",
                            "Night \(Policy.shortDurationLabel(minutes: preset.night))"))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05)))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.6) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(L10n.t("应用这套闲置时长，并启用自动锁屏日程",
                     "Apply these idle timeouts and enable the auto-lock schedule"))
    }

    private var daytimeWindowRow: some View {
        HStack(spacing: 8) {
            Text(L10n.t("白天时段", "Daytime"))
                .font(.callout)
            Spacer(minLength: 0)
            Picker("", selection: $config.dayStartHour) {
                ForEach(0..<24, id: \.self) { h in Text(hourLabel(h)).tag(h) }
            }
            .labelsHidden()
            .frame(width: 92, alignment: .trailing)
            Text("–")
                .foregroundStyle(.secondary)
            Picker("", selection: $config.dayEndHour) {
                ForEach(0..<24, id: \.self) { h in Text(hourLabel(h)).tag(h) }
            }
            .labelsHidden()
            .frame(width: 92, alignment: .trailing)
        }
        .foregroundStyle(config.enabled ? Color.primary : Color.secondary)
        .disabled(!config.enabled)
    }

    private func hourLabel(_ h: Int) -> String {
        String(format: "%02d:00", h)
    }

    private func idlePickerRow(title: String, binding: Binding<Int>, isActiveRow: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.callout)
            if isActiveRow {
                Text(L10n.t("生效中", "Active"))
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())
                    .foregroundStyle(activePillText)
            }
            Spacer(minLength: 0)
            Picker("", selection: binding) {
                ForEach(Policy.idleMinutesOptions(current: binding.wrappedValue), id: \.self) { m in
                    Text(Policy.idleMinutesLabel(m)).tag(m)
                }
            }
            .labelsHidden()
            // Trailing-aligned so the control's right edge sits exactly on
            // the row edge — the same x the toggles' switches end at.
            .frame(width: 112, alignment: .trailing)
        }
        .foregroundStyle(config.enabled ? Color.primary : Color.secondary)
        .disabled(!config.enabled)
    }

    // MARK: section 3 — keep awake

    @ViewBuilder
    private var keepAwakeSection: some View {
        Toggle(L10n.t("启用", "Enable"), isOn: Binding(
            get: { config.keepAwake },
            set: { app.setKeepAwakeEnabled($0) }
        ))
        Text(L10n.t("后台任务与网络保持运行，屏幕仍按日程自动锁屏。",
                    "Background work and the network keep running; the screen still locks on schedule."))
            .font(.footnote)
            .foregroundStyle(.secondary)

        Group {
            Toggle(L10n.t("息屏且断网时暂停", "Pause when display is off & offline"),
                   isOn: $config.pauseWhenScreensOffOffline)
            Text(L10n.t("离开时让 Mac 正常睡眠，屏幕唤醒或联网后自动继续防睡眠。",
                        "Lets the Mac actually sleep while you are away; resumes on display wake or network return."))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Toggle(isOn: $config.stopOnLowBattery) {
                HStack(spacing: 8) {
                    Text(L10n.t("低电量时暂停", "Pause on low battery"))
                    Spacer(minLength: 0)
                    Picker("", selection: $config.lowBatteryThreshold) {
                        ForEach(Policy.lowBatteryThresholdOptions(current: config.lowBatteryThreshold),
                                id: \.self) { pct in
                            Text("≤ \(pct)%").tag(pct)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 84)
                    .disabled(!config.stopOnLowBattery)
                }
            }
            Text(L10n.t("只用电池且电量不高于阈值时暂停防睡眠，插电或回充后自动恢复。",
                        "Pauses keep-awake on battery at or below the threshold; resumes automatically on AC."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(config.keepAwake ? Color.primary : Color.secondary)
        .disabled(!config.keepAwake)
    }

    // MARK: section 4 — general

    @ViewBuilder
    private var generalSection: some View {
        Toggle(L10n.t("在菜单栏显示锁屏时间", "Show lock timer in menu bar"),
               isOn: $config.showTimerInMenuBar)
        Text(L10n.t("在图标旁显示当前生效的锁屏时长，临时覆盖期间为琥珀色。",
                    "Shows the effective lock timeout next to the icon; amber during a temporary override."))
            .font(.footnote)
            .foregroundStyle(.secondary)

        Toggle(L10n.t("提示占用屏幕/休眠的其他应用", "Flag other apps keeping the Mac awake"),
               isOn: $config.showSleepBlockers)
        Text(L10n.t("其他应用持有亮屏或防休眠 assertion 超过 5 分钟时，在图标上加红点并在弹窗中列出；亮屏 assertion 会让屏幕不熄灭、自动锁屏也可能不触发。",
                    "When another app holds a display or sleep assertion for 5+ minutes, marks the icon with a red dot and lists it in the popover. A display assertion keeps the screen on and can stop the auto-lock from firing."))
            .font(.footnote)
            .foregroundStyle(.secondary)

        Text(L10n.t("提示：Option+点击或右键菜单栏图标可一键切换保持唤醒。",
                    "Tip: Option-click or right-click the menu bar icon to toggle Keep Awake."))
            .font(.footnote)
            .foregroundStyle(.secondary)

        Toggle(L10n.t("登录时自动启动", "Start at Login"), isOn: $startAtLogin)
            .onChange(of: startAtLogin) { on in
                if on { LoginItem.install() } else { LoginItem.uninstall() }
                startAtLogin = LoginItem.isEnabled()
            }
        Text(L10n.t("登录后自动启动；意外退出会自动恢复，正常退出则保持关闭。",
                    "Starts at login; relaunches after a crash, stays quit after a normal quit."))
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    // MARK: section 5 — about (version + update check)

    @ViewBuilder
    private var aboutSection: some View {
        HStack(spacing: 8) {
            Text(L10n.t("版本", "Version"))
            Spacer(minLength: 0)
            Text(AppVersion.current)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        updateRow

        if case .available = updater.state {
            HStack(spacing: 8) {
                Text(L10n.t("下载自发布镜像并校验签名，替换后自动重启。",
                            "Downloads from the release mirror, verifies the seal, relaunches."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(L10n.t("查看发布页", "Release page")) {
                    if let url = updater.releasePageURL { NSWorkspace.shared.open(url) }
                }
                .controlSize(.small)
            }
        }

        if Updater.isHomebrewManaged {
            Text(L10n.t("提示：此副本由 Homebrew 管理，也可运行 brew upgrade --cask jsvisa/tap/lockkeeper 更新。",
                        "Tip: this copy is Homebrew-managed — brew upgrade --cask jsvisa/tap/lockkeeper updates it too."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// One row per state: what is happening on the left, the single matching
    /// action on the right (mirrors the live-status rows' label/aux layout).
    @ViewBuilder
    private var updateRow: some View {
        HStack(spacing: 8) {
            switch updater.state {
            case .idle:
                Text(lastCheckedLabel)
                Spacer(minLength: 0)
                Button(L10n.t("检查更新", "Check for Updates")) { updater.check() }
                    .controlSize(.small)
            case .checking:
                ProgressView()
                    .controlSize(.small)
                Text(L10n.t("正在检查更新…", "Checking for updates…"))
                Spacer(minLength: 0)
            case .upToDate:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                    Text(L10n.t("已是最新版本", "Up to date"))
                }
                Spacer(minLength: 0)
                Button(L10n.t("再次检查", "Re-check")) { updater.check() }
                    .controlSize(.small)
            case .available(let latest):
                Text(L10n.t("发现新版本 \(latest)（当前 \(AppVersion.current)）",
                            "New version \(latest) available (current \(AppVersion.current))"))
                    .font(.callout.weight(.medium))
                Spacer(minLength: 0)
                Button(L10n.t("立即更新", "Update Now")) { updater.installUpdate() }
                    .controlSize(.small)
            case .downloading:
                ProgressView()
                    .controlSize(.small)
                Text(L10n.t("正在下载新版本…", "Downloading update…"))
                Spacer(minLength: 0)
            case .installing:
                ProgressView()
                    .controlSize(.small)
                Text(L10n.t("正在校验并替换应用，即将自动重启…",
                            "Verifying and replacing the app, restarting shortly…"))
                Spacer(minLength: 0)
            case .failed(let failure):
                Text(failureText(failure))
                    .foregroundStyle(amber)
                Spacer(minLength: 0)
                Button(L10n.t("重试", "Retry")) { updater.check() }
                    .controlSize(.small)
            }
        }
        .font(.callout)
    }

    private var lastCheckedLabel: String {
        guard let at = updater.lastChecked else {
            return L10n.t("尚未检查过更新", "Never checked for updates")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        let rel = formatter.localizedString(for: at, relativeTo: Date())
        return L10n.t("上次检查：\(rel)", "Last checked: \(rel)")
    }

    private func failureText(_ failure: Updater.Failure) -> String {
        switch failure {
        case .network:
            L10n.t("检查失败：网络不可用或超时。", "Check failed: network unavailable or timed out.")
        case .malformed:
            L10n.t("检查失败：GitHub API 响应格式异常。", "Check failed: unexpected GitHub API response.")
        case .badResponse(let code):
            L10n.t("检查失败：GitHub API 返回 \(code)。", "Check failed: GitHub API returned \(code).")
        case .badTag(let tag):
            L10n.t("检查失败：无法识别版本号 \(tag)。", "Check failed: unrecognizable version tag \(tag).")
        case .notAppBundle:
            L10n.t("无法自动更新：当前不是从 .app 包运行的。", "Cannot self-update: not running from an .app bundle.")
        case .notWritable:
            L10n.t("无法自动更新：应用所在目录没有写权限。", "Cannot self-update: the app folder is not writable.")
        case .downloadFailed:
            L10n.t("下载失败，请稍后重试或从发布页手动下载。", "Download failed — retry later or use the release page.")
        case .verifyFailed:
            L10n.t("校验失败：下载包签名无效，已中止更新。", "Verification failed: invalid code seal, update aborted.")
        case .versionMismatch:
            L10n.t("校验失败：下载版本与发布版本不一致，已中止更新。", "Verification failed: downloaded version mismatch, update aborted.")
        }
    }
}

// MARK: - 24-hour day/night bar

/// Bar + exact fractional tick labels (0/6/12/18/24) + a small sun/moon
/// legend. Labels sit at GeometryReader fractions so they align with the
/// spans exactly (an HStack+Spacer layout puts "6" left of 06:00 because
/// "0" and "24" have different widths).
struct DayNightBar: View {
    let start: Int
    let end: Int
    let now: Date

    private var daySpans: [(Int, Int)] {
        if start == end { return [] }
        if start < end { return [(start, end)] }
        return [(start, 24), (0, end)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                // The sun carries the accent so the legend visually maps
                // Day -> the accent-tinted day span; night stays gray like
                // the empty track.
                HStack(spacing: 4) {
                    Image(systemName: "sun.max.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.t("白天", "Day"))
                }
                HStack(spacing: 4) {
                    Image(systemName: "moon.fill")
                    Text(L10n.t("夜间", "Night"))
                }
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            bar
        }
        .padding(.vertical, 2)
    }

    /// Bar (16 pt) + a 16 pt lane of tick labels: "0" anchored flush to the
    /// bar's leading edge, "24" flush to its trailing edge, and the middle
    /// labels centered on their exact fractional positions (6 → 06:00 …).
    private var bar: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let barH = geo.size.height - 16
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.12))
                    ForEach(daySpans, id: \.0) { s, e in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.accentColor.opacity(0.40))
                            .frame(width: max(0, w * CGFloat(e - s) / 24), height: barH)
                            .offset(x: w * CGFloat(s) / 24)
                    }
                    // "Now" needle
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: 2, height: barH + 4)
                        .offset(x: min(w - 2, max(0, w * nowFraction - 1)), y: -2)
                        .shadow(color: Color.black.opacity(0.25), radius: 1, y: 0)
                }
                .frame(height: barH)

                // Edge labels: HStack + Spacers pin "0" to the leading edge
                // and "24" to the trailing edge (no half-clipped characters).
                Color.clear
                    .overlay(
                        HStack(spacing: 0) {
                            Text("0")
                            Spacer(minLength: 0)
                            Text("24")
                        }
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    )
                    .frame(height: 16)
                    .offset(y: barH)

                // Middle labels at exact fractions.
                ForEach(Self.middleTicks, id: \.fraction) { tick in
                    Text(tick.label)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .position(x: w * tick.fraction, y: barH + 8)
                }
            }
        }
        .frame(height: 32)
    }

    private static let middleTicks: [(fraction: Double, label: String)] = [
        (0.25, "6"), (0.5, "12"), (0.75, "18"),
    ]

    private var nowFraction: CGFloat {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        return CGFloat(Double(hour) + Double(minute) / 60.0) / 24.0
    }
}
