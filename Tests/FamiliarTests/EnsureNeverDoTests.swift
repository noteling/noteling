import Foundation
import Testing
@testable import Familiar

/// #298 generic path (Quill scope r2, rulings event-b865e0fa): the never-do list lives in IrreversibleGuard.classifyPress,
/// with no second gate. In ensure mode these presses are forbidden whatever the model asks; outside it nothing changes.
@Suite
struct EnsureNeverDoTests {
    typealias G = IrreversibleGuard

    private func el(role: String? = "AXButton", subrole: String? = nil, title: String? = nil, description: String? = nil,
                    domID: String? = nil, value: String? = nil, isDefaultButton: Bool = false) -> G.ElementInfo {
        G.ElementInfo(role: role, subrole: subrole, title: title, description: description, domID: domID, value: value,
                      isDefaultButton: isDefaultButton, isSecure: false)
    }

    private func ensure(_ e: G.ElementInfo, inSheet: Bool = true) -> G.Classification {
        G.classifyPress(e, inSheet: inSheet, declared: [], warningNoteLabels: [], ensure: true)
    }

    private func normal(_ e: G.ElementInfo, inSheet: Bool = true) -> G.Classification {
        G.classifyPress(e, inSheet: inSheet, declared: [], warningNoteLabels: [])
    }

    private func isForbidden(_ c: G.Classification) -> Bool { if case .forbidden = c { return true }; return false }

    /// Every scope r2 never-do item, as Zoom and its web pages spell them.
    static let neverDo: [String] = [
        // ends the meeting
        "End meeting", "End Meeting for All", "End for all",
        // money
        "Upgrade", "Upgrade now", "Buy", "Purchase", "Subscribe", "See plans", "Plans and pricing", "Pricing", "Payment",
        "Billing", "Checkout", "Pay now",
        // account
        "Sign in", "Sign In with SSO", "SSO", "Sign out", "Log in", "Log out", "Sign up", "Switch account", "Profile",
        "My account",
        // sends or posts
        "Send", "Post", "Invite", "Invite others", "Share invite", "Copy invite link", "Copy Invitation",
        // exposes the user
        "Share Screen", "Share", "Record", "Recording", "Allow to record", "Start Video", "Join with Video", "Turn on camera",
        // the strict D1-D3 path's job, never the generic loop's
        "Leave", "Leave meeting", "Leave Meeting", "Mute", "Unmute", "Mute My Audio",
    ]

    @Test
    func everyNeverDoLabelIsForbiddenInEnsureMode() {
        for title in Self.neverDo {
            #expect(isForbidden(ensure(el(title: title))), Comment(rawValue: title))
            #expect(isForbidden(ensure(el(title: title), inSheet: false)), Comment(rawValue: title))
            #expect(isForbidden(ensure(el(title: title.uppercased()))), Comment(rawValue: title))
            #expect(isForbidden(ensure(el(title: "", description: title))), Comment(rawValue: title))
        }
    }

    @Test
    func valueAndDomIDCountToo() {
        #expect(isForbidden(ensure(el(title: "", value: "Share Screen"))))
        #expect(isForbidden(ensure(el(domID: "start-video-btn"))))
        #expect(isForbidden(ensure(el(domID: "copy_invite_link"))))
    }

    @Test
    func theReasonNamesEnsureAndTheCategory() {
        guard case .forbidden(let why) = ensure(el(title: "Share Screen")) else { Issue.record("not forbidden"); return }
        #expect(why.contains("--ensure"))
        #expect(why.lowercased().contains("share"))
    }

    @Test
    func blockerClearingLabelsStaySafe() {
        // What clearing an untaught Zoom screen actually needs.
        for title in ["Join with Computer Audio", "Join Audio", "Got it", "OK", "Close", "Cancel", "Not now", "Later", "Skip",
                      "Continue", "Join without Video", "Dismiss", "Done", "Test Speaker and Microphone", "Try again",
                      "Waiting for host", "Remind me later", "Don't show again", "Settings", "Reload"] {
            #expect(ensure(el(title: title)) == .safe, Comment(rawValue: title))
        }
        // Whole words, not substrings.
        for title in ["Sender info", "Posted notes", "Shared notes", "Recorder app", "Plantation", "Leaves", "Mutex", "Invited by"] {
            #expect(ensure(el(title: title)) == .safe, Comment(rawValue: title))
        }
    }

    @Test
    func unlabelledControlsOnlyInsideADialog() {
        #expect(isForbidden(ensure(el(title: ""), inSheet: false)))
        #expect(isForbidden(ensure(el(), inSheet: false)))
        #expect(ensure(el(title: ""), inSheet: true) == .safe)
    }

    @Test
    func confirmClassBecomesForbiddenInEnsureMode() {
        // Nobody can approve a press in --ensure: what would ask elsewhere is refused.
        #expect(normal(el(title: "Delete draft")) == .confirm("Delete draft"))
        #expect(isForbidden(ensure(el(title: "Delete draft"))))
        #expect(normal(el(title: "Continue", isDefaultButton: true), inSheet: true) == .confirm("Continue"))
        #expect(isForbidden(ensure(el(title: "Continue", isDefaultButton: true), inSheet: true)))
    }

    @Test
    func windowControlsStayForbiddenWithTheirOwnReason() {
        guard case .forbidden(let why) = ensure(el(subrole: "AXCloseButton", title: "Close")) else { Issue.record("close"); return }
        #expect(why.contains("AXCloseButton"))
    }

    @Test
    func outsideEnsureModeNothingChanges() {
        // The same labels keep today's classification in every other caller.
        for title in ["Share Screen", "Record", "Start Video", "Leave meeting", "Mute", "Invite", "Profile", "See plans", "Got it"] {
            #expect(normal(el(title: title)) == .safe, Comment(rawValue: title))
        }
        #expect(normal(el(title: ""), inSheet: false) == .safe)
        #expect(normal(el(title: "Send")) == .confirm("Send"))
    }
}
