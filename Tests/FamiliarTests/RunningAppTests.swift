import AppKit
import Foundation
import Testing
@testable import Familiar

/// Issue #176: a page is read from the copy of the browser a person works in, never a headless or background copy that
/// carries the same bundle id.
@Suite
struct RunningAppTests {
    typealias C = RunningApp.Candidate

    static let person = C(pid: 501, policy: .regular)
    static let headless = C(pid: 777, policy: .prohibited)
    static let helper = C(pid: 640, policy: .accessory)

    /// A window list that fails the test when asked: the choice must not need it.
    static func notAsked() -> [pid_t] {
        Issue.record("the window list was read with no choice to make")
        return []
    }

    @Test func aHeadlessCopyListedFirstIsSkipped() {
        #expect(RunningApp.choose([Self.headless, Self.person], frontWindowOwners: Self.notAsked) == 501)
    }

    @Test func onlyAHeadlessCopyIsNone() {
        #expect(RunningApp.choose([Self.headless], frontWindowOwners: Self.notAsked) == nil)
        #expect(RunningApp.choose([Self.headless, C(pid: 778, policy: .prohibited)], frontWindowOwners: Self.notAsked) == nil)
    }

    @Test func noCopyIsNone() {
        #expect(RunningApp.choose([], frontWindowOwners: Self.notAsked) == nil)
    }

    @Test func oneCopyIsItWithoutReadingWindows() {
        #expect(RunningApp.choose([Self.person], frontWindowOwners: Self.notAsked) == 501)
    }

    @Test func aHeadlessCopyOwningAWindowIsStillSkipped() {
        #expect(RunningApp.choose([Self.headless, Self.person], frontWindowOwners: { [777, 501] }) == 501)
        // With a choice left to make, its window in front is passed over too.
        let other = C(pid: 900, policy: .regular)
        #expect(RunningApp.choose([Self.person, Self.headless, other], frontWindowOwners: { [777, 900, 501] }) == 900)
    }

    /// An accessory app (no Dock icon, may have windows) is kept: menu-bar apps are like that.
    @Test func anAccessoryCopyIsKept() {
        #expect(RunningApp.choose([Self.headless, Self.helper], frontWindowOwners: Self.notAsked) == 640)
    }

    @Test func ofSeveralTheOwnerOfTheFrontWindowIsTaken() {
        let other = C(pid: 900, policy: .regular)
        // Another app's windows in front of both are passed over.
        #expect(RunningApp.choose([Self.person, other], frontWindowOwners: { [12, 900, 501] }) == 900)
        #expect(RunningApp.choose([Self.helper, Self.headless, Self.person], frontWindowOwners: { [12, 501, 640] }) == 501)
    }

    @Test func ofSeveralWithNoWindowTheFirstListedIsTaken() {
        let other = C(pid: 900, policy: .regular)
        #expect(RunningApp.choose([Self.person, other], frontWindowOwners: { [12, 13] }) == 501)
        #expect(RunningApp.choose([Self.headless, other, Self.person], frontWindowOwners: { [] }) == 900)
    }

    @Test func anAppNotRunningIsNone() {
        #expect(RunningApp.named("com.example.noteling.not-running.\(UUID().uuidString)") == nil)
    }

    /// Every lookup by bundle id goes through `RunningApp.named`: hints, the control at a spot, chat's page reading,
    /// `read-page --app` and Show Me while the pad is in front.
    @Test func everyLookupByBundleIdGoesThroughTheOneChoice() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Familiar")
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            Issue.record("no sources at \(root.path)")
            return
        }
        var direct: [String] = []
        for case let url as URL in walk where url.pathExtension == "swift" && url.lastPathComponent != "RunningApp.swift" {
            if try String(contentsOf: url, encoding: .utf8).contains("runningApplications(withBundleIdentifier") {
                direct.append(url.lastPathComponent)
            }
        }
        #expect(direct.sorted() == [])
        for file in ["Ask/Pen/Hints.swift", "Shared/Screen/ControlSnap.swift", "Shared/Screen/PageReader.swift",
                     "App/Commands/ReadPageCommand.swift", "Act/ShowMe/ShowFinder.swift"] {
            let usesIt = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8).contains("RunningApp.named(")
            #expect(usesIt, "\(file)")
        }
    }

    // MARK: - #281: headless --app picks no copy by itself when there is more than one

    @Test func twoCopiesAndNoPidAreAmbiguousWithTheirPidsInOrder() {
        #expect(RunningApp.pick([C(pid: 900, policy: .regular), Self.person], pid: nil) == .ambiguous([501, 900]))
        #expect(RunningApp.pick([Self.helper, Self.person, Self.headless], pid: nil) == .ambiguous([501, 640]))
    }

    @Test func oneCopyIsPickedAsBefore() {
        #expect(RunningApp.pick([Self.person], pid: nil) == .one(501))
        #expect(RunningApp.pick([Self.headless, Self.person], pid: nil) == .one(501))
    }

    @Test func noCopyAPersonCouldUseIsNone() {
        #expect(RunningApp.pick([], pid: nil) == .none)
        #expect(RunningApp.pick([Self.headless], pid: nil) == .none)
    }

    @Test func aPidPicksThatCopyAmongSeveral() {
        #expect(RunningApp.pick([Self.person, C(pid: 900, policy: .regular)], pid: 900) == .one(900))
        #expect(RunningApp.pick([Self.person, Self.helper], pid: 640) == .one(640))
        #expect(RunningApp.pick([Self.person], pid: 501) == .one(501))
    }

    @Test func aPidOfAnotherAppOrABackgroundOnlyCopyIsAMismatch() {
        #expect(RunningApp.pick([Self.person], pid: 4242) == .pidMismatch)
        #expect(RunningApp.pick([], pid: 501) == .pidMismatch)
        #expect(RunningApp.pick([Self.person, Self.headless], pid: 777) == .pidMismatch)
    }

    /// In-app hints and chat keep choosing the front copy (#176): #281 changes headless commands only.
    @Test func chooseStillTakesTheFrontCopy() {
        #expect(RunningApp.choose([Self.person, C(pid: 900, policy: .regular)], frontWindowOwners: { [900] }) == 900)
    }
}
