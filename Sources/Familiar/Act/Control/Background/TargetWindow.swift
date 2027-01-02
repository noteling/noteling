import AppKit
import ApplicationServices
import ScreenCaptureKit

enum TargetError: LocalizedError, Equatable {
    case noFrontmostApp
    case refused(String)          // TargetPolicy message, shown to the model verbatim
    case noWindow(String)         // app name
    case permission(String)       // message

    var errorDescription: String? {
        switch self {
        case .noFrontmostApp: return "No app is in front to work in."
        case .refused(let m): return m
        case .noWindow(let app): return "\(app) has no window I can work in."
        case .permission(let m): return m
        }
    }
}

enum TargetPolicy {
    static let terminalMessage = "I don't type into terminals or shells, even in the background: a keystroke there runs a command."

    /// Noteling's own bundle id. The fallback is the shipped id, so the policy holds in tests too (Bundle.main is xctest there).
    static let selfBundleID = Bundle.main.bundleIdentifier ?? "app.noteling.mac"
    /// Every id this app has shipped under, so it never drives an older copy of itself either.
    static let ownBundleIDs: Set<String> = [selfBundleID, "app.noteling.mac", "com.isought.familiar"]

    static let terminalBundles: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.github.wez.wezterm",
        "net.kovidgoyal.kitty", "org.alacritty", "com.mitchellh.ghostty", "co.zeit.hyper",
    ]
    static let securityBundles: Set<String> = [
        "com.apple.systempreferences", "com.apple.SecurityAgent", "com.apple.keychainaccess",
    ]

    /// Bundle ids Noteling never drives in the background (terminals, itself, security UI).
    static let refusedBundles: Set<String> = terminalBundles.union(securityBundles).union(ownBundleIDs)

    /// Editors whose embedded terminals are refused by focused element (VS Code, Xcode, Cursor, Zed, JetBrains).
    static let editorBundles: Set<String> = [
        "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.visualstudio.code.oss", "com.vscodium",
        "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92" /* Cursor */, "dev.zed.Zed", "dev.zed.Zed-Preview",
        "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.PyCharm",
        "com.jetbrains.pycharm", "com.jetbrains.CLion", "com.jetbrains.goland", "com.jetbrains.rubymine",
        "com.jetbrains.rider", "com.jetbrains.AppCode", "com.jetbrains.PhpStorm", "com.jetbrains.datagrip",
        "com.jetbrains.fleet", "com.google.android.studio",
    ]

    /// Words that mark an embedded terminal in an editor's focused path (VS Code "Terminal 1, zsh", Xcode "Console",
    /// JetBrains "Terminal" tool window). Whole words, case-insensitive, so "Terminate build" does not match.
    private static let terminalWords: Set<String> = ["terminal", "shell", "console", "tty", "pty"]

    /// Pure. `focusedPath` = titles/descriptions/roles of the focused element and its ancestors (innermost first).
    static func refusal(bundleID: String?, appName: String, focusedPath: [String]) -> String? {
        let id = bundleID ?? ""
        if ownBundleIDs.contains(id) { return "I don't drive Noteling itself." }
        if terminalBundles.contains(id) { return terminalMessage }
        if securityBundles.contains(id) { return "I don't work in \(appName) in the background: it holds permissions and passwords, so it's yours to click." }
        if editorBundles.contains(id), focusedPath.contains(where: mentionsTerminal) { return terminalMessage }
        return nil
    }

    private static func mentionsTerminal(_ s: String) -> Bool {
        let words = s.lowercased().split { !$0.isLetter && !$0.isNumber }
        return words.contains { terminalWords.contains(String($0)) }
    }
}

struct TargetWindow {
    enum Toolkit: String { case appKit, chromium, webKit, electron, unknown }

    struct Descriptor: Identifiable, Equatable {
        let id: Int               // CGWindowID
        let pid: pid_t
        let appName: String
        let bundleID: String
        let title: String
        let isOnScreen: Bool
        let isMinimized: Bool

        /// "12: Chrome — New Report (minimized)" style line for the model.
        var line: String {
            var s = "\(id): \(appName)"
            if !title.isEmpty { s += " — \(title)" }
            if isMinimized { s += " (minimized)" } else if !isOnScreen { s += " (off screen)" }
            return s
        }
    }

    let pid: pid_t
    let bundleID: String
    let appName: String
    let cgWindowID: CGWindowID
    let axApp: AXUIElement
    let axWindow: AXUIElement
    let toolkit: Toolkit
    private(set) var backingScale: CGFloat
    private(set) var scWindow: SCWindow?
    private(set) var frameCG: CGRect        // last known, CG global (top-left origin)
    private(set) var title: String
    var sharedWithHuman = false             // the human was in this same app when the job started
    var axDegraded = false                  // Chromium/Electron exposed no web tree after warm-up
    /// A find had a hit in this window's page (#487). Apart from the verdict above: another window of the app doesn't
    /// get it, and a warm-up that ends later can't take it back.
    var pageFound = false
    var pageUnreadable: Bool { axDegraded && !pageFound }

    // MARK: Resolution

    /// The window of the frontmost app: focused window, else main window. Refuses per TargetPolicy and when the
    /// frontmost app is Noteling.
    static func resolveFrontmost() async -> Result<TargetWindow, TargetError> {
        guard let app = NSWorkspace.shared.frontmostApplication else { return .failure(.noFrontmostApp) }
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return .failure(.refused("I don't drive Noteling itself.")) }
        guard Permissions.accessibilityGranted else { return .failure(.permission(accessibilityMessage)) }
        let axApp = application(app.processIdentifier)
        guard let axWindow = AX.element(axApp, kAXFocusedWindowAttribute) ?? AX.element(axApp, kAXMainWindowAttribute) else {
            return .failure(.noWindow(app.localizedName ?? "The app"))
        }
        return await build(app: app, axApp: axApp, axWindow: axWindow, cgWindowID: nil)
    }

    /// Any window by id (from `list()`), same checks.
    static func resolve(windowID: CGWindowID) async -> Result<TargetWindow, TargetError> {
        guard let win = cgWindows().first(where: { $0.id == windowID }) else { return .failure(.noWindow("That window")) }
        if win.pid == ProcessInfo.processInfo.processIdentifier { return .failure(.refused("I don't drive Noteling itself.")) }
        guard let app = NSRunningApplication(processIdentifier: win.pid) else { return .failure(.noWindow(win.owner)) }
        guard Permissions.accessibilityGranted else { return .failure(.permission(accessibilityMessage)) }
        let axApp = application(win.pid)
        // Minimized and hidden windows are still in kAXWindows. A sheet isn't: it is a child of its window.
        let read = axWindows(of: axApp)
        var wins = read ?? []
        if !wins.contains(where: { $0.number == windowID }) { wins += wins.flatMap { sheets(on: $0.element) } }
        let candidates = wins.map { WindowMatch.Candidate(number: $0.number, frame: $0.frame, title: $0.title) }
        let found = WindowMatch.index(of: windowID, bounds: win.bounds, title: win.name, in: candidates, among: listed(win.pid))
        if case .window(let i) = found { return await build(app: app, axApp: axApp, axWindow: wins[i].element, cgWindowID: windowID) }
        return .failure(notFound(title: win.name, onScreen: win.onScreen, app: app.localizedName ?? win.owner, unclear: found == .unclear, windowsRead: read != nil))
    }

    /// Candidate windows for the model: layer-0 windows with a title or an owner name, excluding Noteling, sorted
    /// front to back; includes off-screen and minimized ones, but not helper surfaces (see isHelperSurface).
    static func list() -> [Descriptor] {
        let me = ProcessInfo.processInfo.processIdentifier
        var axCache: [pid_t: [AXWindowInfo]] = [:]
        var out: [Descriptor] = []
        for w in cgWindows() where w.pid != me && (!w.name.isEmpty || !w.owner.isEmpty) {
            // Tiny layer-0 windows are helpers (Chrome's 1x1 offscreen surfaces, tooltips); not a place to work.
            guard w.bounds.width >= 32, w.bounds.height >= 32 else { continue }
            let app = NSRunningApplication(processIdentifier: w.pid)
            var minimized = false
            if !w.onScreen, Permissions.accessibilityGranted {   // on-screen windows can't be minimized
                if axCache[w.pid] == nil { axCache[w.pid] = axWindows(of: application(w.pid, timeout: 0.3)) ?? [] }
                let axWins = axCache[w.pid] ?? []
                if isHelperSurface(title: w.name, onScreen: w.onScreen, bounds: w.bounds, axFrames: axWins.compactMap(\.frame)) { continue }
                minimized = closestInfo(to: w.bounds, title: w.name, in: axWins)?.minimized ?? false
            }
            out.append(Descriptor(id: Int(w.id), pid: w.pid, appName: app?.localizedName ?? w.owner,
                                  bundleID: app?.bundleIdentifier ?? "", title: w.name,
                                  isOnScreen: w.onScreen, isMinimized: minimized))
        }
        // The window server lists front to back; keep that order, on-screen windows first.
        return out.enumerated().sorted { a, b in
            if a.element.isOnScreen != b.element.isOnScreen { return a.element.isOnScreen }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// An off-screen, untitled window with no Accessibility window at its frame is a helper surface, not a window
    /// anyone sees or Noteling can work in. Chrome keeps several even with no window open (toolbar strips across the
    /// top of the screen, a 500-point box); listing them sent the reader through five "off screen" windows.
    static func isHelperSurface(title: String, onScreen: Bool, bounds: CGRect, axFrames: [CGRect]) -> Bool {
        !onScreen && title.isEmpty && !axFrames.contains { WindowMatch.distance($0, bounds) <= WindowMatch.near }
    }

    private static let accessibilityMessage = "Accessibility permission is off. Open System Settings → Privacy & Security → Accessibility and enable Noteling."

    private static func build(app: NSRunningApplication, axApp: AXUIElement, axWindow: AXUIElement, cgWindowID: CGWindowID?) async -> Result<TargetWindow, TargetError> {
        let pid = app.processIdentifier
        let appName = app.localizedName ?? app.bundleIdentifier ?? "The app"
        let bundleID = app.bundleIdentifier ?? ""
        if let why = TargetPolicy.refusal(bundleID: bundleID, appName: appName, focusedPath: focusedPath(axApp: axApp)) {
            return .failure(.refused(why))
        }
        guard let frame = axFrameCG(axWindow), frame.width > 0, frame.height > 0 else { return .failure(.noWindow(appName)) }
        let windowID: CGWindowID
        if let cgWindowID { windowID = cgWindowID } else {
            switch number(of: axWindow, pid: pid, frame: frame, inFront: true) {
            case .window(let id): windowID = id
            case .none: return .failure(.noWindow(appName))
            case .unclear: return .failure(.refused(sameSizeMessage(appName)))
            }
        }
        let scWindow: SCWindow?
        do { scWindow = try await ScreenCapture.shareableWindow(id: windowID) }
        catch { return .failure(.permission(error.localizedDescription)) }
        let appKitRect = CGRect(origin: CaptureSpace.appKit(CGPoint(x: frame.minX, y: frame.maxY)), size: frame.size)
        let scale = NSScreen.screens.first { $0.frame.intersects(appKitRect) }?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor ?? 2
        return .success(TargetWindow(pid: pid, bundleID: bundleID, appName: appName, cgWindowID: windowID,
                                     axApp: axApp, axWindow: axWindow,
                                     toolkit: toolkit(bundleID: bundleID, bundleURL: app.bundleURL),
                                     backingScale: scale, scWindow: scWindow, frameCG: frame,
                                     title: AX.string(axWindow, kAXTitleAttribute) ?? ""))
    }

    static func sameSizeMessage(_ app: String) -> String {
        "\(app) has two windows that look the same to me, and I can't tell which one is meant. Move or resize one of them, then try again."
    }

    /// Why a window picked by its number can't be worked in when Accessibility doesn't show which one it is. Off screen it
    /// can be a tab behind another one or a window on another desktop (#462). Which one doesn't matter: the next step is
    /// the same. `windowsRead`: whether the app's window list could be read at all; an empty one counts as read.
    static func notFound(title: String, onScreen: Bool, app: String, unclear: Bool, windowsRead: Bool) -> TargetError {
        if unclear { return .refused(sameSizeMessage(app)) }
        return windowsRead && !onScreen && !title.isEmpty ? .refused(offScreenMessage(app, title: title)) : .noWindow(app)
    }

    static func offScreenMessage(_ app: String, title: String) -> String {
        "“\(title.prefix(60))” in \(app) isn't on the screen. It may be a tab behind another one, or on another desktop. Bring it to the front, then try again."
    }

    struct Under {
        let window: TargetWindow
        let isSheet: Bool
    }

    /// What is under the sheet a task works in, nearest first, read while the sheets are open (#454). Empty for an
    /// ordinary window. It ends early at one that can't be read.
    func under(_ windows: KeyWindow<AXUIElement>) -> [Under] {
        var out: [Under] = [], ids: Set<CGWindowID> = [cgWindowID], node = axWindow
        while out.count < 8, let below = windows.directlyUnder(node), let frame = Self.axFrameCG(below), frame.width > 0, frame.height > 0,
              case .window(let id) = Self.number(of: below, pid: pid, frame: frame, except: ids, within: WindowMatch.near) {
            let window = TargetWindow(pid: pid, bundleID: bundleID, appName: appName, cgWindowID: id, axApp: axApp, axWindow: below,
                                      toolkit: toolkit, backingScale: backingScale, scWindow: nil, frameCG: frame,
                                      title: AX.string(below, kAXTitleAttribute) ?? "")
            out.append(Under(window: window, isSheet: windows.isSheet(below)))
            ids.insert(id)
            node = below
        }
        return out
    }

    /// `unknown`: it can't be read, or the app doesn't answer. That is never taken for closed.
    enum Presence { case open, closed, unknown }

    var presence: Presence {
        var role: CFTypeRef?
        switch AXUIElementCopyAttributeValue(axWindow, kAXRoleAttribute as CFString, &role) {
        case .success: return .open
        case .invalidUIElement: return .closed
        default: return .unknown
        }
    }

    /// Bundle id prefixes for the Chromium family, Safari is WebKit, an app bundle carrying the Electron framework is
    /// Electron, one carrying Chromium under another name is Chromium, anything else with a bundle is AppKit.
    static func toolkit(bundleID: String, bundleURL: URL?) -> Toolkit {
        let chromium = ["com.google.Chrome", "org.chromium", "com.brave", "com.microsoft.edgemac"]
        if chromium.contains(where: { bundleID.hasPrefix($0) }) { return .chromium }
        if bundleID.hasPrefix("com.apple.Safari") { return .webKit }
        if let u = bundleURL,
           FileManager.default.fileExists(atPath: u.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) {
            return .electron
        }
        if let u = bundleURL, ChromiumBundles.shared.contains(u) { return .chromium }
        return bundleID.isEmpty && bundleURL == nil ? .unknown : .appKit
    }

    /// Apps whose bundle carries Chromium under any framework name (#392: ChatGPT's is "Codex Framework.framework"),
    /// told by two files every Chromium framework ships. Each app's bundle is read once per run of Noteling; one that
    /// couldn't be read counts as not Chromium and is read again next time.
    final class ChromiumBundles: @unchecked Sendable {
        static let shared = ChromiumBundles()
        private var known: [String: Bool] = [:]
        private let lock = NSLock()

        func contains(_ app: URL) -> Bool {
            lock.lock(); defer { lock.unlock() }
            if let answer = known[app.path] { return answer }
            let answer = Self.carriesChromium(app)
            known[app.path] = answer
            return answer ?? false
        }

        /// Whether one framework in the bundle has both files; nil when the frameworks can't be listed.
        private static func carriesChromium(_ app: URL) -> Bool? {
            let fm = FileManager.default, folder = app.appendingPathComponent("Contents/Frameworks").path
            guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return nil }
            return names.contains { name in
                guard name.hasSuffix(".framework"),
                      let files = try? fm.contentsOfDirectory(atPath: "\(folder)/\(name)/Resources") else { return false }
                return files.contains("icudtl.dat") && files.contains { $0.hasPrefix("v8_context_snapshot") && $0.hasSuffix(".bin") }
            }
        }
    }

    // MARK: State

    /// Re-read kAXPosition/kAXSize/kAXTitle. False when the AX window is gone (kAXErrorInvalidUIElement or no size).
    mutating func refresh() -> Bool {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        let pe = AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &posRef)
        let se = AXUIElementCopyAttributeValue(axWindow, kAXSizeAttribute as CFString, &sizeRef)
        if pe == .invalidUIElement || se == .invalidUIElement { return false }
        switch se {
        case .success:
            guard let size = Self.size(sizeRef), size.width > 0, size.height > 0 else { return false }
            if pe == .success, let pos = Self.point(posRef) { frameCG = CGRect(origin: pos, size: size) }
            else { frameCG.size = size }
        case .noValue, .attributeUnsupported: return false
        default: break   // a timeout is not "gone"; keep the last known frame
        }
        if let t = AX.string(axWindow, kAXTitleAttribute) { title = t }
        // A task may move between a Retina monitor and a virtual display. Reusing
        // its old scale would map fresh screenshot coordinates to the wrong point.
        func overlap(_ screen: NSScreen) -> CGFloat {
            let rect = frameCG.intersection(CaptureSpace.cg(screen.frame))
            return rect.isNull ? 0 : rect.width * rect.height
        }
        let screen = NSScreen.screens.max { overlap($0) < overlap($1) }
        if let screen, frameCG.intersects(CaptureSpace.cg(screen.frame)) { backingScale = screen.backingScaleFactor }
        return true
    }

    /// Re-fetch the SCWindow for cgWindowID (nil if gone). Cheap (~10 ms).
    mutating func refreshSCWindow() async {
        scWindow = await fetchSCWindow()
    }

    /// Non-mutating pair for owners that keep the target in an actor-isolated property, where Swift forbids a
    /// mutating async call: `target.setSCWindow(await target.fetchSCWindow())`.
    func fetchSCWindow() async -> SCWindow? {
        (try? await ScreenCapture.shareableWindow(id: cgWindowID)) ?? nil
    }

    mutating func setSCWindow(_ w: SCWindow?) { scWindow = w }

    var isMinimized: Bool { Self.bool(axWindow, kAXMinimizedAttribute) ?? false }
    var isMain: Bool { Self.bool(axWindow, kAXMainAttribute) ?? false }
    var isOnScreen: Bool { scWindow?.isOnScreen ?? false }

    func space(maxLongEdge: Int) -> CaptureSpace {
        CaptureSpace.window(frameCG: frameCG, backingScale: backingScale, maxLongEdge: maxLongEdge)
    }

    var descriptor: Descriptor {
        Descriptor(id: Int(cgWindowID), pid: pid, appName: appName, bundleID: bundleID, title: title,
                   isOnScreen: isOnScreen, isMinimized: isMinimized)
    }

    // MARK: Elements

    /// The AX element under a CG global point, if it is in this window. The app answers with its topmost window there,
    /// which can be another one in front of this (#458).
    func element(atCG p: CGPoint) -> AXUIElement? {
        // A fresh application element so the short timeout doesn't stick to the shared axApp.
        let app = Self.application(pid, timeout: 0.3)
        var out: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &out) == .success, let out else { return nil }
        return Self.elementReading.contains(out, in: axWindow) ? out : nil
    }

    private static let elementReading = WindowMatch.ElementReading<AXUIElement>(
        window: { AX.element($0, kAXWindowAttribute) }, parent: { AX.element($0, kAXParentAttribute) },
        role: { AX.string($0, kAXRoleAttribute) }, same: { CFEqual($0, $1) })

    /// How a click reads what is under its point, so its choice can be tested without an app.
    struct PointReading<Element> {
        let hit: (CGPoint) -> Element?
        /// Whether it lists `kAXPressAction`.
        let pressable: (Element) -> Bool
        let role: (Element) -> String?
        /// Nil when it can't be read.
        let enabled: (Element) -> Bool?
        let parent: (Element) -> Element?
    }

    var pointReading: PointReading<AXUIElement> {
        PointReading(hit: { element(atCG: $0) }, pressable: { Self.actions(of: $0).contains(kAXPressAction) },
                     role: { AX.string($0, kAXRoleAttribute) }, enabled: { Self.bool($0, kAXEnabledAttribute) },
                     parent: { AX.element($0, kAXParentAttribute) })
    }

    /// Roles that are pressed, so a greyed-out one is what a click on it is for even when it offers no press. Not a
    /// label or a group: those can read as greyed out inside a row that takes the press.
    static let pressRoles: Set<String> = ["AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXMenuButton", "AXPopUpButton",
                                          "AXTab", "AXTabButton", "AXSwitch", "AXDisclosureTriangle"]

    /// The control a click at `p` is for: the nearest one, from the element there outwards, that can be pressed or is
    /// a greyed-out button. Without the second, a click on a greyed-out button that offers no press would press what is
    /// around it.
    static func controlToPress<Element>(at p: CGPoint, reading: PointReading<Element>) -> Element? {
        reading.hit(p).flatMap { controlToPress(from: $0, reading: reading) }
    }

    static func controlToPress<Element>(from hit: Element, reading: PointReading<Element>) -> Element? {
        var el = hit
        for _ in 0..<12 {
            if reading.pressable(el) { return el }
            if let role = reading.role(el), pressRoles.contains(role), reading.enabled(el) == false { return el }
            guard let parent = reading.parent(el) else { return nil }
            el = parent
        }
        return nil
    }

    /// Titles/descriptions/roles of the focused element and its ancestors, innermost first (for TargetPolicy).
    func focusedPath() -> [String] { Self.focusedPath(axApp: axApp) }

    private static func focusedPath(axApp: AXUIElement) -> [String] {
        guard var el = AX.element(axApp, kAXFocusedUIElementAttribute) else { return [] }
        var path: [String] = []
        for _ in 0..<24 {
            for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXRoleAttribute] {
                if let s = AX.string(el, attr), !s.isEmpty { path.append(s) }
            }
            guard let parent = AX.element(el, kAXParentAttribute) else { break }
            el = parent
        }
        return path
    }

    // MARK: Accessibility warm-up (Chromium/Electron)

    /// The attributes the warm-up tried to turn on, in order; only these are turned back off, in reverse.
    struct AXWarmUp { var attempted: [String] = [] }

    private static let manualAttr = "AXManualAccessibility", enhancedAttr = "AXEnhancedUserInterface"

    /// Chromium builds its AX tree lazily: setting these app attributes asks for the full tree, then the web area
    /// takes a moment to appear. Sets axDegraded when none appears. No-op for other toolkits.
    mutating func warmUpAccessibility() async -> AXWarmUp {
        let (warm, degraded) = await probeAccessibility()
        axDegraded = degraded
        return warm
    }

    /// Non-mutating form of `warmUpAccessibility` (same reason as `fetchSCWindow`); the owner stores `degraded`
    /// into `axDegraded` itself.
    func probeAccessibility(blocks: WarmUpBlocks = .shared) async -> (warm: AXWarmUp, degraded: Bool) {
        guard toolkit == .chromium || toolkit == .electron else { return (AXWarmUp(), false) }
        let app = axApp
        let blocked = blocks.isBlocked(pid)
        let warm = Self.warmUp(pid: pid, blocks: blocks, get: { Self.flag(app, $0) }, set: { Self.setFlag(app, $0, $1) })
        let window = axWindow
        // A blocked app got no writes, so there is nothing to wait for: look once.
        let found = blocked ? Self.hasWebArea(under: window) : await Self.waitForWebArea { Self.hasWebArea(under: window) }
        if !found { Log.info("target: no AXWebArea in \(appName) after warm-up; AX degraded") }
        return (warm, !found)
    }

    /// Turns off what `w` turned on. Returns the flags it could not confirm off; see `restore(_:pid:bundle:blocks:get:set:)`.
    @discardableResult
    func restoreAccessibility(_ w: AXWarmUp, blocks: WarmUpBlocks = .shared, get: ((String) -> Bool?)? = nil,
                              set: ((String, Bool) -> AXError)? = nil) -> [UnresolvedRestore] {
        guard toolkit == .chromium || toolkit == .electron else { return [] }
        let app = axApp
        return Self.restore(w, pid: pid, bundle: bundleID, blocks: blocks, get: get ?? { Self.flag(app, $0) },
                            set: set ?? { Self.setFlag(app, $0, $1) })
    }

    /// The warm-up attributes, in the order they are set.
    static let warmUpAttrs = [manualAttr, enhancedAttr]

    /// A warm-up flag's value; nil unless it reads as a real boolean (as NativeFlags reads it).
    private static func flag(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v,
              CFGetTypeID(v) == CFBooleanGetTypeID() else { return nil }
        return v as? Bool
    }

    private static func setFlag(_ el: AXUIElement, _ attr: String, _ on: Bool) -> AXError {
        AXUIElementSetAttributeValue(el, attr as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Pure core of the warm-up writes; `get`/`set` are seams for tests. Same rules as HeadlessRead's NativeFlags:
    /// read both before changing either, and set only a flag that reads off. An already-on flag is left alone, and
    /// an unreadable one is never written: another assistive tool may own it, and we have no safe value to restore.
    static func setWarmUpFlags(get: (String) -> Bool?, set: (String, Bool) -> AXError) -> AXWarmUp {
        let original = warmUpAttrs.map(get)
        Log.info(warmUpReadLine(manual: original[0], enhanced: original[1]))
        var w = AXWarmUp()
        for (attr, was) in zip(warmUpAttrs, original) where was == false {
            // A failed set can be a timed-out reply that still lands, so it is recorded and unwound too.
            w.attempted.append(attr)
            let r = set(attr, true)
            _ = warmUpWriteLanded(r, attr, on: true, get: get)      // for the log; the unwind follows either way
            if warmUpSetFailed(r) { Log.info("target: set \(attr) failed \(r.rawValue)") }
        }
        return w
    }

    /// What the warm-up read, for the debug log: what Chromium/Electron really return decides the rule for unknown.
    static func warmUpReadLine(manual: Bool?, enhanced: Bool?) -> String {
        func state(_ b: Bool?) -> String { b.map { $0 ? "on" : "off" } ?? "unknown" }
        return "target: warm-up flags manual=\(state(manual)) enhanced=\(state(enhanced))"
    }

    /// Whether one write of a warm-up flag took effect. Chrome answers -25208 (notImplemented) to a write that landed
    /// (#326 probe r2b), so on that code or -25205 (attributeUnsupported) the flag is read back once and its value
    /// decides (#411). Any other error is a failure as it stands: a timed-out write may still land after a read.
    static func warmUpWriteLanded(_ r: AXError, _ attr: String, on: Bool, get: (String) -> Bool?) -> Bool {
        guard r == .notImplemented || r == .attributeUnsupported else { return r == .success }
        let now = get(attr)
        Log.info("target: set \(attr) \(on ? "on" : "off") answered \(r.rawValue), reads \(now.map { $0 ? "on" : "off" } ?? "unknown")")
        return now == on
    }

    /// What one unwind did: the flags confirmed off, and those that weren't, with the error their restore answered.
    struct WarmUpUnwind: Equatable {
        struct Failure: Equatable { var flag: String; var error: Int32 }
        var restored: [String] = []
        var failed: [Failure] = []
    }

    /// One warm-up flag a restore could not confirm off. Codable: it goes into results as it is.
    struct UnresolvedRestore: Codable, Equatable, Sendable {
        var pid: Int32
        var bundle: String
        var flag: String
        var error: Int32   // the AXError raw value of the failed restore
    }

    /// Pure core of the restore writes: turns off only what the warm-up tried to turn on, in reverse order. Every
    /// attempted flag gets its one restore even when an earlier one failed. A flag counts as
    /// failed unless `warmUpWriteLanded`; the log filter leaves attributeUnsupported/notImplemented out (#393 r2, #411).
    @discardableResult
    static func unwindWarmUpFlags(_ w: AXWarmUp, get: (String) -> Bool? = { _ in nil },
                                  set: (String, Bool) -> AXError) -> WarmUpUnwind {
        var out = WarmUpUnwind()
        for attr in w.attempted.reversed() {
            let r = set(attr, false)
            if warmUpWriteLanded(r, attr, on: false, get: get) { out.restored.append(attr); continue }
            out.failed.append(.init(flag: attr, error: r.rawValue))
            if warmUpSetFailed(r) { Log.info("target: restore \(attr) failed \(r.rawValue)") }
        }
        return out
    }

    /// Apps (by pid) whose warm-up restore failed in this run (this Noteling process). Such an app may be left
    /// changed, so it is not warmed again and no set is retried until it relaunches with a new pid (#393 r2).
    final class WarmUpBlocks: @unchecked Sendable {
        static let shared = WarmUpBlocks()
        private var pids: Set<pid_t> = []
        private let lock = NSLock()
        func block(_ pid: pid_t) { lock.lock(); pids.insert(pid); lock.unlock() }
        func isBlocked(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return pids.contains(pid) }
    }

    /// The warm-up writes for one app, unless an earlier restore in this run failed for it: then nothing is written.
    static func warmUp(pid: pid_t, blocks: WarmUpBlocks, get: (String) -> Bool?,
                       set: (String, Bool) -> AXError) -> AXWarmUp {
        if blocks.isBlocked(pid) {
            Log.info("target: warm-up skipped for pid \(pid): an earlier restore failed in this run")
            return AXWarmUp()
        }
        return setWarmUpFlags(get: get, set: set)
    }

    /// The restore writes for one app. Any unresolved restore is logged, returned, and blocks the app's warm-up for
    /// the rest of the run. Nothing here sets a flag again.
    @discardableResult
    static func restore(_ w: AXWarmUp, pid: pid_t, bundle: String, blocks: WarmUpBlocks,
                        get: (String) -> Bool? = { _ in nil }, set: (String, Bool) -> AXError) -> [UnresolvedRestore] {
        let unresolved = unwindWarmUpFlags(w, get: get, set: set).failed.map {
            UnresolvedRestore(pid: pid, bundle: bundle, flag: $0.flag, error: $0.error)
        }
        if !unresolved.isEmpty {
            blocks.block(pid)
            let list = unresolved.map { "\($0.flag)(\($0.error))" }.joined(separator: ",")
            Log.info("target: unresolved restore \(list) in \(bundle) pid \(pid); no more warm-up for it this run")
        }
        return unresolved
    }

    /// What `--background-click` prints for unresolved restores: one line each, then one machine line
    /// `unresolved_restores: [{"bundle","error","flag","pid"}]`. Nothing when every restore succeeded.
    static func unresolvedLines(_ unresolved: [UnresolvedRestore]) -> [String] {
        guard !unresolved.isEmpty else { return [] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(unresolved)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return unresolved.map { "unresolved restore: \($0.flag) error \($0.error) in \($0.bundle) pid \($0.pid)" }
            + ["unresolved_restores: \(json)"]
    }

    /// Whether a set of a warm-up attribute failed in a way worth logging. Older Chromium builds lack one of the two
    /// attributes and answer -25205 (attributeUnsupported) or -25208 (notImplemented); both are expected.
    static func warmUpSetFailed(_ r: AXError) -> Bool {
        r != .success && r != .attributeUnsupported && r != .notImplemented
    }

    /// How long the warm-up waits for the web tree. Chrome has been seen to take 2.16 s (#326 probe r2b).
    static let webAreaWait: TimeInterval = 5.0
    /// How deep the web-area search goes; Chrome's tabbed window can put it below level 8 (#326).
    static let webAreaDepth = 12

    /// Polls `found` every 250 ms and returns true the moment it is; false once `webAreaWait` has passed. The
    /// attributes are set once before this; they are not set again while waiting. `now`/`sleep` are seams for tests.
    static func waitForWebArea(found: () -> Bool,
                               now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                               sleep: (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) }) async -> Bool {
        let start = now()
        while true {
            if found() { return true }
            if now() - start >= webAreaWait { return false }
            await sleep(250_000_000)
        }
    }

    private static func hasWebArea(under root: AXUIElement) -> Bool {
        hasWebArea(under: root, role: { AX.string($0, kAXRoleAttribute) }, children: { AX.children($0) })
    }

    /// The same search, given up (false) once `seconds` have passed: `--warm-ax` looks while the app's flags are on.
    static func hasWebArea(under root: AXUIElement, seconds: TimeInterval) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        return hasWebArea(under: root, role: { AX.string($0, kAXRoleAttribute) }, children: { AX.children($0) },
                          late: { ProcessInfo.processInfo.systemUptime >= end })
    }

    /// Breadth-first, depth ≤ `webAreaDepth`, with a node budget because a Chromium tree can be tens of thousands
    /// of elements.
    static func hasWebArea<N>(under root: N, role: (N) -> String?, children: (N) -> [N],
                              late: () -> Bool = { false }) -> Bool {
        var level = [root], budget = 3000
        for _ in 0...webAreaDepth {
            var next: [N] = []
            for el in level {
                budget -= 1
                if budget < 0 || late() { return false }
                if role(el) == "AXWebArea" { return true }
                next.append(contentsOf: children(el))
            }
            if next.isEmpty { return false }
            level = next
        }
        return false
    }

    // MARK: AX helpers

    private static func application(_ pid: pid_t, timeout: Float = 1.0) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)   // on the app element it covers every element of that app
        return app
    }

    private static func point(_ v: CFTypeRef?) -> CGPoint? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
    }

    private static func size(_ v: CFTypeRef?) -> CGSize? {
        guard let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
    }

    private static func bool(_ el: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let v else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    private static func actions(of el: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    /// kAXPosition is already CG global (top-left origin), so no flip.
    private static func axFrameCG(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = point(posRef), let s = size(sizeRef) else { return nil }
        return CGRect(origin: p, size: s)
    }

    private struct AXWindowInfo { let element: AXUIElement; let number: CGWindowID?; let frame: CGRect?; let title: String; let minimized: Bool }

    /// Nil when the list couldn't be read, which says nothing about the app's windows.
    private static func axWindows(of axApp: AXUIElement) -> [AXWindowInfo]? {
        var v: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &v)
        return windowList(error, v)?.map(info)
    }

    static func windowList(_ error: AXError, _ value: CFTypeRef?) -> [AXUIElement]? {
        error == .success ? value as? [AXUIElement] : nil
    }

    private static func info(_ window: AXUIElement) -> AXWindowInfo {
        AXWindowInfo(element: window, number: WindowMatch.number(of: window), frame: axFrameCG(window),
                     title: AX.string(window, kAXTitleAttribute) ?? "", minimized: bool(window, kAXMinimizedAttribute) ?? false)
    }

    /// The sheets on a window, and the sheets on those.
    private static func sheets(on window: AXUIElement, depth: Int = 0) -> [AXWindowInfo] {
        var v: CFTypeRef?
        guard depth < 8, AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &v) == .success,
              let children = v as? [AXUIElement] else { return [] }
        return children.filter { AX.string($0, kAXRoleAttribute) == "AXSheet" }.flatMap { [info($0)] + sheets(on: $0, depth: depth + 1) }
    }

    private static func closestInfo(to bounds: CGRect, title: String, in wins: [AXWindowInfo]) -> AXWindowInfo? {
        wins.min { a, b in
            let da = a.frame.map { WindowMatch.distance($0, bounds) } ?? .greatestFiniteMagnitude
            let db = b.frame.map { WindowMatch.distance($0, bounds) } ?? .greatestFiniteMagnitude
            if da != db { return da < db }
            return !title.isEmpty && a.title == title && b.title != title
        }
    }

    // MARK: Window server

    private struct CGWin {
        let id: CGWindowID; let pid: pid_t; let layer: Int; let alpha: Double; let bounds: CGRect
        let name: String; let owner: String; let onScreen: Bool
    }

    /// Layer-0, visible (alpha > 0.05) windows, front to back, on and off screen.
    private static func cgWindows() -> [CGWin] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
            let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard layer == 0, alpha > 0.05 else { return nil }
            return CGWin(id: id, pid: pid, layer: layer, alpha: alpha, bounds: bounds,
                         name: w[kCGWindowName as String] as? String ?? "",
                         owner: w[kCGWindowOwnerName as String] as? String ?? "",
                         onScreen: (w[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false)
        }
    }

    /// The window server's number for one of the pid's windows or sheets.
    private static func number(of window: AXUIElement, pid: pid_t, frame: CGRect, except others: Set<CGWindowID> = [],
                               within limit: CGFloat = .infinity, inFront: Bool = false) -> WindowMatch.Found<CGWindowID> {
        WindowMatch.number(known: WindowMatch.number(of: window), frame: frame, among: listed(pid), except: others, within: limit, inFront: inFront)
    }

    private static func listed(_ pid: pid_t) -> [WindowMatch.Listed] {
        cgWindows().filter { $0.pid == pid }.map { .init(id: $0.id, bounds: $0.bounds, title: $0.name, onScreen: $0.onScreen) }
    }
}

enum TargetEvent: Equatable {
    case destroyed, minimized, deminiaturized, moved, resized, titleChanged(String), focusedWindowChanged,
         sheetCreated, windowCreated, appTerminated, appActivated, appHidden, spaceChanged
}

/// AXObserver on the target's window and app plus NSWorkspace notifications; callbacks on the main thread.
/// Note: app activation arrives from both AX and NSWorkspace, so `.appActivated` can repeat; owners should tolerate it.
@MainActor final class TargetWatch {
    /// The refcon target. Holds the watch weakly so a callback after the watch died (stop() never called) is a no-op.
    private final class Box { weak var watch: TargetWatch? }

    private let target: TargetWindow
    private let onEvent: (TargetEvent) -> Void
    private var observer: AXObserver?
    private var box: Unmanaged<Box>?
    private var registered: [(AXUIElement, String)] = []
    private var tokens: [NSObjectProtocol] = []

    private static let windowNotifications = [
        kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
        kAXWindowMovedNotification, kAXWindowResizedNotification, kAXTitleChangedNotification,
    ]
    private static let appNotifications = [
        kAXFocusedWindowChangedNotification, kAXWindowCreatedNotification, kAXSheetCreatedNotification,
        kAXApplicationHiddenNotification, kAXApplicationActivatedNotification,
    ]

    init(target: TargetWindow, onEvent: @escaping (TargetEvent) -> Void) {
        self.target = target
        self.onEvent = onEvent
        installWorkspace()

        let callback: AXObserverCallback = { _, element, name, refcon in
            guard let refcon else { return }
            let box = Unmanaged<Box>.fromOpaque(refcon).takeUnretainedValue()
            // The run loop source lives on the main run loop, so this is the main thread.
            MainActor.assumeIsolated { box.watch?.handle(name as String, element: element) }
        }
        var obs: AXObserver?
        let err = AXObserverCreate(target.pid, callback, &obs)
        guard err == .success, let obs else { Log.info("target: AXObserverCreate failed \(err.rawValue) for pid \(target.pid)"); return }
        observer = obs
        let b = Box(); b.watch = self
        let box = Unmanaged.passRetained(b)
        self.box = box
        for name in Self.windowNotifications where AXObserverAddNotification(obs, target.axWindow, name as CFString, box.toOpaque()) == .success {
            registered.append((target.axWindow, name))
        }
        for name in Self.appNotifications where AXObserverAddNotification(obs, target.axApp, name as CFString, box.toOpaque()) == .success {
            registered.append((target.axApp, name))
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
    }

    func stop() {
        if let observer {
            for (el, name) in registered { AXObserverRemoveNotification(observer, el, name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        registered = []
        observer = nil
        box?.release()
        box = nil
        for t in tokens { NSWorkspace.shared.notificationCenter.removeObserver(t) }
        tokens = []
    }

    private func handle(_ name: String, element: AXUIElement) {
        let event: TargetEvent?
        switch name {
        case kAXUIElementDestroyedNotification: event = .destroyed
        case kAXWindowMiniaturizedNotification: event = .minimized
        case kAXWindowDeminiaturizedNotification: event = .deminiaturized
        case kAXWindowMovedNotification: event = .moved
        case kAXWindowResizedNotification: event = .resized
        case kAXTitleChangedNotification: event = .titleChanged(AX.string(element, kAXTitleAttribute) ?? "")
        case kAXFocusedWindowChangedNotification: event = .focusedWindowChanged
        case kAXWindowCreatedNotification: event = .windowCreated
        case kAXSheetCreatedNotification: event = .sheetCreated
        case kAXApplicationHiddenNotification: event = .appHidden
        case kAXApplicationActivatedNotification: event = .appActivated
        default: event = nil
        }
        if let event { onEvent(event) }
    }

    private func installWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        let pid = target.pid
        func pidOf(_ n: Notification) -> pid_t? {
            (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        }
        func observe(_ name: Notification.Name, _ event: TargetEvent, pidMatch: Bool) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                guard !pidMatch || pidOf(n) == pid else { return }
                MainActor.assumeIsolated { self?.onEvent(event) }
            })
        }
        observe(NSWorkspace.didTerminateApplicationNotification, .appTerminated, pidMatch: true)
        observe(NSWorkspace.didActivateApplicationNotification, .appActivated, pidMatch: true)
        observe(NSWorkspace.didHideApplicationNotification, .appHidden, pidMatch: true)
        observe(NSWorkspace.activeSpaceDidChangeNotification, .spaceChanged, pidMatch: false)
    }
}
