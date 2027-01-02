import AppKit

/// Whether nobody can see a window now (#487). Chrome then may not draw its page, so a picture of it can be an old one.
/// Compared with what the page said about itself while a window covered it: right in 298 of 301 looks, in Chrome.
enum WindowCover {
    /// A window on screen, as the window server lists it.
    struct Listed {
        let id: CGWindowID
        let layer: Int
        var alpha = 1.0
        let bounds: CGRect
        /// One of Noteling's own that isn't opaque, such as the stage the character flies on.
        var ownSeeThrough = false
    }

    /// True when the windows in front cover all of `id` that lies on a display, or when it isn't on screen at all.
    /// `list` is front to back. Layers from 20 up don't count: the Dock and Notification Center always list a window over
    /// the whole display there. Another app's see-through window counts as cover: its alpha doesn't say so.
    static func hides(_ id: CGWindowID, in list: [Listed], displays: [CGRect]) -> Bool {
        guard let at = list.firstIndex(where: { $0.id == id }) else { return true }
        var left = displays.map { $0.intersection(list[at].bounds) }.filter { !$0.isEmpty }
        for w in list[..<at] where (0..<20).contains(w.layer) && w.alpha >= 0.99 && !w.ownSeeThrough {
            left = left.flatMap { subtract(w.bounds, from: $0) }
            if left.isEmpty { return true }
        }
        return left.isEmpty
    }

    /// What is left of `r` beside `cover`, in up to four pieces.
    private static func subtract(_ cover: CGRect, from r: CGRect) -> [CGRect] {
        let c = cover.intersection(r)
        guard !c.isEmpty else { return [r] }
        return [CGRect(x: r.minX, y: r.minY, width: r.width, height: c.minY - r.minY),
                CGRect(x: r.minX, y: c.maxY, width: r.width, height: r.maxY - c.maxY),
                CGRect(x: r.minX, y: c.minY, width: c.minX - r.minX, height: c.height),
                CGRect(x: c.maxX, y: c.minY, width: r.maxX - c.maxX, height: c.height)].filter { $0.width > 0 && $0.height > 0 }
    }

    /// Chrome and Electron only. False when the window list can't be read.
    @MainActor static func hides(_ target: TargetWindow) -> Bool {
        guard target.toolkit == .chromium || target.toolkit == .electron, target.cgWindowID != 0 else { return false }
        let list = onScreen()
        return !list.isEmpty && hides(target.cgWindowID, in: list, displays: displays())
    }

    @MainActor private static func onScreen() -> [Listed] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { w in
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            let mine = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == me
            return Listed(id: id, layer: (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
                          alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1, bounds: bounds,
                          ownSeeThrough: mine && NSApp?.window(withWindowNumber: Int(id))?.isOpaque != true)
        }
    }

    private static func displays() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).map(CGDisplayBounds)
    }
}
