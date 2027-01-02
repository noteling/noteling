import FamiliarContracts
import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Runs one computer action in the background lane against the target window.
/// Rung A is Accessibility (press, focus, set value). Rung B is events posted to the target's process (keys, stamped
/// scroll). Rung S is a SkyLight coordinate click, only behind the precise-clicks flag. Anything else, or a rung that
/// provably did nothing, ends as `needs_foreground` so the model can ask for the mouse. Return codes are never
/// trusted: every rung is verified by reading state back, and a rung falls through only on a verified no-effect.
@MainActor
final class ActionLadder {
    var target: TargetWindow
    private(set) var space: CaptureSpace
    var maxLongEdge: Int
    /// The sheet this task works in has closed (#454). The step under way stays tied to it and sends nothing more; the
    /// controller moves the task on once no step is running.
    var sheetClosed = false
    /// When the task last sent a press, a click, a key or text.
    var lastSent: Date?
    var preciseClicks = false                    // Config flag and the SkyLight self-test both passed
    var monitor: ConflictMonitor?
    var ghost: GhostCursorPanel?
    var peek: PeekFeed?
    var isStopped: () -> Bool = { false }
    var caption: (String) -> Void = { _ in }
    var declaredIrreversible: [String] = []      // from the matching pack's manifest
    var warningNoteLabels: [String] = []         // sticky warnings anchored on controls in this scene
    var pressRefusal: ((IrreversibleGuard.ElementInfo) -> String?)?
    var requestApproval: ((String) async -> BackgroundActionApproval.Decision)?
    /// A guard refused a step or the person declined one (#306), in their words; the task then isn't offered Keep going.
    var onRefused: ((TaskRefusal) -> Void)?
    /// A press, key or typed text was confirmed to have changed something (not a scroll, not the caret in a field).
    var onConfirmed: (() -> Void)?
    /// An approved message's Return went out. That it arrived is for the model to see in the window.
    var onSent: (() -> Void)?
    /// Off: a guarded press is done without its approval, through borrowed input too (`ComputerController.asksFirst`).
    var asksFirst = true
    /// Why the window changed since the model last looked (scroll, resize, title, new sheet, human input); empty: fresh.
    private(set) var dirty: DirtyReasons = []
    /// The view is stale. Setting true marks an unnamed reason (never title-only); false is a fresh look.
    var viewportDirty: Bool {
        get { !dirty.isEmpty }
        set { dirty = newValue ? dirty.union(.other) : [] }
    }
    func markDirty(_ reason: DirtyReasons) { dirty.insert(reason) }
    /// Tests: what a window capture returns (the look and the title re-check) instead of ScreenCaptureKit; nil fails.
    var captureOverride: (() async -> RawCapture?)?
    /// Where the stale-view line goes: reason names and the re-check outcome only, never a title or pixels.
    var recheckLog: (String) -> Void = { Log.info("control: \($0)") }
    private(set) var lastRaw: RawCapture?
    private var shotFrameSize: CGSize?
    private var captureGeneration: UInt64 = 0
    private(set) var step = 0
    /// find_on_screen's ids for this task: every find adds its hits under new ids, and earlier ids keep naming their
    /// own elements, so an id never names a different element. A window move or target switch drops them all.
    private var hits: [Int: Hit] = [:]
    private struct Hit {
        let element: AXUIElement
        /// The control as the find read it, so a batch can tell when the page has changed under an id (#409). In
        /// memory only. Nil only for hits a test plants without a find.
        let found: IrreversibleGuard.ElementInfo?
    }
    /// The next id a find hands out. Never reset within a task, not even when hits are dropped, so an old id can't
    /// come back naming a different element; it is refused instead.
    private var nextHitID = 1
    private(set) var ghostCG: CGPoint

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"]

    /// Whether text can be typed into this control: a text field, or a web page's number field (#484).
    static func takesTypedText(_ info: IrreversibleGuard.ElementInfo) -> Bool {
        textRoles.contains(info.role ?? "") || info.isWebNumberField
    }
    private static let stepperAdvice = "is a stepper, not a field that takes typed text. Give it the focus and press the up or down arrow key to change it, then check its value."

    struct TypingFocus {
        let element: AXUIElement
        let info: IrreversibleGuard.ElementInfo
        let belongsToTarget: Bool
        /// The field's window is a sheet or a dialog, where Return answers the dialog (#333 leaves those alone).
        var inSheetOrDialog = false
        /// It is a sheet, where Return is left alone only when its default button gets checked (`returnAnswersDialog`).
        var inSheet = false
    }
    /// #429: the enabled default button of the window a Return goes to.
    struct DefaultButton {
        let element: AXUIElement
        var info: IrreversibleGuard.ElementInfo
        let inSheet: Bool
        let belongsToTarget: Bool
    }
    var readDefaultButton: (() -> DefaultButton?)?
    // Keep the text-entry boundary testable without posting input to a real application.
    var readTypingFocus: (() -> TypingFocus?)?
    var makeMainForTyping: ((TargetWindow) -> Bool)?
    /// Tests describe the app's windows; nil reads the app.
    var keyWindow: KeyWindow<AXUIElement>?
    /// Whether a control offers an Accessibility press; nil reads the app.
    var isPressable: ((AXUIElement) -> Bool)?
    var postTypedText: (pid_t, String, () -> Bool) async -> Void = { pid, text, stopped in
        await PidEvents.type(pid: pid, text: text, cancelled: stopped)
    }
    var captureTypingState: ((AXUIElement?) async -> AXSnapshot)?
    /// Number fields (#484): select the whole value, true when the field says it is selected; and write the whole value.
    var selectWholeValue: ((AXUIElement, String) async -> Bool)?
    var writeWholeValue: ((AXUIElement, String) -> Void)?
    // The press boundary is injectable so policy revalidation can be checked without
    // granting tests permission to press a real application's controls.
    var readPressInfo: ((AXUIElement) -> IrreversibleGuard.ElementInfo)?
    /// Whether a control can take a press now. One whose state can't be read counts as active.
    enum ControlState { case active, greyedOut, gone }
    var readControlState: ((AXUIElement) -> ControlState)?
    /// What a click by coordinates finds under its point; nil reads the app.
    var pointReading: TargetWindow.PointReading<AXUIElement>?
    var capturePressState: ((AXUIElement) async -> AXSnapshot)?
    var performPress: (AXUIElement) -> Void = { _ = AXUIElementPerformAction($0, kAXPressAction as CFString) }
    var refreshWindow: (inout TargetWindow) -> Bool = { $0.refresh() }
    var postMessageReturn: (pid_t) -> Void = { PidEvents.press(pid: $0, code: 36, flags: []) }
    /// The key rung's one posted key (tests count presses instead of posting them).
    var postKey: (pid_t, CGKeyCode, CGEventFlags) -> Void = { PidEvents.press(pid: $0, code: $1, flags: $2) }
    /// One half of the key rung's held key, true for down (tests record it instead of posting it).
    var postHeldKey: (pid_t, CGKeyCode, CGEventFlags, Bool) -> Void = { PidEvents.postHalf(pid: $0, code: $1, flags: $2, down: $3) }
    // do_steps seams (tests): a scripted verdict instead of reading the app, a scripted answer from the yield, and the
    // one look at the end of a batch.
    var verifyOverride: ((ActionVerifier.Expectation) async -> Verdict)?
    var clearOverride: (() async -> Bool)?
    /// Tests script what each look before and after an action reads, and stand in for a click (#463) or scroll at a point.
    var takeSnapshot: (() -> AXSnapshot)?
    var postPointClick: ((CGPoint) -> Void)?
    var postScroll: ((CGPoint) -> Void)?
    /// The scroll bar around a point (true: the one for up and down) with its value, and moving it. Tests stand in for both.
    var readScrollBar: ((CGPoint, Bool) -> (bar: AXUIElement, value: Double)?)?
    var moveScrollBar: (AXUIElement, Double) -> Void = { AXUIElementSetAttributeValue($0, kAXValueAttribute as CFString, NSNumber(value: $1)) }
    /// Tests plant find_on_screen matches (query, limit) -> element and the result text after its #id; the walk itself
    /// needs a live Accessibility tree. Ids are given by find as for the walk's matches.
    var matchOverride: ((String, Int) -> [(AXUIElement, String)])?
    var finalLook: (() async -> ToolResult)?
    // Choosing in a web page's dropdown (#483). Tests script the person, the page and the list; nil reads the Mac.
    var personIdle: (() -> TimeInterval)?
    var isOnPage: ((AXUIElement) -> Bool)?
    var webDropdown: WebDropdown<AXUIElement>?
    /// Keeps the browser's page trees on while a late list is watched, also after the task; returns how to let go.
    var holdPageTrees: ((pid_t) -> (() -> Void)?)?
    var idleNow: () -> Date = { Date() }
    var idlePause: () async -> Void = { try? await Task.sleep(nanoseconds: 50_000_000) }
    /// Tests stand in for the live checks that bind an approval to the exact control (frame, window, press action);
    /// planted elements have no Accessibility tree. The target window's own checks still run, through refreshWindow.
    /// Nil in the app.
    var approvalBindingOverride: ((AXUIElement) -> Bool)?
    /// Tests stand in for the second reading of an approved control, compared even with `approvalBindingOverride` set.
    /// Nil in the app.
    var readApprovedInfo: ((AXUIElement) -> IrreversibleGuard.ElementInfo)?
    // A hidden window (#487). Tests say whether it is hidden, what a control shows and where it is; nil reads the Mac.
    var windowIsHidden: (() -> Bool)?
    var readShown: ((AXUIElement) -> Shown?)?
    var readFrame: ((AXUIElement) -> CGRect?)?
    var hiddenPollMs = ActionVerifier.hiddenPollMs
    private var unseen: [UnseenPress] = []
    /// Where do_steps writes its one line per batch (kinds and counts only); tests capture it.
    var logBatch: (String) -> Void = { Log.info($0) }

    init(target: TargetWindow, maxLongEdge: Int) {
        self.target = target
        self.maxLongEdge = maxLongEdge
        space = target.space(maxLongEdge: maxLongEdge)
        ghostCG = CGPoint(x: target.frameCG.midX, y: target.frameCG.midY)
    }

    static func needsForeground(_ why: String) -> ToolResult {
        .text("needs_foreground: \(why). This needs the real mouse. Try another way first: a keyboard shortcut without ⌘, find_on_screen and click_element, or typing. If there is no other way, call ask_for_the_mouse with a one-line reason the user will understand; they will answer in the background task screen.")
    }

    // MARK: dispatch

    func run(_ name: String, _ input: [String: Any]) async -> ToolResult {
        if !Self.sendsNothing.contains(name) {
            await settleLateList()
            if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        }
        step += 1
        peek?.step = step
        if let gone = refreshTarget() { return gone }
        let started = Date()
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let result: ToolResult
        switch name {
        case "screenshot": caption("Looking at \(target.appName)"); result = await screenshot()
        case "zoom": caption("Zooming in"); result = await zoom(input["region"])
        case "left_click", "double_click", "triple_click": result = await click(name, input)
        case "right_click": result = Self.needsForeground("a context menu is a separate window I can't reach in the background")
        case "middle_click": result = Self.needsForeground("a middle click")
        case "left_click_drag": result = Self.needsForeground("a drag")
        case "left_mouse_down", "left_mouse_up": result = Self.needsForeground("holding the mouse button")
        case "mouse_move":
            guard let p = cgPoint(input["coordinate"]) else { return .text("Invalid coordinate.", isError: true) }
            updateGhost(at: p)
            caption("Pointing")
            result = .text("OK (only my own cursor moved; the app sees no hover in the background)")
        case "cursor_position":
            let (x, y) = space.model(fromCG: ghostCG)
            result = .text("X=\(x), Y=\(y)")
        case "scroll": result = await scroll(input)
        case "type":
            guard let text = input["text"] as? String else { return .text("Missing text.", isError: true) }
            result = await type(text)
        case "key":
            guard let combo = input["text"] as? String else { return .text("Missing key.", isError: true) }
            result = await key(combo, times: max(1, min(100, (input["repeat"] as? NSNumber)?.intValue ?? 1)), hold: nil)
        case "hold_key":
            guard let combo = input["text"] as? String else { return .text("Missing key.", isError: true) }
            result = await key(combo, times: 1, hold: min(30, (input["duration"] as? NSNumber)?.doubleValue ?? 1))
        case "wait":
            let d = min(30, (input["duration"] as? NSNumber)?.doubleValue ?? 1)
            caption("Waiting \(Int(d))s")
            await sleep(d)
            result = isStopped() ? .text("Stopped.", isError: true) : .text("OK")
        default: result = .text("Unsupported action \(name)", isError: true)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        let after = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        let summary = (result.content as? String).map { String($0.prefix(90)) } ?? "image"
        Log.info("bg: #\(step) \(name) \(result.isError ? "error" : "ok") \(ms)ms front=\(front)\(after == front ? "" : "→\(after)") \(summary)")
        return result
    }

    // MARK: looking

    /// Window relocation and target switches invalidate both coordinates and AX IDs.
    /// The next screenshot establishes a fresh capture space before coordinate input.
    func windowPlacementChanged() {
        captureGeneration &+= 1
        hits.removeAll()
        lastRaw = nil
        shotFrameSize = nil
        _ = refreshTarget()
        markDirty(.placement)
        ghostCG = CGPoint(x: target.frameCG.midX, y: target.frameCG.midY)
        peek?.frame = nil
    }

    func screenshot() async -> ToolResult {
        let generation = captureGeneration
        let capturedTarget = target
        do {
            let raw: RawCapture
            if let captureOverride {
                guard let r = await captureOverride() else { return .text("The target window is gone.", isError: true) }
                raw = r
            } else {
                let window = await capturedTarget.fetchSCWindow()
                guard generation == captureGeneration, !isStopped(), !Task.isCancelled else { return staleCapture }
                target.setSCWindow(window)
                guard let w = window else { return .text("The target window is gone.", isError: true) }
                raw = try await ScreenCapture.captureWindow(w, backingScale: capturedTarget.backingScale)
            }
            guard generation == captureGeneration, !isStopped(), !Task.isCancelled else { return staleCapture }
            lastRaw = raw
            shotFrameSize = target.frameCG.size
            viewportDirty = false
            let img = ScreenCapture.downscale(raw.image, maxLongEdge: maxLongEdge)
            guard let shot = ScreenCapture.encode(img) else { return .text("Could not encode screenshot.", isError: true) }
            peek?.frame = ScreenCapture.downscale(raw.image, maxLongEdge: 640)
            return .blocks([["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]])
        } catch { return .text(error.localizedDescription, isError: true) }
    }

    private func zoom(_ region: Any?) async -> ToolResult {
        guard let r = region as? [Any], r.count == 4, let vals = Optional(r.compactMap { ($0 as? NSNumber)?.doubleValue }), vals.count == 4 else {
            return .text("Invalid region.", isError: true)
        }
        if lastRaw == nil { _ = await screenshot() }
        guard let raw = lastRaw else { return .text("No screenshot yet.", isError: true) }
        let f = raw.pixelsPerPoint / space.pxPerPt   // raw pixels per screenshot pixel
        let x0 = max(0, vals[0] * f), y0 = max(0, vals[1] * f)
        let x1 = min(Double(raw.image.width), vals[2] * f), y1 = min(Double(raw.image.height), vals[3] * f)
        guard x1 > x0 + 4, y1 > y0 + 4, let crop = raw.image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else {
            return .text("Region is empty.", isError: true)
        }
        guard let shot = ScreenCapture.encode(ScreenCapture.downscale(crop, maxLongEdge: maxLongEdge)) else { return .text("Could not encode.", isError: true) }
        return .blocks([["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]])
    }

    /// A small live frame for the peek note (not sent to the model).
    func peekCapture() async {
        guard let peek, let w = target.scWindow else { return }
        let generation = captureGeneration
        if let raw = try? await ScreenCapture.captureWindow(w, backingScale: target.backingScale) {
            guard generation == captureGeneration, !isStopped(), !Task.isCancelled else { return }
            peek.frame = ScreenCapture.downscale(raw.image, maxLongEdge: 640)
        }
    }

    private var staleCapture: ToolResult {
        .text("The task stopped or its window moved while capturing. Take a new screenshot if the task is still active.", isError: true)
    }

    // MARK: find / click by element

    /// Accessibility search of the target window; every hit gets a new id for click_element and do_steps.
    func find(_ query: String) -> ToolResult {
        let q = query.lowercased()
        guard !q.isEmpty else { return .text("Empty query.", isError: true) }
        if let gone = refreshTarget() { return gone }
        let lines = collectHits(query, limit: Self.maxHitsPerQuery)
        logFind(queries: 1, hits: lines.count, empty: lines.isEmpty ? 1 : 0)
        return .text(lines.isEmpty ? "No element with text matching “\(query)”. Try a screenshot or zoom." : Self.withOldNote(lines))
    }

    /// Slice 2 (#318) set 6 queries / 6 steps / 24 ids with no measured reason; every a-run then split an 11-field
    /// form into find(6)+find(5) and two batches. 12 covers such a form and its Save in one find and one batch.
    static let maxQueries = 12
    static let maxMultiHits = 48
    /// A single-query find's limit, and the most any one query of a multi-query find gets.
    static let maxHitsPerQuery = 12

    /// Hits per query for n queries: 48 / n, at most 12. Never fewer than slice 2's 24 / n, and 4 at 12 queries.
    static func hitsPerQuery(_ n: Int) -> Int { min(maxHitsPerQuery, maxMultiHits / max(1, n)) }

    /// find_on_screen with several queries (1-12): at most 48 new ids in all (hitsPerQuery each).
    /// One query gives exactly the single-query result.
    func find(queries: [String]) -> ToolResult {
        guard (1...Self.maxQueries).contains(queries.count) else {
            return .text("Give 1 to \(Self.maxQueries) queries; got \(queries.count).", isError: true)
        }
        if queries.count == 1 { return find(queries[0]) }
        guard !queries.contains(where: { $0.isEmpty }) else { return .text("Empty query.", isError: true) }
        if let gone = refreshTarget() { return gone }
        let per = Self.hitsPerQuery(queries.count)
        var out: [String] = []
        var found = 0, empty = 0
        for query in queries {
            let lines = collectHits(query, limit: per)
            found += lines.count
            if lines.isEmpty { empty += 1 }
            out.append("“\(query)”:")
            out += lines.isEmpty ? ["  no element with matching text"] : lines
        }
        logFind(queries: queries.count, hits: found, empty: empty)
        return .text(Self.withOldNote(out))
    }

    /// What the tool calls. After a press whose result couldn't be seen, a hidden window gets a moment first: what its
    /// boxes read as can be behind the page, and "not ticked" read too early would get the box pressed again (#487).
    func findSettled(queries: [String]) async -> ToolResult {
        if waitsForNews, queries.count <= Self.maxQueries {
            let limit = Self.hitsPerQuery(queries.count)
            let found = queries.filter { !$0.isEmpty }.flatMap { matches($0, limit: limit).map(\.0) }
            await settle(since: unseen.map(\.noted).max()) { found.contains { el in self.shown(el).map { self.doubt($0, el) != .none } ?? false } }
            if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        }
        return find(queries: queries)
    }

    // MARK: a hidden window (#487)

    private var isHidden: Bool { windowIsHidden?() ?? WindowCover.hides(target) }

    /// A press, click or key of this task may still have changed something that nobody could see.
    private var waitsForNews: Bool {
        unseen.removeAll { !$0.isIn(target) }
        return !unseen.isEmpty && isHidden
    }

    /// Why a reading may be old: the control itself was pressed, or something else was that may have changed it, as a
    /// click on its label does.
    private enum Doubt { case none, pressed, elsewhere }

    private func doubt(_ shown: Shown, _ el: AXUIElement) -> Doubt {
        guard waitsForNews else { return .none }
        let frame = axFrame(el)
        guard let own = unseen.last(where: { $0.isAt(nil, frame: frame, element: el) }) else {
            return shown.mayBeOld(since: nil) ? .elsewhere : .none
        }
        return shown.mayBeOld(since: own.was) ? .pressed : .none
    }

    /// Reads on while `old` holds, until about two seconds after `start` (nil: after now).
    private func settle(since start: Date? = nil, while old: () -> Bool) async {
        var elapsed = start.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
        for at in hiddenPollMs where at > elapsed {
            guard old(), !isStopped(), !Task.isCancelled else { return }
            try? await Task.sleep(nanoseconds: UInt64(at - elapsed) * 1_000_000)
            elapsed = at
        }
    }

    private func shown(_ el: AXUIElement, role: String? = nil) -> Shown? {
        if let readShown { return readShown(el) }
        return Shown.read(role: role ?? AX.string(el, kAXRoleAttribute), subrole: { AX.string(el, kAXSubroleAttribute) },
                          names: { [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { AX.string(el, $0) } },
                          value: { ActionVerifier.valueString(el) })
    }

    private static let maybeOld = ", but that may be old"
    private static let unlessChanged = ", unless an earlier click or key changed it"
    private func reading(_ shown: Shown, _ el: AXUIElement) -> String {
        switch doubt(shown, el) {
        case .none: return shown.words
        case .pressed: return "reads \(shown.words)\(Self.maybeOld)"
        case .elsewhere: return shown.words + Self.unlessChanged
        }
    }

    private static func withOldNote(_ lines: [String]) -> String {
        var notes: [String] = []
        if lines.contains(where: { $0.hasSuffix(maybeOld) }) {
            notes.append("“May be old”: the window is covered or off screen, and the press you made there may have changed it already. Don't press it again to make sure. \(leaveIt)")
        }
        if lines.contains(where: { $0.hasSuffix(unlessChanged) }) {
            notes.append("“Unless …”: the window is covered or off screen, so a change may not show yet. If you clicked this control or its label, or sent it a key, don't press it. Otherwise you can.")
        }
        return (lines + notes).joined(separator: "\n")
    }

    private static let leaveIt = "Go on with what doesn't depend on it, and tell the user what to check."
    /// Follows "Clicked once at …", "Pressed … once" and the like.
    static let unseenAdvice = "The result can't be seen: the window is covered or off screen, so a screenshot may show an old page. Don't do it again yet. Call find_on_screen with the control's name; it says whether a box is ticked and what a dropdown shows. If that doesn't tell you, leave it. \(leaveIt) The real mouse doesn't help here."
    /// On a page that can be seen: it may be slow, or it may really ignore the background.
    private static let lookThenMouse = "If that shows no change either, call ask_for_the_mouse with a one-line reason."

    /// After a scroll the remembered spots are somewhere else. What was pressed, and that something was, still counts.
    func forgetSpots() {
        for i in unseen.indices { unseen[i].point = nil; unseen[i].frame = nil }
    }

    private func noteUnseen(at point: CGPoint?, frame: CGRect? = nil, element: AXUIElement? = nil, was: Shown? = nil) {
        unseen.removeAll { !$0.isIn(target) || $0.point == nil && $0.element == nil || $0.isAt(point, frame: frame, element: element) }
        unseen.append(UnseenPress(point: point, frame: frame, element: element, was: was,
                                  window: target.cgWindowID, windowFrame: target.frameCG, title: target.title))
    }

    /// The next press at the spot of one whose result wasn't seen is held back once, with what the control shows now.
    /// Asking again goes through. Also for clicks with the mouse on loan, which don't know the control.
    func holdOnce(at p: CGPoint?, element: AXUIElement? = nil) async -> ToolResult? {
        let frame = element.flatMap { axFrame($0) }
        unseen.removeAll { !$0.isIn(target) }
        guard !unseen.isEmpty else { return nil }
        var el = element
        if el == nil, let p { el = TargetWindow.controlToPress(at: p, reading: pointReading ?? target.pointReading) }
        guard let last = unseen.last(where: { $0.isAt(p, frame: frame, element: el) }) else { return nil }
        if last.wasHeld {
            unseen.removeAll { $0.isAt(p, frame: frame, element: el) }
            return nil
        }
        let was = last.was
        func old() -> Bool { isHidden && (el.flatMap { shown($0) }?.mayBeOld(since: was) ?? false) }
        await settle(while: old)
        if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        let now = el.flatMap { shown($0) }, maybeOld = old()
        for i in unseen.indices where unseen[i].isAt(p, frame: frame, element: el) { unseen[i].wasHeld = true }
        logBatch("bg: press held state=\(now == nil ? "unread" : maybeOld ? "old" : "read")")
        let again = "If you do want a second press, ask for it again and it will be made."
        let start = "Not pressed yet: this was pressed before and the result couldn't be seen."
        guard let now else {
            return .text("\(start) I can't read what it shows either, so a second press may undo the first. \(Self.leaveIt) \(again)")
        }
        if maybeOld {
            return .text("\(start) It reads \(now.words)\(Self.maybeOld): the first press may have worked, and a second would undo it. Don't press it to make sure. \(Self.leaveIt) \(again)")
        }
        return .text("\(start) It is \(now.words) now. \(again)")
    }

    /// One debug line per search that ran: counts only, never query text, labels or ids (#324).
    private func logFind(queries: Int, hits: Int, empty: Int) {
        logBatch("bg: find q=\(queries) hits=\(hits) empty=\(empty)")
    }

    /// Walks the target window for elements whose text contains `query`, giving each hit the task's next new id.
    private func collectHits(_ query: String, limit: Int) -> [String] {
        var lines: [String] = []
        let found = matches(query, limit: limit)
        notePage(found.map(\.0))
        for (el, text, info) in found {
            let id = nextHitID
            nextHitID += 1
            hits[id] = Hit(element: el, found: info)
            lines.append("#\(id) \(text)" + (shown(el, role: info.role).map { ", " + reading($0, el) } ?? ""))
        }
        return lines
    }

    private func isInPage(_ el: AXUIElement) -> Bool {
        isOnPage?(el) ?? NumberField.isInPage(el, role: { AX.string($0, kAXRoleAttribute) }, parent: { AX.element($0, kAXParentAttribute) })
    }

    /// The page couldn't be read when the task began, but a find has a hit in it now: it is read like any other from
    /// here on (#487). Also noted before the verdict is in, which can take longer than a find waits for it.
    private func notePage(_ found: [AXUIElement]) {
        guard target.toolkit == .chromium, !target.pageFound, found.contains(where: isInPage) else { return }
        if target.axDegraded { logBatch("bg: page found after all, its accessibility counts again") }
        target.pageFound = true
    }

    /// The target window's elements whose text contains `query` (at most `limit`), each with its result text and the
    /// role and names it had.
    private func matches(_ query: String, limit: Int) -> [(AXUIElement, String, IrreversibleGuard.ElementInfo)] {
        if let matchOverride { return matchOverride(query, limit).prefix(limit).map { ($0.0, $0.1, readPressInfo?($0.0) ?? axInfo($0.0)) } }
        let q = query.lowercased()
        var found: [(AXUIElement, String, IrreversibleGuard.ElementInfo)] = []
        var stack: [AXUIElement] = [target.axWindow]
        var visited = 0
        while let el = stack.popLast(), visited < 3000, found.count < limit {
            visited += 1
            let title = AX.string(el, kAXTitleAttribute), desc = AX.string(el, kAXDescriptionAttribute)
            let value = AX.string(el, kAXValueAttribute), domID = AX.string(el, "AXDOMIdentifier")
            let texts = [title, desc, value, AX.string(el, kAXPlaceholderValueAttribute), domID]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if let t = texts.first(where: { $0.lowercased().contains(q) }), let frame = axFrame(el), frame.width > 0, frame.height > 0,
               desc != "Address and search bar" {   // Chrome's omnibox is the first text field in the tree; never the page's
                let center = CGPoint(x: frame.midX, y: frame.midY)
                let (x, y) = space.model(fromCG: center)
                let axRole = AX.string(el, kAXRoleAttribute)
                let role = (axRole ?? "").replacingOccurrences(of: "AX", with: "")
                let pressable = axActions(el).contains(kAXPressAction)
                var info = IrreversibleGuard.ElementInfo(role: axRole, title: title, description: desc, domID: domID, value: value)
                Self.readMenuPlace(el, into: &info)
                found.append((el, "\(role) “\(t.prefix(60))” center=[\(x), \(y)] size=\(Int(frame.width))x\(Int(frame.height))\(Self.hitState(role: axRole, pressable: pressable, enabled: { Self.isEnabled(el) }))\(space.contains(cg: center) ? "" : " (off the visible window)")",
                              info))
            }
            for k in AX.children(el).reversed() { stack.append(k) }
        }
        return found
    }

    /// What a find says about whether the control can be pressed. `enabled` is only read for one that could be.
    static func hitState(role: String?, pressable: Bool, enabled: () -> Bool?) -> String {
        let greyedOut = (pressable || TargetWindow.pressRoles.contains(role ?? "")) && enabled() == false
        return (pressable ? " pressable" : "") + (greyedOut ? " greyed out" : "")
    }

    /// Tests plant find results without an Accessibility tree.
    func setHitsForTesting(_ planted: [Int: AXUIElement]) { hits = planted.mapValues { Hit(element: $0, found: nil) } }

    static let maxSteps = 12

    private enum BatchStep {
        case press(Int), type(String, into: Int), choose(String, in: Int), key(String)
        var ids: [Int] {
            switch self { case .press(let id), .type(_, let id), .choose(_, let id): return [id]; case .key: return [] }
        }
        /// The step's kind for the batch log line: never its label, text or id.
        var kind: String {
            switch self { case .press: return "press"; case .type: return "type"; case .choose: return "choose"; case .key: return "key" }
        }
    }

    /// One step's end inside a batch: go on only after a verified step, or a key that changed nothing (carriedOn,
    /// noted in the step's line). A stop carries its kind for the log line.
    private enum StepEnd { case verified, carriedOn(String), stop(String, kind: String), refused(String), waiting, stopped }

    /// do_steps: 1-12 press / type-into / choose-in / key steps by #id from this task's finds. Every id is checked before step 1.
    /// Steps run in order with the single-step rungs and verifier; the batch stops at the first step that isn't
    /// verified, except that a key with no visible effect is noted and the batch goes on (#381). The guard runs per
    /// step like click_element: forbidden stops with the usual refusal, and a confirm-class press goes through the
    /// same approval (pressed when asking first is off, asked for when on; a decline or cancel stops the batch).
    /// The person's input is waited for before every step. Exactly one look is taken at the end, finished or stopped.
    func doSteps(_ steps: [[String: Any]]) async -> ToolResult {
        let rejected = { [logBatch] in logBatch("bg: do_steps n=\(steps.count) ran=0 end=rejected") }
        guard (1...Self.maxSteps).contains(steps.count) else {
            rejected()
            return .text("Not done: do_steps takes 1 to \(Self.maxSteps) steps; got \(steps.count). Nothing was done.", isError: true)
        }
        var parsed: [BatchStep] = []
        for (i, s) in steps.enumerated() {
            if s.count == 1, let id = (s["press"] as? NSNumber)?.intValue { parsed.append(.press(id)) }
            else if s.count == 2, let text = s["type"] as? String, let id = (s["into"] as? NSNumber)?.intValue { parsed.append(.type(text, into: id)) }
            else if s.count == 2, let name = s["choose"] as? String, let id = (s["in"] as? NSNumber)?.intValue { parsed.append(.choose(name, in: id)) }
            else if s.count == 1, let combo = s["key"] as? String { parsed.append(.key(combo)) }
            else {
                rejected()
                return .text("Not done: step \(i + 1) must be {\"press\": id}, {\"type\": text, \"into\": id}, {\"choose\": option, \"in\": id} or {\"key\": combo}. Nothing was done.", isError: true)
            }
        }
        if let stale = parsed.flatMap(\.ids).first(where: { hits[$0] == nil }) {
            rejected()
            return .text("Not done: no element #\(stale). \(Self.unknownIDAdvice) Nothing was done.", isError: true)
        }
        await settleLateList()
        if let gone = refreshTarget() { logBatch("bg: do_steps n=\(parsed.count) ran=0 end=no_target"); return gone }
        let started = target      // which process and window the ids belong to; its title and frame may change
        var lines: [String] = []
        var isError = false
        var ran = 0
        var endKind = "done"
        for (i, step) in parsed.enumerated() {
            let n = i + 1
            if isStopped() || Task.isCancelled { lines.append("\(n). Stopped."); isError = true; ran = n; endKind = "stopped at=\(step.kind)"; break }
            // A choose step has its own, longer wait: the two must not add up.
            if case .choose = step {} else if await !clear() { lines.append("\(n). \(Self.waitingLine)"); ran = n; endKind = "waiting at=\(step.kind)"; break }
            ran = n
            // The ids and keys of these steps were meant for the sheet.
            if sheetClosed { lines.append("\(n). not done: the sheet closed"); endKind = "sheet_closed at=\(step.kind)"; break }
            let end = await runBatchStep(step, started: started)
            switch end {
            case .verified: lines.append("\(n). done (\(describe(step)))"); continue
            case .carriedOn(let note): lines.append("\(n). \(note)"); continue
            case .stop(let why, let kind): lines.append("\(n). stopped: \(why)"); endKind = "stop:\(kind) at=\(step.kind)"
            case .refused(let why): lines.append("\(n). not done: \(why)"); isError = true; endKind = "refused at=\(step.kind)"
            case .waiting: lines.append("\(n). \(Self.waitingLine)"); endKind = "waiting at=\(step.kind)"
            case .stopped: lines.append("\(n). Stopped."); isError = true; endKind = "stopped at=\(step.kind)"
            }
            break
        }
        logBatch("bg: do_steps n=\(parsed.count) ran=\(ran) end=\(endKind)")
        if ran < parsed.count, !lines.isEmpty {
            for j in ran..<parsed.count { lines.append("\(j + 1). not run (\(describe(parsed[j])))") }
        }
        if sheetClosed { return .text(lines.joined(separator: "\n"), isError: isError) }   // nothing left to look at
        let look: ToolResult
        if let finalLook { look = await finalLook() } else { look = await screenshot() }
        let text = lines.joined(separator: "\n")
        if let blocks = look.content as? [[String: Any]] {
            return ToolResult(content: [["type": "text", "text": text]] + blocks, isError: isError)
        }
        let lookText = look.content as? String ?? ""
        return .text(lookText.isEmpty ? text : text + "\n" + lookText, isError: isError)
    }

    private func describe(_ step: BatchStep) -> String {
        switch step {
        case .press(let id): return "press #\(id)"
        case .type(let text, let id): return "type \(text.count) characters into #\(id)"
        case .choose(_, let id): return "choose in #\(id)"
        case .key(let combo): return "key \(combo)"
        }
    }

    private static let waitingLine = "waiting for you: the user is typing or holding the mouse, so it was not done"

    private func runBatchStep(_ item: BatchStep, started: TargetWindow) async -> StepEnd {
        var verdict: Verdict?
        let record: (Verdict) -> Void = { verdict = $0 }
        func end(_ result: ToolResult?) -> StepEnd {
            if isStopped() || Task.isCancelled { return .stopped }
            switch verdict {
            case .confirmed?: return .verified
            case .unverifiable(let why)?:
                let hidden = verdict.map(ActionVerifier.isHidden) ?? false
                return .stop("not verified (\(why)); \(hidden ? "check with find_on_screen, which says whether a box is ticked and what a dropdown shows. The picture may be old. Don't do this step again to make sure" : "look before going on")", kind: "not_verified")
            case .noEffect(let why)?: return .stop("no effect (\(why))", kind: "no_effect")
            case nil:
                let text = (result?.content as? String) ?? "not done"
                return result?.isError == true ? .refused(text) : .stop(text, kind: "other")
            }
        }
        switch item {
        case .press(let id):
            guard let hit = hits[id] else { return .stop("no element #\(id)", kind: "other") }
            let el = hit.element
            step += 1
            peek?.step = step
            let info = readPressInfo?(el) ?? axInfo(el)
            if let reason = pressRefusal?(info) { return .refused(reason) }
            // press() runs the guard: forbidden is refused, a confirm-class press goes through requestApproval exactly
            // as click_element's does, and a decline, cancel or timeout comes back as a refusal that ends the batch.
            if let held = await holdOnce(at: nil, element: el) { return .stop(held.content as? String ?? "held", kind: "held") }
            caption("Pressing “\(plainName(info))”")
            if let frame = axFrame(el) { updateGhost(at: CGPoint(x: frame.midX, y: frame.midY)) }
            var state: Shown?
            let r = await press(el, info: info, found: hit.found, batch: BatchPress(started: started, found: hit.found), then: { nil }, verdict: record, became: { state = $0 })
            if case .confirmed? = verdict, let state, !isStopped(), !Task.isCancelled { return .carriedOn("done (\(describe(item))), now \(state.words)") }
            return end(r)
        case .type(let text, let id):
            guard let el = hits[id]?.element else { return .stop("no element #\(id)", kind: "other") }
            let info = readPressInfo?(el) ?? axInfo(el)
            guard Self.takesTypedText(info) else {
                if info.role == WebDropdown<AXUIElement>.role {
                    return .stop("#\(id) is a dropdown, not a text field. On a web page use a choose step with the option's exact name", kind: "not_text")
                }
                return .stop(info.role == NumberField.role ? "#\(id) \(Self.stepperAdvice)" : "#\(id) is not a text field", kind: "not_text")
            }
            let f = await focus(el, info: info, verdict: record)
            if case .confirmed? = verdict {} else { return end(f) }
            verdict = nil
            let r = await type(text, verdict: record)
            // What was in a number field before goes into the step's line: the batch shows no other text of a done step.
            if info.isWebNumberField, case .confirmed? = verdict, !isStopped(), !Task.isCancelled, let said = r.content as? String { return .carriedOn(said) }
            return end(r)
        case .choose(let name, let id):
            guard let hit = hits[id] else { return .stop("no element #\(id)", kind: "other") }
            return await choose(name, in: hit, id: id, started: started)
        case .key(let combo):
            let r = await key(combo, times: 1, hold: nil, batch: BatchPress(started: started, found: nil), verdict: record)
            // A key often has nothing to change (End with the caret already at the end): say so and go on.
            if case .noEffect? = verdict, !isStopped(), !Task.isCancelled { return .carriedOn("key \(combo) changed nothing, carried on") }
            return end(r)
        }
    }

    // MARK: a web page's dropdown (#483)

    /// How long the person must have left keyboard and mouse buttons alone, and how long Noteling waits for that.
    static let chooseIdle: TimeInterval = 5
    static let chooseWait: TimeInterval = 30

    private var idleSeconds: TimeInterval {
        if let personIdle { return personIdle() }
        guard let monitor, !monitor.paused else { return 0 }
        return PersonInput.live.idle(watchedSince: monitor.watchedSince, seen: monitor.lastPersonInput)
    }

    private func waitForIdle() async -> Bool {
        let end = idleNow().addingTimeInterval(Self.chooseWait)
        var said = false
        while idleSeconds < Self.chooseIdle {
            if isStopped() || Task.isCancelled || sheetClosed || idleNow() >= end { return false }
            if !said { said = true; caption("Waiting for you to pause…") }
            await idlePause()
        }
        return true
    }

    private func choose(_ name: String, in hit: Hit, id: Int, started: TargetWindow) async -> StepEnd {
        step += 1
        peek?.step = step
        if let end = chooseRefusal(name, in: hit, id: id, started: started) { return end }
        let free = await waitForIdle()
        if isStopped() || Task.isCancelled { return .stopped }
        if sheetClosed { return .stop("the sheet closed", kind: "sheet_closed") }
        guard free else { return .waiting }
        // The page may have changed during the wait.
        if let gone = refreshTarget() { return .refused(gone.content as? String ?? "The target window closed.") }
        if let end = chooseRefusal(name, in: hit, id: id, started: started) { return end }
        let el = hit.element, info = readPressInfo?(el) ?? axInfo(el)
        caption("Choosing “\(name.prefix(40))”")
        if let frame = axFrame(el) { updateGhost(at: CGPoint(x: frame.midX, y: frame.midY)) }
        let clicks = webDropdown == nil ? WindowClicks(in: target.cgWindowID) : nil
        var list = webDropdown ?? .live(pid: target.pid, shows: { [unowned self] in shownNow(el, info) },
                                        personCameSince: { [unowned self] in idleSeconds < Date().timeIntervalSince($0) },
                                        isStopped: { [unowned self] in isStopped() || Task.isCancelled || sheetClosed })
        // Reading the page takes a moment: nothing is opened if the person came back during it.
        guard idleSeconds >= Self.chooseIdle else { clicks?.end(); return .waiting }
        if let clicks { list.personClicked = { clicks.clicked } }
        var late = false
        list.mayOpenLate = { late = true }
        var escaped = false
        list.escape = { [escape = list.escape] in escaped = true; escape() }
        lastSent = Date()
        let outcome = await list.choose(name, in: el)
        logBatch("bg: rung=ax.choose \(outcome.logged) escape=\(escaped ? "yes" : "no")")
        if late { watchLateList(list, el, clicks) } else { clicks?.end() }
        let what = "“\(name)”", old = info.value.map { " (it showed “\($0)” before)" } ?? ""
        let lost = " The user pressed a key or a mouse button meanwhile; a key may be lost. Tell them."
        func nothing(_ why: String, _ kind: String) -> StepEnd { .stop("nothing was chosen in #\(id): \(why)", kind: kind) }
        switch outcome {
        case .chosen(let came):
            onConfirmed?()
            return .carriedOn("done: #\(id) now shows \(what)\(old).\(came ? lost : "")")
        case .notOpened: return nothing("the list didn't open within \(Int(WebDropdown<AXUIElement>.openLimit)) seconds; the page may be busy or covered by another window. Leave this dropdown to the user", "not_opened")
        case .personClicked: return nothing("the user clicked in that window while the list was opening, so the list was left to them", "person")
        case .unreadable: return nothing("the list couldn't be read", "unreadable")
        case .notThere: return nothing("the list has no option named exactly \(what)", "no_option")
        case .twice: return nothing("the list has more than one option named \(what)", "twice")
        case .greyedOut: return nothing("\(what) is greyed out", "greyed_out")
        case .closed: return nothing("the list closed before the option could be pressed", "closed")
        case .personCame: return nothing("the user pressed a key or a mouse button while the list was open, so it was closed. A key may be lost; tell them", "person")
        case .stopped: return .stopped
        case .stillOpen(let pressed): return .stop("the list of #\(id) may still be open\(pressed ? ", and \(what) was pressed" : "; nothing was chosen"). Look at the window", kind: "still_open")
        case .unclear(let shows, let came):
            let now = shows.map { "#\(id) now shows “\($0)”, not \(what)" } ?? "it isn't clear what #\(id) shows now"
            return .stop("\(what) was pressed, but \(now)\(old). Look at the page; don't choose it again.\(came ? lost : "")", kind: "not_verified")
        }
    }

    private func watchLateList(_ list: WebDropdown<AXUIElement>, _ el: AXUIElement, _ clicks: WindowClicks?) {
        let letGo = holdPageTrees?(target.pid)
        LateList.watch(LateList(isOpen: { list.isOpen(el) }, escape: list.escape, personClicked: list.personClicked, now: list.now, pause: list.pause,
                                log: { [logBatch] in logBatch("bg: \($0)") }), app: target.pid) {
            clicks?.end()
            letGo?()
        }
    }

    /// Tools that send the app nothing, so a list that may still open doesn't hold them up.
    private static let sendsNothing: Set<String> = ["screenshot", "zoom", "mouse_move", "cursor_position", "wait"]

    /// Whatever goes to this app next would land in a list that opens late.
    func settleLateList() async { await LateList.settle(app: target.pid, isStopped: { isStopped() || Task.isCancelled }) }

    /// Why nothing is opened, or that the option is chosen already; nil when the list may be opened.
    private func chooseRefusal(_ name: String, in hit: Hit, id: Int, started: TargetWindow) -> StepEnd? {
        let el = hit.element, info = readPressInfo?(el) ?? axInfo(el)
        guard windowMismatch(started) == nil else { return .stop("the window changed; look before going on", kind: "window") }
        if let found = hit.found, Self.changedSinceFound(info, found) != nil {
            return .stop("#\(id) is no longer the control that was found. Look again and call find_on_screen", kind: "changed")
        }
        // Measured in Chrome only. Elsewhere a list could open and stay open.
        guard info.role == WebDropdown<AXUIElement>.role, readsAsMeasuredChrome,
              isInPage(el) else {
            return .stop("#\(id) isn't a dropdown on a web page in Chrome that I can choose in", kind: "not_dropdown")
        }
        if let reason = pressRefusal?(info) { return .refused(reason) }
        var named = info
        named.value = nil   // what it shows now is neither its name nor the wanted option
        for asked in [named, IrreversibleGuard.ElementInfo(title: name)] where classify(asked, el) != .safe {
            let why = "choosing “\(name)” in \(Self.quoted(info.label)), which may not be undone"
            _ = refuse(TaskHandback.refusal(forbidden: why), why)
            return .refused("\(why). That is the user's to do")
        }
        if let no = notPressable(el, info, name: info.label) { return .stop(no.content as? String ?? "it can't be pressed", kind: "not_pressable") }
        return info.value == name ? .carriedOn("#\(id) already shows “\(name)”; nothing was done") : nil
    }

    /// What the dropdown shows now, from the page as it is now: the page may have redrawn it.
    private func shownNow(_ el: AXUIElement, _ info: IrreversibleGuard.ElementInfo) -> String? {
        WebDropdown<AXUIElement>.current(of: el, under: target.axWindow, children: AX.children, isDropdown: { AX.string($0, kAXRoleAttribute) == info.role },
                                         fits: { let now = axInfo($0); return now.label == info.label && now.domID == info.domID }, same: { CFEqual($0, $1) })
            .flatMap { AX.string($0, kAXValueAttribute) }
    }

    static let unknownIDAdvice = "Call find_on_screen again; ids last until the window moves or another window is chosen."

    func clickElement(id: Int) async -> ToolResult {
        guard let hit = hits[id] else { return .text("No element #\(id). \(Self.unknownIDAdvice)", isError: true) }
        await settleLateList()
        if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        if let gone = refreshTarget() { return gone }
        return await pressElement(hit.element, found: hit.found)
    }

    /// `found`: the control as the find read it, to name one that is no longer there.
    func pressElement(_ el: AXUIElement, found: IrreversibleGuard.ElementInfo? = nil) async -> ToolResult {
        step += 1
        peek?.step = step
        let info = readPressInfo?(el) ?? axInfo(el)
        if let held = await holdOnce(at: nil, element: el) { return held }
        caption("Pressing “\(plainName(info))”")
        if let frame = axFrame(el) { updateGhost(at: CGPoint(x: frame.midX, y: frame.midY)) }
        let noReaction = Self.needsForeground("“\(info.label)” did not react to being pressed")
        return await press(el, info: info, found: found, then: { noReaction }) ?? noReaction
    }

    // MARK: click

    private func click(_ name: String, _ input: [String: Any]) async -> ToolResult {
        let count = name == "double_click" ? 2 : name == "triple_click" ? 3 : 1
        let cg = input["coordinate"] == nil ? ghostCG : cgPoint(input["coordinate"])
        guard let cg else { return .text("Invalid coordinate.", isError: true) }
        if let stale = await staleViewport(at: cg) { return stale }
        if sheetClosed { return Self.sheetClosedFirst }
        guard space.contains(cg: cg) else { return .text("That point is outside the window I'm working in. Take a screenshot; coordinates are pixels of the window capture.", isError: true) }
        if let held = await holdOnce(at: cg) { return held }
        updateGhost(at: cg)
        let (mx, my) = space.model(fromCG: cg)
        let flags = ComputerController.flags(input["text"] as? String)
        if count == 1, flags.isEmpty {
            // Rung A: a text field wants focus, a control wants a press.
            let point = pointReading ?? target.pointReading
            if let el = point.hit(cg) {
                let info = readPressInfo?(el) ?? axInfo(el)
                if Self.takesTypedText(info) {
                    caption("Clicking into the \(plainName(info))")
                    if let r = await focus(el, info: info) { return r }
                }
            }
            if let el = TargetWindow.controlToPress(at: cg, reading: point) {
                let info = readPressInfo?(el) ?? axInfo(el)
                caption("Pressing “\(plainName(info))”")
                let r = await press(el, info: info, then: { nil as ToolResult? })
                if let r { return r }
            }
        }
        caption("Clicking at \(mx), \(my)")
        if let r = await coordinateClick(at: cg, count: count, flags: flags) { return r }
        return Self.needsForeground(count == 1 ? "nothing pressable at [\(mx), \(my)]" : "a \(count == 2 ? "double" : "triple") click")
    }

    /// Rung S: the SkyLight coordinate click. Nil when the rung is unavailable or provably did nothing. The readiness
    /// check runs here when it hasn't yet: at the start of a job it is deferred while Noteling itself is active, and
    /// by the time a click is wanted the person has usually moved on.
    private func coordinateClick(at cg: CGPoint, count: Int, flags: CGEventFlags) async -> ToolResult? {
        guard preciseClicks, !target.sharedWithHuman else { return nil }
        if postPointClick == nil {
            if SkyLightClick.shared.state == .untested { _ = await SkyLightClick.shared.prepare(flagOn: true) }
            guard SkyLightClick.shared.state == .ready else { return nil }
        }
        guard await clear() else { return busyResult }
        let before = await snapshot(element: nil, cropAroundCG: cg)
        // Waiting for the person to pause can take half a minute, and they may press Stop in it.
        if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        if sheetClosed { return Self.sheetClosedFirst }
        if let refused = pointRefusal(at: cg) { return refused }
        let control = TargetWindow.controlToPress(at: cg, reading: pointReading ?? target.pointReading), was = control.flatMap { shown($0) }
        lastSent = Date()
        let ok: Bool
        if let postPointClick { postPointClick(cg); ok = true }
        else { ok = await SkyLightClick.shared.click(target: target, globalCG: cg, local: space.local(fromCG: cg), button: .left, count: count, flags: flags) }
        ghost?.pulse(count: count)
        peek?.pulse += count
        let v = await verify(before: before, element: nil, cropAroundCG: cg, expecting: .anyChange, counts: true)
        Log.info("bg: rung=skylight ok=\(ok) \(v)")
        let (mx, my) = space.model(fromCG: cg), clicked = "Clicked \(count == 1 ? "once" : count == 2 ? "twice" : "three times") at [\(mx), \(my)]"
        if ActionVerifier.isUnseen(v) {
            // Only a real control is remembered: a group that can be pressed holds many.
            let isControl = control.flatMap { (pointReading ?? target.pointReading).role($0) }.map(TargetWindow.pressRoles.contains) ?? false
            noteUnseen(at: cg, element: isControl ? control : nil, was: was)
            return .text("\(clicked). \(Self.unseenAdvice)")
        }
        switch v {
        case .confirmed: return .text("OK")
        case .unverifiable(let why) where ActionVerifier.isHidden(v): return .text("OK — clicked; \(why).")
        case .unverifiable(let why): return .text("OK — clicked; no change seen yet (\(why)). Screenshot to check.")
        case .noEffect:
            guard ok, target.toolkit == .chromium || target.toolkit == .electron else { return nil }
            return .text("\(clicked); nothing changed within 0.4 s. Take a screenshot before clicking again. \(Self.lookThenMouse)")
        }
    }

    /// Why a click at this point isn't sent, by the mouse loan's rules; nil when it may be. Read right before the click: a
    /// double click or one with a modifier key never looked for a control, and one can have come up since a single click
    /// did. A point that can't be read takes the click: a page drawn on a canvas and an app without controls have nothing to read.
    private func pointRefusal(at cg: CGPoint) -> ToolResult? {
        let reading = pointReading ?? target.pointReading
        guard let hit = reading.hit(cg), let el = TargetWindow.controlToPress(from: hit, reading: reading) else { return nil }
        let info = readPressInfo?(el) ?? axInfo(el)
        let hitInfo = CFEqual(el, hit) ? nil : readPressInfo?(hit) ?? axInfo(hit)
        let inner = hitInfo.flatMap { ["AXStaticText", "AXImage"].contains($0.role ?? "") ? $0 : nil }
        let at = IrreversibleGuard.PointPress.control(info, inSheet: isInSheet(el), inner: inner)
        func why(asking: Bool) -> String? {
            IrreversibleGuard.foregroundClickRefusal(at, asksFirst: asking, declared: declaredIrreversible, warningNoteLabels: warningNoteLabels)
        }
        if let never = why(asking: false) {
            logBatch("bg: not clicked at the point check=forbidden")
            return refuse(TaskHandback.refusal(forbidden: never), "Not done: \(never). Noteling never does that in the background.")
        }
        guard asksFirst, let guarded = why(asking: true) else { return nil }
        logBatch("bg: not clicked at the point check=needs_approval")
        // Not an error: that would end every later click, and the press it points to can still be asked about.
        return .text("Not clicked: \(guarded). Call find_on_screen and press it with click_element, so the user can be asked.")
    }

    /// Rung A press with the irreversible guard and verification. `then` supplies the fall-through result (nil = try the next rung).
    private func press(_ el: AXUIElement, info first: IrreversibleGuard.ElementInfo, found: IrreversibleGuard.ElementInfo? = nil,
                       batch: BatchPress? = nil, then fallback: () -> ToolResult?,
                       verdict report: ((Verdict) -> Void)? = nil, became: ((Shown) -> Void)? = nil) async -> ToolResult? {
        var info = first
        if let reason = pressRefusal?(info) { return .text(reason, isError: true) }
        var renamed: ToolResult?
        let wait = await waitUntilActive(el, info)
        if wait == .becameActive {
            // The page redrew it while we waited, and a greyed-out "Next" can come back as "Place order". Everything
            // below decides from what it is now.
            info = readPressInfo?(el) ?? axInfo(el)
            if let reason = pressRefusal?(info) { return .text(reason, isError: true) }
            renamed = Self.renamedWhileWaiting(from: first, to: info)
        }
        if isStopped() || Task.isCancelled { return .text("Stopped before pressing the control.", isError: true) }
        let name = info.label.isEmpty ? found?.label ?? "" : info.label
        let permission = await guardPress(el, info: info, name: name, batch: batch, after: wait)
        if let blocked = permission.blocked { return blocked }
        if let renamed, permission.approval?.asked != true { return renamed }
        ghost?.highlight(rectCG: axFrame(el), label: info.label.isEmpty ? nil : String(info.label.prefix(40)))
        defer { ghost?.highlight(rectCG: nil, label: nil) }
        let point = axFrame(el).map { CGPoint(x: $0.midX, y: $0.midY) }
        let before: AXSnapshot
        if let capturePressState { before = await capturePressState(el) }
        else { before = await snapshot(element: el, cropAroundCG: point) }
        guard !isStopped(), !Task.isCancelled else { return .text("Stopped before pressing the control.", isError: true) }
        // Capturing is asynchronous too. Check again immediately before AXPress, with no suspension between
        // validation and the action, so a target switch or changed control cannot inherit the human's answer.
        if let approval = permission.approval {
            if let refused = lateRefusal(approval, element: el, at: "press") { return refused }
        } else if let refused = notPressable(el, info, name: name) { return refused }
        let late = readPressInfo?(el) ?? axInfo(el)
        if let reason = pressRefusal?(late) {
            if let approval = permission.approval { logApprovedRefusal(approval, at: "press", check: "press_refusal") }
            return .text(reason, isError: true)
        }
        // A menu can redraw or close during the capture: the item must still be one that may be pressed (#431).
        if info.role == "AXMenuItem", late.role != info.role || classify(late, el) != .safe {
            return .text("Not pressed: the menu changed before “\(info.label)” could be pressed. Look at the window again before pressing it.", isError: true)
        }
        // Nor may a harmless control that turned into a guarded one during the capture be pressed: nobody said yes to it.
        if permission.approval == nil, classify(late, el) != .safe {
            logBatch("bg: not pressed state=changed")
            return Self.changedBeforePress(from: name, to: late.label)
        }
        if sheetClosed { return Self.sheetClosedFirst }
        let was = shown(el, role: late.role)
        lastSent = Date()
        performPress(el)
        ghost?.pulse(count: 1)
        peek?.pulse += 1
        let v = await verify(before: before, element: el, cropAroundCG: point, expecting: .anyChange, counts: true,
                             focusAloneIsUnclear: readsAsMeasuredChrome && !Self.takesTypedText(late), press: !Self.takesTypedText(late),
                             ticks: Shown.tickRoles.contains(late.role ?? ""))
        Log.info("bg: rung=ax.press “\(info.label.prefix(40))” \(v)")
        report?(v)
        if ActionVerifier.isUnseen(v) { noteUnseen(at: point, frame: axFrame(el), element: el, was: was) }
        let now = was == nil ? nil : shown(el, role: late.role), changed = now == was ? nil : now
        if let changed { became?(changed) }
        let state = changed.map { "; it is now \($0.words)" } ?? ""
        if let approval = permission.approval { return Self.guardedPressResult(info.label, asked: approval.asked, v) }
        switch v {
        case .confirmed: return .text("OK — pressed “\(info.label)”\(state)")
        case .unverifiable where ActionVerifier.isUnseen(v): return .text("Pressed \(Self.quoted(info.label)) once. \(Self.unseenAdvice)")
        case .unverifiable(let why) where ActionVerifier.isHidden(v): return .text("OK — pressed “\(info.label)”\(state) (\(why)).")
        case .unverifiable(ActionVerifier.onlyFocusMoved):
            return .text("Only the focus moved to \(Self.quoted(info.label)); I saw nothing else change. Take a screenshot before pressing it again.")
        case .unverifiable(ActionVerifier.onlyFocusNoPicture):
            return .text("Pressed \(Self.quoted(info.label)) and the focus moved to it, but there was no picture to check for anything else. Take a screenshot before pressing it again.")
        case .unverifiable(let why) where changed != nil: return .text("OK — pressed “\(info.label)”\(state) (\(why)). Screenshot to check.")
        case .unverifiable(let why): return .text("OK — pressed “\(info.label)”; no change seen yet (\(why)). Screenshot to check.")
        case .noEffect:
            // The press already reaches such a page as a full click, so a second click at the point could submit twice.
            if target.toolkit == .chromium, TargetWindow.pressRoles.contains(late.role ?? "") {
                return .text("Pressed \(Self.quoted(info.label)); I saw nothing change. Take a screenshot before pressing it again. \(Self.lookThenMouse)")
            }
            return fallback()
        }
    }

    /// The windows the press results were measured in: Chrome with its page readable. Safari, Electron and native apps weren't.
    private var readsAsMeasuredChrome: Bool { target.toolkit == .chromium && !target.pageUnreadable }

    /// Said to the model when a guarded action went ahead with asking first off, so it can't tell the person they approved it.
    static let notAskedNote = "The user was not asked, because asking first is turned off in Settings. Don't say they approved it."

    /// What the model reads after the one press of a guarded control, by AXPress or by a key (#427).
    /// `insteadOfReturn`: the model asked for Return, and the sheet's default button was pressed instead (#449).
    private static func guardedPressResult(_ label: String, asked: Bool, _ v: Verdict, insteadOfReturn: Bool = false) -> ToolResult {
        let how = insteadOfReturn ? "Noteling pressed “\(label)” instead of sending Return. " : ""
        guard asked else {
            let pressed = "\(how)“\(label)” was pressed once without asking."
            switch v {
            case .confirmed(let evidence):
                return .text("\(pressed) \(notAskedNote) OK — verified a change: \(evidence).")
            case .unverifiable(let why):
                return .text("\(pressed) \(notAskedNote) Its outcome is not fully verified (\(why)). Inspect the window to check the result; do not press again.")
            case .noEffect:
                return .text("\(pressed) \(notAskedNote) No change was detected. Inspect the window before deciding what to do next; do not press again.")
            }
        }
        let approved = "\(how)The user approved pressing this exact control, “\(label)”, once in the background task screen. That approval was consumed by this press."
        switch v {
        case .confirmed(let evidence):
            return .text("\(approved) OK — pressed once and verified a change: \(evidence).")
        case .unverifiable(let why):
            return .text("\(approved) One approved press was attempted, but its outcome is not fully verified (\(why)). Inspect the window to check the result; do not press again using this approval.")
        case .noEffect:
            return .text("\(approved) One approved press was attempted, but no change was detected. Inspect the window before deciding what to do next; do not press again using this approval.")
        }
    }

    /// Rung A for text fields: give the field keyboard focus. Nil when it did not take.
    private func focus(_ el: AXUIElement, info: IrreversibleGuard.ElementInfo, verdict report: ((Verdict) -> Void)? = nil) async -> ToolResult? {
        if case .forbidden(let why) = IrreversibleGuard.classifyType(into: info) {
            return refuse(TaskHandback.refusal(forbidden: why), "Not done: \(why).")
        }
        let before = await snapshot(element: el, cropAroundCG: nil)
        axSet(el, kAXFocusedAttribute, kCFBooleanTrue)
        ghost?.underline(rectCG: axFrame(el))
        let v = await verify(before: before, element: el, cropAroundCG: nil, expecting: .focusOn)
        Log.info("bg: rung=ax.focus “\(info.label.prefix(40))” \(v)")
        report?(v)
        switch v {
        case .confirmed: return .text("OK — the \(plainName(info)) has keyboard focus; type to fill it")
        case .unverifiable: return .text("OK — asked the \(plainName(info)) for focus; type to fill it and screenshot to check")
        case .noEffect: return nil
        }
    }

    /// Every no, a guard's or the person's: noted for the task's card, and marked so that a client doesn't take it for a failure.
    private func refuse(_ refusal: TaskRefusal, _ message: String) -> ToolResult {
        onRefused?(refusal)
        return .refusal(message)
    }

    // MARK: type / keys

    private func type(_ text: String, verdict report: ((Verdict) -> Void)? = nil) async -> ToolResult {
        caption("Typing “\(text.prefix(40))\(text.count > 40 ? "…" : "")”")
        guard let focus = typingFocus(), focus.belongsToTarget, let role = focus.info.role else { return typingNeedsFocus }
        guard Self.takesTypedText(focus.info) else {
            return role == NumberField.role ? .text("Not done: “\(plainName(focus.info))” \(Self.stepperAdvice) No text was entered.") : typingNeedsFocus
        }
        let field = focus.element
        let info = focus.info
        if case .forbidden(let why) = IrreversibleGuard.classifyType(into: info) {
            return refuse(TaskHandback.refusal(forbidden: why), "Not done: \(why). Noteling never types there.")
        }
        if info.isWebNumberField { return await typeNumber(text, focus, verdict: report) }
        // #333: posted keys turn "\n" into Return, which can send a filled composer. A text area takes the newlines
        // through the Accessibility insert below instead (no key is posted); any other field refuses before typing.
        var keysMaySend = false
        if case .forbidden(let why) = IrreversibleGuard.classifyTypedReturn(text, into: info, inSheetOrDialog: returnAnswersDialog("Return", focus)) {
            guard role == "AXTextArea" else {
                return refuse(TaskHandback.refusal(forbidden: why), IrreversibleGuard.composerReturnMessage(why))
            }
            keysMaySend = true
        }
        if !keysMaySend, let refused = typedDefaultPressRefusal(text) { return refused }
        // #449: a new line or a tab sent as a key can close the sheet or leave the field. The Accessibility insert below can't.
        let inSheet = targetIsSheet
        let onlyInsert = keysMaySend || inSheet && text.contains { $0.isNewline || $0 == "\t" }
        ghost?.underline(rectCG: axFrame(field))
        let expecting = ActionVerifier.Expectation.valueContains(String(text.prefix(24)))
        var inputWasPosted = false
        // Rung B first: real keystrokes land at the caret. Not when the human shares the app (keys go to the app's main
        // window, which may be theirs) or the window is minimized (keys are dropped).
        if !onlyInsert, !target.sharedWithHuman, !target.isMinimized, await keysRefusal(sheet: inSheet ? target.axWindow : nil) == nil {
            guard await clear() else { return busyResult }
            if target.toolkit == .chromium || target.toolkit == .electron { axSet(field, kAXFocusedAttribute, kCFBooleanTrue) }
            let before = await typingSnapshot(field)
            guard !isStopped(), !Task.isCancelled else { return .text("Stopped.", isError: true) }
            guard typingFocusStillMatches(focus) else { return typingNeedsFocus }
            if let refused = typedDefaultPressRefusal(text) { return refused }
            switch await postText(text, inSheet: inSheet) {
            case .ended(let result): return result
            case .posted: inputWasPosted = true
            case .nothingPosted: break
            }
            if inputWasPosted {
                let v = await verify(before: before, element: field, cropAroundCG: nil, expecting: expecting, counts: true)
                Log.info("bg: rung=pid.keys \(v)")
                report?(v)
                switch v {
                case .confirmed: return .text("OK")
                // A second write here could wipe out text that only reads as missing.
                case .unverifiable(let why) where ActionVerifier.isUnseen(v): return .text(Self.typedUnseen(why))
                case .unverifiable(let why): return .text("OK — typed; not verified (\(why)). Screenshot to check.")
                case .noEffect: break
                }
            }
        }
        // Rung A: write the field through Accessibility. AppKit inserts at the caret; Chromium only accepts a whole value.
        // In a hidden window that value may be older than what Noteling sent last.
        if !inputWasPosted, isHidden { await settle { Date().timeIntervalSince(lastSent ?? .distantPast) < 2 } }
        let before = await typingSnapshot(field)
        guard !isStopped(), !Task.isCancelled else { return .text("Stopped.", isError: true) }
        guard typingFocusStillMatches(focus) else {
            return inputWasPosted
                ? .text("Typing was attempted, but its result could not be verified and the focused field changed. Inspect the target window before typing again; text may already be present.", isError: true)
                : typingNeedsFocus
        }
        if sheetClosed { return Self.sheetClosedFirst }
        lastSent = Date()
        if target.toolkit == .appKit {
            axSet(field, kAXSelectedTextAttribute, text as CFString)
        } else {
            axSet(field, kAXFocusedAttribute, kCFBooleanTrue)
            let held = before.hidden && !inputWasPosted ? before.value ?? info.value : info.value
            if let writeWholeValue { writeWholeValue(field, (held ?? "") + text) } else { axSet(field, kAXValueAttribute, ((held ?? "") + text) as CFString) }
        }
        let v = await verify(before: before, element: field, cropAroundCG: nil, expecting: expecting, counts: true)
        Log.info("bg: rung=ax.value \(v)")
        report?(v)
        switch v {
        case .confirmed: return .text("OK")
        case .unverifiable(let why) where ActionVerifier.isUnseen(v): return .text(Self.typedUnseen(why))
        case .unverifiable(let why): return .text("OK — set the field; not verified (\(why)). Screenshot to check.")
        case .noEffect: return .text("Not done: typing did not take in the \(plainName(info)). Click into the field again, or ask_for_the_mouse.")
        }
    }

    private static func typedUnseen(_ why: String) -> String {
        "Typed once; \(why). Don't type it again yet. Call find_on_screen with the text you typed: if it is found, it is there. If not, \(leaveIt.prefix(1).lowercased() + leaveIt.dropFirst())"
    }

    private enum Posted { case posted, nothingPosted, ended(ToolResult) }

    /// Sends the text as keys. In a sheet it stops as soon as the sheet no longer takes keys.
    private func postText(_ text: String, inSheet: Bool) async -> Posted {
        let progress = TypedIntoSheet()
        lastSent = Date()
        if inSheet {
            let keys = readsKeyWindow, sheet = target.axWindow, stopped = isStopped
            await postTypedText(target.pid, text) {
                if stopped() || progress.lost { return true }
                guard !self.sheetClosed, keys.takesKeys(sheet) else { progress.lost = true; return true }
                progress.characters += 1
                return false
            }
        } else {
            await postTypedText(target.pid, text, isStopped)
        }
        if isStopped() { return .ended(.text("Stopped.", isError: true)) }
        if progress.lost, progress.characters > 0 {
            logBatch("bg: typing in a sheet stopped after=\(progress.characters) of=\(text.count)")
            return .ended(.text("Typing stopped partway: the sheet stopped taking keys. Some of the text may already be there. Inspect the window before typing again.", isError: true))
        }
        return progress.lost ? .nothingPosted : .posted
    }

    /// A web page's number field (#484). Unlike text, a number replaces what is there: added to it, it would be another
    /// number. It goes in once, by keys, or as a whole value when keys can't be sent; the field is then read back.
    private func typeNumber(_ text: String, _ focus: TypingFocus, verdict report: ((Verdict) -> Void)?) async -> ToolResult {
        let field = focus.element, name = plainName(focus.info)
        guard NumberField.number(text) != nil else {
            return .text("Not done: “\(name)” takes only a number, so nothing was typed. Send digits, with “.” for decimals, and no spaces, units, thousands separators or new line.")
        }
        ghost?.underline(rectCG: axFrame(field))
        let inSheet = targetIsSheet
        var byKeys = !target.sharedWithHuman && !target.isMinimized
        if byKeys { byKeys = await keysRefusal(sheet: inSheet ? target.axWindow : nil) == nil }
        guard await clear() else { return busyResult }
        axSet(field, kAXFocusedAttribute, kCFBooleanTrue)
        let before = await typingSnapshot(field)
        guard !isStopped(), !Task.isCancelled else { return .text("Stopped.", isError: true) }
        guard typingFocusStillMatches(focus) else { return typingNeedsFocus }
        guard let held = before.value else {
            return .text("Not done: I couldn't read what is in “\(name)”, so nothing was typed. Take a screenshot; if it is empty, press the digits one at a time as keys.")
        }
        if NumberField.same(held, text) {
            report?(.confirmed("the number was already there"))
            return .text("OK — “\(name)” already holds “\(held)”; nothing was typed.")
        }
        if byKeys {
            if !held.isEmpty {
                guard await selectWhole(field, held) else {
                    return .text("Not done: “\(name)” already holds “\(held)” and I couldn't select it, so nothing was typed. Press End, then BackSpace until it is empty, and type again.")
                }
                guard !isStopped(), !Task.isCancelled else { return .text("Stopped.", isError: true) }
                guard typingFocusStillMatches(focus) else { return typingNeedsFocus }
            }
            switch await postText(text, inSheet: inSheet) {
            case .ended(let result): return result
            case .posted: break
            case .nothingPosted: byKeys = false
            }
        }
        if !byKeys {
            if sheetClosed { return Self.sheetClosedFirst }
            lastSent = Date()
            if let writeWholeValue { writeWholeValue(field, text) } else { axSet(field, kAXValueAttribute, text as CFString) }
        }
        let v = await verify(before: before, element: field, cropAroundCG: nil, expecting: .numberIs(text), counts: true)
        Log.info("bg: rung=\(byKeys ? "pid.keys" : "ax.value") number \(v)")
        switch v {
        case .confirmed:
            report?(v)
            return .text("OK — “\(name)” now holds “\(text)”" + (held.isEmpty ? "." : "; “\(held)” was there before and was replaced."))
        case .unverifiable(let why), .noEffect(let why):
            report?(.unverifiable(why))
            return .text("Not confirmed: “\(text)” was sent to “\(name)” once, but \(why). \(ActionVerifier.isHidden(v) ? "Don't type it again yet; call find_on_screen with the number" : "Take a screenshot before typing there again").")
        }
    }

    /// Selects everything in the field without a key. True only when the field then says that all of it is selected.
    private func selectWhole(_ field: AXUIElement, _ held: String) async -> Bool {
        if let selectWholeValue { return await selectWholeValue(field, held) }
        let length = axNumber(field, kAXNumberOfCharactersAttribute).map { Int($0) } ?? held.utf16.count
        var range = CFRange(location: 0, length: length)
        guard length > 0, let value = AXValueCreate(.cfRange, &range) else { return false }
        axSet(field, kAXSelectedTextRangeAttribute, value)
        for wait in [0, 0.05, 0.1, 0.2] {
            await sleep(wait)
            if ActionVerifier.range(field, kAXSelectedTextRangeAttribute) == [0, length] { return true }
        }
        return false
    }

    /// The refusal for a key that would type into the focused password field or sign in from it; nil when the key may go.
    private func passwordKeyRefusal(_ combo: String) -> ToolResult? {
        guard let info = typingFocus()?.info, case .forbidden(let why) = IrreversibleGuard.classifyPasswordKey(combo, into: info) else { return nil }
        return refuse(TaskHandback.refusal(forbidden: why), "Not done: \(why). Noteling never types there or presses Return in it; filling it in and signing in are the person's own steps.")
    }

    /// `passwordKeyRefusal`, or (#333) the refusal for a Return that can send in the focused, filled message box or web
    /// number field; nil when the key may go.
    private func focusedFieldRefusal(_ combo: String) -> ToolResult? {
        if let refused = passwordKeyRefusal(combo) { return refused }
        let focus = typingFocus()
        guard case .forbidden(let why) = IrreversibleGuard.classifyKey(combo, focused: focus?.info, inSheetOrDialog: focus.map { returnAnswersDialog(combo, $0) } ?? false),
              IrreversibleGuard.isReturnReason(why) else { return nil }
        return refuse(TaskHandback.refusal(forbidden: why), IrreversibleGuard.composerReturnMessage(why))
    }

    private func typingFocus() -> TypingFocus? {
        if let readTypingFocus { return readTypingFocus() }
        guard let field = focusedElement() else { return nil }
        return TypingFocus(element: field, info: axInfo(field), belongsToTarget: elementBelongsToTarget(field),
                           inSheetOrDialog: isInSheetOrDialog(field), inSheet: isInSheet(field))
    }

    private func returnAnswersDialog(_ combo: String, _ focus: TypingFocus) -> Bool {
        IrreversibleGuard.returnAnswersDialog(combo, from: focus.info, inSheetOrDialog: focus.inSheetOrDialog, inSheet: focus.inSheet,
                                              sheetHasDefaultButton: focus.inSheet && defaultPress(combo)?.inSheet == true)
    }

    private var typingNeedsFocus: ToolResult {
        // No input was attempted, so the caller can recover by focusing the field without disabling computer use.
        .text("Not done: I couldn't confirm a focused text field in the target window. No text was entered. Click into the intended field first (find_on_screen, then click_element or left_click), then retry typing. If focus still cannot be confirmed, ask_for_the_mouse instead of trying more keys.")
    }

    private func typingFocusStillMatches(_ expected: TypingFocus) -> Bool {
        guard let current = typingFocus(), current.belongsToTarget,
              CFEqual(current.element, expected.element), current.info.role == expected.info.role,
              current.info.isWebNumberField == expected.info.isWebNumberField else { return false }
        if case .forbidden = IrreversibleGuard.classifyType(into: current.info) { return false }
        return true
    }

    private func typingSnapshot(_ field: AXUIElement?) async -> AXSnapshot {
        if let captureTypingState { return await captureTypingState(field) }
        return await snapshot(element: field, cropAroundCG: nil)
    }

    /// Called only by the suspended send action, once it was approved or asking first is off (`asked` false). A native
    /// state check immediately precedes the one down/up pair, with no model or retry in between.
    func sendCheckedMessage(asked: Bool, validation: () -> Bool) async -> ToolResult {
        if let refusal = refreshTarget() { return refusal }
        // Never in a sheet: Return there answers the sheet (#449).
        guard !target.sharedWithHuman, !target.isMinimized, !targetIsSheet, makeMain() else {
            return Self.needsForeground(asked
                ? "the approved conversation cannot receive a background Return; request input access, then fresh send approval"
                : "the conversation cannot receive a background Return; request input access, then call send_message again")
        }
        guard await clear(), !Task.isCancelled, !isStopped(), validation() else {
            return .text("Not sent: input is busy or the \(asked ? "approved " : "")draft/conversation changed. No Return was pressed.")
        }
        caption(asked ? "Sending the approved message" : "Sending the message")
        postMessageReturn(target.pid)
        onSent?()
        return Self.sentResult(asked: asked)
    }

    /// What the model reads after the one Return of `send_message`, in the background or with the mouse on loan.
    static func sentResult(asked: Bool) -> ToolResult {
        .text((asked ? "Return was pressed once for the approved draft." : "Return was pressed once for the checked draft, without asking. \(notAskedNote)")
              + " Delivery is not yet verified; inspect the conversation and do not automatically repeat the send.")
    }

    /// #429: the default button this key can press now, in the window that has focus. Nil for a key that doesn't reach
    /// it (`reachesDefaultButton`), and when the window has no enabled default button or it can't be read.
    private func defaultPress(_ combo: String) -> DefaultButton? {
        guard IrreversibleGuard.reachesDefaultButton(combo, from: nil) else { return nil }   // no focus read for other keys
        let focus = typingFocus()
        guard IrreversibleGuard.reachesDefaultButton(combo, from: focus?.info) else { return nil }
        let found: DefaultButton? = if let readDefaultButton { readDefaultButton() } else { liveDefaultButton(focus) }
        guard var button = found else { return nil }
        // The window named it, so it is the default button whatever the button itself says: an app may not answer
        // AXTopLevelUIElement, and then `elementInfo` looks in the window behind the sheet.
        button.info.isDefaultButton = true
        return button
    }

    private func liveDefaultButton(_ focus: TypingFocus?) -> DefaultButton? {
        let window = focus.flatMap { AX.element($0.element, kAXWindowAttribute) } ?? AX.element(target.axApp, kAXFocusedWindowAttribute) ?? target.axWindow
        guard let found = Self.defaultButton(of: window) else { return nil }
        return DefaultButton(element: found.element, info: axInfo(found.element), inSheet: found.inSheet,
                             belongsToTarget: elementBelongsToTarget(found.element))
    }

    /// How `defaultButton(of:)` reads a window, so its choice can be tested without an app.
    struct WindowReading<Element> {
        let children: (Element) -> [Element]
        let role: (Element) -> String?
        let defaultButton: (Element) -> Element?
        /// Nil when it can't be read.
        let enabled: (Element) -> Bool?
    }

    static func defaultButton(of window: AXUIElement) -> (element: AXUIElement, inSheet: Bool)? {
        defaultButton(of: window, reading: WindowReading(
            children: { AX.children($0) }, role: { AX.string($0, kAXRoleAttribute) },
            defaultButton: { AX.element($0, kAXDefaultButtonAttribute) },
            enabled: { Self.isEnabled($0) }))
    }

    /// Nil when it can't be read.
    private static func isEnabled(_ el: AXUIElement) -> Bool? {
        var enabled: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXEnabledAttribute as CFString, &enabled) == .success else { return nil }
        return (enabled as? NSNumber)?.boolValue
    }

    /// The enabled default button of the innermost open sheet, or of the window when it has none. A sheet can have its
    /// own sheet ("Replace?" on a Save sheet). It never falls back to a button behind the sheet. The depth limit only
    /// keeps a tree that loops from hanging this.
    static func defaultButton<Element>(of window: Element, reading: WindowReading<Element>) -> (element: Element, inSheet: Bool)? {
        var front = window
        for _ in 0..<8 {
            guard let sheet = reading.children(front).first(where: { reading.role($0) == "AXSheet" }) else { break }
            front = sheet
        }
        guard let button = reading.defaultButton(front), reading.enabled(button) != false else { return nil }
        return (button, reading.role(front) == "AXSheet")
    }

    private func classify(_ button: DefaultButton) -> IrreversibleGuard.Classification {
        IrreversibleGuard.classifyPress(button.info, inSheet: button.inSheet, declared: declaredIrreversible, warningNoteLabels: warningNoteLabels)
    }

    /// #429: text with a newline is posted as keys, so in a single-line field it can press the default button. Typing
    /// never asks: the model is told to press Return by itself, and that asks.
    private func typedDefaultPressRefusal(_ text: String) -> ToolResult? {
        guard text.contains(where: \.isNewline), let button = defaultPress("Return") else { return nil }
        if let reason = pressRefusal?(button.info) { return .text(reason, isError: true) }
        let label: String
        switch classify(button) {
        case .safe: return nil
        case .forbidden(let why): label = why
        case .confirm(let name): label = "“\(name)”"
        }
        return .text("Not typed: the new line would press \(label), the window's default button. Type the text without the new line, then press Return with one key action.", isError: true)
    }

    /// #427: the control Space or Return would press now, in whichever window of the app has focus. Nil for any other
    /// key, for a text field or a page, and when focus can't be read.
    private func focusedPress(_ combo: String) -> TypingFocus? { focusedPress(combo, typingFocus()) }

    private func focusedPress(_ combo: String, _ focus: TypingFocus?) -> TypingFocus? {
        guard IrreversibleGuard.isPressingKey(combo), let focus, IrreversibleGuard.pressedByKeys(focus.info) else { return nil }
        return focus
    }

    /// #427, #429: the decision a direct press gets, for the focused control and for the default button a Return can
    /// press, asked for here when it needs asking. At most one question; a guarded default button is the one it names.
    private func guardKeyPress(_ focus: TypingFocus?, key: KeyBinding, single: Bool, batch: BatchPress?, after wait: Wait) async -> (blocked: ToolResult?, approval: (approval: PressApproval, element: AXUIElement)?) {
        let button = key.button
        for info in [focus?.info, button?.info].compactMap({ $0 }) {
            if let reason = pressRefusal?(info) { return (.text(reason, isError: true), nil) }
        }
        let focusDecision = focus.map { classify($0.info, $0.element) } ?? .safe
        let pressed: (element: AXUIElement, info: IrreversibleGuard.ElementInfo, belongsToTarget: Bool, decision: IrreversibleGuard.Classification)
        var waited = Wait.notNeeded     // the wait was for the focused control, not for a default button
        if let button, !focusDecision.isForbidden, classify(button) != .safe {
            pressed = (button.element, button.info, button.belongsToTarget, classify(button))
        } else if let focus {
            pressed = (focus.element, focus.info, focus.belongsToTarget, focusDecision)
            waited = wait
        } else { return (nil, nil) }
        if case .confirm(let label) = pressed.decision {
            guard single else {
                return (.text("Not pressed: “\(label)” is only ever pressed by one single key, not a held or repeated one.", isError: true), nil)
            }
            guard pressed.belongsToTarget else {
                return (.text("Not pressed: “\(label)” is in another window of \(target.appName), and the key would press it there.", isError: true), nil)
            }
        }
        let permission = await guardPress(pressed.element, info: pressed.info, decision: pressed.decision, batch: batch, key: key, after: waited)
        return (permission.blocked, permission.approval.map { ($0, pressed.element) })
    }

    /// #427: the last look before each key, with no suspension between it and the key: the approved control must still
    /// be the one with focus, and without an approval focus must not have moved to a control that needs one.
    private func lateKeyRefusal(_ combo: String, approved: (approval: PressApproval, element: AXUIElement)?) -> ToolResult? {
        if let approved {
            return lateRefusal(approved.approval, element: approved.element, at: "key")
        }
        if let refused = passwordKeyRefusal(combo) { return refused }
        if let button = defaultPress(combo) {
            if let reason = pressRefusal?(button.info) { return .text(reason, isError: true) }
            guard case .safe = classify(button) else {
                return .text("Not pressed: “\(button.info.label)” became the window's default button before the key. Look at the window again before pressing it.", isError: true)
            }
        }
        guard let focus = focusedPress(combo) else { return nil }
        if let reason = pressRefusal?(focus.info) { return .text(reason, isError: true) }
        if case .safe = classify(focus.info, focus.element) { return nil }
        return .text("Not pressed: focus moved to “\(focus.info.label)” before the key. Look at the window again before pressing it.", isError: true)
    }

    private func key(_ combo: String, times: Int, hold: Double?, batch: BatchPress? = nil, verdict report: ((Verdict) -> Void)? = nil) async -> ToolResult {
        if case .forbidden(let why) = IrreversibleGuard.classifyKey(combo) {
            return refuse(TaskHandback.refusal(forbidden: why), "Not done: \(why). Noteling never does that in the background.")
        }
        // #333: Return (or Cmd/Ctrl+Return) in a filled message box sends it; that goes through send_message, which
        // asks. Refused in ask-first and smooth alike, before any key is posted. Any focused field of the app counts,
        // not only the target window's: the key goes to whichever has focus.
        if let refused = focusedFieldRefusal(combo) { return refused }
        let focus = typingFocus().flatMap { $0.belongsToTarget ? $0 : nil }
        caption(hold == nil ? "Pressing \(combo)" : "Holding \(combo)")
        guard let (code, flags) = ComputerController.parseCombo(combo) else {
            if combo.count == 1 { return await type(combo, verdict: report) }
            return .text("Unknown key: \(combo)", isError: true)
        }
        if flags.contains(.maskCommand) { return Self.needsForeground("⌘ shortcuts go through the menu bar, which only answers the frontmost app") }
        if target.sharedWithHuman { return Self.needsForeground("keystrokes would go to the window you are using in \(target.appName)") }
        if target.isMinimized { return .text("Not done: the window is minimized, so keystrokes are dropped. I can press buttons and set values; ask the user to bring it back for keys.") }
        // Bound once: what is under a sheet that closes must never pass for the sheet.
        let sheetHere = targetIsSheet ? target.axWindow : nil
        let inSheet = sheetHere != nil
        if inSheet, hold != nil {
            return .text("Not done: a key can't be held down in a sheet from the background, because the sheet can close while it is down. Press it once instead.")
        }
        if let refused = await keysRefusal(sheet: sheetHere) { return refused }
        guard await clear() else { return busyResult }
        // Making the window main and waiting for the person can move focus or fill the box: look again.
        if let refused = focusedFieldRefusal(combo) { return refused }
        // #427: Space or Return presses the control that has focus, so it gets the decision a direct press gets.
        // #429: a plain Return can press the window's default button instead, so that button's decision counts too.
        var approved: (approval: PressApproval, element: AXUIElement)?
        var binding = keyBinding(combo), pressed = focusedPress(combo, binding.focus)
        var renamed: ToolResult?
        var wait = Wait.notNeeded
        if let waited = pressed { wait = await waitUntilActive(waited.element, waited.info) }
        if let waited = pressed, wait == .becameActive {
            guard await clear() else { return busyResult }
            binding = keyBinding(combo)
            pressed = focusedPress(combo, binding.focus)
            guard let now = pressed, Self.same(now.element, waited.element) else {
                return .text("Not pressed: focus moved away from \(Self.quoted(waited.info.label)) while it was greyed out. Look at the window again before pressing a key.")
            }
            renamed = Self.renamedWhileWaiting(from: waited.info, to: now.info)
        }
        if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        if hold == nil, times == 1 {
            if let sheet = returnSheet(code, flags, binding) { _ = await takesKeysSoon(sheet) }
            switch returnMeaning(code, flags, binding) {
            case .key: break
            case .button(let sheet): binding.sheet = sheet
            case .unclear(let refused): return refused
            }
        }
        if pressed != nil || binding.button != nil {
            let permission = await guardKeyPress(pressed, key: binding, single: hold == nil && times == 1, batch: batch, after: wait)
            if let blocked = permission.blocked { return blocked }
            if let renamed, permission.approval?.approval.asked != true { return renamed }
            if let approval = permission.approval {
                approved = approval
                // The answer may have taken a while and is itself a click: make the window ready for the key again.
                if let refused = await keysRefusal(sheet: sheetHere ?? binding.sheet, approvedPress: approval.approval.asked) { return refused }
                guard await clear() else { return busyResult }
            }
        }
        let field = approved?.element ?? focus?.element ?? focusedElement()
        let before = await typingSnapshot(field)
        if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
        // Only before the first key: a repeated one may itself have used the control up, and then it does nothing.
        // Before the last look at what it is, so a control that becomes active in between is judged by its new name.
        if approved == nil, let late = focusedPress(combo), let refused = notPressable(late.element, late.info, name: late.info.label) { return refused }
        if let refused = lateKeyRefusal(combo, approved: approved) { return refused }
        if let sheet = binding.sheet {
            // #449: posted keys reach a sheet, but Return doesn't press its button there. One press, and no key as well.
            guard let approved else { return Self.staleTarget(asked: false) }
            // The sheet may have closed, or another one opened, while the person was deciding.
            switch returnMeaning(code, flags, keyBinding(combo), approvedPress: approved.approval.asked) {
            case .button(let now) where CFEqual(now, sheet): break
            case .unclear(let refused): return refused
            case .button, .key: return Self.staleTarget(asked: approved.approval.asked)
            }
            if sheetClosed { return Self.sheetLostKeys(approvedPress: approved.approval.asked) }
            lastSent = Date()
            performPress(approved.element)
        } else if let hold {
            lastSent = Date()
            if await !holdKey(code, flags, seconds: hold) { return .text("Stopped.", isError: true) }
        } else {
            for i in 0..<times {
                if isStopped() { return .text("Stopped.", isError: true) }
                // The first look keeps what is behind a closed sheet out of the checks; the last is right before the key.
                if let sheetHere, !takesKeysNow(sheetHere) { return Self.sheetLostKeys(combo, sent: i, of: times, approvedPress: approved?.approval.asked == true) }
                if i > 0, let refused = lateKeyRefusal(combo, approved: nil) { return refused }   // focus may have moved
                if i > 0, let sheetHere, !takesKeysNow(sheetHere) { return Self.sheetLostKeys(combo, sent: i, of: times) }
                lastSent = Date()
                postKey(target.pid, code, flags)
                await sleep(0.05)
            }
        }
        let v = await verify(before: before, element: field, cropAroundCG: nil, expecting: .anyChange, counts: true)
        Log.info("bg: rung=pid.key \(combo) \(v)")
        if let approved {
            // A batch carries on after a key that changed nothing; after a guarded press it must stop and look.
            if case .noEffect(let why) = v { report?(.unverifiable(why)) } else { report?(v) }
            return Self.guardedPressResult(approved.approval.info.label, asked: approved.approval.asked, v, insteadOfReturn: binding.pressesButton)
        }
        report?(v)
        if case .confirmed = v { return .text("OK") }
        if ActionVerifier.isUnseen(v) {
            noteUnseen(at: nil)
            return .text("Pressed \(combo)\(times == 1 ? " once" : " \(times) times"). \(Self.unseenAdvice)")
        }
        if case .unverifiable(let why) = v, ActionVerifier.isHidden(v) { return .text("OK — pressed \(combo); \(why).") }
        return .text("OK — pressed \(combo); no visible change (that can be normal for this key). Screenshot to check.")
    }

    /// Keeps the key down for its time, or until the task stops, and lets it up once (#496). True if it kept its time.
    private func holdKey(_ code: CGKeyCode, _ flags: CGEventFlags, seconds: Double) async -> Bool {
        let pid = target.pid, end = idleNow().addingTimeInterval(seconds)
        postHeldKey(pid, code, flags, true)
        defer { postHeldKey(pid, code, flags, false) }
        while !isStopped(), !Task.isCancelled {
            if idleNow() >= end { return true }
            await idlePause()
        }
        return false
    }

    // MARK: keys in a sheet (#449)

    private var readsKeyWindow: KeyWindow<AXUIElement> { keyWindow ?? .live(target.axApp) }
    private var targetIsSheet: Bool { readsKeyWindow.isSheet(target.axWindow) }
    private func takesKeysNow(_ sheet: AXUIElement) -> Bool { !sheetClosed && readsKeyWindow.takesKeys(sheet) }
    private static let sheetClosedFirst = ToolResult.text("Not done: the sheet closed first.")

    private func makeMain() -> Bool {
        if let makeMainForTyping { return makeMainForTyping(target) }
        return PidEvents.ensureMain(target, keyWindow: readsKeyWindow)
    }

    /// Nil when keys sent now reach the target window. `sheet`: the app must also say that this is the window with focus.
    private func keysRefusal(sheet: AXUIElement?, approvedPress: Bool = false) async -> ToolResult? {
        guard makeMain() else { return .text("Not done: I couldn't make the window take keys (it isn't the app's main window).") }
        guard let sheet else { return nil }
        return await takesKeysSoon(sheet) ? nil : Self.sheetLostKeys(approvedPress: approvedPress)
    }

    /// The app can take a moment to move its keys to the sheet once the window under it is main.
    private func takesKeysSoon(_ sheet: AXUIElement) async -> Bool {
        for wait in [0, 0.05, 0.1, 0.2] {
            if wait > 0 { await sleep(wait) }
            if readsKeyWindow.takesKeys(sheet) { return true }
        }
        return false
    }

    private enum ReturnMeaning {
        /// It goes out as a key.
        case key
        /// It means this sheet's default button.
        case button(AXUIElement)
        /// It would mean a sheet's button, but not clearly which one: nothing is sent or pressed.
        case unclear(ToolResult)
    }

    /// The sheet a plain Return from an ordinary field answers: the target window itself or a sheet of it.
    private func returnSheet(_ code: CGKeyCode, _ flags: CGEventFlags, _ key: KeyBinding) -> AXUIElement? {
        // 36 Return, 76 keypad Enter.
        guard [36, 76].contains(code), flags.isEmpty, let focus = key.focus, focus.belongsToTarget, key.button?.inSheet == true,
              let sheet = readsKeyWindow.sheet(ofOrdinaryField: focus.element, info: focus.info),
              readsKeyWindow.isSheet(sheet, of: target.axWindow) else { return nil }
        return sheet
    }

    /// The field, the button and the window with focus must all be the same sheet: a sheet can have a sheet of its own.
    private func returnMeaning(_ code: CGKeyCode, _ flags: CGEventFlags, _ key: KeyBinding, approvedPress: Bool = false) -> ReturnMeaning {
        guard let sheet = returnSheet(code, flags, key), let button = key.button else { return .key }
        guard button.belongsToTarget, Self.same(readsKeyWindow.sheet(around: button.element), sheet) else {
            return .unclear(Self.otherSheetsButton(button.info.label, approvedPress: approvedPress))
        }
        guard readsKeyWindow.takesKeys(sheet) else { return .unclear(Self.sheetLostKeys(approvedPress: approvedPress)) }
        return .button(sheet)
    }

    private static func otherSheetsButton(_ name: String, approvedPress: Bool) -> ToolResult {
        .text("Not pressed: \(quoted(name)) isn't in the same sheet as the field with focus, so nothing was sent or pressed. Take a screenshot to see which sheet is in front, then click the button you need."
              + (approvedPress ? " The user had approved this press, but it was not made; pressing it needs a new approval." : ""))
    }

    private func canPress(_ el: AXUIElement) -> Bool { isPressable?(el) ?? axActions(el).contains(kAXPressAction) }

    /// `approvedPress`: the person said yes to this press.
    private static func clickInstead(_ name: String, approvedPress: Bool = false) -> ToolResult {
        .text("Not pressed: Return doesn't press \(quoted(name)) in this sheet from the background. Click it instead (find_on_screen, then click_element)."
              + (approvedPress ? " The user had approved this press, but it was not made; pressing it needs a new approval." : ""))
    }

    private static func sheetLostKeys(_ combo: String = "", sent: Int = 0, of times: Int = 1, approvedPress: Bool = false) -> ToolResult {
        guard sent == 0 else {
            return .text("Pressed \(combo) \(sent) of \(times) times. Then the sheet stopped taking keys, so the rest were not sent. It may have closed. Take a screenshot to check.")
        }
        return .text("Not done: the app's keys don't go to this sheet right now, so nothing was sent or pressed. Take a screenshot, then click into the sheet or click the button you need."
                     + (approvedPress ? " The user had approved this press, but it was not made; pressing it later needs a new approval." : ""))
    }

    // MARK: scroll

    private func scroll(_ input: [String: Any]) async -> ToolResult {
        let dir = input["scroll_direction"] as? String ?? "down"
        let amount = max(1, min(100, (input["scroll_amount"] as? NSNumber)?.intValue ?? 3))
        let cg = input["coordinate"] == nil ? ghostCG : cgPoint(input["coordinate"])
        guard let cg else { return .text("Invalid coordinate.", isError: true) }
        guard space.contains(cg: cg) else { return .text("That point is outside the window I'm working in.", isError: true) }
        updateGhost(at: cg)
        caption("Scrolling \(dir)")
        forgetSpots()
        let lines = Int32(amount * 3)
        let (v, h): (Int32, Int32) = dir == "up" ? (lines, 0) : dir == "down" ? (-lines, 0) : dir == "left" ? (0, lines) : (0, -lines)
        let flags = ComputerController.flags(input["text"] as? String)
        // Rung B: a scroll event stamped for the window (verified in an occluded Chrome window).
        if !target.sharedWithHuman {
            guard await clear() else { return busyResult }
            let before = await snapshot(element: nil, cropAroundCG: cg)
            if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
            if sheetClosed { return Self.sheetClosedFirst }
            if let postScroll { postScroll(cg) }
            else { PidEvents.scroll(pid: target.pid, windowID: target.cgWindowID, globalCG: cg, local: space.local(fromCG: cg), vertical: v, horizontal: h, flags: flags) }
            let verdict = await verify(before: before, element: nil, cropAroundCG: cg, expecting: .anyChange)
            Log.info("bg: rung=pid.scroll \(verdict)")
            switch verdict {
            case .confirmed: return .text("OK")
            case .unverifiable(let why): return .text(Self.scrolled(why, hidden: ActionVerifier.isHidden(verdict)))
            case .noEffect: break
            }
        }
        if sheetClosed { return Self.sheetClosedFirst }
        // Rung A: nudge the scroll area's scroll bar.
        let vertical = dir == "up" || dir == "down"
        if let (bar, current) = readScrollBar.map({ $0(cg, vertical) }) ?? scrollBar(atCG: cg, vertical: vertical) {
            let delta = Double(amount) * 0.05 * ((dir == "down" || dir == "right") ? 1 : -1)
            let before = await snapshot(element: nil, cropAroundCG: cg)
            if isStopped() || Task.isCancelled { return .text("Stopped.", isError: true) }
            if sheetClosed { return Self.sheetClosedFirst }
            moveScrollBar(bar, min(1, max(0, current + delta)))
            let verdict = await verify(before: before, element: nil, cropAroundCG: cg, expecting: .anyChange)
            Log.info("bg: rung=ax.scrollbar \(verdict)")
            switch verdict {
            case .confirmed: return .text("OK")
            case .unverifiable(let why): return .text(Self.scrolled(why, hidden: ActionVerifier.isHidden(verdict)))
            case .noEffect: break
            }
        }
        return Self.needsForeground("this view does not scroll from the background")
    }

    private static func scrolled(_ why: String, hidden: Bool) -> String {
        hidden ? "Scrolled once; \(why). A screenshot may show the old page. Don't scroll again to make sure; find_on_screen says where a control is now."
               : "OK — scrolled; not verified (\(why)). Screenshot to check."
    }

    // MARK: guards and verification

    /// #427, #429: what a key goes to when it is approved.
    private struct KeyBinding {
        let combo: String
        let focus: TypingFocus?
        let button: DefaultButton?
        /// The sheet whose default button is pressed through Accessibility instead of sending the key (#449).
        var sheet: AXUIElement?
        var pressesButton: Bool { sheet != nil }
    }

    private func keyBinding(_ combo: String) -> KeyBinding { KeyBinding(combo: combo, focus: typingFocus(), button: defaultPress(combo)) }

    /// Nil while the key still goes where it went when the question was asked; otherwise what changed.
    private func keyMismatch(_ key: KeyBinding) -> String? {
        let now = keyBinding(key.combo)
        guard Self.same(now.focus?.element, key.focus?.element), now.focus?.info == key.focus?.info else { return "focus" }
        guard Self.same(now.button?.element, key.button?.element), now.button?.info == key.button?.info else { return "default_button" }
        return nil
    }

    private static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return CFEqual(a, b)
    }

    private struct PressApproval {
        let pid: pid_t
        let windowID: CGWindowID
        let window: AXUIElement
        let windowTitle: String
        let windowFrame: CGRect
        let elementFrame: CGRect
        let info: IrreversibleGuard.ElementInfo
        let inSheet: Bool
        /// Set when a key presses the control: what had focus and the default button must both stay the same.
        var key: KeyBinding?
        /// False when the press went ahead because asking first is off: nobody said yes, so nothing may say so.
        var asked = false
        /// When the human's answer came (uptime ns), for the refusal log only.
        var grantedAt: UInt64 = 0
    }

    /// A guarded press refused after its approval: which check refused it and how long after the approval. Kinds and
    /// ms only, never the control's label, the window's title or anything typed.
    private func logApprovedRefusal(_ approval: PressApproval, at site: String, check: String) {
        let ms = (DispatchTime.now().uptimeNanoseconds &- approval.grantedAt) / 1_000_000
        logBatch("bg: approved press refused at=\(site) check=\(check) ms=\(ms)")
    }

    /// `asked`: the person was asked and said yes before the target changed.
    private static func staleTarget(asked: Bool) -> ToolResult {
        .text(asked ? "Not pressed: the target window or control changed while waiting for approval. Inspect it again before requesting a new approval."
                    : "Not pressed: the target window or control changed before it could be pressed. Inspect it again before pressing it.", isError: true)
    }

    /// What a do_steps press must still match: the window the batch started in and the control its id was given to.
    private struct BatchPress {
        let started: TargetWindow
        let found: IrreversibleGuard.ElementInfo?
    }

    /// Nil when `info` still describes the control the find returned; otherwise what differs, as a kind for the log.
    /// The value isn't compared: typing and ticking change it.
    private static func changedSinceFound(_ info: IrreversibleGuard.ElementInfo, _ found: IrreversibleGuard.ElementInfo) -> String? {
        if info.role == nil { return "gone" }
        if info.role != found.role { return "role" }
        return info.label == found.label ? nil : "name"
    }

    private func classify(_ info: IrreversibleGuard.ElementInfo, _ el: AXUIElement) -> IrreversibleGuard.Classification {
        IrreversibleGuard.classifyPress(info, inSheet: isInSheet(el), declared: declaredIrreversible, warningNoteLabels: warningNoteLabels)
    }

    // MARK: greyed out and gone

    /// How long a greyed-out control gets to become active: pages often enable Next just after the last field is filled.
    private static let activeWaits: [Double] = [0.1, 0.1, 0.1, 0.1]

    private func controlState(_ el: AXUIElement, _ info: IrreversibleGuard.ElementInfo) -> ControlState {
        // Menu items have their own rule for greyed-out ones (#431, `classifyPress`).
        if info.role == "AXMenuItem" { return .active }
        if let readControlState { return readControlState(el) }
        func roleError(_ el: AXUIElement) -> AXError {
            var role: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
        }
        return Self.controlState(role: roleError(el), windowRole: { roleError(target.axWindow) }, enabled: { Self.isEnabled(el) })
    }

    /// What reading the control's role, its window's role and its enabled state says about it.
    static func controlState(role: AXError, windowRole: () -> AXError, enabled: () -> Bool?) -> ControlState {
        // Only an element that is no longer valid is gone, and only while its window still answers. A timeout isn't.
        if role == .invalidUIElement { return windowRole() == .success ? .gone : .active }
        return enabled() == false ? .greyedOut : .active
    }

    /// How the wait for a greyed-out control went. `ended`: it never became active, and this is the last thing seen.
    private enum Wait: Equatable { case notNeeded, becameActive, ended(ControlState) }

    /// Gives a greyed-out control a moment to become active. It may have changed too, so after `becameActive` the caller
    /// must read it again before deciding anything; after `ended` it must not press, whatever a later look says.
    private func waitUntilActive(_ el: AXUIElement, _ info: IrreversibleGuard.ElementInfo) async -> Wait {
        guard controlState(el, info) == .greyedOut else { return .notNeeded }
        for wait in Self.activeWaits {
            await sleep(wait)
            if isStopped() || Task.isCancelled { break }
            switch controlState(el, info) {
            case .greyedOut: continue
            case .active: return .becameActive
            case .gone: return .ended(.gone)
            }
        }
        return .ended(.greyedOut)
    }

    /// Nil when the control can take a press; otherwise what the model reads. Not an error: an error from a click ends
    /// every later computer action of the turn, and the model may only have to fill in a field.
    /// A wait that ran out decides by itself: a control that becomes active a moment later may be another one by then,
    /// and `info` is what was read before the wait.
    private func notPressable(_ el: AXUIElement, _ info: IrreversibleGuard.ElementInfo, name: String, after wait: Wait = .notNeeded) -> ToolResult? {
        let state: ControlState
        if case .ended(let last) = wait { state = last } else { state = controlState(el, info) }
        switch state {
        case .active: return nil
        case .greyedOut:
            logBatch("bg: not pressed state=greyed_out")
            return Self.greyedOut(name)
        case .gone:
            logBatch("bg: not pressed state=gone")
            return .text("Not pressed: \(Self.quoted(name)) is no longer there. The page may have changed. Look again and call find_on_screen before pressing anything.")
        }
    }

    /// Nil when an approved control may still be pressed. One that went grey since says so; any other change is a
    /// changed target.
    private func lateRefusal(_ approval: PressApproval, element: AXUIElement, at site: String) -> ToolResult? {
        if controlState(element, approval.info) == .greyedOut {
            logApprovedRefusal(approval, at: site, check: "disabled")
            return Self.greyedOut(approval.info.label, approved: approval.asked)
        }
        if approval.key?.pressesButton == true, !canPress(element) {
            logApprovedRefusal(approval, at: site, check: "no_press_action")
            return Self.clickInstead(approval.info.label, approvedPress: approval.asked)
        }
        guard let check = approvalMismatch(approval, element: element) else { return nil }
        logApprovedRefusal(approval, at: site, check: check)
        return Self.staleTarget(asked: approval.asked)
    }

    private static func quoted(_ name: String) -> String { name.isEmpty ? "the control" : "“\(name)”" }

    /// `approved`: the person said yes to it before it went grey.
    private static func greyedOut(_ name: String, approved: Bool = false) -> ToolResult {
        .text("Not pressed: \(quoted(name)) is greyed out. Look for what is still missing on the page, such as a required field or a box to tick, then find it again."
              + (approved ? " The user had approved this press, but it was not made; pressing it later needs a new approval." : ""))
    }

    /// Nil when a control that became active is still the one that was asked for. Otherwise only the person's yes to
    /// its new name may press it.
    private static func renamedWhileWaiting(from first: IrreversibleGuard.ElementInfo, to now: IrreversibleGuard.ElementInfo) -> ToolResult? {
        guard changedSinceFound(now, first) != nil else { return nil }
        return .text("Not pressed: \(quoted(first.label)) was greyed out and then changed to \(quoted(now.label)). Look again and call find_on_screen before pressing anything.")
    }

    private static func changedBeforePress(from name: String, to now: String) -> ToolResult {
        .text("Not pressed: \(quoted(name)) changed just before the press\(now == name ? "" : " and is now \(quoted(now))"). Look again and call find_on_screen before pressing anything.")
    }

    /// `name`: what to call the control when it can't say so itself any more.
    private func guardPress(_ el: AXUIElement, info: IrreversibleGuard.ElementInfo, name: String? = nil, decision: IrreversibleGuard.Classification? = nil,
                            batch: BatchPress? = nil, key: KeyBinding? = nil, after wait: Wait = .notNeeded) async -> (blocked: ToolResult?, approval: PressApproval?) {
        let now = decision ?? classify(info, el)
        // The page may have changed since the batch began, and the refresh below accepts a new title. So a control
        // that is guarded, or was when it was found, must still be the one its id was given to (#409). A web menu item
        // found guarded or greyed out counts too (#431). Forbidden keeps its own refusal below.
        if !now.isForbidden, let found = batch?.found, now.needsApproval || classify(found, el) != .safe,
           let check = Self.changedSinceFound(info, found) {
            logBatch("bg: batch press refused check=\(check)")
            return (.text("Not pressed: “\(found.label)” changed since find_on_screen returned it. Call find_on_screen again before pressing it.", isError: true), nil)
        }
        // Before the question: nobody should be asked about a control that can't be pressed.
        if !now.isForbidden, key?.pressesButton == true, !canPress(el) { return (Self.clickInstead(name ?? info.label), nil) }
        if !now.isForbidden, let refused = notPressable(el, info, name: name ?? info.label, after: wait) { return (refused, nil) }
        switch now {
        case .safe: return (nil, nil)
        case .forbidden(let why):
            return (refuse(TaskHandback.refusal(forbidden: why), "Not done: \(why). Noteling never does that in the background."), nil)
        case .confirm(let label):
            guard let requestApproval else {
                return (.text("Not pressed: “\(label)” needs approval in the background task screen, which is unavailable in this session.", isError: true), nil)
            }
            // Earlier steps can have changed the title or moved the window; the approval is for the window as it is now.
            // It must still be the same window. Any change after this refuses (approvalMismatch).
            let bound = batch?.started ?? target
            if let gone = refreshTarget() { return (gone, nil) }
            if let check = windowMismatch(bound) {
                logBatch("bg: \(batch == nil ? "press" : "batch press") refused check=\(check)")
                return (.text("Not pressed: the target window changed since \(batch == nil ? "the click" : "the steps") began, before approval was requested. Inspect it again before pressing.", isError: true), nil)
            }
            let frame: CGRect
            if let approvalBindingOverride {
                guard approvalBindingOverride(el) else { return (Self.staleTarget(asked: false), nil) }
                frame = axFrame(el) ?? .zero
            } else {
                guard let f = axFrame(el), elementBelongsToTarget(el), key != nil || axActions(el).contains(kAXPressAction) else {
                    return (Self.staleTarget(asked: false), nil)
                }
                frame = f
            }
            var approval = PressApproval(pid: target.pid, windowID: target.cgWindowID, window: target.axWindow,
                                         windowTitle: target.title, windowFrame: target.frameCG, elementFrame: frame,
                                         info: info, inSheet: isInSheet(el), key: key)
            let decision = await requestApproval(label)
            guard !isStopped(), !Task.isCancelled else {
                return (.text("Stopped before pressing “\(label)”.", isError: true), nil)
            }
            switch decision {
            case .approved, .notAsked:
                approval.asked = decision == .approved
                approval.grantedAt = DispatchTime.now().uptimeNanoseconds
                if let refused = lateRefusal(approval, element: el, at: "granted") { return (refused, nil) }
                return (nil, approval)
            case .denied:
                return (refuse(TaskHandback.refusal(declined: label), "Not pressed: the user declined “\(label)”. Leave this action undone; do not request it again unless the user asks."), nil)
            case .timedOut:
                return (.text("Not pressed: approval for “\(label)” timed out. Leave this action undone.", isError: true), nil)
            case .cancelled:
                return (.text("Not pressed: approval for “\(label)” was cancelled.", isError: true), nil)
            case .unavailable:
                return (.text("Not pressed: no background task approval is available for “\(label)”. Leave this action undone.", isError: true), nil)
            }
        }
    }

    /// Nil while the target is still the same window of the same process, whatever its title and frame.
    private func windowMismatch(_ bound: TargetWindow) -> String? {
        guard target.pid == bound.pid else { return "pid" }
        guard target.cgWindowID == bound.cgWindowID else { return "window_id" }
        guard CFEqual(target.axWindow, bound.axWindow) else { return "ax_window" }
        return nil
    }

    /// Nil while the approval still holds; otherwise the first check that no longer does, as a kind for the log.
    /// The checks and their order are the same as before the kinds were named (one short-circuit chain).
    private func approvalMismatch(_ approval: PressApproval, element: AXUIElement) -> String? {
        guard refreshWindow(&target) else { return "target_gone" }
        guard target.pid == approval.pid else { return "pid" }
        guard target.cgWindowID == approval.windowID else { return "window_id" }
        guard CFEqual(target.axWindow, approval.window) else { return "ax_window" }
        guard target.title == approval.windowTitle else { return "title" }
        guard target.frameCG == approval.windowFrame else { return "window_frame" }
        if let key = approval.key, let changed = keyMismatch(key) { return changed }
        if let approvalBindingOverride {
            guard approvalBindingOverride(element) else { return "binding" }
        } else {
            guard axFrame(element) == approval.elementFrame else { return "element_frame" }
        }
        if var now = readApprovedInfo?(element) ?? (approvalBindingOverride == nil ? axInfo(element) : nil) {
            // keyMismatch just found this button to be the default one still, so its own mark, which may be read from
            // the wrong window (`defaultPress`), doesn't count (#429). Everything else must be the same.
            if let button = approval.key?.button, CFEqual(button.element, element) { now.isDefaultButton = approval.info.isDefaultButton }
            guard now == approval.info else { return "element_info" }
        }
        if approvalBindingOverride != nil { return nil }
        guard isInSheet(element) == approval.inSheet else { return "in_sheet" }
        guard elementBelongsToTarget(element) else { return "detached" }
        guard approval.key != nil || axActions(element).contains(kAXPressAction) else { return "no_press_action" }
        return Self.isEnabled(element) == false ? "disabled" : nil
    }

    /// An element handle surviving a navigation or window switch is insufficient: it must still be attached
    /// to this exact target. Walk parents as well as AXWindow to accommodate controls inside sheets.
    private func elementBelongsToTarget(_ element: AXUIElement) -> Bool {
        if let window = AX.element(element, kAXWindowAttribute), CFEqual(window, target.axWindow) { return true }
        var current: AXUIElement? = element
        for _ in 0..<128 {
            guard let node = current else { return false }
            if CFEqual(node, target.axWindow) { return true }
            current = AX.element(node, kAXParentAttribute)
        }
        return false
    }

    private func snapshot(element: AXUIElement?, cropAroundCG: CGPoint?) async -> AXSnapshot {
        if let takeSnapshot { return takeSnapshot() }
        return await ActionVerifier.snapshot(target: target, element: element, cropAroundCG: cropAroundCG)
    }

    /// `counts`: a confirmed change here is a step that got somewhere, which a report after a refusal needs (#428).
    private func verify(before: AXSnapshot, element: AXUIElement?, cropAroundCG: CGPoint?, expecting: ActionVerifier.Expectation,
                        counts: Bool = false, focusAloneIsUnclear: Bool = false, press: Bool = false, ticks: Bool = false) async -> Verdict {
        let verdict = await readVerdict(before: before, element: element, cropAroundCG: cropAroundCG, expecting: expecting, focusAloneIsUnclear, press, ticks)
        if counts, case .confirmed = verdict { onConfirmed?() }
        return verdict
    }

    private func readVerdict(before: AXSnapshot, element: AXUIElement?, cropAroundCG: CGPoint?, expecting: ActionVerifier.Expectation, _ focusAloneIsUnclear: Bool, _ press: Bool, _ ticks: Bool) async -> Verdict {
        if let verifyOverride { return await verifyOverride(expecting) }
        let t = target
        // Electron echoes AX writes without applying them, and a Chromium window with no web tree has nothing to read: pixels only.
        let trustAX = t.toolkit != .electron && !t.pageUnreadable
        let scripted = takeSnapshot
        return await ActionVerifier.verify(before: before, expecting: expecting, pollMs: [80, 200, 400], hiddenMs: hiddenPollMs, trustAX: trustAX,
                                           focusAloneIsUnclear: focusAloneIsUnclear, press: press, ticks: ticks) {
            if let scripted { return scripted() }
            return await ActionVerifier.snapshot(target: t, element: element, cropAroundCG: cropAroundCG)
        }
    }

    /// Waits for the human's input to settle before posting to the target's process.
    private func clear() async -> Bool {
        if let clearOverride { return await clearOverride() }
        guard let monitor else { return true }
        // The person's own input comes first; a wait of a few seconds is quieter than a failure the model must retry.
        if await monitor.waitUntilClear(timeout: 1) { return true }
        caption("Waiting for you to pause…")
        return await monitor.waitUntilClear(timeout: 30)
    }
    private var busyResult: ToolResult { .text("Not done: the user is typing or holding the mouse right now. Wait a moment and try again.") }

    /// Nil when the window is still there; otherwise the result to hand back.
    func refreshTarget() -> ToolResult? {
        guard refreshWindow(&target) else { return .text("The target window closed. Nothing more was done.", isError: true) }
        space = target.space(maxLongEdge: maxLongEdge)
        monitor?.targetFrameCG = target.frameCG
        ghost?.attach(targetFrameCG: target.frameCG)
        if let s = shotFrameSize, abs(s.width - target.frameCG.width) > 2 || abs(s.height - target.frameCG.height) > 2 { markDirty(.resize) }
        return nil
    }

    private static let staleRefusal = ToolResult.text("Not done: the window changed since your last screenshot. Take a new screenshot before clicking by coordinates.")

    /// Nil when this click by coordinates may go on. A view changed only in its title gets one re-look per click
    /// (`TitleRecheck`): a capture of the target window, in memory only, compared with the last screenshot around the
    /// point; the view stays stale either way, so the next click looks again. Anything else refuses, as before. The
    /// log line names the reasons and the outcome, never the title.
    private func staleViewport(at cg: CGPoint) async -> ToolResult? {
        guard viewportDirty else { return nil }
        guard dirty == .title else {
            recheckLog("stale view: refused \(dirty.names)")
            return Self.staleRefusal
        }
        let outcome = await titleRecheck(at: cg)
        recheckLog("stale view: title re-check \(outcome.rawValue)")
        return outcome == .unchanged ? nil : Self.staleRefusal
    }

    private func titleRecheck(at cg: CGPoint) async -> TitleRecheck.Outcome {
        guard let before = lastRaw, let frame = before.frame else { return .noBaseline }
        let generation = captureGeneration
        let after: RawCapture?
        if let captureOverride { after = await captureOverride() }
        else if let w = await target.fetchSCWindow() { after = try? await ScreenCapture.captureWindow(w, backingScale: target.backingScale) }
        else { after = nil }
        // Anything that marked the view during the capture (a resize, the person's input, a new look) ends it.
        guard generation == captureGeneration, dirty == .title, !isStopped(), !Task.isCancelled else { return .changedDuringRecheck }
        guard let after else { return .captureFailed }
        guard let afterFrame = after.frame, abs(afterFrame.minX - frame.minX) <= 2, abs(afterFrame.minY - frame.minY) <= 2,
              abs(after.pixelsPerPoint - before.pixelsPerPoint) < 0.01 else { return .sizeChanged }
        let center = CGPoint(x: (cg.x - frame.minX) * before.pixelsPerPoint, y: (cg.y - frame.minY) * before.pixelsPerPoint)
        let half = Int((TitleRecheck.halfSidePt * before.pixelsPerPoint).rounded())
        return TitleRecheck.compare(before.image, after.image, centerPx: center, halfSidePx: half)
    }

    private func cgPoint(_ coord: Any?) -> CGPoint? {
        guard let arr = coord as? [Any], arr.count == 2,
              let x = (arr[0] as? NSNumber)?.doubleValue, let y = (arr[1] as? NSNumber)?.doubleValue else { return nil }
        return space.cg(fromModel: x, y)
    }

    private func updateGhost(at cg: CGPoint) {
        ghostCG = cg
        if let ghost {
            let top = ConflictMonitor.topWindow(atCG: cg, excludingPID: ProcessInfo.processInfo.processIdentifier)
            ghost.setVisible(GhostCursorPanel.shouldShow(topWindowAtPoint: top, targetWindowID: target.cgWindowID,
                                                         targetOnScreen: target.isOnScreen, targetMinimized: target.isMinimized))
            ghost.move(toCG: cg, animated: true)
        }
        let local = space.local(fromCG: cg)
        peek?.cursor = CGPoint(x: local.x / max(1, space.sizePt.width), y: local.y / max(1, space.sizePt.height))
    }

    private func sleep(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000))
    }

    // MARK: Accessibility helpers

    private func focusedElement() -> AXUIElement? { AX.element(target.axApp, kAXFocusedUIElementAttribute) }

    /// "Save", or the role in plain words when the control has no label (a text area, a checkbox).
    private func plainName(_ info: IrreversibleGuard.ElementInfo) -> String {
        if !info.label.isEmpty { return String(info.label.prefix(30)) }
        let role = (info.role ?? "control").replacingOccurrences(of: "AX", with: "")
        var words = ""
        for ch in role { if ch.isUppercase, !words.isEmpty { words += " " }; words.append(ch) }
        return words.lowercased()
    }

    func axInfo(_ el: AXUIElement) -> IrreversibleGuard.ElementInfo { Self.elementInfo(el) }

    static func elementInfo(_ el: AXUIElement) -> IrreversibleGuard.ElementInfo {
        var info = elementInfo(reading: { AX.string(el, $0) })
        info.isDefaultButton = SheetReading.live.isDefaultButton(el)
        readMenuPlace(el, into: &info)
        info.isWebNumberField = NumberField.isWebField(el, role: info.role)
        return info
    }

    /// What the element says about itself, by attribute name.
    static func elementInfo(reading string: (String) -> String?) -> IrreversibleGuard.ElementInfo {
        var info = IrreversibleGuard.ElementInfo()
        info.role = string(kAXRoleAttribute)
        info.subrole = string(kAXSubroleAttribute)
        info.title = string(kAXTitleAttribute)
        info.description = string(kAXDescriptionAttribute)
        info.domID = string("AXDOMIdentifier")
        info.value = string(kAXValueAttribute)
        info.isSecure = AX.isPasswordField(role: info.role, subrole: info.subrole)
        return info
    }

    /// #431: for a menu item only, whether it is in a web page's own menu and, if so, whether it is greyed out.
    private static func readMenuPlace(_ el: AXUIElement, into info: inout IrreversibleGuard.ElementInfo) {
        guard info.role == "AXMenuItem" else { return }
        info.inWebMenu = IrreversibleGuard.isInWebMenu(el, role: { AX.string($0, kAXRoleAttribute) }, parent: { AX.element($0, kAXParentAttribute) })
        guard info.inWebMenu else { return }
        info.menuItemEnabled = isEnabled(el)
    }

    /// A sheet, or a window whose subrole says dialog: Return there answers the dialog, not a message box.
    private func isInSheetOrDialog(_ el: AXUIElement) -> Bool { SheetReading.live.inSheetOrDialog(el) }

    private func isInSheet(_ el: AXUIElement) -> Bool { SheetReading.live.inSheet(el) }

    /// Frame in CG global coordinates (kAXPosition is already top-left CG).
    private func axFrame(_ el: AXUIElement) -> CGRect? {
        if let readFrame { return readFrame(el) }
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef, CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }

    private func axActions(_ el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success, let arr = names as? [String] else { return [] }
        return arr
    }

    private func axNumber(_ el: AXUIElement, _ attr: String) -> Double? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success, let n = ref as? NSNumber else { return nil }
        return n.doubleValue
    }

    @discardableResult
    private func axSet(_ el: AXUIElement, _ attr: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(el, attr as CFString, value) == .success
    }

    /// The scroll bar of the nearest scroll area around a point, and its value.
    private func scrollBar(atCG p: CGPoint, vertical: Bool) -> (bar: AXUIElement, value: Double)? {
        var el = target.element(atCG: p)
        var hops = 0
        while let cur = el, hops < 12 {
            if AX.string(cur, kAXRoleAttribute) == "AXScrollArea" {
                guard let bar = AX.element(cur, vertical ? kAXVerticalScrollBarAttribute : kAXHorizontalScrollBarAttribute),
                      let value = axNumber(bar, kAXValueAttribute) else { return nil }
                return (bar, value)
            }
            el = AX.element(cur, kAXParentAttribute)
            hops += 1
        }
        return nil
    }
}
