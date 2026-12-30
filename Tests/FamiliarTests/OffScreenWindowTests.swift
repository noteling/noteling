import ApplicationServices
import Testing
@testable import Familiar

/// A window picked for a task that Accessibility doesn't list (#462): off screen it is a tab behind another one or a window
/// on another desktop. Noteling can't tell which, so one message covers both.
struct OffScreenWindowTests {
    static func why(_ title: String = "Doc A", onScreen: Bool = false, unclear: Bool = false, read: Bool = true) -> String? {
        TargetWindow.notFound(title: title, onScreen: onScreen, app: "Finder", unclear: unclear, windowsRead: read).errorDescription
    }
    static let noWindow = "Finder has no window I can work in."

    @Test func offScreenItSaysWhatItMayBeAndWhatToDo() {
        #expect(Self.why() == "“Doc A” in Finder isn't on the screen. It may be a tab behind another one, or on another desktop. I haven't clicked or typed anything. Bring it to the front, then try again.")
    }

    @Test func aLongTitleIsCut() {
        #expect(Self.why(String(repeating: "x", count: 90))?.hasPrefix("“" + String(repeating: "x", count: 60) + "” in Finder") == true)
    }

    @Test func onScreenWithoutATitleOrUnreadKeepsTheOldMessage() {
        #expect(Self.why(onScreen: true) == Self.noWindow)
        #expect(Self.why("") == Self.noWindow)
        #expect(Self.why(read: false) == Self.noWindow)
    }

    @Test(arguments: [false, true]) func twoThatLookTheSameKeepTheirMessage(read: Bool) {
        #expect(Self.why(unclear: true, read: read) == TargetWindow.sameSizeMessage("Finder"))
    }

    /// An app whose windows are all on another desktop lists none; that is an answer. A failed read is not.
    @Test func anEmptyListIsReadAndAFailedOneIsNot() {
        let window = AXUIElementCreateApplication(getpid())
        #expect(TargetWindow.windowList(.success, [window] as CFArray)?.count == 1)
        #expect(TargetWindow.windowList(.success, [] as CFArray)?.isEmpty == true)
        #expect(TargetWindow.windowList(.cannotComplete, nil) == nil)
        #expect(TargetWindow.windowList(.cannotComplete, [window] as CFArray) == nil)
        #expect(TargetWindow.windowList(.success, nil) == nil)
        #expect(TargetWindow.windowList(.success, "no list" as CFString) == nil)
    }
}
