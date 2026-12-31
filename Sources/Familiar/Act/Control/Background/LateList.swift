import AppKit

/// A dropdown whose list didn't open in time (#483). A busy page can still open it once it is free again, and an open
/// list takes the keyboard from the person until somebody closes it. So the dropdown stays watched for a while, also
/// after its task has ended, and a list that opens late is closed with one Escape.
@MainActor
final class LateList {
    static let watchLimit: TimeInterval = 60
    /// How long Noteling's next step in that app waits for the list. A covered page never opens one, so not longer.
    static let holdLimit: TimeInterval = 10
    static let closeLimit: TimeInterval = 2
    private static let step: TimeInterval = 0.05

    /// At most one per app: a new choose step waits for the old one first.
    private(set) static var watched: [pid_t: LateList] = [:]

    private let isOpen: () -> Bool?
    private let escape: () -> Void
    /// The person clicked in that window since the list was asked for: an open list may be theirs.
    private let personClicked: () -> Bool
    private let now: () -> Date
    private let pause: (TimeInterval) async -> Void
    private let log: (String) -> Void
    private let began: Date
    private var closing = false
    private(set) var over = false

    init(isOpen: @escaping () -> Bool?, escape: @escaping () -> Void, personClicked: @escaping () -> Bool, now: @escaping () -> Date,
         pause: @escaping (TimeInterval) async -> Void, log: @escaping (String) -> Void) {
        self.isOpen = isOpen
        self.escape = escape
        self.personClicked = personClicked
        self.now = now
        self.pause = pause
        self.log = log
        began = now()
    }

    /// Watches in the background. `done` runs once, when the watching has ended.
    static func watch(_ list: LateList, app pid: pid_t, done: @escaping () -> Void) {
        watched[pid]?.over = true
        watched[pid] = list
        Task {
            await list.run()
            if watched[pid] === list { watched[pid] = nil }
            done()
        }
    }

    /// Tests plant a list without watching it.
    static func plantForTesting(_ list: LateList, app pid: pid_t) { watched[pid] = list }

    /// Before Noteling's next input in that app: once this returns, the list is closed, or no longer expected and no
    /// longer watched, so a list that the next step opens itself is left alone.
    static func settle(app pid: pid_t, isStopped: () -> Bool = { false }) async { await watched[pid]?.settle(isStopped: isStopped) }

    func run() async {
        let end = began.addingTimeInterval(Self.watchLimit)
        while !over, now() < end {
            if personClicked() { log("late list: left alone, the person clicked there"); break }
            if isOpen() == true {
                closing = true
                await pause(Self.step)   // the click that opened it may be reported a moment later
                if personClicked() { continue }
                if isOpen() == true { await close() }
                break
            }
            await pause(Self.step)
        }
        over = true
    }

    private func close() async {
        escape()
        let end = now().addingTimeInterval(Self.closeLimit)
        while isOpen() != false, now() < end { await pause(Self.step) }
        log("late list: \(isOpen() == false ? "closed" : "NOT closed") \(Int(now().timeIntervalSince(began))) s after it was given up")
    }

    func settle(isStopped: () -> Bool) async {
        let end = began.addingTimeInterval(Self.holdLimit)
        while !over, closing || now() < end {
            if isStopped() { return }   // nothing is sent then, and the watching goes on
            await pause(Self.step)
        }
        over = true
    }
}

/// Whether the person has clicked in one window since this began. Its own monitor, because the task's ends with the task.
@MainActor
final class WindowClicks {
    private(set) var clicked = false
    private var monitor: Any?

    init(in window: CGWindowID) {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
            guard let self, !self.clicked, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ComputerController.tag else { return }
            let at = CaptureSpace.cg(NSEvent.mouseLocation)
            self.clicked = ConflictMonitor.topWindow(atCG: at, excludingPID: ProcessInfo.processInfo.processIdentifier) == window
        }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
