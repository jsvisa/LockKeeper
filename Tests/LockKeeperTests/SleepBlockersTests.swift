import XCTest
@testable import LockKeeper

final class SleepBlockersTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let ownPID: Int32 = 1007

    private func assertion(_ type: String, name: String, pid: Int,
                           process: String, heldSeconds: TimeInterval,
                           onBehalfOf: Int? = nil) -> [String: Any] {
        var a: [String: Any] = [
            "AssertType": type,
            "AssertName": name,
            "AssertPID": pid,
            "Process Name": process,
            "AssertStartWhen": now.addingTimeInterval(-heldSeconds),
        ]
        if let onBehalfOf { a["AssertionOnBehalfOfPID"] = onBehalfOf }
        return a
    }

    private func reduce(_ table: [Int: [[String: Any]]],
                        names: [Int32: String] = [:],
                        terminable: Set<Int32> = []) -> [SleepBlocker] {
        SleepBlockers.reduce(table, ownPID: ownPID, now: now,
                             nameForPID: { names[$0] },
                             isTerminable: { terminable.contains($0) })
    }

    // The overnight case from the field: two leaked "Capturing" holds.
    func testLeakedCaptureAssertionsCollapseIntoOneDisplayBlocker() {
        let hours: TimeInterval = 3600
        let out = reduce([52548: [
            assertion("NoDisplaySleepAssertion", name: "Capturing", pid: 52548,
                      process: "Orca", heldSeconds: 7 * hours),
            assertion("NoDisplaySleepAssertion", name: "Capturing", pid: 52548,
                      process: "Orca", heldSeconds: 7.5 * hours),
        ]])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].process, "Orca")
        XCTAssertEqual(out[0].kind, .display)
        XCTAssertEqual(out[0].count, 2)
        XCTAssertEqual(out[0].since, now.addingTimeInterval(-7.5 * hours),
                       "the oldest hold defines how long it has been stuck")
    }

    func testOwnDisplayOverrideAssertionIsIgnored() {
        let out = reduce([1007: [
            assertion("PreventUserIdleDisplaySleep", name: "LockKeeper display-sleep override",
                      pid: 1007, process: "LockKeeper", heldSeconds: 1800),
        ]])
        XCTAssertTrue(out.isEmpty)
    }

    func testOwnCaffeinateIsIgnoredButForeignCaffeinateNamesItsRequester() {
        let out = reduce([
            12238: [assertion("PreventUserIdleSystemSleep", name: "caffeinate command-line tool",
                              pid: 12238, process: "caffeinate", heldSeconds: 7200,
                              onBehalfOf: 1007)],
            9000: [assertion("PreventUserIdleSystemSleep", name: "caffeinate command-line tool",
                             pid: 9000, process: "caffeinate", heldSeconds: 7200,
                             onBehalfOf: 4321)],
        ], names: [4321: "Terminal"])
        XCTAssertEqual(out.map(\.process), ["Terminal"])
        XCTAssertEqual(out[0].kind, .system)
        XCTAssertEqual(out[0].pid, 4321)
        XCTAssertEqual(out[0].holderPID, 9000,
                       "quitting must target the caffeinate helper, not Terminal")
        XCTAssertEqual(out[0].holderName, "caffeinate")
    }

    func testCanTerminateFollowsTheHolderNotTheRequester() {
        let table: [Int: [[String: Any]]] = [9000: [
            assertion("PreventUserIdleSystemSleep", name: "caffeinate command-line tool",
                      pid: 9000, process: "caffeinate", heldSeconds: 7200, onBehalfOf: 4321),
        ]]
        // Holder (caffeinate, 9000) is same-user; the requester (4321) is not.
        XCTAssertTrue(reduce(table, names: [4321: "Terminal"], terminable: [9000])[0].canTerminate)
        XCTAssertFalse(reduce(table, names: [4321: "Terminal"], terminable: [4321])[0].canTerminate)
    }

    func testRootOwnedHolderIsNotTerminable() {
        let out = reduce([560: [
            assertion("PreventUserIdleDisplaySleep", name: "audio", pid: 560,
                      process: "coreaudiod", heldSeconds: 3600),
        ]])
        XCTAssertFalse(out[0].canTerminate, "default policy offers no quit")
    }

    func testNeverOffersToTerminateLaunchdOrSelf() {
        XCTAssertFalse(SleepBlockers.isTerminableByUser(1, ownPID: ownPID))
        XCTAssertFalse(SleepBlockers.isTerminableByUser(0, ownPID: ownPID))
        let me = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(SleepBlockers.isTerminableByUser(me, ownPID: me))
    }

    func testSystemDaemonsOwnedByRootAreNotTerminableByUser() throws {
        // launchd-spawned root daemon: powerd runs as root on every Mac.
        var pid: Int32 = 0
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-x", "powerd"]
        let pipe = Pipe(); task.standardOutput = pipe
        try? task.run(); task.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        pid = Int32(text.split(separator: "\n").first.map(String.init) ?? "") ?? 0
        try XCTSkipIf(pid == 0, "powerd not visible")
        XCTAssertFalse(SleepBlockers.isTerminableByUser(pid, ownPID: ownPID))
    }

    func testForeignCaffeinateWithoutKnownRequesterKeepsItsOwnName() {
        let out = reduce([9000: [
            assertion("PreventUserIdleSystemSleep", name: "caffeinate command-line tool",
                      pid: 9000, process: "caffeinate", heldSeconds: 7200),
        ]])
        XCTAssertEqual(out.map(\.process), ["caffeinate"])
    }

    func testBriefAssertionsAreIgnored() {
        let out = reduce([5: [
            assertion("PreventUserIdleDisplaySleep", name: "video", pid: 5,
                      process: "Safari", heldSeconds: SleepBlockers.minHeldSeconds - 1),
        ]])
        XCTAssertTrue(out.isEmpty)
        let held = reduce([5: [
            assertion("PreventUserIdleDisplaySleep", name: "video", pid: 5,
                      process: "Safari", heldSeconds: SleepBlockers.minHeldSeconds),
        ]])
        XCTAssertEqual(held.count, 1)
    }

    func testSystemPlumbingProcessesAreIgnored() {
        var table: [Int: [[String: Any]]] = [:]
        for (i, name) in ["powerd", "bluetoothd", "WindowServer", "loginwindow"].enumerated() {
            table[100 + i] = [assertion("PreventUserIdleSystemSleep", name: "x", pid: 100 + i,
                                        process: name, heldSeconds: 3600)]
        }
        XCTAssertTrue(reduce(table).isEmpty)
    }

    func testNonSleepAssertionTypesAreIgnored() {
        let out = reduce([7: [
            assertion("BackgroundTask", name: "sync", pid: 7, process: "Mail", heldSeconds: 3600),
            assertion("PreventSystemSleep", name: "lid", pid: 7, process: "Mail", heldSeconds: 3600),
        ]])
        XCTAssertTrue(out.isEmpty)
    }

    func testDisplayBlockersSortBeforeSystemBlockersThenOldestFirst() {
        let out = reduce([
            1: [assertion("PreventUserIdleSystemSleep", name: "a", pid: 1,
                          process: "SysApp", heldSeconds: 9000)],
            2: [assertion("PreventUserIdleDisplaySleep", name: "b", pid: 2,
                          process: "NewDisplay", heldSeconds: 600)],
            3: [assertion("NoDisplaySleepAssertion", name: "c", pid: 3,
                          process: "OldDisplay", heldSeconds: 5000)],
        ])
        XCTAssertEqual(out.map(\.process), ["OldDisplay", "NewDisplay", "SysApp"])
    }

    func testSameProcessHoldingBothKindsYieldsTwoEntries() {
        let out = reduce([8: [
            assertion("PreventUserIdleDisplaySleep", name: "d", pid: 8, process: "Zoom", heldSeconds: 900),
            assertion("PreventUserIdleSystemSleep", name: "s", pid: 8, process: "Zoom", heldSeconds: 900),
        ]])
        XCTAssertEqual(out.map(\.kind), [.display, .system])
    }

    func testBadgeIsRedForDisplayGreyForSystemOnlyAndNoneWhenEmpty() {
        func blocker(_ kind: SleepBlockerKind) -> SleepBlocker {
            SleepBlocker(pid: 1, holderPID: 1, holderName: "x", canTerminate: false,
                         process: "x", kind: kind, reason: "r", since: now, count: 1)
        }
        XCTAssertNil(BlockerBadge.forBlockers([]))
        XCTAssertEqual(BlockerBadge.forBlockers([blocker(.system)]), .system)
        XCTAssertEqual(BlockerBadge.forBlockers([blocker(.display)]), .display)
        XCTAssertEqual(BlockerBadge.forBlockers([blocker(.system), blocker(.display)]), .display,
                       "any display holder outranks system-only ones")
    }

    func testHeldLabel() {
        XCTAssertEqual(SleepBlockers.heldLabel(since: now.addingTimeInterval(-45 * 60), now: now), "45m")
        XCTAssertEqual(SleepBlockers.heldLabel(since: now.addingTimeInterval(-7 * 3600 - 600), now: now), "7h")
        XCTAssertEqual(SleepBlockers.heldLabel(since: now.addingTimeInterval(60), now: now), "0m")
    }

    // The live reader must at least run and never report LockKeeper itself.
    func testLiveReadNeverReportsOwnProcess() {
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(SleepBlockers.current().contains { $0.pid == own })
    }
}
