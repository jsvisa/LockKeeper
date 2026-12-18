// SleepBlockers.swift — which OTHER processes keep the Mac or its display awake.
//
// LockKeeper schedules the lock, but any app that holds a display-sleep or
// idle-sleep IOKit assertion (a leaked screen capture, a video call, a
// third-party keep-awake tool, `caffeinate` started by a script) can keep the
// screen lit on the lock screen all night — and on macOS 27+ a display
// assertion also suppresses the screen saver. This file reads the system's
// assertion table and reduces it to the entries worth showing the user:
// foreign (not LockKeeper's own display override or its own `caffeinate`),
// non-system, and held long enough not to be a momentary blip.
//
// The reduction is a pure function over the raw table so tests feed it
// fixtures; only `current()` touches IOKit.

import AppKit
import Darwin
import Foundation
import IOKit.pwr_mgt

enum SleepBlockerKind: Equatable {
    /// Keeps the display lit (and, on macOS 27+, suppresses the screen saver
    /// and with it the lock).
    case display
    /// Keeps the system from idle sleep; the display may still turn off.
    case system
}

struct SleepBlocker: Equatable {
    /// The process the user recognises (for `caffeinate`: who it asserts for).
    let pid: Int32
    /// The process that actually holds the assertion; ending it is what
    /// releases the hold (for `caffeinate`: the helper, not its requester).
    let holderPID: Int32
    /// Name of `holderPID` ("caffeinate"), which can differ from `process`.
    let holderName: String
    /// True when LockKeeper may ask `holderPID` to quit without privileges
    /// (same user, not LockKeeper itself).
    let canTerminate: Bool
    /// Human name of the owner: the app/process, or for `caffeinate` the
    /// process it asserts on behalf of when that is known.
    let process: String
    let kind: SleepBlockerKind
    /// The assertion's own name ("Capturing", "caffeinate command-line tool").
    let reason: String
    /// When the longest-held assertion of this (process, kind) started.
    let since: Date
    /// How many assertions this process holds of this kind (collapsed).
    let count: Int
}

/// Which badge the menu bar icon carries for a set of blockers.
enum BlockerBadge: Equatable {
    /// A display holder: the screen stays lit and auto-lock may not fire.
    case display
    /// Only system-sleep holders: informational, locking is unaffected.
    case system

    static func forBlockers(_ blockers: [SleepBlocker]) -> BlockerBadge? {
        if blockers.contains(where: { $0.kind == .display }) { return .display }
        return blockers.isEmpty ? nil : .system
    }
}

enum SleepBlockers {
    /// Assertions younger than this are ignored: playback starting, a short
    /// capture, a download. Anything that outlasts it can actually keep a
    /// lock timer from being reached.
    static let minHeldSeconds: TimeInterval = 5 * 60

    /// System daemons whose assertions are plumbing, not something the user
    /// can act on (power management itself, input devices, the window server
    /// and the login window).
    static let ignoredProcesses: Set<String> = [
        "powerd", "bluetoothd", "WindowServer", "loginwindow",
    ]

    private static let displayTypes: Set<String> = [
        kIOPMAssertionTypePreventUserIdleDisplaySleep as String,
        kIOPMAssertionTypeNoDisplaySleep as String,
    ]
    private static let systemTypes: Set<String> = [
        kIOPMAssertionTypePreventUserIdleSystemSleep as String,
        kIOPMAssertionTypeNoIdleSleep as String,
    ]

    /// Pure reduction of `IOPMCopyAssertionsByProcess` output.
    /// - Parameters:
    ///   - byProcess: pid -> assertion dictionaries, as IOKit returns them.
    ///   - ownPID: LockKeeper's pid; its assertions, and any `caffeinate`
    ///     asserting on its behalf, are excluded.
    ///   - nameForPID: resolves a pid to a process name (injected for tests).
    /// - Returns: display blockers first, then system blockers; within a kind
    ///   the longest-held first.
    static func reduce(_ byProcess: [Int: [[String: Any]]],
                       ownPID: Int32,
                       now: Date,
                       minHeld: TimeInterval = minHeldSeconds,
                       nameForPID: (Int32) -> String?,
                       isTerminable: (Int32) -> Bool = { _ in false }) -> [SleepBlocker] {
        struct Key: Hashable { let pid: Int32; let holder: Int32; let holderName: String; let process: String; let display: Bool }
        var grouped: [Key: (reason: String, since: Date, count: Int)] = [:]

        for (pid, assertions) in byProcess {
            for a in assertions {
                guard let type = a["AssertType"] as? String else { continue }
                let isDisplay = displayTypes.contains(type)
                guard isDisplay || systemTypes.contains(type) else { continue }

                let ownerPID = Int32((a["AssertPID"] as? NSNumber)?.intValue ?? pid)
                let onBehalf = (a["AssertionOnBehalfOfPID"] as? NSNumber).map { Int32($0.intValue) }
                if ownerPID == ownPID || onBehalf == ownPID { continue }

                let holderName = (a["Process Name"] as? String) ?? nameForPID(ownerPID) ?? "pid \(ownerPID)"
                var name = holderName
                if let onBehalf, let behalfName = nameForPID(onBehalf) {
                    // `caffeinate` (and similar helpers) assert for someone
                    // else; that someone is who the user needs to find.
                    name = behalfName
                }
                if ignoredProcesses.contains(name) { continue }

                let since = (a["AssertStartWhen"] as? Date) ?? now
                guard now.timeIntervalSince(since) >= minHeld else { continue }

                let reason = (a["AssertName"] as? String) ?? type
                let key = Key(pid: onBehalf ?? ownerPID, holder: ownerPID, holderName: holderName,
                              process: name, display: isDisplay)
                if var existing = grouped[key] {
                    existing.count += 1
                    if since < existing.since {
                        existing.since = since
                        existing.reason = reason
                    }
                    grouped[key] = existing
                } else {
                    grouped[key] = (reason, since, 1)
                }
            }
        }

        return grouped
            .map { SleepBlocker(pid: $0.key.pid, holderPID: $0.key.holder,
                                holderName: $0.key.holderName,
                                canTerminate: isTerminable($0.key.holder),
                                process: $0.key.process,
                                kind: $0.key.display ? .display : .system,
                                reason: $0.value.reason, since: $0.value.since,
                                count: $0.value.count) }
            .sorted { lhs, rhs in
                if lhs.kind != rhs.kind { return lhs.kind == .display }
                if lhs.since != rhs.since { return lhs.since < rhs.since }
                return lhs.process < rhs.process
            }
    }

    /// Reads the live assertion table. Cheap and in-process (no subprocess).
    static func current(now: Date = Date()) -> [SleepBlocker] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let table = unmanaged?.takeRetainedValue() as? [Int: [[String: Any]]] else {
            return []
        }
        let own = ProcessInfo.processInfo.processIdentifier
        return reduce(table, ownPID: own, now: now, nameForPID: processName,
                      isTerminable: { isTerminableByUser($0, ownPID: own) })
    }

    /// Same-user, non-system process other than LockKeeper: the only kind
    /// that can be asked to quit without sudo. Root daemons (powerd,
    /// coreaudiod, ...) and other users' processes are never offered.
    static func isTerminableByUser(_ pid: Int32, ownPID: Int32) -> Bool {
        guard pid > 1, pid != ownPID else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_uid == getuid()
    }

    /// Asks the holder to quit: a graceful `terminate()` for a regular app
    /// (it may prompt to save), SIGTERM for a command-line helper such as
    /// `caffeinate`. Never force-kills. Returns false when nothing was sent.
    @discardableResult
    static func requestQuit(_ blocker: SleepBlocker) -> Bool {
        guard blocker.canTerminate,
              isTerminableByUser(blocker.holderPID, ownPID: ProcessInfo.processInfo.processIdentifier)
        else { return false }
        if let app = NSRunningApplication(processIdentifier: blocker.holderPID),
           app.activationPolicy == .regular {
            return app.terminate()
        }
        return kill(blocker.holderPID, SIGTERM) == 0
    }

    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: presentation

    /// "7h", "45m" — coarse on purpose; this is "is it stuck" information.
    static func heldLabel(since: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(since) / 60))
        if minutes >= 60 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }
}
