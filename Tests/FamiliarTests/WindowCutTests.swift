import CoreGraphics
import Testing
@testable import Familiar

/// #463: the picture of a window and the coordinates in it must cover the same area. The numbers are the live measurement's.
struct WindowCutTests {
    let main = CGRect(x: 0, y: 0, width: 1440, height: 932)
    let right = CGRect(x: 1440, y: -200, width: 1920, height: 1080)
    let left = CGRect(x: -1280, y: 100, width: 1280, height: 800)

    @Test func aSheetIsCutAtItsOwnFrame() {
        let sheet = CGRect(x: 170, y: 386, width: 420, height: 230)
        let cut = WindowCut(frame: sheet, displays: [main])
        #expect(cut?.display == 0)
        #expect(cut?.sourceRect == sheet)
    }

    @Test func onAnotherDisplayItCountsFromThatDisplaysCorner() {
        #expect(WindowCut(frame: CGRect(x: 1500, y: -100, width: 400, height: 300), displays: [main, right])?.sourceRect == CGRect(x: 60, y: 100, width: 400, height: 300))
        let cut = WindowCut(frame: CGRect(x: -1200, y: 150, width: 400, height: 300), displays: [main, right, left])
        #expect(cut?.display == 2)
        #expect(cut?.sourceRect == CGRect(x: 80, y: 50, width: 400, height: 300))
    }

    @Test func acrossTwoDisplaysTheLargerPartDecides() {
        let mostlyRight = CGRect(x: 1340, y: 100, width: 400, height: 300), mostlyMain = CGRect(x: 1140, y: 100, width: 400, height: 300)
        for (displays, r, m) in [([main, right], 1, 0), ([right, main], 0, 1)] {
            #expect(WindowCut(frame: mostlyRight, displays: displays)?.display == r)
            #expect(WindowCut(frame: mostlyMain, displays: displays)?.display == m)
        }
    }

    @Test func pastTheEdgeTheWholeWindowIsStillAskedFor() {
        let low = CGRect(x: 1310, y: 697, width: 400, height: 332)
        #expect(WindowCut(frame: low, displays: [main])?.sourceRect == low)
    }

    @Test func whereNoDisplayShowsItThereIsNothingToCut() {
        #expect(WindowCut(frame: CGRect(x: 5000, y: 0, width: 400, height: 300), displays: [main, right]) == nil)
        #expect(WindowCut(frame: CGRect(x: 1440, y: 0, width: 400, height: 300), displays: [main]) == nil)
        #expect(WindowCut(frame: main, displays: []) == nil)
    }
}
