#if DEBUG
import Foundation
import Testing

/// #307: a headless command logs its timing lines and exits straight away. Lines still on the log queue at exit()
/// were lost (1 of 30 single calls lost its last `timing: flag off` line in a live run). Every exit must write them.
struct LogExitTests {
    @Test func aProcessThatExitsRightAfterLoggingKeepsItsLastLine() async throws {
        let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for run in 1...3 {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("noteling-log-exit-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let errFile = directory.appendingPathComponent("stderr.txt")
            FileManager.default.createFile(atPath: errFile.path, contents: nil)
            let handle = try FileHandle(forWritingTo: errFile)
            defer { try? handle.close() }
            let child = Process()
            child.executableURL = repository.appendingPathComponent(".build/debug/Familiar")
            child.arguments = ["--probe-log-exit"]
            var environment = ProcessInfo.processInfo.environment
            environment["NOTELING_HOME"] = directory.appendingPathComponent("home").path
            child.environment = environment
            child.standardOutput = FileHandle.nullDevice
            child.standardError = handle
            try child.run()
            let end = try await ChildEnd.of(child, limit: 20)
            #expect(end.status == 0, "run \(run): the probe did not exit 0")
            let stderr = try String(contentsOf: errFile, encoding: .utf8)
            let log = (try? String(contentsOf: directory.appendingPathComponent("home/noteling.log"), encoding: .utf8)) ?? ""
            #expect(stderr.contains("timing: probe last line"), "run \(run): the last line never reached stderr")
            #expect(log.contains("timing: probe last line"), "run \(run): the last line never reached the log file")
            #expect(log.components(separatedBy: "probe line ").count - 1 == 400, "run \(run): lines were lost from the log file")
        }
    }
}
#endif
