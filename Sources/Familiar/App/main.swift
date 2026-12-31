import AppKit
import FamiliarContracts
import FamiliarRuntime
import SwiftUI

@MainActor
func runApp() {
    // Only the app may show a Keychain prompt (#404). First, because AppDelegate's own properties can read a secret.
    Secrets.begin(Secrets.prepareLaunch(config: Config.peek(), entry: .app, isDeveloperID: Signing.isDeveloperID))
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    let quitSignals = AppSignals.quitOn { MainActor.assumeIsolated { NSApp.terminate(nil) } }   // #320
    withExtendedLifetime(quitSignals) { app.run() }
}

// First of all (#448): it reads no settings, touches no Keychain, writes nothing and doesn't start the app.
if let help = CommandHelp.answer(Array(CommandLine.arguments.dropFirst())) {
    print(help)
    exit(0)
}

// Every exit() writes what was already logged (#307). Log writes on its own queue, and the headless commands exit
// straight after their last timing line; without this, those lines could be lost with the queue.
atexit { Log.flush() }

// #395: every entry point below, the app and each headless command, uses the store and source its home allows, and in a
// home set by the environment no child inherits a secret's handle. This runs before any of them can read a secret or
// start a child; the app does it again for its own config at launch, with the same result. No Keychain prompt can come
// up from here on, unless this turns out to be the app (`runApp`, #404).
Secrets.begin(Secrets.prepareLaunch(config: Config.peek(), isDeveloperID: Signing.isDeveloperID))

#if DEBUG
if CommandLine.arguments.contains("--probe-watch-keep") {
    MainActor.assumeIsolated { WatchKeepLayoutProbe.run() }
}
if CommandLine.arguments.contains("--probe-chat-layout") {
    MainActor.assumeIsolated { ChatLayoutProbe.run() }
}
if CommandLine.arguments.contains("--probe-main-thread-diagnostics") {
    MainActor.assumeIsolated { MainThreadDiagnosticsProbe.run() }
}
if CommandLine.arguments.contains("--probe-keychain-prompts") {
    KeychainPromptsProbe.run()
}
if CommandLine.arguments.contains("--probe-cli-turn") {
    CLITurnProbe.run()
}
if CommandLine.arguments.contains("--probe-log-exit") {
    LogExitProbe.run()
}
#endif

if CommandLine.arguments == [CommandLine.arguments[0], "--session"] {
    // 0.10.45 (#301): several headless commands, one per stdin line, under one browser hold, settled once on the way
    // out (HeadlessSession). stdout is one JSON line per command; exit 0 at EOF, HeadlessSession.boundExit on a bound
    // or SIGINT/TERM/HUP.
    Timing.on = true
    let feed = HeadlessSession.Feed()
    let sessionSignals = HeadlessSession.endOnSignals()
    Task.detached { exit(HeadlessSession.run(next: feed.next)) }
    RunLoop.main.run()
    withExtendedLifetime(sessionSignals) {}
} else if CommandLine.arguments.contains("--session") {
    print(HeadlessRead.json(HeadlessRead.Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue,
                                                error: "--session takes no other arguments: each command comes on stdin.")))
    exit(HeadlessRead.Exit.usage.rawValue)
} else if CommandLine.arguments.contains("--scroll-to-visible") {
    Task.detached {
        let report = HeadlessScroll.live(Array(CommandLine.arguments.dropFirst()))
        print(report.json)
        exit(report.exit)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--record-synthetic") {
    Task { @MainActor in
        await runRecordSynthetic()
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--summarize-recording") {
    Task { @MainActor in
        await runSummarizeRecording()
        exit(0)
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--render-mascot") {
    MainActor.assumeIsolated { runRenderMascot() }
} else if CommandLine.arguments.contains("--render-origami") {
    MainActor.assumeIsolated { runRenderOrigami() }
} else if CommandLine.arguments.contains("--render-card") {
    MainActor.assumeIsolated { runRenderCard() }
} else if CommandLine.arguments.contains("--render-paper") {
    MainActor.assumeIsolated { runRenderPaper() }
} else if let index = CommandLine.arguments.firstIndex(of: "--render-background-task"), index + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        do { try BackgroundTaskRender.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
        catch { print("Background task render failed: \(error)"); exit(1) }
    }
} else if let index = CommandLine.arguments.firstIndex(of: "--render-jobs"), index + 1 < CommandLine.arguments.count {
    MainActor.assumeIsolated {
        do { try JobsRender.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1])) }
        catch { print("Jobs render failed: \(error)"); exit(1) }
    }
} else if CommandLine.arguments.contains("--record-clicks") {
    MainActor.assumeIsolated { runRecordClicks() }
} else if CommandLine.arguments.contains("--find-step") {
    MainActor.assumeIsolated { runFindStep() }
} else if CommandLine.arguments.contains("--show-me") {
    MainActor.assumeIsolated { runShowMe() }
} else if CommandLine.arguments.contains("--background-click") {
    // The direct-click rung proves itself with an activation record posted to our own process, which only the app's
    // event loop answers; an accessory app doesn't come to the front by running it.
    Task { @MainActor in
        let code = await runBackgroundClick()
        exit(code)
    }
    MainActor.assumeIsolated { NSApplication.shared.setActivationPolicy(.accessory) }
    NSApp.run()
} else if CommandLine.arguments.contains("--render-hints") {
    MainActor.assumeIsolated { runRenderHints() }
} else if CommandLine.arguments.contains("--render-pen") {
    MainActor.assumeIsolated { runRenderPen() }
} else if CommandLine.arguments.contains("--ask") {
    Task { @MainActor in
        await runHeadlessAsk()
        exit(0)
    }
    if CommandLine.arguments.contains("--show") || CommandLine.arguments.contains("--control") {
        // A tour hears clicks and Esc through event monitors, and the direct-click rung's record round trip is
        // answered by our own event loop; only the app's run loop feeds either. Without it the rung reads
        // "activation record ignored" and switches itself off, which the app never does.
        MainActor.assumeIsolated { NSApplication.shared.setActivationPolicy(.accessory) }
        NSApp.run()
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--ensure") {
    // 0.10.43: one meeting control brought to a known state (Zoom profile, labels unverified until a consented
    // probe), done only on a positive readback. One JSON object and an exit code (HeadlessEnsure.Exit).
    Task.detached { exit(HeadlessEnsure.run(CommandLine.arguments)) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--type") {
    // #278: set one named field's value through Accessibility, at most once, with optional --submit (Return), under
    // --click's tokens and guards. One JSON object and an exit code.
    Timing.on = true   // 0.10.42: timing lines on stderr, for profiling
    Task.detached { exit(HeadlessClick.runType(CommandLine.arguments)) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--click-at") {
    // #283: the control at a point of a window capture, under --click's guards. One JSON object and an exit code.
    Timing.on = true   // 0.10.42: timing lines on stderr, for profiling
    Task.detached { exit(HeadlessClick.runAt(CommandLine.arguments)) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--click") {
    // For a program that already has a person's approval (Synthetics screen_click): one named control on the front
    // browser page, `--prepare` (presses nothing) or `--fire` (AXPress at most once). One JSON object and an exit code.
    Timing.on = true   // 0.10.42: timing lines on stderr, for profiling
    Task.detached { exit(HeadlessClick.run(CommandLine.arguments)) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--find")
            || (CommandLine.arguments.contains("--read-page") && CommandLine.arguments.contains("--json")) {
    // For a program: one JSON object and an exit code (HeadlessRead.Exit). Counts and the named control only, unless
    // `--full`; the human `--read-page` below is unchanged.
    Timing.on = true   // 0.10.42: timing lines on stderr, for profiling
    Task.detached { exit(HeadlessRead.run(CommandLine.arguments)) }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--read-page") {
    // What the page reader sees in the browser window nearest the front (ReadPageCommand). Off the main actor, which
    // the browser hold needs free, so the main run loop below must be running.
    Timing.on = true
    Task.detached {
        exit(ReadPageCommand.run(CommandLine.arguments))
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--selftest") {
    Task { @MainActor in
        await runSelfTest()
        exit(0)
    }
    RunLoop.main.run()
} else if let flag = CommandLine.arguments.first(where: { $0.hasPrefix("--render-") }) {
    // A render this build doesn't know must not fall through to the app: an older app once launched whole, with its
    // jobs and its config save, when asked for a render it had never heard of.
    print("\(flag) isn't a render this Noteling knows.")
    exit(2)
} else if let refusal = UnknownOption.refusal(Array(CommandLine.arguments.dropFirst())) {
    // Only here, after every command above has had its turn.
    FileHandle.standardError.write(Data((refusal + "\n").utf8))
    exit(2)
} else {
    MainActor.assumeIsolated { runApp() }
}
