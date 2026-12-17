import AppKit
import Foundation

/// `--session` (0.10.45, #301): several headless commands in one process, under one browser hold.
///
/// Each runner (`--find`, `--read-page --json`, `--click`, `--click-at`, `--type`) lets the browser go as it returns, so
/// a find, a prepare and a fire made as three calls turned Chrome's page tree on and off three times and built it each
/// time. Here each stdin line is one command, a JSON array of the arguments that call would take, run by the same
/// runner with its settle made a no-op; the session settles once on its way out. Nothing else about a command changes:
/// each still reads the page afresh and makes every check, a token still fires once, and a browser someone else turned
/// on is never turned off (BrowserHolds).
///
/// stdout is exactly one line per command: the JSON object that command prints alone. stdin is the command channel, so
/// nothing that reads stdin (`--ensure`, any `*-stdin` option) nor a nested `--session` runs; such a line, and one that
/// isn't a JSON array of strings or isn't a session command, gets a usage object (exit 2) on its own line.
///
/// The process exits 0 at EOF whatever each line said. It ends early, with `boundExit`, after `Limits.idle` seconds
/// with no line, `Limits.total` seconds in all, a line past `Limits.commands`, or SIGINT/TERM/HUP; the reason is only
/// on the stderr timing line (`session end reason=…`), never on stdout. The limits are fixed: a caller that could raise
/// them could keep a person's browser in enhanced-UI mode as long as it liked.
enum HeadlessSession {
    struct Limits {
        var idle: TimeInterval
        var total: TimeInterval
        var commands: Int
        static let fixed = Limits(idle: 30, total: 120, commands: 50)
    }

    /// What waiting for the next line gave: a line, the end of stdin, or nothing within the wait.
    enum Next { case line(String), eof, timeout }

    /// A session ended by a bound or a signal. No other exit uses it (HeadlessRead 0-5, HeadlessClick 6-10,
    /// HeadlessEnsure 11-14 and 20, EnsureGeneric 16-19).
    static let boundExit: Int32 = 15

    /// Lines taken so far, for a signal's timing line (the signal ends the process from the main queue).
    nonisolated(unsafe) static var linesRun = 0

    /// The commands a session runs, as main.swift dispatches them alone.
    enum Command { case type, clickAt, click, read, refused(HeadlessRead.Report) }

    static func command(_ args: [String]) -> Command {
        func refuse(_ why: String) -> Command {
            .refused(HeadlessRead.Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue, error: why))
        }
        if args.contains("--session") { return refuse("A session can't run another session.") }
        if args.contains("--ensure") { return refuse("--ensure reads stdin, which a session uses for its commands.") }
        if args.contains(where: { $0.hasPrefix("--") && $0.hasSuffix("-stdin") }) {
            return refuse("An option that reads stdin can't run in a session: stdin carries the commands.")
        }
        if args.contains("--type") { return .type }
        if args.contains("--click-at") { return .clickAt }
        if args.contains("--click") { return .click }
        if args.contains("--find") || (args.contains("--read-page") && args.contains("--json")) { return .read }
        return refuse("A session runs only --find, --read-page --json, --click, --click-at and --type.")
    }

    /// One line's arguments: a JSON array of strings, or nil.
    static func arguments(_ line: String) -> [String]? {
        guard let data = line.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any], !array.isEmpty else { return nil }
        let strings = array.compactMap { $0 as? String }
        return strings.count == array.count ? strings : nil
    }

    static func run(hands: HeadlessClick.Hands = .live, limits: Limits = .fixed,
                    next: (TimeInterval) -> Next, now: () -> TimeInterval = Timing.now,
                    print say: (String) -> Void = { out.say($0) }, note: (String) -> Void = Timing.line) -> Int32 {
        let start = now()
        linesRun = 0
        var inner = hands
        inner.browser.settle = {}   // the session lets the browser go, once, as it ends
        var commands = 0
        while true {
            let left = limits.total - (now() - start)
            if left <= 0 { return end("total", commands: commands, browser: hands.browser, note: note) }
            let got = next(min(limits.idle, left))
            let line: String
            switch got {
            case .eof: return end("eof", commands: commands, browser: hands.browser, note: note)
            case .timeout:
                let reason = now() - start >= limits.total ? "total" : "idle"
                return end(reason, commands: commands, browser: hands.browser, note: note)
            case .line(let text): line = text
            }
            if now() - start >= limits.total { return end("total", commands: commands, browser: hands.browser, note: note) }
            if commands >= limits.commands { return end("count", commands: commands, browser: hands.browser, note: note) }
            commands += 1
            linesRun = commands
            guard let args = arguments(line) else {
                say(HeadlessRead.json(HeadlessRead.Report(ok: false, exit: HeadlessRead.Exit.usage.rawValue,
                                                          error: "A session line is a JSON array of a command's arguments.")))
                continue
            }
            let began = now()
            let code: Int32
            switch command(args) {
            case .refused(let report): say(HeadlessRead.json(report)); code = report.exit
            case .type: code = HeadlessClick.runType(args, hands: inner, print: say)
            case .clickAt: code = HeadlessClick.runAt(args, hands: inner, print: say)
            case .click: code = HeadlessClick.run(args, hands: inner, print: say)
            case .read: code = HeadlessRead.run(args, browser: inner.browser, print: say)
            }
            note("session line n=\(commands) exit=\(code) ms=\(Timing.ms(now() - began))")
        }
    }

    /// How every session ends: the browser let go once, the reason on the timing line, and the process exit.
    static func end(_ reason: String, commands: Int, browser: HeadlessRead.Browser, note: (String) -> Void) -> Int32 {
        note("session end reason=\(reason) commands=\(commands)")
        browser.settle()
        Log.flush()   // the process exits next: without this the reason line (and settle's) can be lost
        return reason == "eof" ? 0 : boundExit
    }

    /// stdout for a session: whole lines only. Each line and its newline go out in one locked write; `close` waits for
    /// a line being written and then lets no more out. A signal closes it before the process exits, so a cut lands
    /// between two lines, never inside one, and nothing is printed for the command the cut interrupted.
    final class Out: @unchecked Sendable {
        private let lock = NSLock()
        private var closed = false
        private let write: (Data) -> Void

        init(write: @escaping (Data) -> Void = Out.writeAll) { self.write = write }

        func say(_ line: String) {
            lock.lock(); defer { lock.unlock() }
            if !closed { write(Data((line + "\n").utf8)) }
        }

        func close() { lock.lock(); closed = true; lock.unlock() }

        /// All of `data` to fd 1, through short writes and EINTR; a reader that went away just ends the writing.
        static func writeAll(_ data: Data) {
            data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
                guard var p = buf.baseAddress else { return }
                var left = buf.count
                while left > 0 {
                    let n = Darwin.write(STDOUT_FILENO, p, left)
                    if n < 0 { if errno == EINTR { continue }; return }
                    p += n; left -= n
                }
            }
        }
    }

    /// The live session's stdout.
    static let out = Out()

    /// stdin, one line at a time, waited for at most so long: read on its own thread so a wait can time out.
    final class Feed: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var done = false
        private let ready = DispatchSemaphore(value: 0)

        init() {
            Thread.detachNewThread { [self] in
                while let line = readLine(strippingNewline: true) {
                    lock.lock(); lines.append(line); lock.unlock(); ready.signal()
                }
                lock.lock(); done = true; lock.unlock(); ready.signal()
            }
        }

        func next(_ wait: TimeInterval) -> Next {
            if ready.wait(timeout: .now() + wait) == .timedOut { return .timeout }
            lock.lock(); defer { lock.unlock() }
            if !lines.isEmpty { return .line(lines.removeFirst()) }
            if done { ready.signal(); return .eof }   // EOF stays EOF for any later ask
            return .timeout
        }
    }

    /// SIGINT, SIGTERM and SIGHUP end the session as a bound does: settled once, `boundExit`, after `out` is closed so
    /// no line is left half-written. SIGPIPE is ignored so a reader that went away ends the writing, not the process
    /// before it settles. Kept alive by the caller.
    static func endOnSignals(browser: HeadlessRead.Browser = .live) -> [DispatchSourceSignal] {
        signal(SIGPIPE, SIG_IGN)
        return [SIGINT, SIGTERM, SIGHUP].map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { out.close(); exit(end("signal", commands: linesRun, browser: browser, note: Timing.line)) }
            source.resume()
            return source
        }
    }
}
