import Darwin
import Foundation
import Testing
@testable import FamiliarRuntime

/// #407: the tool bridge deletes a reply as soon as it has read it, so a reply must be finished when it appears.
@Suite struct OwnerOnlyFileTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("owner-only-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func aReaderThatDeletesTheFileAtOnceNeverFailsTheWrite() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data("{\"ok\":true}".utf8)
        var failures: [String] = [], modes: Set<mode_t> = []
        for index in 0..<400 {
            let file = root.appendingPathComponent("\(index).json")
            let reader = DeletingReader(path: file.path)
            reader.start()
            do { try OwnerOnlyFile.write(data, to: file) } catch { failures.append(error.localizedDescription) }
            modes.insert(reader.finish() & 0o777)
        }
        #expect(failures.isEmpty, "\(failures.count) of 400 writes failed, first: \(failures.first ?? "")")
        #expect(modes == [0o600])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func aSecondWriteReplacesTheFirstAndStaysOwnerOnly() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("a.json")
        try OwnerOnlyFile.write(Data("first, longer".utf8), to: file)
        try OwnerOnlyFile.write(Data("second".utf8), to: file)
        #expect(try String(contentsOf: file, encoding: .utf8) == "second")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["a.json"])
    }

    @Test func aMissingFolderThrows() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: (any Error).self) { try OwnerOnlyFile.write(Data(), to: root.appendingPathComponent("gone/a.json")) }
    }
}

/// Waits on its own thread for the file, notes its mode when first seen, and deletes it.
private final class DeletingReader: @unchecked Sendable {
    private let path: String
    private let done = DispatchSemaphore(value: 0)
    private var mode: mode_t = 0
    init(path: String) { self.path = path }
    func start() {
        Thread { [self] in
            var info = stat()
            while lstat(path, &info) != 0 {}
            mode = info.st_mode
            unlink(path)
            done.signal()
        }.start()
    }
    func finish() -> mode_t { done.wait(); return mode }
}
