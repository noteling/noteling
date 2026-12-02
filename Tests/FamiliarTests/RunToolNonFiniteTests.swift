import Foundation
import Testing
@testable import Familiar

/// A script's result with NaN or ±Infinity in it: run_tool.py writes those numbers as null, so the line is JSON the app
/// can read and a job's findings aren't lost to one empty cell.
@Suite
struct RunToolNonFiniteTests {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Runs `body` (a script's run()) through Resources/py/run_tool.py with python3 and reads its output as ScriptRunner does.
    static func run(_ body: String) throws -> (json: [String: Any]?, output: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("run-tool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("job.py")
        try "def run():\n    nan = float(\"nan\")\n    inf = float(\"inf\")\n    return \(body)\n".write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", root.appendingPathComponent("Resources/py/run_tool.py").path, script.path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (ScriptRunner.lastJSONLine(text), text)
    }

    @Test(arguments: ["nan", "inf", "-inf"])
    func aNonFiniteResultIsNull(_ value: String) throws {
        let (json, output) = try Self.run(value)
        #expect(json != nil, "\(output)")
        #expect(json?["result"] is NSNull, "\(output)")
    }

    @Test func nonFiniteNumbersInsideDictsListsAndTuplesAreNull() throws {
        let (json, output) = try Self.run(#"{"a": {"b": [1.5, nan, (inf, -inf)]}, "c": 2, "d": "NaN"}"#)
        let result = json?["result"] as? [String: Any]
        let b = (result?["a"] as? [String: Any])?["b"] as? [Any]
        #expect(b?.count == 3, "\(output)")
        #expect((b?.first as? NSNumber)?.doubleValue == 1.5)
        #expect(b?.dropFirst().first is NSNull)
        #expect((b?.last as? [Any]).map { $0.allSatisfy { $0 is NSNull } } == true)
        #expect((result?["c"] as? NSNumber)?.intValue == 2)
        #expect(result?["d"] as? String == "NaN")
    }

    @Test func ordinaryFloatsAreLeftAsTheyAre() throws {
        let (json, output) = try Self.run("[0.1, -2.5, 0.0, 1e308, 5e-324, 7]")
        let numbers = (json?["result"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue }
        #expect(numbers == [0.1, -2.5, 0.0, 1e308, 5e-324, 7], "\(output)")
    }

    @Test func aNonFiniteKeyKeepsTheTextItAlwaysHad() throws {
        let (json, output) = try Self.run("{nan: 1, inf: 2, -inf: 3}")
        let result = json?["result"] as? [String: Any]
        #expect(result?.keys.sorted() == ["-Infinity", "Infinity", "NaN"], "\(output)")
    }

    @Test func aJobsFindingsKeepTheirRowsAndColumnsAndANullCellReadsEmpty() throws {
        let (json, output) = try Self.run(#"{"findings": [{"name": "North", "score": nan}, {"name": "South", "score": -inf}, {"name": "East", "score": 3.0}]}"#)
        let result = json?["result"] as? [String: Any]
        let rows = result?["findings"] as? [[String: Any]]
        #expect(rows?.count == 3, "\(output)")
        #expect(rows?.prefix(2).allSatisfy { $0["score"] is NSNull } == true)
        #expect((rows?.last?["score"] as? NSNumber)?.doubleValue == 3.0)
        #expect(result?["_columns"] as? [String] == ["name", "score"])
        #expect(FolderJobFindings.text(NSNull()) == "")   // shown as an empty cell, as None already is
    }
}
