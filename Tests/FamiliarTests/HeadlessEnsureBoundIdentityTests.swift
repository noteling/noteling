import Foundation
import Testing
@testable import Familiar

/// Acting `--ensure` reports the bound meeting window's pid, its start time in ms and its CGWindowID (Quill 12-18, for
/// Stand's bind_speech proof): present and equal to B's binding on success and on every refusal or failure after the
/// window was resolved; absent before the bind. Numbers only. Made-up Zoom world (pid 501, started 1000 s, window 77).
@Suite(.serialized) @MainActor
struct HeadlessEnsureBoundIdentityTests {
    typealias T = HeadlessEnsureTests
    typealias M = HeadlessEnsureMicOnlyTests
    typealias G = HeadlessEnsureGenericTests

    /// B's record in the world's binding file.
    static func record(_ world: T.World, _ b: String) -> EnsureBindings.Record? {
        guard case .records(let records) = EnsureBindings.read(world.store, secret: T.secret) else { return nil }
        return records[EnsureBindings.slot(b, secret: T.secret)]
    }

    /// The three fields are present and equal to the binding's pid, start time and window.
    static func matchesBinding(_ report: HeadlessEnsure.Report, _ world: T.World, _ b: String,
                               _ comment: Comment? = nil) {
        let r = record(world, b)
        #expect(r?.pid != nil && r?.window != nil, comment)
        #expect(report.pid != nil && report.pid == r?.pid, comment)
        #expect(report.pid_started != nil && report.pid_started == r?.started.flatMap { Int64($0) }, comment)
        #expect(report.window_id != nil && report.window_id == r?.window, comment)
        #expect(report.pid == 501 && report.pid_started == 1_000_000 && report.window_id == 77, comment)
        // Stand's observer compares pid_started byte for byte with B's own copies entry ("pid_startms"), so check
        // it against the token itself, not only against the binding record (Quill 12-18, #361 follow-up).
        let entries = Self.tokenCopies(b).filter { $0.hasPrefix("\(report.pid ?? -1)_") }
        #expect(entries.count == 1, comment)
        #expect(entries.first == report.pid.flatMap { p in report.pid_started.map { "\(p)_\($0)" } }, comment)
    }

    /// The copies field of a baseline token `b1.<at>.<pid_startms,...>.<ids>.<mac>`, as its "pid_startms" entries.
    static func tokenCopies(_ b: String) -> [String] {
        let parts = b.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == "b1" else { return [] }
        return parts[2].split(separator: ",").map(String.init)
    }

    static func absent(_ report: HeadlessEnsure.Report, _ comment: Comment? = nil) {
        #expect(report.pid == nil && report.pid_started == nil && report.window_id == nil, comment)
    }

    // MARK: - Present and equal to the binding

    @Test
    func exit0OnTheFirstBindCarriesTheBoundWindow() {
        let (world, b) = T.joined(muted: false)
        T.mutes(world)
        let (code, report, _) = T.run(world, T.args("muted", baseline: b))
        #expect(code == 0 && report.ok && report.pressed == true)
        Self.matchesBinding(report, world, b)
    }

    @Test
    func exit0MicOnlyOnAVerifiedSessionCarriesTheBoundWindow() {
        let (world, b) = M.bound()
        T.mutes(world)
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == 0 && report.ok && report.state_after == "muted")
        Self.matchesBinding(report, world, b)
    }

    @Test
    func exit0WithNothingToPressCarriesTheBoundWindow() {
        let (world, b) = M.bound(muted: true)
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == 0 && report.ok && report.pressed == false)
        Self.matchesBinding(report, world, b)
    }

    @Test
    func exit13NoReadbackCarriesTheBoundWindow() {
        let (world, b) = M.bound()
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.unknownOutcome.rawValue && report.pressed == true)
        Self.matchesBinding(report, world, b)
    }

    @Test
    func exit21DeadlineBeforePressAfterTheBindCarriesTheBoundWindow() {
        let (world, b) = M.bound()
        var hands = world.hands()
        let windows = hands.anyLayer!   // #368: every window read on these paths
        hands.anyLayer = { copy in world.clock = world.clock.addingTimeInterval(1.5); return windows(copy) }
        let (code, report, _) = G.run(hands, M.micOnly("muted", baseline: b))
        #expect(code == M.refused && report.reason == "deadline_before_press")
        Self.matchesBinding(report, world, b)
    }

    // MARK: - Absent before the bind

    @Test
    func exit21NotBoundHasNoWindow() {
        let (world, b) = T.joined(muted: false)
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == M.refused && report.reason == "not_bound")
        Self.absent(report)
    }

    @Test
    func exit20EnsureBusyHasNoWindow() throws {
        let (world, b) = M.bound()
        let holder = try HeadlessEnsureActLockTests.Holder(HeadlessEnsureActLockTests.lockFile(world))
        defer { holder.killHard() }
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.busy.rawValue && report.reason == "ensure_busy")
        Self.absent(report)
    }

    @Test
    func baselineAndRefusalsBeforeTheBindHaveNoWindow() {
        let world = T.World()
        let (_, base, _) = T.run(world, ["--ensure", "baseline", "--profile", "zoom", "--json"])
        Self.absent(base, "baseline")
        let (code, stale, _) = { () -> (Int32, HeadlessEnsure.Report, String) in
            let (w, b) = T.joined(muted: false)
            w.clock = w.clock.addingTimeInterval(HeadlessEnsure.baselineFresh + 1)
            return T.run(w, T.args("muted", baseline: b))
        }()
        #expect(code == HeadlessEnsure.Exit.ambiguous.rawValue && stale.reason == "baseline_stale")
        Self.absent(stale, "baseline_stale")
    }

    @Test
    func aChangedWindowIsNeverReportedAsTheBoundOne() {
        // The bound window 77 is gone and a new meeting window 78 shows: exit 11, and neither 77 nor 78 is reported.
        let (world, b) = M.bound()
        world.windows = world.windows.map { $0.id == 77 ? T.meeting(78, muted: false) : $0 }
        let (code, report, _) = T.run(world, M.micOnly("muted", baseline: b))
        #expect(code == HeadlessEnsure.Exit.bindingLost.rawValue && report.reason == "window_gone")
        Self.absent(report)
    }
}
