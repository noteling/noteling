import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// A Watch Me step with no name is found again by where it was in the window. In a window of another size the thing at
/// that spot can be another, named control: then it is shown as a guess, not rung as sure, unless it says something the
/// card says (#233). The pages are made up.
@Suite
struct PlaceMatchGuessTests {
    static let url = "http://127.0.0.1:4310/"
    /// Recorded in a window 1280 wide: a nameless bell icon in the header.
    static let recorded = CGRect(x: 0, y: 0, width: 1_280, height: 900)
    static let bell = CGRect(x: 1_000, y: 20, width: 30, height: 30)

    static func fractions(_ r: CGRect, spot: Bool = false) -> [Double] {
        let w = recorded.width, h = recorded.height
        return spot ? [Double(r.midX / w), Double(r.midY / h), 0, 0]
                    : [Double(r.minX / w), Double(r.minY / h), Double(r.width / w), Double(r.height / h)]
    }

    static func step(_ say: String, spot: Bool = false) -> ShowStep {
        ShowStep(say: say, role: "AXButton", url: url, rect: fractions(bell, spot: spot))
    }

    static func button(_ name: String?, _ frame: CGRect, id: String? = nil) -> FakeNode {
        var attributes: [String: Any] = [:]
        if let name { attributes["AXTitle"] = name }
        if let id { attributes["AXDOMIdentifier"] = id }
        return FakeNode("AXButton", attributes, frame: frame)
    }

    static func window(width: CGFloat, _ controls: [FakeNode]) -> FakeNode {
        let frame = CGRect(x: 0, y: 0, width: width, height: 900)
        return FakeNode("AXWindow", [:], frame: frame, [FakeNode("AXWebArea", ["AXURL": url], frame: frame, controls)])
    }

    static func find(_ step: ShowStep, width: CGFloat, _ controls: [FakeNode]) -> ShowFinder.Found<FakeNode>? {
        let frame = CGRect(x: 0, y: 0, width: width, height: 900)
        return ShowFinder.find(step, in: window(width: width, controls), visibleArea: frame, windowFrame: frame)
    }

    /// Replayed 1366 wide: the bell moved with the right edge, and the spot where it was now holds this control.
    static let atTheSpot1366 = CGRect(x: 1_068, y: 20, width: 30, height: 30)
    static let bell1366 = CGRect(x: 1_150, y: 20, width: 30, height: 30)

    static let cards = ["Click here", "Click the icon", "Click the bell icon", "Open notifications"]

    // MARK: - Fail-first: another named control at the spot is a guess

    @Test(arguments: cards)
    func aNamedControlWithOnlyCommonWordsAtTheSpotIsAGuess(card: String) throws {
        // "Next" is named, but every word of it is common: it has nothing to check the card by. Not sure.
        let found = try #require(Self.find(Self.step(card), width: 1_366,
                                           [Self.button("Next", Self.atTheSpot1366), Self.button(nil, Self.bell1366)]))
        #expect(found.frame == Self.atTheSpot1366 && found.how == .place)
        #expect(found.unsure && found.guess == .noWordsToCheck)
    }

    @Test(arguments: ["Click here", "Click the icon"])
    func aCardWithNothingToGoByDoesNotMakeANamedControlSure(card: String) throws {
        for name in ["Refresh", "Sort"] {
            let found = try #require(Self.find(Self.step(card), width: 1_366,
                                               [Self.button(name, Self.atTheSpot1366), Self.button(nil, Self.bell1366)]))
            #expect(found.frame == Self.atTheSpot1366 && found.unsure && found.guess == .noWordsToCheck, "\(name)")
        }
    }

    @Test func aSpotStepOnANamedControlWithAVagueCardIsAGuess() throws {
        // The cost, on purpose: a click recorded as a spot that lands on a named control, in the same window, with the
        // fallback card. It may well be the step, but nothing says so: a guess.
        let found = try #require(Self.find(Self.step("Click here", spot: true), width: 1_280, [Self.button("Settings", Self.bell)]))
        #expect(found.frame == Self.bell && found.unsure && found.guess == .noWordsToCheck)
    }

    // MARK: - Pins: what stays sure

    @Test(arguments: cards)
    func theNamelessControlAtItsOwnSpotIsSure(card: String) throws {
        // Same window, same page: the bell, sure, whatever the card says.
        for spot in [false, true] {
            let found = try #require(Self.find(Self.step(card, spot: spot), width: 1_280,
                                               [Self.button(nil, Self.bell), Self.button("Next", CGRect(x: 1_100, y: 20, width: 30, height: 30))]))
            #expect(found.frame == Self.bell && !found.unsure, "spot \(spot)")
        }
    }

    @Test(arguments: cards)
    func aNamelessControlAtTheSpotInAWiderWindowIsSure(card: String) throws {
        let found = try #require(Self.find(Self.step(card), width: 1_366, [Self.button(nil, Self.atTheSpot1366)]))
        #expect(found.frame == Self.atTheSpot1366 && !found.unsure)
    }

    @Test func aNamedControlThatSaysWhatTheCardSaysIsSure() throws {
        let found = try #require(Self.find(Self.step("Open notifications"), width: 1_366, [Self.button("Notifications", Self.atTheSpot1366)]))
        #expect(found.frame == Self.atTheSpot1366 && !found.unsure)
    }

    @Test func aNamedControlThatSaysSomethingElseIsAGuessForThatReason() throws {
        let found = try #require(Self.find(Self.step("Open notifications"), width: 1_366, [Self.button("Settings", Self.atTheSpot1366)]))
        #expect(found.frame == Self.atTheSpot1366 && found.guess == .saysOther)
    }

    @Test func theNeighbourTheCardNamesIsStillTaken() throws {
        // The page moved: the spot holds Settings, and beside it, of its kind and size, is the one the card names.
        let notifications = CGRect(x: 1_030, y: 20, width: 30, height: 30)
        let found = try #require(Self.find(Self.step("Open notifications"), width: 1_366,
                                           [Self.button("Settings", Self.atTheSpot1366), Self.button("Notifications", notifications)]))
        #expect(found.frame == notifications && !found.unsure)
    }

    // MARK: - Pins: only a nameless step matched by place

    @Test func aNamedStepIsNotSecondGuessed() throws {
        var step = Self.step("Click here")
        step.label = "Refresh"
        let found = try #require(Self.find(step, width: 1_366, [Self.button("Refresh", CGRect(x: 200, y: 400, width: 80, height: 30))]))
        #expect(found.how == .kindAndName && !found.unsure)
    }

    @Test func aStepFoundByThePagesOwnIDIsNotSecondGuessed() throws {
        var step = Self.step("Click here")
        step.domID = "refresh-button"
        let found = try #require(Self.find(step, width: 1_366,
                                           [Self.button("Refresh", CGRect(x: 200, y: 400, width: 80, height: 30), id: "refresh-button")]))
        #expect(found.how == .id && !found.unsure)
    }

    @Test func aStepInTheBrowsersOwnToolbarIsNotSecondGuessed() throws {
        // Named for its state then ("Downloads"), found at its place under today's name.
        let step = ShowStep(say: "Click here", role: "AXButton", label: "Downloads", app: "Google Chrome", rect: Self.fractions(Self.bell))
        let frame = CGRect(x: 0, y: 0, width: 1_280, height: 900)
        let window = FakeNode("AXWindow", [:], frame: frame,
                              [FakeNode("AXToolbar", [:], frame: CGRect(x: 0, y: 0, width: 1_280, height: 80),
                                        [Self.button("New download available", Self.bell)])])
        let found = try #require(ShowFinder.find(step, in: window, visibleArea: frame, windowFrame: frame))
        #expect(found.how == .place && found.frame == Self.bell && !found.unsure)
    }
}
