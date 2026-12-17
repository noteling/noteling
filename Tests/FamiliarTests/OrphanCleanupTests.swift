import Darwin
import Foundation
import Testing
@testable import Familiar
@testable import FamiliarRuntime

/// #320: Claude Code children end with Noteling; a killed run's workspace is removed by a later launch, never a
/// live run's.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct OrphanCleanupTests {
    // MARK: (b) signals go to the child's group when it leads one that isn't ours

    private final class Calls { var group: [(pid_t, Int32)] = []; var one: [(pid_t, Int32)] = [] }

    private func send(pid: pid_t, group: pid_t, own: pid_t) -> (Bool, Calls) {
        let calls = Calls()
        let grouped = CLIChildren.signal(pid, SIGKILL, group: group, ownGroup: own,
                                         killGroup: { calls.group.append(($0, $1)); return 0 },
                                         killOne: { calls.one.append(($0, $1)); return 0 })
        return (grouped, calls)
    }

    @Test func aChildLeadingItsOwnGroupIsSignalledByGroup() {
        let (grouped, calls) = send(pid: 500, group: 500, own: 77)
        #expect(grouped)
        #expect(calls.group.map(\.0) == [500] && calls.group.map(\.1) == [SIGKILL])
        #expect(calls.one.isEmpty)
    }

    @Test func aChildInOurGroupIsSignalledAlone() {
        let (grouped, calls) = send(pid: 77, group: 77, own: 77)
        #expect(!grouped && calls.group.isEmpty && calls.one.map(\.0) == [77])
    }

    @Test func aChildInAnotherGroupItDoesNotLeadIsSignalledAlone() {
        let (grouped, calls) = send(pid: 500, group: 400, own: 77)
        #expect(!grouped && calls.group.isEmpty && calls.one.map(\.0) == [500])
    }

    @Test func noPidIsNeverSignalled() {
        let (grouped, calls) = send(pid: 0, group: 0, own: 77)
        #expect(!grouped && calls.group.isEmpty && calls.one.isEmpty)
        // No pid leads a group, so neither the quit's liveness check nor a launch-time record can ever reach group 0
        // (killpg(0) is our own group) or -1 (every process we may signal).
        #expect(!CLIChildren.leadsOwnGroup(0, group: 0, ownGroup: 77))
        #expect(!CLIChildren.leadsOwnGroup(-1, group: -1, ownGroup: 77))
    }

    // MARK: (a) the app's quit stops live children, and SIGTERM/SIGHUP quit through the handler

    @Test func quitStopsALiveChildAndItsGroup() async throws {
        let child = Process()
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "trap '' TERM; /bin/sleep 30 & echo $!; wait"]
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        let line = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self)
        let grandchild = try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer {
            if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
            if kill(grandchild, 0) == 0 { _ = kill(grandchild, SIGKILL) }
        }
        let registry = CLIChildRegistry()   // its own registry: a parallel suite's live turns are never stopped here
        registry.add(child)
        let started = Date()
        registry.stopAll(grace: 0.3)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(!registry.isTracked(child))
        let deadline = Date().addingTimeInterval(3)
        while (child.isRunning || kill(grandchild, 0) == 0) && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(!child.isRunning, "the child that ignores SIGTERM is still running")
        #expect(kill(grandchild, 0) == -1 && errno == ESRCH, "the child's own child is still running")
    }

    /// A child can be over while a helper it started, which ignores SIGTERM, still runs in its group: the quit checks
    /// the group recorded at launch, not only the child, and ends the helper too.
    @Test func quitEndsAHelperThatOutlivesItsChild() async throws {
        let child = Process()
        let output = Pipe(), input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "(trap '' TERM; exec /bin/sleep 30) </dev/null >/dev/null & echo $!; read x"]
        child.standardOutput = output
        child.standardInput = input
        child.standardError = FileHandle.nullDevice
        try child.run()
        let registry = CLIChildRegistry()
        registry.add(child)   // at launch, as the client does
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let helper = try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer {
            if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
            if kill(helper, 0) == 0 { _ = kill(helper, SIGKILL) }
        }
        #expect(getpgid(helper) == child.processIdentifier, "the helper isn't in the child's group")
        try input.fileHandleForWriting.close()   // the child reads EOF and exits; the helper stays
        child.waitUntilExit()
        #expect(kill(helper, 0) == 0, "the helper should still be running before the quit")
        #expect(CLIChildren.isAlive(child, in: registry), "a child whose group still has a member reads as over")
        registry.stopAll(grace: 0.3)
        let deadline = Date().addingTimeInterval(3)
        while (child.isRunning || kill(helper, 0) == 0) && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(!child.isRunning, "the child is still running")
        #expect(kill(helper, 0) == -1 && errno == ESRCH, "the helper that ignores SIGTERM outlived its child")
    }

    private final class Signals: @unchecked Sendable {
        var group: [(pid_t, Int32)] = []; var one: [(pid_t, Int32)] = []
    }

    /// A child that ends on SIGTERM ends the quit's wait as soon as it is gone, not after the whole grace, and gets no
    /// SIGKILL afterwards: its pid and group may already belong to something else.
    @Test func quitStopsWaitingOnceTheChildIsGoneAndSendsNoKill() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) } }
        let signals = Signals()
        let registry = CLIChildRegistry()
        registry.add(child)
        let started = Date()
        registry.stopAll(grace: 3,
                         killGroup: { signals.group.append(($0, $1)); return killpg($0, $1) },
                         killOne: { signals.one.append(($0, $1)); return kill($0, $1) })
        #expect(Date().timeIntervalSince(started) < 1.5, "the quit waited out the grace for a child already gone")
        #expect(!child.isRunning)
        #expect(!(signals.group + signals.one).contains { $0.1 == SIGKILL }, "a child already gone was sent SIGKILL")
        #expect(signals.group.map(\.1) == [SIGTERM] && signals.one.isEmpty)
    }

    /// The group recorded at launch decides, never a lookup at quit: a recorded group that is ours is never signalled,
    /// and the child gets SIGTERM, then SIGKILL, alone.
    @Test func quitNeverSignalsOurOwnGroup() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) } }
        let pid = child.processIdentifier
        let own: pid_t = 4_000_000
        let signals = Signals()
        let registry = CLIChildRegistry()
        registry.add(child, group: own)
        registry.stopAll(grace: 0.1, ownGroup: own, groupAlive: { _ in true },
                         killGroup: { signals.group.append(($0, $1)); return 0 },
                         killOne: { signals.one.append(($0, $1)); return 0 })
        #expect(signals.group.isEmpty, "our own group was signalled")
        #expect(signals.one.map(\.0) == [pid, pid] && signals.one.map(\.1) == [SIGTERM, SIGKILL])
        #expect(!registry.isTracked(child))
    }

    /// A child recorded as leading its own group is signalled by that group even after its pid would read otherwise.
    @Test func quitUsesTheGroupRecordedAtLaunch() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) } }
        let pid = child.processIdentifier
        let signals = Signals()
        let registry = CLIChildRegistry()
        registry.add(child, group: pid)
        registry.stopAll(grace: 0.1, ownGroup: 77, groupAlive: { _ in true },
                         killGroup: { signals.group.append(($0, $1)); return 0 },
                         killOne: { signals.one.append(($0, $1)); return 0 })
        #expect(signals.one.isEmpty)
        #expect(signals.group.map(\.0) == [pid, pid] && signals.group.map(\.1) == [SIGTERM, SIGKILL])
    }

    /// Nothing to stop costs the quit nothing: an empty registry, or one whose children and groups are all gone,
    /// returns at once and signals nothing.
    @Test func quitWithNothingLiveReturnsAtOnce() throws {
        let signals = Signals()
        let empty = CLIChildRegistry()
        var started = Date()
        empty.stopAll(grace: 2, killGroup: { signals.group.append(($0, $1)); return 0 },
                      killOne: { signals.one.append(($0, $1)); return 0 })
        #expect(Date().timeIntervalSince(started) < 0.2)
        let done = Process()
        done.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try done.run()
        done.waitUntilExit()
        let ended = CLIChildRegistry()
        ended.add(done, group: done.processIdentifier)
        started = Date()
        ended.stopAll(grace: 2, ownGroup: 77, groupAlive: { _ in false },
                      killGroup: { signals.group.append(($0, $1)); return 0 },
                      killOne: { signals.one.append(($0, $1)); return 0 })
        #expect(Date().timeIntervalSince(started) < 0.2)
        #expect(signals.group.isEmpty && signals.one.isEmpty)
        #expect(!ended.isTracked(done))
    }

    @Test func theQuittingSignalsAreTermAndHup() {
        #expect(AppSignals.quitting == [SIGTERM, SIGHUP])
    }

    @Test(arguments: [SIGTERM, SIGHUP])
    func aQuittingSignalReachesTheQuitHandler(_ sig: Int32) {
        let queue = DispatchQueue(label: "orphan-cleanup-tests.signals")
        let quit = DispatchSemaphore(value: 0)
        let sources = AppSignals.quitOn([sig], queue: queue) { quit.signal() }
        defer { sources.forEach { $0.cancel() }; signal(sig, SIG_DFL) }
        // What was in effect, put back as "ignored" so the signal below can never end the test run.
        let previous = signal(sig, SIG_IGN)
        #expect(previous.map { unsafeBitCast($0, to: Int.self) } == 1, "the default action is still on")
        #expect(sources.count == 1)
        _ = kill(getpid(), sig)
        #expect(quit.wait(timeout: .now() + 2) == .success, "the quit handler never ran")
    }

    // MARK: (c) the launch sweep

    private func parent() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orphan-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @discardableResult
    private func workspace(_ name: String, in parent: URL, owner: pid_t?, age: TimeInterval = 0) throws -> URL {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        if let owner { try CLIWorkspaceSweep.recordOwner(in: url, pid: owner) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func theOwnerRecordReadsBack() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let w = try workspace("familiar-claude-A", in: p, owner: 4242)
        #expect(CLIWorkspaceSweep.owner(of: w) == 4242)
    }

    @Test func aLiveOwnersWorkspaceSurvivesHoweverOld() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let w = try workspace("familiar-claude-live", in: p, owner: 1001, age: 3 * 24 * 3600)
        let removed = CLIWorkspaceSweep.sweep(in: p, isAlive: { $0 == 1001 })
        #expect(removed.isEmpty && exists(w))
    }

    @Test func ourOwnLiveWorkspaceSurvivesTheRealLivenessCheck() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let w = try workspace("familiar-claude-mine", in: p, owner: getpid())
        #expect(CLIWorkspaceSweep.sweep(in: p).isEmpty && exists(w))
    }

    @Test func anEndedOwnersWorkspaceGoesEvenWhenNew() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let w = try workspace("familiar-claude-dead", in: p, owner: 1002)
        try Data("x".utf8).write(to: w.appendingPathComponent("input.jsonl"))
        let removed = CLIWorkspaceSweep.sweep(in: p, isAlive: { _ in false })
        #expect(removed == ["familiar-claude-dead"] && !exists(w))
    }

    @Test func anUnownedWorkspaceGoesOnlyAfterADay() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let fresh = try workspace("familiar-claude-fresh", in: p, owner: nil, age: 23 * 3600)
        let old = try workspace("familiar-claude-old", in: p, owner: nil, age: 25 * 3600)
        let removed = CLIWorkspaceSweep.sweep(in: p, isAlive: { _ in false })
        #expect(removed == ["familiar-claude-old"])
        #expect(exists(fresh) && !exists(old))
    }

    @Test func onlyTheExactPrefixIsTouched() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let others = try ["familiar-claudeX", "familiar-tests-1", "x-familiar-claude-1", "Familiar-claude-1"].map {
            try workspace($0, in: p, owner: 1003, age: 3 * 24 * 3600)
        }
        #expect(CLIWorkspaceSweep.sweep(in: p, isAlive: { _ in false }).isEmpty)
        #expect(others.allSatisfy(exists))
    }

    @Test func aSymlinkIsNeverFollowedOrRemoved() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let outside = try parent(); defer { try? FileManager.default.removeItem(at: outside) }
        let target = try workspace("kept", in: outside, owner: 1004, age: 3 * 24 * 3600)
        let link = p.appendingPathComponent("familiar-claude-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(CLIWorkspaceSweep.sweep(in: p, isAlive: { _ in false }).isEmpty)
        #expect(exists(target) && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func aSymlinkedOwnerRecordIsNoRecord() throws {
        let p = try parent(); defer { try? FileManager.default.removeItem(at: p) }
        let w = try workspace("familiar-claude-lnk", in: p, owner: nil)
        let elsewhere = p.appendingPathComponent("pidfile")
        try Data("1005\n".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: w.appendingPathComponent(CLIWorkspaceSweep.ownerFile), withDestinationURL: elsewhere)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: w.path)
        #expect(CLIWorkspaceSweep.owner(of: w) == nil)
        #expect(CLIWorkspaceSweep.sweep(in: p, isAlive: { _ in false }).isEmpty && exists(w))   // unowned and new: kept
    }
}
