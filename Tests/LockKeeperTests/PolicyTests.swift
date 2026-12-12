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

    // Option off: keep-awake runs regardless of screens/network state.
    func testShouldRunCaffeinateWhenPauseOptionOff() {
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: false,
                                                 screensAsleep: false, networkUp: true))
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: false,
                                                 screensAsleep: false, networkUp: false))
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: false,
                                                 screensAsleep: true, networkUp: true))
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: false,
                                                 screensAsleep: true, networkUp: false))
    }

    // Option on: only screens asleep AND network down pauses; every other
    // combination keeps caffeinate running.
    func testShouldRunCaffeinateWhenPauseOptionOn() {
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: true,
                                                 screensAsleep: false, networkUp: true))
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: true,
                                                 screensAsleep: false, networkUp: false))
        XCTAssertTrue(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: true,
                                                 screensAsleep: true, networkUp: true),
                      "screens off but online: still run")
        XCTAssertFalse(Policy.shouldRunCaffeinate(keepAwake: true, pauseWhenScreensOffOffline: true,
                                                  screensAsleep: true, networkUp: false),
                       "screens off and offline: pause")
    }

    // The option can only narrow keep-awake, never enable it on its own.
    func testShouldRunCaffeinateRequiresKeepAwake() {
        XCTAssertFalse(Policy.shouldRunCaffeinate(keepAwake: false, pauseWhenScreensOffOffline: false,
                                                  screensAsleep: false, networkUp: true))
        XCTAssertFalse(Policy.shouldRunCaffeinate(keepAwake: false, pauseWhenScreensOffOffline: true,
                                                  screensAsleep: true, networkUp: false))
    }

    // MARK: shipped default schedule values

    func testPresetDefaultValues() {
        XCTAssertEqual(Config.presetDayStartHour, 6)
        XCTAssertEqual(Config.presetDayEndHour, 23)
        XCTAssertEqual(Config.presetACIdleMinutes, 20)
        XCTAssertEqual(Config.presetBatteryIdleMinutes, 5)
        XCTAssertEqual(Config.presetNightIdleMinutes, 10)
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
