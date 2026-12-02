import AppKit
import Foundation
import Testing
@testable import Familiar

/// A note whose time came while the Mac slept, or while Noteling was closed, comes up once when Noteling looks again:
/// at launch, when the Mac wakes, or when its late timer fires. Back to 12 hours; older ones stay folded. A note set to
/// a time already past doesn't glow.
@Suite @MainActor struct MemoCatchUpTests {
    /// 2026-09-21, 10:13:20 AM in New York.
    private let at = Date(timeIntervalSince1970: 1_790_000_000)

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("memos-catchup-\(UUID().uuidString)")
    }

    /// A store on `dir` whose clock reads `now()`, gathering what it wakes.
    private func store(_ dir: URL?, _ now: @escaping () -> Date, _ woken: @escaping (String) -> Void) -> MemoStore {
        let store = MemoStore(directory: dir)
        store.trashes = false
        store.clock = now
        store.onWake = { woken($0.id) }
        return store
    }

    private func note(_ store: MemoStore, due: Date, collapsed: Bool = true) -> String {
        var memo = store.blank()
        memo.text = "Call the dentist"
        memo.when = due
        memo.collapsed = collapsed
        store.save(memo)
        return memo.id
    }

    @Test func aTimeMissedWhileClosedComesUpOnceAtLaunch() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = at
        var woken: [String] = []
        let wakes = NotificationCenter()
        let first = store(dir, { now }, { woken.append($0) })
        first.start(wakes: wakes)
        let id = note(first, due: at.addingTimeInterval(600))

        // Closed through its time; opened five minutes after it.
        now = at.addingTimeInterval(900)
        let second = store(dir, { now }, { woken.append($0) })
        #expect(second.all.count == 1)
        second.start(wakes: wakes)
        let once = woken
        #expect(once == [id])
        #expect(second.memo(id: id)?.collapsed == false)

        // Opened again a minute later: not again.
        now = at.addingTimeInterval(960)
        let third = store(dir, { now }, { woken.append($0) })
        third.start(wakes: wakes)
        let after = woken
        #expect(after == [id])
    }

    @Test func aTimeMoreThanTwelveHoursAgoStaysFolded() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = at
        var woken: [String] = []
        let wakes = NotificationCenter()
        let first = store(dir, { now }, { woken.append($0) })
        first.start(wakes: wakes)
        let old = note(first, due: at.addingTimeInterval(3_600))
        let recent = note(first, due: at.addingTimeInterval(3 * 3_600))

        // Back after a night away: the first was 13 hours ago, the second 11.
        now = at.addingTimeInterval(14 * 3_600)
        let second = store(dir, { now }, { woken.append($0) })
        second.start(wakes: wakes)
        let seen = woken
        #expect(!seen.contains(old))
        #expect(seen == [recent])
        #expect(second.memo(id: old)?.collapsed == true)
    }

    @Test func aTimeBeforeTheLastLookDoesNotComeUpAgain() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = at
        var woken: [String] = []
        let wakes = NotificationCenter()
        let first = store(dir, { now }, { woken.append($0) })
        first.start(wakes: wakes)
        // Open already, so waking it writes nothing to the note itself.
        let id = note(first, due: at.addingTimeInterval(300), collapsed: false)
        now = at.addingTimeInterval(600)
        first.wakeDue()
        let once = woken
        #expect(once == [id])

        now = at.addingTimeInterval(1_200)
        let second = store(dir, { now }, { woken.append($0) })
        second.start(wakes: wakes)
        first.wakeDue()
        let after = woken
        #expect(after == [id])
    }

    @Test func withNoLastLookOnRecordOnlyAJustPassedTimeComesUp() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = at.addingTimeInterval(-3_600)
        var woken: [String] = []
        // Written before this version looked at anything: no last look on record.
        let before = store(dir, { now }, { woken.append($0) })
        let fiveAgo = note(before, due: at.addingTimeInterval(-300))
        let minuteAgo = note(before, due: at.addingTimeInterval(-60))

        now = at
        let updated = store(dir, { now }, { woken.append($0) })
        updated.start(wakes: NotificationCenter())
        let seen = woken
        #expect(!seen.contains(fiveAgo))
        #expect(seen == [minuteAgo])
    }

    @Test func theMacWakingLooksAgain() {
        var now = at
        var woken: [String] = []
        let wakes = NotificationCenter()
        let store = store(nil, { now }, { woken.append($0) })
        store.start(wakes: wakes)
        let id = note(store, due: at.addingTimeInterval(60))

        // Asleep through it; the timer hasn't come round.
        now = at.addingTimeInterval(200)
        wakes.post(name: NSWorkspace.didWakeNotification, object: nil)
        let seen = woken
        #expect(seen == [id])
    }

    @Test func aWakePostedOffMainComesUpOnMain() async {
        var now = at
        var woken: [String] = []
        var onMain: [Bool] = []
        let wakes = NotificationCenter()
        let store = store(nil, { now }, { woken.append($0); onMain.append(Thread.isMainThread) })
        store.start(wakes: wakes)
        let id = note(store, due: at.addingTimeInterval(60))

        // The wake arrives on a background thread.
        now = at.addingTimeInterval(200)
        DispatchQueue.global().async { wakes.post(name: NSWorkspace.didWakeNotification, object: nil) }
        for _ in 0..<200 where woken.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        let seen = woken
        let main = onMain
        #expect(seen == [id])
        #expect(main == [true])
    }

    @Test func aTimerThatFiresLateStillWakesTheNote() {
        var now = at
        var woken: [String] = []
        let store = store(nil, { now }, { woken.append($0) })
        store.start(wakes: NotificationCenter())
        let id = note(store, due: at.addingTimeInterval(60))
        now = at.addingTimeInterval(200)
        store.wakeDue()
        let seen = woken
        #expect(seen == [id])
    }

    @Test func aNoteSetToATimeAlreadyPastDoesNotGlow() {
        let dir = folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        var now = at.addingTimeInterval(-3 * 3_600)
        var woken: [String] = []
        let wakes = NotificationCenter()
        let first = store(dir, { now }, { woken.append($0) })
        first.start(wakes: wakes)

        // Three quiet hours later, a note is written for ten minutes ago.
        now = at
        let id = note(first, due: at.addingTimeInterval(-600))
        first.wakeDue()
        wakes.post(name: NSWorkspace.didWakeNotification, object: nil)
        now = at.addingTimeInterval(60)
        let second = store(dir, { now }, { woken.append($0) })
        second.start(wakes: wakes)
        let seen = woken
        #expect(!seen.contains(id))
        #expect(seen.isEmpty)
    }
}
