#if DEBUG
import AppKit
import Testing
@testable import Familiar

/// #416: a test that tries to send real input ends the run instead. Each send below runs in a process of its own
/// (an exit test) and is aimed at that process, or is an event of no kind, so nothing would reach an app even without
/// the check.
struct RealInputCheckTests {
    private func names(_ send: String, _ result: ExitTest.Result?) -> Bool {
        let said = String(decoding: result?.standardErrorContent ?? [], as: UTF8.self)
        return said.contains("\(RealInputCheck.message) (\(send))")
    }

    @Test func aKeyToAnAppEndsTheRun() async {
        let r = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            PidEvents.press(pid: getpid(), code: 119, flags: [])
        }
        #expect(names("PidEvents.post", r))
    }

    @Test func aHeadlessReturnEndsTheRun() async {
        let r = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            _ = LiveType.postReturn(to: getpid())
        }
        #expect(names("LiveType.postReturn", r))
    }

    @Test func anActivationRecordEndsTheRun() async {
        let r = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            _ = await SkyLightClick.shared.postRecord(pid: getpid(), windowID: 0, activate: false)
        }
        #expect(names("SkyLightClick.postRecord", r))
    }

    @Test func aSystemWideEventEndsTheRun() async {
        let r = await #expect(processExitsWith: .failure, observing: [\.standardErrorContent]) {
            await MainActor.run {
                guard let nothing = CGEvent(source: nil) else { return }
                ComputerController().dispatchEvent(nothing)
            }
        }
        #expect(names("ComputerController.dispatchEvent", r))
    }

    @Test func anAppStartedByHandIsNotATestRun() {
        #expect(!RealInputCheck.holdsTests(["/Applications/Noteling.app/Contents/MacOS/Familiar", "/usr/lib/libSystem.B.dylib"]))
        #expect(RealInputCheck.holdsTests(["/x/.build/debug/FamiliarPackageTests.xctest/Contents/MacOS/FamiliarPackageTests"]))
        for parent in ["", "/sbin/launchd", "/bin/zsh", "/x/xctest-notes/zsh"] { #expect(!RealInputCheck.isRunner(parent)) }
        for parent in ["/x/libexec/swift/pm/swiftpm-testing-helper", "/x/usr/bin/xctest"] { #expect(RealInputCheck.isRunner(parent)) }
    }

    /// A new place that sends real input must come here too, with the check in front of it.
    @Test func everySendInTheSourceHasTheCheckInFront() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path + "/Sources/"
        let sends = [".postToPid(", ".post(tap:", "s.postRecord(", "CGEventPost", "CGWarpMouseCursorPosition("]
        var found: [String: Int] = [:]
        for file in try #require(FileManager.default.enumerator(atPath: root)).compactMap({ $0 as? String }) where file.hasSuffix(".swift") {
            let lines = try String(contentsOfFile: root + file, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") && sends.contains(where: line.contains) {
                found[(file as NSString).lastPathComponent, default: 0] += 1
                #expect(lines[max(0, i - 12)..<i].contains { $0.contains("RealInputCheck.beforeSending(") }, "\(file):\(i + 1) sends real input without the check")
            }
        }
        #expect(found == ["PidEvents.swift": 1, "HeadlessType.swift": 2, "SkyLightClick.swift": 1, "ComputerControl.swift": 1])
    }
}
#endif
