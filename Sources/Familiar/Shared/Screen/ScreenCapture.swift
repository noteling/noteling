import AppKit
import ScreenCaptureKit
import ImageIO
import UniformTypeIdentifiers

struct Screenshot {
    let data: Data
    let mediaType: String
    let width: Int
    let height: Int
    var sizeKB: Int { data.count / 1024 }
}

/// Full-resolution capture of one display (or one window) plus the geometry needed to map screen points into it.
struct RawCapture {
    let image: CGImage
    let screen: NSScreen
    let pixelsPerPoint: CGFloat
    /// Set for a window capture: the window's frame in CG global coordinates (top-left origin). Nil for a display.
    var frame: CGRect? = nil

    /// AppKit global point (bottom-left origin) -> pixel coordinates in `image` (top-left origin).
    func imagePoint(_ p: NSPoint) -> CGPoint {
        if let frame {
            let cg = CaptureSpace.cg(p)
            return CGPoint(x: (cg.x - frame.minX) * pixelsPerPoint, y: (cg.y - frame.minY) * pixelsPerPoint)
        }
        return CGPoint(x: (p.x - screen.frame.minX) * pixelsPerPoint,
                       y: (screen.frame.maxY - p.y) * pixelsPerPoint)
    }

    /// CG global point (top-left origin) -> pixel coordinates in `image`.
    func imagePoint(cg p: CGPoint) -> CGPoint { imagePoint(CaptureSpace.appKit(p)) }
}

enum ScreenCaptureError: LocalizedError {
    case noDisplay, encodeFailed, notPermitted, windowGone, windowMoving, offScreen
    var errorDescription: String? {
        switch self {
        case .noDisplay: return "No display found to capture."
        case .windowGone: return "The window is gone."
        case .windowMoving: return "The window kept moving or changing its size, so there is no picture that fits its place. Try again in a moment."
        case .offScreen: return "This window isn't on screen (hidden, minimized or on another desktop), so no right picture of it could be taken. Bring the window to the front, then try again."
        case .encodeFailed: return "Could not encode the screenshot."
        case .notPermitted: return "Screen Recording permission is not granted. Open System Settings → Privacy & Security → Screen Recording and enable Noteling, then relaunch."
        }
    }

    /// What to say when a window's picture failed. Off screen, macOS answers -3811 for a window that has something attached
    /// (a sheet, a full-screen window's title bar; #466); its own text, "audio/video capture failure", helps nobody.
    static func explain(_ error: Error, onScreen: Bool) -> Error {
        let e = error as NSError
        guard !onScreen, e.domain == SCStreamError.errorDomain, e.code == SCStreamError.Code.internalError.rawValue else { return error }
        return ScreenCaptureError.offScreen
    }
}

/// Which part of which display shows a window. `displays` are the displays' frames, like `frame` in CG global coordinates.
struct WindowCut: Equatable {
    let display: Int
    /// In the display's own coordinates. It may reach past the display's edge; that part of a window is still drawn.
    let sourceRect: CGRect

    /// The display with the largest part of the window. Nil when no display shows any of it.
    init?(frame: CGRect, displays: [CGRect]) {
        func area(_ i: Int) -> CGFloat { let r = displays[i].intersection(frame); return r.isNull ? 0 : r.width * r.height }
        guard let best = displays.indices.max(by: { area($0) < area($1) }), area(best) > 0 else { return nil }
        display = best
        sourceRect = frame.offsetBy(dx: -displays[best].minX, dy: -displays[best].minY)
    }
}

/// Where the window server has a window, and whether it is on screen (a covered window is).
struct WindowPlacement: Equatable {
    let frame: CGRect
    let onScreen: Bool

    static func current(_ id: CGWindowID) -> WindowPlacement? {
        // Not CGWindowListCopyWindowInfo(.optionIncludingWindow): that one says nothing about a window that isn't on screen.
        var number = UnsafeRawPointer(bitPattern: UInt(id))
        guard let ids = CFArrayCreate(nil, &number, 1, nil), let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return WindowPlacement(frame: frame, onScreen: info[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }

    /// Takes a picture that fits one place: the place is read right before and right after, and a picture taken while it
    /// changed is thrown away. Throws when the window is gone or doesn't come to rest in `tries` pictures.
    static func steady<T>(tries: Int = 4, pause: Duration = .milliseconds(100), place: () -> WindowPlacement?,
                          take: (WindowPlacement) async throws -> T) async throws -> T {
        for n in 1...tries {
            guard let before = place() else { throw ScreenCaptureError.windowGone }
            // Taken while the window moved, a failure says no more than a picture does.
            let taken: Result<T, Error>
            do { taken = .success(try await take(before)) } catch { taken = .failure(error) }
            if place() == before { return try taken.get() }
            if n < tries { try await Task.sleep(for: pause) }
        }
        throw ScreenCaptureError.windowMoving
    }
}

/// The windows macOS moves together with a window: its sheet, the window a sheet hangs on, child windows, popovers.
enum AttachedWindows {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Copy = @convention(c) (Int32, UInt32) -> Unmanaged<CFArray>?
    /// Private SkyLight SPI; without it nothing is known, and a window that isn't on screen gets no picture.
    private static let ask: (connection: Connection, copy: Copy)? = {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let c = dlsym(everywhere, "SLSMainConnectionID"), let f = dlsym(everywhere, "SLSCopyAssociatedWindows") else { return nil }
        return (unsafeBitCast(c, to: Connection.self), unsafeBitCast(f, to: Copy.self))
    }()

    /// The frames of the whole group, `id`'s own included. Nil when macOS doesn't say, or a frame is missing.
    static func frames(with id: CGWindowID) -> [CGRect]? {
        guard let ask, let ids = ask.copy(ask.connection(), id)?.takeRetainedValue() as? [NSNumber], ids.contains(where: { $0.uint32Value == id }) else { return nil }
        let frames = ids.compactMap { WindowPlacement.current($0.uint32Value)?.frame }
        return frames.count == ids.count ? frames : nil
    }

    /// The single-window filter draws the whole group, scaled into the picture. That is a picture of `frame` only when
    /// nothing of the group lies outside it. While its app is hidden macOS lists a sheet and its parent
    /// each alone, and draws them so (measured on 26.6); otherwise a sheet's group holds its parent, and the sheet fails this.
    static func stayInside(_ frame: CGRect, group: [CGRect]?) -> Bool {
        guard let group, !group.isEmpty else { return false }
        return group.allSatisfy(frame.contains)
    }
}

/// The displays as ScreenCaptureKit wants them. Asking for them lists every window too, so they are kept until a display
/// comes, goes, moves or changes its size: a check after a click takes several pictures within half a second.
private actor DisplayList {
    static let shared = DisplayList()
    private var known: [SCDisplay] = []

    func current() async throws -> [SCDisplay] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let same = !known.isEmpty && Set(ids) == Set(known.map(\.displayID)) && known.allSatisfy { $0.frame == CGDisplayBounds($0.displayID) }
        if !same { known = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays }
        return known
    }
}

enum ScreenCapture {
    /// Captures the display containing `point` (or the mouse) at native resolution, excluding Noteling's own windows.
    static func captureDisplay(containing point: NSPoint? = nil) async throws -> RawCapture {
        guard Permissions.screenRecordingGranted else { throw ScreenCaptureError.notPermitted }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)

        let p = point ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let wantedID = screenNumber.map { CGDirectDisplayID($0.uint32Value) }
        guard let display = content.displays.first(where: { $0.displayID == wantedID }) ?? content.displays.first else {
            throw ScreenCaptureError.noDisplay
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let exclude = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingWindows: exclude)

        let scale = screen.backingScaleFactor
        let config = SCStreamConfiguration()
        config.width = Int(CGFloat(display.width) * scale)
        config.height = Int(CGFloat(display.height) * scale)
        config.showsCursor = false
        config.captureResolution = .best

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let ppp = CGFloat(image.width) / CGFloat(display.width)
        return RawCapture(image: image, screen: screen, pixelsPerPoint: ppp)
    }

    /// The shareable window with this id, whether or not it is on screen (occluded, hidden and minimized windows
    /// included, which is what the background lane needs). Nil when the window is gone.
    static func shareableWindow(id: CGWindowID) async throws -> SCWindow? {
        guard Permissions.screenRecordingGranted else { throw ScreenCaptureError.notPermitted }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        return content.windows.first { $0.windowID == id }
    }

    /// Native-resolution capture of one window, whatever covers it. The picture shows exactly `frame` of the result (CG
    /// global coordinates), so `imagePoint(cg:)` maps screen points into it. The window's own shadow is left out.
    /// `backingScale` is the display's scale factor (2 on Retina).
    ///
    /// A window on screen is cut out of its display, with a filter that holds only this window (its sheet, child windows
    /// and popovers come along, clipped to the frame). The single-window filter draws the window *and* everything attached
    /// to it, a sheet's parent included, scaled down to fit, and its `contentRect` doesn't say so: a click at a point in a
    /// sheet landed on another control (#463). It stays for a window that isn't on
    /// screen, and only when nothing attached to it reaches outside it; else there is no picture rather than a wrong one.
    static func captureWindow(_ window: SCWindow, backingScale: CGFloat) async throws -> RawCapture {
        guard Permissions.screenRecordingGranted else { throw ScreenCaptureError.notPermitted }
        // `window` can be older than the window's last move or resize, and the cut needs the place it has now.
        let id = window.windowID
        return try await WindowPlacement.steady(place: { WindowPlacement.current(id) }) { try await picture(of: window, at: $0, backingScale: backingScale) }
    }

    private static func picture(of window: SCWindow, at place: WindowPlacement, backingScale: CGFloat) async throws -> RawCapture {
        let frame = place.frame
        guard frame.width >= 1, frame.height >= 1 else { throw ScreenCaptureError.noDisplay }
        let displays = place.onScreen ? try await DisplayList.shared.current() : []
        let config = SCStreamConfiguration()
        config.width = Int(frame.width * backingScale)
        config.height = Int(frame.height * backingScale)
        config.showsCursor = false
        config.captureResolution = .best
        let filter: SCContentFilter
        if let cut = WindowCut(frame: frame, displays: displays.map(\.frame)) {
            filter = SCContentFilter(display: displays[cut.display], including: [window])
            config.sourceRect = cut.sourceRect
            config.ignoreShadowsDisplay = true
        } else {
            guard AttachedWindows.stayInside(frame, group: AttachedWindows.frames(with: window.windowID)) else {
                Log.info("capture: no picture of window \(window.windowID), on screen \(place.onScreen): something attached reaches outside it, or macOS doesn't say what is attached")
                throw ScreenCaptureError.offScreen
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            config.ignoreShadowsSingleWindow = true
        }
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) } catch {
            let e = error as NSError
            Log.info("capture: no picture of window \(window.windowID), on screen \(place.onScreen): \(e.domain) \(e.code) \(e.localizedDescription)")
            throw ScreenCaptureError.explain(error, onScreen: place.onScreen)
        }
        let ppp = CGFloat(image.width) / frame.width
        let screen = NSScreen.screens.first { $0.frame.intersects(CGRect(origin: CaptureSpace.appKit(CGPoint(x: frame.minX, y: frame.maxY)), size: frame.size)) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        return RawCapture(image: image, screen: screen, pixelsPerPoint: ppp, frame: frame)
    }

    /// Convenience: one downscaled screenshot of the display under the mouse.
    static func capture(maxLongEdge: Int) async throws -> Screenshot {
        let raw = try await captureDisplay()
        guard let shot = encode(downscale(raw.image, maxLongEdge: maxLongEdge)) else { throw ScreenCaptureError.encodeFailed }
        return shot
    }

    static func downscale(_ image: CGImage, maxLongEdge: Int) -> CGImage {
        let long = max(image.width, image.height)
        guard long > maxLongEdge else { return image }
        let f = CGFloat(maxLongEdge) / CGFloat(long)
        let w = Int(CGFloat(image.width) * f), h = Int(CGFloat(image.height) * f)
        guard let ctx = context(w, h) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// Draws a ring marker at `p` (pixel coords, top-left origin).
    static func annotate(_ image: CGImage, ringAt p: CGPoint) -> CGImage {
        guard let ctx = context(image.width, image.height) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let c = CGPoint(x: p.x, y: CGFloat(image.height) - p.y)
        let r = max(14, CGFloat(min(image.width, image.height)) * 0.02)
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.setLineWidth(r * 0.35); ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95)); ctx.strokeEllipse(in: rect)
        ctx.setLineWidth(r * 0.18); ctx.setStrokeColor(CGColor(red: 0.55, green: 0.3, blue: 0.95, alpha: 1)); ctx.strokeEllipse(in: rect)
        return ctx.makeImage() ?? image
    }

    /// Draws an ink stroke (pixel coords, top-left origin): white halo under the brand purple, so it reads on anything.
    static func annotate(_ image: CGImage, stroke: [CGPoint]) -> CGImage {
        guard stroke.count > 1, let ctx = context(image.width, image.height) else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let path = CGMutablePath()
        let h = CGFloat(image.height)
        path.move(to: CGPoint(x: stroke[0].x, y: h - stroke[0].y))
        for p in stroke.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: h - p.y)) }
        let w = max(6, CGFloat(min(image.width, image.height)) * 0.006)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.addPath(path); ctx.setLineWidth(w * 1.9); ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9)); ctx.strokePath()
        ctx.addPath(path); ctx.setLineWidth(w); ctx.setStrokeColor(CGColor(red: 0.55, green: 0.3, blue: 0.95, alpha: 1)); ctx.strokePath()
        return ctx.makeImage() ?? image
    }

    /// Crop around a rect (pixel coords, top-left origin) with padding, clamped to the image, at most `maxLongEdge` on the long side.
    static func crop(_ image: CGImage, around rect: CGRect, padding: CGFloat, maxLongEdge: Int) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let r = rect.insetBy(dx: -padding, dy: -padding).intersection(bounds)
        guard !r.isNull, r.width > 8, r.height > 8, let c = image.cropping(to: r.integral) else { return nil }
        return downscale(c, maxLongEdge: maxLongEdge)
    }

    /// Crop of `size` pixels centered on `p` (pixel coords, top-left origin), clamped to the image.
    static func crop(_ image: CGImage, around p: CGPoint, size: CGSize) -> CGImage? {
        let w = min(size.width, CGFloat(image.width)), h = min(size.height, CGFloat(image.height))
        let x = min(max(0, p.x - w / 2), CGFloat(image.width) - w)
        let y = min(max(0, p.y - h / 2), CGFloat(image.height) - h)
        return image.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    }

    static func encode(_ image: CGImage) -> Screenshot? {
        if let png = encode(image, type: .png), png.count < 4_000_000 {
            return Screenshot(data: png, mediaType: "image/png", width: image.width, height: image.height)
        }
        if let jpeg = encode(image, type: .jpeg, quality: 0.85) {
            return Screenshot(data: jpeg, mediaType: "image/jpeg", width: image.width, height: image.height)
        }
        return nil
    }

    /// JPEG bytes at the given quality (for images kept on disk, e.g. Watch me recordings).
    static func jpeg(_ image: CGImage, quality: Double = 0.8) -> Data? { encode(image, type: .jpeg, quality: quality) }

    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double = 1.0) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }
}
