import Darwin
import Foundation
import Testing
@testable import Familiar

/// #371 (Quill 12-18 ruling 1 on #367): a child of the Zoom copy whose name `proc_name` can't read used to be skipped,
/// so a live helper could count as gone and pass `left` condition (c). Now a child still there but unnamed makes the
/// count nil (unreadable, which is never clear); only a child that exited since the listing (ESRCH) is skipped.
@Suite
struct HelpersUnreadableTests {
    typealias Z = LiveZoom

    // MARK: - Fail-first: on main an unnamed live child was skipped (count 0 or 1, never nil)

    @Test func anUnnamedLiveChildMakesTheCountUnreadable() {
        #expect(Z.countHelpers([10], read: { _ in .unreadable }) == nil)
        #expect(Z.countHelpers([10, 11], read: { $0 == 10 ? .named("aomhost") : .unreadable }) == nil)
        #expect(Z.countHelpers([10, 11], read: { $0 == 10 ? .named("zoom.us") : .unreadable }) == nil)
    }

    // MARK: - Kept

    @Test func namedChildrenAreCountedAndGoneOnesSkipped() {
        let names: [pid_t: LiveZoom.ChildRead] = [10: .named("aomhost"), 11: .named("CptHost"), 12: .named("zoom.us"), 13: .gone]
        #expect(Z.countHelpers([10, 11, 12, 13], read: { names[$0]! }) == 2)
        #expect(Z.countHelpers([13], read: { _ in .gone }) == 0)
        #expect(Z.countHelpers([0, -1], read: { _ in .unreadable }) == 0, "no pid is no child")
        #expect(Z.countHelpers([], read: { _ in .unreadable }) == 0)
    }

    @Test func onlyNoSuchProcessIsGone() {
        #expect(Z.classify(name: nil, kill: -1, errno: ESRCH) == .gone)
        #expect(Z.classify(name: nil, kill: -1, errno: EPERM) == .unreadable)
        #expect(Z.classify(name: nil, kill: 0, errno: 0) == .unreadable)
        #expect(Z.classify(name: nil, kill: -1, errno: EINVAL) == .unreadable)
        #expect(Z.classify(name: "aomhost", kill: -1, errno: ESRCH) == .named("aomhost"))
    }
}
