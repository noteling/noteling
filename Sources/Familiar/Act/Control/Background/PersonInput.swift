import AppKit
import Carbon.HIToolbox

/// When Noteling last sent a key or a click itself. macOS's clock for the last input counts events sent to one app too,
/// so without this a typing step would look like the person's own typing (#483).
final class OwnInput: @unchecked Sendable {
    static let shared = OwnInput()
    /// How long after a send macOS's clock may still show it.
    static let tolerance: TimeInterval = 0.1

    private let lock = NSLock()
    /// The last few: macOS's clock may still show an earlier send when the next one goes out.
    private var sent: [Date] = []
    private var person: Date?

    /// Call right before each send. `lastOnMac`: the last input macOS has seen; the send hides it, so it is kept here if
    /// it was the person's.
    func willSend(lastOnMac: Date?, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        if let lastOnMac, !Self.explains(sent, lastOnMac), person.map({ $0 < lastOnMac }) ?? true { person = lastOnMac }
        sent = sent.suffix(7) + [now]
    }

    /// The person's last input that a send of ours has hidden since.
    var hiddenPerson: Date? { lock.lock(); defer { lock.unlock() }; return person }

    func isOurs(_ last: Date) -> Bool { lock.lock(); defer { lock.unlock() }; return Self.explains(sent, last) }

    private static func explains(_ sent: [Date], _ last: Date) -> Bool {
        sent.contains { let after = last.timeIntervalSince($0); return after > -0.02 && after < tolerance }
    }
}

/// When the person last used the keyboard or a mouse button, in any app, Noteling's own windows included (#483).
struct PersonInput {
    /// macOS's own record of the last key or mouse button, whoever sent it. It goes back to before Noteling started.
    var lastOnMac: () -> Date?
    var buttonHeld: () -> Bool
    var isOurs: (Date) -> Bool
    var hiddenPerson: () -> Date?
    /// While a password field has the keyboard, the monitors get no keys.
    var keysAreSecret: () -> Bool
    var now: () -> Date

    /// Seconds since the person's last key or mouse button; 0 while a button is held. `watchedSince` and `seen` are the
    /// conflict monitor's: when it started, and the last input of the person's it saw. Nothing seen yet isn't idle: the
    /// time then counts from when the watching began.
    func idle(watchedSince: Date?, seen: Date?) -> TimeInterval {
        if buttonHeld() { return 0 }
        guard let watchedSince, let last = lastOnMac() else { return 0 }
        var latest = [seen, hiddenPerson()].compactMap { $0 }.max()
        if !isOurs(last) || keysAreSecret() { latest = max(latest ?? last, last) }
        // Our own send is the last thing macOS knows of: what came before it is known only from the monitor's start on.
        else { latest = max(latest ?? watchedSince, watchedSince) }
        return max(0, now().timeIntervalSince(latest ?? now()))
    }

    static let live = PersonInput(lastOnMac: macLastInput, buttonHeld: { NSEvent.pressedMouseButtons != 0 },
                                  isOurs: { OwnInput.shared.isOurs($0) }, hiddenPerson: { OwnInput.shared.hiddenPerson },
                                  keysAreSecret: { IsSecureEventInputEnabled() }, now: { Date() })

    /// Moving the mouse and scrolling don't count: neither goes to the keyboard's window.
    static let kinds: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                       .otherMouseDown, .otherMouseUp]

    /// Call right before each send of ours. Only kinds that count here are noted.
    static func willSend(_ e: CGEvent) {
        if kinds.contains(e.type) { OwnInput.shared.willSend(lastOnMac: macLastInput()) }
    }

    static func macLastInput() -> Date? {
        let seconds = kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.filter { $0.isFinite && $0 >= 0 }.min()
        return seconds.map { Date().addingTimeInterval(-$0) }
    }
}
