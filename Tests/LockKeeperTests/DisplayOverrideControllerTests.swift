import XCTest
@testable import LockKeeper

// Sequencing of the idle-gated display-sleep override, driven through a
// fake environment (clock, idle time, lock state, IOKit assertion and lock
// side effects) so every branch is exercised without real idle time. The
// pure decision behind it is covered in PolicyTests.
final class DisplayOverrideControllerTests: XCTestCase {
    private var fake: FakeDisplayEnvironment!
    private var controller: DisplayOverrideController!
    private var grace: TimeInterval { DisplayOverrideController.failSafeGrace }

    override func setUp() {
        super.setUp()
        fake = FakeDisplayEnvironment()
        controller = DisplayOverrideController(environment: fake.environment)
    }

    /// Default scenario: the reported regression — a 30-min lock timer
    /// against macOS `displaysleep` 5.
    private func evaluate(target: Int = 1800, displaysleep: Int? = 5, asleep: Bool = false) {
        controller.evaluate(effectiveIdleSeconds: target, displaySleepMinutes: displaysleep,
                            screensAsleep: asleep)
    }

    // MARK: holding the assertion

    func testHoldAcquiresAssertionWithFailSafeTimeout() {
        fake.idle = 10
        evaluate()
        XCTAssertEqual(fake.created.map(\.id), [1])
        XCTAssertEqual(fake.created[0].timeout, 1790 + grace, accuracy: 0.001,
                       "covers the remaining window plus the fail-safe grace")
        XCTAssertTrue(controller.isHolding)
        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(controller.recheckIn, 1790)
        XCTAssertEqual(fake.appNap, [true], "App Nap off while the override is engaged")
        XCTAssertTrue(fake.logs.contains { $0.contains("holding PreventUserIdleDisplaySleep") })
    }

    // Every 30 s tick re-evaluates; none of them may touch the assertion
    // while its timeout already covers the idle stretch.
    func testTicksReuseAssertionWhileTimeoutCoversTheStretch() {
        fake.idle = 10
        evaluate()
        for _ in 1...10 {
            fake.advance(30)
            fake.idle += 30
            evaluate()
        }
        XCTAssertEqual(fake.created.count, 1)
        XCTAssertTrue(fake.extended.isEmpty)
        XCTAssertTrue(fake.released.isEmpty)
        XCTAssertEqual(fake.appNap, [true])
        XCTAssertEqual(controller.recheckIn, 1490)
        XCTAssertEqual(fake.logs.filter { $0.contains("holding") }.count, 1, "logged once, not per tick")
    }

    // The user comes back: the idle stretch restarts, so the same assertion
    // is extended in place — releasing it here would hand powerd an
    // unasserted display whose idle time is already past displaysleep.
    func testUserActivityExtendsTimeoutInPlace() {
        fake.idle = 10
        evaluate()
        fake.advance(600)
        fake.idle = 2
        evaluate()
        XCTAssertEqual(fake.created.count, 1, "never re-created")
        XCTAssertEqual(fake.extended.map(\.id), [1])
        XCTAssertEqual(fake.extended[0].timeout, 1798 + grace, accuracy: 0.001)
        XCTAssertTrue(fake.released.isEmpty)
        XCTAssertEqual(controller.recheckIn, 1798)
    }

    func testNeverLockRunsOnRollingWindow() {
        fake.idle = 100_000
        evaluate(target: 0)
        XCTAssertEqual(fake.created[0].timeout, DisplayOverrideController.rollingWindow + grace,
                       accuracy: 0.001)
        XCTAssertNil(controller.recheckIn, "no target to wake up for")
        XCTAssertEqual(controller.state, .active)

        fake.advance(240)
        evaluate(target: 0)
        XCTAssertEqual(fake.extended.count, 1, "window extended before it can lapse")
        XCTAssertEqual(controller.lockAttempts, 0)
        XCTAssertEqual(fake.lockCalls, 0)
    }

    func testStateGoesInactiveWhenNotNeeded() {
        fake.idle = 5
        evaluate(displaysleep: 60)
        XCTAssertEqual(controller.state, .inactive)
        XCTAssertTrue(fake.created.isEmpty)
        XCTAssertNil(controller.recheckIn)

        evaluate(displaysleep: 5)
        XCTAssertEqual(controller.state, .active)
        evaluate(displaysleep: 60)
        XCTAssertEqual(controller.state, .inactive, "displaysleep raised: override retired")
        XCTAssertEqual(fake.released, [1])
    }

    // MARK: releasing

    func testReleasesWhenLockedOrAsleep() {
        fake.idle = 5
        evaluate()
        fake.locked = true
        evaluate()
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(fake.released, [1])
        XCTAssertEqual(fake.appNap, [true, false])
        XCTAssertEqual(controller.state, .active, "still needed once the user unlocks")
        XCTAssertNil(controller.recheckIn)
        XCTAssertTrue(controller.screenIsLocked)

        // Unlocked and active again: a fresh assertion.
        fake.locked = false
        fake.idle = 1
        evaluate()
        XCTAssertEqual(fake.created.map(\.id), [1, 2])
        evaluate(asleep: true)
        XCTAssertEqual(fake.released, [1, 2], "lid closed: never keep the display backlit")
    }

    func testStopReleasesWithoutLocking() {
        fake.idle = 5
        evaluate()
        controller.stop(reason: "Lock Now")
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(fake.lockCalls, 0)
        XCTAssertEqual(fake.appNap, [true, false])
        XCTAssertEqual(fake.released, [1])
    }

    // MARK: locking at the target

    func testLocksAtTargetAfterReleasingAssertion() {
        fake.idle = 10
        evaluate()
        fake.advance(1790)
        fake.idle = 1800
        evaluate()
        XCTAssertEqual(Array(fake.events.suffix(2)), ["release:1", "lock"],
                       "our assertion must be gone before the lock, so the lock screen can sleep")
        XCTAssertEqual(fake.lockCalls, 1)
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(controller.lockAttempts, 1)
        XCTAssertEqual(controller.recheckIn, DisplayOverrideController.lockVerifyDelay)
        XCTAssertEqual(fake.appNap, [true, false])
    }

    func testConfirmsLockOnVerifyPass() {
        fake.idle = 1800
        evaluate()
        fake.advance(2)
        fake.locked = true
        evaluate()
        XCTAssertEqual(fake.lockCalls, 1, "already locked: no further attempts")
        XCTAssertEqual(controller.lockAttempts, 0)
        XCTAssertNil(controller.recheckIn)
        XCTAssertTrue(fake.logs.contains { $0.contains("auto-lock confirmed after 1 attempt") })
    }

    // A lock request that does not take effect is retried on the verify
    // passes, a bounded number of times per idle stretch.
    func testRetriesLockThenGivesUpPerIdleStretch() {
        fake.idle = 1800
        evaluate()
        for attempt in 2...DisplayOverrideController.maxLockAttempts {
            fake.advance(2)
            fake.idle += 2
            evaluate()
            XCTAssertEqual(fake.lockCalls, attempt)
        }
        fake.advance(2)
        fake.idle += 2
        evaluate()
        XCTAssertEqual(fake.lockCalls, DisplayOverrideController.maxLockAttempts, "capped")
        XCTAssertNil(controller.recheckIn)
        XCTAssertTrue(fake.logs.contains { $0.contains("did not take effect after 3 attempts") })
        XCTAssertEqual(controller.state, .active, "still needed, just not achieved")

        // New activity starts a fresh stretch: hold again, lock again.
        fake.idle = 1
        evaluate()
        XCTAssertEqual(fake.created.count, 1)
        fake.advance(1800)
        fake.idle = 1800
        evaluate()
        XCTAssertEqual(fake.lockCalls, DisplayOverrideController.maxLockAttempts + 1)
    }

    // A 30 s tick landing between a lock request and its verify pass must
    // not fire a second request.
    func testEvaluateInsideVerifyCooldownDoesNotDoubleLock() {
        fake.idle = 1800
        evaluate()
        fake.advance(0.5)
        fake.idle += 0.5
        evaluate()
        XCTAssertEqual(fake.lockCalls, 1)
        XCTAssertEqual(controller.recheckIn ?? 0, 1.5, accuracy: 0.001)
    }

    // Video playback or a call keeps the display awake through its own
    // assertion: don't interrupt it, but lock soon after it lets go.
    func testExternalDisplayAssertionDefersLock() {
        fake.externalAssertion = true
        fake.idle = 1800
        evaluate()
        XCTAssertEqual(fake.lockCalls, 0)
        XCTAssertEqual(controller.lockAttempts, 0, "deferring is not a failed attempt")
        XCTAssertEqual(controller.recheckIn ?? 0, DisplayOverrideController.externalAssertionPoll,
                       accuracy: 0.001)
        fake.advance(5)
        evaluate()
        XCTAssertEqual(fake.lockCalls, 0)

        fake.externalAssertion = false
        fake.advance(5)
        fake.idle += 10
        evaluate()
        XCTAssertEqual(fake.lockCalls, 1)
    }

    // A 60-min temporary override held the display; it expires at 35 min
    // idle back onto a 20-min schedule: the screen must lock right away.
    func testShortenedTargetWhileHoldingLocksPromptly() {
        fake.idle = 0
        evaluate(target: 3600, displaysleep: 30)
        XCTAssertTrue(controller.isHolding)
        fake.advance(2100)
        fake.idle = 2100
        evaluate(target: 1200, displaysleep: 30)
        XCTAssertEqual(fake.events, ["release:1", "lock"])
    }

    // MARK: failure paths

    func testFailedCreateReportsFailedStateAndRecovers() {
        fake.allowCreate = false
        fake.idle = 5
        evaluate()
        XCTAssertEqual(controller.state, .failed)
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(fake.appNap, [], "no App Nap guard without an assertion")
        XCTAssertEqual(controller.recheckIn, 1795, "keeps re-evaluating")

        fake.allowCreate = true
        fake.nextID = 7
        fake.advance(1)
        fake.idle += 1
        evaluate()
        XCTAssertEqual(controller.state, .active)
        XCTAssertEqual(fake.created.map(\.id), [7])
    }

    // Frozen past the fail-safe timeout: powerd already dropped the
    // assertion, so the stale id is released and a fresh one created —
    // never an extension of something that no longer exists.
    func testTimedOutAssertionIsReplacedNotExtended() {
        fake.idle = 5
        evaluate()
        fake.advance(2000)
        fake.idle = 1500
        evaluate()
        XCTAssertTrue(fake.extended.isEmpty)
        XCTAssertEqual(fake.released, [1])
        XCTAssertEqual(fake.created.map(\.id), [1, 2])
        XCTAssertEqual(fake.created[1].timeout, 300 + grace, accuracy: 0.001)
        XCTAssertTrue(controller.isHolding)
        XCTAssertEqual(fake.appNap, [true], "guard stayed on across the replacement")
    }

    func testRefusedExtensionFallsBackToFreshAssertion() {
        fake.idle = 5
        evaluate()
        fake.extendSucceeds = false
        fake.advance(120)
        fake.idle = 1
        evaluate()
        XCTAssertEqual(fake.extended.map(\.id), [1])
        XCTAssertEqual(fake.released, [1])
        XCTAssertEqual(fake.created.map(\.id), [1, 2])
        XCTAssertEqual(fake.appNap, [true], "guard never toggled off in between")
    }

    // If an extension fails AND acquiring the replacement also fails, the
    // App Nap guard must be dropped cleanly instead of leaking.
    func testFailedReplacementDropsAppNapGuard() {
        fake.idle = 5
        evaluate()
        fake.extendSucceeds = false
        fake.allowCreate = false
        fake.advance(120)
        fake.idle = 1
        evaluate()
        XCTAssertEqual(controller.state, .failed)
        XCTAssertFalse(controller.isHolding)
        XCTAssertEqual(fake.appNap, [true, false])
    }
}

/// Records every side effect the controller performs, in order.
private final class FakeDisplayEnvironment {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var idle: Double = 0
    var locked = false
    var externalAssertion = false
    var allowCreate = true
    var nextID: IOPMAssertionID = 1
    var extendSucceeds = true

    private(set) var created: [(id: IOPMAssertionID, timeout: TimeInterval, details: String)] = []
    private(set) var extended: [(id: IOPMAssertionID, timeout: TimeInterval)] = []
    private(set) var released: [IOPMAssertionID] = []
    private(set) var lockCalls = 0
    private(set) var appNap: [Bool] = []
    private(set) var logs: [String] = []
    private(set) var events: [String] = []

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    var environment: DisplayOverrideController.Environment {
        let fake = self
        return DisplayOverrideController.Environment(
            now: { fake.now },
            idleSeconds: { fake.idle },
            isScreenLocked: { fake.locked },
            createAssertion: { timeout, details in
                guard fake.allowCreate else { return nil }
                let id = fake.nextID
                fake.nextID += 1
                fake.created.append((id, timeout, details))
                return id
            },
            extendAssertion: { id, timeout in
                fake.extended.append((id, timeout))
                return fake.extendSucceeds
            },
            releaseAssertion: { id in
                fake.released.append(id)
                fake.events.append("release:\(id)")
            },
            hasExternalDisplayAssertion: { fake.externalAssertion },
            lockScreen: {
                fake.lockCalls += 1
                fake.events.append("lock")
            },
            setAppNapPrevented: { fake.appNap.append($0) },
            log: { fake.logs.append($0) })
    }
}
