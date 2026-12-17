import Darwin
import Foundation

/// #320: Claude Code and the tool helpers it starts end with Noteling, and a crashed run's files don't pile up.
///
/// A Foundation `Process` child leads a process group of its own, and Claude Code's MCP helpers (uv, Python) stay in
/// it. Claude Code takes its helpers down itself on SIGTERM, but a SIGKILL to it alone leaves them running under
/// launchd, so every signal here goes to the whole group when that is safe: the child leads its own group, and it is
/// not ours.
package enum CLIChildren {
    /// True when `pid` leads `group` and that group isn't `ownGroup`: only then may a signal go to the whole group.
    package static func leadsOwnGroup(_ pid: pid_t, group: pid_t, ownGroup: pid_t = getpgrp()) -> Bool {
        pid > 0 && group == pid && group != ownGroup
    }

    /// Signals `pid`'s `group`, as recorded when it started, when `pid` leads it and it isn't `ownGroup`; otherwise
    /// `pid` alone. True when the group was signalled.
    @discardableResult
    package static func signal(_ pid: pid_t, _ sig: Int32, group: pid_t,
                               ownGroup: pid_t = getpgrp(),
                               killGroup: (pid_t, Int32) -> Int32 = { killpg($0, $1) },
                               killOne: (pid_t, Int32) -> Int32 = { kill($0, $1) }) -> Bool {
        guard pid > 0 else { return false }
        if leadsOwnGroup(pid, group: group, ownGroup: ownGroup) {
            _ = killGroup(group, sig)
            return true
        }
        _ = killOne(pid, sig)
        return false
    }

    /// Signals `process` by the group recorded for it at launch; one never recorded is signalled alone.
    package static func signal(_ process: Process, _ sig: Int32, in registry: CLIChildRegistry = .shared) {
        let pid = process.processIdentifier
        signal(pid, sig, group: registry.group(of: process) ?? -1)
    }

    /// True while `process` runs, or its recorded group (when it led one of its own) still has members.
    package static func isAlive(_ process: Process, in registry: CLIChildRegistry = .shared) -> Bool {
        if process.isRunning { return true }
        guard let group = registry.group(of: process),
              leadsOwnGroup(process.processIdentifier, group: group) else { return false }
        return killpg(group, 0) == 0
    }

    package static func add(_ process: Process) { CLIChildRegistry.shared.add(process) }
    package static func remove(_ process: Process) { CLIChildRegistry.shared.remove(process) }
    package static func isTracked(_ process: Process) -> Bool { CLIChildRegistry.shared.isTracked(process) }
    package static func stopAll() { CLIChildRegistry.shared.stopAll() }
}

/// The Claude Code processes started by this app, each with the process group it had at launch, from their start until
/// they are known to be over. Thread-safe; the app's quit stops whatever is still in it.
package final class CLIChildRegistry: @unchecked Sendable {
    package static let shared = CLIChildRegistry()

    private struct Entry { let process: Process; let pid: pid_t; let group: pid_t }
    private let lock = NSLock()
    private var live: [ObjectIdentifier: Entry] = [:]

    package init() {}

    /// Records `process`, just started, with its group (looked up now unless given): the quit never looks it up again.
    package func add(_ process: Process, group: pid_t? = nil) {
        let pid = process.processIdentifier
        let entry = Entry(process: process, pid: pid, group: group ?? getpgid(pid))
        lock.withLock { live[ObjectIdentifier(process)] = entry }
    }

    package func remove(_ process: Process) {
        lock.withLock { live[ObjectIdentifier(process)] = nil }
    }

    package func isTracked(_ process: Process) -> Bool {
        lock.withLock { live[ObjectIdentifier(process)] != nil }
    }

    /// Whether a child with this pid is in the registry (for tests that only know the child's pid).
    package func tracks(pid: pid_t) -> Bool {
        lock.withLock { live.values.contains { $0.pid == pid } }
    }

    package func group(of process: Process) -> pid_t? {
        lock.withLock { live[ObjectIdentifier(process)]?.group }
    }

    /// For the app's quit, which exits right after `applicationWillTerminate` and never runs a turn's own stop.
    /// Synchronous. Each child still running, or whose own group still has members, gets SIGTERM; the quit waits until
    /// they are all gone or `grace` has passed, then sends SIGKILL to whatever is left. A group goes only when the child
    /// led it at launch and it isn't ours; otherwise the child alone. Nothing live: returns at once.
    package func stopAll(grace: TimeInterval = 0.5, ownGroup: pid_t = getpgrp(),
                         groupAlive: (pid_t) -> Bool = { killpg($0, 0) == 0 },
                         killGroup: (pid_t, Int32) -> Int32 = { killpg($0, $1) },
                         killOne: (pid_t, Int32) -> Int32 = { kill($0, $1) }) {
        let entries = lock.withLock { Array(live.values) }
        guard !entries.isEmpty else { return }
        defer { lock.withLock { for entry in entries { live[ObjectIdentifier(entry.process)] = nil } } }
        func grouped(_ entry: Entry) -> Bool { CLIChildren.leadsOwnGroup(entry.pid, group: entry.group, ownGroup: ownGroup) }
        func alive(_ entry: Entry) -> Bool { entry.process.isRunning || (grouped(entry) && groupAlive(entry.group)) }
        func send(_ entry: Entry, _ sig: Int32) {
            CLIChildren.signal(entry.pid, sig, group: entry.group, ownGroup: ownGroup, killGroup: killGroup, killOne: killOne)
        }
        let targets = entries.filter(alive)
        guard !targets.isEmpty else { return }
        for entry in targets { send(entry, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while targets.contains(where: alive) && Date() < deadline { usleep(20_000) }
        for entry in targets where alive(entry) { send(entry, SIGKILL) }
    }
}

/// #320: each Claude Code turn works in a `familiar-claude-*` folder in the temporary directory, removed when the
/// turn ends. A run that was killed leaves its folder behind; the app's launch removes such folders. Several Noteling
/// copies may run at once, so a folder goes only when the run that made it is over: each folder records its owner's
/// pid, and a folder with no record goes only once it is a day old.
package enum CLIWorkspaceSweep {
    package static let prefix = "familiar-claude-"
    package static let ownerFile = "owner.pid"
    package static let unownedAge: TimeInterval = 24 * 60 * 60

    /// The owner record a new workspace gets.
    package static func recordOwner(in root: URL, pid: pid_t = getpid()) throws {
        let file = root.appendingPathComponent(ownerFile)
        try Data("\(pid)\n".utf8).write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The pid in `root`'s owner record; nil when there is none or it isn't a plain file holding a pid.
    package static func owner(of root: URL) -> pid_t? {
        let file = root.appendingPathComponent(ownerFile)
        // attributesOfItem doesn't follow a symlink, so a link named owner.pid reads as no record.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: file), data.count <= 32,
              let pid = pid_t(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else { return nil }
        return pid
    }

    package static func isAlive(_ pid: pid_t) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    /// Removes the workspaces directly inside `parent` whose owner is over, or that have no owner record and were
    /// last changed more than a day before `now`. Only folders named with the exact prefix; never a symlink.
    /// The names removed.
    @discardableResult
    package static func sweep(in parent: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
                              isAlive: (pid_t) -> Bool = CLIWorkspaceSweep.isAlive) -> [String] {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: keys,
                                                                         options: []) else { return [] }
        var removed: [String] = []
        for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
            guard let values = try? entry.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true, values.isDirectory == true else { continue }
            let over: Bool
            if let owner = owner(of: entry) {
                over = !isAlive(owner)
            } else {
                over = (values.contentModificationDate.map { now.timeIntervalSince($0) > unownedAge }) ?? false
            }
            if over, (try? FileManager.default.removeItem(at: entry)) != nil { removed.append(entry.lastPathComponent) }
        }
        return removed
    }
}
