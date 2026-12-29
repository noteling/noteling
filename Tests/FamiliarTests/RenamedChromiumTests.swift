import ApplicationServices
import Foundation
import Testing
@testable import Familiar

/// #392: an app built on Chromium under another framework name (ChatGPT ships "Codex Framework.framework") is
/// recognized by what the framework contains, so a background task warms it up and turns the flags back off.
@MainActor
@Suite(.serialized)
struct RenamedChromiumTests {
    static let manual = "AXManualAccessibility", enhanced = "AXEnhancedUserInterface"
    static let data = "icudtl.dat", snapshot = "v8_context_snapshot.arm64.bin"

    /// A made-up app: each framework's name and the files in its Resources, laid out as macOS frameworks are.
    private func app(_ frameworks: [String: [String]]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("renamed-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try fill(url, frameworks)
        return url
    }

    private func fill(_ app: URL, _ frameworks: [String: [String]]) throws {
        let fm = FileManager.default
        for (name, files) in frameworks {
            let framework = app.appendingPathComponent("Contents/Frameworks/\(name).framework")
            let resources = framework.appendingPathComponent("Versions/159.0.1/Resources")
            try fm.createDirectory(at: resources, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: framework.appendingPathComponent("Versions/Current").path, withDestinationPath: "159.0.1")
            try fm.createSymbolicLink(atPath: framework.appendingPathComponent("Resources").path, withDestinationPath: "Versions/Current/Resources")
            for file in files { try Data().write(to: resources.appendingPathComponent(file)) }
        }
    }

    private func toolkit(_ app: URL?, id: String = "test.renamed") -> TargetWindow.Toolkit {
        TargetWindow.toolkit(bundleID: id, bundleURL: app)
    }

    // MARK: recognizing it

    @Test func aRenamedFrameworkWithBothMarkersIsChromium() throws {
        for file in [Self.snapshot, "v8_context_snapshot.x86_64.bin", "v8_context_snapshot.bin"] {
            let url = try app(["Sparkle": ["Info.plist"], "Made Up Framework": ["Info.plist", Self.data, file]])
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(toolkit(url) == .chromium, "\(file)")
        }
    }

    @Test func aNativeAppStaysAppKit() throws {
        let cases: [(String, [String: [String]])] = [
            ("no frameworks", [:]),
            ("ordinary frameworks", ["Sparkle": ["Info.plist"], "Mantle": []]),
            ("only the data file", ["Made Up Framework": [Self.data]]),
            ("only the snapshot", ["Made Up Framework": [Self.snapshot]]),
            ("one marker in each of two", ["One": [Self.data], "Two": [Self.snapshot]]),
            ("a lookalike name", ["Chromium Framework": ["Info.plist"], "Chromium Embedded Framework": []]),
            ("lookalike files", ["Made Up Framework": [Self.data, "v8_context_snapshot.txt", "my_v8_context_snapshot.bin"]]),
        ]
        for (what, frameworks) in cases {
            let url = try app(frameworks)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(toolkit(url) == .appKit, "\(what)")
        }
        #expect(toolkit(URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).app")) == .appKit)
    }

    @Test func electronAndSafariStayAsTheyAre() throws {
        let electron = try app(["Electron Framework": [Self.data, Self.snapshot]])
        let renamed = try app(["Made Up Framework": [Self.data, Self.snapshot]])
        defer { for u in [electron, renamed] { try? FileManager.default.removeItem(at: u) } }
        #expect(toolkit(electron) == .electron)
        #expect(toolkit(renamed, id: "com.apple.Safari") == .webKit)
        #expect(toolkit(nil, id: "") == .unknown)
    }

    /// The answer is kept: taking the framework away afterwards changes nothing, because the bundle isn't read again.
    @Test func anAppsBundleIsCheckedOnce() throws {
        let renamed = try app(["Made Up Framework": [Self.data, Self.snapshot]]), native = try app(["Sparkle": []])
        defer { for u in [renamed, native] { try? FileManager.default.removeItem(at: u) } }
        #expect(toolkit(renamed) == .chromium)
        #expect(toolkit(native) == .appKit)
        try FileManager.default.removeItem(at: renamed.appendingPathComponent("Contents/Frameworks/Made Up Framework.framework"))
        try fill(native, ["Made Up Framework": [Self.data, Self.snapshot]])
        #expect(toolkit(renamed) == .chromium)
        #expect(toolkit(native) == .appKit)
    }

    /// A bundle that couldn't be read (an update in progress) is .appKit for now, and is looked at again next time.
    @Test func anUnreadableBundleIsLookedAtAgain() throws {
        let url = try app([:])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(toolkit(url) == .appKit)
        try fill(url, ["Made Up Framework": [Self.data, Self.snapshot]])
        #expect(toolkit(url) == .chromium)
    }

    // MARK: the flags

    private func target(_ pid: pid_t, _ url: URL) -> TargetWindow {
        let ax = AXUIElementCreateApplication(pid)
        return TargetWindow(pid: pid, bundleID: "test.renamed", appName: "Fixture", cgWindowID: UInt32(-pid), axApp: ax, axWindow: ax,
                            toolkit: toolkit(url), backingScale: 1, scWindow: nil,
                            frameCG: CGRect(x: 20, y: 20, width: 800, height: 600), title: "Form")
    }

    /// A task that moves from a native app to the renamed one warms it up, and turns both flags off when it ends.
    @Test func aTaskWarmsTheRenamedAppAndTurnsTheFlagsBackOff() async throws {
        let native = try app(["Sparkle": []]), renamed = try app(["Made Up Framework": [Self.data, Self.snapshot]])
        defer { for u in [native, renamed] { try? FileManager.default.removeItem(at: u) } }
        let ladder = ActionLadder(target: target(-23481, native), maxLongEdge: 800)
        ladder.refreshWindow = { _ in true }
        let control = ComputerController(backgroundSession: ladder, mouseGranted: false)
        control.warmUpBlocks = TargetWindow.WarmUpBlocks()
        var probes: [pid_t] = [], restores: [String] = []
        control.probeWarmUp = { t in
            probes.append(t.pid)
            return (TargetWindow.AXWarmUp(attempted: [Self.manual, Self.enhanced]), false)
        }
        control.restoreSet = { t, flag, on in restores.append("\(t.pid) \(flag)=\(on)"); return .success }

        _ = control.switchWarmUp(ladder, to: target(-23482, renamed))
        for _ in 0..<300 where control.storedWarmUpPID == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        #expect(probes == [-23482])
        #expect(control.storedWarmUpPID == -23482)
        control.end()
        #expect(restores == ["-23482 \(Self.enhanced)=false", "-23482 \(Self.manual)=false"])
        #expect(control.unresolvedRestores.isEmpty)
    }
}
