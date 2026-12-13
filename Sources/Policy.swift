// Policy.swift — pure scheduling/override logic (unit-tested) plus the
// small shell helpers that talk to pmset / defaults / lock screen.

import AppKit
import Darwin
import Foundation

// Actual keep-awake runtime state driving the menu bar icon. `.off` means
// configured off; `.active` means caffeinate is actually running; `.paused`
// means configured on but held off by a guard (low battery, or screens off
// + offline); `.failed` means configured on but caffeinate could not be
// spawned (or died) — rendered like `.paused` and reported honestly in text.
enum KeepAwakeRuntimeState: Equatable {
    case off
    case active
    case paused
    case failed
}

// A macOS displaysleep setting that would turn the display (and thus the
// screen saver / lock) off before LockKeeper's configured idle timeout.
struct DisplaySleepConflict: Equatable, Hashable {
    let onAC: Bool
    let displaySleepMinutes: Int // macOS displaysleep; 0 = never
    let lockMinutes: Int         // LockKeeper's effective timeout
}

// One scenario preset card in Settings.
struct ScenarioPreset: Equatable {
    let id: String
    let zhName: String
    let enName: String
    let ac: Int
    let battery: Int
    let night: Int
}

enum Policy {
    // MARK: day/night window

    static func isDaytime(_ c: Config, date: Date = Date()) -> Bool {
        let h = Calendar.current.component(.hour, from: date)
        let s = c.dayStartHour, e = c.dayEndHour
        // Supports a wrapped window (start > end), e.g. 22:00-06:00.
        return s <= e ? (h >= s && h < e) : (h >= s || h < e)
    }

    /// Next instant the current period (day or night) ends — used by the
    /// "end of period" override preset. Handles wrapped midnight windows.
    static func nextPeriodBoundary(config c: Config, from date: Date) -> Date {
        let cal = Calendar.current
        let targetHour = isDaytime(c, date: date) ? c.dayEndHour : c.dayStartHour
        var comps = cal.dateComponents([.year, .month, .day], from: date)
        comps.hour = targetHour
        comps.minute = 0
        comps.second = 0
        guard let candidate = cal.date(from: comps) else { return date }
        if candidate > date { return candidate }
        return cal.date(byAdding: .day, value: 1, to: candidate) ?? date
    }

    // MARK: temporary lock override

    /// Effective override minutes at `now`: nil when following the schedule
    /// or when the override has already expired.
    static func activeOverrideMinutes(config c: Config, now: Date) -> Int? {
        guard let m = c.overrideIdleMinutes else { return nil }
        if let exp = c.overrideExpiresAt, now >= exp { return nil }
        return m
    }

    // MARK: idle timeout

    static func idleSeconds(_ c: Config, date: Date = Date()) -> Int {
        idleSeconds(c, onAC: onAC(), date: date)
    }

    // Pure core (no shell-outs) so tests can cover the scheduling matrix.
    // A 0-minute value (or a disabled schedule) naturally yields 0 = never.
    static func idleSeconds(_ c: Config, onAC: Bool, date: Date) -> Int {
        guard c.enabled else { return 0 }
        if isDaytime(c, date: date) {
            return (onAC ? c.acIdleMinutes : c.batteryIdleMinutes) * 60
        }
        return c.nightIdleMinutes * 60
    }

    /// Schedule + temporary override combined. An active override always
    /// wins; otherwise the scheduled AC/battery/night timeout applies.
    static func effectiveIdleSeconds(_ c: Config, onAC: Bool, date: Date) -> Int {
        if let m = activeOverrideMinutes(config: c, now: date) { return m * 60 }
        return idleSeconds(c, onAC: onAC, date: date)
    }

    static func effectiveIdleSeconds(_ c: Config, date: Date = Date()) -> Int {
        effectiveIdleSeconds(c, onAC: onAC(), date: date)
    }

    // MARK: compact labels (menu bar timer, pills, pickers)

    /// Crisp menu bar label: 0 -> "∞", < 60 -> "20m", whole hours -> "1h".
    static func shortDurationLabel(minutes: Int) -> String {
        if minutes <= 0 { return "∞" }
        if minutes < 60 { return "\(minutes)m" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    /// Localized countdown until `end` (e.g. "1h 58m"), rounded
    /// up so a timer never reads "0m" while still running.
    static func remainingLabel(until end: Date, now: Date, isZh: Bool = L10n.isZh) -> String {
        let secs = max(0, Int(end.timeIntervalSince(now).rounded()))
        let mins = (secs + 59) / 60
        let h = mins / 60, m = mins % 60
        if isZh {
            if mins < 1 { return "不足 1 分钟" }
            if h == 0 { return "\(m) 分钟" }
            if m == 0 { return "\(h) 小时" }
            return "\(h) 小时 \(m) 分"
        } else {
            if mins < 1 { return "<1m" }
            if h == 0 { return "\(m)m" }
            if m == 0 { return "\(h)h" }
            return "\(h)h \(m)m"
        }
    }

    /// Picker options for the idle timeouts; a legacy custom value that is
    /// not in the curated list is appended so it stays visible and exact.
    static func idleMinutesOptions(current: Int) -> [Int] {
        let base = [1, 2, 5, 10, 15, 20, 30, 60, 120, 0]
        return base.contains(current) ? base : (base + [current]).sorted { a, b in
            if a == 0 { return false }
            if b == 0 { return true }
            return a < b
        }
    }

    /// Localized label for an idle timeout picker option (0 = never).
    static func idleMinutesLabel(_ minutes: Int, isZh: Bool = L10n.isZh) -> String {
        if minutes == 0 { return isZh ? "从不" : "Never" }
        if minutes % 60 == 0 {
            return isZh ? "\(minutes / 60) 小时" : "\(minutes / 60) hour\(minutes == 60 ? "" : "s")"
        }
        return isZh ? "\(minutes) 分钟" : "\(minutes) min"
    }

    /// A schedule rule spoken as a lock behavior: 0 reads "never auto-lock"
    /// (never just "Never"), any other value uses the plain picker label.
    /// Used wherever a schedule rule is named in prose ("formerly: never
    /// auto-lock", "Schedule: never auto-lock").
    static func lockRuleLabel(_ minutes: Int, isZh: Bool = L10n.isZh) -> String {
        minutes == 0 ? (isZh ? "从不锁屏" : "never auto-lock") : idleMinutesLabel(minutes, isZh: isZh)
    }

    /// Curated low-battery threshold options; legacy values are preserved.
    static func lowBatteryThresholdOptions(current: Int) -> [Int] {
        let base = [5, 10, 15, 20, 25, 30, 40, 50]
        return base.contains(current) ? base : (base + [current]).sorted()
    }

    // MARK: scenario presets

    static let scenarioPresets: [ScenarioPreset] = [
        ScenarioPreset(id: "balanced", zhName: "日常办公", enName: "Balanced",
                       ac: 20, battery: 5, night: 10),
        ScenarioPreset(id: "strict", zhName: "外勤安全", enName: "Strict",
                       ac: 5, battery: 2, night: 5),
        ScenarioPreset(id: "relaxed", zhName: "宅家宽松", enName: "Relaxed",
                       ac: 60, battery: 15, night: 30),
    ]

    /// The preset whose three timeout values match the config exactly, if any.
    static func scenarioPreset(matching c: Config) -> ScenarioPreset? {
        scenarioPresets.first {
            $0.ac == c.acIdleMinutes && $0.battery == c.batteryIdleMinutes
                && $0.night == c.nightIdleMinutes
        }
    }

    // MARK: keep-awake guards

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

    /// True when a timed keep-awake session has run out.
    static func keepAwakeExpired(expiresAt: Date?, now: Date) -> Bool {
        guard let exp = expiresAt else { return false }
        return now >= exp
    }

    // MARK: pmset -g batt parsing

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

    // MARK: pmset -g custom (displaysleep) parsing + conflict detection

    /// Reads the per-power-source `displaysleep` values from `pmset -g custom`.
    static func readDisplaySleep() -> (acMinutes: Int?, batteryMinutes: Int?) {
        guard let path = pmsetPath else { return (nil, nil) }
        return parseDisplaySleep(runCmd(path, ["-g", "custom"]))
    }

    /// Parses `pmset -g custom` output (pure). Sections start with a
    /// "Battery Power:" / "AC Power:" header line; each setting is a
    /// whitespace-separated `name value` pair, where `displaysleep 0`
    /// means the display never sleeps on that power source.
    static func parseDisplaySleep(_ output: String) -> (acMinutes: Int?, batteryMinutes: Int?) {
        var ac: Int?, battery: Int?
        var section: (isAC: Bool, isBattery: Bool) = (false, false)
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("AC Power:") {
                section = (true, false)
                continue
            }
            if line.hasPrefix("Battery Power:") {
                section = (false, true)
                continue
            }
            guard section.isAC || section.isBattery else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, parts[0] == "displaysleep" else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            guard let minutes = Int(value) else { continue }
            if section.isAC { ac = minutes } else { battery = minutes }
        }
        return (ac, battery)
    }

    /// Conflict on the power source currently in use: macOS would turn the
    /// display (and the lock chain with it) off before our timeout — or
    /// after 0 minutes never happens because the display sleeps first.
    static func displaySleepConflict(effectiveMinutes: Int, onAC: Bool,
                                     displaySleepAC: Int?, displaySleepBattery: Int?) -> DisplaySleepConflict? {
        let ds = onAC ? displaySleepAC : displaySleepBattery
        guard let ds, ds > 0 else { return nil }
        if effectiveMinutes == 0 || ds < effectiveMinutes {
            return DisplaySleepConflict(onAC: onAC,
                                        displaySleepMinutes: ds,
                                        lockMinutes: effectiveMinutes)
        }
        return nil
    }

    /// All scheduled-rule conflicts across BOTH power sources, so Settings
    /// can warn even when the Mac is currently plugged in: the day-AC rule
    /// is checked against the AC displaysleep, the day-battery rule against
    /// the battery displaysleep, and the night rule against both.
    static func scheduledDisplaySleepConflicts(config c: Config,
                                               displaySleepAC: Int?,
                                               displaySleepBattery: Int?) -> [DisplaySleepConflict] {
        guard c.enabled else { return [] }
        var out: [DisplaySleepConflict] = []
        let dayRules: [(onAC: Bool, minutes: Int)] = [
            (true, c.acIdleMinutes), (false, c.batteryIdleMinutes),
        ]
        for rule in dayRules {
            if let conflict = displaySleepConflict(effectiveMinutes: rule.minutes,
                                                   onAC: rule.onAC,
                                                   displaySleepAC: displaySleepAC,
                                                   displaySleepBattery: displaySleepBattery) {
                if !out.contains(conflict) { out.append(conflict) }
            }
        }
        // The night timeout applies on whichever power source is active.
        for onAC in [true, false] {
            if let conflict = displaySleepConflict(effectiveMinutes: c.nightIdleMinutes,
                                                   onAC: onAC,
                                                   displaySleepAC: displaySleepAC,
                                                   displaySleepBattery: displaySleepBattery) {
                if !out.contains(conflict) { out.append(conflict) }
            }
        }
        return out
    }

    /// Merged conflict cards for Settings: every scheduled-rule conflict
    /// across both power sources, plus the active override (if any) against
    /// the power source currently in use. Groups by
    /// (onAC, displaySleepMinutes) and keeps the LONGEST lock rule each
    /// display-sleep value would cut off — with `0` (Never) treated as the
    /// worst case — so the warning never understates the damage: with
    /// AC = 20m, Night = 10m and displaysleep 5m the card must say
    /// "earlier than the 20-min lock", not the 10-min one (raising Turn
    /// Display Off to 10m would still leave the 20m rule broken).
    static func summarizedDisplaySleepConflicts(config c: Config,
                                                overrideMinutes: Int?,
                                                onAC: Bool,
                                                displaySleepAC: Int?,
                                                displaySleepBattery: Int?) -> [DisplaySleepConflict] {
        var all = scheduledDisplaySleepConflicts(config: c,
                                                 displaySleepAC: displaySleepAC,
                                                 displaySleepBattery: displaySleepBattery)
        if let override = overrideMinutes,
           let conflict = displaySleepConflict(effectiveMinutes: override, onAC: onAC,
                                               displaySleepAC: displaySleepAC,
                                               displaySleepBattery: displaySleepBattery) {
            all.append(conflict)
        }
        func severity(_ lockMinutes: Int) -> Int {
            lockMinutes == 0 ? Int.max : lockMinutes
        }
        return Dictionary(grouping: all) { conflict in
            "\(conflict.onAC ? "ac" : "battery")-\(conflict.displaySleepMinutes)"
        }
        .values.compactMap {
            $0.max { severity($0.lockMinutes) < severity($1.lockMinutes) }
        }
        .sorted { a, b in
            if a.onAC != b.onAC { return a.onAC }
            return severity(b.lockMinutes) < severity(a.lockMinutes)
        }
    }

    // MARK: lock screen & settings deep link

    /// Locks the screen immediately via the login framework's
    /// `SACLockScreenImmediate`, falling back to `pmset displaysleepnow`.
    static func lockScreenNow() {
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) {
            typealias SACLockScreenImmediateFn = @convention(c) () -> Void
            if let sym = dlsym(handle, "SACLockScreenImmediate") {
                let lock = unsafeBitCast(sym, to: SACLockScreenImmediateFn.self)
                lock()
                return
            }
        }
        runProcess("/usr/bin/pmset", ["displaysleepnow"])
    }

    static func openLockScreenSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: screensaver idleTime read/write

    static func readCurrentIdleSeconds() -> Int {
        let s = runProcess("/usr/bin/defaults",
                           ["-currentHost", "read", "com.apple.screensaver", "idleTime"]).output
        guard let v = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return -1 }
        return v
    }

    @discardableResult
    static func writeIdleSeconds(_ sec: Int) -> Bool {
        runProcess("/usr/bin/defaults",
                   ["-currentHost", "write", "com.apple.screensaver",
                    "idleTime", "-int", String(sec)]).exit == 0
    }

    // MARK: process helpers

    /// Runs a process, returning its stdout and exit status; spawn failures
    /// log to the debug log and yield exit -1.
    @discardableResult
    private static func runProcess(_ path: String, _ args: [String]) -> (output: String, exit: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
        } catch {
            debugLog("runProcess(\(path)) failed: \(error)")
            return ("", -1)
        }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            debugLog("runProcess(\(path)) exit=\(p.terminationStatus)")
        }
        return (out, p.terminationStatus)
    }

    private static func runCmd(_ path: String, _ args: [String]) -> String {
        runProcess(path, args).output
    }

    /// Where debug lines go. The default appends to /tmp/lockkeeper.log (the
    /// same file the real app uses); tests and the preview renderer swap in
    /// a no-op so they never write to the user's log file.
    static var logSink: (String) -> Void = { line in
        guard let d = "\(line)\n".data(using: .utf8) else { return }
        let path = "/tmp/lockkeeper.log"
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            fh.write(d)
        } else {
            try? d.write(to: URL(fileURLWithPath: path))
        }
    }

    static func debugLog(_ s: String) {
        logSink("\(Date()) \(s)")
    }
}
