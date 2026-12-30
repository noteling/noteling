import Darwin
import Foundation
import Testing
@testable import Familiar

/// Single-flight act lock (Quill event-fec43d4c, exit corrected in event-963b3d86): every `--ensure` call that may
/// act (muted, unmuted, left, audio_joined, recover) takes an exclusive, non-blocking flock on
/// `<binding file>.act-lock` before its first look and holds it through readback. A held lock refuses at once with
/// reason `ensure_busy`, exit 20: no wait, no press, no token spent, no binding change. `baseline` and the read-only
/// `audio` take no lock. The kernel frees the lock when the holder dies, so a SIGKILLed call never wedges the next.
@Suite(.serialized) @MainActor
struct HeadlessEnsureActLockTests {
    typealias T = HeadlessEnsureTests
    typealias R = HeadlessEnsureRecoverTests

    static let busy: Int32 = 20

    static func lockFile(_ world: T.World) -> URL { world.store.appendingPathExtension("act-lock") }

    /// A second, real process holding the act lock, as another `--ensure` call would.
    final class Holder {
        let process = Process()
        init(_ file: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = ["-e", "use Fcntl qw(:flock); open(my $f, '>>', $ARGV[0]) or die; "
                + "flock($f, LOCK_EX) or die; $| = 1; print \"L\\n\"; sleep 120;", file.path]
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            // Blocks until the holder has the lock and says so.
            let said = String(data: out.fileHandleForReading.availableData, encoding: .utf8) ?? ""
            #expect(said.hasPrefix("L"))
        }
        func killHard() {
            guard process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        deinit { killHard() }
    }

    /// Whether this process can take the act lock right now (a separate open file, so it conflicts like another call).
    static func free(_ file: URL) -> Bool {
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        flock(fd, LOCK_UN)
        return true
    }

    /// Another descriptor for the open file that holds the act lock, as a process being started has for a moment (#408).
    /// Nil when this process doesn't have the lock file open.
    static func copyOfOpenLock(_ file: URL) -> Int32? {
        var want = stat(), have = stat()
        guard stat(file.path, &want) == 0 else { return nil }
        for fd in 0..<min(getdtablesize(), 10_240)
        where fstat(fd, &have) == 0 && have.st_dev == want.st_dev && have.st_ino == want.st_ino {
            let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            return copy >= 0 ? copy : nil
        }
        return nil
    }

    static func recoverable() -> T.World {
        let world = T.World()
        _ = R.baseline(world)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(400)
        R.leaves(world)
        return world
    }

    @Test func aHeldLockRefusesRecoverAtOnceAndPressesNothing() throws {
        let world = Self.recoverable()
        let holder = try Holder(Self.lockFile(world))
        let before = world.clock, windows = world.windows
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == Self.busy && report.exit == Self.busy && !report.ok && report.reason == "ensure_busy")
        #expect(world.pressed.isEmpty && world.spent.isEmpty && world.clock == before && world.windows == windows)
        holder.killHard()
    }

    @Test func aHeldLockRefusesASecondEnsureAndLeavesTheBindingAlone() throws {
        let (world, b) = T.joined(muted: false)
        T.mutes(world)
        let holder = try Holder(Self.lockFile(world))
        let refused = T.run(world, T.args("muted", baseline: b))
        #expect(refused.0 == Self.busy && refused.1.reason == "ensure_busy" && world.pressed.isEmpty && world.spent.isEmpty)
        holder.killHard()
        // Nothing was bound or spent by the refusal: the same first call still binds and mutes afterwards.
        let after = T.run(world, T.args("muted", baseline: b))
        #expect(after.0 == 0 && after.1.ok && world.pressed == ["Mute audio"])
    }

    @Test(arguments: ["unmuted", "left", "audio_joined"])
    func everyActingStateTakesTheLock(state: String) throws {
        let (world, b) = T.joined(muted: true)
        let holder = try Holder(Self.lockFile(world))
        let (code, report, _) = T.run(world, T.args(state, baseline: b))
        #expect(code == Self.busy && report.reason == "ensure_busy" && world.pressed.isEmpty && world.spent.isEmpty)
        holder.killHard()
    }

    @Test func theLockIsFreeAfterTheHolderIsKilled() throws {
        let world = Self.recoverable()
        world.helpersFollowMeetings = true
        let holder = try Holder(Self.lockFile(world))
        #expect(!Self.free(Self.lockFile(world)))
        holder.killHard()
        #expect(Self.free(Self.lockFile(world)))
        let (code, report, _) = T.run(world, R.recover)
        #expect(code == 0 && report.ok && world.pressed == ["Leave"])
    }

    @Test func baselineAndAudioTakeNoLock() throws {
        let world = T.World()
        let holder = try Holder(Self.lockFile(world))
        let (code, report, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        #expect(code == 0 && report.ok)
        world.windows.append(T.meeting(muted: true))
        world.clock = world.clock.addingTimeInterval(5)
        let audio = T.run(world, ["--ensure", "audio", "--profile", "zoom", "--json", "--baseline", report.baseline ?? ""])
        #expect(audio.0 == 0 && audio.1.reason != "ensure_busy")
        holder.killHard()
    }

    @Test func theLockIsHeldFromTheFirstLookThroughReadbackAndFreedAfter() {
        let (world, b) = T.joined(muted: false)
        let file = Self.lockFile(world)
        var atLook: Bool?, atPress: Bool?, atWait: [Bool] = []
        world.onAlive = { if atLook == nil { atLook = Self.free(file) } }
        world.onPress["Mute audio"] = { w in
            atPress = Self.free(file)
            w.onWait = { w in
                atWait.append(Self.free(file))
                w.windows = w.windows.map { $0.id == 77 ? T.meeting(muted: true) : $0 }
            }
        }
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == 0 && report.ok && report.pressed == true)
        #expect(atLook == false && atPress == false && !atWait.isEmpty && atWait.allSatisfy { !$0 })
        #expect(Self.free(file))
    }

    @Test func aRefusalLeavesTheLockFreeForTheNextCall() throws {
        let world = Self.recoverable()
        let file = Self.lockFile(world)
        _ = T.run(world, ["--ensure", "recover", "--profile", "zoom", "--json", "--token", "zz"])
        #expect(Self.free(file))
    }

    /// #408: the lock ends with the call, even while a copy of its open file is still around. `reacts` false is a call
    /// that runs into its deadline.
    @Test(arguments: [true, false])
    func aCopyOfTheOpenLockFileDoesNotKeepTheLock(reacts: Bool) throws {
        let (world, b) = T.joined(muted: false)
        let file = Self.lockFile(world)
        if reacts { T.mutes(world) }
        var copy: Int32?
        world.onAlive = { if copy == nil { copy = Self.copyOfOpenLock(file) } }
        let first = T.run(world, T.args("muted", baseline: b))
        world.onAlive = nil
        let held = try #require(copy, "The call never had the lock file open")
        defer { close(held) }
        #expect(first.0 == (reacts ? 0 : HeadlessEnsure.Exit.unknownOutcome.rawValue) && world.pressed == ["Mute audio"])
        #expect(Self.free(file))
        T.mutes(world)
        let next = T.run(world, T.args(reacts ? "unmuted" : "muted", baseline: b, key: String(repeating: "3e", count: 32)))
        #expect(next.0 == 0 && next.1.reason != "ensure_busy")
        #expect(world.pressed == ["Mute audio", reacts ? "Unmute audio" : "Mute audio"])
    }
}
