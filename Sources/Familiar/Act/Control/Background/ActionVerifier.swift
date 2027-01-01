import AppKit
import ApplicationServices

/// What a verification decided. `unverifiable` is success with a note (the caller says so and moves on);
/// only `noEffect` makes the action ladder fall to its next rung.
enum Verdict: Equatable {
    case confirmed(String)      // evidence
    case unverifiable(String)   // reason; treated as success with a note, never a fall-through
    case noEffect(String)       // evidence; the ladder falls to the next rung
}

/// The state around one element before and after an action: the Accessibility facts that should move when the
/// action worked, plus a coarse grey thumbnail of the screen around the point so a change the AX tree does not
/// echo (Electron, canvas apps, scrolled content) still counts.
struct AXSnapshot: Equatable {
    var value: String?
    var focused: Bool?
    var selectedRange: [Int]?          // [location, length]; an array so the struct stays Equatable for free
    var appFocusedElementID: String?   // a stable description of kAXFocusedUIElement (role+title+frame)
    var windowTitle: String?
    var windowCount: Int = 0
    var cropGrey: [UInt8]?             // 16x12 grey samples of the crop around the point
    var windowGrey: [UInt8]?           // 64x40 grey samples of the whole window: a press usually changes things elsewhere
    var textDigest: Int?               // a hash of the window's visible text: a counter or a status line that changed
                                       // far from the click is too small for the grey grids but not for this
    /// Nobody could see the window when this was read (`WindowCover`): the pictures may be old, and the rest a little too.
    var hidden = false
}

enum ActionVerifier {
    enum Expectation: Equatable { case anyChange, focusOn, valueContains(String), numberIs(String), valueChanged, scrolled }

    /// The crop taken around the action point, in capture pixels, and the grid it is reduced to.
    static let cropSize = CGSize(width: 160, height: 120)
    static let greyGrid = (w: 16, h: 12)
    static let windowGrid = (w: 64, h: 40)

    // MARK: Pure

    /// Downsample to `w`x`h` grey (average luminance per cell), rows top to bottom.
    static func grey(_ image: CGImage, w: Int, h: Int) -> [UInt8] {
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        // High-quality interpolation averages the source pixels under each cell, so a cell reads as the mean luminance
        // of its patch rather than one arbitrary pixel; that is what makes a hairline caret cheap and a button dear.
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let base = ctx.data else { return [] }
        let bytes = base.assumingMemoryBound(to: UInt8.self), bpr = ctx.bytesPerRow
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w { out[(h - 1 - y) * w + x] = bytes[y * bpr + x] }   // CG rows run bottom-up
        }
        return out
    }

    /// True when more than `fraction` of the samples differ by more than `threshold`.
    /// On the 16x12 grid a caret (2-3 px wide) darkens at most two or three cells by a third, while a pressed
    /// button, a focus ring or a menu recolours a dozen; 2 % of 192 samples is four cells, which sits between them.
    static func differs(_ a: [UInt8], _ b: [UInt8], threshold: Int = 24, fraction: Double = 0.02) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return a.count != b.count }
        var changed = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > threshold { changed += 1 }
        return Double(changed) > fraction * Double(a.count)
    }

    /// A missing picture is never "nothing changed": that would send the ladder on to press a second time (#463).
    private static let noPicture = "no picture to compare, so look before trying again"

    /// Nobody can see the window (#487): that nothing looks different proves nothing, and Accessibility can lag too.
    /// The first ending is for a result that wasn't seen, the second for a change that only Accessibility showed.
    private static let hiddenOld = "the window is covered or off screen, so what I read may be old"
    private static let hiddenPicture = "the window is covered or off screen, so there is no current picture to check it with"

    /// Whether the verdict says that the result couldn't be seen because the window is hidden.
    static func isUnseen(_ v: Verdict) -> Bool {
        if case .unverifiable(let why) = v { return why.hasSuffix(hiddenOld) }
        return false
    }
    /// The same, or a change was read but there was no current picture.
    static func isHidden(_ v: Verdict) -> Bool {
        if case .unverifiable(let why) = v { return why.hasSuffix(hiddenOld) || why.hasSuffix(hiddenPicture) }
        return false
    }

    /// Decide from two snapshots. `trustAX` is false for toolkits whose AX echo lags or lies (Electron): there an
    /// AX-only change is reported as `.unverifiable` unless the screen crop moved too. This reports facts only; a key
    /// press with no visible effect is the caller's call to soften.
    static func verdict(before: AXSnapshot, after: AXSnapshot, expecting: Expectation, trustAX: Bool = true) -> Verdict {
        let axChanges = changes(before, after)
        let screen = screenChanged(before, after)     // nil when either side had no crop
        let screenMoved = screen == true

        // An AX fact satisfied the expectation; corroborate it for untrusted toolkits.
        func fromAX(_ evidence: String) -> Verdict {
            if trustAX || screenMoved { return .confirmed(screenMoved ? evidence + "; the screen changed" : evidence) }
            return .unverifiable(evidence + ", but this app's accessibility echo is unreliable and "
                                 + (after.hidden ? hiddenPicture : "the screen around the point did not change"))
        }
        // What was read doesn't show it. In a hidden window that may only be old.
        func notThere(_ evidence: String) -> Verdict {
            after.hidden ? .unverifiable("\(evidence); \(hiddenOld)") : .noEffect(evidence)
        }
        // Nothing usable from AX; fall back to the screen.
        func fromScreen(_ noAX: String) -> Verdict {
            switch screen {
            case true: return .unverifiable("\(noAX); the screen around the point changed")
            case false: return .noEffect("\(noAX); the screen around the point looks the same")
            case nil: return .unverifiable("\(noAX); \(after.hidden ? hiddenOld : noPicture)")
            }
        }

        switch expecting {
        case .anyChange:
            if screenMoved {
                return .confirmed(axChanges.isEmpty ? "the screen around the point changed" : axChanges.joined(separator: ", ") + "; the screen changed")
            }
            if !axChanges.isEmpty { return fromAX(axChanges.joined(separator: ", ")) }
            if screen == nil { return .unverifiable("no accessibility change; \(after.hidden ? hiddenOld : noPicture)") }
            return .noEffect("nothing changed: accessibility state and the screen around the point are the same")

        case .focusOn:
            switch after.focused {
            case true:
                return fromAX(before.focused == true ? "the element was already focused" : "the element reports focus")
            case false:
                return notThere(after.appFocusedElementID != before.appFocusedElementID
                                 ? "the element is not focused; focus went to \(after.appFocusedElementID ?? "nothing")"
                                 : "the element is not focused")
            case nil:
                if let id = after.appFocusedElementID, id != before.appFocusedElementID {
                    return trustAX || screenMoved
                        ? .unverifiable("the element does not report focus, but the app's focused element became \(id)")
                        : fromScreen("focus state unreadable")
                }
                return fromScreen("focus state unreadable")
            }

        case .valueContains(let s):
            guard let v = after.value else { return fromScreen("value unreadable") }
            if contains(v, s) { return fromAX("value now contains “\(clip(s))”") }
            return notThere(before.value == v ? "value unchanged: \(quote(v))" : "value changed to \(quote(v)) but does not contain “\(clip(s))”")

        case .numberIs(let s):   // the whole value, as a number: "2.56" isn't 6, "6.0" is
            guard let v = after.value else { return fromScreen("value unreadable") }
            if NumberField.same(v, s) { return fromAX("the number is now \(quote(v))") }
            return notThere(before.value == v ? "value unchanged: \(quote(v))" : "value changed to \(quote(v)), which isn't \(clip(s))")

        case .valueChanged:
            guard let v = after.value else { return fromScreen("value unreadable") }
            if v != before.value { return fromAX("value changed to \(quote(v))") }
            if !trustAX, screenMoved { return .unverifiable("value reads unchanged, but this app's accessibility echo is unreliable and the screen around the point changed") }
            return notThere("value unchanged: \(quote(v))" + (screenMoved ? " (the screen around the point changed)" : ""))

        case .scrolled:
            // AX carries no scroll position we can trust across toolkits, so scrolling is judged by the screen alone.
            switch screen {
            case true: return .confirmed("the content around the point moved")
            case false: return .noEffect("the content around the point looks the same" + (axChanges.isEmpty ? "" : " (\(axChanges.joined(separator: ", ")))"))
            case nil where after.hidden: return .unverifiable((["no scrolling seen"] + axChanges).joined(separator: ", ") + "; \(hiddenOld)")
            case nil: return axChanges.isEmpty ? .unverifiable("no screen crop to compare") : .unverifiable("no screen crop to compare; " + axChanges.joined(separator: ", "))
            }
        }
    }

    // MARK: Live

    /// Reads the AX state (messaging timeout 0.3 s) and, when `cropAroundCG` is given, a 160x120 px crop around it
    /// from a fresh per-window capture. Every read is optional: a dead element or a failed capture yields nils, never a throw.
    static func snapshot(target: TargetWindow, element: AXUIElement?, cropAroundCG: CGPoint?) async -> AXSnapshot {
        var s = AXSnapshot()
        // A fresh application element: shortening the timeout on the target's shared `axApp` would stick to every later read.
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        if let element {
            AXUIElementSetMessagingTimeout(element, 0.3)
            s.value = valueString(element)
            s.focused = bool(element, kAXFocusedAttribute)
            s.selectedRange = range(element, kAXSelectedTextRangeAttribute)
        }
        s.appFocusedElementID = AX.element(app, kAXFocusedUIElementAttribute).map(describe)
        s.windowTitle = AX.string(target.axWindow, kAXTitleAttribute)
        s.windowCount = elements(app, kAXWindowsAttribute).count
        s.textDigest = textDigest(under: target.axWindow)
        let hidden = await WindowCover.hides(target)
        let greys = await screenGreys(target: target, aroundCG: cropAroundCG)
        if hidden { s.hidden = true } else { s.hidden = await WindowCover.hides(target) }   // covered while it was taken
        s.windowGrey = greys.window
        s.cropGrey = greys.crop
        return s
    }

    /// A press that only gave the control focus: on a slow page the click may still be on its way. Measured in Chrome.
    static let onlyFocusMoved = "only the focus moved; nothing else changed"
    /// The same without a picture to compare: something else may have changed (#468).
    static let onlyFocusNoPicture = "only the focus moved; there was no picture to check for anything else"

    /// How much longer a hidden window is read. f2 had Accessibility behind the page 0.6 s after the keys; that 2 s are
    /// enough is a guess.
    static let hiddenPollMs = [800, 1200, 1600, 2000]

    enum Pictures { case same, moved, missing }

    /// `same`: no cell of either grid moved by more than 4 of 255. `missing`: a grid can't be compared, and the other didn't move.
    /// A picture from before the action that may be old can't be compared; one from after it can only show a change.
    static func pictures(_ a: AXSnapshot, _ b: AXSnapshot) -> Pictures {
        func compare(_ x: [UInt8]?, _ y: [UInt8]?) -> Pictures {
            guard let x, let y, !x.isEmpty, !y.isEmpty else { return .missing }
            return x.count == y.count && zip(x, y).allSatisfy { abs(Int($0) - Int($1)) <= 4 } ? .same : .moved
        }
        if a.hidden { return .missing }
        let both = [compare(a.cropGrey, b.cropGrey), compare(a.windowGrey, b.windowGrey)]
        return both.contains(.moved) ? .moved : b.hidden || both.contains(.missing) ? .missing : .same
    }

    /// The control itself gained focus and nothing else the snapshot reads is different; the pictures are not looked at here.
    static func onlyGainedFocus(_ a: AXSnapshot, _ b: AXSnapshot) -> Bool {
        guard a.focused != true, b.focused == true else { return false }
        return a.value == b.value && a.selectedRange == b.selectedRange && a.windowTitle == b.windowTitle
            && a.windowCount == b.windowCount && a.textDigest == b.textDigest
    }

    /// Polls `after` at the given delays and returns the first verdict that is neither `noEffect` nor owed to a missing picture, else the last one.
    /// `focusAloneIsUnclear`: focus alone doesn't end the looking, and when the last look shows nothing more, or
    /// has no picture to show it, the verdict is `unverifiable`.
    /// `press`: a control other than a text field was pressed. In a hidden window its focus alone isn't the answer yet.
    /// `ticks`: its value is its tick, so there no change is the answer while that value stays the same. A button's value
    /// normally stays as it was. While the window is hidden, `hiddenMs` follow for a late answer.
    static func verify(before: AXSnapshot, expecting: Expectation, pollMs: [Int] = [80, 200, 400], hiddenMs: [Int] = hiddenPollMs,
                       trustAX: Bool = true, focusAloneIsUnclear: Bool = false, press: Bool = false, ticks: Bool = false,
                       after: () async -> AXSnapshot) async -> Verdict {
        var last = Verdict.noEffect("not checked")
        var focusAlone: Verdict?      // what the first look at it would have returned
        var stillFocusAlone = false, quiet = true, picture = Pictures.missing
        var elapsed = 0, hidden = false
        for (i, at) in (pollMs + hiddenMs).enumerated() {
            if i >= pollMs.count, !hidden { break }
            let wait = max(0, at - elapsed)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000) }
            elapsed += wait
            let now = await after()
            hidden = now.hidden
            last = verdict(before: before, after: now, expecting: expecting, trustAX: trustAX)
            if press, hidden, screenChanged(before, now) != true,
               onlyGainedFocus(before, now) || ticks && before.value != nil && now.value == before.value {
                let read = changes(before, now)
                last = .unverifiable("\(read.isEmpty ? "no accessibility change" : read.joined(separator: ", ")); \(hiddenOld)")
            }
            picture = pictures(before, now)
            quiet = quiet && picture != .moved
            stillFocusAlone = focusAloneIsUnclear && quiet && onlyGainedFocus(before, now)
            if isUnseen(last) { continue }
            if stillFocusAlone { focusAlone = focusAlone ?? last; continue }
            if case .noEffect = last { continue }
            if case .unverifiable(let why) = last, why.hasSuffix(noPicture) { continue }   // the next picture may come out
            return last
        }
        guard let focusAlone, !isUnseen(last) else { return last }
        if picture == .missing { return .unverifiable(onlyFocusNoPicture) }
        return stillFocusAlone ? .unverifiable(onlyFocusMoved) : focusAlone
    }

    // MARK: - Private

    /// Human-readable list of the AX facts that moved between two snapshots.
    private static func changes(_ a: AXSnapshot, _ b: AXSnapshot) -> [String] {
        var out: [String] = []
        if a.value != b.value { out.append("value changed to \(quote(b.value))") }
        if a.focused != b.focused { out.append(b.focused == true ? "the element gained focus" : "the element lost focus") }
        if a.selectedRange != b.selectedRange, let r = b.selectedRange, r.count == 2 { out.append("selection moved to \(r[0])+\(r[1])") }
        if a.appFocusedElementID != b.appFocusedElementID { out.append("focus moved to \(b.appFocusedElementID ?? "nothing")") }
        if a.windowTitle != b.windowTitle { out.append("window title is now \(quote(b.windowTitle))") }
        if a.windowCount != b.windowCount { out.append("windows \(a.windowCount) → \(b.windowCount)") }
        if let x = a.textDigest, let y = b.textDigest, x != y { out.append("the window's text changed") }
        return out
    }

    /// The text roles whose values make up the digest; labels of controls are left out, they rarely change.
    static let digestRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXHeading", "AXLink", "AXValueIndicator", "AXMenuItem"]

    /// Pure. One hash over the texts in document order; nil when there is nothing to digest.
    static func digest(_ texts: [String]) -> Int? {
        guard !texts.isEmpty else { return nil }
        var h = Hasher()
        for t in texts { h.combine(t) }
        return h.finalize()
    }

    /// Breadth-first over the window, at most `budget` nodes, collecting the values of text-bearing elements. A
    /// bounded walk keeps a snapshot cheap in a deep web page, where the first few hundred nodes hold the visible text.
    private static func textDigest(under root: AXUIElement, budget: Int = 300) -> Int? {
        var queue: [AXUIElement] = [root]
        var visited = 0
        var texts: [String] = []
        while !queue.isEmpty, visited < budget {
            let el = queue.removeFirst()
            visited += 1
            if let role = AX.string(el, kAXRoleAttribute), digestRoles.contains(role), let v = valueString(el), !v.isEmpty {
                texts.append(v)
            }
            queue.append(contentsOf: AX.children(el))
        }
        return digest(texts)
    }

    /// The crop around the point, or the whole window, moved. Nil when neither side has anything to compare.
    /// The window grid has 2560 cells and three of them changing by a quarter counts: a two-digit readout or a
    /// checkbox tick is that small, while a blinking caret stays under one cell at this scale.
    private static func screenChanged(_ a: AXSnapshot, _ b: AXSnapshot) -> Bool? {
        if a.hidden { return nil }       // the page may only have caught up
        var seen = false, moved = false
        if let x = a.cropGrey, let y = b.cropGrey { seen = true; moved = moved || differs(x, y) }
        if let x = a.windowGrey, let y = b.windowGrey { seen = true; moved = moved || differs(x, y, threshold: 24, fraction: 0.001) }
        if b.hidden, !moved { return nil }
        return seen ? moved : nil
    }

    /// Typed text tolerant of the target's whitespace and case normalisation.
    private static func contains(_ value: String, _ needle: String) -> Bool {
        if value.contains(needle) { return true }
        guard let v = NoteAnchor.norm(value), let n = NoteAnchor.norm(needle) else { return false }
        return v.contains(n)
    }

    private static func clip(_ s: String, _ n: Int = 60) -> String {
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return one.count > n ? String(one.prefix(n)) + "…" : one
    }

    private static func quote(_ s: String?) -> String { s.map { "“\(clip($0))”" } ?? "nothing" }

    /// kAXValue as text: strings, URLs and numbers (checkbox states, sliders). Anything else is nil, not a crash.
    static func valueString(_ el: AXUIElement) -> String? {
        if let s = AX.string(el, kAXValueAttribute) { return s }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &v) == .success, let v else { return nil }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    static func range(_ el: AXUIElement, _ attr: String) -> [Int]? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(v as! AXValue, .cfRange, &r) else { return nil }
        return [r.location, r.length]
    }

    private static func elements(_ el: AXUIElement, _ attr: String) -> [AXUIElement] {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let arr = v as? [AXUIElement] else { return [] }
        return arr
    }

    /// Role, label and rounded frame: enough to tell "focus moved to another element" from "nothing happened",
    /// without pinning identity to the element handle itself, which toolkits recreate freely.
    private static func describe(_ el: AXUIElement) -> String {
        let role = AX.string(el, kAXRoleAttribute) ?? "?"
        let label = AX.string(el, kAXTitleAttribute) ?? AX.string(el, kAXDescriptionAttribute) ?? ""
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = ScreenHitTester.axFrame(of: el, primaryMaxY: primaryMaxY).map {
            "@\(Int($0.minX.rounded())),\(Int($0.minY.rounded())) \(Int($0.width.rounded()))x\(Int($0.height.rounded()))"
        } ?? ""
        return label.isEmpty ? "\(role) \(frame)" : "\(role) “\(clip(label, 40))” \(frame)"
    }

    /// One fresh per-window capture, reduced to the whole-window grid and, around the point, the crop grid. Nils when
    /// the window cannot be captured right now (gone, no permission), which the verdict treats as "nothing to compare",
    /// never as "no change".
    private static func screenGreys(target: TargetWindow, aroundCG p: CGPoint?) async -> (window: [UInt8]?, crop: [UInt8]?) {
        var t = target
        if t.scWindow == nil { await t.refreshSCWindow() }
        guard let w = t.scWindow, let raw = try? await ScreenCapture.captureWindow(w, backingScale: t.backingScale) else { return (nil, nil) }
        let window = grey(raw.image, w: windowGrid.w, h: windowGrid.h)
        guard let p, let crop = ScreenCapture.crop(raw.image, around: raw.imagePoint(cg: p), size: cropSize) else { return (window, nil) }
        return (window, grey(crop, w: greyGrid.w, h: greyGrid.h))
    }
}
