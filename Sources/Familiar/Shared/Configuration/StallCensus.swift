import AppKit
import CoreGraphics
import Foundation

/// What a main-thread stall report may say about Noteling's own windows (#363). Geometry and state only:
/// no window titles, no window contents, no screen pixels. Built only when a stall is reported.
enum StallCensus {
    /// One of this process's windows as the window server saw it while the main thread was blocked.
    /// Read from CGWindowList off the main thread; kCGWindowName is never read.
    struct ServerWindow: Codable, Equatable {
        let number: Int
        let layer: Int
        let x: Int, y: Int, width: Int, height: Int
        let onscreen: Bool
        let alpha: Double
    }

    /// One of this process's NSWindows, read on the main thread once it is free again (the recovery event).
    /// The window number joins it to the stall-time ServerWindow entries.
    struct AppWindow: Codable, Equatable {
        let number: Int
        let windowClass: String
        let level: Int
        let visible: Bool
        let occlusionVisible: Bool
        let alpha: Double
    }

    /// What the stall sample's main thread was doing, by frame name only.
    struct SampleScan: Codable, Equatable {
        let mainThreadFound: Bool
        let rbLayerDisplayLines: Int
        let waitForCommitLines: Int
    }

    /// Keeps only `pid`'s windows and only the allowed keys. Anything else in the dictionaries (names,
    /// owner names, memory use, sharing state) is dropped here.
    static func serverWindows(_ list: [[String: Any]], pid: Int32) -> [ServerWindow] {
        list.compactMap { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  let number = (info[kCGWindowNumber as String] as? NSNumber)?.intValue else { return nil }
            let bounds = info[kCGWindowBounds as String] as? [String: Any] ?? [:]
            func int(_ k: String) -> Int { Int(((bounds[k] as? NSNumber)?.doubleValue ?? 0).rounded()) }
            return ServerWindow(number: number,
                                layer: (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                                x: int("X"), y: int("Y"), width: int("Width"), height: int("Height"),
                                onscreen: (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false,
                                alpha: (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// The live window-server list for this process. Safe off the main thread; cost is paid only on a stall.
    static func liveServerWindows() -> [ServerWindow] {
        let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return serverWindows(raw, pid: ProcessInfo.processInfo.processIdentifier)
    }

    /// Main thread only. Reads class, level and visibility; never `title`, `contentView` or any image.
    @MainActor
    static func liveAppWindows() -> [AppWindow] {
        NSApp?.windows.map {
            AppWindow(number: $0.windowNumber, windowClass: String(describing: type(of: $0)),
                      level: $0.level.rawValue, visible: $0.isVisible,
                      occlusionVisible: $0.occlusionState.contains(.visible), alpha: Double($0.alphaValue))
        } ?? []
    }

    /// Seconds since the last keyboard/mouse event anywhere on the Mac (HID idle). Nil if unavailable.
    static func liveHIDIdleSeconds() -> Int? {
        guard let any = CGEventType(rawValue: ~0) else { return nil } // kCGAnyInputEventType
        let s = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
        return s.isFinite && s >= 0 ? Int(s) : nil
    }

    /// Counts RenderBox display and commit-wait frames in the main thread's section of a `/usr/bin/sample`
    /// report. The section starts at the "Main Thread" line and ends at the next top-level thread line.
    static func scan(sample text: String) -> SampleScan {
        var inMain = false, found = false, display = 0, wait = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if isTopLevelThread(line) {
                inMain = line.contains("Main Thread")
                if inMain { found = true }
                continue
            }
            guard inMain else { continue }
            if line.contains("-[RBLayer display") { display += 1 }
            if line.contains("waitForCommitId") { wait += 1 }
        }
        return SampleScan(mainThreadFound: found, rbLayerDisplayLines: display, waitForCommitLines: wait)
    }

    /// `    159 Thread_129766201: Main Thread   ...`: four spaces, a count, then "Thread_".
    private static func isTopLevelThread(_ line: Substring) -> Bool {
        guard line.hasPrefix("    "), let c = line.dropFirst(4).first, c.isNumber else { return false }
        let rest = line.dropFirst(4).drop(while: { $0.isNumber })
        return rest.hasPrefix(" Thread_")
    }
}
