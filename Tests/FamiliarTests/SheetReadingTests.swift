import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #433. The answers are the ones AppKit gave on macOS 26.6 for a window with a sheet, a second sheet on that one, and
/// each one's field, OK (default) and Other button.
@Suite
struct SheetReadingTests {
    private static let windows: [String: (role: String, subrole: String?)] = [
        "main": ("AXWindow", "AXStandardWindow"), "sheet1": ("AXSheet", nil), "sheet2": ("AXSheet", nil), "dialog": ("AXWindow", "AXDialog"),
    ]

    /// Controls are named "place-control". With `topLevel` false the app doesn't answer AXTopLevelUIElement.
    private static func reading(topLevel: Bool = true) -> SheetReading<String> {
        SheetReading(element: { el, attribute in
            let place = String(el.split(separator: "-")[0])
            switch attribute {
            case "AXTopLevelUIElement": return topLevel ? place : nil
            case "AXWindow": return place.hasPrefix("sheet") ? "main" : place
            case "AXDefaultButton": return el == place ? "\(place)-ok" : nil
            default: return nil
            }
        }, string: { el, attribute in
            switch attribute {
            case "AXRole": return windows[el]?.role
            case "AXSubrole": return windows[el]?.subrole
            default: return nil
            }
        }, same: ==)
    }

    @Test(arguments: ["sheet1", "sheet2"])
    func aControlInASheetIsInIt(_ sheet: String) {
        let r = Self.reading()
        for control in ["field", "ok", "other"] {
            #expect(r.inSheet("\(sheet)-\(control)"))
            #expect(r.inSheetOrDialog("\(sheet)-\(control)"))
        }
        #expect(r.isDefaultButton("\(sheet)-ok"))
        #expect(!r.isDefaultButton("\(sheet)-other"))
    }

    @Test
    func aControlInTheWindowBehindIsNot() {
        let r = Self.reading()
        #expect(!r.inSheet("main-ok") && !r.inSheetOrDialog("main-field"))
        #expect(r.isDefaultButton("main-ok") && !r.isDefaultButton("main-other"))
    }

    @Test
    func aDialogIsNoSheet() {
        let r = Self.reading()
        #expect(!r.inSheet("dialog-ok"))
        #expect(r.inSheetOrDialog("dialog-field"))
        #expect(r.isDefaultButton("dialog-ok"))
    }

    @Test
    func anAppThatOnlyGivesTheWindowIsReadAsBefore() {
        let r = Self.reading(topLevel: false)
        #expect(!r.inSheet("sheet1-ok"))
        #expect(r.isDefaultButton("main-ok"))
        #expect(r.inSheetOrDialog("dialog-field"))
    }

    /// What it is for: "OK" in a sheet asks first, "Other" doesn't, and neither does "OK" in an ordinary window.
    @Test
    func theDefaultButtonOfASheetAsksFirst() {
        func decision(_ el: String, _ title: String) -> IrreversibleGuard.Classification {
            let r = Self.reading()
            return IrreversibleGuard.classifyPress(IrreversibleGuard.ElementInfo(role: "AXButton", title: title, isDefaultButton: r.isDefaultButton(el)),
                                                   inSheet: r.inSheet(el), declared: [], warningNoteLabels: [])
        }
        #expect(decision("sheet2-ok", "OK") == .confirm("OK"))
        #expect(decision("sheet2-other", "Other") == .safe)
        #expect(decision("main-ok", "OK") == .safe)
    }

    @Test(arguments: [(1, "1 step"), (2, "2 steps")])
    func aTaskCardCountsItsSteps(_ steps: Int, _ words: String) {
        let record = BackgroundTaskRecord(id: UUID(), title: "", outcome: .completed, text: "", startedAt: Date(), finishedAt: Date(), elapsed: 1,
                                          frame: nil, appName: "Chrome", windowTitle: "", step: steps, caption: "")
        #expect(record.metaLine == "Chrome · \(words)")
    }
}
