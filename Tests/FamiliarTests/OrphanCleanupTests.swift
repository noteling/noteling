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
        let grouped = CLIChildren.signal(pid, SIGKILL, ownGroup: own, groupOf: { _ in group },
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
        CLIChildren.add(child)
        let started = Date()
        CLIChildren.stopAll(grace: 0.3)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(!CLIChildren.isTracked(child))
        let deadline = Date().addingTimeInterval(3)
        while (child.isRunning || kill(grandchild, 0) == 0) && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        #expect(!child.isRunning, "the child that ignores SIGTERM is still running")
        #expect(kill(grandchild, 0) == -1 && errno == ESRCH, "the child's own child is still running")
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
