import Foundation
import Testing
@testable import Familiar

/// The deck: the card on top and what each stamp does. Not now puts the matter away; Mine takes it and makes it a note;
/// Do it holds the card off the deck while its press waits, can be taken back, and runs after the seconds pass.
@Suite @MainActor struct DeckModelTests {
    private let at = Date(timeIntervalSince1970: 1_790_000_000)

    private func fixture() -> (model: DeckModel, matters: Matters, log: MemoryLog, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deck-\(UUID().uuidString)")
        let log = MemoryLog(directory: dir.appendingPathComponent("memory"))
        log.clock = { self.at }
        let matters = Matters(directory: nil)
        matters.clock = { self.at }
        matters.memory = log
        let model = DeckModel(matters: matters)
        model.clock = { self.at }
        model.stampSeconds = 0
        model.undoSeconds = 0
        return (model, matters, log, dir)
    }

    private func matter(_ id: String, _ headline: String, urgent: Bool = false, action: Bool = true, next: String? = nil, minutesAgo: Double = 0) -> Matter {
        let ref = FindingRef(job: "team/pages", id: id)
        let view = MatterView(headline: headline, text: "Words about \(headline).", action: action ? MatterView.Action(finding: ref, run: "nudge", label: "Nudge warehouse") : nil,
                              next: next, page: "https://shop.example.com/\(id)", tone: urgent ? .urgent : .calm)
        var matter = Matter(id: id, findings: [ref], state: .open, view: view, jobName: "Pages up", byline: "Yang", createdAt: at, updatedAt: at)
        matter.writtenAt = at.addingTimeInterval(-minutesAgo * 60)
        return matter
    }

    private func lines(_ dir: URL) throws -> [[String: Any]] {
        let file = dir.appendingPathComponent("memory").appendingPathComponent("2026-09-21.jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return try text.split(separator: "\n").map { try #require(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
    }

    @Test func theCardOnTopIsUrgentFirstThenNewestAndTheRestWait() {
        let (model, matters, _, _) = fixture()
        matters.save(matter("m-old", "Old", minutesAgo: 60))
        matters.save(matter("m-new", "New", minutesAgo: 1))
        matters.save(matter("m-urgent", "Urgent", urgent: true, minutesAgo: 30))
        #expect(model.cards.map(\.id) == ["m-urgent", "m-new", "m-old"] && model.card?.headline == "Urgent" && model.more == 2 && model.count == 3)
    }

    @Test func aNextStepHandsTheCardToTheChatAndPutsTheMatterAway() throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "Lena wants the deck", action: false, next: "Reply to Lena"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        var handed: [(String, String)] = []
        model.handoff = { handed.append(($0.id, $1)) }
        #expect(model.card?.next == "Reply to Lena" && model.card?.action == nil)
        model.stamp(.next, on: "m-2")   // a card with an action has no next step to take
        #expect(matters.matter(id: "m-2")?.state == .open && handed.isEmpty)
        model.stamp(.next, on: "m-1")
        let quiet = try #require(matters.matter(id: "m-1"))
        #expect(quiet.state == .quiet && quiet.why == "Handed to the chat: Reply to Lena." && handed.map(\.0) == ["m-1"] && handed.first?.1 == "Reply to Lena")
        #expect(model.card?.id == "m-2")
        #expect(try lines(dir).contains { $0["stamp"] as? String == "next" && $0["step"] as? String == "Reply to Lena" && $0["matter"] as? String == "m-1" })
        // What the chat is asked: the step, then the card, then the matter to look up.
        #expect(DeckModel.request(quiet, step: "Reply to Lena") == "Reply to Lena\nAbout Lena wants the deck: Words about Lena wants the deck. https://shop.example.com/m-1\n(matter m-1, in Noteling's matters)")
    }

    @Test func notNowPutsTheMatterAwayAndMineMakesItANote() throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        var mine: [Matter] = []
        model.mine = { mine.append($0) }
        model.stamp(.notNow, on: "m-1")
        #expect(matters.matter(id: "m-1")?.state == .quiet && matters.matter(id: "m-1")?.why == Matter.putAway && model.card?.id == "m-2")
        model.stamp(.mine, on: "m-2")
        let taken = try #require(matters.matter(id: "m-2"))
        #expect(taken.state == .yours && taken.why == Matter.taken && mine.map(\.id) == ["m-2"] && model.card == nil)
        // A card already off the deck takes no stamp; a card with no action takes no Do it.
        model.stamp(.mine, on: "m-1")
        #expect(mine.count == 1)
        matters.save(matter("m-3", "Three", action: false))
        model.stamp(.doIt, on: "m-3")
        #expect(model.pending == nil && model.card?.id == "m-3")
        let stamps = try lines(dir).compactMap { $0["stamp"] as? String }
        #expect(stamps == ["not now", "mine"])
    }

    @Test func doItWaitsCanBeTakenBackAndThenRuns() async throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        var pressed: [String] = []
        model.press = { matter, action in
            pressed.append(matter.id + ":" + action.run)
            return FindingPress(label: action.label, at: self.at, said: "Nudged.", failed: false)
        }
        model.undoSeconds = 60
        model.stamp(.doIt, on: "m-1")
        // Off the deck while it waits; the matter is still open underneath; nothing has run.
        #expect(model.pending == PendingPress(id: "m-1", label: "Nudge warehouse", until: at.addingTimeInterval(60)))
        #expect(model.card?.id == "m-2" && model.count == 1 && matters.matter(id: "m-1")?.state == .open && pressed.isEmpty)
        model.undo()
        #expect(model.pending == nil && model.card?.id == "m-1" && model.count == 2 && pressed.isEmpty)

        // Stamped again and left alone: it runs, the matter goes quiet with what was done, and the result shows.
        model.stamp(.doIt, on: "m-1")
        await model.flush()
        #expect(pressed == ["m-1:nudge"] && model.pending == nil)
        #expect(matters.matter(id: "m-1")?.state == .quiet && matters.matter(id: "m-1")?.why == Matter.done("Nudge warehouse"))
        #expect(model.said == "Nudge warehouse · 10:13 AM" && model.card?.id == "m-2")
        let stamps = try lines(dir).compactMap { $0["stamp"] as? String }
        #expect(stamps == ["do", "undo", "do", "do"])

        // A press that fails says so.
        model.press = { _, action in FindingPress(label: action.label, at: self.at, said: "job.py failed: KeyError: 'order'", failed: true) }
        model.stamp(.doIt, on: "m-2")
        await model.flush()
        #expect(model.said == "Couldn't nudge warehouse: job.py failed: KeyError: 'order'")
    }

    private func pressing(_ model: DeckModel, failed: Bool = false) -> () -> [String] {
        var pressed: [String] = []
        model.press = { matter, action in
            pressed.append(matter.id)
            return FindingPress(label: action.label, at: self.at, said: failed ? "job.py failed: KeyError: 'order'" : "Nudged.", failed: failed)
        }
        return { pressed }
    }

    // #239: a second Do it while one waits runs the waiting press at once, then waits its own seconds.
    @Test func aSecondDoItRunsTheWaitingOneAtOnceAndUndoTakesBackOnlyTheSecond() async throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        let pressed = pressing(model)
        model.undoSeconds = 60
        model.stamp(.doIt, on: "m-1")
        model.stamp(.doIt, on: "m-2")
        await model.settled()
        let first = matters.matter(id: "m-1")
        #expect(pressed() == ["m-1"])
        #expect(first?.state == .quiet && first?.why == Matter.done("Nudge warehouse"))
        #expect(model.pending?.id == "m-2" && matters.matter(id: "m-2")?.state == .open && model.cards.isEmpty)
        model.undo()
        let back = model.cards.map(\.id)
        #expect(back == ["m-2"] && model.pending == nil)
        #expect(matters.matter(id: "m-1")?.state == .quiet && pressed() == ["m-1"])
    }

    @Test func aSecondDoItThenQuittingPressesBothOnce() async throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        let pressed = pressing(model)
        model.undoSeconds = 60
        model.stamp(.doIt, on: "m-1")
        model.stamp(.doIt, on: "m-2")
        await model.flush()
        let ids = pressed().sorted()
        #expect(ids == ["m-1", "m-2"] && model.pending == nil)
        #expect(matters.matter(id: "m-1")?.state == .quiet && matters.matter(id: "m-2")?.state == .quiet)
    }

    @Test func theFirstDoItIsNeverPressedTwiceWhenItsSecondsRunOut() async throws {
        let (model, matters, _, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        let pressed = pressing(model)
        model.undoSeconds = 0.3
        model.stamp(.doIt, on: "m-1")
        model.stamp(.doIt, on: "m-2")
        await model.settled()
        // Wait well past both presses' seconds: m-2 runs once on its own, m-1 doesn't run again.
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let ids = pressed()
        #expect(ids.filter { $0 == "m-1" }.count == 1)
        #expect(ids.filter { $0 == "m-2" }.count == 1)
    }

    // #240: a failed press leaves the card on the deck, not filed as done and not counted.
    @Test func aFailedDoItPutsTheCardBackAndIsNotCountedAsDone() async throws {
        let (model, matters, log, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        let pressed = pressing(model, failed: true)
        model.stamp(.doIt, on: "m-1")
        await model.flush()
        let kept = matters.matter(id: "m-1")
        #expect(pressed() == ["m-1"] && model.pending == nil)
        #expect(kept?.state == .open && kept?.why != Matter.done("Nudge warehouse"))
        let deck = model.cards.map(\.id)
        #expect(deck == ["m-1"])
        #expect(model.said == "Couldn't nudge warehouse: job.py failed: KeyError: 'order'")
        let receipt = Receipt.today(log: log, matters: matters, now: at)
        #expect(receipt.did.isEmpty && receipt.decided == 0)
        let logged = try lines(dir)
        #expect(!logged.contains { $0["did"] != nil })
        #expect(logged.contains { $0["stamp"] as? String == "tried" && $0["failed"] as? String == "Nudge warehouse" && $0["matter"] as? String == "m-1" })
        // The person can still decide: Not now puts it away.
        model.stamp(.notNow, on: "m-1")
        #expect(matters.matter(id: "m-1")?.state == .quiet && matters.matter(id: "m-1")?.why == Matter.putAway)
    }

    @Test func aDoItWithNothingToPressStillGoesQuietAsDone() async throws {
        let (model, matters, log, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        model.stamp(.doIt, on: "m-1")
        await model.flush()
        let quiet = matters.matter(id: "m-1")
        #expect(quiet?.state == .quiet && quiet?.why == Matter.done("Nudge warehouse") && model.cards.isEmpty)
        let receipt = Receipt.today(log: log, matters: matters, now: at)
        #expect(receipt.did.count == 1)
    }

    // #244: once a press has started it can't be taken back. Undo isn't offered and does nothing; a second Do it
    // leaves the press under way to finish once, and doesn't clear the second's own wait.
    @Test func aPressUnderWayCannotBeTakenBackAndRunsOnce() async throws {
        let (model, matters, log, dir) = fixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        matters.save(matter("m-1", "One"))
        matters.save(matter("m-2", "Two", minutesAgo: 5))
        var pressed: [String] = []
        var held: [CheckedContinuation<Void, Never>] = []
        model.press = { matter, action in
            pressed.append(matter.id)
            // Only the first m-1 press is held, so a press started twice finishes instead of hanging the test.
            if pressed == ["m-1"] { await withCheckedContinuation { held.append($0) } }
            return FindingPress(label: action.label, at: self.at, said: "Nudged.", failed: false)
        }
        model.undoSeconds = 60
        model.stamp(.doIt, on: "m-1")
        let quitting = Task { await model.flush() }
        for _ in 0..<2000 where held.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        try #require(held.count == 1)
        // Under way: the line says so, and undo is neither offered nor does anything.
        let under = model.pending
        #expect(under?.id == "m-1" && under?.pressing == true)
        model.undo()
        let after = model.pending
        let deck = model.cards.map(\.id)
        #expect(after?.id == "m-1" && after?.pressing == true)
        #expect(deck == ["m-2"])
        let undone = try lines(dir).contains { $0["stamp"] as? String == "undo" }
        #expect(!undone)
        // A second Do it meanwhile: m-2 waits its own seconds and can still be taken back; m-1 isn't started again.
        model.stamp(.doIt, on: "m-2")
        await model.settled()
        let second = model.pending
        #expect(second?.id == "m-2" && second?.pressing == false)
        for waiting in held { waiting.resume() }
        held.removeAll()
        await quitting.value
        await model.settled()
        let ids = pressed
        #expect(ids == ["m-1"])
        let last = model.pending
        #expect(last?.id == "m-2")
        #expect(matters.matter(id: "m-1")?.state == .quiet)
        model.undo()
        let back = model.cards.map(\.id)
        #expect(back == ["m-2"] && model.pending == nil)
        let receipt = Receipt.today(log: log, matters: matters, now: at)
        #expect(receipt.did.count == 1)
        for waiting in held { waiting.resume() }
    }
}
