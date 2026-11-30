import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #85's wizard: a way downloads a file, shows it in Finder and opens it. The Finder step's name is the file the way
/// downloaded when it was recorded; today the browser downloads another, and the old one is often still in Downloads.
@Suite
struct DownloadedFileStepTests {
    static let window = CGRect(x: 0, y: 0, width: 1_200, height: 900)
    static let fileThen = "Price-Changes-8f3a-1793038791953.xlsx"
    static let fileNow = "Price-Changes-9b1c-1793125191953.xlsx"

    static let download = ShowStep(say: "Click Download", role: "AXButton", label: "Download", app: "Google Chrome",
                                   url: "https://wizard.example.com/new")
    static let showInFinder = ShowStep(say: "Show it in Finder", role: "AXButton", label: "Show \(fileThen) in Finder",
                                       app: "Google Chrome")
    static func open(_ label: String = fileThen, title: String? = "Downloads", app: String? = "Finder") -> ShowStep {
        ShowStep(say: "Open the file", role: "AXRow", label: label, app: app, title: title,
                 rect: [200.0 / 1_200, 100.0 / 900, 800.0 / 1_200, 24.0 / 900])
    }

    /// Finder's Downloads in list view, a row per file from the top.
    static func downloads(_ files: [String]) -> FakeNode {
        let rows = files.enumerated().map { i, name -> FakeNode in
            let y = CGFloat(100 + 24 * i)
            return FakeNode("AXRow", [:], frame: CGRect(x: 200, y: y, width: 800, height: 24),
                            [FakeNode("AXCell", [:], frame: CGRect(x: 200, y: y, width: 400, height: 24),
                                      [FakeNode("AXStaticText", ["AXValue": name], frame: CGRect(x: 230, y: y + 3, width: 300, height: 18))])])
        }
        return FakeNode("AXWindow", ["AXTitle": "Downloads"], frame: window, [FakeNode("AXOutline", [:], frame: window, rows)])
    }

    /// Where the tour rings the Finder step, after the browser's button was found today with `shown` as its name.
    static func ringed(in files: [String], shown: String?, step: ShowStep = open()) -> CGFloat? {
        let earlier = [download, showInFinder]
        let seen = shown.map { [1: $0] } ?? [:]
        guard let mine = ShowFinder.forThisRun(step, earlier: earlier, seen: seen) else { return nil }
        return ShowFinder.findInWindow(mine, window: downloads(files), page: nil, inBrowser: false)?.frame?.minY
    }

    @Test func theFileDownloadedTodayIsRingedNotLastWeeksOfTheRecordedName() {
        // Last week's file, the one the way was recorded on, sits below today's.
        #expect(Self.ringed(in: [Self.fileNow, Self.fileThen], shown: "Show \(Self.fileNow) in Finder") == 100)
        #expect(Self.ringed(in: [Self.fileThen, Self.fileNow], shown: "Show \(Self.fileNow) in Finder") == 124)
        // The same kind of file, whatever the case of its extension.
        let upper = String(Self.fileNow.dropLast(4)) + "XLSX"
        #expect(Self.ringed(in: [upper, Self.fileThen], shown: "Show \(upper) in Finder") == 100)
        // Today's file alone in Downloads is found too, where by its recorded name it never was.
        #expect(Self.ringed(in: [Self.fileNow], shown: "Show \(Self.fileNow) in Finder") == 100)
    }

    @Test func withNothingTyingItToTodaysFileTheStepIsMissingNotTheOldFile() {
        // The browser's button wasn't found today (passed with Next, or never there): last week's file is not it.
        #expect(Self.ringed(in: [Self.fileNow, Self.fileThen], shown: nil) == nil)
        #expect(Self.ringed(in: [Self.fileThen], shown: nil) == nil)
        // The button found today names no file of that kind, or says something else around it.
        #expect(Self.ringed(in: [Self.fileThen], shown: "Show Price-Changes-9b1c-1793125191953.csv in Finder") == nil)
        #expect(Self.ringed(in: [Self.fileThen], shown: "Open \(Self.fileNow)") == nil)
        #expect(Self.ringed(in: [Self.fileThen], shown: "Show  in Finder") == nil)
    }

    @Test func theButtonTodaySaysWhatItSaidAroundTheFileAndOnlyTheFileChanged() {
        let earlier = [Self.download, Self.showInFinder]
        func today(_ shown: [Int: String], _ step: ShowStep = Self.open()) -> String?? {
            ShowFinder.forThisRun(step, earlier: earlier, seen: shown).map(\.label)
        }
        #expect(today([1: "Show \(Self.fileNow) in Finder"]) == .some(Self.fileNow))
        // Other words before or after the file, or a file of another kind: not the step's file.
        #expect(today([1: "Remove \(Self.fileNow) in Finder"]) == .none)
        #expect(today([1: "Show \(Self.fileNow) elsewhere"]) == .none)
        #expect(today([1: "Show Price-Changes-9b1c-1793125191953.csv in Finder"]) == .none)
        // Only the step that names the file counts: another step's name is not the file's.
        #expect(today([0: "Show \(Self.fileNow) in Finder"]) == .none)
        // A label recorded with space around it is the file all the same.
        #expect(today([1: "Show \(Self.fileNow) in Finder"], Self.open(" \(Self.fileThen) ")) == .some(Self.fileNow))
    }

    @Test func inDownloadsAFileNameWithAnIdIsADownloadEvenWithNoStepNamingIt() {
        // Finder opened from the Dock: no earlier step names the file, but its name carries a timestamp.
        let step = Self.open()
        #expect(ShowFinder.forThisRun(step, earlier: [Self.download], seen: [0: "Download"]) == nil)
        // A slug with digits is one too.
        #expect(ShowFinder.forThisRun(Self.open("invoice-7f3a2b.pdf"), earlier: [], seen: [:]) == nil)
        // A long number alone is one too.
        #expect(ShowFinder.forThisRun(Self.open("statement 20261130.pdf"), earlier: [], seen: [:]) == nil)
    }

    @Test func aFileThatIsntADownloadIsLookedForByItsNameAsBefore() {
        // A file kept in Downloads under a name of its own.
        let kept = Self.open("Budget.xlsx")
        #expect(ShowFinder.forThisRun(kept, earlier: [Self.download], seen: [:]) == kept)
        // A changing name in another folder, which no step downloaded.
        let elsewhere = Self.open(Self.fileThen, title: "Reports")
        #expect(ShowFinder.forThisRun(elsewhere, earlier: [Self.download], seen: [:]) == elsewhere)
        // Not in Finder, or not a file.
        let chrome = Self.open(Self.fileThen, app: "Google Chrome")
        #expect(ShowFinder.forThisRun(chrome, earlier: [Self.showInFinder], seen: [:]) == chrome)
        let folder = Self.open("Applications")
        #expect(ShowFinder.forThisRun(folder, earlier: [Self.showInFinder], seen: [:]) == folder)
        #expect(ShowFinder.forThisRun(Self.download, earlier: [], seen: [:]) == Self.download)
    }

    @Test func finderHidingTheExtensionIsTodaysFileWithoutItsExtension() {
        let bare = String(Self.fileThen.dropLast(5)), bareNow = String(Self.fileNow.dropLast(5))
        let mine = ShowFinder.forThisRun(Self.open(bare), earlier: [Self.download, Self.showInFinder],
                                         seen: [1: "Show \(Self.fileNow) in Finder"])
        #expect(mine?.label == bareNow)
        let window = Self.downloads([bareNow, bare])
        #expect(ShowFinder.findInWindow(mine!, window: window, page: nil, inBrowser: false)?.frame?.minY == 100)
    }

    @Test func theNearestStepNamingTheFileThatWasFoundIsTheOne() {
        // The download bubble's row, then its "Show in Finder": the later one was passed by hand.
        let row = ShowStep(say: "Open the download", role: "AXButton", label: Self.fileThen, app: "Google Chrome")
        let earlier = [Self.download, row, Self.showInFinder]
        let mine = ShowFinder.forThisRun(Self.open(), earlier: earlier, seen: [1: Self.fileNow])
        #expect(mine?.label == Self.fileNow)
        let other = "Price-Changes-0000-1793200000000.xlsx"
        let nearest = ShowFinder.forThisRun(Self.open(), earlier: earlier, seen: [1: other, 2: "Show \(Self.fileNow) in Finder"])
        #expect(nearest?.label == Self.fileNow)
    }

    @Test(arguments: [
        ("Price-Changes-8f3a-1793038791953.xlsx", "Price-Changes-8f3a-1793038791953", "xlsx"),
        ("report (1).pdf", "report (1)", "pdf"),
        ("Price-Changes-8f3a-1793038791953", "Price-Changes-8f3a-1793038791953", nil),
    ] as [(String, String, String?)])
    func aFilesNameInItsParts(_ name: String, _ base: String, _ ext: String?) {
        let parts = ShowFinder.fileName(name)
        #expect(parts?.base == base && parts?.ext == ext)
    }

    @Test(arguments: ["Applications", "Q3 2026", ".xlsx", "Version 1.2", "Version 1.25", "Download", "Scan 20261130"])
    func notAFilesName(_ name: String) {
        #expect(ShowFinder.fileName(name) == nil)
    }
}
