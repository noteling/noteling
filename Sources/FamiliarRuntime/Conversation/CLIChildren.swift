import Darwin
import Foundation

/// #320: Claude Code and the tool helpers it starts end with Noteling, and a crashed run's files don't pile up.
///
/// A Foundation `Process` child leads a process group of its own, and Claude Code's MCP helpers (uv, Python) stay in
/// it. Claude Code takes its helpers down itself on SIGTERM, but a SIGKILL to it alone leaves them running under
/// launchd, so every signal here goes to the whole group when that is safe: the child leads its own group, and it is
/// not ours.
package enum CLIChildren {
    /// Signals `pid`'s whole group when `pid` leads a group other than `ownGroup`; otherwise `pid` alone.
    /// True when the group was signalled.
    @discardableResult
    package static func signal(_ pid: pid_t, _ sig: Int32,
                               ownGroup: pid_t = getpgrp(),
                               groupOf: (pid_t) -> pid_t = { getpgid($0) },
                               killGroup: (pid_t, Int32) -> Int32 = { killpg($0, $1) },
                               killOne: (pid_t, Int32) -> Int32 = { kill($0, $1) }) -> Bool {
        guard pid > 0 else { return false }
        let group = groupOf(pid)
        if group == pid && group != ownGroup {
            _ = killGroup(group, sig)
            return true
        }
        _ = killOne(pid, sig)
        return false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var live: [ObjectIdentifier: Process] = [:]

    /// A Claude Code process from its start until it is known to be over.
    package static func add(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        live[ObjectIdentifier(process)] = process
    }

    package static func remove(_ process: Process) {
        lock.lock(); defer { lock.unlock() }
        live[ObjectIdentifier(process)] = nil
    }

    package static func isTracked(_ process: Process) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return live[ObjectIdentifier(process)] != nil
    }

    /// For the app's quit, which exits right after `applicationWillTerminate` and never runs a turn's own stop:
    /// every live child's group gets SIGTERM, and whatever is still running after `grace` gets SIGKILL. Synchronous.
    package static func stopAll(grace: TimeInterval = 0.5) {
        lock.lock()
        let processes = Array(live.values)
        lock.unlock()
        let running = processes.filter(\.isRunning)
        guard !running.isEmpty else { return }
        for process in running { signal(process.processIdentifier, SIGTERM) }
        let deadline = Date().addingTimeInterval(grace)
        while running.contains(where: \.isRunning) && Date() < deadline { usleep(20_000) }
        for process in running where process.isRunning { signal(process.processIdentifier, SIGKILL) }
        for process in processes { remove(process) }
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

/// Fail-first stub (#320 r2): today's registry behind an instance API; the recorded group and injected signals are
/// ignored.
package final class CLIChildRegistry: @unchecked Sendable {
    package init() {}
    package func add(_ process: Process, group: pid_t? = nil) { CLIChildren.add(process) }
    package func isTracked(_ process: Process) -> Bool { CLIChildren.isTracked(process) }
    package func stopAll(grace: TimeInterval = 0.5, ownGroup: pid_t = getpgrp(),
                         groupAlive: (pid_t) -> Bool = { killpg($0, 0) == 0 },
                         killGroup: (pid_t, Int32) -> Int32 = { killpg($0, $1) },
                         killOne: (pid_t, Int32) -> Int32 = { kill($0, $1) }) {
        CLIChildren.stopAll(grace: grace)
    }
}
