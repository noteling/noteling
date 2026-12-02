import AppKit
import SwiftUI
import FamiliarContracts
import FamiliarRuntime

/// `Noteling --ask "question" [url] [--shot] [--api] [--pen "what was pointed at"] [--show] [--tools-root <dir>]`:
/// headless question through the real
/// Claude tool loop, no screenshot, no UI. A pack that briefs the page runs its brief first, as in the app; `--pen`
/// asks as a pen pick on a control with that label instead of a typed question; `--api` uses the API key whatever the
/// config says. `--show` lets the answer show the way on the real screen (show_me) and waits for the tour to end;
/// `--tools-root` reads packs from another tools folder.
@MainActor
func runHeadlessAsk() async {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: "--ask"), i + 1 < args.count else { print("usage: --ask \"question\" [url]"); return }
    let question = args[i + 1]
    let url = i + 2 < args.count && !args[i + 2].hasPrefix("--") ? args[i + 2] : "https://expenses.internal.example.com/reports/new"
    let own = Config.load()
    var config = own.applying(TeamSettingsFile.load(for: own).settings)   // the team's Claude settings, as the app uses them
    if args.contains("--claude-cli") { config.connectionMode = "claudeCode" }
    if args.contains("--api") { config.connectionMode = "api" }
    guard let client = ConversationBackend.make(config: config) else {
        print(ConversationBackend.setupMessage(config: config)); exit(1)
    }
    let runner = ScriptRunner(config: config)
    runner.extraEnv = config.env
    runner.networkEnv = await ScriptNetwork.current()   // the Mac's proxy and certificates, as in the app
    ScriptedSecrets.shared.runner = runner   // a gateway token's script, made before each request as in the app
    let toolsRoot = args.firstIndex(of: "--tools-root").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
    let registry = ToolRegistry(root: toolsRoot ?? config.resolvedToolsDir, runner: runner)
    registry.linkedRoot = LinkedTools.root(for: config)
    registry.secretScripts = { Set(config.secretScripts.values) }
    await registry.reload()
    let title = args.firstIndex(of: "--title").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? (url.contains("4310") ? "Waxwing" : "New Report - Concur")
    var ctx = ScreenContext(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: title, url: url, focused: nil, timestamp: Date())
    // --background describes the real window it will work in, not the synthetic Chrome scene: the frontmost window, or
    // with --target <bundle-id> [--window <title part>] that app's window, so the check can run from a Terminal in front.
    let backgroundOn = args.contains("--control") && args.contains("--background")
    var backgroundTarget: TargetWindow?
    if backgroundOn {
        func value(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
        if let bundle = value("--target") {
            let part = value("--window")?.lowercased()
            let candidates = TargetWindow.list().filter { d in
                d.bundleID == bundle && (part.map { d.title.lowercased().contains($0) } ?? true)
            }
            guard let d = candidates.sorted(by: { $0.isOnScreen && !$1.isOnScreen }).first else {
                let titles = TargetWindow.list().filter { $0.bundleID == bundle }.map { "“\($0.title.prefix(50))”" }
                print("no window of \(bundle)\(part.map { " titled like “\($0)”" } ?? ""); its windows: \(titles.joined(separator: ", "))"); exit(1)
            }
            switch await TargetWindow.resolve(windowID: CGWindowID(d.id)) {
            case .success(let t): backgroundTarget = t
            case .failure(let error): print("window \(d.id) “\(d.title.prefix(50))” could not be used: \(error)"); exit(1)
            }
        } else if case .success(let t) = await TargetWindow.resolveFrontmost() {
            backgroundTarget = t
        }
        if let t = backgroundTarget {
            ctx = ScreenContext(appName: t.appName, bundleID: t.bundleID, windowTitle: t.title, url: nil, focused: nil, timestamp: Date())
        }
    }
    let packContext = PackContextProvider.context(for: ctx, registry: registry, docsLimit: config.docsStuffLimitChars,
                                                   includeMissingRequirements: false)
    var brief = ""
    let briefs = PageBriefs(registry: registry)
    if briefs.source(for: ctx) != nil {
        let started = Date()
        if let b = await briefs.brief(for: ctx, wait: 30) {
            brief = Prompt.brief(b)
            print("brief: \(b.script) \(b.failed ? "failed" : "ok") in \(String(format: "%.1f", Date().timeIntervalSince(started)))s, \(b.text.count) chars")
        }
    }
    var ask = "\n## Question\n\(question)\n"
    if let p = args.firstIndex(of: "--pen"), p + 1 < args.count {
        let element = AXElementInfo(role: "AXStaticText", title: args[p + 1], frame: .zero)
        ask = "\n" + Prompt.wandInstruction(target: WandTarget(screenPoint: .zero, element: element, windowOwner: "Google Chrome", windowTitle: title), ctx: ctx)
    }
    let text = Prompt.context(ctx, recent: [], now: Date(), zone: .current) + packContext.promptSection + brief + ask
    // --control: expose the computer toolset (no HUD in headless mode). Only meaningful when the user asked for it.
    let controlOn = args.contains("--control")
    let control = ComputerController()
    control.hudEnabled = false
    control.ghostEnabled = false
    control.maxLongEdge = config.maxImageLongEdge
    control.preciseClicks = config.backgroundDirectClicks
    control.onCaption = { print("  [control] \($0)") }
    if let target = backgroundTarget {
        print("target: \(target.appName) “\(target.title)” \(Int(target.frameCG.width))x\(Int(target.frameCG.height))pt \(target.toolkit.rawValue)")
    }
    var content: [[String: Any]] = []
    if args.contains("--shot") {
        do {
            let raw = try await ScreenCapture.captureDisplay()
            if let shot = ScreenCapture.encode(ScreenCapture.downscale(raw.image, maxLongEdge: config.maxImageLongEdge)) {
                content.append(["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]])
                print("screenshot: \(shot.width)x\(shot.height) \(shot.sizeKB)KB")
            }
        } catch { print("screenshot failed: \(error.localizedDescription)") }
    }
    content.append(["type": "text", "text": text])
    // --show: the chat can show the way on the real screen (show_me), and the command waits for the tour to end.
    var showMe: ShowMeConversation?
    var tourOver: CheckedContinuation<Void, Never>?
    if args.contains("--show") {
        let conversation = ShowMeConversation(registry: registry)
        conversation.onStart = { path, progress in
            print("  [teach_the_way] “\(path.title)”: \(path.route)")
            return UUID()
        }
        var last: TourProgress?
        conversation.onProgress = { _, progress in
            guard progress != last else { return }
            last = progress
            print("  [tour \(Date().formatted(date: .omitted, time: .standard))] \(progress.count) \(progress.state): \(progress.step ?? progress.title)")
            if progress.state == .lost { conversation.stop() }   // no one to press Look again
            if progress.isOver { tourOver?.resume(); tourOver = nil }
        }
        showMe = conversation
    }
    // --show-path pack/slug: the show_me tool as the chat would call it, without asking Claude (for checking the tour).
    if let showMe, let p = args.firstIndex(of: "--show-path"), p + 1 < args.count {
        do { print("  [teach_the_way] " + (try await showMe.show(["path": args[p + 1]], bundleID: ctx.bundleID))) }
        catch { print("FAILED: \(error.localizedDescription)"); exit(1) }
        if showMe.tour != nil { await withCheckedContinuation { tourOver = $0 } }
        try? await Task.sleep(nanoseconds: 2_600_000_000)
        BrowserAccessibility.settle()
        return
    }
    let execution = ExecutionCoordinator()
    let desktop = DesktopExecutionService(control: control, activities: NativeActivityGate(), enablesPeek: false)
    let id = UUID()
    do {
        let result = try await execution.run(client: client, content: content, prepareImages: false, prepare: {
            let capture: () async -> ToolResult = {
                do {
                    let raw = try await ScreenCapture.captureDisplay()
                    guard let shot = ScreenCapture.encode(ScreenCapture.downscale(raw.image, maxLongEdge: config.maxImageLongEdge)) else { return .text("encode failed", isError: true) }
                    print("  [look_at_screen \(shot.width)x\(shot.height)]")
                    return .blocks([["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]])
                } catch { return .text(error.localizedDescription, isError: true) }
            }
            let prepared: PreparedExecution
            if controlOn {
                prepared = try await desktop.prepare(id: id, registry: registry, context: ctx, background: backgroundOn,
                                                     target: backgroundTarget, systemExtra: Prompt.intents(config.intentWords, pinned: nil) + Holdings.digest(home: Config.dir),
                                                     lookAtScreen: capture)
            } else {
                let router = try ExecutionTools.make(registry: registry, context: ctx, control: nil,
                                                     background: false, additionalRoutes: showMe?.routes(context: ctx, words: config.intentWords) ?? [],
                                                     recall: Recall.standard(home: Config.dir, tools: registry.root, team: { LinkedTools.root(for: config) }),
                                                     lookAtScreen: capture)
                prepared = PreparedExecution(system: Prompt.system + Prompt.intents(config.intentWords, pinned: nil) + Holdings.digest(home: Config.dir), router: router)
            }
            print("context: \(ctx.summaryLine)\nactive packs: \(packContext.active.map(\.dirName)) tools: \(prepared.router.definitions.count) notes on scene: \(packContext.sceneNotes.count)\n")
            return prepared
        }, stopNative: { desktop.stop(id: id) }, cleanup: { _ = desktop.finish(id: id) },
           onStatus: { print("  [\($0)]") })
        switch result.outcome {
        case .reply(let reply):
            let (answer, suggestions) = Assistant.splitSuggestions(reply.text)
            print("\n--- reply ---\n\(answer)\n--- suggestions: \(suggestions)\n--- usage: \(reply.inputTokens) in, \(reply.outputTokens) out, cache read \(reply.cacheRead), \(reply.toolCalls) tool calls")
        case .cancelled: print("Stopped.")
        case .failed(let error): throw error
        }
    } catch { print("FAILED: \(error.localizedDescription)"); exit(1) }
    if showMe?.tour != nil {
        await withCheckedContinuation { tourOver = $0 }
        try? await Task.sleep(nanoseconds: 2_600_000_000)   // the card's last word and the fade
    }
    BrowserAccessibility.settle()

}
