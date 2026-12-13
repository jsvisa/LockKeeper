import XCTest
@testable import LockKeeper

final class PolicyTests: XCTestCase {
    private func makeConfig(enabled: Bool = true,
                            start: Int = 6, end: Int = 23,
                            ac: Int = 20, battery: Int = 5, night: Int = 10) -> Config {
        let c = Config.shared
        c.enabled = enabled
        c.dayStartHour = start
        c.dayEndHour = end
        c.acIdleMinutes = ac
        c.batteryIdleMinutes = battery
        c.nightIdleMinutes = night
        return c
    }

    private func date(hour h: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: h))!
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

    // MARK: shipped default schedule values

    func testPresetDefaultValues() {
        XCTAssertEqual(Config.presetDayStartHour, 6)
        XCTAssertEqual(Config.presetDayEndHour, 23)
        XCTAssertEqual(Config.presetACIdleMinutes, 20)
        XCTAssertEqual(Config.presetBatteryIdleMinutes, 5)
        XCTAssertEqual(Config.presetNightIdleMinutes, 10)
        XCTAssertEqual(Config.presetLowBatteryThreshold, 10)
    }

    // MARK: status icon selection

    func testGlyphResourceCoversAllStates() {
        XCTAssertEqual(AppDelegate.glyphResourceName(enabled: true, keepAwake: false),
                       "menubar-icon")
        XCTAssertEqual(AppDelegate.glyphResourceName(enabled: true, keepAwake: true),
                       "menubar-icon-fill")
        XCTAssertEqual(AppDelegate.glyphResourceName(enabled: false, keepAwake: false),
                       "menubar-icon-off")
        XCTAssertEqual(AppDelegate.glyphResourceName(enabled: false, keepAwake: true),
                       "menubar-icon-fill-off")
    }
}
