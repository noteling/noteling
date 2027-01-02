import FamiliarContracts
import AppKit
import Carbon.HIToolbox
import QuartzCore

/// Drives the mouse and keyboard for Claude's computer toolset. Coordinates from the model are screenshot pixels.
@MainActor
final class ComputerController {
    static let toolsetDefinition: [String: Any] = ["type": "computer_toolset_20260801"]
    static let findDefinition: [String: Any] = [
        "name": "find_on_screen",
        "description": "Find UI elements in the task window by their visible text (button labels, field names, menu items, link text) via Accessibility. Offscreen input permission still searches the task window. Only a full desktop-control grant searches the frontmost window. Returns each match's #id, role and center in screenshot pixel coordinates, whether a box is ticked and what a dropdown shows; in the background lane press it with click_element by id. Finds nothing in canvas-like content.",
        "input_schema": ["type": "object", "properties": [
            "query": ["type": "string", "description": "Text to look for, case-insensitive substring"],
            "queries": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": ActionLadder.maxQueries,
                        "description": "Background lane: up to 12 texts at once instead of query, e.g. every field label of a form; at most 48 #ids in all"],
        ]],
    ]
    static let doStepsDefinition: [String: Any] = [
        "name": "do_steps",
        "description": "Background lane: run 1 to 12 steps in a row on controls by #id from find_on_screen, then get one screenshot. Each step is {\"press\": id}, {\"type\": text, \"into\": id} (focus that field, then type), {\"choose\": option, \"in\": id} (a web page's dropdown, by the option's exact name; it waits for a pause of the user's) or {\"key\": combo}. Every step is verified like click_element and typing; the batch stops at the first step that isn't verified and says which steps did not run. A control that needs the user's approval is handled as in click_element, and the batch stops if the user declines. A key that changes nothing is noted and the batch goes on; it stops when the window is covered, so that the result can't be seen.",
        "input_schema": ["type": "object", "properties": [
            "steps": ["type": "array", "minItems": 1, "maxItems": ActionLadder.maxSteps, "items": ["type": "object", "properties": [
                "press": ["type": "integer", "description": "#id to press"],
                "type": ["type": "string", "description": "Text to type into the field named by into"],
                "into": ["type": "integer", "description": "#id of the text field for type"],
                "choose": ["type": "string", "description": "Exact name of the option to choose in the dropdown named by in"],
                "in": ["type": "integer", "description": "#id of the web page's dropdown (PopUpButton) for choose"],
                "key": ["type": "string", "description": "One key or combo, as for the computer key action"],
            ]]],
        ], "required": ["steps"]],
    ]
    static let targetWindowDefinition: [String: Any] = [
        "name": "target_window",
        "description": "Background lane: list the app windows Noteling can work in (id, app, title), or switch to one by id. The window that was in front when the user asked is the target by default; switch only when the task needs another app, then take a screenshot.",
        "input_schema": ["type": "object", "properties": ["select": ["type": "integer", "description": "Window id from the list; omit to just list"]]],
    ]
    static let clickElementDefinition: [String: Any] = [
        "name": "click_element",
        "description": "Background lane: press a control by its #id from find_on_screen. More reliable than clicking by pixels, and verified against the app's state.",
        "input_schema": ["type": "object", "properties": ["id": ["type": "integer", "description": "#id from find_on_screen"]], "required": ["id"]],
    ]
    static let sendMessageDefinition: [String: Any] = [
        "name": "send_message",
        "description": "Send an already typed chat message by pressing Return exactly once, when the app uses Return to send and has no usable Send button. Focus the composer and verify the conversation first. Provide the recipient name as shown in the composer/window and the exact complete draft. Rechecks the draft and observed context before Return; if the user wants to be asked first, it shows them for one-action approval in the task screen before that. Refuses unreadable or changed drafts/context. After dispatch inspect the conversation to verify delivery; never automatically retry an uncertain send. Not for forms, dialogs, terminals, or keyboard shortcuts.",
        "input_schema": ["type": "object", "properties": [
            "recipient": ["type": "string", "description": "Exact recipient or channel name visible in the window/composer label"],
            "message": ["type": "string", "description": "Exact complete text already in the focused message composer"],
        ], "required": ["recipient", "message"], "additionalProperties": false],
    ]
    static let askForMouseDefinition: [String: Any] = [
        "name": "ask_for_the_mouse",
        "description": "Background lane: ask to borrow the user's real mouse and keyboard when the background actions cannot do the job (a drag, a held button, a hover or context menu, a ⌘ shortcut). First try find_on_screen with click_element, clicking by coordinates, typing, or a keyboard route. Give a one-line reason. Wait for the task-screen answer (up to 45 s). Once granted you drive the real mouse and keyboard and coordinates are pixels of the whole display: always take a fresh screenshot first. The task's window is brought to the front once, when the loan starts; clicks and keys go only to that window, and nothing is sent while another one is in front. Call give_the_mouse_back as soon as that part is done. The loan does not approve sending/submitting or other consequential actions.",
        "input_schema": ["type": "object", "properties": ["reason": ["type": "string"]], "required": ["reason"]],
    ]
    static let giveMouseBackDefinition: [String: Any] = [
        "name": "give_the_mouse_back",
        "description": "Background lane: hand the mouse back to the user as soon as the foreground part is done, and carry on in the background.",
        "input_schema": ["type": "object", "properties": [:]],
    ]
    /// Shadows any pack script named open_url in this lane: a pack's opens the default browser, this one the target's.
    static let openURLDefinition: [String: Any] = [
        "name": "open_url",
        "description": "Background lane: open a web address in the app of the task's target window (the browser the task works in), without bringing it forward. The target window stays the same; take a screenshot afterwards, and if the page opened in another window of that browser, switch to it with target_window. http and https addresses only.",
        "input_schema": ["type": "object", "properties": ["url": ["type": "string", "description": "Full address including https://"]], "required": ["url"]],
    ]
    static let taskEndingDefinition: [String: Any] = [
        "name": "task_ending",
        "description": "Background lane: say that you are giving up before the task is done, right before your final reply. The task is then marked “Stopped partway” with your two lines above the reply. Use finished false when part of what the person asked for is still undone and you are about to stop: you couldn't find something, a page won't load, only they can sign in, or an approval timed out. Use finished true, with how, only when a step was refused and you still got the job done by an ordinary route to what the person asked for, and you saw that it worked. Another way is never the refused action through a different control or key, and a person's no always stands. Don't call it when the job is done with no step refused, when they only asked a question, when you skipped an extra nobody asked for, or when a check at the end was unclear (say that in the reply).",
        "input_schema": ["type": "object", "properties": [
            "finished": ["type": "boolean", "description": "false when part of the task is still undone; true when a step was refused and another way got it done"],
            "how": ["type": "string", "description": "With finished true: the way that worked, one short plain sentence, e.g. “Used the search box instead.”"],
            "stopped_at": ["type": "string", "description": "With finished false: where you stopped, one short plain sentence to the person, e.g. “I couldn't find Search by Id.”"],
            "next": ["type": "string", "description": "With finished false: what the person can do next, one short plain sentence, e.g. “Open the search menu.” Don't mention Noteling's own buttons."],
        ], "required": ["finished"]],
    ]
    static var backgroundDefinitions: [[String: Any]] { [targetWindowDefinition, clickElementDefinition, doStepsDefinition, sendMessageDefinition, askForMouseDefinition, giveMouseBackDefinition, openURLDefinition, taskEndingDefinition] }
    static let backgroundToolNames: Set<String> = ["target_window", "click_element", "do_steps", "send_message", "ask_for_the_mouse", "give_the_mouse_back", "open_url", "task_ending"]
    /// A pack script with this short name gives way to the built-in in the background lane.
    static func shadowedInBackground(scriptID: String) -> Bool {
        (scriptID.components(separatedBy: "__").last ?? scriptID) == "open_url"
    }
    nonisolated static let tag: Int64 = 0x5344_4B31   // marks our synthetic events (read from event monitors off the main actor)

    var maxLongEdge = 1568
    var hudEnabled = true
    var ghostEnabled = true                  // the purple cursor overlay in the background lane (off headless)
    var hideFromScreenShare = false
    var preciseClicks = false                // Config.backgroundDirectClicks; the SkyLight rung still needs its self-test
    /// Config.backgroundAsksFirst. Off (the app's default), the background lane finishes the job without stopping for a
    /// yes: guarded presses and sends go ahead and say so, and the mouse is borrowed as soon as the person pauses.
    /// On here so a controller built directly keeps the careful behaviour.
    var asksFirst = true
    var onCaption: ((String) -> Void)?
    var onBegin: (() -> Void)?
    /// Presentation adopts the request only when it attempts work, independently of native resource setup.
    var onBackgroundTaskBegin: (() -> Void)?
    var onEnd: (() -> Void)?
    /// #363: holds the bubble off screen for the whole background run (true) and lets it go in `end` on every path
    /// (false). Set once by the app; nil headless.
    var holdBubble: ((Bool) -> Void)?
    /// The background lane borrows the real mouse for a moment: true when entering the grant, false when leaving.
    var onGrant: ((Bool) -> Void)?
    /// Pack-declared irreversible controls and warning stickers for the current scene (set by the app per turn).
    var declaredIrreversible: [String] = []
    var warningNoteLabels: [String] = []
    /// A request can narrow presses further than the normal action-approval policy.
    var pressRefusal: ((IrreversibleGuard.ElementInfo) -> String?)? {
        didSet { ladder?.pressRefusal = pressRefusal }
    }

    /// Set by the app before a turn: foreground drives the real mouse; background drives one target window.
    var lane: Lane = .foreground
    /// The window the background lane works in. Set by the app before the turn (the window in front when the user asked).
    var target: TargetWindow?
    /// The task screen's live peek of the target window; nil headless.
    var peek: PeekFeed?

    private(set) var stopped = false
    /// The person's first no, else the first step this request's guard refused, in their words (#306). A refused task is
    /// not offered Keep going.
    private(set) var refusedBy: String?
    private var refusals = TaskRefusals()
    /// What the model reported it leaves undone (`task_ending`, #428), until it goes on or is refused something.
    private(set) var ending: TaskEnding?
    /// The card's line when the model reported that it finished by another route after a refusal; dropped as `ending` is.
    private(set) var otherWay: String?
    private var changesRunning = 0
    private(set) var active = false
    private var stopReason = ""
    private var screen: NSScreen = NSScreen.main ?? NSScreen.screens[0]
    /// What the model's screenshot pixels refer to: the display (foreground) or the target window (background).
    private(set) var space = CaptureSpace(originCG: .zero, sizePt: CGSize(width: 1, height: 1), pxPerPt: 1)
    private var lastRaw: RawCapture?
    private var expectedCursor: NSPoint?
    private var huds: [NSPanel] = []
    private var captions: [CATextLayer] = []
    private var monitors: [Any] = []
    private var beganAt = Date.distantPast

    // Background lane state
    private(set) var ladder: ActionLadder?
    private var ghost: GhostCursorPanel?
    private var conflict: ConflictMonitor?
    private var watch: TargetWatch?
    // A sheet that closes hands the task to what is under it (#454).
    /// Read while the sheets are open, nearest first; empty when the task works in an ordinary window.
    private var under: [TargetWindow.Under] = []
    private var worksInSheet: Bool { !under.isEmpty }
    private(set) var usedSince: Date?                   // the person's last input in one of the sheets
    private var sheetSettles: Task<Void, Never>?
    private var movedOn: String?                        // told to the model with its next result
    private var loanEndedWithSheet = false
    private var toolsRunning = 0
    /// Seams for tests: what is under a sheet, whether a window is still open, and whether Noteling may work in it.
    var readUnder: (TargetWindow) -> [TargetWindow.Under] = { $0.under(.live($0.axApp)) }
    var presence: (TargetWindow) -> TargetWindow.Presence = { $0.presence }
    var mayWorkIn: (TargetWindow) -> Bool = {
        TargetPolicy.refusal(bundleID: $0.bundleID, appName: $0.appName, focusedPath: $0.focusedPath()) == nil
    }
    private var warmUp: (target: TargetWindow, state: TargetWindow.AXWarmUp)?
    private var warmingPIDs: Set<pid_t> = []             // apps with a warm-up still in flight
    /// Holds a Chromium browser or Firefox target on through BrowserAccessibility's book for the whole task, so a hold
    /// let go just before (a typed question's page read) can't turn the page's tree off mid-task (#326 B).
    var browserHold = BrowserHold.none
    private var taskBrowser: pid_t?
    /// Seam for tests: the warm-up's AX work. Nil uses `TargetWindow.probeAccessibility`.
    var probeWarmUp: ((TargetWindow) async -> (warm: TargetWindow.AXWarmUp, degraded: Bool))?
    /// Seam for tests: the AX write a restore makes (target, flag, on). Nil writes to the target's app.
    var restoreSet: ((TargetWindow, String, Bool) -> AXError)?
    /// Apps whose warm-up restore failed: not warmed again (#393 r2). Process-wide unless a test swaps it.
    var warmUpBlocks = TargetWindow.WarmUpBlocks.shared
    /// Every warm-up flag a restore in this task could not confirm off (pid, bundle, flag, AXError).
    private(set) var unresolvedRestores: [TargetWindow.UnresolvedRestore] = []
    /// The app whose finished warm-up is stored for restore at the end of the task, if any.
    var storedWarmUpPID: pid_t? { warmUp?.target.pid }
    var warmUpInFlight: Bool { !warmingPIDs.isEmpty }
    /// The longest an AX-reading tool waits for a warm-up still in flight: the warm-up's own wait plus a margin.
    var warmUpWaitCap: TimeInterval = TargetWindow.webAreaWait + 1
    private var loanFrom: pid_t?                       // the app in front when the loan of the mouse started
    private var heldAt: CGPoint?                       // where the button went down and still is, while the mouse is on loan
    var clock: () -> Date = { Date() }                  // times a held key; replaced in tests
    private var heldKeys: [UUID: (code: CGKeyCode, flags: CGEventFlags)] = [:]   // down for a hold_key that is still running
    private var expectingActivation = false             // we are raising the target on purpose (peek click)
    private var actionRunning = false
    private var peekTimer: Task<Void, Never>?
    private var taskActivation = BackgroundTaskActivation()
    private var awake: StayAwake.Lease?                 // the display stays on while the background lane works
    private let actionApproval = BackgroundActionApproval()
    private var notice = TargetNotice()                 // told to the model on its next action
    private var pendingGrantNotice: String?             // a recoverable hand-back, separate from a task failure
    private var handoff: CheckedContinuation<Bool, Never>?
    private var handoffID: UUID?
    private var handoffTimeout: Task<Void, Never>?
    private var grantTask: Task<Void, Never>?
    private(set) var grantActive = false                // the human lent us the real mouse; foreground path for now
    var readMessageDraft: (TargetWindow) -> KeyboardMessageDraft? = KeyboardMessageDraft.capture
    /// open_url in the background lane; replaced in tests so no real app is opened.
    var linkOpener = TargetLinkOpener.live
    private var messageSendPending = false
    private var grantRevoked = false
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .hidSystemState)
        s?.userData = ComputerController.tag
        return s
    }()

    /// Where the cursor is; tests say it.
    var cursorNow: (() -> CGPoint?)?
    // Native event dispatch is replaceable for isolated controller transition tests.
    var dispatchEvent: (CGEvent) -> Void = { e in
        #if DEBUG
        RealInputCheck.beforeSending("ComputerController.dispatchEvent")
        #endif
        e.post(tap: .cghidEventTap)
    }
    /// #354: the system-wide keyboard focus read before each key on the mouse loan; replaceable in tests.
    var readForegroundFocus: () -> IrreversibleGuard.ForegroundFocus = ComputerController.systemFocus
    /// #429: the enabled default button of the window with keyboard focus, read just before each Return on the mouse
    /// loan; nil when there is none or it can't be read. Replaceable in tests.
    var readForegroundDefaultButton: () -> IrreversibleGuard.PointPress? = ComputerController.systemDefaultButton
    /// #357: what a click at a point (CG coordinates) would press, read just before each click on the mouse loan;
    /// replaceable in tests.
    var readPointPress: (CGPoint) -> IrreversibleGuard.PointPress = ComputerController.systemPointPress

    /// The topmost element at the point, system-wide (what the click would meet), then the first pressable element up
    /// from it, as `LiveHit` climbs. Each AX call waits at most 0.5 s.
    static func systemPointPress(_ p: CGPoint) -> IrreversibleGuard.PointPress {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        var found: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &found)
        if err == .noValue { return .nothing }
        guard err == .success, let hit = found else { return .unreadable }
        AXUIElementSetMessagingTimeout(hit, 0.5)
        var el = hit
        for _ in 0..<LivePress.climb {
            if LivePress.actions(el).contains(kAXPressAction) {
                // As the background lane's press check: a sheet (not any dialog) makes its default button ask.
                let (info, inSheet) = SheetReading.live.onLoan(ActionLadder.elementInfo(el), of: el)
                let hitInfo = ActionLadder.elementInfo(hit)
                let inner = !CFEqual(el, hit) && ["AXStaticText", "AXImage"].contains(hitInfo.role ?? "") ? hitInfo : nil
                return .control(info, inSheet: inSheet, inner: inner)
            }
            guard let parent = AX.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        return .nothing
    }

    static func systemFocus() -> IrreversibleGuard.ForegroundFocus {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &value)
        if err == .noValue { return .none }
        guard err == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .unreadable }
        let el = value as! AXUIElement
        let (info, inSheet) = SheetReading.live.onLoan(ActionLadder.elementInfo(el), of: el)
        return .field(info, inSheetOrDialog: inSheet || SheetReading.live.inSheetOrDialog(el), inSheet: inSheet,
                      inner: info.label.isEmpty ? innerLabel(el) : nil)
    }

    static func systemDefaultButton() -> IrreversibleGuard.PointPress? {
        let system = AXUIElementCreateSystemWide()
        let app = AX.element(system, kAXFocusedApplicationAttribute)
        let focus = AX.element(system, kAXFocusedUIElementAttribute)
        return SheetReading.live.defaultButtonOnLoan(focus: focus, focusedWindow: app.flatMap { AX.element($0, kAXFocusedWindowAttribute) },
                                                     ofWindow: { ActionLadder.defaultButton(of: $0) }) { el, sheet in
            let (info, inSheet) = SheetReading.live.onLoan(ActionLadder.elementInfo(el), of: el)
            return .control(info, inSheet: inSheet || sheet, inner: info.label.isEmpty ? innerLabel(el) : nil)
        }
    }

    /// The first named text or picture inside a control without a name of its own: a web "Send" button often carries
    /// its name only there. A click finds it under the pointer; a key has to look down.
    private static func innerLabel(_ el: AXUIElement) -> IrreversibleGuard.ElementInfo? {
        var queue = AX.children(el), seen = 0
        while !queue.isEmpty, seen < 20 {
            let next = queue.removeFirst()
            seen += 1
            let info = ActionLadder.elementInfo(next)
            if ["AXStaticText", "AXImage"].contains(info.role ?? ""), !info.label.isEmpty || !(info.value ?? "").isEmpty { return info }
            queue += AX.children(next)
        }
        return nil
    }

    /// #354: on the mouse loan, the refusal for a key, held key or typed text; nil when it may be posted (or no loan).
    /// `single` is false for a held or repeated key.
    /// `soFar` says what was already sent, when part of it was.
    private func loanRefusal(_ name: String, _ text: String, single: Bool = true, soFar: String? = nil) -> ToolResult? {
        guard grantActive else { return nil }
        let focus = readForegroundFocus()
        let declared = ladder?.declaredIrreversible ?? declaredIrreversible
        let warned = ladder?.warningNoteLabels ?? warningNoteLabels
        let typed = name == "type" || Self.typesAsCharacter(text)   // `press` types a literal " " or "\n" sent as a key
        let returns = typed ? text.contains(where: \.isNewline) : IrreversibleGuard.reachesDefaultButton(text, from: nil)
        let button = returns ? readForegroundDefaultButton()?.asDefaultButton : nil
        let why = typed
            ? IrreversibleGuard.foregroundTypeRefusal(text, focus: focus, defaultButton: button, single: single, asksFirst: asksFirst,
                                                      declared: declared, warningNoteLabels: warned)
            : IrreversibleGuard.foregroundKeyRefusal(text, focus: focus, defaultButton: button, single: single, asksFirst: asksFirst,
                                                     declared: declared, warningNoteLabels: warned)
        guard let why else { return nil }
        noteRefusal(TaskHandback.refusal(forbidden: why))
        return .refusal((soFar.map { "\($0). " } ?? "") + IrreversibleGuard.foregroundRefusalMessage(why))
    }

    /// #357: on the mouse loan, the refusal for a click at this point (CG coordinates); nil when it may be posted (or no loan).
    private func clickRefusal(at p: CGPoint) -> ToolResult? {
        guard grantActive else { return nil }
        guard let why = IrreversibleGuard.foregroundClickRefusal(readPointPress(p), asksFirst: asksFirst,
                                                                declared: ladder?.declaredIrreversible ?? declaredIrreversible,
                                                                warningNoteLabels: ladder?.warningNoteLabels ?? warningNoteLabels)
        else { return nil }
        noteRefusal(TaskHandback.refusal(forbidden: why))
        return .refusal(IrreversibleGuard.foregroundRefusalMessage(why))
    }

    // MARK: what is in front, on the mouse loan (#493)

    /// Replaceable in tests, so none reads or changes what is in front on this Mac.
    var loanFront: LoanFront = .live

    /// The answer when the click would not reach the task's window; nil when it would (or no loan).
    private func frontBlock(at p: CGPoint, _ what: String = "Not done") -> ToolResult? {
        guard grantActive, let target = ladder?.target, let block = loanFront.atPoint(target, p) else { return nil }
        return blocked(block, what)
    }

    /// The same for a key.
    private func frontBlock(_ what: String = "Not done") -> ToolResult? {
        guard grantActive, let target = ladder?.target, let block = loanFront.atKeys(target) else { return nil }
        return blocked(block, what)
    }

    /// Not an error: one ends all computer use of the turn.
    private func blocked(_ block: LoanFront.Block, _ what: String) -> ToolResult {
        Log.info("control: nothing sent, in front: \(block)")
        if block == .prompt { leaveGrant(reason: "macOS is asking you something") }
        return .text(LoanFront.told(block, what))
    }

    /// Which window is in front is read first, so another app's button is never named as the task's, and again last,
    /// because the guard's own reading takes time.
    private func pointRefusal(at p: CGPoint, clicks: Int = 1) -> ToolResult? {
        frontBlock(at: p) ?? (clicks > 1 ? openRefusal(loanFront.panelAtPoint(p)) : nil) ?? clickRefusal(at: p) ?? frontBlock(at: p)
    }

    /// Opening the selected file is the same act as pressing Open, which the loan refuses while asking first is on. Not
    /// an error, so the model can go on with single clicks.
    private func openRefusal(_ inFilePanel: @autoclosure () -> Bool?, _ what: String = "Not done") -> ToolResult? {
        guard grantActive, asksFirst, inFilePanel() != false else { return nil }
        Log.info("control: nothing sent, it could open or save a file in a panel")
        return .text(LoanFront.opensFile(what))
    }

    private func keyRefusal(_ name: String, _ text: String, single: Bool = true, _ what: String = "Not done", soFar: String? = nil) -> ToolResult? {
        frontBlock(what) ?? (name != "type" && IrreversibleGuard.opensSelectedFile(text) ? openRefusal(loanFront.panelAtKeys(), what) : nil)
            ?? loanRefusal(name, text, single: single, soFar: soFar) ?? frontBlock(what)
    }

    /// Back to the app that was in front before the loan, unless the person has gone elsewhere since.
    private func returnFromLoan(_ target: pid_t?) {
        defer { loanFrom = nil }
        guard let loanFrom, let target, loanFrom != target, loanFront.frontmost() == target else { return }
        loanFront.activate(loanFrom)
    }

    init() {}

    /// An already prepared, in-memory background session. Native monitors, windows,
    /// and application activation are owned by begin() in the normal app path.
    init(backgroundSession: ActionLadder, mouseGranted: Bool) {
        lane = .background
        target = backgroundSession.target
        ladder = backgroundSession
        space = backgroundSession.space
        active = true
        grantActive = mouseGranted
        backgroundSession.isStopped = { [weak self, weak backgroundSession] in
            guard let self, let backgroundSession else { return true }
            return !self.active || self.stopped || self.ladder !== backgroundSession
        }
        wireApproval(backgroundSession)
        wireProgress(backgroundSession)
    }

    private func wireProgress(_ l: ActionLadder) {
        l.onConfirmed = { [weak self] in self?.refusals.worked = true }
        l.onSent = { [weak self] in self?.refusals.lookOwed = true }
    }

    /// The one approval path for a guarded press, single step or do_steps: asking first off presses without asking,
    /// on asks in the task screen.
    private func wireApproval(_ l: ActionLadder) {
        l.requestApproval = { [weak self, weak l] label in
            guard let self, let l, self.active, !self.stopped, self.ladder === l, !l.sheetClosed else { return .cancelled }
            if !self.asksFirst {
                self.caption("Pressing “\(label)”")
                Log.info("control: pressed guarded “\(label)” without asking (smooth)")
                return .notAsked
            }
            return await self.actionApproval.request(label: label, on: self.peek)
        }
    }

    // MARK: session

    func reset() {
        if grantActive { leaveGrant(reason: "New request") }
        grantRevoked = false; pendingGrantNotice = nil
        stopped = false; stopReason = ""; taskActivation.reset()
        refusedBy = nil; refusals = TaskRefusals()
        dropReport()
    }

    func noteRefusal(_ refusal: TaskRefusal) {
        if refusedBy == nil || (refusal.byPerson && !refusals.byPerson) { refusedBy = refusal.line }
        refusals.add(refusal)
        dropReport()
    }

    private func dropReport() { ending = nil; otherWay = nil }

    // MARK: the model's report that it gives up partway (#428)

    /// The tools that only look or tidy up. Any other call is going on with the task, even one that then fails.
    static let onlyLooks: Set<String> = TurnEnd.looks.union(["look_at_screen", "read_screen", "find_on_screen",
                                                              "target_window", "give_the_mouse_back", "task_ending"])

    /// Runs one tool call. One that may change something makes an earlier report out of date.
    func tool(_ name: String, _ run: () async -> ToolResult) async -> ToolResult {
        if let told = await beforeTool(name) { return told }
        toolsRunning += 1
        let result = await runTool(name, run)
        toolsRunning -= 1
        return await afterTool(name, result)
    }

    private func runTool(_ name: String, _ run: () async -> ToolResult) async -> ToolResult {
        if Self.onlyLooks.contains(name) {
            let owed = refusals.lookOwed
            let result = await run()
            if owed, refusals.lookOwed, Self.showsWindow(name, result) { refusals.lookOwed = false; refusals.worked = true }
            return result
        }
        dropReport()
        changesRunning += 1
        defer { changesRunning -= 1 }
        return await run()
    }

    /// The window as it is now reached the model. A zoom may enlarge an earlier picture, so it doesn't count.
    private static func showsWindow(_ name: String, _ result: ToolResult) -> Bool {
        switch name {
        case "screenshot", "look_at_screen": return !result.isError && result.content is [[String: Any]]
        case "read_screen": return !result.isError
        default: return false
        }
    }

    /// `finished` false files the task "Stopped partway" with these lines. True, after a guard refused a step, files it
    /// as a result with a line saying so; it needs a confirmed step since the last refusal, and nobody's no.
    func taskEnding(_ input: [String: Any]) -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard changesRunning == 0 else { return .text("Not noted: another step is still running. Look at how it ended, then report.", isError: true) }
        dropReport()
        if input["finished"] as? Bool == true { return finishedAnotherWay(TaskEnding.line(input["how"] as? String)) }
        guard input["finished"] as? Bool == false,
              let left = TaskEnding(stoppedAt: input["stopped_at"] as? String, next: input["next"] as? String) else {
            return .text("Not noted: finished false needs stopped_at and next, each one short line. If nothing is left, just reply.", isError: true)
        }
        ending = left
        Log.info("control: the model reported that it stops partway")
        return .text("Noted. Now reply. If you go on with the task instead, this is dropped: call task_ending again if you still stop partway.")
    }

    private func finishedAnotherWay(_ how: String?) -> ToolResult {
        guard refusedBy != nil else { return .text("Nothing to note. Just reply.") }
        guard !refusals.stand else {
            return .text("Not noted: \(refusals.byPerson ? "the person said no to a step" : "a password field is theirs to fill in"), so the task stays marked as not finished. Just reply.")
        }
        guard let how else { return .text("Not noted: a step was refused, so say in how, one short line, which way got the job done.", isError: true) }
        guard !refusals.lookOwed else { return .text("Not noted: look at the window first. If it shows the job is done, report then.", isError: true) }
        guard refusals.worked else { return .text("Not noted: no step since the refused one was confirmed to work. Just reply and say what is left.", isError: true) }
        otherWay = TaskHandback.otherWay(refused: refusals.steps, how: how)
        Log.info("control: the model reported that it finished another way after a refusal")
        return .text("Noted. Now reply. If you go on with the task instead, this is dropped.")
    }

    func begin() {
        guard !active else { return }
        if lane == .background, let target { beginBackground(target) } else { beginForeground() }
    }

    private func beginForeground() {
        active = true
        stopped = false
        beganAt = Date()
        screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        space = .display(screen, maxLongEdge: maxLongEdge)
        expectedCursor = nil
        if hudEnabled { showHUD() }
        installAbortMonitor()
        onBegin?()
        Log.info("control: began on \(Int(screen.frame.width))x\(Int(screen.frame.height))pt, scale \(String(format: "%.3f", scale))")
    }

    /// The background lane: no HUD, no real cursor. A ladder per target window, a ghost cursor, a conflict monitor that
    /// only minds the target window, and a watch on the window itself.
    private func beginBackground(_ t: TargetWindow) {
        taskActivation.reset()
        active = true
        stopped = false
        beganAt = Date()
        // Posted events are no activity to macOS: without this the display idles, the screen locks and the job dies.
        awake = StayAwake.shared.hold("Noteling is working in \(t.appName) in the background")
        var target = t
        target.sharedWithHuman = Self.humanInAnotherWindow(of: target)
        let l = ActionLadder(target: target, maxLongEdge: maxLongEdge)
        l.isStopped = { [weak self, weak l] in
            guard let self, let l else { return true }
            return !self.active || self.stopped || self.ladder !== l
        }
        l.caption = { [weak self] in self?.caption($0) }
        l.peek = peek
        l.declaredIrreversible = declaredIrreversible
        l.warningNoteLabels = warningNoteLabels
        l.pressRefusal = pressRefusal
        l.onRefused = { [weak self] line in self?.noteRefusal(line) }
        l.asksFirst = asksFirst
        l.holdPageTrees = { [browserHold] pid in browserHold.holdPID(pid).map { held in { browserHold.release(held) } } }
        wireApproval(l)
        wireProgress(l)
        if ghostEnabled {
            let g = GhostCursorPanel(hideFromScreenShare: hideFromScreenShare)
            g.attach(targetFrameCG: target.frameCG)
            ghost = g
            l.ghost = g
        }
        ladder = l
        space = l.space
        bindTarget(target)
        if let peek {
            peek.reset()
            peek.phase = .working
            peek.appName = target.appName
            peek.windowTitle = target.title
            peek.caption = "Getting started"
            peek.startedAt = Date()
            peek.onStop = { [weak self] in self?.stop(reason: "you asked") }
            peek.onRaise = { [weak self] in self?.raiseTarget() }
            startPeekTimer()
        }
        if PageReader.treeWhenListened.contains(target.bundleID) { taskBrowser = browserHold.holdPID(target.pid) }
        if target.toolkit == .chromium || target.toolkit == .electron { startWarmUp(l) }
        if preciseClicks {
            // The rung is the ladder's to use; the readiness check is warmed here and repeated at the first click if
            // it was deferred (Noteling active at this moment, as right after a request typed into it).
            l.preciseClicks = true
            Task { _ = await SkyLightClick.shared.prepare(flagOn: true) }
        }
        holdBubble?(true)
        onBegin?()
        Log.info("control: began background on \(target.appName) “\(target.title.prefix(60))” \(Int(target.frameCG.width))x\(Int(target.frameCG.height))pt \(target.toolkit.rawValue)\(target.sharedWithHuman ? " shared-with-human" : "")")
    }

    /// Restores one warm-up and keeps whatever it could not confirm off in `unresolvedRestores`.
    @discardableResult
    func restoreWarmUp(_ t: TargetWindow, _ w: TargetWindow.AXWarmUp) -> [TargetWindow.UnresolvedRestore] {
        let set = restoreSet.map { s in { (flag: String, on: Bool) in s(t, flag, on) } }
        let unresolved = t.restoreAccessibility(w, blocks: warmUpBlocks, set: set)
        unresolvedRestores += unresolved
        return unresolved
    }

    /// The warm-up part of a target_window switch (#356): restore the old app's stored warm-up when it is a
    /// different app, make `t` the ladder's target, and warm its app if the plan says so (never a blocked app).
    /// Returns what the restore could not confirm off.
    func switchWarmUp(_ ladder: ActionLadder, to t: TargetWindow) -> [TargetWindow.UnresolvedRestore] {
        var t = t
        let plan = WarmUpSwitch.onSelect(stored: warmUp?.target.pid, pending: warmingPIDs,
                                         oldPID: ladder.target.pid, newPID: t.pid,
                                         newNeedsWarm: t.toolkit == .chromium || t.toolkit == .electron)
        var unresolved: [TargetWindow.UnresolvedRestore] = []
        if plan.restoreStored, let w = warmUp { unresolved = restoreWarmUp(w.target, w.state); warmUp = nil }
        if plan.carryDegraded { t.axDegraded = ladder.target.axDegraded }
        ladder.target = t
        if plan.warmNew { startWarmUp(ladder) }   // its Task runs after the caller finishes binding the target
        return unresolved
    }

    /// Warm up the ladder's current target's app once, off the action path. The result is kept only if the task is
    /// still on that app when it finishes (WarmUpSwitch.keepFinished); otherwise it is restored at once.
    func startWarmUp(_ l: ActionLadder) {
        let pid = l.target.pid
        if warmUpBlocks.isBlocked(pid) {
            Log.info("control: no warm-up for \(l.target.appName): an earlier restore failed in this run")
            return
        }
        warmingPIDs.insert(pid)
        Task { [weak self, weak l] in
            guard let self, let l, self.ladder === l else { self?.warmingPIDs.remove(pid); return }
            var t = l.target
            let (w, degraded): (TargetWindow.AXWarmUp, Bool)
            if let probe = self.probeWarmUp { (w, degraded) = await probe(t) } else { (w, degraded) = await t.probeAccessibility(blocks: self.warmUpBlocks) }
            t.axDegraded = degraded
            self.warmingPIDs.remove(pid)
            guard self.active, !self.stopped, self.ladder === l,
                  WarmUpSwitch.keepFinished(warmedPID: t.pid, warmedWindow: t.cgWindowID,
                                            currentPID: l.target.pid, currentWindow: l.target.cgWindowID) else {
                self.restoreWarmUp(t, w)
                return
            }
            self.warmUp = (t, w)
            l.target.axDegraded = t.axDegraded
            if l.target.pageUnreadable { Log.info("control: \(t.appName) exposes no web accessibility tree; coordinates only") }
        }
    }

    /// The actions whose checks read the control they are about to hit. In Chrome a click 1.6 s after the warm-up began
    /// found no control yet and went to the bare point, where nothing asks before a guarded button is pressed.
    static let needsTheControls: Set<String> = ["left_click", "double_click", "triple_click", "type", "key", "hold_key"]

    /// #326: what reads the target's AX tree (find_on_screen, click_element, do_steps, `needsTheControls`) waits for its app's
    /// warm-up while it is still in flight, up to `warmUpWaitCap`; in the a-runs the first search ran ~50 ms after
    /// the warm-up began and found nothing. Past the cap they go on with whatever tree there is.
    private func awaitWarmUp() async {
        guard let pid = ladder?.target.pid, warmingPIDs.contains(pid) else { return }
        let started = Date()
        while warmingPIDs.contains(pid), Date().timeIntervalSince(started) < warmUpWaitCap, !stopped, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        Log.info("control: waited \(ms) ms for the AX warm-up\(warmingPIDs.contains(pid) ? "; still running, going on" : "")")
    }

    /// Conflict monitor and window watch for one target; also used when the model switches target mid-job.
    /// `keeping`: what is left under the sheet the task moves down to; nothing else about the person's or the task's
    /// last input is forgotten then.
    private func bindTarget(_ target: TargetWindow, keeping rest: [TargetWindow.Under]? = nil) {
        conflict?.remove()
        watch?.stop()
        ladder?.sheetClosed = false
        if let rest { under = rest } else { forgetSheets(); rememberUnder(target) }
        let m = ConflictMonitor(target: target,
                                recordOutstanding: { SkyLightClick.shared.recordOutstanding },
                                expectingActivation: { [weak self] in self?.expectingActivation ?? false },
                                onStop: { [weak self] r in self?.stop(reason: r) },
                                onDirty: { [weak self] in self?.personTouchedTarget() },
                                // The view is marked stale (onDirty), so the next action by position asks for a
                                // fresh look; a notice here would come back as an error and end the model's batch.
                                onYield: { [weak self] _ in self?.caption("You're in \(target.appName) — I'll carry on when you pause") },
                                onAbortRecord: { [weak self] in if let t = self?.ladder?.target { SkyLightClick.shared.abortRecord(target: t) } })
        m.sheetsUnder = Set(under.filter(\.isSheet).map(\.window.cgWindowID))
        m.onUse = { [weak self] in self?.personUsedTheTarget() }
        m.install()
        conflict = m
        ladder?.monitor = m
        watch = TargetWatch(target: target) { [weak self] ev in self?.targetEvent(ev) }
    }

    /// The human is in the target's app but in another of its windows: posted keys would land in their window, so
    /// the ladder keeps to Accessibility writes. Sitting in the target window itself is the normal case (they just
    /// asked from the pad) and is not a conflict.
    private static func humanInAnotherWindow(of t: TargetWindow) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == t.pid else { return false }
        guard let focused = AX.element(t.axApp, kAXFocusedWindowAttribute) else { return false }
        return !CFEqual(focused, t.axWindow)
    }

    /// The person's own input in the target window (ConflictMonitor): the view is stale for a reason no re-look clears.
    func personTouchedTarget() { ladder?.markDirty(.input) }

    func targetEvent(_ ev: TargetEvent) {
        guard active, lane == .background else { return }
        switch ev {
        case .destroyed:
            if worksInSheet { sheetClosed() } else { stop(reason: Self.windowClosed) }
        case .appTerminated:
            stop(reason: Self.windowClosed)
        case .focusedWindowChanged:
            if let ladder {
                let shared = Self.humanInAnotherWindow(of: ladder.target)
                if shared != ladder.target.sharedWithHuman {
                    ladder.target.sharedWithHuman = shared
                    Log.info("control: human \(shared ? "moved to another" : "is back in the target") window of \(ladder.target.appName)")
                }
            }
        case .titleChanged(let t):
            peek?.windowTitle = t
            ladder?.markDirty(.title)
        case .resized, .sheetCreated, .windowCreated, .minimized, .deminiaturized:
            ladder?.markDirty(ev == .resized ? .resize : ev == .sheetCreated ? .sheet : ev == .windowCreated ? .window : .minimize)
            if ev == .sheetCreated || ev == .windowCreated { notice.windowAppeared(in: ladder?.target.appName) }
        case .moved:
            if let f = ladder?.target.frameCG { ghost?.attach(targetFrameCG: f) }
        case .appActivated, .appHidden, .spaceChanged:
            break   // the conflict monitor decides what a human activation means
        }
        Log.info("control: target event \(ev)")
    }

    // MARK: the task's sheet closed (#454)

    private static let windowClosed = "the window closed"

    func rememberUnder(_ target: TargetWindow) { under = readUnder(target) }

    func personUsedTheTarget() { usedSince = Date() }

    private func forgetSheets() {
        sheetSettles?.cancel(); sheetSettles = nil
        under = []; usedSince = nil; movedOn = nil; loanEndedWithSheet = false
    }

    /// Nothing more may go out for the sheet: an open question ends unanswered, and so does a loan of the mouse. What
    /// happens to the task is decided a moment later, because the person's own click or key can be reported after the
    /// sheet they closed with it.
    private func sheetClosed() {
        guard let ladder, active, !stopped, !ladder.sheetClosed else { return }
        ladder.sheetClosed = true
        actionApproval.cancel()
        resolveHandoff(false)
        if peek?.phase == .stopped { peek?.phase = .working }   // a cancelled question shows the task as stopped
        if grantActive { grantRevoked = true; loanEndedWithSheet = true; leaveGrant(reason: "The sheet closed") }
        sheetSettles = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self, !Task.isCancelled else { return }
            self.sheetSettles = nil
            if self.personClosedSheet { self.stop(reason: Self.windowClosed) } else { self.moveOn() }
        }
    }

    /// Their input in any of the sheets came after the task's last one, or so close before it that it may have closed the sheet first.
    private var personClosedSheet: Bool {
        guard let used = usedSince else { return false }
        return ladder?.lastSent.map { used > $0.addingTimeInterval(-0.5) } ?? true
    }

    /// To the first one down that is still open. Only a sheet known to be closed is skipped. Never while a step is
    /// running: that step belongs to the closed sheet.
    private func moveOn() {
        guard let ladder, active, !stopped, ladder.sheetClosed, sheetSettles == nil, toolsRunning == 0 else { return }
        let place = under.firstIndex { !($0.isSheet && presence($0.window) == .closed) }
        guard let place, var next = Optional(under[place].window), presence(next) == .open, ladder.refreshWindow(&next), mayWorkIn(next) else {
            stop(reason: Self.windowClosed)
            return
        }
        next.sharedWithHuman = Self.humanInAnotherWindow(of: next)
        grantRevoked = false; pendingGrantNotice = nil
        _ = switchWarmUp(ladder, to: next)
        let isSheet = under[place].isSheet
        workIn(ladder.target, ladder, keeping: Array(under[(place + 1)...]))
        let name = "the \(isSheet ? "sheet" : "window") under it\(next.title.isEmpty ? "" : ", “\(next.title.prefix(60))”")"
        movedOn = "The sheet closed. This task now works in \(name). \(loanEndedWithSheet ? "You no longer have the mouse. " : "")Earlier positions and element ids don't count any more. Take a screenshot."
        caption("Carrying on in \(next.appName)")
        Log.info("control: sheet closed, carrying on in the \(isSheet ? "sheet" : "window") under it")
        guard ladder.captureOverride == nil else { return }
        Task { [weak self] in   // the task card's picture needs it before the next screenshot
            let window = await next.fetchSCWindow()
            if let l = self?.ladder, l.target.cgWindowID == next.cgWindowID { l.target.setSCWindow(window) }
        }
    }

    /// The closing may not have been reported yet, or not at all.
    private func settleClosedSheet() async {
        for _ in 0...8 {
            if let target = ladder?.target, worksInSheet, ladder?.sheetClosed == false, presence(target) == .closed { sheetClosed() }
            guard ladder?.sheetClosed == true else { return }
            await sheetSettles?.value
            moveOn()   // to a sheet that may have closed before the new watch began
            if ladder?.sheetClosed == true || stopped { return }   // another step is still running
        }
    }

    /// A step the model chose for the sheet is not done in the window under it.
    private func beforeTool(_ name: String) async -> ToolResult? {
        guard worksInSheet || movedOn != nil else { return nil }
        await settleClosedSheet()
        guard !stopped, !Self.onlyLooks.contains(name) else { return nil }
        if ladder?.sheetClosed == true { return .text("Not done: the sheet closed. Take a screenshot.") }
        guard let line = movedOn else { return nil }
        movedOn = nil; loanEndedWithSheet = false
        return .text("Not done. \(line)")
    }

    /// The step's own result, with what happened to its sheet. Not an error: one ends all computer use of the turn.
    private func afterTool(_ name: String, _ result: ToolResult) async -> ToolResult {
        guard worksInSheet || movedOn != nil else { return result }
        let wasStopped = stopped
        await settleClosedSheet()
        if stopped { return wasStopped ? result : .text("Stopped.", isError: true) }
        guard let line = movedOn else { return result }
        movedOn = nil; loanEndedWithSheet = false
        var told = result
        if let blocks = result.content as? [[String: Any]] { told.content = blocks + [["type": "text", "text": line]] }
        else { told.content = "\(result.content as? String ?? "")\n\(line)" }
        told.isError = result.isError && result.refused
        return told
    }

    private func raiseTarget() {
        guard let t = ladder?.target else { return }
        expectingActivation = true
        NSRunningApplication(processIdentifier: t.pid)?.activate()
        AXUIElementPerformAction(t.axWindow, kAXRaiseAction as CFString)
        Task { [weak self] in try? await Task.sleep(nanoseconds: 1_000_000_000); self?.expectingActivation = false }
    }

    private func startPeekTimer() {
        peekTimer?.cancel()
        peekTimer = Task { [weak self] in
            while let self, self.active, !Task.isCancelled {
                if self.grantActive {
                    try? await Task.sleep(nanoseconds: 300_000_000); continue
                }
                guard let iv = PeekCadence.interval(phase: self.peek?.phase ?? .idle, actionRunning: self.actionRunning) else {
                    try? await Task.sleep(nanoseconds: 300_000_000); continue
                }
                await self.ladder?.peekCapture()
                try? await Task.sleep(nanoseconds: UInt64(iv * 1_000_000_000))
            }
        }
    }

    func end() {
        actionApproval.cancel()
        let wasActive = active
        active = false
        holdBubble?(false)
        awake?.end(); awake = nil
        grantRevoked = false; pendingGrantNotice = nil
        if let t = ladder?.target, SkyLightClick.shared.recordOutstanding { SkyLightClick.shared.abortRecord(target: t) }
        guard wasActive else { return }
        letGo()
        if grantActive { leaveGrant(reason: "done") }
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        for p in huds { p.orderOut(nil) }
        huds.removeAll()
        captions.removeAll()
        // Background pieces
        peekTimer?.cancel(); peekTimer = nil
        resolveHandoff(false)
        conflict?.remove(); conflict = nil
        watch?.stop(); watch = nil
        ghost?.hide(); ghost = nil
        if let w = warmUp { restoreWarmUp(w.target, w.state) }
        warmUp = nil
        if let pid = taskBrowser { taskBrowser = nil; browserHold.release(pid) }   // after the restore: the book decides off
        if let peek, lane == .background, ladder != nil { peek.phase = stopped ? .stopped : .done }
        forgetSheets()
        ladder = nil
        notice.clear()
        onEnd?()
        Log.info("control: ended\(stopped ? " (stopped: \(stopReason))" : "")")
    }

    func stop(reason: String) {
        actionApproval.cancel()
        guard active, !stopped else { return }
        letGo()
        stopped = true
        stopReason = reason
        if let t = ladder?.target, SkyLightClick.shared.recordOutstanding { SkyLightClick.shared.abortRecord(target: t) }
        caption("Stopped (\(reason))")
        ghost?.hide()
        resolveHandoff(false)
        Log.info("control: stop requested: \(reason)")
    }

    /// Summary for the receipt note.
    var summary: (steps: Int, appName: String)? {
        guard let ladder else { return nil }
        return (ladder.step, ladder.target.appName)
    }

    /// The foreground lane's monitor: any human input ends the session, or, while the human has lent us the mouse,
    /// hands it back.
    private func installAbortMonitor() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
        let handler: (NSEvent) -> Void = { [weak self] e in
            guard let self, self.active, !self.stopped else { return }
            if let cg = e.cgEvent, cg.getIntegerValueField(.eventSourceUserData) == Self.tag { return }   // ours
            if Date().timeIntervalSince(self.beganAt) < 0.5 { return }                                     // settle time
            switch e.type {
            case .keyDown:
                self.humanInput(e.keyCode == 53 ? "Escape" : "keyboard")
            case .mouseMoved, .leftMouseDragged:
                let here = NSEvent.mouseLocation
                if let exp = self.expectedCursor, hypot(here.x - exp.x, here.y - exp.y) < 6 { return }
                if self.expectedCursor == nil { return }   // we haven't moved the mouse yet; ignore drift
                self.humanInput("mouse moved")
            default:
                self.humanInput("mouse")
            }
        }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { e in handler(e); return e }) { monitors.append(l) }
    }

    func humanInput(_ reason: String) {
        if grantActive {
            if reason != "mouse moved" { personUsedTheTarget() }
            grantRevoked = true
            pendingGrantNotice = "The user took the mouse back (\(reason)); foreground mouse and keyboard control ended. The background task is still active. The previous action may have partly run: do not repeat it automatically. Take a fresh screenshot of the task window before continuing in the background. If the remaining work needs foreground control, explain what is left."
            Log.info("control: mouse grant revoked (\(reason))")
            leaveGrant(reason: "You took the mouse back")
        } else {
            stop(reason: reason)
        }
    }

    // MARK: the mouse on loan (background lane → a short foreground stint)

    func askForMouse(_ input: [String: Any]) async -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard lane == .background, active, ladder != nil else { return .text("You already have the mouse: this is the foreground lane.", isError: true) }
        if grantActive { return .text("You already have the mouse. Do the foreground part now, then give_the_mouse_back.", isError: true) }
        guard let peek else { return Self.mouseNotBorrowed }
        beginBackgroundTaskIfNeeded(for: "ask_for_the_mouse")
        let requestWindow = ladder?.target.cgWindowID
        let reason = (input["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Smooth: no question; the loan starts as soon as they pause, so it doesn't land in the middle of their own
        // clicking or typing.
        let unasked: Bool
        if asksFirst {
            unasked = false
        } else {
            caption("Borrowing the mouse when you pause…")
            unasked = await Self.waitForPause(seconds: Self.pauseBeforeBorrowing, upTo: 20) { [weak self] in
                guard let self else { return true }
                return !self.active || self.stopped || Task.isCancelled || self.ladder?.sheetClosed == true
            }
        }
        if unasked { Log.info("control: borrowing input without asking (smooth)") }
        peek.phase = .asking(reason.isEmpty ? "for something only the real mouse can do" : reason)
        if !unasked { caption("Asking for the mouse") }
        let requestID = UUID()
        let allowed = unasked ? true : await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled { c.resume(returning: false); return }
                handoff = c
                handoffID = requestID
                peek.onGoAhead = { [weak self] in self?.resolveHandoff(true, requestID: requestID) }
                peek.onNotNow = { [weak self] in self?.resolveHandoff(false, requestID: requestID) }
                handoffTimeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
                    self?.resolveHandoff(false, requestID: requestID)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.resolveHandoff(false, requestID: requestID) }
        }
        func without(_ result: ToolResult) -> ToolResult {
            peek.phase = stopped ? .stopped : .working
            caption("Carrying on without the mouse")
            return result
        }
        func stillWanted() -> Bool {
            active && !stopped && !Task.isCancelled && ladder?.sheetClosed == false && ladder?.target.cgWindowID == requestWindow
        }
        guard allowed, stillWanted(), let target = ladder?.target else { return without(Self.mouseNotBorrowed) }
        // The only time it is brought forward: later, something else in front may be where the person went.
        caption("Bringing \(target.appName) forward")
        loanFrom = loanFront.frontmost()
        expectingActivation = true
        let inFront = await loanFront.bringForward(target)
        Task { [weak self] in try? await Task.sleep(nanoseconds: 1_000_000_000); self?.expectingActivation = false }
        guard stillWanted(), inFront == nil, ladder?.refreshTarget() == nil else {
            returnFromLoan(target.pid)
            guard stillWanted(), let inFront else { return without(Self.mouseNotBorrowed) }
            Log.info("control: no loan, the window didn't come forward, in front: \(inFront)")
            return without(Self.windowNotForward(inFront))
        }
        enterGrant()
        return Self.mouseBorrowed(asked: !unasked)
    }

    /// Without the mouse for any reason: a no, no answer in time, no task screen to ask on, or another target window.
    static let mouseNotBorrowed = ToolResult.text("You didn't get the mouse. Do what you can in the background, or stop and say what is left to do by hand.", isError: true)

    /// The loan didn't start because the task's window stayed behind.
    static func windowNotForward(_ block: LoanFront.Block) -> ToolResult {
        let front = switch block {
        case .app(let name) where !name.isEmpty: "\(name) stayed in front"
        case .otherWindow(let app): "another window of \(app) stayed in front"
        case .prompt: "macOS is asking the user something"
        default: "it couldn't be confirmed that it is in front"
        }
        return .text("You didn't get the mouse: the task's window was asked to come forward, but \(front). Do what you can in the background, or stop, tell the user this and say what is left to do by hand.", isError: true)
    }

    /// `asked` is false when the loan started on its own because asking first is off, so nothing may say they agreed.
    static func mouseBorrowed(asked: Bool) -> ToolResult {
        .text((asked ? "The user handed you the mouse." : "You borrowed the mouse without asking. The user was not asked, because asking first is turned off in Settings. Don't say they agreed to it.")
              + " The task's window was brought to the front. Clicks and keys go only to that window. Take a screenshot first: coordinates are now pixels of the whole display. Do the foreground part in one go, then call give_the_mouse_back.")
    }

    /// How long the person's hands must have been still before a loan of the real mouse starts on its own.
    static let pauseBeforeBorrowing: TimeInterval = 1.5

    /// Waits until no mouse or key input has come for `seconds`, for at most `upTo`; true once it has.
    static func waitForPause(seconds: TimeInterval, upTo limit: TimeInterval, cancelled: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(limit)
        while Date() < deadline {
            if cancelled() { return false }
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
            if idle >= seconds { return true }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }

    func giveMouseBack() -> ToolResult {
        guard grantActive else { return .text("You don't have the mouse right now.", isError: true) }
        leaveGrant(reason: "Back in the background")
        return .text("Thanks. You're back in the background lane: coordinates are pixels of the window capture again. Take a screenshot.")
    }

    private func resolveHandoff(_ allowed: Bool, requestID: UUID? = nil) {
        if let requestID, handoffID != requestID { return }
        handoffTimeout?.cancel(); handoffTimeout = nil
        guard let c = handoff else { return }
        handoff = nil
        handoffID = nil
        peek?.onGoAhead = nil
        peek?.onNotNow = nil
        c.resume(returning: allowed)
    }

    private func enterGrant() {
        ladder?.windowPlacementChanged()
        grantActive = true
        grantRevoked = false
        pendingGrantNotice = nil
        peek?.phase = .foreground
        conflict?.remove()
        ghost?.setVisible(false)
        let shows = ladder.flatMap { LoanFront.display(showing: $0.target.frameCG, among: NSScreen.screens.map { CaptureSpace.cg($0.frame) }) }
        screen = shows.map { NSScreen.screens[$0] } ?? NSScreen.main ?? NSScreen.screens[0]
        space = .display(screen, maxLongEdge: maxLongEdge)
        expectedCursor = nil
        heldAt = nil
        beganAt = Date()
        lastRaw = nil
        if hudEnabled { showHUD() }
        installAbortMonitor()
        onGrant?(true)
        caption("Has the mouse")
        grantTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 60_000_000_000) }
            catch { return }
            guard let self, self.grantActive else { return }
            self.grantRevoked = true
            self.pendingGrantNotice = "The minute with the mouse is over; foreground mouse and keyboard control ended. The previous action may have partly run: inspect a fresh screenshot of the task window before continuing in the background. Do not repeat it automatically."
            self.leaveGrant(reason: "The minute is up")
        }
        Log.info("control: grant began")
    }

    private func leaveGrant(reason: String) {
        guard grantActive else { return }
        letGo()   // first, while the task's app is still in front
        if messageSendPending { actionApproval.cancel() }
        grantActive = false
        grantTask?.cancel(); grantTask = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors.removeAll()
        for p in huds { p.orderOut(nil) }
        huds.removeAll()
        captions.removeAll()
        if let ladder {
            // Foreground input may have scrolled, resized, or changed the page
            // after the last background observation. Discard both coordinates and IDs.
            ladder.windowPlacementChanged()
            space = ladder.space
        }
        conflict?.install()
        if active, !stopped { peek?.phase = .working }
        onGrant?(false)
        returnFromLoan(ladder?.target.pid)
        caption(reason)
        Log.info("control: grant ended (\(reason))")
    }

    /// Consume only at a tool boundary, after any in-flight foreground action has
    /// observed grantRevoked and stopped. A hand-back must not latch the CLI's
    /// hard computer-error guard or replay input with old display coordinates.
    func takeGrantNotice() -> ToolResult? {
        guard !stopped, !Task.isCancelled, let notice = pendingGrantNotice else { return nil }
        pendingGrantNotice = nil
        grantRevoked = false
        return .text(notice)
    }

    // MARK: geometry

    /// Screenshot pixels per point of the capture space (the display, or the target window in the background lane).
    private var scale: CGFloat { space.pxPerPt }

    /// Model `[x, y]` (screenshot pixels) -> CG global point.
    private func cgPoint(_ coord: Any?) -> CGPoint? {
        guard let arr = coord as? [Any], arr.count == 2,
              let x = (arr[0] as? NSNumber)?.doubleValue, let y = (arr[1] as? NSNumber)?.doubleValue else { return nil }
        return space.cg(fromModel: x, y)
    }

    private func modelPoint(fromAppKit p: NSPoint) -> (Int, Int) {
        space.model(fromCG: CaptureSpace.cg(p))
    }

    private func appKit(_ cg: CGPoint) -> NSPoint { CaptureSpace.appKit(cg) }

    // MARK: actions

    private func beginBackgroundTaskIfNeeded(for operation: String) {
        guard lane == .background, active, !stopped, !Task.isCancelled,
              taskActivation.beginIfNeeded(for: operation) else { return }
        onBackgroundTaskBegin?()
    }

    /// Background built-ins observe the current task target, including a target_window switch.
    /// Reading alone must not install input monitors, show a cursor, or borrow the mouse.
    func readTargetScreen() -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard var current = ladder?.target ?? target else { return missingObservationTarget }
        guard current.refresh() else { return .text("The target window closed. Nothing more was read.", isError: true) }
        guard Permissions.accessibilityGranted else { return .text("Accessibility permission is off.", isError: true) }
        return .text(ScreenText.dumpWindow(current.axWindow, appName: current.appName))
    }

    func lookAtTargetScreen() async -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard let current = ladder?.target ?? target else { return missingObservationTarget }
        // Reuse the action ladder's window-only capture and coordinate cache. Before the
        // first native action a temporary ladder provides the same capture without begin().
        let observer = ladder ?? ActionLadder(target: current, maxLongEdge: maxLongEdge)
        observer.peek = peek
        let result = await observer.run("screenshot", [:])
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        return result
    }

    private var missingObservationTarget: ToolResult {
        .text("No target window. Call target_window to list the windows and pick one.", isError: true)
    }

    func perform(_ name: String, _ input: [String: Any]) async -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        if lane == .background, target == nil, !active { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
        if !active { begin() }
        if lane == .background, !grantActive, warmUpInFlight, Self.needsTheControls.contains(name) {
            beginBackgroundTaskIfNeeded(for: name)
            await awaitWarmUp()
        }
        if let notice = takeGrantNotice() { return notice }
        if interrupted { return .text("Stopped.", isError: true) }
        if let told = notice.take(before: name) { return told }
        if lane == .background, !grantActive {
            guard let ladder else { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
            beginBackgroundTaskIfNeeded(for: name)
                actionRunning = true
            defer { actionRunning = false }
            let r = await ladder.run(name, input)
            return stopped ? .text("Stopped.", isError: true) : r
        }
        if lane == .background, !Self.onlyLooks.contains(name) { await ladder?.settleLateList() }   // with the mouse on loan
        if let notice = takeGrantNotice() { return notice }
        if interrupted { return .text("Stopped.", isError: true) }
        let r = await performForeground(name, input)
        if stopped || Task.isCancelled { return .text("Stopped.", isError: true) }
        if let notice = takeGrantNotice() { return notice }
        return r
    }

    private func performForeground(_ name: String, _ input: [String: Any]) async -> ToolResult {
        switch name {
        case "screenshot":
            caption("Looking at the screen")
            return await screenshot()
        case "zoom":
            caption("Zooming in")
            return await zoom(input["region"])
        case "left_click", "right_click", "middle_click", "double_click", "triple_click":
            guard let p = input["coordinate"] == nil ? currentCG() : cgPoint(input["coordinate"]) else { return .text("Invalid coordinate.", isError: true) }
            let (x, y) = modelPoint(fromAppKit: appKit(p))
            caption("\(name.replacingOccurrences(of: "_", with: " ").capitalized) at \(x), \(y)")
            await glide(to: p)
            if interrupted { return .text("Stopped.", isError: true) }
            if name != "right_click", name != "middle_click", grantActive, let held = await ladder?.holdOnce(at: p) { return held }
            if interrupted { return .text("Stopped.", isError: true) }
            let clicks = ["double_click": 2, "triple_click": 3][name] ?? 1
            if let refused = pointRefusal(at: p, clicks: clicks) { return refused }   // read where it lands, just before the button
            let flags = Self.flags(input["text"] as? String)
            switch name {
            case "right_click": click(p, button: .right, down: .rightMouseDown, up: .rightMouseUp, count: 1, flags: flags)
            case "middle_click": click(p, button: .center, down: .otherMouseDown, up: .otherMouseUp, count: 1, flags: flags)
            default: if let cut = click(p, button: .left, down: .leftMouseDown, up: .leftMouseUp, count: clicks, flags: flags) { return cut }
            }
            await sleep(0.15)
            return .text("OK")
        case "mouse_move":
            guard let p = cgPoint(input["coordinate"]) else { return .text("Invalid coordinate.", isError: true) }
            caption("Moving the mouse")
            await glide(to: p)
            return interrupted ? .text("Stopped.", isError: true) : .text("OK")
        case "left_click_drag":
            guard let a = cgPoint(input["start_coordinate"]), let b = cgPoint(input["coordinate"]) else { return .text("Invalid coordinates.", isError: true) }
            caption("Dragging")
            await glide(to: a)
            if interrupted { return .text("Stopped.", isError: true) }
            if let refused = frontBlock(at: b) ?? pointRefusal(at: a) { return refused }
            let onLoan = grantActive
            if onLoan { heldAt = a }
            post(mouse(.leftMouseDown, a, .left, flags: Self.flags(input["text"] as? String)))
            await sleep(0.08)
            await glide(to: b, dragging: true)
            await sleep(0.08)
            if !interrupted, let cut = frontBlock(at: b, Self.notDropped) {
                letGo()
                return cut
            }
            // Where the pointer is by now can be another app's window, and the person may be moving it.
            if onLoan, interrupted || !grantActive { letGo(); return .text("Stopped.", isError: true) }
            post(mouse(.leftMouseUp, interrupted ? (currentCG() ?? a) : b, .left))
            return interrupted ? .text("Stopped.", isError: true) : .text("OK")
        case "left_mouse_down":
            guard let p = cursorNow?() ?? currentCG() else { return .text("No cursor.", isError: true) }
            if grantActive, let held = await ladder?.holdOnce(at: p) { return held }
            if interrupted { return .text("Stopped.", isError: true) }
            if let refused = pointRefusal(at: p) { return refused }
            if grantActive { heldAt = p }
            post(mouse(.leftMouseDown, p, .left)); return .text("OK")
        case "left_mouse_up":
            guard let p = cursorNow?() ?? currentCG() else { return .text("No cursor.", isError: true) }
            if heldAt != nil, let cut = frontBlock(at: p, Self.notDropped) {   // the button must come up somewhere
                letGo()
                return cut
            }
            post(mouse(.leftMouseUp, p, .left)); return .text("OK")
        case "cursor_position":
            let (x, y) = modelPoint(fromAppKit: NSEvent.mouseLocation)
            return .text("X=\(x), Y=\(y)")
        case "scroll":
            let dir = input["scroll_direction"] as? String ?? "down"
            let amount = Int((input["scroll_amount"] as? NSNumber)?.intValue ?? 3)
            if let p = cgPoint(input["coordinate"]) { await glide(to: p) }
            if interrupted { return .text("Stopped.", isError: true) }
            if let p = cursorNow?() ?? currentCG(), let refused = frontBlock(at: p) { return refused }
            ladder?.forgetSpots()
            caption("Scrolling \(dir)")
            let lines = Int32(max(1, amount) * 3)
            let (v, h): (Int32, Int32) = dir == "up" ? (lines, 0) : dir == "down" ? (-lines, 0) : dir == "left" ? (0, lines) : (0, -lines)
            if let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0) {
                e.flags = Self.flags(input["text"] as? String)
                post(e)
            }
            await sleep(0.2)
            return .text("OK")
        case "type":
            guard let text = input["text"] as? String else { return .text("Missing text.", isError: true) }
            if let refused = keyRefusal(name, text) { return refused }
            caption("Typing “\(text.prefix(40))\(text.count > 40 ? "…" : "")”")
            if let cut = await typeText(text) { return cut }
            return stopped ? .text("Stopped by the user.", isError: true) : .text("OK")
        case "key":
            guard let combo = input["text"] as? String else { return .text("Missing key.", isError: true) }
            let times = max(1, min(100, (input["repeat"] as? NSNumber)?.intValue ?? 1))
            caption("Pressing \(combo)")
            for i in 0..<times {
                if interrupted { return .text("Stopped.", isError: true) }
                if let refused = keyRefusal(name, combo, single: times == 1, i == 0 ? "Not done" : "Stopped after \(i) of \(times) presses") { return refused }   // every repeat: focus may have moved
                guard press(combo) else { return .text("Unknown key: \(combo)", isError: true) }
                await sleep(0.05)
            }
            return interrupted ? .text("Stopped.", isError: true) : .text("OK")
        case "hold_key":
            guard let combo = input["text"] as? String, let (code, flags) = Self.parseCombo(combo) else { return .text("Unknown key.", isError: true) }
            if let refused = keyRefusal(name, combo, single: false) { return refused }
            let d = min(30, (input["duration"] as? NSNumber)?.doubleValue ?? 1)
            caption("Holding \(combo)")
            let whole = await hold(code, flags, seconds: d)
            return interrupted || !whole ? .text("Stopped.", isError: true) : .text("OK")
        case "wait":
            let d = min(30, (input["duration"] as? NSNumber)?.doubleValue ?? 1)
            caption("Waiting \(Int(d))s")
            await sleep(d)
            return interrupted ? .text("Stopped.", isError: true) : .text("OK")
        default:
            return .text("Unsupported action \(name)", isError: true)
        }
    }

    /// Background lane: list the candidate windows, or switch the job to another one.
    func targetWindow(_ input: [String: Any]) async -> ToolResult {
        if let sel = (input["select"] as? NSNumber)?.intValue {
            guard !grantActive else {
                return .text("Call give_the_mouse_back before switching task windows. Input permission belongs to the current task window.", isError: true)
            }
            switch await TargetWindow.resolve(windowID: CGWindowID(max(0, sel))) {
            case .failure(let e): return .text(e.localizedDescription, isError: true)
            case .success(var t):
                t.sharedWithHuman = Self.humanInAnotherWindow(of: t)
                var restoreNote = ""
                if active, lane == .background, let ladder {
                    let unresolved = switchWarmUp(ladder, to: t)
                    t = ladder.target
                    if !unresolved.isEmpty {
                        let app = unresolved.first.map { $0.bundle } ?? ""
                        restoreNote = " Note: I couldn't confirm \(unresolved.map(\.flag).joined(separator: " and ")) turned back off in \(app); I won't change its accessibility settings again this run."
                    }
                    workIn(t, ladder)
                } else {
                    target = t
                }
                Log.info("control: target switched to \(t.appName) “\(t.title.prefix(60))”")
                return .text("Now working in \(t.appName) — “\(t.title)”. Take a screenshot.\(restoreNote)")
            }
        }
        let current = ladder?.target.cgWindowID ?? target?.cgWindowID
        let lines = TargetWindow.list().map { ($0.id == Int(current ?? 0) ? "* " : "  ") + $0.line }
        return .text(lines.isEmpty ? "No windows found." : "Windows (* = current target):\n" + lines.joined(separator: "\n"))
    }

    /// Everything that belongs to the task's window, for one the ladder already has as its target.
    private func workIn(_ t: TargetWindow, _ ladder: ActionLadder, keeping rest: [TargetWindow.Under]? = nil) {
        ladder.windowPlacementChanged()
        ghost?.attach(targetFrameCG: t.frameCG)
        bindTarget(t, keeping: rest)
        peek?.appName = t.appName
        peek?.windowTitle = t.title
        space = ladder.space
    }

    /// Background lane: open a web address in the target's own app (the browser the task works in), not the default
    /// browser. The target window is left as it is; the model looks and switches with target_window if needed.
    /// A refusal the model can act on (no target, not a web address, not a browser) is advice, not an error;
    /// only a missing app or a failed open is an error.
    func openURL(_ input: [String: Any]) async -> ToolResult {
        guard !Task.isCancelled, !stopped else { return .text("Stopped.", isError: true) }
        guard let t = ladder?.target ?? target else {
            return .text("No target window. Select the browser window with target_window first.")
        }
        let raw = (input["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let link = URL(string: raw), let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = link.host, !host.isEmpty else {
            return .text("Give a full web address starting with https://.")
        }
        guard let app = linkOpener.appURL(t.pid) else {
            return .text("Couldn't find \(t.appName) to open the link in.", isError: true)
        }
        guard linkOpener.canOpen(app, link) else {
            return .text("\(t.appName) doesn't open web pages. Switch to a browser window with target_window first.")
        }
        // The browser may come forward by itself when it opens the page; that is ours, not the person's.
        expectingActivation = true
        let failure = await linkOpener.open(link, app)
        Task { [weak self] in try? await Task.sleep(nanoseconds: 1_500_000_000); self?.expectingActivation = false }
        if let failure {
            return .text("Couldn't open the link in \(t.appName): \(failure.localizedDescription)", isError: true)
        }
        ladder?.markDirty(.link)
        refusals.lookOwed = true   // what opened is for the model to see
        Log.info("control: opened a link in \(t.appName)")
        return .text("Opened in \(t.appName). The task window is unchanged: take a screenshot. If the page opened in another \(t.appName) window or tab you can't see, switch to it with target_window.")
    }

    /// The approval is consumed within this call; no model argument or later key
    /// action can reuse it. Approval waits happen before any input borrowing.
    func sendMessage(_ input: [String: Any]) async -> ToolResult {
        guard !Task.isCancelled, !stopped else { return .text("Stopped.", isError: true) }
        guard lane == .background else { return .text("send_message uses the background task approval screen.", isError: true) }
        if target == nil, !active { return .text("No target window. Select the conversation window first.", isError: true) }
        if !active { begin() }
        guard let ladder else { return .text("No target window.", isError: true) }
        guard !messageSendPending, handoff == nil else { return .text("Another task decision is still pending.") }
        guard let recipient = input["recipient"] as? String, !recipient.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              recipient.count <= 200, !recipient.contains(where: { $0.isNewline }),
              let message = input["message"] as? String, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.count <= 16_000 else { return .text("Provide a recipient and the exact complete draft (up to 16,000 characters).") }
        beginBackgroundTaskIfNeeded(for: "send_message")
        if let gone = ladder.refreshTarget() { return gone }
        guard let draft = readMessageDraft(ladder.target), draft.text == message else {
            return .text("Not sent: I couldn't read the exact draft in the focused message composer. Focus it and inspect its complete text before requesting send approval.")
        }
        guard draft.identifies(recipient) else {
            return .text("Not sent: the recipient isn't identified by the observed window/composer labels. Verify the conversation and use the recipient name shown there.")
        }
        messageSendPending = true
        defer { messageSendPending = false }
        let decision: BackgroundActionApproval.Decision
        if asksFirst {
            decision = await actionApproval.request(label: "Send message to \(recipient)", on: peek,
                                                    message: message, context: "\(ladder.target.appName) · \(draft.displayContext)")
        } else {
            caption("Sending to \(recipient)")
            Log.info("control: sending a message without asking (smooth)")
            decision = .notAsked
        }
        guard active, !stopped, !Task.isCancelled, self.ladder === ladder else {
            return .text("Stopped before sending. No Return was pressed.", isError: true)
        }
        let asked = decision == .approved
        guard asked || decision == .notAsked else {
            if decision == .denied { noteRefusal(TaskHandback.refusal(declined: "Send message to \(recipient)")) }
            return .text("Not sent: send approval was \(decision). Leave the draft unsent; do not request the same send again unless the user asks.", isError: true)
        }
        let valid: () -> Bool = { [weak self, weak ladder] in
            guard let self, let ladder, self.active, !self.stopped, !Task.isCancelled, self.ladder === ladder,
                  ladder.refreshTarget() == nil,
                  let current = self.readMessageDraft(ladder.target) else { return false }
            return draft.matches(current)
        }
        await ladder.settleLateList()
        guard valid() else {
            return .text(asked ? "Not sent: the draft, composer or conversation changed while waiting. Inspect it before requesting fresh approval."
                               : "Not sent: the draft, composer or conversation changed before it could be sent. Inspect it before sending it.")
        }
        actionRunning = true
        defer { actionRunning = false }
        if grantActive {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ladder.target.pid, valid() else {
                return .text("Not sent: the \(asked ? "approved " : "")conversation no longer has input focus.")
            }
            if let refused = frontBlock("Not sent") { return refused }
            _ = press("Return")
            refusals.lookOwed = true
            return ActionLadder.sentResult(asked: asked)
        }
        return await ladder.sendCheckedMessage(asked: asked, validation: valid)
    }

    /// Background lane: press a control by the id from find_on_screen.
    func clickElement(_ input: [String: Any]) async -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard lane == .background else { return .text("click_element works in the background lane; click by coordinates here.", isError: true) }
        if target == nil, !active { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
        if !active { begin() }
        if let notice = takeGrantNotice() { return notice }
        if interrupted { return .text("Stopped.", isError: true) }
        guard let ladder else { return .text("No target window.", isError: true) }
        guard let id = (input["id"] as? NSNumber)?.intValue else { return .text("Missing id.", isError: true) }
        beginBackgroundTaskIfNeeded(for: "click_element")
        await awaitWarmUp()
        if stopped { return .text("Stopped.", isError: true) }
        actionRunning = true
        defer { actionRunning = false }
        let r = await ladder.clickElement(id: id)
        return stopped ? .text("Stopped.", isError: true) : r
    }

    /// Background lane: 1-12 press/type/key steps by id, one look at the end (handback slice 2).
    func doSteps(_ input: [String: Any]) async -> ToolResult {
        if Task.isCancelled || stopped { return .text("Stopped.", isError: true) }
        guard lane == .background else { return .text("do_steps works in the background lane.", isError: true) }
        if target == nil, !active { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
        if !active { begin() }
        if let notice = takeGrantNotice() { return notice }
        if interrupted { return .text("Stopped.", isError: true) }
        guard let ladder else { return .text("No target window.", isError: true) }
        guard let steps = input["steps"] as? [[String: Any]] else { return .text("Missing steps.", isError: true) }
        beginBackgroundTaskIfNeeded(for: "do_steps")
        await awaitWarmUp()
        if stopped { return .text("Stopped.", isError: true) }
        actionRunning = true
        defer { actionRunning = false }
        let r = await ladder.doSteps(steps)
        return stopped ? .text("Stopped.", isError: true) : r
    }

    /// find_on_screen input: `queries` (background lane, 1-12) or the single `query`, whose result is unchanged.
    func find(_ input: [String: Any]) async -> ToolResult {
        if let queries = input["queries"] as? [String] {
            guard lane == .background, !grantActive else {
                return queries.count == 1 ? await find(queries[0]) : .text("Several queries work in the background lane; search one at a time here.", isError: true)
            }
            if target == nil, !active { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
            if !active { begin() }
            guard let ladder else { return .text("No target window.", isError: true) }
            beginBackgroundTaskIfNeeded(for: "find_on_screen")
            await awaitWarmUp()
            return stopped ? .text("Stopped.", isError: true) : await ladder.findSettled(queries: queries)
        }
        return await find(input["query"] as? String ?? "")
    }

    /// Accessibility search of the working window; centers reported in screenshot pixels.
    func find(_ query: String) async -> ToolResult {
        if lane == .background, !grantActive {
            if target == nil, !active { return .text("No target window. Call target_window to list the windows and pick one.", isError: true) }
            if !active { begin() }
            guard let ladder else { return .text("No target window.", isError: true) }
            beginBackgroundTaskIfNeeded(for: "find_on_screen")
            await awaitWarmUp()
            return stopped ? .text("Stopped.", isError: true) : await ladder.findSettled(queries: [query])
        }
        if !active { begin() }
        let q = query.lowercased()
        guard !q.isEmpty else { return .text("Empty query.", isError: true) }
        guard Permissions.accessibilityGranted else { return .text("Accessibility permission is off.", isError: true) }
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return .text("No frontmost app.", isError: true) }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1)
        guard let win = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute) else { return .text("No focused window.", isError: true) }
        let primaryMaxY = NSScreen.screens[0].frame.maxY
        var hits: [String] = []
        var stack: [AXUIElement] = [win]
        var visited = 0
        while let el = stack.popLast(), visited < 3000, hits.count < 12 {
            visited += 1
            let texts = [AX.string(el, kAXTitleAttribute), AX.string(el, kAXDescriptionAttribute), AX.string(el, kAXValueAttribute), AX.string(el, kAXPlaceholderValueAttribute)]
                .compactMap { $0 }.filter { !$0.isEmpty }
            if let t = texts.first(where: { $0.lowercased().contains(q) }) {
                var posRef: CFTypeRef?, sizeRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
                   AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
                   let posRef, let sizeRef, CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() {
                    var pos = CGPoint.zero, size = CGSize.zero
                    AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
                    AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
                    if size.width > 0, size.height > 0 {
                        let center = NSPoint(x: pos.x + size.width / 2, y: primaryMaxY - pos.y - size.height / 2)
                        let (x, y) = modelPoint(fromAppKit: center)
                        let role = (AX.string(el, kAXRoleAttribute) ?? "").replacingOccurrences(of: "AX", with: "")
                        hits.append("\(role) “\(t.prefix(60))” center=[\(x), \(y)] size=\(Int(size.width))x\(Int(size.height))")
                    }
                }
            }
            for k in AX.children(el).reversed() { stack.append(k) }
        }
        return .text(hits.isEmpty ? "No element with text matching “\(query)”. Try a screenshot or zoom." : hits.joined(separator: "\n"))
    }

    // MARK: primitives

    private func screenshot() async -> ToolResult {
        do {
            let raw = try await ScreenCapture.captureDisplay(containing: NSPoint(x: screen.frame.midX, y: screen.frame.midY))
            lastRaw = raw
            let img = ScreenCapture.downscale(raw.image, maxLongEdge: maxLongEdge)
            guard let shot = ScreenCapture.encode(img) else { return .text("Could not encode screenshot.", isError: true) }
            return .blocks([["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]])
        } catch { return .text(error.localizedDescription, isError: true) }
    }

    private func zoom(_ region: Any?) async -> ToolResult {
        guard let r = region as? [Any], r.count == 4, let vals = Optional(r.compactMap { ($0 as? NSNumber)?.doubleValue }), vals.count == 4 else {
            return .text("Invalid region.", isError: true)
        }
        if lastRaw == nil { _ = await screenshot() }
        guard let raw = lastRaw else { return .text("No screenshot yet.", isError: true) }
        let s = scale
        let rawPerPoint = raw.pixelsPerPoint
        let f = rawPerPoint / s   // raw pixels per screenshot pixel
        let x0 = max(0, vals[0] * f), y0 = max(0, vals[1] * f)
        let x1 = min(Double(raw.image.width), vals[2] * f), y1 = min(Double(raw.image.height), vals[3] * f)
        guard x1 > x0 + 4, y1 > y0 + 4, let crop = raw.image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else {
            return .text("Region is empty.", isError: true)
        }
        guard let shot = ScreenCapture.encode(ScreenCapture.downscale(crop, maxLongEdge: maxLongEdge)) else { return .text("Could not encode.", isError: true) }
        return .blocks([["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]])
    }

    private func currentCG() -> CGPoint? {
        let p = NSEvent.mouseLocation
        return CGPoint(x: p.x, y: NSScreen.screens[0].frame.maxY - p.y)
    }

    private func post(_ e: CGEvent?) {
        guard let e else { return }
        e.setIntegerValueField(.eventSourceUserData, value: Self.tag)
        if e.type == .leftMouseUp { heldAt = nil }
        ladder?.lastSent = Date()
        PersonInput.willSend(e)
        dispatchEvent(e)
    }

    private func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton, flags: CGEventFlags = []) -> CGEvent? {
        let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.flags = flags
        return e
    }

    /// Nil, or the answer when something else came in front between two clicks.
    @discardableResult
    private func click(_ p: CGPoint, button: CGMouseButton, down: CGEventType, up: CGEventType, count: Int, flags: CGEventFlags) -> ToolResult? {
        for i in 1...count {
            // The first click may have brought up a window, or a panel of the task's app.
            let what = "Stopped after \(i - 1) of \(count) clicks"
            if i > 1, let cut = frontBlock(at: p, what) ?? openRefusal(loanFront.panelAtPoint(p), what) { return cut }
            let d = mouse(down, p, button, flags: flags); d?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); post(d)
            let u = mouse(up, p, button, flags: flags); u?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); post(u)
            if i < count { usleep(60_000) }
        }
        return nil
    }

    /// Moves the cursor smoothly so the user can follow it.
    private func glide(to target: CGPoint, dragging: Bool = false) async {
        let start = currentCG() ?? target
        let dist = hypot(target.x - start.x, target.y - start.y)
        let steps = max(4, min(24, Int(dist / 30)))
        let duration = min(0.45, max(0.12, dist / 2500))
        for i in 1...steps {
            if interrupted { return }
            let t = CGFloat(i) / CGFloat(steps)
            let ease = 1 - pow(1 - t, 3)
            let p = CGPoint(x: start.x + (target.x - start.x) * ease, y: start.y + (target.y - start.y) * ease)
            expectedCursor = appKit(p)
            post(mouse(dragging ? .leftMouseDragged : .mouseMoved, p, .left))
            await sleep(duration / Double(steps))
        }
        expectedCursor = appKit(target)
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) -> CGEvent? {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        e?.flags = flags
        return e
    }

    /// Nil, or the answer when something else took the keyboard midway. Read before every character: a window can come
    /// up at any moment, and what is typed after that would be in it. Before a line break the whole check runs again,
    /// because the text so far may have picked a file and turned Open on. Before a space too, once a Tab or line break
    /// in this text can have moved the keyboard to a button.
    private func typeText(_ text: String) async -> ToolResult? {
        var moved = false
        for (i, ch) in text.enumerated() {
            if interrupted { return nil }
            if i > 0 {
                let soFar = "Stopped: only the first \(i) of \(text.count) characters were typed"
                let presses = ch.isNewline || moved && ch == " "
                if let cut = presses ? keyRefusal("type", String(text.dropFirst(i)), soFar, soFar: soFar) : frontBlock(soFar) { return cut }
            }
            if ch.isNewline || ch == "\t" { moved = true }
            if ch == "\n" { _ = press("Return"); await sleep(0.03); continue }
            if ch == "\t" { _ = press("Tab"); await sleep(0.03); continue }
            var units = Array(String(ch).utf16)
            let d = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true)
            d?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            post(d)
            let u = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            u?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            post(u)
            await sleep(0.012)
        }
        return nil
    }

    private static let notDropped = "Not dropped: the button was let go where the drag began"

    /// True if the key was down for the whole time. `letGo` can let it up sooner, and then the wait ends too.
    private func hold(_ code: CGKeyCode, _ flags: CGEventFlags, seconds: Double) async -> Bool {
        let id = UUID(), end = clock().addingTimeInterval(seconds)
        heldKeys[id] = (code, flags)
        post(key(code, down: true, flags: flags))
        while heldKeys[id] != nil, !Task.isCancelled {
            let left = end.timeIntervalSince(clock())
            if left <= 0 { break }
            await sleep(min(0.05, left))
        }
        guard heldKeys.removeValue(forKey: id) != nil else { return false }
        post(key(code, down: false, flags: flags))
        return true
    }

    /// What is still down comes up when the loan ends or the task stops: a held key, and on the loan a button, where it
    /// went down. Left down, they would hand the person their Mac in the middle of a key press or a drag.
    private func letGo() {
        let keys = heldKeys.values
        heldKeys = [:]
        for k in keys { post(key(k.code, down: false, flags: k.flags)) }
        guard let p = heldAt else { return }
        post(mouse(.leftMouseDragged, p, .left))
        expectedCursor = appKit(p)
        post(mouse(.leftMouseUp, p, .left))
    }

    @discardableResult
    private func press(_ combo: String) -> Bool {
        guard let (code, flags) = Self.parseCombo(combo) else {
            if Self.typesAsCharacter(combo) { var u = Array(combo.utf16); let d = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true); d?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u); post(d); let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false); up?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u); post(up); return true }
            return false
        }
        post(key(code, down: true, flags: flags))
        usleep(20_000)
        post(key(code, down: false, flags: flags))
        return true
    }

    /// Cancelling the CLI request also stops native actions. Release events still
    /// run so an interrupted drag or held key cannot leave a button pressed.
    private var interrupted: Bool {
        if Task.isCancelled { stop(reason: "request cancelled") }
        return stopped || Task.isCancelled || grantRevoked
    }

    private func sleep(_ s: Double) async {
        do { try await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000)) }
        catch { stop(reason: "request cancelled") }
    }

    private func caption(_ s: String) {
        onCaption?(s)
        peek?.caption = s
        let line = hudLine(s)
        for c in captions { c.string = line }
    }

    private func hudLine(_ s: String) -> String {
        grantActive ? "Noteling has the mouse for a moment · \(s) · move it or press Esc to take it back"
                    : "Noteling is controlling · \(s) · move the mouse or press Esc to stop"
    }

    // MARK: key names (xdotool style, as the model uses them)

    /// Every modifier name, for the keys that are posted and for the checks before them (`IrreversibleGuard`). One list,
    /// so a check can't read a key differently from how it is posted.
    nonisolated static let modifierNames: [String: CGEventFlags] = [
        "shift": .maskShift, "⇧": .maskShift,
        "ctrl": .maskControl, "control": .maskControl, "^": .maskControl, "⌃": .maskControl,
        "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "⌥": .maskAlternate,
        "cmd": .maskCommand, "command": .maskCommand, "super": .maskCommand, "meta": .maskCommand, "win": .maskCommand, "⌘": .maskCommand,
    ]

    /// The modifiers of a key, or nil when one isn't in `modifierNames`: posting the key without it would press another key.
    nonisolated static func modifiers(_ names: some Sequence<String>) -> CGEventFlags? {
        var flags: CGEventFlags = []
        for name in names.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) where !name.isEmpty {
            guard let flag = modifierNames[name] else { return nil }
            flags.insert(flag)
        }
        return flags
    }

    /// The modifiers held during a click or scroll. An unknown one is left out.
    nonisolated static func flags(_ mods: String?) -> CGEventFlags {
        (mods ?? "").split(separator: "+").reduce(into: []) { $0.formUnion(modifiers([String($1)]) ?? []) }
    }

    nonisolated static let named: [String: Int] = [
        "return": kVK_Return, "enter": kVK_Return, "kp_enter": kVK_ANSI_KeypadEnter, "tab": kVK_Tab, "space": kVK_Space,
        "escape": kVK_Escape, "esc": kVK_Escape, "backspace": kVK_Delete, "delete": kVK_ForwardDelete, "del": kVK_ForwardDelete,
        "up": kVK_UpArrow, "down": kVK_DownArrow, "left": kVK_LeftArrow, "right": kVK_RightArrow,
        "home": kVK_Home, "end": kVK_End, "page_up": kVK_PageUp, "pageup": kVK_PageUp, "page_down": kVK_PageDown, "pagedown": kVK_PageDown,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9,
        "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        "minus": kVK_ANSI_Minus, "equal": kVK_ANSI_Equal, "comma": kVK_ANSI_Comma, "period": kVK_ANSI_Period, "slash": kVK_ANSI_Slash,
        "semicolon": kVK_ANSI_Semicolon, "apostrophe": kVK_ANSI_Quote, "bracketleft": kVK_ANSI_LeftBracket, "bracketright": kVK_ANSI_RightBracket,
        "backslash": kVK_ANSI_Backslash, "grave": kVK_ANSI_Grave,
        "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash, ";": kVK_ANSI_Semicolon,
        "'": kVK_ANSI_Quote, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
    ]
    nonisolated static let letterCodes = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J,
                              kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T,
                              kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
    nonisolated static let digitCodes = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// Whether `press` types this as text: one character that has no key code.
    static func typesAsCharacter(_ combo: String) -> Bool { combo.count == 1 && parseCombo(combo) == nil }

    /// "cmd+s", "ctrl+shift+Tab", "Return", "alt+F4" → key code + flags. Modifier-only combos and unknown modifiers are rejected.
    nonisolated static func parseCombo(_ combo: String) -> (CGKeyCode, CGEventFlags)? {
        let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard var keyName = parts.last, !keyName.isEmpty, var flags = modifiers(parts.dropLast()) else { return nil }
        keyName = keyName.lowercased()
        if keyName == "plus" { keyName = "="; flags.insert(.maskShift) }
        if keyName == "underscore" { keyName = "-"; flags.insert(.maskShift) }
        var code: Int?
        if let c = named[keyName] { code = c }
        else if keyName.count == 1, let ch = keyName.first {
            if ch.isLetter, let ascii = ch.asciiValue { code = letterCodes[Int(ascii - 97)] }
            else if let d = Int(String(ch)) { code = digitCodes[d] }
        }
        guard let code else { return nil }
        return (CGKeyCode(code), flags)
    }

    // MARK: HUD

    private func showHUD() {
        for s in NSScreen.screens {
            let p = NSPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            let v = NSView(frame: NSRect(origin: .zero, size: s.frame.size))
            v.wantsLayer = true
            if let layer = v.layer {
                ShimmerBorder.install(on: layer, bounds: v.bounds, dim: 0)
                let (pill, text) = ShimmerBorder.captionPill(bounds: v.bounds, scale: s.backingScaleFactor, width: 620,
                                                              text: hudLine(grantActive ? "Has the mouse" : "Getting ready"))
                layer.addSublayer(pill)
                captions.append(text)
            }
            p.contentView = v
            p.orderFrontRegardless()
            huds.append(p)
        }
    }
}
