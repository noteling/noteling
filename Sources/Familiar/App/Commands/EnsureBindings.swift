import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

/// Noteling's own key for `--ensure` baseline and bind tokens: 32 random bytes, owner-only, made on first use.
enum EnsureKey {
    static var file: URL { Config.dir.appendingPathComponent("ensure-key") }

    static func hex(at file: URL = EnsureKey.file) -> String? {
        let fm = FileManager.default
        if let data = try? Data(contentsOf: file), let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           HeadlessClick.isToken(s) { return s }
        guard !fm.fileExists(atPath: file.path) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let s = bytes.map { String(format: "%02x", $0) }.joined()
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = file.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: Data(s.utf8), attributes: [.posixPermissions: 0o600]) else { return nil }
        // link(2) fails if another call made the key first; then read theirs.
        if link(tmp.path, file.path) != 0 { try? fm.removeItem(at: tmp); return hex(at: file) }
        try? fm.removeItem(at: tmp)
        return s
    }
}

/// The single-flight act lock beside the binding file (`<file>.act-lock`): an exclusive flock taken without waiting.
/// `release` unlocks it before closing (#408): a process being started at that moment can hold a copy of the open file
/// until it runs its own program, and a close alone would leave the lock held that long. The process dying frees it too.
enum EnsureActLock {
    enum Taken: Equatable { case held(Int32), busy, unavailable }

    static func file(for store: URL) -> URL { store.appendingPathExtension("act-lock") }

    static func take(_ file: URL) -> Taken {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return .unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            return busy ? .busy : .unavailable
        }
        return .held(fd)
    }

    static func release(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

/// What each baseline token B is bound to, kept by Noteling between separate `--ensure` calls (0.10.43, Quill's
/// one-token ruling): one owner-only JSON file in the data folder, written whole through a temp file and rename(2),
/// with every read-and-write under an flock on `<file>.lock`. A record is filed under HMAC(ensure-key, B), never B, and
/// holds the baseline time, then the bound pid, start time, CGWindowID and AX identity, an HMAC of the meeting number
/// when one was verified, and `left` once the meeting was left (a tombstone). The whole file carries an HMAC under the
/// same key: a file that can't be read, doesn't parse or fails it is never repaired or rebound; every later call is
/// exit 11 and a baseline is refused until someone removes it.
enum EnsureBindings {
    static var file: URL { Config.dir.appendingPathComponent("ensure-bindings.json") }

    /// A tombstone or a never-bound record is dropped this long after its baseline (well past `baselineFresh`); a bound
    /// one only when its copy is no longer running, too.
    static let keep: TimeInterval = 86_400

    struct Record: Codable, Equatable {
        var at: Int64
        /// The baseline's window ids and copies ("pid_startms"), for `recover`; nil in records from before 0.10.49.
        var ids: [UInt32]? = nil
        var copies: [String]? = nil
        var pid: Int32?
        var started: String?
        var window: UInt32?
        var identity: String?
        var number: String?
        var left: Bool?
    }

    struct Stored: Codable { var v: Int; var records: [String: Record]; var mac: String }

    enum Read: Equatable { case records([String: Record]), invalid }

    static func slot(_ baseline: String, secret: String) -> String { HeadlessClick.mac(secret, "ensure-slot|" + baseline) }

    static func numberMac(_ digits: String, secret: String) -> String { HeadlessClick.mac(secret, "ensure-number|" + digits) }

    private static func body(_ records: [String: Record]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(records)).flatMap { String(data: $0, encoding: .utf8) }
    }

    private static func seal(_ records: [String: Record], secret: String) -> String? {
        body(records).map { HeadlessClick.mac(secret, "ensure-bindings|" + $0) }
    }

    /// No file is no records; anything else that doesn't verify is `.invalid`.
    static func read(_ file: URL, secret: String) -> Read {
        guard FileManager.default.fileExists(atPath: file.path) else { return .records([:]) }
        guard HeadlessClick.isToken(secret), let data = try? Data(contentsOf: file),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.v == 1,
              let mac = seal(stored.records, secret: secret), mac == stored.mac else { return .invalid }
        return .records(stored.records)
    }

    static func write(_ records: [String: Record], to file: URL, secret: String) -> Bool {
        guard let mac = seal(records, secret: secret),
              let data = try? JSONEncoder().encode(Stored(v: 1, records: records, mac: mac)) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = file.appendingPathExtension("tmp-\(UUID().uuidString)")
        guard fm.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(tmp.path, file.path) == 0 else { try? fm.removeItem(at: tmp); return false }
        return true
    }

    /// Runs `body` holding the file's exclusive lock; nil when the lock can't be had.
    static func locked<T>(_ file: URL, _ body: () -> T) -> T? {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(file.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    static func pruned(_ records: [String: Record], now: Date, alive: (HeadlessEnsure.Copy) -> Bool) -> [String: Record] {
        records.filter { _, r in
            guard now.timeIntervalSince1970 - Double(r.at) / 1000 > keep else { return true }
            guard r.left != true, let pid = r.pid, let started = r.started.flatMap(Double.init) else { return false }
            return alive(HeadlessEnsure.Copy(pid: pid, started: started / 1000))
        }
    }
}
