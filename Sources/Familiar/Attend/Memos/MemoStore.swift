import AppKit
import Combine
import Foundation

/// Your notes on this Mac: one file each in `memos/`, read at launch and again whenever the folder changes, so a note
/// edited or deleted in Finder changes or goes here too. The store writes a note whole when it changes, remembers in the
/// log what was removed, and wakes a note when its when comes.
@MainActor
final class MemoStore: ObservableObject {
    @Published private(set) var all: [Memo] = []
    /// nil keeps the notes in memory only: renders and tests.
    let directory: URL?
    var clock: () -> Date = Date.init
    /// Where a note's coming and going is written down, so recall still finds a note that was removed.
    var memory: MemoryLog?
    /// A note's when came: the app brings it forward.
    var onWake: ((Memo) -> Void)?
    /// Whether a removed note's file goes to the Trash rather than away; tests keep the Trash clean.
    var trashes = true

    static let folder = "memos"

    private var source: DispatchSourceFileSystemObject?
    private var reloadWork: DispatchWorkItem?
    private var wakeWork: DispatchWorkItem?

    init(directory: URL?) {
        self.directory = directory
        all = Self.read(directory)
        lastChecked = Self.readChecked(directory)
        watch()
        scheduleWake()
    }

    deinit {
        source?.cancel()
        if let wakeObserver { wakes?.removeObserver(wakeObserver) }
    }

    func memo(id: String) -> Memo? { all.first { $0.id == id } }

    /// An id no note has.
    func freshID() -> String {
        var id = Memo.newID()
        while all.contains(where: { $0.id == id }) { id = Memo.newID() }
        return id
    }

    /// A new blank note on yellow paper, not yet placed; saved only once something is written on it or it is moved.
    func blank() -> Memo {
        let now = clock()
        return Memo(id: freshID(), createdAt: now, updatedAt: now)
    }

    /// Writes the note, new or changed, and remembers a new one in the log.
    func save(_ memo: Memo) {
        var copy = memo
        copy.updatedAt = clock()
        let isNew = !all.contains { $0.id == memo.id }
        if let i = all.firstIndex(where: { $0.id == memo.id }) { all[i] = copy } else { all.append(copy); sort() }
        write(copy)
        if isNew { memory?.append(["note": copy.id, "written": copy.firstLine] + (copy.asked.map { ["asked": $0] } ?? [:])) }
        scheduleWake()
    }

    /// Takes the note away for good; what it said stays in the log.
    /// Takes a note away. Its file goes to the Trash, where a wrong click is undone in Finder; a blank note, or a draft
    /// the scribe never claimed, just goes. The log remembers its first line either way.
    func remove(_ id: String, toTrash: Bool = true) {
        guard let memo = memo(id: id) else { return }
        all.removeAll { $0.id == id }
        if let directory {
            let file = Self.file(id, in: directory)
            let trashed = toTrash && trashes && (try? FileManager.default.trashItem(at: file, resultingItemURL: nil)) != nil
            if !trashed { try? FileManager.default.removeItem(at: file) }
        }
        memory?.append(["note": id, "removed": memo.firstLine])
        scheduleWake()
    }

    /// Ticks or unticks a checklist line.
    func toggle(_ id: String, item index: Int) {
        guard var memo = memo(id: id), memo.items.indices.contains(index) else { return }
        memo.items[index].done.toggle()
        save(memo)
    }

    /// Reads the folder again; publishes only when something differs.
    func reload() {
        let fresh = Self.read(directory)
        if fresh != all { all = fresh; scheduleWake() }
    }

    // MARK: files

    static func file(_ id: String, in directory: URL) -> URL { directory.appendingPathComponent(id).appendingPathExtension(MemoFile.ext) }

    static func read(_ directory: URL?) -> [Memo] {
        guard let directory else { return [] }
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var out: [Memo] = []
        for url in files where url.pathExtension == MemoFile.ext && !url.lastPathComponent.hasPrefix(".") {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            out.append(MemoFile.parse(text, id: url.deletingPathExtension().lastPathComponent, modified: modified))
        }
        return sorted(out)
    }

    private static func sorted(_ memos: [Memo]) -> [Memo] {
        memos.sorted { a, b in a.createdAt != b.createdAt ? a.createdAt < b.createdAt : a.id < b.id }
    }
    private func sort() { all = Self.sorted(all) }

    private func write(_ memo: Memo) {
        guard let directory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JobFiles.write(MemoFile.text(memo), to: Self.file(memo.id, in: directory))
        } catch {
            Log.info("memos: couldn't write \(memo.id): \(error.localizedDescription)")
        }
    }

    /// Finder is the folder: a file added, renamed or removed there reads the folder again, a moment after the last change.
    private func watch() {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changedOnDisk() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    private func changedOnDisk() {
        reloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        reloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    // MARK: the when

    /// How far back a note whose time came while Noteling wasn't looking still comes up.
    static let catchUp: TimeInterval = 12 * 3_600
    /// With no last look on record (a fresh install, or the first launch after an update), only a time this recent counts.
    static let justNow: TimeInterval = 120
    /// Where the last look is kept, beside the notes; hidden, so neither the store nor recall reads it as a note.
    static let checkedFile = ".checked"

    /// When the notes' times were last looked at; kept across launches so a time missed while closed is found once.
    var lastChecked: Date? {
        didSet {
            guard let directory, let lastChecked else { return }
            try? String(lastChecked.timeIntervalSince1970).write(to: directory.appendingPathComponent(Self.checkedFile), atomically: true, encoding: .utf8)
        }
    }
    private var wakeObserver: NSObjectProtocol?
    private var wakes: NotificationCenter?

    /// Looks for times missed while Noteling was closed, and again each time the Mac wakes.
    func start(wakes: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        if let wakeObserver { self.wakes?.removeObserver(wakeObserver) }
        self.wakes = wakes
        wakeObserver = wakes.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // On main whichever thread posts it; assumeIsolated would trap off main.
            MainActor.assumeIsolated { self?.wakeDue() }
        }
        wakeDue()
    }

    private static func readChecked(_ directory: URL?) -> Date? {
        guard let directory,
              let text = try? String(contentsOf: directory.appendingPathComponent(checkedFile), encoding: .utf8),
              let seconds = TimeInterval(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Waits for the nearest when still to come.
    private func scheduleWake() {
        wakeWork?.cancel()
        wakeWork = nil
        let now = clock()
        guard let next = all.compactMap(\.when).filter({ $0 > now }).min() else { return }
        let work = DispatchWorkItem { [weak self] in self?.wakeDue() }
        wakeWork = work
        // Wall time, which runs on while the Mac sleeps; the wake's own look is the backstop.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + next.timeIntervalSince(now) + 0.5, execute: work)
    }

    /// Every note whose when came since the last look (back to `catchUp`, or `justNow` with no look on record) opens if
    /// it was collapsed and is brought forward, once. A note written when its time had already passed isn't: its
    /// writer saw it.
    func wakeDue() {
        let now = clock()
        let since = lastChecked.map { max($0, now.addingTimeInterval(-Self.catchUp)) } ?? now.addingTimeInterval(-Self.justNow)
        for memo in all {
            guard let when = memo.when, when <= now, when > since, when > memo.updatedAt else { continue }
            var woken = memo
            if woken.collapsed { woken.collapsed = false; save(woken) }
            onWake?(woken)
        }
        lastChecked = now
        scheduleWake()
    }
}

private func + (lhs: [String: Any], rhs: [String: Any]) -> [String: Any] { lhs.merging(rhs) { _, new in new } }
