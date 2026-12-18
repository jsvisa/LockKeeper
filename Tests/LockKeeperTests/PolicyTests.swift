import XCTest
@testable import LockKeeper

final class PolicyTests: XCTestCase {
    // All fixtures use InMemoryDefaults — a process-local store with no disk
    // backing — so tests can never read or write the user's real
    // com.lockkeeper settings. A fresh store per fixture also makes
    // cross-fixture leakage impossible.
    private func makeConfig(enabled: Bool = true,
                            start: Int = 6, end: Int = 23,
                            ac: Int = 20, battery: Int = 5, night: Int = 10) -> Config {
        let c = Config(defaults: InMemoryDefaults())
        c.enabled = enabled
        c.dayStartHour = start
        c.dayEndHour = end
        c.acIdleMinutes = ac
        c.batteryIdleMinutes = battery
        c.nightIdleMinutes = night
        return c
    }

    // The debug sink appends to /tmp/lockkeeper.log — the same file the
    // user's real app writes — so the whole suite logs nowhere.
    override class func setUp() {
        super.setUp()
        Policy.logSink = { _ in }
    }

    override class func tearDown() {
        Policy.logSink = { _ in }
        super.tearDown()
    }

    private func date(hour h: Int, minute: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 12,
                                             hour: h, minute: minute))!
    }

    // MARK: daytime window (default 6 ..< 23)

    func testDaytimeBoundaries() {
        let c = makeConfig()
        XCTAssertFalse(Policy.isDaytime(c, date: date(hour: 5)), "hour before start")
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 6)), "start hour is daytime")
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 12)))
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 22)))
        XCTAssertFalse(Policy.isDaytime(c, date: date(hour: 23)), "end hour is exclusive")
        XCTAssertFalse(Policy.isDaytime(c, date: date(hour: 0)))
    }

    // MARK: window wrapping midnight (start > end)

    func testWrappedWindow() {
        let c = makeConfig(start: 22, end: 6)
        XCTAssertFalse(Policy.isDaytime(c, date: date(hour: 21)))
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 22)))
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 3)))
        XCTAssertTrue(Policy.isDaytime(c, date: date(hour: 5)))
        XCTAssertFalse(Policy.isDaytime(c, date: date(hour: 6)), "end hour is exclusive")
    }

    // MARK: idle timeout matrix

    func testIdleSecondsMatrix() {
        let c = makeConfig()
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 12)), 20 * 60)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: false, date: date(hour: 12)), 5 * 60)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 23)), 10 * 60)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: false, date: date(hour: 2)), 10 * 60)
    }

    func testDisabledMeansNeverLock() {
        let c = makeConfig(enabled: false)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 12)), 0)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: false, date: date(hour: 23)), 0)
    }

    func testIdleSecondsFollowsConfiguredMinutes() {
        let c = makeConfig(ac: 45, battery: 2, night: 30)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 9)), 45 * 60)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: false, date: date(hour: 9)), 2 * 60)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 23)), 30 * 60)
    }

    // A configured 0-minute value means "never lock" on that rule.
    func testZeroMinutesMeansNever() {
        let c = makeConfig(ac: 0, battery: 2, night: 10)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: true, date: date(hour: 12)), 0)
        XCTAssertEqual(Policy.idleSeconds(c, onAC: false, date: date(hour: 12)), 2 * 60)
    }

    // MARK: temporary override

    func testOverrideWinsOverSchedule() {
        let c = makeConfig()
        c.overrideIdleMinutes = 5
        c.overrideExpiresAt = nil
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: true, date: date(hour: 12)), 5 * 60)
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: false, date: date(hour: 23)), 5 * 60)
    }

    func testOverrideZeroMeansNeverLock() {
        let c = makeConfig()
        c.overrideIdleMinutes = 0
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: true, date: date(hour: 12)), 0)
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: false, date: date(hour: 2)), 0)
    }

    func testOverrideNilFollowsSchedule() {
        let c = makeConfig()
        c.overrideIdleMinutes = nil
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: true, date: date(hour: 12)), 20 * 60)
    }

    func testOverrideExpiry() {
        let c = makeConfig()
        let now = date(hour: 12)
        c.overrideIdleMinutes = 2
        c.overrideExpiresAt = now.addingTimeInterval(3600)
        XCTAssertEqual(Policy.activeOverrideMinutes(config: c, now: now), 2,
                       "active before expiry")
        XCTAssertEqual(Policy.activeOverrideMinutes(config: c, now: now.addingTimeInterval(3599)), 2)
        XCTAssertNil(Policy.activeOverrideMinutes(config: c, now: now.addingTimeInterval(3600)),
                     "expired exactly at the timestamp")
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: true, date: now.addingTimeInterval(3601)),
                       20 * 60, "schedule applies again after expiry")
    }

    func testOverrideWithoutExpiryIsManual() {
        let c = makeConfig()
        let now = date(hour: 12)
        c.overrideIdleMinutes = 15
        c.overrideExpiresAt = nil
        XCTAssertEqual(Policy.activeOverrideMinutes(config: c, now: now.addingTimeInterval(86400 * 30)),
                       15, "no expiry -> stays active")
    }

    func testOverrideBeatsDisabledSchedule() {
        let c = makeConfig(enabled: false)
        c.overrideIdleMinutes = 2
        XCTAssertEqual(Policy.effectiveIdleSeconds(c, onAC: true, date: date(hour: 12)), 2 * 60,
                       "a temporary override also works while the schedule is off")
    }

    // MARK: next period boundary (end-of-period override preset)

    func testNextPeriodBoundaryDaytime() {
        let c = makeConfig(start: 6, end: 23)
        // At noon the day ends at 23:00 the same calendar day.
        let boundary = Policy.nextPeriodBoundary(config: c, from: date(hour: 12))
        var cal = Calendar.current
        cal.timeZone = TimeZone.current
        let comps = cal.dateComponents([.day, .hour, .minute], from: boundary)
        XCTAssertEqual(comps.hour, 23)
        XCTAssertEqual(comps.minute, 0)
        XCTAssertEqual(comps.day, 12)
    }

    func testNextPeriodBoundaryNight() {
        let c = makeConfig(start: 6, end: 23)
        // At 23:30 the night ends at 06:00 the NEXT day.
        let boundary = Policy.nextPeriodBoundary(config: c, from: date(hour: 23, minute: 30))
        let cal = Calendar.current
        let comps = cal.dateComponents([.day, .hour], from: boundary)
        XCTAssertEqual(comps.hour, 6)
        XCTAssertEqual(comps.day, 13)
    }

    func testNextPeriodBoundaryWrappedMidnight() {
        // Day window 22:00-06:00 (wrapped): during the day portion (23:00)
        // the period ends at 06:00 next day; during night (12:00) it ends at
        // 22:00 the same day.
        let c = makeConfig(start: 22, end: 6)
        let boundaryAt23 = Policy.nextPeriodBoundary(config: c, from: date(hour: 23))
        let cal = Calendar.current
        let c1 = cal.dateComponents([.day, .hour], from: boundaryAt23)
        XCTAssertEqual(c1.hour, 6, "day period 22-06 ends at 06:00")
        XCTAssertEqual(c1.day, 13)

        let boundaryAtNoon = Policy.nextPeriodBoundary(config: c, from: date(hour: 12))
        let c2 = cal.dateComponents([.day, .hour], from: boundaryAtNoon)
        XCTAssertEqual(c2.hour, 22, "night ends when the wrapped day starts")
        XCTAssertEqual(c2.day, 12)
    }

    // MARK: keep-awake timer

    func testKeepAwakeExpiry() {
        let now = date(hour: 12)
        XCTAssertFalse(Policy.keepAwakeExpired(expiresAt: nil, now: now),
                       "indefinite never expires")
        XCTAssertFalse(Policy.keepAwakeExpired(
            expiresAt: now.addingTimeInterval(1), now: now))
        XCTAssertTrue(Policy.keepAwakeExpired(
            expiresAt: now.addingTimeInterval(-1), now: now),
            "a past timestamp is expired")
    }

    func testAppStateExpireKeepAwake() {
        let c = makeConfig()
        let app = AppState(config: c)
        let now = Date()
        c.keepAwake = true
        c.keepAwakeExpiresAt = now.addingTimeInterval(-10)
        app.expireKeepAwakeIfNeeded(now: now.addingTimeInterval(5))
        XCTAssertFalse(c.keepAwake, "expired timer turns keep-awake off")
        XCTAssertNil(c.keepAwakeExpiresAt, "expiry timestamp is cleared")
    }

    func testAppStateKeepAwakeTimerStillActive() {
        let c = makeConfig()
        let app = AppState(config: c)
        let now = Date()
        c.keepAwake = true
        c.keepAwakeExpiresAt = now.addingTimeInterval(3600)
        app.expireKeepAwakeIfNeeded(now: now.addingTimeInterval(10))
        XCTAssertTrue(c.keepAwake)
        XCTAssertNotNil(c.keepAwakeExpiresAt)
    }

    func testSetKeepAwakeOffClearsTimer() {
        let c = makeConfig()
        let app = AppState(config: c)
        c.keepAwake = true
        c.keepAwakeExpiresAt = Date().addingTimeInterval(3600)
        app.setKeepAwakeEnabled(false)
        XCTAssertFalse(c.keepAwake)
        XCTAssertNil(c.keepAwakeExpiresAt, "manual off clears the timer")
    }

    func testSetKeepAwakeDurationArmsTimer() {
        let c = makeConfig()
        let app = AppState(config: c)
        let now = Date()
        app.setKeepAwakeDuration(.twoHours, now: now)
        XCTAssertTrue(c.keepAwake)
        XCTAssertEqual(c.keepAwakeExpiresAt!.timeIntervalSince(now), 2 * 3600, accuracy: 2)
        app.setKeepAwakeDuration(.indefinite, now: now)
        XCTAssertNil(c.keepAwakeExpiresAt)
    }

    // MARK: override expiry via AppState

    func testAppStateExpireOverride() {
        let c = makeConfig()
        let app = AppState(config: c)
        let now = Date()
        c.overrideIdleMinutes = 2
        c.overrideExpiresAt = now.addingTimeInterval(-5)
        app.expireOverrideIfNeeded(now: now)
        XCTAssertNil(c.overrideIdleMinutes)
        XCTAssertNil(c.overrideExpiresAt)
    }

    func testActivateOverrideUsesPreset() {
        let c = makeConfig()
        let app = AppState(config: c)
        c.overrideDurationPreset = .manual
        app.activateOverride(minutes: 30, now: date(hour: 12))
        XCTAssertEqual(c.overrideIdleMinutes, 30)
        XCTAssertNil(c.overrideExpiresAt, "manual preset never auto-reverts")

        c.overrideDurationPreset = .endOfPeriod
        app.activateOverride(minutes: 5, now: date(hour: 12))
        XCTAssertEqual(c.overrideExpiresAt, Policy.nextPeriodBoundary(config: c, from: date(hour: 12)))
    }

    func testCancelOverride() {
        let c = makeConfig()
        let app = AppState(config: c)
        app.activateOverride(minutes: 15)
        app.cancelOverride()
        XCTAssertNil(c.overrideIdleMinutes)
        XCTAssertNil(c.overrideExpiresAt)
    }

    // Selecting the timeout the schedule already produces must stay on
    // schedule (or cancel a different live override) instead of creating a
    // redundant "Temp 30m (Schedule: 30 min)" state.
    func testActivateOverrideMatchingScheduleResumesSchedule() {
        let c = makeConfig(ac: 30, battery: 5, night: 10)
        let app = AppState(config: c)
        app.onAC = true
        let noon = date(hour: 12)

        app.activateOverride(minutes: 30, now: noon)
        XCTAssertNil(c.overrideIdleMinutes, "already 30m via schedule: no temp override")
        XCTAssertNil(c.overrideExpiresAt)

        app.activateOverride(minutes: 5, now: noon)
        XCTAssertEqual(c.overrideIdleMinutes, 5)

        app.activateOverride(minutes: 30, now: noon)
        XCTAssertNil(c.overrideIdleMinutes, "clicking the schedule value clears the active override")
        XCTAssertNil(c.overrideExpiresAt)
    }

    func testActivateOverrideZeroWhenScheduleDisabledStaysOff() {
        let c = makeConfig(enabled: false)
        let app = AppState(config: c)
        let noon = date(hour: 12)

        app.activateOverride(minutes: 0, now: noon)
        XCTAssertNil(c.overrideIdleMinutes, "schedule is already off: no Temp Off")

        app.activateOverride(minutes: 5, now: noon)
        XCTAssertEqual(c.overrideIdleMinutes, 5)

        app.activateOverride(minutes: 0, now: noon)
        XCTAssertNil(c.overrideIdleMinutes, "clicking Off clears the temp override back to schedule off")
    }

    func testClearOverrideIfMatchingSchedule() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        let app = AppState(config: c)
        app.onAC = true
        let noon = date(hour: 12)

        app.activateOverride(minutes: 30, now: noon)
        app.clearOverrideIfMatchingSchedule(now: noon)
        XCTAssertEqual(c.overrideIdleMinutes, 30, "still differs from the 20m schedule")

        c.acIdleMinutes = 30
        app.clearOverrideIfMatchingSchedule(now: noon)
        XCTAssertNil(c.overrideIdleMinutes, "schedule now matches: redundant override dropped")
    }

    // MARK: changing the revert preset while an override is live (bugfix)

    // 2h -> 1h: the live expiry must re-arm from NOW, not stay at the old
    // 2-hour timestamp.
    func testUpdateOverrideDurationShortensExpiry() {
        let c = makeConfig()
        let app = AppState(config: c)
        let start = date(hour: 12)
        app.activateOverride(minutes: 30, now: start)
        XCTAssertEqual(c.overrideExpiresAt!.timeIntervalSince(start), 2 * 3600, accuracy: 1)

        let change = start.addingTimeInterval(30 * 60)
        app.updateOverrideDuration(.oneHour, now: change)
        XCTAssertEqual(c.overrideDurationPreset, .oneHour)
        XCTAssertEqual(c.overrideIdleMinutes, 30, "override itself stays active")
        XCTAssertEqual(c.overrideExpiresAt!.timeIntervalSince(change), 3600, accuracy: 1)
    }

    // 2h -> end of period: expiry snaps to the schedule boundary.
    func testUpdateOverrideDurationEndOfPeriod() {
        let c = makeConfig(start: 6, end: 23)
        let app = AppState(config: c)
        let start = date(hour: 12)
        app.activateOverride(minutes: 30, now: start)

        let change = start.addingTimeInterval(10 * 60)
        app.updateOverrideDuration(.endOfPeriod, now: change)
        XCTAssertEqual(c.overrideExpiresAt,
                       Policy.nextPeriodBoundary(config: c, from: change))
    }

    // 2h -> manual: auto-revert stops (no expiry), override stays active.
    func testUpdateOverrideDurationManual() {
        let c = makeConfig()
        let app = AppState(config: c)
        app.activateOverride(minutes: 30, now: date(hour: 12))
        XCTAssertNotNil(c.overrideExpiresAt)

        app.updateOverrideDuration(.manual, now: date(hour: 13))
        XCTAssertEqual(c.overrideDurationPreset, .manual)
        XCTAssertEqual(c.overrideIdleMinutes, 30, "override stays until reverted by hand")
        XCTAssertNil(c.overrideExpiresAt)
    }

    // With NO override active a preset change only records the preference:
    // it must not conjure an override (or an expiry) out of thin air.
    func testUpdateOverrideDurationWithoutActiveOverride() {
        let c = makeConfig()
        let app = AppState(config: c)
        XCTAssertNil(c.overrideIdleMinutes)

        app.updateOverrideDuration(.fourHours, now: date(hour: 12))
        XCTAssertEqual(c.overrideDurationPreset, .fourHours)
        XCTAssertNil(c.overrideIdleMinutes, "no override is created")
        XCTAssertNil(c.overrideExpiresAt)
    }

    // MARK: keep-awake pause decision matrix

    // Defaults describe a neutral power state (on AC, battery full, option
    // on) so the screens/offline cases below are unaffected by the battery.
    private func run(keepAwake: Bool = true,
                     pauseWhenScreensOffOffline: Bool = false,
                     screensAsleep: Bool = false,
                     networkUp: Bool = true,
                     onAC: Bool = true,
                     batteryPercent: Int? = 100,
                     stopOnLowBattery: Bool = true,
                     lowBatteryThreshold: Int = 10) -> Bool {
        Policy.shouldRunCaffeinate(keepAwake: keepAwake,
                                   pauseWhenScreensOffOffline: pauseWhenScreensOffOffline,
                                   screensAsleep: screensAsleep,
                                   networkUp: networkUp,
                                   onAC: onAC,
                                   batteryPercent: batteryPercent,
                                   stopOnLowBattery: stopOnLowBattery,
                                   lowBatteryThreshold: lowBatteryThreshold)
    }

    // Option off: keep-awake runs regardless of screens/network state.
    func testShouldRunCaffeinateWhenPauseOptionOff() {
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: false,
                          screensAsleep: false, networkUp: true))
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: false,
                          screensAsleep: false, networkUp: false))
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: false,
                          screensAsleep: true, networkUp: true))
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: false,
                          screensAsleep: true, networkUp: false))
    }

    // Option on: only screens asleep AND network down pauses; every other
    // combination keeps caffeinate running.
    func testShouldRunCaffeinateWhenPauseOptionOn() {
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: true,
                          screensAsleep: false, networkUp: true))
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: true,
                          screensAsleep: false, networkUp: false))
        XCTAssertTrue(run(keepAwake: true, pauseWhenScreensOffOffline: true,
                          screensAsleep: true, networkUp: true),
                      "screens off but online: still run")
        XCTAssertFalse(run(keepAwake: true, pauseWhenScreensOffOffline: true,
                           screensAsleep: true, networkUp: false),
                       "screens off and offline: pause")
    }

    // The option can only narrow keep-awake, never enable it on its own.
    func testShouldRunCaffeinateRequiresKeepAwake() {
        XCTAssertFalse(run(keepAwake: false, pauseWhenScreensOffOffline: false,
                           screensAsleep: false, networkUp: true))
        XCTAssertFalse(run(keepAwake: false, pauseWhenScreensOffOffline: true,
                           screensAsleep: true, networkUp: false))
    }

    // MARK: low-battery pause decision matrix

    // On AC power the low-battery clause never pauses, even nearly empty.
    func testLowBatteryNeverPausesOnAC() {
        XCTAssertTrue(run(onAC: true, batteryPercent: 1))
        XCTAssertTrue(run(onAC: true, batteryPercent: 10))
    }

    // A Mac without an internal battery (nil percent) never pauses.
    func testLowBatteryNeverPausesWithoutBattery() {
        XCTAssertTrue(run(onAC: false, batteryPercent: nil))
        XCTAssertTrue(run(onAC: true, batteryPercent: nil))
    }

    // On battery: at or below the threshold pauses, one above runs.
    func testLowBatteryThresholdBoundary() {
        XCTAssertFalse(run(onAC: false, batteryPercent: 10), "== threshold pauses")
        XCTAssertFalse(run(onAC: false, batteryPercent: 3), "below threshold pauses")
        XCTAssertTrue(run(onAC: false, batteryPercent: 11), "one above threshold runs")
        XCTAssertTrue(run(onAC: false, batteryPercent: 80))
        XCTAssertFalse(run(onAC: false, batteryPercent: 25, lowBatteryThreshold: 25),
                       "follows the configured threshold")
        XCTAssertTrue(run(onAC: false, batteryPercent: 26, lowBatteryThreshold: 25))
    }

    // Option off: keep-awake runs regardless of battery level.
    func testLowBatteryOptionOff() {
        XCTAssertTrue(run(onAC: false, batteryPercent: 1, stopOnLowBattery: false))
        XCTAssertTrue(run(onAC: false, batteryPercent: 10, stopOnLowBattery: false))
    }

    // The low-battery option only narrows keep-awake: with keep-awake off it
    // never starts caffeinate, and it never overrides the screens/offline
    // pause.
    func testLowBatteryOnlyNarrows() {
        XCTAssertFalse(run(keepAwake: false, onAC: false, batteryPercent: 80))
        XCTAssertFalse(run(keepAwake: false, onAC: true, batteryPercent: nil,
                           stopOnLowBattery: false))
        XCTAssertFalse(run(pauseWhenScreensOffOffline: true, screensAsleep: true,
                           networkUp: false, onAC: false, batteryPercent: 80),
                       "battery above threshold does not undo the screens/offline pause")
        XCTAssertFalse(run(pauseWhenScreensOffOffline: true, screensAsleep: false,
                           networkUp: true, onAC: false, batteryPercent: 5),
                       "low battery pauses even when the screens/offline pause would run")
    }

    func testLowBatteryPausePredicate() {
        XCTAssertTrue(Policy.lowBatteryPause(onAC: false, batteryPercent: 10,
                                             stopOnLowBattery: true, lowBatteryThreshold: 10))
        XCTAssertFalse(Policy.lowBatteryPause(onAC: true, batteryPercent: 1,
                                              stopOnLowBattery: true, lowBatteryThreshold: 10))
        XCTAssertFalse(Policy.lowBatteryPause(onAC: false, batteryPercent: nil,
                                              stopOnLowBattery: true, lowBatteryThreshold: 10))
        XCTAssertFalse(Policy.lowBatteryPause(onAC: false, batteryPercent: 1,
                                              stopOnLowBattery: false, lowBatteryThreshold: 10))
    }

    // MARK: pmset -g batt parsing

    func testParseBattACCharging() {
        let out = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=23396451)	98%; charging; 0:12 remaining present: true
        """
        let r = Policy.parseBatt(out)
        XCTAssertTrue(r.onAC)
        XCTAssertEqual(r.batteryPercent, 98)
    }

    func testParseBattACCharged() {
        let out = """
        Now drawing from 'AC Power'
         -InternalBattery-0 (id=23396451)	100%; charged; 0:00 remaining present: true
        """
        let r = Policy.parseBatt(out)
        XCTAssertTrue(r.onAC)
        XCTAssertEqual(r.batteryPercent, 100)
    }

    func testParseBattOnBatteryDischarging() {
        let out = """
        Now drawing from 'Battery Power'
         -InternalBattery-0 (id=23396451)	7%; discharging; 0:25 remaining present: true
        """
        let r = Policy.parseBatt(out)
        XCTAssertFalse(r.onAC)
        XCTAssertEqual(r.batteryPercent, 7)
    }

    func testParseBattOddSpacing() {
        let out = "Now drawing from 'Battery Power'\n"
            + "   -InternalBattery-0 (id=42)   \t  42%;   discharging;  (no estimate) present: true\n"
        let r = Policy.parseBatt(out)
        XCTAssertFalse(r.onAC)
        XCTAssertEqual(r.batteryPercent, 42)
    }

    func testParseBattNoBattery() {
        let r = Policy.parseBatt("Now drawing from 'AC Power'\n")
        XCTAssertTrue(r.onAC)
        XCTAssertNil(r.batteryPercent)
    }

    // A UPS reports a percentage too, but it is not the internal battery.
    func testParseBattIgnoresUPS() {
        let out = """
        Now drawing from 'UPS Power'
         -UPS CP1500 (id=1)	9%; discharging; 0:05 remaining present: true
        """
        let r = Policy.parseBatt(out)
        XCTAssertFalse(r.onAC)
        XCTAssertNil(r.batteryPercent)
    }

    func testParseBattEmptyOutput() {
        let r = Policy.parseBatt("")
        XCTAssertFalse(r.onAC)
        XCTAssertNil(r.batteryPercent)
    }

    // MARK: pmset -g custom (displaysleep) parsing

    func testParseDisplaySleepBothSections() {
        let out = """
        System Version
         lidwake              1
        Battery Power:
         sleep                5
         displaysleep         2
         ttyskeepawake        1
        AC Power:
         sleep                0
         displaysleep         10
        """
        let r = Policy.parseDisplaySleep(out)
        XCTAssertEqual(r.acMinutes, 10)
        XCTAssertEqual(r.batteryMinutes, 2)
    }

    func testParseDisplaySleepZeroMeansNever() {
        let out = """
        Battery Power:
         displaysleep         0
        AC Power:
         displaysleep         0
        """
        let r = Policy.parseDisplaySleep(out)
        XCTAssertEqual(r.acMinutes, 0)
        XCTAssertEqual(r.batteryMinutes, 0)
    }

    func testParseDisplaySleepMissingSections() {
        let r = Policy.parseDisplaySleep("nothing useful here\n")
        XCTAssertNil(r.acMinutes)
        XCTAssertNil(r.batteryMinutes)
    }

    func testParseDisplaySleepOnlyBattery() {
        let out = """
        Battery Power:
         displaysleep         7
        """
        let r = Policy.parseDisplaySleep(out)
        XCTAssertNil(r.acMinutes)
        XCTAssertEqual(r.batteryMinutes, 7)
    }

    // MARK: displaysleep conflict detection

    func testDisplaySleepConflictWhenShorter() {
        let conflict = Policy.displaySleepConflict(effectiveMinutes: 20, onAC: true,
                                                   displaySleepAC: 5, displaySleepBattery: nil)
        XCTAssertEqual(conflict, DisplaySleepConflict(onAC: true, displaySleepMinutes: 5,
                                                      lockMinutes: 20))
    }

    func testNoConflictWhenLongerOrEqual() {
        XCTAssertNil(Policy.displaySleepConflict(effectiveMinutes: 20, onAC: true,
                                                 displaySleepAC: 20, displaySleepBattery: nil),
                     "equal is not a conflict")
        XCTAssertNil(Policy.displaySleepConflict(effectiveMinutes: 20, onAC: true,
                                                 displaySleepAC: 30, displaySleepBattery: nil),
                     "later display sleep is fine")
        XCTAssertNil(Policy.displaySleepConflict(effectiveMinutes: 20, onAC: false,
                                                 displaySleepAC: 5, displaySleepBattery: nil),
                     "uses the active power source's value only")
    }

    func testDisplaySleepConflictWithNeverLock() {
        let conflict = Policy.displaySleepConflict(effectiveMinutes: 0, onAC: true,
                                                   displaySleepAC: 15, displaySleepBattery: nil)
        XCTAssertNotNil(conflict,
                        "any finite displaysleep cuts a never-lock short via the lock chain")
    }

    func testNoConflictWhenDisplaySleepNever() {
        XCTAssertNil(Policy.displaySleepConflict(effectiveMinutes: 0, onAC: true,
                                                 displaySleepAC: 0, displaySleepBattery: nil))
        XCTAssertNil(Policy.displaySleepConflict(effectiveMinutes: 20, onAC: true,
                                                 displaySleepAC: nil, displaySleepBattery: nil))
    }

    func testScheduledDisplaySleepConflicts() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        // AC displaysleep 5 < day-AC 20 and < night 10; battery has no conflict.
        let conflicts = Policy.scheduledDisplaySleepConflicts(config: c,
                                                              displaySleepAC: 5,
                                                              displaySleepBattery: nil)
        XCTAssertTrue(conflicts.contains(DisplaySleepConflict(
            onAC: true, displaySleepMinutes: 5, lockMinutes: 20)),
            "day-AC rule conflicts")
        XCTAssertTrue(conflicts.contains(DisplaySleepConflict(
            onAC: true, displaySleepMinutes: 5, lockMinutes: 10)),
            "night rule conflicts on AC too")
        XCTAssertFalse(conflicts.contains { $0.onAC == false },
                       "battery displaysleep nil -> no battery conflicts")
    }

    func testScheduledDisplaySleepConflictsBatterySide() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        let conflicts = Policy.scheduledDisplaySleepConflicts(config: c,
                                                              displaySleepAC: nil,
                                                              displaySleepBattery: 2)
        XCTAssertTrue(conflicts.contains(DisplaySleepConflict(
            onAC: false, displaySleepMinutes: 2, lockMinutes: 5)))
        XCTAssertTrue(conflicts.contains(DisplaySleepConflict(
            onAC: false, displaySleepMinutes: 2, lockMinutes: 10)))
        XCTAssertFalse(conflicts.contains { $0.onAC })
    }

    func testScheduledDisplaySleepConflictsNone() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        XCTAssertTrue(Policy.scheduledDisplaySleepConflicts(config: c,
                                                            displaySleepAC: 60,
                                                            displaySleepBattery: 60).isEmpty)
        XCTAssertTrue(Policy.scheduledDisplaySleepConflicts(config: c,
                                                            displaySleepAC: 0,
                                                            displaySleepBattery: 0).isEmpty)
        // Disabled schedule: nothing to conflict with.
        let off = makeConfig(enabled: false)
        XCTAssertTrue(Policy.scheduledDisplaySleepConflicts(config: off,
                                                            displaySleepAC: 5,
                                                            displaySleepBattery: 5).isEmpty)
    }

    // MARK: summarized conflict cards (grouped, longest rule wins)

    // AC = 20m, Night = 10m, displaysleep AC 5m: one AC card, and it must
    // name the 20-minute rule — "raise displaysleep to 10" would STILL break
    // the 20m rule, so the summary never understates.
    func testSummarizedConflictsPickLongestLock() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        let conflicts = Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: nil, onAC: true,
            displaySleepAC: 5, displaySleepBattery: nil)
        XCTAssertEqual(conflicts.count, 1, "both AC rules collapse into one card")
        XCTAssertEqual(conflicts.first,
                       DisplaySleepConflict(onAC: true, displaySleepMinutes: 5,
                                            lockMinutes: 20))
    }

    // An active never-lock override (minutes 0) is the worst case and beats
    // the 20-minute schedule rule in the same (onAC, displaysleep) group.
    func testSummarizedConflictsNeverBeatsScheduled() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        let conflicts = Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: 0, onAC: true,
            displaySleepAC: 5, displaySleepBattery: nil)
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?.lockMinutes, 0,
                       "never-lock is the strongest broken rule")
    }

    // An override conflicting on the CURRENT power source adds a card even
    // when the scheduled rules alone would not conflict.
    func testSummarizedConflictsIncludeActiveOverride() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        // A 1-minute displaysleep beats BOTH the 20m AC rule and the live
        // 2-minute override; the merged card names the strongest broken rule.
        let merged = Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: 2, onAC: true,
            displaySleepAC: 1, displaySleepBattery: nil)
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first,
                       DisplaySleepConflict(onAC: true, displaySleepMinutes: 1,
                                            lockMinutes: 20))

        // A LONG override (30m) can conflict on its own: displaysleep 25m is
        // fine for every scheduled rule (25 >= 20) but cuts the override off.
        let overrideOnly = Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: 30, onAC: true,
            displaySleepAC: 25, displaySleepBattery: nil)
        XCTAssertEqual(overrideOnly.count, 1)
        XCTAssertEqual(overrideOnly.first,
                       DisplaySleepConflict(onAC: true, displaySleepMinutes: 25,
                                            lockMinutes: 30))

        // Without the override that setup has nothing to warn about.
        XCTAssertTrue(Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: nil, onAC: true,
            displaySleepAC: 25, displaySleepBattery: nil).isEmpty)
    }

    // Battery and AC groups stay separate cards.
    func testSummarizedConflictsKeepPowerSourcesSeparate() {
        let c = makeConfig(ac: 20, battery: 5, night: 10)
        let conflicts = Policy.summarizedDisplaySleepConflicts(
            config: c, overrideMinutes: nil, onAC: false,
            displaySleepAC: 5, displaySleepBattery: 2)
        XCTAssertEqual(conflicts.count, 2)
        XCTAssertEqual(conflicts.first?.onAC, true, "AC card sorts first")
        XCTAssertEqual(conflicts.first?.lockMinutes, 20)
        XCTAssertEqual(conflicts.last?.onAC, false)
        XCTAssertEqual(conflicts.last?.lockMinutes, 10,
                       "night rule beats the 5m battery rule in its group")
    }

    // MARK: display-sleep override decision (pure)

    func testDisplayOverrideNeeded() {
        XCTAssertTrue(Policy.displayOverrideNeeded(effectiveIdleSeconds: 30 * 60, displaySleepMinutes: 5),
                      "displaysleep cuts the 30-min lock short")
        XCTAssertFalse(Policy.displayOverrideNeeded(effectiveIdleSeconds: 20 * 60, displaySleepMinutes: 20),
                       "equal: stock macOS still locks in time")
        XCTAssertFalse(Policy.displayOverrideNeeded(effectiveIdleSeconds: 20 * 60, displaySleepMinutes: 60))
        XCTAssertFalse(Policy.displayOverrideNeeded(effectiveIdleSeconds: 20 * 60, displaySleepMinutes: 0),
                       "display never sleeps")
        XCTAssertFalse(Policy.displayOverrideNeeded(effectiveIdleSeconds: 20 * 60, displaySleepMinutes: nil),
                       "pmset value unknown: leave stock behaviour alone")
        XCTAssertTrue(Policy.displayOverrideNeeded(effectiveIdleSeconds: 0, displaySleepMinutes: 5),
                      "never-lock: display sleep leads straight to the lock chain")
        XCTAssertFalse(Policy.displayOverrideNeeded(effectiveIdleSeconds: 0, displaySleepMinutes: 0))
    }

    private func overrideAction(target: Int, displaysleep: Int? = 5, idle: Double,
                                locked: Bool = false, asleep: Bool = false,
                                holding: Bool = false, gaveUp: Bool = false) -> DisplayOverrideAction {
        Policy.displayOverrideAction(effectiveIdleSeconds: target, displaySleepMinutes: displaysleep,
                                     idleSeconds: idle, screenLocked: locked, screensAsleep: asleep,
                                     wasHoldingAssertion: holding, gaveUpLocking: gaveUp)
    }

    // The regression this override fixes: a 5-min displaysleep used to turn
    // the display (and the lock chain) off 25 min before a 30-min lock timer.
    func testDisplayOverrideHoldsUntilTargetThenLocks() {
        XCTAssertEqual(overrideAction(target: 1800, idle: 12), .hold(recheckIn: 1788))
        XCTAssertEqual(overrideAction(target: 1800, idle: 1799.2, holding: true), .hold(recheckIn: 1.0),
                       "just short of the target: one more second, never a 0 s spin")
        XCTAssertEqual(overrideAction(target: 1800, idle: 1800, holding: true), .releaseAndLock)
        XCTAssertEqual(overrideAction(target: 1800, idle: 5000, holding: false), .releaseAndLock,
                       "e.g. launched or woken with idle already past the target")
    }

    func testDisplayOverrideReleaseCases() {
        // A locked or sleeping screen is never kept backlit, whatever the idle.
        XCTAssertEqual(overrideAction(target: 1800, idle: 100, locked: true), .release)
        XCTAssertEqual(overrideAction(target: 1800, idle: 1800, locked: true, holding: true), .release,
                       "locked beats release-and-lock: nothing left to lock")
        XCTAssertEqual(overrideAction(target: 1800, idle: 100, asleep: true, holding: true), .release)
        // Locking already failed too often for this idle stretch: stay
        // released so stock display sleep takes over.
        XCTAssertEqual(overrideAction(target: 1800, idle: 1800, gaveUp: true), .release)
    }

    func testDisplayOverrideNeverLockHoldsWhileUnlocked() {
        XCTAssertEqual(overrideAction(target: 0, idle: 99_999, holding: true), .hold(recheckIn: nil))
        // Without a finite displaysleep there is nothing to override.
        XCTAssertEqual(overrideAction(target: 0, displaysleep: 0, idle: 10), .release)
        XCTAssertEqual(overrideAction(target: 0, displaysleep: nil, idle: 10), .release)
    }

    // On the stock path (displaysleep >= lock timer) LockKeeper never locks
    // by itself — the screen saver timer does. The one exception: it was
    // holding for a longer target that just shortened below the idle time.
    func testDisplayOverrideNeverLocksWhenNotNeeded() {
        XCTAssertEqual(overrideAction(target: 1200, displaysleep: 30, idle: 99_999), .release)
        XCTAssertEqual(overrideAction(target: 1200, displaysleep: nil, idle: 99_999), .release)
        XCTAssertEqual(overrideAction(target: 1200, displaysleep: 30, idle: 1500, holding: true),
                       .releaseAndLock, "override expired at idle 25 min back onto a 20-min schedule")
        XCTAssertEqual(overrideAction(target: 1200, displaysleep: 30, idle: 300, holding: true), .release,
                       "user is active: just drop the assertion")
        XCTAssertEqual(overrideAction(target: 1200, displaysleep: 30, idle: 1500, holding: false), .release)
    }

    // Live smoke test of the two idle sources (IOHIDSystem / CGEventSource):
    // both must be readable from an unprivileged process and never negative.
    func testUserIdleSecondsIsReadable() {
        XCTAssertGreaterThanOrEqual(Policy.userIdleSeconds(), 0)
        XCTAssertLessThan(Policy.userIdleSeconds(), 60 * 60 * 24 * 365)
    }

    func testToolTipNamesActiveDisplayOverride() {
        let prev = L10n.overrideLanguage
        L10n.overrideLanguage = false
        defer { L10n.overrideLanguage = prev }

        let app = AppState(config: makeConfig())
        app.onAC = true
        app.displaySleepAC = 60
        app.displayOverrideState = .active
        XCTAssertFalse(app.toolTipText().contains("5"), "no conflict: no override line")

        app.displaySleepAC = 5
        app.displayOverrideState = .inactive
        XCTAssertFalse(app.toolTipText().contains("display sleep"),
                       "inactive state must not claim an override is running")
        app.displayOverrideState = .active
        XCTAssertTrue(app.toolTipText().contains("overriding macOS 5 min display sleep"))
        app.displayOverrideState = .failed
        XCTAssertTrue(app.toolTipText().contains("override not running"))
    }

    // MARK: short duration labels

    func testShortDurationLabel() {
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 0), "∞")
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 2), "2m")
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 20), "20m")
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 60), "1h")
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 120), "2h")
        XCTAssertEqual(Policy.shortDurationLabel(minutes: 90), "90m")
    }

    // MARK: remaining label

    func testRemainingLabel() {
        let now = date(hour: 12)
        let end = now.addingTimeInterval((3600 + 58 * 60) as TimeInterval)
        XCTAssertTrue(Policy.remainingLabel(until: end, now: now, isZh: true).contains("1 小时"))
        XCTAssertTrue(Policy.remainingLabel(until: end, now: now, isZh: true).contains("58 分"))
        XCTAssertTrue(Policy.remainingLabel(until: end, now: now, isZh: false).hasPrefix("1h"))
        XCTAssertTrue(Policy.remainingLabel(until: now.addingTimeInterval(30), now: now,
                                            isZh: true).contains("1 分钟"))
        XCTAssertEqual(Policy.remainingLabel(until: now, now: now, isZh: false), "<1m")
        XCTAssertEqual(Policy.remainingLabel(until: now, now: now, isZh: true), "不足 1 分钟")
        XCTAssertEqual(Policy.remainingLabel(until: now.addingTimeInterval(-60), now: now,
                                             isZh: true), "不足 1 分钟",
                       "negative remaining clamps to the minimum")
    }

    // MARK: idle picker options (legacy value preservation)

    func testIdleMinutesOptions() {
        XCTAssertEqual(Policy.idleMinutesOptions(current: 20),
                       [1, 2, 5, 10, 15, 20, 30, 60, 120, 0])
        XCTAssertEqual(Policy.idleMinutesOptions(current: 45),
                       [1, 2, 5, 10, 15, 20, 30, 45, 60, 120, 0],
                       "legacy custom value is appended before 'never'")
        XCTAssertEqual(Policy.idleMinutesOptions(current: 0).last, 0, "never stays last")
        XCTAssertEqual(Policy.idleMinutesOptions(current: 180).last, 0)
        XCTAssertTrue(Policy.idleMinutesOptions(current: 180).contains(180))
    }

    func testIdleMinutesLabel() {
        XCTAssertEqual(Policy.idleMinutesLabel(0, isZh: true), "从不")
        XCTAssertEqual(Policy.idleMinutesLabel(0, isZh: false), "Never")
        XCTAssertEqual(Policy.idleMinutesLabel(20, isZh: true), "20 分钟")
        XCTAssertEqual(Policy.idleMinutesLabel(60, isZh: true), "1 小时")
        XCTAssertEqual(Policy.idleMinutesLabel(120, isZh: false), "2 hours")
    }

    func testLowBatteryThresholdOptions() {
        XCTAssertEqual(Policy.lowBatteryThresholdOptions(current: 10),
                       [5, 10, 15, 20, 25, 30, 40, 50])
        let legacy = Policy.lowBatteryThresholdOptions(current: 12)
        XCTAssertTrue(legacy.contains(12), "legacy threshold preserved in sorted position")
        XCTAssertEqual(legacy.filter { $0 == 12 }.count, 1)
    }

    // MARK: scenario presets

    func testScenarioPresets() {
        let presets = Policy.scenarioPresets
        XCTAssertEqual(presets.count, 3)
        XCTAssertEqual(presets[0].id, "balanced")
        XCTAssertEqual(presets[0].ac, 20)
        XCTAssertEqual(presets[0].battery, 5)
        XCTAssertEqual(presets[0].night, 10)
        XCTAssertEqual(presets[1].id, "strict")
        XCTAssertEqual(presets[1].ac, 5)
        XCTAssertEqual(presets[1].battery, 2)
        XCTAssertEqual(presets[1].night, 5)
        XCTAssertEqual(presets[2].id, "relaxed")
        XCTAssertEqual(presets[2].ac, 60)
        XCTAssertEqual(presets[2].battery, 15)
        XCTAssertEqual(presets[2].night, 30)
    }

    func testScenarioPresetMatching() {
        let balanced = makeConfig(ac: 20, battery: 5, night: 10)
        XCTAssertEqual(Policy.scenarioPreset(matching: balanced)?.id, "balanced")
        let strict = makeConfig(ac: 5, battery: 2, night: 5)
        XCTAssertEqual(Policy.scenarioPreset(matching: strict)?.id, "strict")
        let custom = makeConfig(ac: 42, battery: 5, night: 10)
        XCTAssertNil(Policy.scenarioPreset(matching: custom),
                     "no preset matches a custom mixture")
    }

    // MARK: shipped default schedule values

    func testPresetDefaultValues() {
        XCTAssertEqual(Config.presetDayStartHour, 6)
        XCTAssertEqual(Config.presetDayEndHour, 23)
        XCTAssertEqual(Config.presetACIdleMinutes, 20)
        XCTAssertEqual(Config.presetBatteryIdleMinutes, 5)
        XCTAssertEqual(Config.presetNightIdleMinutes, 10)
        XCTAssertEqual(Config.presetLowBatteryThreshold, 10)
    }

    // MARK: config defaults & persistence (in-memory store)

    func testShowSleepBlockersPersistsAcrossConfigInstances() {
        let store = InMemoryDefaults()
        let first = Config(defaults: store)
        first.showSleepBlockers = false
        XCTAssertFalse(Config(defaults: store).showSleepBlockers)
        first.showSleepBlockers = true
        XCTAssertTrue(Config(defaults: store).showSleepBlockers)
    }

    func testConfigDefaults() {
        let c = makeConfig()
        XCTAssertTrue(c.enabled)
        XCTAssertFalse(c.keepAwake)
        XCTAssertTrue(c.stopOnLowBattery)
        XCTAssertFalse(c.pauseWhenScreensOffOffline)
        XCTAssertTrue(c.showTimerInMenuBar)
        XCTAssertTrue(c.showSleepBlockers, "the other-apps hint is on by default")
        XCTAssertEqual(c.overrideDurationPreset, .twoHours)
        XCTAssertEqual(c.keepAwakeDuration, .indefinite)
        XCTAssertNil(c.overrideIdleMinutes)
        XCTAssertNil(c.overrideExpiresAt)
        XCTAssertNil(c.keepAwakeExpiresAt)
    }

    func testConfigPersistsOverrideFields() {
        let ud = InMemoryDefaults()
        let c = Config(defaults: ud)
        let expiry = Date().addingTimeInterval(600)
        c.overrideIdleMinutes = 30
        c.overrideExpiresAt = expiry
        // Re-read through a fresh Config over the same store.
        let again = Config(defaults: ud)
        XCTAssertEqual(again.overrideIdleMinutes, 30)
        XCTAssertEqual(again.overrideExpiresAt!.timeIntervalSince1970,
                       expiry.timeIntervalSince1970, accuracy: 1)
        // Clearing writes the nil state back too.
        c.overrideIdleMinutes = nil
        c.overrideExpiresAt = nil
        XCTAssertNil(Config(defaults: ud).overrideIdleMinutes)
        XCTAssertNil(Config(defaults: ud).overrideExpiresAt)
    }

    // Isolation contract: two InMemoryDefaults stores never see each other's
    // writes, and a fresh store starts from the registered defaults.
    func testInMemoryDefaultsAreIsolated() {
        let a = InMemoryDefaults()
        let b = InMemoryDefaults()
        let ca = Config(defaults: a)
        let cb = Config(defaults: b)

        ca.acIdleMinutes = 42
        ca.overrideIdleMinutes = 5
        ca.overrideExpiresAt = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(cb.acIdleMinutes, Config.presetACIdleMinutes,
                       "store b still sees the registered default")
        XCTAssertNil(cb.overrideIdleMinutes)
        XCTAssertNil(cb.overrideExpiresAt)

        // Re-creating a Config over the SAME store reads persisted values.
        XCTAssertEqual(Config(defaults: a).acIdleMinutes, 42)
        XCTAssertEqual(Config(defaults: a).overrideIdleMinutes, 5)

        // A fresh store starts clean.
        let fresh = Config(defaults: InMemoryDefaults())
        XCTAssertTrue(fresh.enabled)
        XCTAssertFalse(fresh.keepAwake)
        XCTAssertEqual(fresh.overrideDurationPreset, .twoHours)
        XCTAssertNil(fresh.overrideIdleMinutes)
    }

    // Regression guard for the P0 isolation bug: a Config over an injected
    // store must never write into UserDefaults.standard, no matter which
    // persisted keys are mutated.
    func testConfigNeverTouchesUserDefaultsStandard() {
        let before = UserDefaults.standard.dictionaryRepresentation()
        let c = Config(defaults: InMemoryDefaults())
        c.enabled = false
        c.keepAwake = true
        c.pauseWhenScreensOffOffline = true
        c.stopOnLowBattery = false
        c.lowBatteryThreshold = 25
        c.dayStartHour = 7
        c.dayEndHour = 22
        c.acIdleMinutes = 30
        c.batteryIdleMinutes = 3
        c.nightIdleMinutes = 15
        c.showTimerInMenuBar = false
        c.showSleepBlockers = false
        c.overrideIdleMinutes = 5
        c.overrideExpiresAt = Date(timeIntervalSince1970: 1_000)
        c.overrideDurationPreset = .fourHours
        c.keepAwakeExpiresAt = Date(timeIntervalSince1970: 2_000)
        c.keepAwakeDuration = .fiveHours
        // Reads must not resurrect anything either.
        _ = c.acIdleMinutes
        let after = UserDefaults.standard.dictionaryRepresentation()

        // The full snapshot comparison is unstable for macOS's own global
        // keys (timestamps, process bookkeeping), so the contract asserted
        // here is exactly what matters: no key Config persists may be
        // created or changed in the standard domain, and nothing that looks
        // like the app's own domain may appear.
        let touched = Config.persistedKeys.filter { key in
            String(describing: before[key]) != String(describing: after[key])
        }
        XCTAssertTrue(touched.isEmpty,
                      "Config wrote standard-domain keys: \(touched)")

        let lockkeeperKeys = after.keys.filter {
            $0.lowercased().contains("lockkeeper")
        }
        XCTAssertTrue(lockkeeperKeys.isEmpty,
                      "LockKeeper keys leaked into the standard domain: \(lockkeeperKeys)")
    }

    // MARK: status icon selection (6 states)

    func testGlyphResourceCoversAllStates() {
        let expected: [(autoLock: Bool, state: KeepAwakeRuntimeState, name: String)] = [
            (true, .off, "menubar-icon-locked-off"),
            (true, .active, "menubar-icon-locked-active"),
            (true, .paused, "menubar-icon-locked-paused"),
            (false, .off, "menubar-icon-unlocked-off"),
            (false, .active, "menubar-icon-unlocked-active"),
            (false, .paused, "menubar-icon-unlocked-paused"),
            // .failed reuses the .paused glyph (both mean "configured on
            // but not running"); the failure is reported in text instead.
            (true, .failed, "menubar-icon-locked-paused"),
            (false, .failed, "menubar-icon-unlocked-paused"),
        ]
        for e in expected {
            XCTAssertEqual(AppDelegate.glyphResourceName(autoLockActive: e.autoLock,
                                                         state: e.state), e.name)
        }
    }

    // The glyph names match the assets actually shipped in Resources/ (the
    // build script copies Resources/menubar-icon*.png into the bundle).
    func testGlyphResourcesExistOnDisk() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Tests/LockKeeperTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Resources")
        for autoLock in [true, false] {
            for state in [KeepAwakeRuntimeState.off, .active, .paused] {
                let base = AppDelegate.glyphResourceName(autoLockActive: autoLock, state: state)
                for suffix in ["", "-light"] {
                    let path = resources.appendingPathComponent("\(base)\(suffix).png").path
                    XCTAssertTrue(FileManager.default.fileExists(atPath: path),
                                  "missing glyph asset \(base)\(suffix).png")
                }
            }
        }
    }

    // MARK: AppState derived state

    func testAppStateKeepAwakeStates() {
        let c = makeConfig()
        let app = AppState(config: c)

        c.keepAwake = false
        XCTAssertEqual(app.keepAwakeState, .off)

        c.keepAwake = true
        app.pausedLowBattery = false
        app.pausedScreensOffline = false
        // Guards clear but caffeinate is not running: report it honestly…
        XCTAssertEqual(app.keepAwakeState, .failed)
        // …and only an actually running caffeinate counts as active.
        app.caffeinateRunning = true
        XCTAssertEqual(app.keepAwakeState, .active)
        app.caffeinateRunning = false

        app.pausedLowBattery = true
        XCTAssertEqual(app.keepAwakeState, .paused)
        app.pausedLowBattery = false
        app.pausedScreensOffline = true
        XCTAssertEqual(app.keepAwakeState, .paused)
    }

    func testAppStateEffectiveMinutesWithOverride() {
        let c = makeConfig()
        let app = AppState(config: c)
        let noon = date(hour: 12)
        app.onAC = true
        XCTAssertEqual(app.effectiveMinutes(now: noon), 20)
        c.overrideIdleMinutes = 2
        c.overrideExpiresAt = noon.addingTimeInterval(600)
        XCTAssertEqual(app.effectiveMinutes(now: noon), 2)
        XCTAssertTrue(app.autoLockActive(now: noon))
        c.overrideIdleMinutes = 0
        XCTAssertEqual(app.effectiveMinutes(now: noon), 0)
        XCTAssertFalse(app.autoLockActive(now: noon),
                       "a never-lock override means the auto-lock axis is open")
    }
}
