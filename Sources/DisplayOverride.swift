// DisplayOverride.swift — runtime for the automatic display-sleep override.
//
// When macOS's `displaysleep` is shorter than LockKeeper's lock timer,
// powerd turns the display — and with it the lock chain — off before the
// timer fires. LockKeeper cannot edit `pmset` without admin rights, so it
// holds a `PreventUserIdleDisplaySleep` IOKit assertion instead, but only
// for as long as the user is still inside the timer window: on macOS 27+
// that assertion suppresses the screen saver too, so a permanent one (the
// `caffeinate -d` of earlier releases) produced a screen that never locked.
// The controller releases the assertion and locks the screen itself the
// moment idle time reaches the target.
//
// Every decision comes from the pure `Policy.displayOverrideAction`; this
// type only owns the side effects (assertion lifecycle with its fail-safe
// timeout, lock attempts, App Nap guard) behind an injected environment, so
// the sequencing is unit-tested with fakes instead of real idle time.

import Foundation
import IOKit.pwr_mgt

final class DisplayOverrideController {
    // The assertion carries a kernel-enforced timeout as a fail-safe: a hung
    // or frozen LockKeeper can never pin a display on forever. powerd turns
    // the assertion off this long after the latest moment we meant to
    // release it ourselves, and stock display sleep takes over.
    static let failSafeGrace: TimeInterval = 60
    // Never-lock has no target to release at, so its assertion runs on a
    // rolling window of this length that every evaluation keeps extending.
    static let rollingWindow: TimeInterval = 5 * 60
    // Lock requests per idle stretch past the target, spaced by
    // `lockVerifyDelay` so each one is confirmed before the next.
    static let maxLockAttempts = 3
    static let lockVerifyDelay: TimeInterval = 2
    // While another app holds a display-sleep assertion past our target,
    // look again this often so the lock fires soon after it lets go.
    static let externalAssertionPoll: TimeInterval = 5

    /// Every side effect the controller performs, injected so tests drive
    /// the sequencing with fakes instead of real idle time.
    struct Environment {
        var now: () -> Date = { Date() }
        var idleSeconds: () -> Double
        var isScreenLocked: () -> Bool
        /// Creates the assertion with the given timeout; nil on failure.
        var createAssertion: (TimeInterval, String) -> IOPMAssertionID?
        /// Extends a live assertion's timeout without releasing it.
        var extendAssertion: (IOPMAssertionID, TimeInterval) -> Bool
        var releaseAssertion: (IOPMAssertionID) -> Void
        /// True while another process holds `PreventUserIdleDisplaySleep`.
        var hasExternalDisplayAssertion: () -> Bool
        var lockScreen: () -> Void
        /// Keeps timers firing on time while the override is engaged (App
        /// Nap off); never blocks system idle sleep.
        var setAppNapPrevented: (Bool) -> Void
        var log: (String) -> Void = { _ in }

        /// The real system: IOKit assertions, the session's idle time and
        /// lock state, and the login framework's immediate lock.
        static func live(log: @escaping (String) -> Void) -> Environment {
            Environment(
                idleSeconds: Policy.userIdleSeconds,
                isScreenLocked: Policy.isScreenLocked,
                createAssertion: Policy.createDisplaySleepAssertion,
                extendAssertion: Policy.extendDisplaySleepAssertion,
                releaseAssertion: Policy.releaseDisplaySleepAssertion,
                hasExternalDisplayAssertion: Policy.hasActiveDisplaySleepAssertion,
                lockScreen: Policy.lockScreenNow,
                setAppNapPrevented: AppNapGuard.setEnabled,
                log: log)
        }
    }

    private let env: Environment

    private(set) var state: DisplayOverrideState = .inactive
    /// Last lock-screen reading; mirrored into AppState by the owner.
    private(set) var screenIsLocked = false
    /// Lock requests made for the current idle stretch past the target.
    private(set) var lockAttempts = 0
    /// How soon the owner must call `evaluate` again; nil = nothing pending.
    private(set) var recheckIn: TimeInterval?

    private var assertionID: IOPMAssertionID = 0
    private var assertionExpiresAt: Date?
    private var appNapPrevented = false
    private var lastLockAttemptAt: Date?
    private var lastDecision = ""

    var isHolding: Bool { assertionID != 0 }

    init(environment: Environment) {
        env = environment
    }

    /// Re-evaluates the override for the current moment. Call on the main
    /// thread whenever an input may have changed (tick, config or power
    /// change, screens sleep/wake, lock/unlock) and once `recheckIn`
    /// seconds after it returns.
    func evaluate(effectiveIdleSeconds target: Int,
                  displaySleepMinutes: Int?,
                  screensAsleep: Bool) {
        let now = env.now()
        let idle = env.idleSeconds()
        screenIsLocked = env.isScreenLocked()
        let needed = Policy.displayOverrideNeeded(effectiveIdleSeconds: target,
                                                  displaySleepMinutes: displaySleepMinutes)
        // Lock attempts belong to ONE idle stretch past the target: they
        // reset as soon as the user is active again, the target stops
        // needing an override, or the screen is locked or asleep.
        let pastTarget = target > 0 && idle >= Double(target)
        let attemptsBeforeReset = lockAttempts
        if !needed || !pastTarget || screenIsLocked || screensAsleep {
            lockAttempts = 0
        }

        recheckIn = nil
        let action = Policy.displayOverrideAction(
            effectiveIdleSeconds: target,
            displaySleepMinutes: displaySleepMinutes,
            idleSeconds: idle,
            screenLocked: screenIsLocked,
            screensAsleep: screensAsleep,
            wasHoldingAssertion: isHolding,
            gaveUpLocking: attemptsBeforeReset >= Self.maxLockAttempts)

        switch action {
        case .hold(let remaining):
            hold(target: target, remaining: remaining, now: now)
            recheckIn = remaining
        case .release:
            if screenIsLocked, attemptsBeforeReset > 0 {
                env.log("display override: auto-lock confirmed after "
                        + "\(attemptsBeforeReset) \(attemptsBeforeReset == 1 ? "attempt" : "attempts")")
            } else if attemptsBeforeReset >= Self.maxLockAttempts {
                logDecision("display override: auto-lock did not take effect after "
                            + "\(attemptsBeforeReset) attempts, stock display sleep takes over")
            }
            release(reason: screenIsLocked ? "screen locked"
                     : screensAsleep ? "screens asleep"
                     : needed ? "lock attempts exhausted" : "not needed")
            if !needed { state = .inactive }
        case .releaseAndLock:
            release(reason: "idle reached the lock target")
            state = needed ? .active : .inactive
            lockIfUnblocked(now: now)
        }
    }

    /// Drops the assertion without evaluating (Lock Now, quit).
    func stop(reason: String) {
        lockAttempts = 0
        recheckIn = nil
        release(reason: reason)
    }

    // MARK: assertion lifecycle

    private func setAppNap(_ on: Bool) {
        guard appNapPrevented != on else { return }
        appNapPrevented = on
        env.setAppNapPrevented(on)
    }

    private func hold(target: Int, remaining: TimeInterval?, now: Date) {
        let window = remaining ?? Self.rollingWindow
        let timeout = window + Self.failSafeGrace
        let expiresAt = now.addingTimeInterval(timeout)
        let remainingLife = assertionExpiresAt?.timeIntervalSince(now) ?? 0
        if isHolding, remainingLife >= window {
            // The existing timeout already outlives this idle stretch.
            state = .active
            return
        }
        if isHolding, remainingLife > 1, env.extendAssertion(assertionID, timeout) {
            assertionExpiresAt = expiresAt
            logDecision(holdLine(target: target))
            state = .active
            return
        }
        // Not holding, the fail-safe fired while we were frozen, or the
        // extension was refused: start a fresh assertion.
        if isHolding { env.releaseAssertion(assertionID) }
        assertionID = 0
        assertionExpiresAt = nil
        if let id = env.createAssertion(timeout, assertionDetails(target: target)) {
            assertionID = id
            assertionExpiresAt = expiresAt
            setAppNap(true)
            logDecision(holdLine(target: target))
            state = .active
        } else {
            setAppNap(false)
            state = .failed
            logDecision("display override: FAILED to acquire PreventUserIdleDisplaySleep "
                        + "(target \(target) s)")
        }
    }

    private func release(reason: String) {
        let wasHolding = isHolding
        if isHolding {
            env.releaseAssertion(assertionID)
        }
        assertionID = 0
        assertionExpiresAt = nil
        setAppNap(false)
        if wasHolding {
            lastDecision = ""
            env.log("display override: released PreventUserIdleDisplaySleep (\(reason))")
        }
    }

    /// Locks unless a verification pass for the previous attempt is still
    /// pending, or another app is keeping the display awake.
    private func lockIfUnblocked(now: Date) {
        if let last = lastLockAttemptAt {
            let since = now.timeIntervalSince(last)
            if since < Self.lockVerifyDelay {
                recheckIn = Self.lockVerifyDelay - since
                return
            }
        }
        if env.hasExternalDisplayAssertion() {
            logDecision("display override: lock deferred, another app keeps the display awake")
            recheckIn = Self.externalAssertionPoll
            return
        }
        lockAttempts += 1
        lastLockAttemptAt = now
        env.lockScreen()
        env.log("display override: idle reached the lock target, "
                + "auto-lock attempt \(lockAttempts)/\(Self.maxLockAttempts)")
        lastDecision = ""
        recheckIn = Self.lockVerifyDelay
    }

    private func holdLine(target: Int) -> String {
        "display override: holding PreventUserIdleDisplaySleep (target \(target) s)"
    }

    private func assertionDetails(target: Int) -> String {
        target > 0
            ? "Keeps the display on until the \(target / 60)-min idle lock fires"
            : "Keeps the display on while auto-lock is off"
    }

    /// Logs a standing decision only when it differs from the previous one,
    /// so the 30 s tick never floods the debug log.
    private func logDecision(_ line: String) {
        guard line != lastDecision else { return }
        lastDecision = line
        env.log(line)
    }
}

/// Keeps LockKeeper's timers out of App Nap while the display-sleep override
/// is engaged, so the release-and-lock deadline fires on time. Uses the
/// user-initiated activity that still allows idle system sleep: unlike a
/// keep-awake assertion it never keeps the Mac awake on its own.
enum AppNapGuard {
    private static var token: NSObjectProtocol?

    static func setEnabled(_ on: Bool) {
        if on {
            guard token == nil else { return }
            token = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "LockKeeper display-sleep override: the idle lock must fire on time")
        } else {
            if let current = token {
                ProcessInfo.processInfo.endActivity(current)
            }
            token = nil
        }
    }
}
