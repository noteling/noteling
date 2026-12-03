import FamiliarContracts
import Testing
@testable import Familiar

/// A new window or sheet in the target is news for the model, not a failed action (#ISSUE).
/// On the Claude Code path an error result stops every later computer action in the turn,
/// so this notice must not be one.
struct TargetNoticeTests {
    @Test
    func aWindowThatAppearsIsToldToTheNextClickAsNewsNotAsAnError() throws {
        var notice = TargetNotice()
        notice.windowAppeared(in: "Google Chrome")
        let next = notice.take(before: "left_click")
        let told = try #require(next, "The click must not run unseen into a new window")
        #expect(told.isError == false)
        let text = try #require(told.content as? String)
        #expect(text.contains("Google Chrome"))
        #expect(text.contains("Not done"))
        #expect(text.contains("screenshot"))
    }

    @Test
    func theNoticeIsToldOnceThenActionsRun() {
        var notice = TargetNotice()
        notice.windowAppeared(in: "Google Chrome")
        _ = notice.take(before: "left_click")
        let again = notice.take(before: "left_click")
        #expect(again == nil)
        #expect(notice.pending == nil)
    }

    @Test
    func aScreenshotIsWhatTheNoticeAsksForSoItRunsAndTakesTheNoticeAway() {
        var notice = TargetNotice()
        notice.windowAppeared(in: "Google Chrome")
        let look = notice.take(before: "screenshot")
        #expect(look == nil, "The screenshot the notice asks for must run")
        let click = notice.take(before: "left_click")
        #expect(click == nil, "After a fresh look the next click runs")
    }

    @Test
    func nothingIsToldWhenNoWindowAppeared() {
        var notice = TargetNotice()
        let none = notice.take(before: "left_click")
        #expect(none == nil)
        notice.windowAppeared(in: nil)
        notice.clear()
        let cleared = notice.take(before: "left_click")
        #expect(cleared == nil)
    }
}
