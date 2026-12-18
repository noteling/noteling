import CoreGraphics
import Foundation

/// Why the target window changed since the model's last look. A click by coordinates is refused while any is set; only
/// `.title` alone gets the one re-look of `TitleRecheck` (Quill ruling event-bfd1c196, options 1 + 3).
struct DirtyReasons: OptionSet, Equatable {
    let rawValue: Int
    static let title = DirtyReasons(rawValue: 1 << 0)
    static let resize = DirtyReasons(rawValue: 1 << 1)
    static let sheet = DirtyReasons(rawValue: 1 << 2)
    static let window = DirtyReasons(rawValue: 1 << 3)
    static let minimize = DirtyReasons(rawValue: 1 << 4)
    /// The person's own input in the target (ConflictMonitor).
    static let input = DirtyReasons(rawValue: 1 << 5)
    /// The window moved to another place or the target switched (`windowPlacementChanged`).
    static let placement = DirtyReasons(rawValue: 1 << 6)
    /// A link was opened in the target.
    static let link = DirtyReasons(rawValue: 1 << 7)
    /// Set without a named reason (`viewportDirty = true`).
    static let other = DirtyReasons(rawValue: 1 << 8)

    private static let named: [(DirtyReasons, String)] = [
        (.input, "input"), (.link, "link"), (.minimize, "minimize"), (.other, "other"), (.placement, "placement"),
        (.resize, "resize"), (.sheet, "sheet"), (.title, "title"), (.window, "window"),
    ]
    /// The reason names, sorted and comma-joined: all the stale-view log line says about the change.
    var names: String { Self.named.filter { contains($0.0) }.map(\.1).joined(separator: ",") }
}

/// The title-only re-look: one capture of the target window, kept in memory only (never sent to the model, written
/// or logged), compared with the last screenshot in a square around the click point.
enum TitleRecheck {
    /// Half the side of the compared square, in points: 120 pt each way (a 240 pt square, clipped to the window). Far
    /// larger than any control, so a change next to the target (a row that moved, a new banner) is inside it.
    static let halfSidePt: CGFloat = 120
    /// A pixel counts as changed when any channel moves by more than this (of 255): antialiasing noise stays below.
    static let channelDelta = 24
    /// The click goes on only while at most 1 in 1000 of the square's pixels changed. The square is in pixels, so the
    /// count scales with pixelsPerPoint: 57 px of a 240x240 px square at 1x, 230 px of 480x480 px at 2x (both about
    /// 57 pt²). Room for a blinking caret, never for a moved or new control: a 10x10 pt change (100 px at 1x, 400 px
    /// at 2x) already refuses at either scale.
    static let maxChangedPerMille = 1

    enum Outcome: String, Equatable {
        case unchanged
        case noBaseline = "no_baseline"
        case captureFailed = "capture_failed"
        case sizeChanged = "size_changed"
        case regionChanged = "region_changed"
        case changedDuringRecheck = "changed_during_recheck"
    }

    /// Compares the square of side 2*halfSidePx centred on `centerPx` (pixels, top-left origin; clipped to the image)
    /// in two captures of the same window. Different pixel sizes, or a square with nothing in it, never pass.
    static func compare(_ before: CGImage, _ after: CGImage, centerPx: CGPoint, halfSidePx: Int) -> Outcome {
        guard before.width == after.width, before.height == after.height else { return .sizeChanged }
        let full = CGRect(x: 0, y: 0, width: before.width, height: before.height)
        let square = CGRect(x: Int(centerPx.x.rounded(.down)) - halfSidePx, y: Int(centerPx.y.rounded(.down)) - halfSidePx,
                            width: 2 * halfSidePx, height: 2 * halfSidePx).intersection(full).integral
        guard !square.isNull, square.width >= 1, square.height >= 1,
              let a = rgba(before, square), let b = rgba(after, square), a.count == b.count, !a.isEmpty else { return .regionChanged }
        var changed = 0
        // Counted from what was read, so a square past the edge can never index outside it.
        let pixels = a.count / 4
        for i in 0..<pixels {
            let o = i * 4
            if abs(Int(a[o]) - Int(b[o])) > channelDelta || abs(Int(a[o + 1]) - Int(b[o + 1])) > channelDelta
                || abs(Int(a[o + 2]) - Int(b[o + 2])) > channelDelta || abs(Int(a[o + 3]) - Int(b[o + 3])) > channelDelta {
                changed += 1
            }
        }
        return changed * 1000 <= pixels * maxChangedPerMille ? .unchanged : .regionChanged
    }

    /// The square's pixels as RGBA bytes, row by row from the top.
    private static func rgba(_ image: CGImage, _ rect: CGRect) -> [UInt8]? {
        guard let crop = image.cropping(to: rect) else { return nil }
        let w = crop.width, h = crop.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? bytes : nil
    }
}
