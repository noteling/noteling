import Darwin
import Foundation

/// #481: ends a turn's Claude Code and deletes its request folder when Noteling is gone, however it went.
///
/// A Noteling that crashes or is killed runs none of its own clean-up: Claude Code went on for minutes, and the request,
/// with the picture of the screen, stayed on disk until a Noteling was opened again. So each request folder gets a small
/// shell process before anything is written into it. It waits on a pipe whose other end only this process holds; macOS
/// closes that end when we are gone, and `close()` does when the turn is over. Either way it then does the same: it
/// deletes the folder and ends what still works on it, SIGTERM first and SIGKILL 2 s later.
///
/// It looks for processes by the folder's own name, which is different for every turn and is in the arguments of Claude
/// Code and of the tool bridge. No process number is kept, so a reused one can't mislead it, and another Noteling's
/// turns are never touched. If the Mac itself goes down, the next launch's sweep removes the folder.
package final class CLIRequestGuard {
    /// The process waiting on the pipe (for tests).
    package let pid: pid_t
    private var lifeline: Int32
    private let process: Process

    package init(folder: URL, shell: String = "/bin/sh") throws {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(ends[0]) }
        // No other child may hold our end: it would keep the pipe open after we are gone.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // The folder goes through the pipe, not the arguments, or the search would find the guard itself. Written before
        // the start: the pipe holds it, and it can't fail with a reader that is gone.
        let line = Array((folder.path + "\n").utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", Self.script]
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
        process.standardInput = FileHandle(fileDescriptor: ends[0], closeOnDealloc: false)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            guard Darwin.write(ends[1], line, line.count) == line.count else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try process.run()
        } catch {
            Darwin.close(ends[1])
            throw error
        }
        lifeline = ends[1]
        pid = process.processIdentifier
        self.process = process
    }

    /// The turn is over: the guard cleans up whatever is left and ends.
    package func close() {
        guard lifeline >= 0 else { return }
        Darwin.close(lifeline)
        lifeline = -1
    }

    deinit { close() }

    /// `kept` holds the groups led by a process that was found: a member without the folder in its arguments can outlive it.
    static let script = #"""
    trap '' HUP INT TERM
    IFS= read -r folder || exit 0
    while IFS= read -r _; do :; done
    name=${folder##*/}
    case $name in familiar-claude-?*) ;; *) exit 1 ;; esac
    kept=
    found() { pgrep -f -- "/$name(/| |\$)"; }
    group() { ps -o pgid= -p "$1" | tr -d ' '; }
    left() {
      found >/dev/null && return 0
      for g in $kept; do kill -0 -- "-$g" 2>/dev/null && return 0; done
      return 1
    }
    send() {
      all=$(found)
      for p in $all; do
        [ "$(group "$p")" = "$p" ] || continue
        case " $kept " in *" $p "*) ;; *) kept="$kept $p" ;; esac
      done
      for g in $kept; do kill "-$1" -- "-$g"; done
      for p in $all; do
        case " $kept " in *" $(group "$p") "*) ;; *) kill "-$1" "$p" ;; esac
      done
    }
    if left; then send TERM; fi
    rm -rf -- "$folder"
    i=0
    while left && [ $i -lt 10 ]; do sleep 0.2; i=$((i + 1)); done
    if left; then send KILL; fi
    i=0
    while { left || [ -e "$folder" ]; } && [ $i -lt 10 ]; do rm -rf -- "$folder"; sleep 0.2; i=$((i + 1)); done
    """#
}
